//! Shared notes and read-only directory RPC. Provider handles, absolute paths and staging
//! tokens are local. Downloads stay on the stream that requested them.
use super::*;
#[path = "sync_blocks.rs"]
mod blocks;
use serde_json::{Value, json};
pub(in crate::lan) const CONTROL: &[u8; 4] = b"RPC1";
pub(in crate::lan) const MAGIC: &[u8; 4] = b"DIR1";
const MAX_REPLY: usize = 350 * 1024;
#[derive(Serialize, Deserialize, Clone)]
#[serde(deny_unknown_fields)]
pub struct Query {
    action: String,
    root: String,
    path: Vec<String>,
    #[serde(default)]
    query: String,
    #[serde(default)]
    offset: usize,
}
fn hex_id(s: &str, n: usize) -> bool {
    s.len() == n
        && s.bytes()
            .all(|c| c.is_ascii_digit() || matches!(c, b'a'..=b'f'))
}
impl Query {
    pub(super) fn valid(&self) -> bool {
        let scoped = !self.root.is_empty()
            && self.root.len() <= 64
            && self
                .root
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'-');
        self.path.len() <= 32
            && self.path.iter().all(|p| files::valid(p))
            && self.offset <= 100000
            && match self.action.as_str() {
                "device_info" | "sync_offers" => {
                    self.path.is_empty()
                        && self.offset == 0
                        && self.query.is_empty()
                        && self.root.is_empty()
                }
                "library_index" => {
                    self.path.is_empty()
                        && self.query.is_empty()
                        && (hex_id(&self.root, 32) || (self.root.is_empty() && self.offset == 0))
                }
                "library_blocks" => {
                    self.offset == 0
                        && hex_id(&self.root, 64)
                        && self.path.len() == 2
                        && hex_id(&self.path[0], 64)
                        && self
                            .query
                            .parse::<u64>()
                            .is_ok_and(|v| (1..=16 << 30).contains(&v))
                }
                "sync_changed" => {
                    self.path.is_empty()
                        && self.offset == 0
                        && self.query.is_empty()
                        && hex_id(&self.root, 32)
                }
                "sync_index" => {
                    self.path.is_empty()
                        && hex_id(&self.root, 32)
                        && (self.query.is_empty() || hex_id(&self.query, 32))
                }
                "sync_delta" | "sync_blob" => {
                    (self.path.len() == 1
                        || (self.action == "sync_delta"
                            && self.path.len() == 2
                            && hex_id(&self.path[1], 64)))
                        && hex_id(&self.root, 32)
                        && hex_id(&self.path[0], 64)
                        && self.offset == 0
                        && self.query.parse::<u64>().is_ok_and(|v| v <= 16 << 30)
                }
                "space" => {
                    self.path.is_empty()
                        && matches!(
                            self.root.as_str(),
                            "all"
                                | "stars"
                                | "clips"
                                | "notes"
                                | "links"
                                | "files"
                                | "images"
                                | "trees"
                        )
                        && self.query.len() <= 256
                        && !self.query.chars().any(char::is_control)
                        && (!self.query.trim().is_empty() || self.root != "all")
                }
                "space_file" | "space_tree" | "library_file" | "library_tree" => {
                    self.offset == 0
                        && self.root.len() == 64
                        && self.root.bytes().all(|b| b.is_ascii_hexdigit())
                        && (self.path.len() == 1
                            || (self.action == "library_file"
                                && self.path.len() == 2
                                && hex_id(&self.path[0], 64)))
                        && self.query.parse::<u64>().is_ok_and(|n| n <= 16 << 30)
                }
                "task_rpc" => {
                    self.root.is_empty()
                        && self.path.is_empty()
                        && self.offset == 0
                        && (1..=128 * 1024).contains(&self.query.len())
                }
                "workspace_scan" => {
                    self.offset == 0
                        && self.root.is_empty()
                        && self.path.is_empty()
                        && (1..=2048).contains(&self.query.len())
                }
                "task_fetch" | "workspace_pull" | "workspace_hash" => {
                    self.offset == 0
                        && hex_id(&self.root, 32)
                        && self.path.len() == 1
                        && self.query.parse::<u64>().is_ok_and(|n| n <= 16 << 30)
                }
                "linux_files" => scoped && self.offset == 0 && (1..=16384).contains(&self.query.len()),
                "linux_admin" => {
                    self.root.is_empty()
                        && self.path.is_empty()
                        && self.offset == 0
                        && (1..=4096).contains(&self.query.len())
                }
                "agent_rpc" => {
                    self.root.is_empty()
                        && self.path.is_empty()
                        && self.offset == 0
                        && !self.query.is_empty()
                        && self.query.len() <= 128 * 1024
                }
                "note" => {
                    self.root.is_empty()
                        && self.path.is_empty()
                        && self.offset == 0
                        && !self.query.trim().is_empty()
                        && self.query.len() <= 65536
                }
                "roots" => self.root.is_empty() && self.path.is_empty() && self.query.is_empty(),
                "list" => scoped && self.query.is_empty(),
                "search" => scoped && files::valid(&self.query),
                "preview" | "download" => scoped && !self.path.is_empty() && self.query.is_empty(),
                _ => false,
            }
    }
}
struct Pending(Board, String);
impl Drop for Pending {
    fn drop(&mut self) {
        self.0.0.lock().unwrap().folders.remove(&self.1);
    }
}
impl Board {
    async fn directory_answer(
        &self,
        conn: &Connection,
        session: &str,
        request: &Query,
    ) -> Result<Value> {
        let id = SecretKey::generate().public().to_string();
        let (send, answer) = oneshot::channel();
        {
            let mut s = self.0.lock().unwrap();
            ensure!(s.notify.is_some() && s.folders.len() < 4);
            s.folders.insert(id.clone(), send);
            s.push(Event::Directory {
                peer: conn.remote_id().to_string(),
                session: session.to_owned(),
                id: id.clone(),
                request: request.clone(),
            });
        }
        let _pending = Pending(self.clone(), id);
        let wait = if request.action == "library_blocks" {
            Duration::from_secs(12)
        } else {
            Duration::from_secs(300)
        };
        Ok(timeout(wait, answer).await??)
    }
    pub(in crate::lan) async fn serve_directory(
        &self,
        conn: Connection,
        session: String,
        files: Files,
        mut tx: SendStream,
        mut rx: RecvStream,
        control: bool,
    ) -> Result<()> {
        let mut size = [0; 4];
        timeout(FIRST, rx.read_exact(&mut size)).await??;
        let n = u32::from_be_bytes(size) as usize;
        ensure!((1..=65536 * 6 + 512).contains(&n));
        let mut buf = vec![0; n];
        timeout(FIRST, rx.read_exact(&mut buf)).await??;
        let request: Query = serde_json::from_slice(&buf)?;
        ensure!(control == (request.action == "agent_rpc"));
        ensure!(request.valid() && (request.action != "sync_delta" || request.path.len() == 1));
        let result = tokio::select! {
           _=tx.stopped()=>return Ok(()),
           r=self.directory_answer(&conn,&session,&request)=>r?,
        };
        // Only a locally approved, current object from this exact peer's plan.
        // No network path is interpreted as a filesystem path.
        if request.action == "sync_delta" && result["approved"] == true {
            let path = files
                .root
                .with_file_name("sync")
                .join(&request.root)
                .join("objects")
                .join(&request.path[0]);
            return blocks::send(&path, request.query.parse()?, tx, rx).await;
        }
        if request.action == "sync_blob" && result["approved"] == true {
            use tokio::io::AsyncReadExt;
            let path = files
                .root
                .with_file_name("sync")
                .join(&request.root)
                .join("objects")
                .join(&request.path[0]);
            ensure!(path.symlink_metadata()?.is_file());
            let mut f = tokio::fs::File::open(path).await?;
            ensure!(f.metadata().await?.len() == request.query.parse::<u64>()?);
            tx.write_all(&[4]).await?;
            let mut buf = vec![0; 128 * 1024];
            loop {
                let n = f.read(&mut buf).await?;
                if n == 0 {
                    break;
                }
                timeout(WAIT, tx.write_all(&buf[..n])).await??;
            }
            tx.finish()?;
            return Ok(());
        }
        if matches!(
            request.action.as_str(),
            "space_file" | "space_tree" | "library_file" | "library_tree" | "library_blocks"
        ) && result["approved"] == true
        {
            let tree = matches!(request.action.as_str(), "space_tree" | "library_tree");
            let name = request.path.last().context("missing receipt name")?;
            // Only serve the local immutable receipt the provider explicitly approved.
            let view = files
                .snapshot()
                .into_iter()
                .find(|v| {
                    v.id == request.root
                        && (request.path.len() == 1 || v.digest == request.path[0])
                        && v.incoming
                        && v.status == "complete"
                        && v.tree.is_some() == tree
                        && v.name == *name
                        && v.size.to_string() == request.query
                })
                .context("receipt unavailable")?;
            let path = files
                .root
                .join(&view.id)
                .with_extension(if tree { "tree" } else { "data" });
            let meta = path.symlink_metadata()?;
            if tree {
                ensure!(meta.is_dir());
                tx.write_all(&[3]).await?;
                return files.send_tree(conn, path, view.name, Some((tx, rx))).await;
            }
            ensure!(meta.is_file() && meta.len() == view.size);
            if request.action == "library_blocks" {
                return files
                    .serve_replica(conn.remote_id(), view, tx, rx, || async {
                        ensure!(
                            self.directory_answer(&conn, &session, &request).await?["approved"]
                                == true,
                            "共享已撤销"
                        );
                        Ok(())
                    })
                    .await;
            }
            let f = tokio::fs::File::open(path).await?;
            tx.write_all(&[2]).await?;
            return files.send_on(conn, f, view.name, Some((tx, rx))).await;
        }
        if let Some(token) = result.get("token").and_then(Value::as_str) {
            ensure!(
                matches!(
                    request.action.as_str(),
                    "download" | "task_fetch" | "workspace_pull" | "workspace_hash"
                ) && token.len() == 32
                    && token.bytes().all(|c| c.is_ascii_hexdigit())
            );
            let temp = files::Cleanup(files.root.with_file_name("outbox").join(token));
            let mut file = tokio::fs::File::open(&temp.0).await?;
            if request.action.starts_with("workspace_") || request.action == "task_fetch" {
                let meta = file.metadata().await?;
                ensure!(meta.is_file() && meta.len() == request.query.parse::<u64>()?);
                if request.action == "workspace_hash" {
                    use tokio::io::AsyncReadExt;
                    let mut hasher = blake3::Hasher::new();
                    let mut buf = vec![0; 256 * 1024];
                    loop {
                        let n = file.read(&mut buf).await?;
                        if n == 0 {
                            break;
                        }
                        hasher.update(&buf[..n]);
                    }
                    let data = serde_json::to_vec(
                        &json!({"digest":hasher.finalize().to_hex().to_string()}),
                    )?;
                    tx.write_all(&[1]).await?;
                    tx.write_all(&data).await?;
                    tx.finish()?;
                    return Ok(());
                }
            }
            let name = request.path.last().unwrap().clone();
            tx.write_all(&[2]).await?;
            return files.send_on(conn, file, name, Some((tx, rx))).await;
        }
        let data = serde_json::to_vec(&result)?;
        ensure!(data.len() <= MAX_REPLY);
        tx.write_all(&[1]).await?;
        timeout(WAIT, tx.write_all(&data)).await??;
        tx.finish()?;
        Ok(())
    }
    pub(in crate::lan) async fn browse(
        &self,
        conn: Option<Connection>,
        files: Files,
        id: String,
        query: Query,
        stop: oneshot::Receiver<()>,
    ) {
        let call = async {
            let conn = conn.context("offline")?;
            let (mut tx, mut rx) = conn.open_bi().await?;
            let mut query = query;
            ensure!(query.valid());
            let basis = if query.action == "sync_delta" && query.path.len() == 2 {
                query.path.pop()
            } else {
                None
            };
            let data = serde_json::to_vec(&query)?;
            tx.write_all(if query.action == "agent_rpc" {
                CONTROL
            } else {
                MAGIC
            })
            .await?;
            tx.write_all(&(data.len() as u32).to_be_bytes()).await?;
            tx.write_all(&data).await?;
            let mut kind = [0];
            timeout(
                if query.action == "library_blocks" {
                    WAIT
                } else {
                    Duration::from_secs(310)
                },
                rx.read_exact(&mut kind),
            )
            .await??;
            if kind == [1] {
                let data = timeout(WAIT, rx.read_to_end(MAX_REPLY)).await??;
                let result: Value = serde_json::from_slice(&data)?;
                ensure!(
                    result.is_object()
                        && (!matches!(
                            query.action.as_str(),
                            "download"
                                | "task_fetch"
                                | "workspace_pull"
                                | "space_file"
                                | "space_tree"
                                | "library_blocks"
                                | "library_file"
                                | "library_tree"
                                | "sync_blob"
                                | "sync_delta"
                        ) || result["error"].is_string())
                );
                return Ok::<Value, anyhow::Error>(result);
            }
            if query.action == "library_blocks" {
                ensure!(kind == [6]);
                let receipt = files
                    .receive_replica(conn.remote_id(), &query.path, query.query.parse()?, tx, rx)
                    .await?;
                return Ok(json!({"transfer":receipt}));
            }
            if kind == [5] && query.action == "sync_delta" {
                let folder = files
                    .root
                    .with_file_name("sync")
                    .join(&query.root)
                    .join("objects");
                return blocks::receive(&folder, &query, basis, tx, rx).await;
            }
            if kind == [4] && query.action == "sync_blob" {
                use sha2::{Digest, Sha256};
                use tokio::io::AsyncWriteExt;
                let folder = files
                    .root
                    .with_file_name("sync")
                    .join(&query.root)
                    .join("objects");
                let dest = folder.join(&query.path[0]);
                let tmp = files::Cleanup(
                    folder.join(format!(".{}.part", SecretKey::generate().public())),
                );
                let mut file = tokio::fs::File::create_new(&tmp.0).await?;
                let mut hash = Sha256::new();
                let mut remain = query.query.parse::<u64>()?;
                let mut buf = vec![0; 128 * 1024];
                while remain > 0 {
                    let n = remain.min(buf.len() as u64) as usize;
                    timeout(WAIT, rx.read_exact(&mut buf[..n])).await??;
                    hash.update(&buf[..n]);
                    file.write_all(&buf[..n]).await?;
                    remain -= n as u64;
                }
                ensure!(timeout(WAIT, rx.read_to_end(0)).await??.is_empty());
                ensure!(data_encoding::HEXLOWER.encode(&hash.finalize()) == query.path[0]);
                file.flush().await?;
                file.sync_all().await?;
                drop(file);
                tokio::fs::rename(&tmp.0, dest).await?;
                return Ok(json!({"verified":true}));
            }
            let tree = matches!(query.action.as_str(), "space_tree" | "library_tree");
            ensure!(if tree {
                kind == [3]
            } else {
                kind == [2]
                    && matches!(
                        query.action.as_str(),
                        "download"
                            | "task_fetch"
                            | "workspace_pull"
                            | "space_file"
                            | "library_file"
                    )
            });
            let (notify, tid) = oneshot::channel();
            let requested = Some(files::Requested {
                task_resume: matches!(query.action.as_str(), "task_fetch" | "download"),
                name: query.path.last().unwrap(),
                digest: (query.action == "library_file" && query.path.len() == 2)
                    .then(|| query.path[0].as_str()),
                size: query.query.parse().ok(),
                notify,
            });
            if tree {
                files
                    .receive_tree(conn.remote_id(), tx, rx, String::new(), requested)
                    .await?;
            } else {
                files
                    .receive(conn.remote_id(), tx, rx, String::new(), requested)
                    .await?;
            }
            let tid = tid.await?;
            let t = files
                .snapshot()
                .into_iter()
                .find(|t| t.id == tid)
                .context("missing")?;
            if tree && t.status == "duplicate" {
                let prior = files
                    .snapshot()
                    .into_iter()
                    .find(|v| {
                        v.incoming
                            && v.status == "complete"
                            && v.tree.is_some()
                            && v.peer == t.peer
                            && v.digest == t.digest
                            && v.name.to_lowercase() == t.name.to_lowercase()
                    })
                    .context("missing directory")?;
                return Ok(json!({"transfer":prior}));
            }
            // Only surface known receiver errors. Raw I/O errors may contain local paths.
            if t.status == "failed" && t.error.as_deref() == Some(files::NO_SPACE) {
                return Ok(json!({"error":"接收目录空间不足，请释放空间后继续执行"}));
            }
            ensure!(t.status == "complete");
            Ok(json!({"transfer":t}))
        };
        let result = tokio::select! {
           _=stop=>json!({"error":"已取消"}),
           r=call=>r.unwrap_or_else(|_|json!({"error":"连接中断、版本不兼容或文件传输失败"}))
        };
        let mut state = self.0.lock().unwrap();
        state.browsing.remove(&id);
        state.push(Event::Listed { id, result });
    }
}
#[test]
fn peer_description_accepts_only_an_empty_request() {
    let mut q = Query {
        action: "device_info".into(),
        root: String::new(),
        path: vec![],
        query: String::new(),
        offset: 0,
    };
    assert!(q.valid());
    q.query = "unexpected".into();
    assert!(!q.valid());
    q.query.clear();
    q.root = "unexpected".into();
    assert!(!q.valid());
    q.root.clear();
    q.path.push("other".into());
    assert!(!q.valid());
}

