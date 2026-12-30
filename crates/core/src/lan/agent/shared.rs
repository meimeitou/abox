//! A solicited file stays on the authenticated request stream. No ambient
//! acceptance window is opened for other streams, even from the same peer.
use super::*;
use crate::lan::files::{Files, valid};
use std::{fs, path::PathBuf};
pub(in crate::lan) const FILE_MAGIC: &[u8; 4] = b"AGF1";
const IO: Duration = Duration::from_secs(15);

#[derive(Serialize, Deserialize)]
#[serde(tag = "action", deny_unknown_fields)]
enum Op {
    #[serde(rename = "directories")]
    Directories { value: String },
    #[serde(rename = "search")]
    Search { value: String },
    #[serde(rename = "request")]
    Request { value: String },
}
impl Op {
    fn detail(&self) -> Result<String> {
        Ok(match self {
            Self::Directories { value } if value.is_empty() => "列出授权目录".into(),
            Self::Search { value } if valid(value) => format!("在共享文件中搜索「{value}」"),
            Self::Request { value } if valid(value) => format!("将共享文件「{value}」发送给对方"),
            _ => anyhow::bail!("无效文件操作"),
        })
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    name: String,
    size: u64,
}

impl Files {
    fn shared(&self) -> Result<PathBuf> {
        let dir = self.root.with_file_name("shared");
        ensure!(fs::symlink_metadata(&dir)?.is_dir());
        Ok(dir)
    }
    fn search(&self, value: &str) -> Result<Vec<Entry>> {
        let mut rows = Vec::new();
        let needle = value.to_lowercase();
        for f in fs::read_dir(self.shared()?)? {
            let f = f?;
            let Ok(name) = f.file_name().into_string() else {
                continue;
            };
            if valid(&name) && name.to_lowercase().contains(&needle) && f.file_type()?.is_file() {
                rows.push(Entry {
                    name,
                    size: f.metadata()?.len(),
                });
                if rows.len() == 50 {
                    break;
                }
            }
        }
        rows.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(rows)
    }
}
impl Agent {
    pub(in crate::lan) fn attach(&self, files: Files) {
        self.lock().files = Some(files);
    }
    pub(in crate::lan) async fn serve_files(
        &self,
        conn: Connection,
        session: String,
        files: Files,
        mut tx: SendStream,
        mut rx: RecvStream,
    ) -> Result<()> {
        let mut len = [0; 2];
        timeout(IO, rx.read_exact(&mut len)).await??;
        let n = u16::from_be_bytes(len) as usize;
        ensure!(n <= 2048);
        let mut buf = vec![0; n];
        timeout(IO, rx.read_exact(&mut buf)).await??;
        let op: Op = serde_json::from_slice(&buf)?;
        let detail = op.detail()?;
        let allowed = if let Some((_guard, answer)) =
            self.ask_for(conn.remote_id(), session, RemoteFiles::NAME, detail)
        {
            tokio::select! {biased; _=tx.stopped()=>return Ok(()),r=timeout(TTL,answer)=>matches!(r,Ok(Ok(true)))}
        } else {
            false
        };
        if !allowed {
            tx.write_all(&[0]).await?;
            tx.finish()?;
            return Ok(());
        }
        let rows = match op {
            Op::Directories { .. } => vec![],
            Op::Search { value } => files.search(&value)?,
            Op::Request { value } => {
                let path = files.shared()?.join(&value);
                ensure!(fs::symlink_metadata(&path)?.is_file());
                let mut opts = fs::OpenOptions::new();
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    opts.custom_flags(libc::O_NOFOLLOW);
                }
                let file = tokio::fs::File::from_std(opts.read(true).open(path)?);
                tx.write_all(&[2]).await?;
                return files.send_on(conn, file, value, Some((tx, rx))).await;
            }
        };
        tx.write_all(&[1]).await?;
        tx.write_all(&serde_json::to_vec(&rows)?).await?;
        tx.finish()?;
        Ok(())
    }
}

