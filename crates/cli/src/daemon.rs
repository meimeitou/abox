use crate::{
    client::{Address, Command, Device, Pair, Share},
    config::{self, Config},
    shares, transfers,
};
use abox_core::lan::{
    Lan, Snapshot,
    clipboard::{Action, Admission, Reply},
};
use anyhow::{Context, Result, bail, ensure};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    fs::{self, File},
    io::{Read, Write},
    os::unix::net::{UnixListener, UnixStream},
    path::PathBuf,
    sync::{Arc, Mutex, mpsc},
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use url::Url;

pub struct Node {
    pub lan: Lan,
    pub runs: crate::executor::Runs,
    pub cfg: Mutex<Config>,
    pub jobs: Mutex<transfers::Queue>,
    pub config_path: PathBuf,
    pub monitor: crate::management::Monitor,
    pending: Mutex<HashMap<String, mpsc::Sender<Value>>>,
}

pub fn token() -> String {
    format!("{:032x}", rand::random::<u128>())
}
fn now() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
}

pub fn peer(s: &Snapshot, id: &str) -> Result<abox_core::lan::Device> {
    ensure!(id.len() >= 4, "use at least four ID characters");
    let mut it = s
        .devices
        .iter()
        .filter(|p| p.trusted && p.id.starts_with(&id.to_ascii_lowercase()));
    let p = it.next().context("paired device not found")?;
    ensure!(it.next().is_none(), "ambiguous ID");
    Ok(p.clone())
}

fn invitation(url: &str, me: &str, cfg: &Config) -> Result<Value> {
    ensure!(
        url.len() <= 3072 && url.starts_with("abox://pair/2?"),
        "invalid invitation"
    );
    let u = Url::parse(url)?;
    let q: HashMap<_, _> = u.query_pairs().collect();
    ensure!(
        u.fragment().is_none() && q.len() == 4 && u.query_pairs().count() == 4,
        "invalid invitation"
    );
    let id = q.get("id").context("missing id")?.as_ref();
    let token = q.get("ticket").context("missing ticket")?.as_ref();
    ensure!(
        config::is_id(id) && id != me && config::is_id(token),
        "invalid device or ticket"
    );
    let until = q.get("until").context("missing expiry")?.parse::<u128>()?;
    ensure!(
        until > now() && until <= now() + 330000,
        "invalid or expired ticket"
    );
    if let Some(addrs) = q.get("direct") {
        ensure!(!cfg.relay_only, "direct mode disabled");
        let addresses: Vec<_> = addrs.split(',').collect();
        Ok(
            json!({"op":"join","peer":id,"token":token,"route":{"direction":"auto","addresses":addresses}}),
        )
    } else {
        ensure!(
            !cfg.relay.is_empty() && q.get("relay").is_some_and(|v| v.as_ref() == cfg.relay),
            "set the same relay in client.toml and restart"
        );
        Ok(json!({"peer":id,"token":token}))
    }
}

