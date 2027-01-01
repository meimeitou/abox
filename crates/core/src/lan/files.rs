//! One approved file or folder per QUIC stream. Local identities are generated here.
mod replicas;
pub mod storage;
mod tree;
use anyhow::{Context, Result, bail, ensure};
use iroh::{
    EndpointId, SecretKey,
    endpoint::{Connection, RecvStream, SendStream},
};
use serde::{Deserialize, Serialize};
use std::{
    fs,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::{
    io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt},
    sync::{oneshot, watch},
    time::timeout,
};
pub(super) use tree::TREE;

const IDLE: Duration = Duration::from_secs(45);
const DECISION: Duration = Duration::from_secs(120);
const CHUNK: usize = 4 * 1024 * 1024;
const BLOCK: usize = 128 * 1024;
const LIMIT: u64 = 16 * 1024 * 1024 * 1024;
pub(super) const MAGIC: &[u8; 4] = b"ABF3";

// A requested transfer may still be computing the file and chunk hashes
// when the catalog signals a binary response. Only extend this first read.
fn offer_wait(size: Option<u64>) -> Duration {
    let bytes = size.unwrap_or(0).min(LIMIT);
    IDLE.max(Duration::from_secs(bytes.div_ceil(64 << 20)))
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Offer {
    name: String,
    size: u64,
    hash: String,
}

#[derive(Clone, Serialize, Deserialize, Debug)]
pub struct Transfer {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub session: String,
    pub id: String,
    pub peer: String,
    pub name: String,
    pub size: u64,
    pub done: u64,
    pub resumed: u64,
    pub digest: String,
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub sources: std::collections::BTreeMap<String, u64>,
    pub payload: u64,
    pub parallel: u8,
    pub token: String,
    pub protocol: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tree: Option<tree::Progress>,
    pub bytes_per_sec: u64,
    pub elapsed_ms: u64,
    pub incoming: bool,
    pub status: String,
    pub error: Option<String>,
}

pub(in crate::lan) struct Requested<'a> {
    pub task_resume: bool,
    pub name: &'a str,
    pub digest: Option<&'a str>,
    pub size: Option<u64>,
    pub notify: oneshot::Sender<String>,
}
struct Item {
    reserved: u64,
    view: Transfer,
    meter: Option<Meter>,
    response: Option<oneshot::Sender<u8>>,
}
#[derive(Clone)]
pub(super) struct Files {
    pub(super) root: PathBuf,
    items: Arc<Mutex<Vec<Item>>>,
    replicas: replicas::Registry,
}

pub(super) fn valid(name: &str) -> bool {
    !name.trim().is_empty()
        && name.len() <= 240
        && !matches!(name, "." | "..")
        && !name.contains(['/', '\\', ':'])
        && !name
            .chars()
            .any(|c| c.is_control() || matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}'))
}

// The payload and its receipt have different names. A process can exit
// between renames. Only a completely written intent may publish a receipt.
fn prepare_receipt(base: &Path, view: &Transfer) -> Result<Cleanup> {
    let scratch = Cleanup(base.with_extension("tmp"));
    let intent = Cleanup(base.with_extension("pending"));
    fs::write(&scratch.0, serde_json::to_vec(view)?)?;
    fs::rename(&scratch.0, &intent.0)?;
    Ok(intent)
}

