//! ABT1: offer, approval, bounded manifest, per-file verified offsets, concatenated tails, commit.
use super::*;
use std::collections::HashSet;

pub(in crate::lan) const TREE: &[u8; 4] = b"ABT1";
const ENTRIES: usize = 20_000;
const MAX_FRAME: usize = 8 << 20;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Progress {
    pub count: usize,
    pub completed: usize,
    pub current: String,
    pub conflict: bool,
    pub replaces: String,
}
#[derive(Serialize, Deserialize)]
struct Header {
    name: String,
    size: u64,
    count: usize,
    digest: String,
}
#[derive(Serialize, Deserialize)]
struct Entry {
    path: String,
    dir: bool,
    size: u64,
    chunks: Vec<String>,
}

fn validate(entries: &[Entry], h: &Header) -> Result<()> {
    ensure!(entries.len() <= ENTRIES);
    let mut paths = HashSet::new();
    let mut dirs = HashSet::new();
    let (mut count, mut size) = (0, 0u64);
    for e in entries {
        ensure!(
            e.path.len() <= 2048 && e.path.split('/').count() <= 64 && e.path.split('/').all(valid),
            "目录路径无效"
        );
        if let Some((parent, _)) = e.path.rsplit_once('/') {
            ensure!(dirs.contains(parent), "缺少父目录");
        }
        ensure!(paths.insert(e.path.to_lowercase()), "目录存在大小写冲突");
        if e.dir {
            dirs.insert(e.path.as_str());
            ensure!(e.size == 0);
        } else {
            count += 1;
        }
        ensure!(e.size <= LIMIT && e.chunks.len() == e.size.div_ceil(CHUNK as u64) as usize);
        for c in &e.chunks {
            blake3::Hash::from_hex(c)?;
        }
        size = size.checked_add(e.size).context("目录过大")?;
    }
    ensure!(
        count == h.count && size == h.size && size <= LIMIT,
        "目录大小或数量不符"
    );
    Ok(())
}