impl Node {
    pub fn update(&self, f: impl FnOnce(&mut Config) -> Result<()>) -> Result<()> {
        let mut cfg = self.cfg.lock().unwrap();
        let mut next = cfg.clone();
        f(&mut next)?;
        next.management.revision += 1;
        next.save(&self.config_path)?;
        *cfg = next;
        Ok(())
    }
    fn pair(
        &self,
        s: Snapshot,
        action: Option<Pair>,
        mut addresses: Vec<String>,
        relay: bool,
    ) -> Result<Value> {
        let cfg = self.cfg.lock().unwrap();
        match action {
            None => {
                let token = format!("{}{}", token(), token());
                let mut url = Url::parse("abox://pair/2")?;
                url.query_pairs_mut().append_pair("id", &s.id);
                if relay || cfg.relay_only {
                    ensure!(
                        !cfg.relay.is_empty() && cfg.relay == self.monitor.relay && s.relay_ready,
                        "configured relay is not ready"
                    );
                    self.lan.ticket(&format!("offer:{token}"))?;
                    url.query_pairs_mut().append_pair("relay", &cfg.relay);
                } else {
                    if addresses.is_empty() {
                        addresses = s
                            .bound
                            .iter()
                            .filter(|a| !a.ip().is_loopback() && !a.ip().is_unspecified())
                            .take(8)
                            .map(ToString::to_string)
                            .collect();
                    }
                    ensure!(!addresses.is_empty(), "use --address host:port");
                    abox_core::lan::Route {
                        direction: Default::default(),
                        addresses: addresses.clone(),
                    }
                    .check()?;
                    self.lan
                        .direct(&json!({"op":"offer","token":token}).to_string())?;
                    url.query_pairs_mut()
                        .append_pair("direct", &addresses.join(","));
                }
                url.query_pairs_mut()
                    .append_pair("ticket", &token)
                    .append_pair("until", &(now() + 300000).to_string());
                return Ok(json!({"invite":url.as_str()}));
            }
            Some(Pair::Join { invitation: raw }) => {
                let v = invitation(&raw, &s.id, &cfg)?;
                ensure!(
                    !s.devices.iter().any(|p| p.trusted && v["peer"] == p.id),
                    "already paired"
                );
                if v["route"].is_object() {
                    self.lan.direct(&v.to_string())?
                } else {
                    self.lan.ticket(&format!(
                        "{}:{}",
                        v["peer"].as_str().unwrap(),
                        v["token"].as_str().unwrap()
                    ))?
                }
            }
            Some(Pair::Cancel) => self.lan.ticket("cancel")?,
            Some(cmd) => {
                ensure!(!s.pairing_failed, "pairing failed");
                let id = s.pairing_peer.context("no pending invitation")?;
                let p = s
                    .devices
                    .iter()
                    .find(|p| !p.trusted && p.id == id)
                    .context("no pending peer")?;
                if let Pair::Confirm { peer, code } = cmd {
                    ensure!(
                        peer.len() >= 4
                            && id.starts_with(&peer.to_ascii_lowercase())
                            && p.code.eq_ignore_ascii_case(&code),
                        "device or code mismatch"
                    );
                    self.lan.trust(&id, true)?;
                } else {
                    return Ok(json!({"peer":id,"code":p.code}));
                }
            }
        }
        Ok(json!("OK"))
    }

    pub(crate) fn request(&self, peer: abox_core::lan::Device, request: Value) -> Result<Value> {
        ensure!(peer.connected, "offline");
        let id = token();
        let cmd = serde_json::from_value(
            json!({"peer":peer.id,"id":id,"session":peer.session,"request":request}),
        )?;
        let (tx, rx) = mpsc::channel();
        self.pending.lock().unwrap().insert(id.clone(), tx);
        let admitted = self.lan.enqueue_request(cmd);
        let reply = if admitted == Admission::Accepted {
            rx.recv_timeout(Duration::from_secs(3600)).ok()
        } else {
            None
        };
        self.pending.lock().unwrap().remove(&id);
        let v = reply.context("invalid, busy or timed out")?;
        ensure!(
            !v["error"].is_string(),
            "remote request failed: {}",
            v["error"]
        );
        Ok(v)
    }

