//! Remote management uses a closed, typed set of operations. Neither the local
//! CLI command enum nor paths supplied by a remote device cross this boundary.
use crate::{
    config::{Config, Share, is_id},
    daemon::{Node, peer},
};
use abox_core::lan::{Snapshot, clipboard::Action};
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    fs,
    os::unix::process::CommandExt,
    path::PathBuf,
    sync::Mutex,
    time::{Duration, Instant},
};

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Policy {
    pub revision: u64,
    managers: BTreeSet<String>,
    pub executors: BTreeSet<String>,
    pub aliases: BTreeMap<String, String>,
    pub blocked: BTreeSet<String>,
    pub paused: bool,
    pub roots: BTreeMap<String, PathBuf>,
}

impl Policy {
    pub fn forget(&mut self, id: &str) {
        self.managers.remove(id);
        self.executors.remove(id);
        self.blocked.remove(id);
        self.aliases.remove(id);
    }
    pub fn validate(&self, c: &Config) -> Result<()> {
        ensure!(
            self.managers
                .iter()
                .chain(&self.blocked)
                .chain(&self.executors)
                .chain(self.aliases.keys())
                .all(|id| is_id(id)),
            "invalid policy identity"
        );
        ensure!(
            self.aliases.values().all(|n| !n.trim().is_empty()
                && n.chars().count() <= 64
                && !n.chars().any(char::is_control)),
            "invalid alias"
        );
        let state = c
            .state_dir
            .canonicalize()
            .unwrap_or_else(|_| c.state_dir.clone());
        ensure!(self.roots.len() <= 64, "too many published roots");
        for (id, path) in &self.roots {
            ensure!(
                (1..=64).contains(&id.len())
                    && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'),
                "invalid root ID"
            );
            ensure!(
                path.is_absolute()
                    && path.is_dir()
                    && path.canonicalize()? == *path
                    && !path.starts_with(&state)
                    && !state.starts_with(path),
                "invalid shared directory"
            );
            ensure!(
                !c.shares.iter().any(|s| &s.id == id && &s.path != path),
                "root ID already assigned to a different directory"
            );
        }
        Ok(())
    }
}

#[derive(clap::Subcommand, Serialize, Deserialize)]
pub enum Admin {
    List,
    Grant { peer: String },
    EnableAgent { peer: String },
    DisableAgent { peer: String },
    Revoke { peer: String },
    Publish { id: String, path: PathBuf },
    Unpublish { id: String },
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Change {
    Rename {
        name: String,
    },
    Receive {
        enabled: bool,
    },
    Pause {
        enabled: bool,
    },
    Allow {
        peer: String,
        enabled: bool,
    },
    Assign {
        peer: String,
        root: String,
        enabled: bool,
    },
    Relay {
        address: String,
    },
}
impl Change {
    fn apply(&self, c: &mut Config, s: &Snapshot) -> Result<&'static str> {
        match self {
            Self::Rename { name } => {
                c.name = name.trim().to_owned();
                Ok("修改设备名称")
            }
            Self::Receive { enabled } => {
                c.receive = *enabled;
                Ok("修改接收策略")
            }
            Self::Pause { enabled } => {
                c.management.paused = *enabled;
                Ok(if *enabled {
                    "暂停发送队列"
                } else {
                    "恢复发送队列"
                })
            }
            Self::Relay { address } => {
                c.relay = address.trim().to_owned();
                if c.relay.is_empty() {
                    c.relay_only = false
                }
                c.mode()?;
                Ok("更新中继配置")
            }
            Self::Allow { peer, enabled } | Self::Assign { peer, enabled, .. } => {
                ensure!(
                    s.devices.iter().any(|p| p.id == *peer && p.trusted),
                    "unknown peer"
                );
                if let Self::Assign { root, .. } = self {
                    let path = c.management.roots.get(root).context("unpublished root")?;
                    c.shares.retain(|g| g.id != *root || g.peer != *peer);
                    if *enabled {
                        c.shares.push(Share {
                            access: Default::default(),
                            id: root.clone(),
                            peer: peer.clone(),
                            path: path.clone(),
                        });
                    }
                    Ok(if *enabled {
                        "授予目录读取权限"
                    } else {
                        "撤销目录读取权限"
                    })
                } else {
                    if *enabled {
                        c.management.blocked.remove(peer);
                    } else {
                        c.management.blocked.insert(peer.clone());
                    }
                    Ok("修改设备接收权限")
                }
            }
        }
    }
}

