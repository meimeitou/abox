//! A single verified receipt shared by authorized DIR1 pulls for the same content.
//! Only the digest and length identify the sparse staging file. No remote path or
//! persisted progress counter is ever trusted when resuming.
use super::*;
use std::{collections::BTreeMap, sync::Weak};
use tokio::sync::OnceCell;

type Shared = OnceCell<Download>;
pub(super) type Registry = Arc<Mutex<BTreeMap<String, Weak<Shared>>>>;
const END: u32 = u32::MAX;

fn length(size: u64, index: usize) -> usize {
    (size - index as u64 * CHUNK as u64).min(CHUNK as u64) as usize
}
fn staging_key(digest: &str, size: u64) -> String {
    blake3::hash(format!("abox-replica-v1/{digest}/{size}").as_bytes())
        .to_hex()
        .to_string()
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Slot {
    Missing,
    InFlight,
    Ready,
}
struct Progress {
    job: Job,
    slots: Vec<Slot>,
    done: u64,
    workers: u8,
}
pub(super) struct Download {
    hashes: Vec<u8>,
    path: PathBuf,
    state: Mutex<Progress>,
    committed: OnceCell<Transfer>,
}
struct Worker<'a> {
    download: &'a Download,
    claimed: Option<usize>,
    peer: String,
    buffered: u64,
}
impl Drop for Worker<'_> {
    fn drop(&mut self) {
        let mut s = self.download.state.lock().unwrap();
        if let Some(i) = self.claimed.take() {
            s.slots[i] = Slot::Missing;
        }
        s.workers -= 1;
        s.job.edit(|j| j.view.payload += self.buffered);
    }
}
impl Worker<'_> {
    fn claim(&mut self) -> Option<usize> {
        let mut s = self.download.state.lock().unwrap();
        let i = s.slots.iter().position(|v| *v == Slot::Missing)?;
        s.slots[i] = Slot::InFlight;
        self.claimed = Some(i);
        Some(i)
    }

    fn written(&mut self) {
        let i = self.claimed.take().unwrap();
        let mut s = self.download.state.lock().unwrap();
        s.slots[i] = Slot::Ready;
        s.done += self.buffered;
        s.job.edit(|j| {
            j.view.payload += self.buffered;
            *j.view.sources.entry(self.peer.clone()).or_default() += self.buffered;
        });
        self.buffered = 0;
        s.job.update("transferring", s.done);
    }
}

async fn scan(file: &mut tokio::fs::File, size: u64, hashes: &[u8]) -> Result<(Vec<Slot>, u64)> {
    let mut buf = vec![0; CHUNK];
    let available = file.metadata().await?.len();
    let mut slots = vec![Slot::Missing; hashes.len() / 32];
    let mut done = 0;
    for (i, h) in hashes.as_chunks::<32>().0.iter().enumerate() {
        let n = length(size, i);
        if i as u64 * CHUNK as u64 + n as u64 > available {
            break;
        }
        file.read_exact(&mut buf[..n]).await?;
        if blake3::hash(&buf[..n]).as_bytes() == h {
            slots[i] = Slot::Ready;
            done += n as u64;
        }
    }
    Ok((slots, done))
}

impl Download {
    fn join(&self, peer: EndpointId) -> Worker<'_> {
        let mut s = self.state.lock().unwrap();
        s.workers += 1;
        s.job
            .edit(|j| j.view.parallel = j.view.parallel.max(s.workers));
        Worker {
            download: self,
            claimed: None,
            peer: peer.to_string(),
            buffered: 0,
        }
    }
    async fn commit(&self, expected: blake3::Hash, size: u64) -> Result<Transfer> {
        let value = self
            .committed
            .get_or_try_init(|| async {
                {
                    let s = self.state.lock().unwrap();
                    ensure!(s.done == size);
                    s.job.update("verifying", size);
                }
                let mut f = tokio::fs::OpenOptions::new()
                    .read(true)
                    .write(true)
                    .open(&self.path)
                    .await?;
                ensure!(f.metadata().await?.len() == size);
                let mut hash = blake3::Hasher::new();
                let mut buf = vec![0; CHUNK];
                loop {
                    let n = f.read(&mut buf).await?;
                    if n == 0 {
                        break;
                    }
                    hash.update(&buf[..n]);
                }
                ensure!(hash.finalize() == expected, "整文件校验失败");
                f.sync_all().await?;
                drop(f);
                let mut s = self.state.lock().unwrap();
                let job = &mut s.job;
                job.stop_meter();
                let mut view = job.view();
                view.status = "complete".into();
                let base = job.files.root.join(&view.id);
                let meta = prepare_receipt(&base, &view)?;
                fs::rename(&self.path, base.with_extension("data"))?;
                if let Err(e) = fs::rename(&meta.0, base.with_extension("json")) {
                    let _ = fs::rename(base.with_extension("data"), &self.path);
                    return Err(e.into());
                }
                job.finish(Ok("complete"));
                Ok::<_, anyhow::Error>(view)
            })
            .await?;
        Ok(value.clone())
    }
}

