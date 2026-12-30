#![cfg(feature = "agent")]

use abox_core::lan::Lan;
use serde_json::{Value, json};
use std::{thread::sleep, time::Duration};

fn wait(ready: impl Fn() -> bool) {
    for _ in 0..500 {
        if ready() {
            return;
        }
        sleep(Duration::from_millis(50));
    }
    panic!("timed out waiting for Iroh or Rig");
}

fn send(peer: &Lan, data: Value) -> bool {
    peer.agent_command(data.to_string().as_bytes())
}

#[test]
#[ignore = "needs LAN multicast and scripts/rig-lab-server.py"]
fn rig_remote_approval() {
    let dir =
        std::env::temp_dir().join(format!("abox-rig-{}", iroh::SecretKey::generate().public()));
    let a = Lan::start(dir.join("a")).unwrap();
    let b = Lan::start(dir.join("b")).unwrap();
    wait(|| !a.snapshot().id.is_empty() && !b.snapshot().id.is_empty());
    let aid = a.snapshot().id;
    let bid = b.snapshot().id;
    let request = json!({"action":"start","context":{"model":{"protocol":"chat","window":262144,"url":"http://127.0.0.1:18765/v1","key":"abox-loopback","name":"abox-rig"}}, "peer":bid, "tool":true,
        "prompt":"请调用 remote_device_info 获取对端系统和当前 Unix 时间，原样报告两个值。"});
    assert!(send(&a, request.clone()));
    wait(|| a.agent_state()["busy"] == false);
    assert_eq!(a.agent_state()["run"]["status"], "error");
    assert!(b.agent_state()["pending"].is_null());

    wait(|| a.snapshot().devices.iter().any(|p| p.id == bid && p.nearby));
    a.invite(&bid).unwrap();
    wait(|| b.snapshot().devices.iter().any(|p| p.id == aid));
    a.trust(&bid, true).unwrap();
    b.trust(&aid, true).unwrap();
    wait(|| {
        a.snapshot()
            .devices
            .iter()
            .any(|p| p.id == bid && p.connected)
            && b.snapshot()
                .devices
                .iter()
                .any(|p| p.id == aid && p.connected)
    });

    for allow in [false, true] {
        assert!(send(&a, request.clone()));
        assert!(!send(&a, request.clone()));
        wait(|| b.agent_state()["pending"].is_object() || a.agent_state()["busy"] == false);
        let pending = &b.agent_state()["pending"];
        assert_eq!(pending["peer"], aid, "{}", a.agent_state());
        let answer = json!({"action":"answer", "id":pending["id"], "allow":allow});
        assert!(send(&b, answer.clone()));
        assert!(!send(&b, answer));
        wait(|| a.agent_state()["busy"] == false);
        let run = &a.agent_state()["run"];
        if allow {
            assert_eq!(run["status"], "complete", "{run}");
            assert_eq!(run["rounds"], 2);
            assert_eq!(run["result"]["platform"], std::env::consts::OS);
            let time = run["result"]["unix_time"].as_u64().unwrap();
            assert!(run["text"].as_str().unwrap().contains(&time.to_string()));
        } else {
            assert_eq!(run["status"], "denied", "{run}");
            assert!(run["result"].is_null());
            assert_eq!(run["text"], "");
        }
    }

    drop((a, b));
    std::fs::remove_dir_all(dir).unwrap();
}
