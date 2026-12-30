//! ABC1: one text pull on a fresh authenticated QUIC stream. No clipboard
//! bytes in periodic snapshots, file storage, discovery or error messages.
use super::*;
#[path = "catalog.rs"]
pub mod catalog;
use iroh::endpoint::{RecvStream, SendStream};
use std::{collections::VecDeque, sync::Mutex};
use tokio::sync::oneshot;

pub(super) const MAGIC: &[u8; 4] = b"ABC1";
const MAX: usize = 65536;
const WAIT: Duration = Duration::from_secs(30);
const FIRST: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Policy {
    #[default]
    Ask,
    Allow,
    Block,
}

#[derive(Deserialize)]
pub struct Browse {
    peer: String,
    session: String,
    id: String,
    request: catalog::Query,
}

/// Local ABI status. Only Busy permits retry without reconciliation.
#[derive(Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Admission {
    Accepted = 0,
    Busy = 1,
    Invalid = 2,
    Duplicate = 3,
    Closed = 4,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase")]
pub enum Action {
    Serve {
        id: String,
        result: serde_json::Value,
    },
    Pending {
        id: String,
    },
    Abort {
        id: String,
    },
    Share {
        peer: String,
        session: String,
        id: String,
        text: String,
    },
    Confirm {
        id: String,
        ok: bool,
    },
    Fetch {
        peer: String,
        id: String,
    },
    Cancel {
        id: String,
    },
    Check {
        id: String,
    },
    Reply {
        id: String,
        reply: Reply,
    },
    Policy {
        peer: String,
        policy: Policy,
    },
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "lowercase")]
pub enum Reply {
    Text { text: String },
    Denied,
    Empty,
    Sensitive,
    Large,
    Locked,
    Busy,
    Failed,
    Expired,
    Unsupported,
}
impl Reply {
    fn valid(&self) -> bool {
        !matches!(self, Self::Text{text} if text.is_empty() || text.len()>MAX)
    }
}
#[derive(Serialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
enum Event {
    Directory {
        peer: String,
        session: String,
        id: String,
        request: catalog::Query,
    },
    Listed {
        id: String,
        result: serde_json::Value,
    },
    Sync {
        outgoing: bool,
        peer: String,
        session: String,
        id: String,
        text: Option<String>,
    },
    Sent {
        peer: String,
        id: String,
        ok: bool,
    },
    Ask {
        peer: String,
        id: String,
        policy: Policy,
    },
    End {
        id: String,
    },
    Waiting {
        id: String,
    },
    Result {
        id: String,
        reply: Reply,
    },
}
struct Incoming {
    id: String,
    peer: EndpointId,
    tx: oneshot::Sender<Reply>,
    conn: Connection,
    deadline: Instant,
}
struct Pull {
    id: String,
    peer: EndpointId,
    _cancel: oneshot::Sender<()>,
}
#[derive(Default)]
struct State {
    folders: BTreeMap<String, oneshot::Sender<serde_json::Value>>,
    browsing: BTreeMap<String, oneshot::Sender<()>>,
    approvals: BTreeMap<String, oneshot::Sender<bool>>,
    events: VecDeque<Event>,
    incoming: Option<Incoming>,
    pull: Option<Pull>,
    notify: Option<extern "C" fn()>,
    policies: BTreeMap<String, Policy>,
    last: BTreeMap<EndpointId, Instant>,
}
impl State {
    fn push(&mut self, event: Event) {
        if self.events.len() >= 16 {
            self.events.pop_front();
        }
        self.events.push_back(event);
        // Non-blocking Dart NativeCallable.listener only. Unregister under
        // the same mutex before releasing the callback.
        if let Some(wake) = self.notify {
            wake();
        }
    }
    fn active(&self, id: &str) -> bool {
        self.incoming.as_ref().is_some_and(|r| {
            r.id == id
                && r.deadline > Instant::now()
                && !r.tx.is_closed()
                && r.conn.close_reason().is_none()
        })
    }
}
#[derive(Default, Clone)]
pub(super) struct Board(Arc<Mutex<State>>);

