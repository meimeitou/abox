//! Disposable LAN-only peer for testing the Rig lab on physical devices.
//! No application identity or user data. All decisions come from stdin.
use abox_core::lan::Lan;
use anyhow::{Result, ensure};
use serde_json::json;
use std::{
    io::{self, BufRead, Write},
    thread::sleep,
    time::Duration,
};

fn main() -> Result<()> {
    let root = std::env::temp_dir().join(format!(
        "abox-rig-peer-{}",
        iroh::SecretKey::generate().public()
    ));
    std::fs::create_dir(&root)?;
    let result = run(Lan::start(root.clone())?);
    std::fs::remove_dir_all(root)?;
    result
}

fn run(peer: Lan) -> Result<()> {
    for _ in 0..100 {
        if !peer.snapshot().id.is_empty() {
            break;
        }
        sleep(Duration::from_millis(100));
    }
    let snapshot = peer.snapshot();
    ensure!(
        !snapshot.id.is_empty(),
        "LAN initialization failed: {:?}",
        snapshot.error
    );
    println!(
        "RIG {}",
        json!({"id":snapshot.id,"platform":std::env::consts::OS})
    );
    io::stdout().flush()?;
    let mut target = None;
    for line in io::stdin().lock().lines() {
        let line = line?;
        let parts: Vec<_> = line.split_whitespace().collect();
        let submit = |action: serde_json::Value| peer.agent_command(action.to_string().as_bytes());
        let accepted = match parts.as_slice() {
            ["quit"] => break,
            ["invite", id] => {
                peer.invite(id)?;
                true
            }
            ["trust", id] if target.as_deref().is_none_or(|v| v == *id) => {
                peer.trust(id, true)?;
                target = Some(id.to_string());
                true
            }
            ["ask"] if target.is_some() => submit(json!({
                "action":"start","context":{"model":{"protocol":"chat","window":262144,"url":"http://127.0.0.1:18765/v1","key":"abox-loopback","name":"abox-rig"}}, "tool":true, "peer":target,
                "prompt":"请调用 remote_device_info 获取对端系统和当前 Unix 时间，原样报告两个值。"
            })),
            [action @ ("allow" | "deny"), id] => submit(json!({
                "action":"answer", "id":id.parse::<u64>()?, "allow":*action=="allow"
            })),
            ["status"] => true,
            _ => false,
        };
        let snapshot = peer.snapshot();
        let path = snapshot
            .devices
            .iter()
            .find(|p| Some(&p.id) == target.as_ref() && p.connected)
            .and_then(|p| p.path.as_deref());
        println!(
            "RIG {}",
            json!({"accepted":accepted,"path":path,"lab":peer.agent_state(),
              "interfaces":snapshot.interfaces,"error":snapshot.error,
              "seen":snapshot.devices.iter().any(|p|Some(&p.id) == target.as_ref() && p.nearby),
              "trusted":snapshot.devices.iter().any(|p|Some(&p.id)==target.as_ref() && p.trusted)})
        );
        io::stdout().flush()?;
    }
    Ok(())
}