impl Files {
    pub(in crate::lan) async fn serve_replica<F, Fut>(
        &self,
        peer: EndpointId,
        view: Transfer,
        mut tx: SendStream,
        mut rx: RecvStream,
        approve: F,
    ) -> Result<()>
    where
        F: Fn() -> Fut,
        Fut: Future<Output = Result<()>>,
    {
        let mut job = self.begin(peer, view.name, view.size, None)?;
        let (stop, stopped) = oneshot::channel();
        job.edit(|i| {
            i.response = Some(stop);
            i.view.digest = view.digest.clone();
        });
        let send = async {
            let mut file =
                tokio::fs::File::open(self.root.join(&view.id).with_extension("data")).await?;
            let mut buf = vec![0; CHUNK];
            let count = view.size.div_ceil(CHUNK as u64) as usize;
            let mut hashes = Vec::with_capacity(count * 32);
            let mut full = blake3::Hasher::new();
            tx.write_all(&[6]).await?;
            for i in 0..count {
                let block = &mut buf[..length(view.size, i)];
                file.read_exact(block).await?;
                full.update(block);
                hashes.extend_from_slice(blake3::hash(block).as_bytes());
            }
            ensure!(full.finalize() == blake3::Hash::from_hex(&view.digest)?);
            approve().await?;
            timeout(IDLE, tx.write_all(&hashes)).await??;
            job.start(4, 0);
            let mut served = vec![false; count];
            let mut bytes = 0;
            let mut requests = 0usize;
            loop {
                let mut index = [0; 4];
                timeout(IDLE, rx.read_exact(&mut index)).await??;
                let index = u32::from_be_bytes(index);
                if index == END {
                    break;
                }
                let i = index as usize;
                ensure!(i < count && !served[i]);
                if requests > 0 && requests.is_multiple_of(8) {
                    approve().await?;
                }
                requests += 1;
                served[i] = true;
                file.seek(std::io::SeekFrom::Start(i as u64 * CHUNK as u64))
                    .await?;
                let block = &mut buf[..length(view.size, i)];
                file.read_exact(block).await?;
                timeout(IDLE, tx.write_all(block)).await??;
                bytes += block.len() as u64;
                job.update("transferring", bytes);
            }
            tx.finish()?;
            Ok("complete")
        };
        let result = tokio::select! {r=send=>r,_=stopped=>Err(anyhow::anyhow!("已停止发送"))};
        job.finish(result);
        Ok(())
    }