fn walk(root: &Path, path: &Path, entries: &mut Vec<Entry>, depth: usize) -> Result<()> {
    ensure!(depth <= 64);
    let mut children = fs::read_dir(path)?.collect::<std::io::Result<Vec<_>>>()?;
    children.sort_by_key(|e| e.file_name());
    for child in children {
        let p = child.path();
        let m = p.symlink_metadata()?;
        ensure!(m.is_dir() || m.is_file(), "不发送符号链接或特殊文件");
        ensure!(entries.len() < ENTRIES, "最多 20000 个目录项");
        entries.push(Entry {
            path: p
                .strip_prefix(root)?
                .to_str()
                .context("文件名编码无效")?
                .replace(std::path::MAIN_SEPARATOR, "/"),
            dir: m.is_dir(),
            size: if m.is_dir() { 0 } else { m.len() },
            chunks: vec![],
        });
        if m.is_dir() {
            walk(root, &p, entries, depth + 1)?;
        }
    }
    Ok(())
}
async fn frame(rx: &mut RecvStream, max: usize) -> Result<Vec<u8>> {
    let mut b = [0; 4];
    timeout(IDLE, rx.read_exact(&mut b)).await??;
    let n = u32::from_be_bytes(b) as usize;
    ensure!((1..=max).contains(&n));
    let mut data = vec![0; n];
    timeout(DECISION, rx.read_exact(&mut data)).await??;
    Ok(data)
}
async fn write_frame(tx: &mut SendStream, data: &[u8]) -> Result<()> {
    timeout(IDLE, tx.write_all(&(data.len() as u32).to_be_bytes())).await??;
    timeout(DECISION, tx.write_all(data)).await??;
    Ok(())
}
fn offsets_ok(entries: &[Entry], offsets: &[u64]) -> bool {
    entries.len() == offsets.len()
        && entries
            .iter()
            .zip(offsets)
            .all(|(e, n)| *n == e.size || (*n < e.size && n.is_multiple_of(CHUNK as u64)))
}
impl Job {
    fn tree_step(&self, completed: usize, current: &str) {
        self.edit(|i| {
            if let Some(p) = i.view.tree.as_mut() {
                p.completed = completed;
                p.current = current.into();
            }
        });
    }
}
impl Files {
    pub(in crate::lan) async fn send_tree(
        &self,
        conn: Connection,
        path: PathBuf,
        name: String,
        streams: Option<(SendStream, RecvStream)>,
    ) -> Result<()> {
        let mut job = self.begin(conn.remote_id(), name.clone(), 0, None)?;
        let (stop, stopped) = oneshot::channel();
        job.edit(|i| {
            i.response = Some(stop);
            i.view.token = path.file_name().unwrap().to_string_lossy().into_owned();
            i.view.tree = Some(Progress::default());
            i.view.protocol = 4;
        });
        let run = async {
            let root = path.clone();
            let mut entries = tokio::task::spawn_blocking(move || {
                let mut rows = vec![];
                walk(&root, &root, &mut rows, 0)?;
                Ok::<_, anyhow::Error>(rows)
            })
            .await??;
            let count = entries.iter().filter(|e| !e.dir).count();
            let size = entries.iter().fold(0u64, |n, e| n.saturating_add(e.size));
            ensure!(size <= LIMIT, "目录超过 16 GiB");
            job.edit(|i| {
                i.view.size = size;
                i.view.tree.as_mut().unwrap().count = count;
            });
            let mut buf = vec![0; CHUNK];
            for e in entries.iter_mut().filter(|e| !e.dir) {
                job.tree_step(0, &e.path);
                let mut f = tokio::fs::File::open(path.join(&e.path)).await?;
                let mut left = e.size;
                while left > 0 {
                    let n = left.min(CHUNK as u64) as usize;
                    f.read_exact(&mut buf[..n]).await?;
                    e.chunks.push(blake3::hash(&buf[..n]).to_hex().to_string());
                    left -= n as u64;
                }
            }
            let data = serde_json::to_vec(&entries)?;
            ensure!(data.len() <= MAX_FRAME, "目录清单过大");
            let h = Header {
                name,
                size,
                count,
                digest: blake3::hash(&data).to_hex().to_string(),
            };
            validate(&entries, &h)?;
            let (mut tx, mut rx) = if let Some(pair) = streams {
                pair
            } else {
                let (mut tx, rx) = timeout(IDLE, conn.open_bi()).await??;
                tx.write_all(TREE).await?;
                (tx, rx)
            };
            write_frame(&mut tx, &serde_json::to_vec(&h)?).await?;
            job.tree_step(0, "");
            job.update("waiting", 0);
            let mut reply = [0];
            timeout(DECISION + IDLE, rx.read_exact(&mut reply))
                .await?
                .context("对端未确认目录传输")?;
            match reply[0] {
                0 => return Ok("rejected"),
                2 => return Ok("skipped"),
                1 => (),
                _ => bail!("无效的目录响应"),
            }
            write_frame(&mut tx, &data).await?;
            let offsets: Vec<u64> =
                serde_json::from_slice(&timeout(DECISION, frame(&mut rx, 512 << 10)).await??)?;
            ensure!(offsets_ok(&entries, &offsets), "无效的目录续传位置");
            let mut done = offsets.iter().sum::<u64>();
            job.start(4, done);
            tx.set_priority(-1)?;
            let mut completed = 0;
            for (e, offset) in entries.iter().zip(offsets) {
                if e.dir {
                    continue;
                }
                job.tree_step(completed, &e.path);
                if offset < e.size {
                    let mut f = tokio::fs::File::open(path.join(&e.path)).await?;
                    f.seek(std::io::SeekFrom::Start(offset)).await?;
                    let mut left = e.size - offset;
                    while left > 0 {
                        let n = left.min(BLOCK as u64) as usize;
                        f.read_exact(&mut buf[..n]).await?;
                        timeout(IDLE, tx.write_all(&buf[..n])).await??;
                        left -= n as u64;
                        done += n as u64;
                        job.update("transferring", done);
                    }
                }
                completed += 1;
            }
            tx.finish()?;
            job.tree_step(completed, "");
            job.update("verifying", done);
            ensure!(
                timeout(DECISION, rx.read_to_end(2)).await?? == b"OK",
                "目录未提交，请重试以补传失败文件"
            );
            Ok("complete")
        };
        let result = tokio::select! {v=run=>v,_=stopped=>Err(anyhow::anyhow!("已停止发送"))};
        job.finish(result);
        Ok(())
    }