#[derive(Default)]
struct Samples {
    last: Option<Instant>,
    cpu: Option<(u64, u64)>,
    percent: Option<u64>,
    peers: BTreeSet<String>,
    info: BTreeMap<String, (String, String)>,
    names: BTreeMap<String, String>,
    events: VecDeque<String>,
}
pub struct Monitor {
    started: Instant,
    pub relay: String,
    port: u16,
    samples: Mutex<Samples>,
    restart: Mutex<Option<(Instant, String, u64)>>,
}
impl Monitor {
    pub fn new(cfg: &Config) -> Self {
        let m = Self {
            started: Instant::now(),
            relay: cfg.relay.clone(),
            port: cfg.listen_port,
            samples: Mutex::default(),
            restart: Mutex::new(None),
        };
        m.log("服务启动");
        m
    }
    pub fn log(&self, msg: &str) {
        let line = format!("+{}s {}", self.started.elapsed().as_secs(), msg);
        eprintln!("{line}");
        let mut state = self.samples.lock().unwrap();
        state.events.push_front(line);
        state.events.truncate(40);
    }
    pub fn logs(&self) -> Value {
        json!(self.samples.lock().unwrap().events)
    }
    pub fn received(&self, id: &str, reply: &Value, s: &Snapshot) {
        let mut state = self.samples.lock().unwrap();
        if let Some((peer, session)) = state.info.remove(id)
            && s.devices.iter().any(|p| {
                p.id == peer && p.connected && p.trusted && p.session.as_ref() == Some(&session)
            })
            && let Some(name) = reply["model"].as_str()
            && !name.trim().is_empty()
            && name.chars().count() <= 64
            && !name.chars().any(char::is_control)
        {
            state.names.insert(peer, name.to_owned());
        }
    }
    fn name(&self, c: &Config, id: &str) -> Option<String> {
        c.management
            .aliases
            .get(id)
            .cloned()
            .or_else(|| self.samples.lock().unwrap().names.get(id).cloned())
    }
    pub fn sample(&self, s: &Snapshot, node: &Node) {
        let mut state = self.samples.lock().unwrap();
        if state
            .last
            .is_some_and(|t| t.elapsed() < Duration::from_secs(2))
        {
            return;
        }
        state.last = Some(Instant::now());
        if let Ok(text) = fs::read_to_string("/proc/stat") {
            let ticks: Vec<u64> = text
                .lines()
                .next()
                .unwrap_or("")
                .split_whitespace()
                .skip(1)
                .take(8)
                .filter_map(|x| x.parse().ok())
                .collect();
            if ticks.len() >= 5 {
                let total = ticks.iter().sum::<u64>();
                let idle = ticks[3] + ticks[4];
                if let Some((a, b)) = state.cpu.replace((total, idle))
                    && total > a
                {
                    state.percent =
                        Some(100 - (100 * idle.saturating_sub(b) / (total - a)).min(100))
                }
            }
        }
        let peers: BTreeSet<_> = s
            .devices
            .iter()
            .filter(|p| p.connected && p.trusted)
            .map(|p| p.id.clone())
            .collect();
        let previous = std::mem::replace(&mut state.peers, peers.clone());
        state.info.retain(|_, (id, _)| peers.contains(id));
        state
            .names
            .retain(|id, _| s.devices.iter().any(|p| p.trusted && p.id == *id));
        for p in s
            .devices
            .iter()
            .filter(|p| peers.contains(&p.id) && !previous.contains(&p.id))
        {
            let id = crate::daemon::token();
            if let Some(session) = &p.session
                && let Ok(query) = serde_json::from_value(
                    json!({"id":id,"session":session,"peer":p.id,"request":{"action":"device_info","root":"","path":[]}}),
                )
                && node.lan.enqueue_request(query) == abox_core::lan::clipboard::Admission::Accepted
            {
                state.info.insert(id, (p.id.clone(), session.clone()));
            }
        }
        drop(state);
        for id in previous.symmetric_difference(&peers) {
            self.log(&format!(
                "{} · {}",
                &id[..8],
                if peers.contains(id) {
                    "已连接"
                } else {
                    "离线"
                }
            ));
        }
    }
}