fn recover_receipts(root: &Path) -> Result<()> {
    for entry in fs::read_dir(root)? {
        let path = entry?.path();
        if path.extension().is_none_or(|e| e != "pending") || !path.symlink_metadata()?.is_file() {
            continue;
        }
        let view: Transfer = serde_json::from_slice(&fs::read(&path)?)?;
        ensure!(
            view.id.len() == 64
                && view.id.bytes().all(|c| c.is_ascii_hexdigit())
                && path.file_stem().is_some_and(|n| n == view.id.as_str())
                && view.incoming
                && view.status == "complete"
                && valid(&view.name),
            "收件记录需要核对"
        );
        let payload = path.with_extension(if view.tree.is_some() { "tree" } else { "data" });
        if !payload.try_exists()? {
            // Commit did not start. Leave the verified partial for the next offer.
            fs::remove_file(path)?;
            continue;
        }
        let meta = payload.symlink_metadata()?;
        if view.tree.is_none() {
            ensure!(
                meta.is_file() && meta.len() == view.size,
                "待恢复文件大小异常"
            );
            let mut hash = blake3::Hasher::new();
            hash.update_reader(fs::File::open(&payload)?)?;
            ensure!(
                hash.finalize().to_hex().as_str() == view.digest,
                "待恢复文件内容已变化"
            );
        } else {
            // The completed directory is atomically renamed only after verification.
            ensure!(meta.is_dir(), "待恢复目录异常");
        }
        let receipt = path.with_extension("json");
        ensure!(!receipt.try_exists()?, "存在冲突的收件记录");
        fs::rename(path, receipt)?;
    }
    Ok(())
}

impl Files {
    pub fn new(dir: &Path) -> Result<Self> {
        let root = dir.join("inbox");
        fs::create_dir_all(dir.join("shared"))?;
        fs::create_dir_all(&root)?;
        recover_receipts(&root)?;
        let mut items = vec![];
        for entry in fs::read_dir(&root)? {
            let path = entry?.path();
            if path.extension().is_none_or(|e| e != "json") {
                continue;
            }
            if let Ok(view) = serde_json::from_slice::<Transfer>(&fs::read(&path)?)
                && view.incoming
                && view.status == "complete"
                && valid(&view.name)
                && view.id.len() == 64
                && view.id.bytes().all(|c| c.is_ascii_hexdigit())
                && path.file_stem().is_some_and(|n| n == view.id.as_str())
                && (if view.tree.is_some() {
                    path.with_extension("tree").is_dir()
                } else {
                    path.with_extension("data").is_file()
                })
            {
                items.push(Item {
                    reserved: 0,
                    view,
                    meter: None,
                    response: None,
                });
            }
        }
        Ok(Self {
            root,
            items: Arc::new(Mutex::new(items)),
            replicas: Default::default(),
        })
    }
    pub fn snapshot(&self) -> Vec<Transfer> {
        self.items
            .lock()
            .unwrap()
            .iter()
            .rev()
            .map(|i| {
                let mut view = i.view.clone();
                if let Some(m) = &i.meter {
                    view.elapsed_ms = m.start.elapsed().as_millis() as u64;
                    if m.last.elapsed() >= Duration::from_secs(2) {
                        view.bytes_per_sec = 0;
                    }
                }
                view
            })
            .collect()
    }
    pub fn respond(&self, id: &str, yes: u8) -> bool {
        self.items
            .lock()
            .unwrap()
            .iter_mut()
            .find(|i| i.view.id == id)
            .and_then(|i| i.response.take())
            .is_some_and(|tx| tx.send(yes).is_ok())
    }
    fn begin(
        &self,
        peer: EndpointId,
        name: String,
        size: u64,
        response: Option<oneshot::Sender<u8>>,
    ) -> Result<Job> {
        ensure!(valid(&name) && size <= LIMIT, "无效文件名或超过 16 GiB");
        let mut items = self.items.lock().unwrap();
        let incoming = response.is_some();
        let peer_id = peer.to_string();
        let mut total = 0;
        let mut same = 0;
        for i in items.iter().filter(|i| {
            i.view.incoming == incoming
                && matches!(
                    i.view.status.as_str(),
                    "preparing" | "waiting" | "transferring" | "verifying"
                )
        }) {
            total += 1;
            if i.view.peer == peer_id {
                same += 1;
                ensure!(
                    i.view.name.to_lowercase() != name.to_lowercase(),
                    "同名任务正在传输"
                );
            }
        }
        ensure!(total < 3 && same < 2, "并发任务已满，请稍后重试");
        let id = SecretKey::generate().public().to_string();
        let view = Transfer {
            session: String::new(),
            id: id.clone(),
            peer: peer.to_string(),
            name,
            size,
            done: 0,
            resumed: 0,
            digest: String::new(),
            sources: Default::default(),
            payload: 0,
            parallel: 0,
            token: String::new(),
            protocol: 0,
            tree: None,
            bytes_per_sec: 0,
            elapsed_ms: 0,
            incoming,
            status: if incoming { "waiting" } else { "preparing" }.into(),
            error: None,
        };
        items.push(Item {
            reserved: 0,
            view,
            response,
            meter: None,
        });
        Ok(Job {
            _receiving: incoming.then(|| storage::Receiving::new(&self.root)),
            files: self.clone(),
            id,
            finished: false,
        })
    }