impl Lan {
    pub fn clipboard_listener(&self, wake: Option<extern "C" fn()>) {
        let mut state = self.board.0.lock().unwrap();
        state.notify = wake;
        if !state.events.is_empty()
            && let Some(f) = wake
        {
            f();
        }
    }
    pub fn clipboard_event(&self) -> Option<String> {
        let mut state = self.board.0.lock().unwrap();
        while let Some(event) = state.events.pop_front() {
            if let Event::Directory { id, .. } = &event
                && !state.folders.contains_key(id)
            {
                continue;
            }
            if let Event::Sync { id, .. } = &event
                && !state.approvals.contains_key(id)
            {
                continue;
            }
            if let Event::Ask { id, .. } = &event
                && !state.active(id)
            {
                continue;
            }
            return serde_json::to_string(&event).ok();
        }
        None
    }
    pub fn enqueue_request(&self, cmd: Browse) -> Admission {
        use tokio::sync::mpsc::error::TrySendError;
        let Browse {
            peer,
            session,
            id,
            request,
        } = cmd;
        let Ok(peer) = peer.parse() else {
            return Admission::Invalid;
        };
        if !request.valid() || id.is_empty() || id.len() > 64 || session.len() != 64 {
            return Admission::Invalid;
        }
        let mut s = self.board.0.lock().unwrap();
        if s.browsing.contains_key(&id) {
            return Admission::Duplicate;
        }
        if s.browsing.len() >= 4 {
            return Admission::Busy;
        }
        let (tx, rx) = oneshot::channel();
        match self
            .commands
            .try_send(Command::Browse(peer, session, id.clone(), request, rx))
        {
            Ok(()) => {
                s.browsing.insert(id, tx);
                Admission::Accepted
            }
            Err(TrySendError::Full(_)) => Admission::Busy,
            Err(TrySendError::Closed(_)) => Admission::Closed,
        }
    }

    pub fn clipboard(&self, action: Action) -> bool {
        let mut s = self.board.0.lock().unwrap();
        match action {
            Action::Serve { id, result } => s
                .folders
                .remove(&id)
                .is_some_and(|tx| tx.send(result).is_ok()),
            Action::Pending { id } => s.folders.get(&id).is_some_and(|tx| !tx.is_closed()),
            Action::Abort { id } => s.browsing.remove(&id).is_some(),
            Action::Share {
                peer,
                session,
                id,
                text,
            } => {
                if text.is_empty() || text.len() > MAX || id.len() > 64 || session.len() != 64 {
                    return false;
                }
                peer.parse().is_ok_and(|p| {
                    self.commands
                        .try_send(Command::Share(p, session, id, text))
                        .is_ok()
                })
            }
            Action::Confirm { id, ok } => s
                .approvals
                .remove(&id)
                .is_some_and(|tx| tx.send(ok).is_ok()),
            Action::Policy { peer, policy } => peer
                .parse()
                .is_ok_and(|id| self.commands.try_send(Command::Policy(id, policy)).is_ok()),
            Action::Check { id } => s.active(&id),
            Action::Fetch { peer, id } => {
                let Ok(peer) = peer.parse() else { return false };
                if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
                    return false;
                }
                let (tx, rx) = oneshot::channel();
                if self
                    .commands
                    .try_send(Command::Fetch(peer, id.clone(), rx))
                    .is_err()
                {
                    return false;
                }
                s.pull = Some(Pull {
                    id,
                    peer,
                    _cancel: tx,
                });
                true
            }
            Action::Cancel { id } => {
                if s.pull.as_ref().is_some_and(|p| p.id == id) {
                    s.pull = None;
                }
                true
            }
            Action::Reply { id, reply } => {
                if !reply.valid() || !s.active(&id) {
                    return false;
                }
                s.incoming.take().unwrap().tx.send(reply).is_ok()
            }
        }
    }
}