fn memory() -> Option<u64> {
    let text = fs::read_to_string("/proc/meminfo").ok()?;
    let kb = |key: &str| {
        text.lines()
            .find(|l| l.starts_with(key))?
            .split_whitespace()
            .nth(1)?
            .parse::<u64>()
            .ok()
    };
    let total = kb("MemTotal:")?;
    Some(100 - 100 * kb("MemAvailable:")?.min(total) / total.max(1))
}

impl Node {
    pub fn policy(&self, action: Admin) -> Result<Value> {
        let s = self.lan.snapshot();
        if matches!(action, Admin::List) {
            return Ok(json!(self.cfg.lock().unwrap().management));
        }
        self.update(|c| {
            match action {
                Admin::EnableAgent { peer: id } => {
                    ensure!(id.len() >= 8, "specify at least eight ID characters");
                    c.management.executors.insert(peer(&s, &id)?.id);
                }
                Admin::DisableAgent { peer: id } => {
                    let id = if is_id(&id) { id } else { peer(&s, &id)?.id };
                    ensure!(c.management.executors.remove(&id), "not enabled");
                }
                Admin::Grant { peer: id } => {
                    ensure!(id.len() >= 8, "specify at least eight ID characters");
                    c.management.managers.insert(peer(&s, &id)?.id);
                }
                Admin::Revoke { peer: id } => {
                    let id = if is_id(&id) { id } else { peer(&s, &id)?.id };
                    ensure!(c.management.managers.remove(&id), "not a manager");
                }
                Admin::Publish { id, path } => {
                    ensure!(!c.management.roots.contains_key(&id), "root ID in use");
                    c.management.roots.insert(id, path);
                }
                Admin::Unpublish { id } => {
                    ensure!(c.management.roots.remove(&id).is_some(), "unknown root");
                    c.shares.retain(|g| g.id != id);
                }
                Admin::List => unreachable!(),
            }
            Ok(())
        })?;
        self.monitor.log("本机更新管理授权或目录范围");
        Ok(json!("OK"))
    }

    pub fn devices(&self, s: &Snapshot) -> Value {
        let c = self.cfg.lock().unwrap();
        let mut rows = json!(s.devices);
        for row in rows.as_array_mut().unwrap() {
            let id = row["id"].as_str().unwrap().to_owned();
            row["name"] = json!(self.monitor.name(&c, &id));
            row["manager"] = json!(c.management.managers.contains(&id));
        }
        rows
    }

    pub fn report(&self, c: &Config, s: &Snapshot) -> Value {
        let disk = rustix::fs::statvfs(&c.state_dir).ok();
        let cpu = self.monitor.samples.lock().unwrap().percent;
        let peers:Vec<_>=s.devices.iter().filter(|p|p.trusted).map(|p|{
            let roots:Vec<_>=c.shares.iter().filter(|r|r.peer==p.id&&c.management.roots.contains_key(&r.id)).map(|r|&r.id).collect();
            json!({"id":p.id,"name":self.monitor.name(c,&p.id),"online":p.connected,"path":p.path,"rtt":p.rtt_ms,"allow":!c.management.blocked.contains(&p.id),"roots":roots})
        }).collect();
        let active:Vec<_>=s.transfers.iter().filter(|t|matches!(t.status.as_str(),"waiting"|"preparing"|"transferring"|"verifying")).take(20)
            .map(|t|json!({"status":t.status,"incoming":t.incoming,"done":t.done,"size":t.size,"speed":t.bytes_per_sec})).collect();
        json!({
            "authorized":true,"version":env!("CARGO_PKG_VERSION"),"revision":c.management.revision,
            "name":c.name,"port":self.monitor.port,"relay":c.relay,"relayActive":self.monitor.relay,
            "relayReady":s.relay_ready,"uptime":self.monitor.started.elapsed().as_secs(),
            "memory":memory(),"cpu":cpu,
            "disk":disk.as_ref().and_then(|d|(100*d.f_bavail.min(d.f_blocks)).checked_div(d.f_blocks).map(|n|100-n)),
            "receive":c.receive,"paused":c.management.paused,"roots":c.management.roots.keys().collect::<Vec<_>>(),
            "devices":peers,"active":active,"logs":self.monitor.logs()
        })
    }