    pub async fn send(&self, conn: Connection, path: PathBuf, name: String) -> Result<()> {
        if path.symlink_metadata()?.is_dir() {
            return self.send_tree(conn, path, name, None).await;
        }
        let file = tokio::fs::File::open(&path)
            .await
            .context("无法读取所选文件")?;
        self.send_inner(
            conn,
            file,
            name,
            None,
            path.file_name().unwrap().to_string_lossy().into_owned(),
        )
        .await
    }
    pub(super) async fn send_on(
        &self,
        conn: Connection,
        file: tokio::fs::File,
        name: String,
        streams: Option<(SendStream, RecvStream)>,
    ) -> Result<()> {
        self.send_inner(conn, file, name, streams, String::new())
            .await
    }
    pub(super) async fn send_inner(
        &self,
        conn: Connection,
        mut file: tokio::fs::File,
        name: String,
        streams: Option<(SendStream, RecvStream)>,
        token: String,
    ) -> Result<()> {
        let meta = file.metadata().await?;
        ensure!(meta.is_file(), "请选择普通文件");
        let mut job = self.begin(conn.remote_id(), name.clone(), meta.len(), None)?;

        let (stop, stopped) = oneshot::channel();
        job.edit(|i| {
            i.response = Some(stop);
            i.view.token = token;
        });
        let run = async {
            let mut buf = vec![0; CHUNK];
            let mut hash = blake3::Hasher::new();
            let mut chunks = Vec::new();
            let mut left = meta.len();
            while left > 0 {
                let n = left.min(CHUNK as u64) as usize;
                file.read_exact(&mut buf[..n]).await?;
                hash.update(&buf[..n]);
                chunks.extend_from_slice(blake3::hash(&buf[..n]).as_bytes());
                left -= n as u64;
            }
            buf.truncate(BLOCK);
            file.rewind().await?;
            let digest = hash.finalize().to_hex().to_string();
            job.edit(|i| i.view.digest = digest.clone());
            let header = serde_json::to_vec(&Offer {
                name,
                size: meta.len(),
                hash: digest,
            })?;
            let (mut tx, mut rx) = if let Some(pair) = streams {
                pair
            } else {
                let (mut tx, rx) = timeout(IDLE, conn.open_bi()).await??;
                tx.write_all(MAGIC).await?;
                (tx, rx)
            };
            tx.write_all(&(header.len() as u32).to_be_bytes()).await?;
            tx.write_all(&header).await?;
            job.update("waiting", 0);
            let mut reply = [0];
            timeout(DECISION + IDLE, rx.read_exact(&mut reply))
                .await
                .context("等待接收超时")??;
            if reply == [0] {
                return Ok("rejected");
            }
            ensure!(reply == [4], "对端未确认分块传输");
            let offset = {
                timeout(IDLE, tx.write_all(&chunks)).await??;
                let mut frame = [0; 8];
                timeout(DECISION, rx.read_exact(&mut frame)).await??;
                let start = u64::from_be_bytes(frame);
                ensure!(
                    start <= meta.len()
                        && (start == meta.len() || start.is_multiple_of(CHUNK as u64)),
                    "无效续传位置"
                );
                file.seek(std::io::SeekFrom::Start(start)).await?;
                start
            };
            job.start(3, offset);
            tx.set_priority(-1)?;
            send_body(
                &conn,
                &mut file,
                &mut tx,
                &mut rx,
                &job,
                meta.len(),
                &mut buf,
            )
            .await?;
            job.update("verifying", meta.len());
            ensure!(
                timeout(IDLE, rx.read_to_end(2)).await?? == b"OK",
                "对端未确认完整性"
            );
            Ok("complete")
        };
        let result = tokio::select! { r=run=>r, _=stopped=>Err(anyhow::anyhow!("已停止发送")) };
        job.finish(result);
        Ok(())
    }

