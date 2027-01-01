use crate::{config::Config, daemon};
use anyhow::{Context, Result, bail, ensure};
use clap::{Parser, Subcommand};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    env,
    io::{self, Read, Write},
    net::Shutdown,
    os::unix::net::UnixStream,
    path::PathBuf,
};

#[derive(Parser)]
#[command(
    name = "abox",
    version,
    about = "ABox headless peer. Start with init, then run."
)]
struct Cli {
    #[arg(long, global = true, env = "ABOX_CONFIG")]
    config: Option<PathBuf>,
    #[arg(long, global = true)]
    json: bool,
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand, Serialize, Deserialize)]
pub enum Command {
    /// Create a private configuration without overwriting an existing one
    Init {
        #[arg(long, default_value = "Linux")]
        name: String,
    },
    Check,
    /// Run the daemon in the foreground
    Run,
    Status,
    /// Show resource usage, network and recent events
    #[command(alias = "doctor")]
    Diagnose,
    CheckUpdate,
    Update {
        version: Option<String>,
    },
    Rollback,
    Uninstall,
    Logs,
    /// Grant or revoke remote management and publish selectable roots
    Admin {
        #[command(subcommand)]
        action: crate::management::Admin,
    },
    Name {
        name: String,
    },
    Alias {
        peer: String,
        name: String,
    },
    /// Configure transport for the next daemon start
    Network {
        #[arg(long)]
        relay: Option<String>,
        #[arg(long)]
        port: Option<u16>,
        #[arg(long)]
        relay_only: Option<bool>,
    },
    /// Pause or resume queued outbound transfers
    Pause {
        #[arg(action=clap::ArgAction::Set)]
        paused: bool,
    },
    Receive {
        #[arg(action=clap::ArgAction::Set)]
        enabled: bool,
    },
    Devices,
    /// Issue a five-minute invitation. Compare codes before pair confirm.
    Pair {
        #[command(subcommand)]
        action: Option<Pair>,
        /// Advertised UDP host:port, repeatable (e.g. when behind NAT)
        #[arg(long, conflicts_with = "relay")]
        address: Vec<String>,
        #[arg(long)]
        relay: bool,
    },
    #[command(subcommand)]
    Device(Device),
    #[command(subcommand)]
    Share(Share),
    /// Queue a snapshot of a local file for a paired device
    Send {
        peer: String,
        file: PathBuf,
    },
    /// List remote shares, or a path relative to a remote share
    Ls {
        peer: String,
        root: Option<String>,
        path: Option<String>,
        #[arg(long, default_value_t = 0)]
        offset: usize,
    },
    /// Download a file into the local inbox
    Get {
        peer: String,
        root: String,
        path: String,
    },
    Tasks,
    /// Stop retrying an offline send
    Cancel {
        token: String,
    },
}
#[derive(Subcommand, Serialize, Deserialize)]
pub enum Pair {
    /// Paste an invitation, or pipe it over stdin
    Join {
        #[arg(skip)]
        invitation: String,
    },
    /// Show peer and comparison code
    Pending,
    Confirm {
        peer: String,
        code: String,
    },
    Cancel,
}
#[derive(Subcommand, Serialize, Deserialize)]
pub enum Device {
    #[command(subcommand)]
    Address(Address),
    Mode {
        peer: String,
        #[arg(value_parser=["auto","dial","listen"])]
        mode: String,
    },
    Remove {
        peer: String,
    },
}
#[derive(Subcommand, Serialize, Deserialize)]
pub enum Address {
    Add { peer: String, address: String },
    Remove { peer: String, address: String },
}
#[derive(Subcommand, Serialize, Deserialize)]
pub enum Share {
    /// Grant scoped access to one device
    Add {
        peer: String,
        id: String,
        path: PathBuf,
        #[arg(long, value_enum, default_value = "read")]
        access: crate::config::Access,
    },
    Access {
        peer: String,
        id: String,
        #[arg(value_enum)]
        access: crate::config::Access,
    },
    List,
    Remove {
        peer: String,
        id: String,
    },
}

