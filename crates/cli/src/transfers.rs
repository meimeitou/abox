use crate::{
    config::{Config, is_id, write_new},
    daemon::{Node, token},
};
use abox_core::lan::{Lan, Snapshot};
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashSet},
    fs::{self, File},
    io,
    path::PathBuf,
    time::{Duration, Instant},
};

#[derive(Serialize, Deserialize)]
struct Job {
    peer: String,
    name: String,
    #[serde(skip)]
    retry: Option<Instant>,
    #[serde(skip)]
    attempt: String,
    #[serde(skip)]
    failures: u32,
}

pub struct Queue {
    jobs: BTreeMap<String, Job>,
    dir: PathBuf,
    inbox: PathBuf,
    receipts: PathBuf,
    exported: HashSet<String>,
}

fn batch(id: &str) -> String {
    format!(
        "{}-{}-{}-{}-{}",
        &id[..8],
        &id[8..12],
        &id[12..16],
        &id[16..20],
        &id[20..]
    )
}

pub fn stage(node: &Node, peer: String, file: PathBuf) -> Result<Value> {
    let name = file
        .file_name()
        .and_then(|s| s.to_str())
        .context("invalid file name")?
        .to_owned();
    ensure!(
        file.is_absolute()
            && file.symlink_metadata()?.is_file()
            && !file.starts_with(&node.cfg.lock().unwrap().state_dir),
        "expected a regular file outside private state"
    );
    ensure!(
        name.len() <= 240
            && !name.trim().is_empty()
            && !name.contains([':', '\\'])
            && !name.chars().any(char::is_control),
        "invalid file name"
    );
    stage_handle(node, peer, name, File::open(file)?, || true)
}