    pub async fn receive(
        &self,
        peer: EndpointId,
        mut tx: SendStream,
        mut rx: RecvStream,
        session: String,
        requested: Option<Requested<'_>>,
    ) -> Result<()> {
        let mut len = [0; 4];
        let wait = offer_wait(requested.as_ref().and_then(|r| r.size));
        timeout(wait, rx.read_exact(&mut len)).await??;
        let len = u32::from_be_bytes(len) as usize;
        ensure!((1..=2048).contains(&len));
        let mut header = vec![0; len];
        timeout(IDLE, rx.read_exact(&mut header)).await??;
        let offer: Offer = serde_json::from_slice(&header)?;
        let expected = blake3::Hash::from_hex(&offer.hash)?;
        if let Some(r) = &requested {
            ensure!(
                r.digest.is_none_or(|d| d == offer.hash),
                "文件摘要与索引不符"
            );
            ensure!(offer.name == r.name && r.size.is_none_or(|n| n == offer.size));
        }
        let (reply, decision) = oneshot::channel();
        let mut job = self.begin(peer, offer.name, offer.size, Some(reply))?;
        job.edit(|item| {
            item.view.session = session;
            if requested.is_some() {
                item.view.status = "preparing".into();
            }
        });
        let auto = requested.is_some();
        let resume = requested.as_ref().is_none_or(|r| r.task_resume);
        job.edit(|i| i.view.digest = expected.to_hex().to_string());
        if let Some(r) = requested {
            let _ = r.notify.send(job.id.clone());
            job.edit(|i| {
                i.response.take();
            });
        }
        let result = async {
            let accepted = auto
                || tokio::select! {
                    answer=timeout(DECISION,decision)=>answer.context("接收邀请已过期")?? == 1,
                    _=tx.stopped()=>bail!("发送方已离开"),
                };
            if !accepted {
                tx.write_all(&[0]).await?;
                tx.finish()?;
                return Ok("rejected");
            }
            let path = self.root.join(&job.id);
            // Only advertise offsets after approval. Bind partial files to the authenticated peer.
            let key = blake3::hash(&serde_json::to_vec(&(
                peer.to_string(),
                job.view().name,
                offer.size,
                &offer.hash,
            ))?)
            .to_hex();
            let part = if resume {
                self.root.join(format!("{key}.resume"))
            } else {
                path.with_extension("part")
            };
            let _temporary = (!resume).then(|| Cleanup(part.clone()));
            let mut hash = blake3::Hasher::new();
            let mut got = 0;
            let mut buf = vec![0; CHUNK];
            tx.write_all(&[4]).await?;
            let mut chunks = vec![0; offer.size.div_ceil(CHUNK as u64) as usize * 32];
            timeout(IDLE, rx.read_exact(&mut chunks)).await??;
            if resume {
                let view = job.view();
                let prior = self.snapshot().into_iter().find(|t| {
                    t.incoming
                        && t.status == "complete"
                        && t.peer == view.peer
                        && t.tree.is_none()
                        && t.name == view.name
                        && t.size == view.size
                        && t.digest == view.digest
                });
                // Pull tasks require an inbox receipt, not a duplicate status.
                if !auto
                    && let Some(t) = prior
                    && let Ok(mut old) =
                        tokio::fs::File::open(self.root.join(t.id).with_extension("data")).await
                    && old.metadata().await?.len() == offer.size
                {
                    let mut check = blake3::Hasher::new();
                    if verified_prefix(&mut old, &chunks, offer.size, &mut buf, &mut check).await?
                        == offer.size
                        && check.finalize() == expected
                    {
                        tx.write_all(&offer.size.to_be_bytes()).await?;
                        ensure!(timeout(IDLE, rx.read_to_end(0)).await??.is_empty());
                        job.start(3, offer.size);
                        return Ok("duplicate");
                    }
                }
            }
            let mut file = tokio::fs::OpenOptions::new()
                .read(true)
                .write(true)
                .create(true)
                .truncate(!resume)
                .open(&part)
                .await?;
            if resume {
                got = verified_prefix(&mut file, &chunks, offer.size, &mut buf, &mut hash).await?;
                file.set_len(got).await?;
                file.seek(std::io::SeekFrom::Start(got)).await?;
            }
            job.reserve(offer.size - got)?;
            tx.write_all(&got.to_be_bytes()).await?;
            job.start(3, got);
            let mut acked = got;
            let mut block_hash = blake3::Hasher::new();
            let mut last_ack = Instant::now();

            while got < offer.size {
                let cap = ((offer.size - got).min(BLOCK as u64) as usize)
                    .min(CHUNK - got as usize % CHUNK);
                let n = timeout(IDLE, rx.read(&mut buf[..cap]))
                    .await??
                    .context("发送方提前结束")?;
                hash.update(&buf[..n]);
                block_hash.update(&buf[..n]);
                let next = got + n as u64;
                if next == offer.size || next.is_multiple_of(CHUNK as u64) {
                    let pos = got as usize / CHUNK * 32;
                    ensure!(
                        block_hash.finalize().as_bytes() == &chunks[pos..pos + 32],
                        "分块校验失败"
                    );
                    block_hash.reset();
                }
                file.write_all(&buf[..n]).await?;
                got += n as u64;
                if got == offer.size
                    || got - acked >= BLOCK as u64
                    || last_ack.elapsed() >= Duration::from_millis(50)
                {
                    timeout(IDLE, tx.write_all(&got.to_be_bytes())).await??;
                    acked = got;
                    last_ack = Instant::now();
                }
                job.update("transferring", got);
            }
            job.update("verifying", got);
            ensure!(timeout(IDLE, rx.read_to_end(0)).await??.is_empty());
            ensure!(hash.finalize() == expected, "文件校验失败");
            file.flush().await?;
            file.sync_all().await?;
            drop(file);
            job.stop_meter();
            let mut view = job.view();
            view.status = "complete".into();
            view.session.clear();
            let metadata = prepare_receipt(&path, &view)?;
            fs::rename(&part, path.with_extension("data"))?;
            if let Err(e) = fs::rename(&metadata.0, path.with_extension("json")) {
                let _ = fs::remove_file(path.with_extension("data"));
                return Err(e.into());
            }
            Ok("complete")
        }
        .await;
        let complete = matches!(result, Ok("complete" | "duplicate"));
        job.finish(result);
        if complete {
            tx.write_all(b"OK").await?;
            tx.finish()?;
        }
        Ok(())
    }
}