pub fn main() -> Result<()> {
    let Cli {
        config,
        json,
        command,
    } = Cli::parse();
    let path = match config {
        Some(p) => env::current_dir()?.join(p),
        None => PathBuf::from(env::var_os("HOME").context("specify --config")?)
            .join(".config/abox/client.toml"),
    };
    let Some(command) = command else {
        if json {
            return invoke(&path, Command::Status, true);
        }
        return crate::terminal::menu(&path);
    };
    invoke(&path, command, json)
}

pub fn invoke(path: &std::path::Path, mut command: Command, json: bool) -> Result<()> {
    if let Command::Init { name } = command {
        Config::init(path, name)?;
        println!("{}", path.display());
        return Ok(());
    }
    let install = match &command {
        Command::Update { version } => Some(("update", version.as_deref().unwrap_or("latest"))),
        Command::CheckUpdate => Some(("check-update", "")),
        Command::Rollback => Some(("rollback", "")),
        Command::Uninstall => Some(("uninstall", "")),
        _ => None,
    };
    if let Some((op, version)) = install {
        let home = PathBuf::from(env::var_os("HOME").context("missing HOME")?);
        ensure!(
            path == home.join(".config/abox/client.toml"),
            "only the default user service supports package management"
        );
        let status = std::process::Command::new(home.join(".local/share/abox/installer/manage.sh"))
            .args([op, version])
            .status()
            .context("install with install.sh first")?;
        ensure!(status.success(), "package operation failed");
        return Ok(());
    }
    let cfg = Config::read(path)?;
    match &mut command {
        Command::Run => return daemon::run(cfg, path.canonicalize()?),
        Command::Check => {
            println!("OK");
            return Ok(());
        }
        Command::Pair {
            action: Some(Pair::Join { invitation }),
            ..
        } => {
            io::stdin().read_line(invitation)?;
            *invitation = invitation.trim().to_owned();
        }
        Command::Admin {
            action: crate::management::Admin::Publish { path: file, .. },
        }
        | Command::Send { file, .. }
        | Command::Share(Share::Add { path: file, .. }) => *file = file.canonicalize()?,
        _ => {}
    }
    let value = rpc(&cfg, &command)?;
    display(&command, &value, json)
}

pub fn rpc(cfg: &Config, command: &Command) -> Result<Value> {
    let mut socket = UnixStream::connect(cfg.socket())
        .context("ABox is not running. Start abox run or systemctl --user start abox")?;
    serde_json::to_writer(&mut socket, &command)?;
    socket.shutdown(Shutdown::Write)?;
    let mut bytes = Vec::new();
    socket.read_to_end(&mut bytes)?;
    let reply: Value = serde_json::from_slice(&bytes)?;
    if let Some(error) = reply["error"].as_str() {
        bail!("{}", error.escape_debug())
    }
    let value = &reply["ok"];
    ensure!(!value.is_null(), "invalid response");
    Ok(value.clone())
}

fn display(command: &Command, value: &Value, json: bool) -> Result<()> {
    if !json && crate::terminal::render(command, value) {
        return Ok(());
    }
    if !json && let Some(url) = value["invite"].as_str() {
        let code = qrcode::QrCode::new(url.as_bytes())?;
        // White quiet zone on both light and dark terminal themes.
        let qr = code
            .render::<qrcode::render::unicode::Dense1x2>()
            .dark_color(qrcode::render::unicode::Dense1x2::Light)
            .light_color(qrcode::render::unicode::Dense1x2::Dark)
            .build();
        writeln!(
            io::stdout(),
            "{qr}\n{url}\n5 分钟内扫码或粘贴邀请。运行 abox pair pending 核对，再执行 abox pair confirm <设备ID> <配对码>"
        )?;
    } else if json {
        println!("{value}")
    } else if let Some(s) = value.as_str() {
        println!("{}", s.escape_debug())
    } else {
        println!("{}", serde_json::to_string_pretty(value)?)
    }
    Ok(())
}
