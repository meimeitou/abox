use abox_core::lan::Mode;
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File},
    io::Write,
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
};

#[derive(Serialize, Deserialize, Clone)]
#[serde(deny_unknown_fields)]
pub struct Config {
    pub name: String,
    pub state_dir: PathBuf,
    #[serde(default)]
    pub listen_port: u16,
    #[serde(default)]
    pub relay: String,
    #[serde(default)]
    pub relay_only: bool,
    #[serde(default)]
    pub receive: bool,
    #[serde(default)]
    pub shares: Vec<Share>,
    #[serde(default)]
    pub management: crate::management::Policy,
}

#[derive(Serialize, Deserialize, Clone, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Share {
    pub peer: String,
    pub id: String,
    pub path: PathBuf,
    #[serde(default)]
    pub access: Access,
}
#[derive(Serialize, Deserialize, Clone, Copy, Debug, Default, PartialEq, Eq, clap::ValueEnum)]
#[serde(rename_all = "lowercase")]
pub enum Access {
    #[default]
    Read,
    Write,
    Manage,
}

pub fn is_id(s: &str) -> bool {
    s.len() == 64
        && s.bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

pub fn private_dir(path: &Path) -> Result<()> {
    use std::os::unix::fs::DirBuilderExt;
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(path)?;
    let m = path.symlink_metadata()?;
    ensure!(
        m.is_dir() && m.mode() & 0o077 == 0 && m.uid() == rustix::process::geteuid().as_raw(),
        "state_dir must be owned by the current user with mode 0700"
    );
    Ok(())
}

pub fn write_new(path: &Path, data: &[u8]) -> Result<()> {
    let mut f = File::options()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
    f.write_all(data)?;
    f.sync_all()?;
    Ok(())
}

impl Config {
    pub fn init(path: &Path, name: String) -> Result<()> {
        let parent = path.parent().context("missing config parent")?;
        fs::create_dir_all(parent)?;
        let cfg = Self {
            name,
            state_dir: parent.canonicalize()?.join("state"),
            listen_port: 17890,
            relay: String::new(),
            relay_only: false,
            receive: true,
            shares: vec![],
            management: Default::default(),
        };
        cfg.validate()?;
        write_new(path, toml::to_string_pretty(&cfg)?.as_bytes())
    }

    pub fn read(path: &Path) -> Result<Self> {
        let cfg: Self = toml::from_str(
            &fs::read_to_string(path)
                .with_context(|| format!("{}: run abox init first", path.display()))?,
        )?;
        cfg.validate()?;
        Ok(cfg)
    }

    pub fn mode(&self) -> Result<Mode> {
        match self.relay.as_str() {
            "" => {
                ensure!(!self.relay_only, "relay_only requires a relay");
                Ok(Mode::Local)
            }
            host => Mode::private(host, self.relay_only),
        }
    }

    pub fn validate(&self) -> Result<()> {
        self.mode()?;
        self.management.validate(self)?;
        ensure!(
            !self.name.trim().is_empty()
                && self.name.encode_utf16().count() <= 64
                && !self.name.chars().any(char::is_control),
            "invalid device name"
        );
        ensure!(self.state_dir.is_absolute(), "state_dir must be absolute");
        let mut ids = std::collections::HashSet::new();
        for share in &self.shares {
            ensure!(
                is_id(&share.peer)
                    && (1..=64).contains(&share.id.len())
                    && share
                        .id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                    && ids.insert((&share.peer, &share.id)),
                "invalid or duplicate share"
            );
            ensure!(
                share.path.is_absolute()
                    && share.path.is_dir()
                    && share.path.canonicalize()? == share.path,
                "share must be an existing canonical directory"
            );
            let state = if self.state_dir.exists() {
                self.state_dir.canonicalize()?
            } else {
                self.state_dir.clone()
            };
            ensure!(
                !share.path.starts_with(&state) && !state.starts_with(&share.path),
                "share overlaps private state"
            );
        }
        Ok(())
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        self.validate()?;
        ensure!(
            !self.shares.iter().any(|s| path.starts_with(&s.path)),
            "share overlaps configuration"
        );
        ensure!(
            !self.management.roots.values().any(|p| path.starts_with(p)),
            "export overlaps configuration"
        );
        let tmp = path.with_extension(format!("{:032x}.tmp", rand::random::<u128>()));
        write_new(&tmp, toml::to_string_pretty(self)?.as_bytes())?;
        fs::rename(tmp, path)?;
        File::open(path.parent().unwrap())?.sync_all()?;
        Ok(())
    }
    pub fn lan(&self) -> PathBuf {
        self.state_dir.join("runtime/lan")
    }
    pub fn socket(&self) -> PathBuf {
        self.state_dir.join("abox.sock")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn example_and_unsafe_options() {
        let text = include_str!("../../../config/client.example.toml");
        let config: Config = toml::from_str(text).unwrap();
        config.validate().unwrap();
        assert!(toml::from_str::<Config>(&format!("{text}\nwrong = true")).is_err());
        assert!(
            Config {
                relay_only: true,
                ..config.clone()
            }
            .validate()
            .is_err()
        );
        assert!(
            Config {
                state_dir: "relative".into(),
                ..config
            }
            .validate()
            .is_err()
        );
    }
}