async fn verified_prefix(
    file: &mut tokio::fs::File,
    chunks: &[u8],
    size: u64,
    buf: &mut [u8],
    hash: &mut blake3::Hasher,
) -> Result<u64> {
    let available = file.metadata().await?.len().min(size);
    let mut pos = 0;
    for digest in chunks.as_chunks::<32>().0 {
        let n = (size - pos).min(CHUNK as u64);
        if pos + n > available {
            break;
        }
        let bytes = &mut buf[..n as usize];
        file.read_exact(bytes).await?;
        if blake3::hash(bytes).as_bytes() != digest {
            break;
        }
        hash.update(bytes);
        pos += n;
    }
    Ok(pos)
}

// The ACK stream reports cumulative written offsets. Only the final OK means
// the receiver verified the digest and committed the file.
fn valid_ack(previous: u64, ack: u64, sent: u64) -> bool {
    previous < ack && ack <= sent
}

fn budget(rate: u64, rtt: Duration) -> u64 {
    (2.0 * rate as f64 * rtt.as_secs_f64()).clamp(256.0 * 1024.0, 4.0 * 1024.0 * 1024.0) as u64
}

async fn send_body(
    conn: &Connection,
    file: &mut tokio::fs::File,
    tx: &mut SendStream,
    rx: &mut RecvStream,
    job: &Job,
    size: u64,
    buf: &mut [u8],
) -> Result<()> {
    let start = job.view().resumed;
    let sent = AtomicU64::new(start);
    let (ack_tx, mut ack_rx) = watch::channel((start, 1024 * 1024u64));
    let writer = async {
        let mut pos = start;
        while pos < size {
            let (acked, limit) = *ack_rx.borrow_and_update();
            let credit = (acked + limit).saturating_sub(pos);
            if credit == 0 {
                timeout(IDLE, ack_rx.changed()).await??;
                continue;
            }
            let n = credit.min(size - pos).min(buf.len() as u64) as usize;
            file.read_exact(&mut buf[..n])
                .await
                .context("源文件已变化")?;
            // An ACK can arrive while QUIC is still accepting the rest of this block.
            let mut remaining = &buf[..n];
            while !remaining.is_empty() {
                let written = timeout(IDLE, tx.write(remaining)).await??;
                ensure!(written != 0, "发送流已关闭");
                pos += written as u64;
                sent.store(pos, Ordering::Relaxed);
                remaining = &remaining[written..];
            }
        }
        tx.finish()?;
        Ok::<_, anyhow::Error>(())
    };
    let reader = async {
        let mut previous = start;
        let mut window = 1024 * 1024;
        while previous < size {
            let mut frame = [0; 8];
            timeout(IDLE, rx.read_exact(&mut frame)).await??;
            let offset = u64::from_be_bytes(frame);
            ensure!(
                valid_ack(previous, offset, sent.load(Ordering::Relaxed)),
                "无效的累计确认"
            );
            previous = offset;
            job.update("transferring", offset);
            if let Some(rate) = job.rate_sample()
                && let Some(path) = conn.paths().iter().find(|p| p.is_selected())
            {
                window = budget(rate, path.rtt());
            }
            ack_tx.send_replace((offset, window));
        }
        Ok::<_, anyhow::Error>(())
    };
    tokio::try_join!(writer, reader)?;
    Ok(())
}

