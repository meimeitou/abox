//! Interactive integration check with a dedicated test identity directory.
use abox_core::lan::{Lan, Mode};
use std::io::{self, BufRead};

fn main() -> anyhow::Result<()> {
    let mut args = std::env::args().skip(1);
    let dir = std::path::PathBuf::from(args.next().expect("test dir"));
    let mode = match args.next().as_deref() {
        Some("internet") => Mode::Internet,
        Some("relay") => Mode::RelayTest,
        Some(policy @ ("private" | "private-test")) => {
            Mode::private(&std::env::var("ABOX_RELAY_HOST")?, policy == "private-test")?
        }
        _ => Mode::Local,
    };
    // Device integration tests exchange only public IDs over the USB console.
    if args.next().as_deref() == Some("fixture") {
        std::fs::create_dir(&dir)?;
        let key = iroh::SecretKey::generate();
        println!("fixture={}", key.public());
        let mut peer = String::new();
        io::stdin().read_line(&mut peer)?;
        let id: iroh::EndpointId = peer.trim().parse()?;
        std::fs::write(
            dir.join("identity.toml"),
            format!("secret = {:?}\ntrusted = [\"{}\"]\n", key.to_bytes(), id),
        )?;
    }
    let lan = Lan::open(dir, mode)?;
    for line in io::stdin().lock().lines() {
        let line = line?;
        match line.split_once(' ') {
            Some(("send", params)) => {
                let mut fields = params.splitn(3, ' ');
                lan.send_file(
                    fields.next().unwrap(),
                    fields.next().unwrap().into(),
                    fields.next().unwrap().into(),
                )?;
            }
            Some(("accept", id)) => lan.respond_mode(id.into(), 1)?,
            Some(("reject", id)) => lan.respond_mode(id.into(), 0)?,
            Some(("invite", id)) => lan.invite(id)?,
            Some(("trust", id)) => lan.trust(id, true)?,
            Some(("forget", id)) => lan.trust(id, false)?,
            _ if line == "quit" => break,
            _ => {
                let s = lan.snapshot();
                println!(
                    "id={} interfaces={} relay={} error={:?}",
                    s.id, s.interfaces, s.relay_ready, s.error
                );
                for d in s.devices {
                    println!(
                        "peer={} code={} nearby={} trusted={} connected={} path={} rtt={:?} relay_host={:?}",
                        d.id,
                        d.code,
                        d.nearby,
                        d.trusted,
                        d.connected,
                        d.path.as_deref().unwrap_or("-"),
                        d.rtt_ms,
                        d.relay_host
                    );
                }
                for t in s.transfers {
                    println!(
                        "file={} incoming={} status={} bytes={} err={:?}",
                        t.id, t.incoming, t.status, t.done, t.error
                    );
                }
                println!("end");
            }
        }
    }
    Ok(())
}