    fn execute(&self, cmd: Command) -> Result<Value> {
        let s = self.lan.snapshot();
        match cmd {
            Command::Run | Command::Init { .. } | Command::Check => bail!("invalid command"),
            Command::Status => {
                return Ok(
                    json!({"id":s.id,"name":self.cfg.lock().unwrap().name,"bound":s.bound,"relay_ready":s.relay_ready,"port":s.listen_port,"error":s.error,"connected":s.devices.iter().filter(|p|p.connected).count()}),
                );
            }
            Command::Devices => return Ok(self.devices(&s)),
            Command::Admin { action } => return self.policy(action),
            Command::Diagnose => return Ok(self.report(&self.cfg.lock().unwrap(), &s)),
            Command::Logs => return Ok(self.monitor.logs()),
            Command::Name { name } => self.update(|c| {
                c.name = name;
                Ok(())
            })?,
            Command::Network {
                relay,
                port,
                relay_only,
            } => {
                self.update(|c| {
                    if let Some(port) = port {
                        c.listen_port = port;
                    }
                    if let Some(v) = relay {
                        c.relay = v;
                    }
                    if let Some(v) = relay_only {
                        c.relay_only = v;
                    }
                    Ok(())
                })?;
                return Ok(json!("已保存，重启服务后生效"));
            }
            Command::Alias { peer: id, name } => {
                let p = peer(&s, &id)?;
                self.update(|c| {
                    if name.is_empty() {
                        c.management.aliases.remove(&p.id);
                    } else {
                        c.management.aliases.insert(p.id, name);
                    }
                    Ok(())
                })?;
            }
            Command::Pause { paused } => self.update(|c| {
                c.management.paused = paused;
                Ok(())
            })?,
            Command::Receive { enabled } => self.update(|c| {
                c.receive = enabled;
                Ok(())
            })?,
            Command::Tasks => {
                return Ok(
                    json!({"outgoing":self.jobs.lock().unwrap().list(),"transfers":s.transfers,"inbox":self.cfg.lock().unwrap().state_dir.join("inbox")}),
                );
            }
            Command::Update { .. }
            | Command::CheckUpdate
            | Command::Rollback
            | Command::Uninstall => bail!("local only"),
            Command::Pair {
                action,
                address,
                relay,
            } => return self.pair(s, action, address, relay),
            Command::Device(Device::Remove { peer: id }) => {
                let p = peer(&s, &id)?;
                self.update(|c| {
                    c.shares.retain(|g| g.peer != p.id);
                    c.management.forget(&p.id);
                    Ok(())
                })?;
                self.jobs.lock().unwrap().forget(&p.id)?;
                self.lan.trust(&p.id, false)?;
            }
            Command::Device(edit) => {
                let p = match edit {
                    Device::Address(Address::Add { peer: id, address }) => {
                        let mut p = peer(&s, &id)?;
                        if !p.route.addresses.contains(&address) {
                            p.route.addresses.push(address)
                        }
                        p
                    }
                    Device::Address(Address::Remove { peer: id, address }) => {
                        let mut p = peer(&s, &id)?;
                        p.route.addresses.retain(|a| a != &address);
                        p
                    }
                    Device::Mode { peer: id, mode } => {
                        let mut p = peer(&s, &id)?;
                        p.route.direction = serde_json::from_value(json!(mode))?;
                        p
                    }
                    _ => unreachable!(),
                };
                self.lan
                    .direct(&json!({"op":"route","peer":p.id,"route":p.route}).to_string())?;
            }
            Command::Share(Share::List) => return Ok(json!(self.cfg.lock().unwrap().shares)),
            Command::Share(Share::Access {
                peer: id,
                id: root,
                access,
            }) => {
                let p = peer(&s, &id)?;
                self.update(|c| {
                    c.shares
                        .iter_mut()
                        .find(|x| x.peer == p.id && x.id == root)
                        .context("unknown share")?
                        .access = access;
                    Ok(())
                })?;
            }
            Command::Share(Share::Add {
                access,
                peer: id,
                id: root,
                path,
            }) => {
                let p = peer(&s, &id)?;
                self.update(|c| {
                    c.shares.push(config::Share {
                        access,
                        id: root,
                        peer: p.id,
                        path,
                    });
                    Ok(())
                })?;
            }
            Command::Share(Share::Remove { peer: id, id: root }) => {
                let p = peer(&s, &id)?;
                self.update(|c| {
                    let n = c.shares.len();
                    c.shares.retain(|g| g.id != root || g.peer != p.id);
                    ensure!(n != c.shares.len(), "unknown share");
                    Ok(())
                })?;
            }
            Command::Send { peer: id, file } => {
                return transfers::stage(self, peer(&s, &id)?.id, file);
            }
            Command::Cancel { token } => self.jobs.lock().unwrap().cancel(&token)?,
            Command::Ls {
                peer: id,
                root,
                path,
                offset,
            } => {
                ensure!(root.is_some() || path.is_none(), "missing share");
                return self.request(peer(&s,&id)?,json!({"action":if root.is_none(){"roots"}else{"list"},"root":root.unwrap_or_default(),"path":parts(path.as_deref().unwrap_or("")),"offset":offset}));
            }
            Command::Get {
                peer: id,
                root,
                path,
            } => {
                return self.request(
                    peer(&s, &id)?,
                    json!({"action":"download","root":root,"path":parts(&path)}),
                );
            }
        }
        Ok(json!("OK"))
    }
}

fn parts(s: &str) -> Vec<&str> {
    s.split('/').filter(|p| !p.is_empty()).collect()
}

fn handle(node: &Node, mut stream: UnixStream) -> Result<()> {
    stream.set_read_timeout(Some(Duration::from_secs(5)))?;
    stream.set_write_timeout(Some(Duration::from_secs(5)))?;
    let mut line = Vec::new();
    (&mut stream).take(16385).read_to_end(&mut line)?;
    ensure!(line.len() <= 16384);
    let reply = match node.execute(serde_json::from_slice(&line)?) {
        Ok(v) => json!({"ok":v}),
        Err(e) => json!({"error":format!("{e:#}")}),
    };
    stream.write_all(&serde_json::to_vec(&reply)?)?;
    Ok(())
}