    pub(in crate::lan) async fn receive_tree(
        &self,
        peer: EndpointId,
        mut tx: SendStream,
        mut rx: RecvStream,
        session: String,
        requested: Option<Requested<'_>>,
    ) -> Result<()> {
        let h: Header = serde_json::from_slice(&frame(&mut rx, 2048).await?)?;
        ensure!(h.count <= ENTRIES);
        if let Some(r) = &requested {
            ensure!(r.name == h.name && r.size == Some(h.size));
        }
        let digest = blake3::Hash::from_hex(&h.digest)?;
        let prior = self.snapshot().into_iter().find(|t| {
            t.incoming
                && t.tree.is_some()
                && t.status == "complete"
                && t.name.to_lowercase() == h.name.to_lowercase()
                && t.peer == peer.to_string()
                && self.root.join(&t.id).with_extension("tree").is_dir()
        });
        let (reply, decision) = oneshot::channel();
        let mut job = self.begin(peer, h.name.clone(), h.size, Some(reply))?;
        job.edit(|i| {
            i.view.session = session;
            i.view.protocol = 4;
            i.view.digest = h.digest.clone();
            i.view.tree = Some(Progress {
                count: h.count,
                conflict: prior.is_some(),
                ..Default::default()
            });
        });
        let run = async {
            let mode = if let Some(r) = requested {
                job.edit(|i| {
                    i.response.take();
                    i.view.status = "preparing".into();
                });
                let _ = r.notify.send(job.id.clone());
                1
            } else {
                tokio::select! {
                    r=timeout(DECISION,decision)=>r.context("目录邀请已过期")??,
                    _=tx.stopped()=>bail!("发送方已离开"),
                }
            };
            if mode == 0 || mode == 2 {
                tx.write_all(&[mode]).await?;
                tx.finish()?;
                return Ok(if mode == 0 { "rejected" } else { "skipped" });
            }
            tx.write_all(&[1]).await?;
            job.update("preparing", 0);
            let bytes = frame(&mut rx, MAX_FRAME).await?;
            ensure!(blake3::hash(&bytes) == digest, "清单校验失败");
            let entries: Vec<Entry> = serde_json::from_slice(&bytes)?;
            validate(&entries, &h)?;
            let key = blake3::hash(&serde_json::to_vec(&(
                peer.to_string(),
                &h.name,
                &h.digest,
            ))?)
            .to_hex();
            let parts = self.root.join(format!("{key}.treepart"));
            fs::create_dir_all(&parts)?;
            let mut buf = vec![0; CHUNK];
            let mut offsets = vec![0; entries.len()];
            let mut all_prior = prior.as_ref().is_some_and(|p| p.digest == h.digest);
            // Only private numeric slots are opened for writing. The remote paths are
            // materialized in a fresh directory with exclusive creation, never followed.
            for (index, e) in entries.iter().enumerate() {
                if e.dir {
                    continue;
                }
                job.tree_step(0, &e.path);
                let slot = parts.join(index.to_string());
                let hashes = e
                    .chunks
                    .iter()
                    .map(|s| blake3::Hash::from_hex(s).unwrap())
                    .flat_map(|h| *h.as_bytes())
                    .collect::<Vec<_>>();
                let mut matched = false;
                if let Some(old) = &prior {
                    let previous = self.root.join(&old.id).with_extension("tree").join(&e.path);
                    if let Ok(mut f) = tokio::fs::File::open(&previous).await
                        && f.metadata().await?.is_file()
                        && f.metadata().await?.len() == e.size
                        && verified_prefix(
                            &mut f,
                            &hashes,
                            e.size,
                            &mut buf,
                            &mut blake3::Hasher::new(),
                        )
                        .await?
                            == e.size
                    {
                        if slot.exists() {
                            fs::remove_file(&slot)?;
                        }
                        // Do not retain writable aliases to an existing receipt.
                        tokio::fs::copy(&previous, &slot).await?;
                        offsets[index] = e.size;
                        matched = true;
                    }
                }
                if !matched {
                    all_prior = false;
                    if let Ok(mut f) = tokio::fs::File::open(&slot).await {
                        offsets[index] = verified_prefix(
                            &mut f,
                            &hashes,
                            e.size,
                            &mut buf,
                            &mut blake3::Hasher::new(),
                        )
                        .await?;
                    }
                }
            }
            let mut done = offsets.iter().sum::<u64>();
            let spare = if cfg!(target_os = "android") {
                h.size
            } else {
                0
            };
            job.reserve(h.size - done + spare)?;
            write_frame(&mut tx, &serde_json::to_vec(&offsets)?).await?;
            job.start(4, done);
            let building = Cleanup(self.root.join(&job.id).with_extension("building"));
            fs::create_dir(&building.0)?;
            let mut completed = 0;
            let mut failed = Vec::new();
            for (index, (e, offset)) in entries.iter().zip(offsets).enumerate() {
                let dest = building.0.join(&e.path);
                if e.dir {
                    fs::create_dir(&dest)?;
                    continue;
                }
                job.tree_step(completed, &e.path);
                let slot = parts.join(index.to_string());
                if offset < e.size || !slot.exists() {
                    let mut file = tokio::fs::OpenOptions::new()
                        .create(true)
                        .write(true)
                        .truncate(false)
                        .open(&slot)
                        .await?;
                    file.set_len(offset).await?;
                    file.seek(std::io::SeekFrom::Start(offset)).await?;
                    let mut pos = offset;
                    let mut ok = true;
                    while pos < e.size {
                        let n = (e.size - pos).min(CHUNK as u64) as usize;
                        let mut read = 0;
                        while read < n {
                            let end = (read + BLOCK).min(n);
                            timeout(IDLE, rx.read_exact(&mut buf[read..end])).await??;
                            done += (end - read) as u64;
                            read = end;
                            job.update("transferring", done);
                        }
                        if blake3::hash(&buf[..n]).to_hex().as_str()
                            != e.chunks[pos as usize / CHUNK]
                        {
                            ok = false;
                        }
                        if ok {
                            file.write_all(&buf[..n]).await?;
                        }
                        pos += n as u64;
                    }
                    file.flush().await?;
                    if !ok {
                        failed.push(e.path.clone());
                        continue;
                    }
                }
                ensure!(slot.metadata()?.len() == e.size);
                if fs::hard_link(&slot, &dest).is_err() {
                    // Android app storage can deny link(2). Reserve without following
                    // aliases or overwriting a case/normalization collision.
                    fs::File::create_new(&dest)
                        .with_context(|| format!("目录项冲突 {}", e.path))?;
                    let copied = tokio::fs::copy(&slot, &dest)
                        .await
                        .with_context(|| format!("无法还原 {}", e.path))?;
                    ensure!(copied == e.size, "收件副本不完整");
                }
                completed += 1;
            }
            ensure!(timeout(IDLE, rx.read_to_end(0)).await??.is_empty());
            if !failed.is_empty() {
                bail!("{} 个文件校验失败，首项 {}", failed.len(), failed[0]);
            }
            job.tree_step(completed, "");
            job.update("verifying", done);
            job.stop_meter();
            if all_prior {
                let _ = fs::remove_dir_all(parts);
                return Ok("duplicate");
            }
            if let Some(old) = &prior {
                if mode == 3 {
                    job.edit(|i| i.view.tree.as_mut().unwrap().replaces = old.id.clone());
                } else {
                    let views = self.snapshot();
                    let name = numbered(&h.name, |n| {
                        views.iter().any(|t| {
                            t.peer == old.peer
                                && t.incoming
                                && t.name.to_lowercase() == n.to_lowercase()
                        })
                    })?;
                    job.edit(|i| i.view.name = name);
                }
            }
            let mut view = job.view();
            view.status = "complete".into();
            view.session.clear();
            let path = self.root.join(&job.id);
            let meta = prepare_receipt(&path, &view)?;
            fs::rename(&building.0, path.with_extension("tree"))?;
            if let Err(e) = fs::rename(&meta.0, path.with_extension("json")) {
                let _ = fs::remove_dir_all(path.with_extension("tree"));
                return Err(e.into());
            }
            let _ = fs::remove_dir_all(parts);
            if mode == 3
                && let Some(old) = prior
            {
                let path = self.root.join(&old.id);
                if fs::remove_file(path.with_extension("json")).is_ok() {
                    let _ = fs::remove_dir_all(path.with_extension("tree"));
                    self.items.lock().unwrap().retain(|i| i.view.id != old.id);
                }
            }
            Ok("complete")
        }
        .await;
        let ok = matches!(run, Ok("complete" | "duplicate"));
        job.finish(run);
        if ok {
            tx.write_all(b"OK").await?;
            tx.finish()?;
        }
        Ok(())
    }
}
fn numbered(name: &str, taken: impl Fn(&str) -> bool) -> Result<String> {
    for n in 2..=10000 {
        let tail = format!(" ({n})");
        let mut base = name.to_string();
        while base.len() + tail.len() > 240 {
            base.pop();
        }
        let value = base + &tail;
        if !taken(&value) {
            return Ok(value);
        }
    }
    bail!("同名目录过多")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reject_nested_traversal_collisions_and_forged_offsets() {
        let h = Header {
            name: "tree".into(),
            size: 0,
            count: 0,
            digest: String::new(),
        };
        let dir = |p: &str| Entry {
            path: p.into(),
            dir: true,
            size: 0,
            chunks: vec![],
        };
        for bad in [
            "../a", "/tmp", "a//b", "a/..", "a/b/c", "a\\b", "a:", "A", "a/./b",
        ] {
            assert!(validate(&[dir("a"), dir(bad)], &h).is_err(), "{bad}");
        }
        assert!(validate(&[dir("a"), dir("a/中文")], &h).is_ok());
        let file = Entry {
            dir: false,
            size: CHUNK as u64 + 2,
            ..dir("x")
        };
        let entries = [file];
        assert!(offsets_ok(&entries, &[CHUNK as u64]));
        assert!(!offsets_ok(&entries, &[1]));
        assert!(!offsets_ok(&entries, &[CHUNK as u64 + 3]));
        assert!(!offsets_ok(&entries, &[]));
        assert_eq!(numbered("目录", |n| n == "目录 (2)").unwrap(), "目录 (3)");
    }
}