pub(super) const SYNC: &[u8; 4] = b"ABC2";
struct Ticket(Board, String);
impl Drop for Ticket {
    fn drop(&mut self) {
        self.0.0.lock().unwrap().approvals.remove(&self.1);
    }
}
impl Board {
    // Both phases use locally generated handles. The remote never supplies
    // the sender identity, session epoch or approval identifier.
    async fn permit(
        &self,
        peer: EndpointId,
        session: &str,
        outgoing: bool,
        text: Option<String>,
    ) -> bool {
        let (tx, rx) = oneshot::channel();
        let id = SecretKey::generate().public().to_string();
        let key = peer.to_string();
        {
            let mut s = self.0.lock().unwrap();
            if s.notify.is_none()
                || s.approvals.len() >= 8
                || s.policies.get(&key) == Some(&Policy::Block)
            {
                return false;
            }
            s.approvals.insert(id.clone(), tx);
            s.push(Event::Sync {
                outgoing,
                peer: key,
                session: session.to_owned(),
                id: id.clone(),
                text,
            });
        }
        let _guard = Ticket(self.clone(), id);
        matches!(timeout(FIRST, rx).await, Ok(Ok(true)))
    }
    pub(super) async fn accept_sync(
        &self,
        peer: EndpointId,
        session: String,
        mut tx: SendStream,
        mut rx: RecvStream,
    ) -> Result<()> {
        ensure!(self.permit(peer, &session, false, None).await);
        tx.write_all(b"Y").await?;
        let data = timeout(FIRST, rx.read_to_end(MAX)).await??;
        ensure!(!data.is_empty());
        let text = String::from_utf8(data)?;
        ensure!(self.permit(peer, &session, false, Some(text)).await);
        tx.write_all(b"OK").await?;
        tx.finish()?;
        Ok(())
    }
    pub(super) async fn share(
        &self,
        peer: EndpointId,
        conn: Option<Connection>,
        session: String,
        id: String,
        text: String,
    ) {
        let result = timeout(WAIT, async {
            let conn = conn.ok_or_else(|| anyhow::anyhow!("offline"))?;
            let (mut tx, mut rx) = conn.open_bi().await?;
            tx.write_all(SYNC).await?;
            let mut marker = [0];
            rx.read_exact(&mut marker).await?;
            ensure!(&marker == b"Y");
            ensure!(self.permit(peer, &session, true, None).await);
            tx.write_all(text.as_bytes()).await?;
            tx.finish()?;
            ensure!(rx.read_to_end(2).await? == b"OK");
            Ok::<_, anyhow::Error>(())
        })
        .await;
        self.0.lock().unwrap().push(Event::Sent {
            peer: peer.to_string(),
            id,
            ok: matches!(result, Ok(Ok(()))),
        });
    }