pub fn stage_handle(
    node: &Node,
    peer: String,
    name: String,
    mut src: File,
    check: impl Fn() -> bool,
) -> Result<Value> {
    ensure!(src.metadata()?.is_file());
    let id = token();
    let dir = node.jobs.lock().unwrap().dir.join(batch(&id));
    fs::create_dir(&dir)?;
    let job = Job {
        peer,
        name,
        retry: None,
        attempt: String::new(),
        failures: 0,
    };
    let result = (|| -> Result<()> {
        let size = src.metadata()?.len();
        ensure!(size <= 16 << 30, "maximum 16 GiB");
        let mut dest = File::create_new(dir.join(&id))?;
        ensure!(io::copy(&mut src, &mut dest)? == size, "file changed");
        dest.sync_all()?;
        ensure!(check(), "share revoked");
        let mut queue = node.jobs.lock().unwrap();
        ensure!(
            node.lan
                .snapshot()
                .devices
                .iter()
                .any(|p| p.id == job.peer && p.trusted),
            "device removed"
        );
        write_new(&dir.join("new"), &serde_json::to_vec(&job)?)?;
        fs::rename(dir.join("new"), dir.join("job"))?;
        File::open(&dir)?.sync_all()?;
        queue.jobs.insert(id.clone(), job);
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(dir);
    }
    result?;
    Ok(json!({"queued":id}))
}

impl Queue {
    pub fn load(cfg: &Config) -> Result<Self> {
        let mut queue = Queue {
            dir: cfg.state_dir.join("ShareQueue"),
            jobs: BTreeMap::new(),
            inbox: cfg.state_dir.join("inbox"),
            receipts: cfg.lan().join("inbox"),
            exported: HashSet::new(),
        };
        for d in [&queue.dir, &queue.inbox, &cfg.lan().join("outbox")] {
            fs::create_dir_all(d)?;
        }
        for entry in fs::read_dir(&queue.dir)? {
            let entry = entry?;
            let name = entry.file_name().to_string_lossy().to_string();
            let id = name.replace('-', "");
            if id.len() != 32
                || !id.bytes().all(|c| c.is_ascii_hexdigit())
                || name != batch(&id)
                || !entry.file_type()?.is_dir()
            {
                continue;
            }
            let path = entry.path();
            if !path.join("job").exists() {
                fs::remove_dir_all(path)?;
                continue;
            }
            let job: Job = serde_json::from_slice(&fs::read(path.join("job"))?)?;
            ensure!(
                is_id(&job.peer) && path.join(&id).symlink_metadata()?.is_file(),
                "damaged queued file"
            );
            queue.jobs.insert(id, job);
        }
        Ok(queue)
    }

    pub fn list(&self) -> Value {
        json!(self.jobs)
    }

    pub fn cancel(&mut self, id: &str) -> Result<()> {
        ensure!(self.jobs.contains_key(id), "unknown job");
        let dir = self.dir.join(batch(id));
        fs::remove_file(dir.join("job"))?;
        self.jobs.remove(id);
        fs::remove_dir_all(dir)?;
        Ok(())
    }
    pub fn forget(&mut self, peer: &str) -> Result<()> {
        let ids: Vec<_> = self
            .jobs
            .iter()
            .filter(|(_, j)| j.peer == peer)
            .map(|(id, _)| id.clone())
            .collect();
        for id in ids {
            self.cancel(&id)?
        }
        Ok(())
    }
    pub fn tick(&mut self, lan: &Lan, s: &Snapshot, cfg: &Config) -> Result<()> {
        for t in s.transfers.iter().filter(|t| t.incoming) {
            if t.status == "waiting" && t.tree.is_none() {
                let allow = cfg.receive
                    && !cfg.management.blocked.contains(&t.peer)
                    && s.devices
                        .iter()
                        .any(|p| p.id == t.peer && p.trusted && p.connected);
                lan.respond_mode(t.id.clone(), u8::from(allow))?;
            }
            if t.status == "complete" && t.tree.is_none() && !self.exported.contains(&t.id) {
                // Each authenticated receipt owns its own directory. Never overwrite a file.
                let dir = self.inbox.join(&t.id);
                fs::create_dir_all(&dir)?;
                let target = dir.join(&t.name);
                if !target.exists() {
                    fs::hard_link(self.receipts.join(format!("{}.data", t.id)), target)?;
                }
                self.exported.insert(t.id.clone());
            }
        }
        let mut done = vec![];
        let mut busy = HashSet::new();
        for (id, job) in &mut self.jobs {
            if !job.attempt.is_empty() {
                if let Some(t) = s
                    .transfers
                    .iter()
                    .find(|t| !t.incoming && t.token == job.attempt)
                {
                    match t.status.as_str() {
                        "complete" | "rejected" | "duplicate" => {
                            done.push(id.clone());
                            continue;
                        }
                        "failed" => {
                            job.failures += 1;
                            job.retry = Some(
                                Instant::now() + Duration::from_secs(1 << job.failures.min(6)),
                            );
                            job.attempt.clear();
                        }
                        _ => {
                            busy.insert(job.peer.clone());
                            continue;
                        }
                    }
                } else if job.retry.is_some_and(|at| at > Instant::now()) {
                    busy.insert(job.peer.clone());
                    continue;
                }
            }
        }
        for id in done {
            self.cancel(&id)?;
        }
        if cfg.management.paused {
            return Ok(());
        }
        for (id, job) in &mut self.jobs {
            if busy.len() >= 3 {
                break;
            }
            if !s
                .devices
                .iter()
                .any(|p| p.id == job.peer && p.connected && p.trusted)
                || job.retry.is_some_and(|at| at > Instant::now())
                || !busy.insert(job.peer.clone())
            {
                continue;
            }
            let attempt = token();
            lan.send_queued_file(
                &job.peer,
                attempt.clone(),
                job.name.clone(),
                &format!("{}/{id}", batch(id)),
            )?;
            job.attempt = attempt;
            job.retry = Some(Instant::now() + Duration::from_secs(10));
        }
        Ok(())
    }
}