#[test]
fn rejects_untrusted_components() {
    let mut q = Query {
        action: "download".into(),
        root: "photos".into(),
        path: vec!["note.txt".into()],
        query: String::new(),
        offset: 0,
    };
    assert!(q.valid());
    for p in ["..", "/etc", "a/b", "a\\b", "a:b", "", "a\n"] {
        q.path = vec![p.into()];
        assert!(!q.valid());
    }
    q.path = vec!["a".into(); 33];
    assert!(!q.valid());
    q.path.clear();
    q.action = "note".into();
    q.root.clear();
    q.query = "https://example.org/".into();
    assert!(q.valid());
    q.query = "x".repeat(65537);
    assert!(!q.valid());
    q.action = "delete".into();
    assert!(!q.valid());
}

#[test]
fn scoped_information_queries() {
    let mut q = Query {
        action: "space".into(),
        root: "all".into(),
        query: "".into(),
        path: vec![],
        offset: 0,
    };
    assert!(!q.valid());
    q.query = "演示".into();
    assert!(q.valid());
    q.query = "a".repeat(257);
    assert!(!q.valid());
    q.action = "space_file".into();
    q.root = "c".repeat(64);
    q.query = "123".into();
    q.path = vec!["sample.bin".into()];
    assert!(q.valid());
    q.path[0] = "../users".into();
    assert!(!q.valid());
    q.path[0] = "a".into();
    q.root = "other".into();
    assert!(!q.valid());
}