    pub(in crate::lan) async fn receive_replica(
        &self,
        peer: EndpointId,
        path: &[String],
        size: u64,
        mut tx: SendStream,
        mut rx: RecvStream,
    ) -> Result<Transfer> {
        let digest = &path[0];
        let expected = blake3::Hash::from_hex(digest)?;
        let key = staging_key(digest, size);
        let pool = {
            let mut pools = self.replicas.lock().unwrap();
            pools.retain(|_, p| p.strong_count() > 0);
            if let Some(p) = pools.get(&key).and_then(Weak::upgrade) {
                p
            } else {
                let p = Arc::new(OnceCell::new());
                pools.insert(key.clone(), Arc::downgrade(&p));
                p
            }
        };
        let mut hashes = vec![0; size.div_ceil(CHUNK as u64) as usize * 32];
        timeout(Duration::from_secs(120), rx.read_exact(&mut hashes)).await??;
        let download = pool
            .get_or_try_init(|| async {
                let job = self.begin(peer, path[1].clone(), size, Some(oneshot::channel().0))?;
                job.edit(|j| {
                    j.response.take();
                    j.view.digest = digest.clone();
                    j.view.status = "preparing".into();
                });
                let part = self.root.join(&key).with_extension("resume");
                if let Ok(m) = part.symlink_metadata() {
                    ensure!(m.is_file());
                }
                let mut file = tokio::fs::OpenOptions::new()
                    .read(true)
                    .write(true)
                    .create(true)
                    .truncate(false)
                    .open(&part)
                    .await?;
                let (slots, done) = scan(&mut file, size, &hashes).await?;
                job.reserve(size - done)?;
                file.set_len(size).await?;
                job.start(4, done);
                Ok::<_, anyhow::Error>(Download {
                    hashes: hashes.clone(),
                    path: part,
                    state: Mutex::new(Progress {
                        job,
                        slots,
                        done,
                        workers: 0,
                    }),
                    committed: OnceCell::new(),
                })
            })
            .await?;
        ensure!(hashes == download.hashes, "来源块清单不一致");
        if let Some(v) = download.committed.get() {
            tx.write_all(&END.to_be_bytes()).await?;
            tx.finish()?;
            return Ok(v.clone());
        }
        let mut worker = download.join(peer);
        let mut buf = vec![0; CHUNK];
        let mut file = tokio::fs::OpenOptions::new()
            .write(true)
            .open(&download.path)
            .await?;
        loop {
            let Some(i) = worker.claim() else {
                if download.state.lock().unwrap().done == size {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(40)).await;
                continue;
            };
            timeout(IDLE, tx.write_all(&(i as u32).to_be_bytes())).await??;
            let n = length(size, i);
            let mut pos = 0;
            while pos < n {
                let got = timeout(IDLE, rx.read(&mut buf[pos..n]))
                    .await??
                    .context("块未收完")?;
                worker.buffered += got as u64;
                pos += got;
            }
            ensure!(
                blake3::hash(&buf[..n]).as_bytes() == &hashes[i * 32..][..32],
                "文件块校验失败"
            );
            file.seek(std::io::SeekFrom::Start(i as u64 * CHUNK as u64))
                .await?;
            file.write_all(&buf[..n]).await?;
            file.flush().await?;
            worker.written();
        }
        drop(file);
        let receipt = download.commit(expected, size).await?;
        let _ = timeout(IDLE, tx.write_all(&END.to_be_bytes())).await;
        let _ = tx.finish();
        Ok(receipt)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn restart_skips_verified_islands_and_repairs_corruption() -> Result<()> {
        let temp = Cleanup(std::env::temp_dir().join(SecretKey::generate().public().to_string()));
        let mut body = vec![7; CHUNK * 2 + 631];
        let manifest: Vec<_> = body
            .chunks(CHUNK)
            .flat_map(|b| *blake3::hash(b).as_bytes())
            .collect();
        body[CHUNK + 1] = 0;
        fs::write(&temp.0, &body)?;
        let (slots, done) = scan(
            &mut tokio::fs::File::open(&temp.0).await?,
            body.len() as u64,
            &manifest,
        )
        .await?;
        assert_eq!(slots, [Slot::Ready, Slot::Missing, Slot::Ready]);
        assert_eq!(done, CHUNK as u64 + 631);
        fs::write(&temp.0, &body[..CHUNK + 321])?;
        let (_, done) = scan(
            &mut tokio::fs::File::open(&temp.0).await?,
            body.len() as u64,
            &manifest,
        )
        .await?;
        assert_eq!(done, CHUNK as u64);
        Ok(())
    }
    #[test]
    fn disconnect_releases_only_inflight_block() -> Result<()> {
        let temp = Cleanup(std::env::temp_dir().join(SecretKey::generate().public().to_string()));
        let files = Files::new(&temp.0)?;
        let a = SecretKey::generate().public();
        let b = SecretKey::generate().public();
        let job = files.begin(
            a,
            "test.bin".into(),
            CHUNK as u64 * 2,
            Some(oneshot::channel().0),
        )?;
        let d = Download {
            hashes: vec![],
            path: temp.0.clone(),
            state: Mutex::new(Progress {
                job,
                slots: vec![Slot::Missing; 2],
                done: 0,
                workers: 0,
            }),
            committed: OnceCell::new(),
        };
        let mut first = d.join(a);
        let mut second = d.join(b);
        assert_eq!(first.claim(), Some(0));
        assert_eq!(second.claim(), Some(1));
        first.buffered = 631;
        second.buffered = CHUNK as u64;
        second.written();
        drop(first);
        assert_eq!(second.claim(), Some(0));
        second.buffered = CHUNK as u64;
        second.written();
        assert!(second.claim().is_none());
        let v = files.snapshot().pop().unwrap();
        assert_eq!(v.payload, 2 * CHUNK as u64 + 631);
        assert_eq!(v.done, 2 * CHUNK as u64);
        assert_eq!(v.parallel, 2);
        Ok(())
    }
}