pub(super) struct RemoteFiles(pub Agent, pub Connection, pub String);
impl RemoteFiles {
    async fn query(&self, op: Op) -> Result<Option<Value>> {
        let (mut tx, mut rx) = timeout(IO, self.1.open_bi()).await??;
        let data = serde_json::to_vec(&op)?;
        tx.write_all(FILE_MAGIC).await?;
        tx.write_all(&(data.len() as u16).to_be_bytes()).await?;
        tx.write_all(&data).await?;
        let mut reply = [0];
        timeout(TTL + IO, rx.read_exact(&mut reply)).await??;
        if reply[0] == 0 {
            return Ok(None);
        }
        if let Op::Request { value } = op {
            ensure!(reply[0] == 2);
            let files = self
                .0
                .lock()
                .files
                .clone()
                .ok_or_else(|| anyhow::anyhow!("未连接"))?;
            let (notify, mut id) = oneshot::channel();
            let receive = files.receive(
                self.1.remote_id(),
                tx,
                rx,
                String::new(),
                Some(crate::lan::files::Requested {
                    task_resume: false,
                    name: &value,
                    digest: None,
                    size: None,
                    notify,
                }),
            );
            tokio::pin!(receive);
            let mut current = None;
            let mut poll = tokio::time::interval(Duration::from_millis(100));
            loop {
                let done = tokio::select! {r=&mut receive=>{r?;true},_=poll.tick()=>false};
                if current.is_none() {
                    current = id.try_recv().ok();
                }
                if let Some(t) = files
                    .snapshot()
                    .into_iter()
                    .find(|t| Some(&t.id) == current.as_ref())
                {
                    let result = json!({"transfer":t});
                    if done {
                        ensure!(t.status == "complete");
                        return Ok(Some(result));
                    }
                    let mut s = self.0.lock();
                    s.view.status = "transferring";
                    s.view.result = Some(result);
                }
                ensure!(!done);
            }
        }
        ensure!(reply[0] == 1);
        let rows: Vec<Entry> = serde_json::from_slice(&timeout(IO, rx.read_to_end(32768)).await??)?;
        ensure!(rows.len() <= 50 && rows.iter().all(|e| valid(&e.name)));
        Ok(Some(match op {
            Op::Directories { .. } => json!({"directories":["共享文件"]}),
            _ => json!({"files":rows}),
        }))
    }
}
impl Tool for RemoteFiles {
    const NAME: &'static str = "remote_files";
    type Args = Value;
    type Output = Value;
    type Error = Infallible;
    fn description(&self) -> String {
        "directories: list shared directories with empty value; search: filename keyword; request: receive one exact filename from the user prompt.".into()
    }
    fn parameters(&self) -> Value {
        json!({"type":"object","properties":{"action":{"type":"string","enum":["directories","search","request"]},"value":{"type":"string"}},"required":["action","value"],"additionalProperties":false})
    }
    async fn call(&self, _: &mut ToolContext, args: Value) -> Result<Value, Infallible> {
        {
            let mut s = self.0.lock();
            if !s.view.tool.is_empty() {
                return Ok(json!({"error":"duplicate"}));
            }
            s.view.tool_name = Self::NAME;
            s.view.tool = "pending";
            s.view.status = "approval";
            s.view.text.clear();
            s.view.chunks = 0;
        }
        let result: Result<Option<Value>> = async {
            let op: Op = serde_json::from_value(args)?;
            op.detail()?;
            if let Op::Request { value } = &op {
                ensure!(self.2.contains(value));
            }
            self.query(op).await
        }
        .await;
        let mut s = self.0.lock();
        // Keep names and transfer identifiers in the UI only.
        Ok(match result {
            Ok(Some(v)) => {
                s.view.tool = "approved";
                s.view.result = Some(v);
                s.view.status = "thinking";
                json!({"ok":true})
            }
            Ok(None) => {
                s.view.tool = "denied";
                json!({"error":"denied"})
            }
            Err(_) => {
                s.view.tool = "failed";
                json!({"error":"unavailable"})
            }
        })
    }
}

#[test]
fn reject_paths_and_unknown_actions() {
    for value in ["../bad", "/tmp/x", "..", "a\\b", "a:b", "x\n", ""] {
        assert!(
            Op::Request {
                value: value.into()
            }
            .detail()
            .is_err()
        );
    }
    assert!(serde_json::from_value::<Op>(json!({"action":"delete","value":"x"})).is_err());
    assert!(
        serde_json::from_value::<Op>(json!({"action":"search","value":"x","path":"/"})).is_err()
    );
}