    pub(super) fn policies(&self, policies: &BTreeMap<String, Policy>) {
        self.0.lock().unwrap().policies = policies.clone();
    }
    pub(super) fn invalidate(&self, peer: EndpointId) {
        let mut s = self.0.lock().unwrap();
        if s.incoming.as_ref().is_some_and(|r| r.peer == peer) {
            let r = s.incoming.take().unwrap();
            let _ = r.tx.send(Reply::Denied);
            s.push(Event::End { id: r.id });
        }
        if s.pull.as_ref().is_some_and(|r| r.peer == peer) {
            let p = s.pull.take().unwrap();
            s.push(Event::Result {
                id: p.id,
                reply: Reply::Failed,
            });
        }
        s.last.remove(&peer);
    }
    pub(super) async fn fetch(
        &self,
        conn: Option<Connection>,
        id: String,
        mut cancel: oneshot::Receiver<()>,
    ) {
        let request = async {
            let conn = conn.context("offline")?;
            let (mut tx, mut rx) = conn.open_bi().await?;
            tx.write_all(MAGIC).await?;
            tx.write_all(id.as_bytes()).await?;
            // A matching echo confirms ABC1 support before requesting a read.
            let mut echo = [0; 32];
            rx.read_exact(&mut echo).await?;
            ensure!(echo == id.as_bytes());
            tx.write_all(b"GET").await?;
            Ok::<_, anyhow::Error>((tx, rx))
        };
        let task = async {
            let Ok(Ok((_tx, mut rx))) = timeout(FIRST, request).await else {
                return Reply::Unsupported;
            };
            self.0
                .lock()
                .unwrap()
                .push(Event::Waiting { id: id.clone() });
            // JSON strings can expand to six bytes per control character.
            let Ok(bytes) = rx.read_to_end(MAX * 6 + 128).await else {
                return Reply::Failed;
            };
            serde_json::from_slice::<Reply>(&bytes)
                .ok()
                .filter(Reply::valid)
                .unwrap_or(Reply::Failed)
        };
        let reply = tokio::select! {
            biased;
            _=&mut cancel=>return,
            result=timeout(WAIT,task)=>result.unwrap_or(Reply::Expired),
        };
        let mut s = self.0.lock().unwrap();
        if s.pull.as_ref().is_some_and(|p| p.id == id) {
            s.pull = None;
            s.push(Event::Result { id, reply });
        }
    }
    pub(super) async fn receive(
        &self,
        conn: Connection,
        mut tx: SendStream,
        mut rx: RecvStream,
    ) -> Result<()> {
        timeout(FIRST, async {
            let mut id = [0; 32];
            rx.read_exact(&mut id).await?;
            ensure!(id.iter().all(u8::is_ascii_hexdigit));
            tx.write_all(&id).await?;
            let mut get = [0; 3];
            rx.read_exact(&mut get).await?;
            ensure!(&get == b"GET");
            Ok::<_, anyhow::Error>(())
        })
        .await??;
        let reply = self.ask(conn, &mut rx).await;
        timeout(FIRST, tx.write_all(&serde_json::to_vec(&reply)?)).await??;
        tx.finish()?;
        Ok(())
    }
    async fn ask(&self, conn: Connection, rx: &mut RecvStream) -> Reply {
        let peer = conn.remote_id();
        // Local authorization handles are never supplied by a remote peer.
        let id = SecretKey::generate().public().to_string();
        let (tx, answer) = oneshot::channel();
        {
            let mut s = self.0.lock().unwrap();
            let policy = s
                .policies
                .get(&peer.to_string())
                .copied()
                .unwrap_or_default();
            if policy == Policy::Block || s.notify.is_none() {
                return Reply::Denied;
            }
            if s.incoming.is_some()
                || s.last
                    .get(&peer)
                    .is_some_and(|t| t.elapsed() < Duration::from_millis(400))
            {
                return Reply::Busy;
            }
            s.last.insert(peer, Instant::now());
            s.incoming = Some(Incoming {
                id: id.clone(),
                peer,
                tx,
                conn,
                deadline: Instant::now() + WAIT,
            });
            s.push(Event::Ask {
                peer: peer.to_string(),
                id: id.clone(),
                policy,
            });
        }
        let _guard = Guard(self.clone(), id);
        let mut byte = [0];
        tokio::select! {
            biased;
            _=rx.read(&mut byte)=>Reply::Expired,
            result=timeout(WAIT,answer)=>result.ok().and_then(Result::ok).unwrap_or(Reply::Expired)
        }
    }
}
struct Guard(Board, String);
impl Drop for Guard {
    fn drop(&mut self) {
        let mut s = self.0.0.lock().unwrap();
        if s.incoming.as_ref().is_some_and(|r| r.id == self.1) {
            s.incoming = None;
            s.push(Event::End { id: self.1.clone() });
        }
    }
}

#[cfg(test)]
mod sync_tests {
    use super::*;
    extern "C" fn wake() {}
    #[tokio::test]
    async fn sync_denies_unattended_or_blocked_peers_and_withdraws_cancelled_tickets() {
        let board = Board::default();
        let peer = SecretKey::generate().public();
        assert!(!board.permit(peer, "test", false, None).await);
        board.0.lock().unwrap().notify = Some(wake);
        board.policies(&BTreeMap::from([(peer.to_string(), Policy::Block)]));
        assert!(!board.permit(peer, "test", true, None).await);
        board.policies(&BTreeMap::new());
        let b = board.clone();
        let task = tokio::spawn(async move { b.permit(peer, "new", false, None).await });
        tokio::task::yield_now().await;
        assert_eq!(board.0.lock().unwrap().approvals.len(), 1);
        task.abort();
        let _ = task.await;
        assert!(board.0.lock().unwrap().approvals.is_empty());
    }
}