#[test]
fn sync_only_accepts_scoped_objects() {
    let mut q = Query {
        action: "sync_blob".into(),
        root: "a".repeat(32),
        path: vec!["b".repeat(64)],
        query: "15".into(),
        offset: 0,
    };
    assert!(q.valid());
    q.action = "sync_delta".into();
    q.path.push("c".repeat(64));
    assert!(q.valid());
    q.path[1] = "../basis".into();
    assert!(!q.valid());
    q.path.pop();
    q.root = "../".into();
    assert!(!q.valid());
    q.root = "f".repeat(32);
    q.query = "999999999999".into();
    assert!(!q.valid());
    q.query = "0".into();
    q.path[0] = "other".into();
    assert!(!q.valid());
    q.action = "sync_index".into();
    q.path.clear();
    q.query.clear();
    assert!(q.valid());
}

#[test]
fn library_requests_are_scoped_to_a_snapshot_or_exact_receipt() {
    let mut q = Query {
        action: "library_index".into(),
        root: String::new(),
        path: vec![],
        query: String::new(),
        offset: 0,
    };
    assert!(q.valid());
    q.offset = 1;
    assert!(!q.valid());
    q.root = "a".repeat(32);
    assert!(q.valid());
    q.action = "library_edit".into();
    q.offset = 0;
    q.root.clear();
    q.query = "{}".into();
    assert!(!q.valid());
    for kind in ["library_file", "library_tree"] {
        q.action = kind.into();
        q.query = "42".into();
        q.root = "0".repeat(64);
        q.path = vec!["doc".into()];
        assert!(q.valid());
        q.path = vec!["1".repeat(64), "alias".into()];
        assert_eq!(q.valid(), kind == "library_file");
        q.path[0] = "x".repeat(64);
        assert!(!q.valid());
        q.path = vec!["../doc".into()];
        assert!(!q.valid());
    }
}

#[test]
fn replica_requests_need_digest_exact_size_and_receipt() {
    let mut q = Query {
        action: "library_blocks".into(),
        path: vec!["a".repeat(64), "1.txt".into()],
        root: "3".repeat(64),
        query: "111".into(),
        offset: 0,
    };
    assert!(q.valid());
    q.offset = 1;
    assert!(!q.valid());
    q.offset = 0;
    q.query = "0".into();
    assert!(!q.valid());
    q.query = "111".into();
    q.path[0] = "a".repeat(63);
    assert!(!q.valid());
    q.path.remove(0);
    assert!(!q.valid());
}