extern "C" fn wake() {}
fn events(node: &Arc<Node>, tx: &mpsc::SyncSender<Value>) {
    while let Some(event) = node.lan.clipboard_event() {
        let Ok(e) = serde_json::from_str::<Value>(&event) else {
            continue;
        };
        let Some(id) = e["id"].as_str().map(String::from) else {
            continue;
        };
        match e["kind"].as_str() {
            Some("listed") => {
                node.monitor
                    .received(&id, &e["result"], &node.lan.snapshot());
                if let Some(waiter) = node.pending.lock().unwrap().remove(&id) {
                    let _ = waiter.send(e["result"].clone());
                }
            }
            Some("directory") => {
                if tx.try_send(e).is_err() {
                    node.lan.clipboard(Action::Serve {
                        id,
                        result: json!({"error":"忙，请稍后重试"}),
                    });
                }
            }
            Some("ask") => {
                node.lan.clipboard(Action::Reply {
                    id,
                    reply: Reply::Unsupported,
                });
            }
            Some("sync") => {
                node.lan.clipboard(Action::Confirm { id, ok: false });
            }
            _ => {}
        }
    }
}

pub fn run(cfg: Config, path: PathBuf) -> Result<()> {
    config::private_dir(&cfg.state_dir)?;
    ensure!(
        !cfg.shares.iter().any(|s| path.starts_with(&s.path))
            && !cfg.management.roots.values().any(|p| path.starts_with(p)),
        "share overlaps configuration"
    );
    let lock = File::options()
        .write(true)
        .create(true)
        .truncate(false)
        .open(cfg.state_dir.join("daemon.lock"))?;
    lock.try_lock()
        .context("another ABox daemon owns this state directory")?;
    let socket = cfg.socket();
    if socket.exists() {
        fs::remove_file(&socket)?;
    }
    let listener = UnixListener::bind(socket)?;
    let jobs = transfers::Queue::load(&cfg)?;
    let lan = Lan::open_with_port(cfg.lan(), cfg.mode()?, Some(cfg.listen_port))?;
    lan.clipboard_listener(Some(wake));
    let node = Arc::new(Node {
        lan,
        runs: Default::default(),
        monitor: crate::management::Monitor::new(&cfg),
        cfg: Mutex::new(cfg),
        jobs: Mutex::new(jobs),
        config_path: path,
        pending: Mutex::default(),
    });
    let (tx, rx) = mpsc::sync_channel::<Value>(8);
    let rx = Arc::new(Mutex::new(rx));
    for _ in 0..2 {
        let node = node.clone();
        let rx = rx.clone();
        thread::spawn(move || {
            loop {
                let Ok(event) = rx.lock().unwrap().recv() else {
                    return;
                };
                shares::serve(&node, event);
            }
        });
    }
    let (clients, requests) = mpsc::sync_channel::<UnixStream>(16);
    let requests = Arc::new(Mutex::new(requests));
    for _ in 0..8 {
        let node = node.clone();
        let requests = requests.clone();
        thread::spawn(move || {
            loop {
                let Ok(stream) = requests.lock().unwrap().recv() else {
                    return;
                };
                let _ = handle(&node, stream);
            }
        });
    }
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let _ = clients.try_send(stream);
        }
    });
    loop {
        let s = node.lan.snapshot();
        if s.id.is_empty()
            && let Some(err) = s.error
        {
            bail!("{err}")
        }
        events(&node, &tx);
        if !s.id.is_empty() {
            node.monitor.sample(&s, &node);
            let cfg = node.cfg.lock().unwrap().clone();
            if let Err(e) = node.jobs.lock().unwrap().tick(&node.lan, &s, &cfg) {
                eprintln!("queue: {e}");
            }
        }
        node.maybe_restart(&s)?;
        thread::sleep(Duration::from_millis(120));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn check_invites() {
        let cfg: Config =
            toml::from_str(include_str!("../../../config/client.example.toml")).unwrap();
        let id = "a".repeat(64);
        let me = "b".repeat(64);
        let url = format!(
            "abox://pair/2?id={id}&direct=example.org%3A17890&ticket={}&until={}",
            "0".repeat(64),
            now() + 200_000
        );
        assert_eq!(
            invitation(&url, &me, &cfg).unwrap()["route"]["addresses"][0],
            "example.org:17890"
        );
        assert!(invitation(&url, &id, &cfg).is_err());
        assert!(invitation(&format!("{url}&until=0"), &me, &cfg).is_err());
        assert!(invitation(&url.replace("direct=", "relay="), &me, &cfg).is_err());
        assert!(invitation(&format!("{}=0", url.rsplit_once('=').unwrap().0), &me, &cfg).is_err());
    }
}