struct Meter {
    start: Instant,
    last: Instant,
    offset: u64,
}

#[cfg(unix)]
fn free_space(root: &Path) -> Result<u64> {
    use std::os::unix::ffi::OsStrExt;
    let path = std::ffi::CString::new(root.as_os_str().as_bytes())?;
    let mut stat = std::mem::MaybeUninit::uninit();
    // SAFETY: statvfs fills the output on success; path lives for the full call.
    if unsafe { libc::statvfs(path.as_ptr(), stat.as_mut_ptr()) } != 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let stat = unsafe { stat.assume_init() };
    let available = u128::from(stat.f_bavail) * u128::from(stat.f_frsize);
    Ok(available.min(u128::from(u64::MAX)) as u64)
}
#[cfg(not(unix))]
fn free_space(_: &Path) -> Result<u64> {
    Ok(u64::MAX)
}
pub(super) const NO_SPACE: &str = "接收目录空间不足";
fn check_space(root: &Path, size: u64) -> Result<()> {
    let required = size.checked_add(1024 * 1024).context(NO_SPACE)?;
    ensure!(free_space(root)? >= required, NO_SPACE);
    Ok(())
}

#[cfg(unix)]
#[test]
fn excessive_space_requests_report_the_same_receiver_error() {
    for bytes in [u64::MAX, u64::MAX - 2 * 1024 * 1024] {
        let err = check_space(Path::new("."), bytes).unwrap_err();
        assert_eq!(err.to_string(), NO_SPACE);
    }
}