    pub fn manage(&self, id: &str, event: &Value) -> Value {
        let s = self.lan.snapshot();
        let mut cfg = self.cfg.lock().unwrap();
        let active = |s: &Snapshot| {
            s.devices.iter().any(|p| {
                p.connected
                    && p.trusted
                    && p.id == id
                    && p.session.is_some()
                    && p.session.as_deref() == event["session"].as_str()
            })
        };
        if !active(&s) || !cfg.management.managers.contains(id) {
            return json!({"authorized":false,"requester":id});
        }
        let Ok(mut request) =
            serde_json::from_str::<Value>(event["request"]["query"].as_str().unwrap_or(""))
        else {
            return json!({"error":"请求格式错误"});
        };
        if request["op"] == "status" {
            return self.report(&cfg, &s);
        }
        if request["revision"].as_u64() != Some(cfg.management.revision) {
            return json!({"conflict":true});
        }
        let Some(obj) = request.as_object_mut() else {
            return json!({"error":"无效请求"});
        };
        obj.remove("revision");
        if !self.lan.clipboard(Action::Pending {
            id: event["id"].as_str().unwrap_or("").into(),
        }) || !active(&self.lan.snapshot())
        {
            return json!({"error":"会话已失效"});
        }
        if request["op"] == "restart" {
            if !s
                .devices
                .iter()
                .any(|p| p.id == id && matches!(p.path.as_deref(), Some("direct" | "lan")))
                || cfg.relay_only
                || cfg.listen_port != self.monitor.port
            {
                return json!({"error":"仅允许直连设备在监听端口不变时应用中继设置，请在 Linux 本机重启服务"});
            }
            *self.monitor.restart.lock().unwrap() =
                Some((Instant::now(), id.to_owned(), cfg.management.revision));
            self.monitor.log("等待传输空闲后重启");
            return json!({"restarting":true});
        }
        let Ok(change) = serde_json::from_value::<Change>(request) else {
            return json!({"error":"不支持的设置"});
        };
        let mut next = cfg.clone();
        let Ok(label) = change.apply(&mut next, &s) else {
            return json!({"error":"设备、目录或中继地址无效"});
        };
        next.management.revision += 1;
        if next.save(&self.config_path).is_err() {
            return json!({"error":"设置无效或保存失败"});
        }
        *cfg = next;
        self.monitor.log(&format!("{} · {label}", &id[..8]));
        self.report(&cfg, &s)
    }

    pub fn maybe_restart(&self, s: &Snapshot) -> Result<()> {
        let cfg = self.cfg.lock().unwrap();
        let mut pending = self.monitor.restart.lock().unwrap();
        if let Some((time, id, rev)) = pending.as_ref()
            && time.elapsed() >= Duration::from_secs(3)
        {
            if cfg.management.revision != *rev || !cfg.management.managers.contains(id) {
                *pending = None;
            } else if !s.transfers.iter().any(|t| {
                matches!(
                    t.status.as_str(),
                    "waiting" | "preparing" | "transferring" | "verifying"
                )
            }) {
                self.monitor.log("重新加载网络设置");
                return Err(std::process::Command::new(std::env::current_exe()?)
                    .arg("run")
                    .arg("--config")
                    .arg(&self.config_path)
                    .exec()
                    .into());
            }
        }
        Ok(())
    }
}