pub(super) struct Cleanup(pub PathBuf);
impl Drop for Cleanup {
    fn drop(&mut self) {
        if self.0.symlink_metadata().is_ok_and(|m| m.is_dir()) {
            let _ = fs::remove_dir_all(&self.0);
        } else {
            let _ = fs::remove_file(&self.0);
        }
    }
}

struct Job {
    _receiving: Option<storage::Receiving>,
    files: Files,
    id: String,
    finished: bool,
}
impl Job {
    fn edit<T>(&self, f: impl FnOnce(&mut Item) -> T) -> T {
        let mut items = self.files.items.lock().unwrap();
        f(items.iter_mut().find(|i| i.view.id == self.id).unwrap())
    }
    fn view(&self) -> Transfer {
        self.edit(|i| i.view.clone())
    }
    fn reserve(&self, bytes: u64) -> Result<()> {
        let mut items = self.files.items.lock().unwrap();
        let pending = items.iter().map(|i| i.reserved).sum::<u64>();
        check_space(&self.files.root, pending + bytes)?;
        items
            .iter_mut()
            .find(|i| i.view.id == self.id)
            .unwrap()
            .reserved = bytes;
        Ok(())
    }
    fn start(&self, protocol: u8, offset: u64) {
        self.edit(|i| {
            let now = Instant::now();
            i.meter = Some(Meter {
                start: now,
                last: now,
                offset,
            });
            i.view.protocol = protocol;
            i.view.resumed = offset;
            i.view.done = offset;
            i.view.status = "transferring".into();
        });
    }
    fn rate_sample(&self) -> Option<u64> {
        self.edit(|i| (i.view.bytes_per_sec > 0).then_some(i.view.bytes_per_sec))
    }
    fn stop_meter(&self) {
        self.edit(|i| {
            if let Some(m) = i.meter.take() {
                let elapsed = m.start.elapsed();
                i.view.elapsed_ms = (elapsed.as_millis() as u64).max(1);
                i.view.bytes_per_sec =
                    i.view.done.saturating_sub(i.view.resumed) * 1000 / i.view.elapsed_ms;
            }
        });
    }
    fn update(&self, status: &str, done: u64) {
        self.edit(|i| {
            if let Some(m) = &mut i.meter {
                let now = Instant::now();
                let span = now.duration_since(m.last);
                if span >= Duration::from_millis(500) {
                    i.view.bytes_per_sec = ((done - m.offset) as f64 / span.as_secs_f64()) as u64;
                    m.offset = done;
                    m.last = now;
                }
            }
            if i.view.status != status {
                i.view.status = status.into();
            }
            i.reserved = i.reserved.saturating_sub(done.saturating_sub(i.view.done));
            i.view.done = done;
        })
    }
    fn finish(&mut self, outcome: Result<&str>) {
        self.stop_meter();
        self.edit(|i| {
            i.reserved = 0;
            i.response = None;
            match outcome {
                Ok(status) => i.view.status = status.into(),
                Err(e) => {
                    i.view.status = "failed".into();
                    i.view.error = Some(e.to_string());
                }
            }
        });
        self.finished = true;
    }
}
impl Drop for Job {
    fn drop(&mut self) {
        if !self.finished {
            self.finish(Err(anyhow::anyhow!("连接已中断")));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn interrupted_receipt_is_recovered_once_after_payload_commit() -> Result<()> {
        let root =
            std::env::temp_dir().join(format!("abox-intent-{}", SecretKey::generate().public()));
        let files = Files::new(&root)?;
        let job = files.begin(
            SecretKey::generate().public(),
            "sample".into(),
            3,
            Some(oneshot::channel().0),
        )?;
        let mut v = job.view();
        v.done = 3;
        v.status = "complete".into();
        v.digest = blake3::hash(b"abc").to_hex().to_string();
        let base = files.root.join(&v.id);
        drop(job);
        drop(files);
        fs::write(base.with_extension("pending"), serde_json::to_vec(&v)?)?;
        assert!(Files::new(&root)?.snapshot().is_empty());
        fs::write(base.with_extension("pending"), serde_json::to_vec(&v)?)?;
        fs::write(base.with_extension("data"), b"bad")?;
        assert!(Files::new(&root).is_err());
        assert!(!base.with_extension("json").exists());
        fs::write(base.with_extension("data"), b"abc")?;
        for _ in 0..2 {
            let records = Files::new(&root)?.snapshot();
            assert_eq!(records.len(), 1);
            assert_eq!(records[0].id, v.id);
        }
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn requested_offer_wait_is_bounded() {
        assert_eq!(offer_wait(None), IDLE);
        assert_eq!(offer_wait(Some(1 << 30)), IDLE);
        assert_eq!(offer_wait(Some(10 << 30)), Duration::from_secs(160));
        assert_eq!(offer_wait(Some(u64::MAX)), Duration::from_secs(256));
    }

    #[test]
    fn offer_and_window_limits() {
        assert!(
            serde_json::from_str::<Offer>(r#"{"name":"a","size":0,"hash":"","window":16384}"#)
                .is_err()
        );
        assert!(valid_ack(1, 2, 2));
        assert!(!valid_ack(0, 3, 2));
        assert!(!valid_ack(2, 2, 3));
        assert!(!valid_ack(2, 1, 3));
        assert_eq!(budget(1, Duration::ZERO), 256 * 1024);
        assert_eq!(budget(6_250_000, Duration::from_millis(80)), 1_000_000);
        assert_eq!(budget(100_000_000, Duration::from_secs(1)), 4 * 1024 * 1024);
    }
    #[tokio::test]
    async fn resume_rechecks_bytes_and_stops_before_corrupt_or_short_chunk() -> Result<()> {
        let tmp = Cleanup(std::env::temp_dir().join(SecretKey::generate().public().to_string()));
        let mut body = vec![17; CHUNK + 128];
        let chunks: Vec<_> = body
            .chunks(CHUNK)
            .flat_map(|b| *blake3::hash(b).as_bytes())
            .collect();
        let size = body.len() as u64;
        let mut buf = vec![0; CHUNK];
        for (len, changed, expected) in [
            (CHUNK + 128, None, size),
            (CHUNK + 100, None, CHUNK as u64),
            (CHUNK + 128, Some(CHUNK), CHUNK as u64),
            (CHUNK + 128, Some(12), 0),
        ] {
            body.fill(17);
            if let Some(i) = changed {
                body[i] = 3;
            }
            fs::write(&tmp.0, &body[..len])?;
            let mut src = tokio::fs::File::open(&tmp.0).await?;
            let mut hash = blake3::Hasher::new();
            assert_eq!(
                verified_prefix(&mut src, &chunks, size, &mut buf, &mut hash).await?,
                expected
            );
            assert_eq!(hash.finalize(), blake3::hash(&body[..expected as usize]));
        }
        Ok(())
    }

    #[test]
    fn rejects_unsafe_names() {
        for name in [
            "",
            "..",
            "a/b",
            "../secret",
            "C:\\temp",
            "a\n",
            "\u{202e}txt.exe",
        ] {
            assert!(!valid(name));
        }
        assert!(valid("旅行照片 📷.jpg"));
    }
}
