//! Local discovery and optional internet connections for pinned peers.
#[cfg(feature = "agent")]
pub mod agent;
pub mod clipboard;
mod direct;
mod files;
pub use direct::{Direction, Route};
#[cfg(all(
    debug_assertions,
    any(
        target_os = "macos",
        target_os = "android",
        all(target_os = "ios", target_abi = "sim")
    )
))]
mod simulator;
pub mod sync_history;
use anyhow::{Context, Result, ensure};
use clipboard::{Board, Policy};
use data_encoding::BASE32_NOPAD;
use files::Files;
pub use files::{Transfer, storage};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayMode, SecretKey, Watcher,
    endpoint::{Connection, presets},
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::Write,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use swarm_discovery::{Discoverer, IpClass};
use tokio::{
    sync::{mpsc, watch},
    task::{JoinHandle, JoinSet},
    time::{interval, timeout},
};

const ALPN: &[u8] = b"abox/lan/2";
const PAIR_ALPN: &[u8] = b"abox/ticket/2";
const TICKET_TTL: Duration = Duration::from_secs(300);
type Ticket = [u8; 32];
type TicketRequest = Result<(Connection, iroh::endpoint::SendStream, Ticket)>;

async fn redeem(ep: Endpoint, addr: EndpointAddr, token: Ticket) -> Result<()> {
    let conn = ep.connect(addr, PAIR_ALPN).await?;
    let (mut tx, mut rx) = conn.open_bi().await?;
    tx.write_all(&token).await?;
    tx.finish()?;
    ensure!(rx.read_to_end(1).await? == [1], "邀请不可用");
    Ok(())
}

const DEADLINE: Duration = Duration::from_secs(10);

#[derive(Default, Clone, Serialize)]
pub struct Snapshot {
    pub id: String,
    pub internet: bool,
    pub pairing_peer: Option<String>,
    pub pairing_failed: bool,
    pub relay_ready: bool,
    pub interfaces: usize,
    pub listen_port: u16,
    pub bound: Vec<SocketAddr>,
    pub devices: Vec<Device>,
    pub transfers: Vec<Transfer>,
    pub error: Option<String>,
}

#[derive(Clone, Serialize)]
pub struct Device {
    pub session: Option<String>,
    pub initiated: bool,
    pub route: Route,
    pub id: String,
    pub code: String,
    pub trusted: bool,
    pub clipboard: Policy,
    pub nearby: bool,
    pub connected: bool,
    pub path: Option<String>,
    pub relay_host: Option<String>,
    pub rtt_ms: Option<u64>,
}

#[derive(Serialize, Deserialize)]
struct Identity {
    secret: [u8; 32],
    #[serde(default)]
    listen_port: u16,
    #[serde(default)]
    routes: BTreeMap<String, Route>,
    trusted: BTreeSet<EndpointId>,
    clipboard: BTreeMap<String, Policy>,
}

impl Identity {
    fn load(dir: &Path) -> Result<Self> {
        fs::create_dir_all(dir)?;
        match fs::read_to_string(dir.join("identity.toml")) {
            Ok(data) => Ok(toml::from_str(&data)?),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                let identity = Self {
                    secret: SecretKey::generate().to_bytes(),
                    trusted: BTreeSet::new(),
                    routes: BTreeMap::new(),
                    listen_port: 0,
                    clipboard: BTreeMap::new(),
                };
                identity.save(dir)?;
                Ok(identity)
            }
            Err(e) => Err(e.into()),
        }
    }

    fn save(&self, dir: &Path) -> Result<()> {
        let tmp = dir.join("identity.tmp");
        let mut options = fs::OpenOptions::new();
        options.create(true).write(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&tmp)?;
        file.write_all(toml::to_string(self)?.as_bytes())?;
        file.sync_all()?;
        fs::rename(tmp, dir.join("identity.toml"))?;
        Ok(())
    }
}

fn pairing_code(a: EndpointId, b: EndpointId) -> String {
    let mut hash = blake3::Hasher::new_derive_key("ABox LAN pairing v1");
    hash.update(a.min(b).as_bytes());
    hash.update(a.max(b).as_bytes());
    hash.finalize().to_hex()[..24].to_uppercase()
}

#[derive(Clone, PartialEq, Eq)]
pub enum Mode {
    Local,
    Internet,
    RelayTest,
    Private {
        relay: iroh::RelayUrl,
        relay_only: bool,
    },
}

fn relay_parts(authority: &str) -> Result<(&str, u16)> {
    let Some((host, text)) = authority.split_once(':') else {
        return Ok((authority, 443));
    };
    ensure!(
        (1..=5).contains(&text.len()) && text.bytes().all(|b| b.is_ascii_digit()),
        "无效的中继端口"
    );
    let port = text.parse::<u16>().context("中继端口超出范围")?;
    ensure!(port != 0, "中继端口不能为 0");
    Ok((host, port))
}

fn relay_authority(url: &iroh::RelayUrl) -> Option<String> {
    let host = url.host_str()?.trim_end_matches('.');
    Some(match url.port() {
        Some(port) => format!("{host}:{port}"),
        None => host.to_owned(),
    })
}

impl Mode {
    pub fn private(authority: &str, relay_only: bool) -> Result<Self> {
        let (host, port) = relay_parts(authority)?;
        if let Ok(ip) = host.parse::<Ipv4Addr>() {
            ensure!(
                !ip.is_loopback()
                    && !ip.is_unspecified()
                    && !ip.is_multicast()
                    && !ip.is_broadcast()
                    && !ip.is_link_local(),
                "无效的中继 IP"
            );
            return Ok(Self::Private {
                relay: format!("https://{ip}:{port}/").parse()?,
                relay_only,
            });
        }
        ensure!(
            host.len() <= 253
                && host.contains('.')
                && host.split('.').all(|label| (1..=63).contains(&label.len())
                    && !label.starts_with('-')
                    && !label.ends_with('-')
                    && label
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-'))
                && host
                    .rsplit('.')
                    .next()
                    .is_some_and(|t| t.bytes().any(|b| b.is_ascii_alphabetic())),
            "请输入中继域名"
        );
        let relay: iroh::RelayUrl = format!("https://{host}:{port}/").parse()?;
        ensure!(
            relay
                .domain()
                .is_some_and(|d| d.trim_end_matches('.').eq_ignore_ascii_case(host)),
            "无效的中继域名"
        );
        Ok(Self::Private { relay, relay_only })
    }

    fn paired_addr(&self, id: EndpointId, nearby: &Nearby) -> EndpointAddr {
        let mut addr = nearby
            .get(&id)
            .cloned()
            .unwrap_or_else(|| EndpointAddr::new(id));
        if let Self::Private { relay, relay_only } = self {
            if *relay_only {
                addr = EndpointAddr::new(id);
            }
            addr = addr.with_relay_url(relay.clone());
        }
        addr
    }
}

// Only the durable queue owns these files. The transport may read the
// current item, but never removes it on a failed attempt.
struct QueueItem {
    batch: String,
    item: String,
}
impl QueueItem {
    fn parse(key: &str) -> Result<Self> {
        let (batch, item) = key.split_once('/').context("无效批次")?;
        ensure!(
            batch.len() == 36
                && batch.bytes().enumerate().all(|(i, b)| {
                    if matches!(i, 8 | 13 | 18 | 23) {
                        b == b'-'
                    } else {
                        b.is_ascii_hexdigit()
                    }
                })
                && item.len() == 32
                && item.bytes().all(|b| b.is_ascii_hexdigit()),
            "无效批次"
        );
        Ok(Self {
            batch: batch.into(),
            item: item.into(),
        })
    }

    fn open(&self, dir: &Path) -> Result<fs::File> {
        let base = dir
            .parent()
            .and_then(Path::parent)
            .context("无效队列目录")?;
        let root = base.join("ShareQueue");
        let batch = root.join(&self.batch);
        let path = batch.join(&self.item);
        ensure!(
            root.symlink_metadata()?.is_dir()
                && batch.symlink_metadata()?.is_dir()
                && path.symlink_metadata()?.is_file(),
            "无效队列文件"
        );
        Ok(fs::File::open(path)?)
    }
}
enum SendSource {
    Temporary(files::Cleanup),
    Queued(fs::File, String),
}

enum Command {
    Browse(
        EndpointId,
        String,
        String,
        clipboard::catalog::Query,
        tokio::sync::oneshot::Receiver<()>,
    ),
    Share(EndpointId, String, String, String),
    #[cfg(feature = "agent")]
    Agent(EndpointId, Box<agent::Request>),
    Policy(EndpointId, Policy),
    Fetch(EndpointId, String, tokio::sync::oneshot::Receiver<()>),
    NetworkChange,
    Send(EndpointId, String, String, Option<QueueItem>),
    Respond(String, u8),
    Invite(EndpointId),
    Ticket(Option<EndpointId>, Option<Ticket>, Option<Route>),
    Port(u16),
    Route(EndpointId, Route),
    Trust(EndpointId, bool),
}

pub struct Lan {
    board: Board,
    #[cfg(feature = "agent")]
    agent: agent::Agent,
    commands: mpsc::Sender<Command>,
    state: watch::Receiver<Snapshot>,
}

#[derive(Clone, Default)]
struct Services {
    board: Board,
    #[cfg(feature = "agent")]
    agent: agent::Agent,
}

// A dropped FFI handle only closes the command channel. The old worker
// may still be flushing receipts or shutting down its endpoint. Wait on
// its directory lock on the dedicated worker, never on the UI thread.
fn lock_runtime(dir: &Path, budget: Duration) -> Result<fs::File> {
    fs::create_dir_all(dir)?;
    let file = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(dir.join("runtime.lock"))?;
    let start = Instant::now();
    loop {
        match file.try_lock() {
            Ok(()) => return Ok(file),
            Err(fs::TryLockError::WouldBlock) if start.elapsed() < budget => {
                std::thread::sleep(Duration::from_millis(25));
            }
            Err(fs::TryLockError::WouldBlock) => anyhow::bail!("设备连接目录正在使用"),
            Err(fs::TryLockError::Error(err)) => return Err(err.into()),
        }
    }
}

impl Lan {
    pub fn start(dir: PathBuf) -> Result<Self> {
        Self::open(dir, Mode::Local)
    }

    pub fn open(dir: PathBuf, mode: Mode) -> Result<Self> {
        Self::open_with_port(dir, mode, None)
    }

    /// A daemon can require a stable UDP port on first start, without editing identity files.
    pub fn open_with_port(dir: PathBuf, mode: Mode, listen_port: Option<u16>) -> Result<Self> {
        let (commands, rx) = mpsc::channel(16);
        let (tx, state) = watch::channel(Snapshot::default());
        let services = Services::default();
        let shared = services.clone();
        std::thread::Builder::new()
            .name("abox-lan".into())
            .spawn(move || {
                let result = lock_runtime(&dir, Duration::from_secs(5)).and_then(|_lock| {
                    if rx.is_closed() {
                        return Ok(());
                    }
                    let rt = tokio::runtime::Builder::new_multi_thread()
                        .worker_threads(2)
                        .enable_all()
                        .build()?;
                    rt.block_on(run(dir, mode, rx, &tx, shared, listen_port))
                });
                if let Err(e) = result {
                    tx.send_modify(|s| s.error = Some(e.to_string()));
                }
            })?;
        Ok(Self {
            commands,
            state,
            board: services.board,
            #[cfg(feature = "agent")]
            agent: services.agent,
        })
    }

    pub fn snapshot(&self) -> Snapshot {
        self.state.borrow().clone()
    }

    pub fn network_changed(&self) {
        let _ = self.commands.try_send(Command::NetworkChange);
    }

    pub fn trust(&self, id: &str, enabled: bool) -> Result<()> {
        self.commands
            .try_send(Command::Trust(id.parse()?, enabled))?;
        Ok(())
    }

    pub fn send_file(&self, id: &str, token: String, name: String) -> Result<()> {
        self.enqueue(id, token, name, None)
    }

    pub fn send_queued_file(&self, id: &str, token: String, name: String, key: &str) -> Result<()> {
        self.enqueue(id, token, name, Some(QueueItem::parse(key)?))
    }

    fn enqueue(
        &self,
        id: &str,
        token: String,
        name: String,
        item: Option<QueueItem>,
    ) -> Result<()> {
        ensure!(
            token.len() == 32 && token.bytes().all(|b| b.is_ascii_hexdigit()),
            "无效文件凭据"
        );
        self.commands
            .try_send(Command::Send(id.parse()?, token, name, item))?;
        Ok(())
    }

    pub fn respond_mode(&self, id: String, mode: u8) -> Result<()> {
        ensure!(mode <= 3);
        self.commands.try_send(Command::Respond(id, mode))?;
        Ok(())
    }

    // Local FFI only. The ticket can introduce endpoints, never grant trust.
    pub fn ticket(&self, request: &str) -> Result<()> {
        let parse = |hex: &str| -> Result<Ticket> {
            data_encoding::HEXLOWER
                .decode(hex.as_bytes())?
                .try_into()
                .map_err(|_| anyhow::anyhow!("无效邀请"))
        };
        let cmd = match request.split_once(':') {
            None if request == "cancel" => Command::Ticket(None, None, None),
            Some(("offer", hex)) => Command::Ticket(None, Some(parse(hex)?), None),
            Some((id, hex)) => Command::Ticket(Some(id.parse()?), Some(parse(hex)?), None),
            _ => anyhow::bail!("无效邀请"),
        };
        self.commands.try_send(cmd)?;
        Ok(())
    }

    pub fn invite(&self, id: &str) -> Result<()> {
        self.commands.try_send(Command::Invite(id.parse()?))?;
        Ok(())
    }
}

fn private(ip: IpAddr) -> Option<Ipv4Addr> {
    match ip {
        IpAddr::V4(v) if v.is_private() || v.is_link_local() => Some(v),
        _ => None,
    }
}

type Nearby = BTreeMap<EndpointId, EndpointAddr>;

fn advertise(
    endpoint: &Endpoint,
    ips: &[Ipv4Addr],
    tx: mpsc::Sender<EndpointAddr>,
) -> Result<swarm_discovery::DropGuard> {
    let me = endpoint.id();
    let port = endpoint
        .bound_sockets()
        .into_iter()
        .find(SocketAddr::is_ipv4)
        .context("缺少 IPv4 端口")?
        .port();
    let name = BASE32_NOPAD.encode(me.as_bytes()).to_ascii_lowercase();
    let discovery = Discoverer::new_interactive("abox-lan".into(), name)
        .with_ip_class(IpClass::V4Only)
        .with_multicast_interfaces_v4(ips.to_vec())
        .with_addrs(port, ips.iter().copied().map(IpAddr::V4))
        .with_cadence(Duration::from_secs(2))
        .with_callback(move |name, peer| {
            let Ok(id) = name.parse::<EndpointId>() else {
                return;
            };
            if id == me {
                return;
            }
            let mut addr = EndpointAddr::new(id);
            if !peer.is_expiry() {
                for &(ip, port) in peer.addrs().iter().take(16) {
                    if private(ip).is_some() && port != 0 {
                        addr = addr.with_ip_addr(SocketAddr::new(ip, port));
                    }
                }
            }
            let _ = tx.try_send(addr);
        });
    Ok(discovery.spawn(&tokio::runtime::Handle::current())?)
}

/// Restrict the diagnostic endpoint's UDP sockets to one IPv4 source.
#[cfg(feature = "direct-probe")]
pub fn probe_bind(
    builder: iroh::endpoint::Builder,
    enabled: bool,
) -> Result<(iroh::endpoint::Builder, Option<Ipv4Addr>)> {
    if !enabled {
        return Ok((builder, None));
    }
    let bind_ip = std::env::var("ABOX_PROBE_IPV4")
        .ok()
        .map(|s| s.parse::<std::net::Ipv4Addr>())
        .transpose()?;
    let builder = if let Some(ip) = bind_ip {
        anyhow::ensure!(!ip.is_unspecified());
        builder
            .clear_ip_transports()
            .bind_addr(std::net::SocketAddrV4::new(ip, 0))?
    } else {
        builder
    };
    Ok((builder, bind_ip))
}

#[cfg(feature = "direct-probe")]
pub fn check_probe_bind(ep: &Endpoint, bind_ip: Option<Ipv4Addr>) -> Result<()> {
    if let Some(ip) = bind_ip {
        let bound = ep.bound_sockets();
        anyhow::ensure!(bound.len() == 1 && bound[0].ip() == ip);
        eprintln!("UDP bind {}", bound[0]);
    }
    Ok(())
}

fn path_info(
    conn: &Connection,
    nets: &[netdev::ipnet::Ipv4Net],
) -> Option<(String, u64, Option<String>)> {
    let paths = conn.paths();
    let path = paths.iter().find(|p| p.is_selected())?;
    let kind = match path.remote_addr() {
        iroh::TransportAddr::Relay(_) => "relay",
        iroh::TransportAddr::Ip(addr) => match private(addr.ip()) {
            Some(ip) if nets.iter().any(|net| net.contains(&ip)) => "lan",
            Some(_) => "direct",
            None if addr.ip().is_loopback()
                || matches!(addr.ip(), IpAddr::V6(v) if v.is_unique_local() || v.is_unicast_link_local() || v.segments()[0] & 0xffc0 == 0xfec0) =>
            {
                "direct"
            }
            None => "internet",
        },
        _ => "unknown",
    };
    let host = match path.remote_addr() {
        iroh::TransportAddr::Relay(url) => relay_authority(url),
        _ => None,
    };
    Some((kind.into(), path.rtt().as_millis() as u64, host))
}

// Both peers prefer the smaller key's dial in a race. Keep a verified
// inbound connection in reserve until the preferred dial proves usable.
fn prefer_inbound(online: bool, lower_peer: bool, dialing: bool) -> bool {
    !online && lower_peer && dialing
}

struct Session {
    dial: bool,
    epoch: String,
    send: mpsc::Sender<(SendSource, String)>,
    link: watch::Receiver<Option<Connection>>,
    task: JoinHandle<Result<()>>,
    online: Arc<AtomicBool>,
}

impl Drop for Session {
    fn drop(&mut self) {
        if let Some(c) = self.link.borrow().as_ref() {
            c.close(0u32.into(), b"session ended");
        }
        self.task.abort();
    }
}

impl Session {
    fn start(
        conn: impl Future<Output = Result<Connection>> + Send + 'static,
        dial: bool,
        files: Files,
        errors: mpsc::Sender<String>,
        services: Services,
    ) -> Self {
        let online = Arc::new(AtomicBool::new(false));
        let flag = online.clone();
        let epoch = iroh::SecretKey::generate().public().to_string();
        let session = epoch.clone();
        let (ready, link) = watch::channel(None);
        let (send, mut requests) = mpsc::channel::<(SendSource, String)>(2);
        let task = tokio::spawn(async move {
            let board = services.board;
            let conn = timeout(Duration::from_secs(24), conn).await??;
            let heartbeat_timeout = if conn.paths().iter().any(|p| p.is_selected() && p.is_relay())
            {
                Duration::from_secs(45)
            } else {
                DEADLINE
            };
            let established = || {
                if !flag.swap(true, Ordering::Relaxed) {
                    ready.send_replace(Some(conn.clone()));
                }
            };
            let ping = async {
                if !dial {
                    return std::future::pending::<Result<()>>().await;
                }
                loop {
                    timeout(heartbeat_timeout, async {
                        let (mut tx, mut rx) = conn.open_bi().await?;
                        tx.write_all(b"ping").await?;
                        tx.finish()?;
                        ensure!(rx.read_to_end(4).await? == b"pong");
                        Ok::<_, anyhow::Error>(())
                    })
                    .await??;
                    established();
                    tokio::time::sleep(Duration::from_secs(3)).await;
                }
            };
            tokio::pin!(ping);
            let mut control = JoinSet::new();
            let mut clips = JoinSet::new();
            let mut jobs = JoinSet::new();
            let mut last_ping = Instant::now();
            loop {
                tokio::select! {
                    result=&mut ping=>return result,
                    _=tokio::time::sleep_until((last_ping+heartbeat_timeout).into()),if !dial=>anyhow::bail!("心跳超时"),
                    Some((source,name))=requests.recv()=>{
                        let (files,conn,errors)=(files.clone(),conn.clone(),errors.clone());
                        jobs.spawn(async move{
                            let result=match source {
                                SendSource::Temporary(tmp)=>files.send(conn,tmp.0.clone(),name).await,
                                SendSource::Queued(file,token)=>files.send_inner(conn,tokio::fs::File::from_std(file),name,None,token).await,
                            };
                            if let Err(e)=result{let _=errors.try_send(e.to_string());}
                        });
                    }
                    stream=conn.accept_bi()=>{
                        let (mut tx,mut rx)=stream?;
                        let mut prefix=[0;4];
                        timeout(DEADLINE,rx.read_exact(&mut prefix)).await??;
                        if &prefix==b"ping" && !dial {
                            tx.write_all(b"pong").await?;
                            tx.finish()?;
                            last_ping=Instant::now();
                            established();
                        } else if &prefix==clipboard::catalog::CONTROL && flag.load(Ordering::Relaxed) && control.len()<4 {
                            let (board,conn,epoch,files)=(board.clone(),conn.clone(),session.clone(),files.clone());
                            control.spawn(async move{let _=board.serve_directory(conn,epoch,files,tx,rx,true).await;});
                        } else if &prefix==clipboard::catalog::MAGIC && flag.load(Ordering::Relaxed) && jobs.len()<4 {
                            let (board,conn,epoch,files)=(board.clone(),conn.clone(),session.clone(),files.clone());
                            jobs.spawn(async move{let _=board.serve_directory(conn,epoch,files,tx,rx,false).await;});
                        } else if &prefix==clipboard::SYNC && flag.load(Ordering::Relaxed) && clips.len()<2 {
                            let (board,peer,epoch)=(board.clone(),conn.remote_id(),session.clone());
                            clips.spawn(async move{let _=board.accept_sync(peer,epoch,tx,rx).await;});
                        } else if &prefix==clipboard::MAGIC && flag.load(Ordering::Relaxed) && clips.len()<2 {
                            let (board,conn)=(board.clone(),conn.clone());
                            clips.spawn(async move{let _=board.receive(conn,tx,rx).await;});
                        } else if &prefix==files::TREE && flag.load(Ordering::Relaxed) && jobs.len()<4 {
                            let (files,peer,epoch)=(files.clone(),conn.remote_id(),session.clone());
                            jobs.spawn(async move{let _=files.receive_tree(peer,tx,rx,epoch,None).await;});
                        } else if &prefix==files::MAGIC && flag.load(Ordering::Relaxed) && jobs.len()<4 {
                            let files=files.clone();
                            let id=conn.remote_id();
                            let epoch=session.clone(); jobs.spawn(async move{let _=files.receive(id,tx,rx,epoch,None).await;});
                        } else {
                            #[cfg(feature = "agent")]
                            if &prefix==agent::MAGIC && flag.load(Ordering::Relaxed) && jobs.len()<4 {
                                let lab=services.agent.clone();
                                let peer=conn.remote_id();
                                let epoch=session.clone();
                                jobs.spawn(async move{let _=lab.receive(peer,tx,rx,epoch).await;}); continue;
                            }
                            #[cfg(feature="agent")]
                            if &prefix==agent::FILE_MAGIC && flag.load(Ordering::Relaxed) && jobs.len()<4 {
                                let (lab,epoch,files,conn)=(services.agent.clone(),session.clone(),files.clone(),conn.clone());
                                jobs.spawn(async move{let _=lab.serve_files(conn,epoch,files,tx,rx).await;});
                            }
                        }
                    }
                    Some(_)=control.join_next(), if !control.is_empty()=>{}
                    Some(_)=clips.join_next(), if !clips.is_empty()=>{}
                    Some(_)=jobs.join_next(), if !jobs.is_empty()=>{}
                }
            }
        });
        Self {
            dial,
            epoch,
            task,
            online,
            link,
            send,
        }
    }
}

// Reconnect established peers quickly. Repeated failed handshakes back off
// independently so an unreachable peer never gates a newly discovered one.
fn reconnect_delay(failures: u32, lower_key: bool) -> Duration {
    let millis = (300_u64 << failures.min(8)).min(60_000);
    Duration::from_millis(if lower_key {
        millis
    } else {
        (millis + 250).min(60_000)
    })
}

async fn bind_endpoint(mode: &Mode, identity: &Identity, port: u16) -> Result<Endpoint> {
    let builder = match mode {
        Mode::Private { relay, relay_only } => {
            let builder = Endpoint::builder(presets::Minimal)
                .relay_mode(RelayMode::custom([relay.clone()]))
                .min_relay_protocol_version(iroh::RelayProtocolVersion::V3);
            #[cfg(debug_assertions)]
            let builder = if relay.host_str().is_some_and(|host| {
                Some(host) == option_env!("ABOX_TEST_RELAY_IP") && host.parse::<Ipv4Addr>().is_ok()
            }) {
                let der = data_encoding::HEXLOWER.decode(
                    option_env!("ABOX_TEST_CA_HEX")
                        .context("缺少调试证书")?
                        .as_bytes(),
                )?;
                builder.ca_tls_config(iroh::tls::CaTlsConfig::custom_roots([der.into()]))
            } else {
                builder
            };
            // A private CA applies only to the configured relay, never to public mode.
            let builder = match (
                option_env!("ABOX_RELAY_HOST")
                    .and_then(|authority| relay_parts(authority).ok())
                    .map(|(host, _)| host),
                option_env!("ABOX_RELAY_CA_HEX"),
            ) {
                (Some(name), Some(hex))
                    if relay
                        .domain()
                        .is_some_and(|d| d.trim_end_matches('.').eq_ignore_ascii_case(name)) =>
                {
                    let der = data_encoding::HEXLOWER.decode(hex.as_bytes())?;
                    ensure!(!der.is_empty(), "自建中继 CA 不能为空");
                    builder.ca_tls_config(iroh::tls::CaTlsConfig::custom_roots([der.into()]))
                }
                _ => builder,
            };
            if *relay_only {
                builder.clear_ip_transports()
            } else {
                builder
            }
        }
        Mode::Local => Endpoint::builder(presets::Minimal).relay_mode(RelayMode::Disabled),
        Mode::Internet => Endpoint::builder(presets::N0),
        Mode::RelayTest => Endpoint::builder(presets::N0).clear_ip_transports(),
    };
    #[cfg(feature = "direct-probe")]
    let (builder, bind_ip) = probe_bind(builder, *mode == Mode::Internet)?;
    let builder = if port != 0 {
        builder
            .clear_ip_transports()
            .bind_addr(SocketAddr::from(([0, 0, 0, 0], port)))?
            .bind_addr(SocketAddr::from(([0u16; 8], port)))?
    } else {
        builder
    };
    let endpoint = builder
        .secret_key(SecretKey::from_bytes(&identity.secret))
        .alpns(vec![ALPN.to_vec(), PAIR_ALPN.to_vec()])
        .bind()
        .await?;
    #[cfg(feature = "direct-probe")]
    check_probe_bind(&endpoint, bind_ip)?;
    Ok(endpoint)
}

async fn run(
    dir: PathBuf,
    mode: Mode,
    mut commands: mpsc::Receiver<Command>,
    state: &watch::Sender<Snapshot>,
    services: Services,
    listen_port: Option<u16>,
) -> Result<()> {
    let board = services.board.clone();
    let mut identity = Identity::load(&dir).context("无法读取本机身份")?;
    board.policies(&identity.clipboard);
    let mut pulls = JoinSet::new();
    let files = Files::new(&dir)?;
    #[cfg(feature = "agent")]
    services.agent.attach(files.clone());
    let (errors, mut alerts) = mpsc::channel(16);
    let internet = mode != Mode::Local;
    let relay_only = matches!(
        mode,
        Mode::RelayTest
            | Mode::Private {
                relay_only: true,
                ..
            }
    );
    if let Some(port) = listen_port {
        identity.listen_port = port;
    }
    let port = if relay_only { 0 } else { identity.listen_port };
    let (endpoint, port_error) = match bind_endpoint(&mode, &identity, port).await {
        Err(_) if port != 0 && listen_port.is_none() => (
            bind_endpoint(&mode, &identity, 0).await?,
            Some(format!("UDP 端口 {port} 不可用，已临时使用自动端口")),
        ),
        result => (result?, None),
    };
    let me = endpoint.id();
    let mut relay_status = endpoint.home_relay_status();
    let mut nets = vec![];
    let mut failures = BTreeMap::<EndpointId, (u32, Instant)>::new();
    let mut nearby = Nearby::new();
    // A phone may send multicast while filtering incoming advertisements.
    // Keep the authenticated initiator visible long enough to compare codes.
    let mut invitations = BTreeMap::<EndpointId, Instant>::new();
    let mut offer: Option<(Ticket, Instant)> = None;
    let mut paired: Option<(EndpointId, Instant)> = None;
    let mut pairing_failed = false;
    let mut ticket_route: Option<Route> = None;
    let mut reserves = BTreeMap::<EndpointId, (Instant, Connection)>::new();
    let mut calls = JoinSet::new();
    let mut requests = JoinSet::<Result<TicketRequest, tokio::time::error::Elapsed>>::new();
    let mut sessions = BTreeMap::<EndpointId, Session>::new();
    let mut incoming = JoinSet::new();
    let mut outgoing = JoinSet::new();
    let (tx, mut events) = mpsc::channel::<EndpointAddr>(128);
    let mut interfaces = vec![];
    let mut discovery = None;
    #[cfg(all(
        debug_assertions,
        any(
            target_os = "macos",
            target_os = "android",
            all(target_os = "ios", target_abi = "sim")
        )
    ))]
    let mut simulator_jobs = JoinSet::new();
    let mut tick = interval(Duration::from_secs(1));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut retry = interval(Duration::from_secs(60));
    retry.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut error = None;
    let mut discovery_error = None;
    loop {
        tokio::select! {
            Some(_)=pulls.join_next(),if !pulls.is_empty()=>{}
            _ = tick.tick() => {
                let mut ips: Vec<_> = endpoint.addr().ip_addrs().filter_map(|a| private(a.ip())).collect();
                ips.sort_unstable();
                ips.dedup();
                if ips != interfaces {
                    nets = netdev::get_interfaces().into_iter().flat_map(|i| i.ipv4).filter(|n|ips.contains(&n.addr())).collect();
                    failures.clear();
                    retry.reset_immediately();
                    discovery.take();
                    #[cfg(all(debug_assertions, any(target_os="macos", target_os="android", all(target_os="ios",target_abi="sim"))))]
                    {
                        simulator_jobs.shutdown().await;
                        if !ips.is_empty() {
                            simulator::start(&mut simulator_jobs, &endpoint, &ips, tx.clone());
                        }
                    }
                    nearby.clear();
                    invitations.clear();
                    if !ips.is_empty() {
                        match advertise(&endpoint, &ips, tx.clone()) {
                            Ok(service) => {discovery=Some(service); discovery_error=None;}
                            Err(_) => discovery_error=Some("本地组播不可用，请检查网络权限".to_string()),
                        }
                    }
                    interfaces = ips;
                }
                if offer.is_some_and(|(_,at)| at.elapsed() >= TICKET_TTL) {offer=None;}
                if paired.is_some_and(|(_,at)| at.elapsed() >= TICKET_TTL) {paired=None;}
                invitations.retain(|_,at| at.elapsed() < Duration::from_secs(30));
                reserves.retain(|&id,(at,conn)| {
                    if !identity.trusted.contains(&id) || conn.close_reason().is_some()
                        || sessions.get(&id).is_some_and(|s|s.online.load(Ordering::Acquire)) { return false; }
                    if at.elapsed()<Duration::from_millis(650)
                        && sessions.get(&id).is_some_and(|s|!s.task.is_finished()) {return true;}
                    let inbound=conn.clone();
                    sessions.insert(id,Session::start(async move {Ok(inbound)},false,files.clone(),errors.clone(),services.clone()));
                    false
                });
                sessions.retain(|&id,s| {
                    if s.online.load(Ordering::Relaxed) {failures.remove(&id);}
                    if !s.task.is_finished() {return true;}
                    let n=failures.get(&id).map_or(0,|v|v.0).min(8);
                    failures.insert(id,(n+1, Instant::now()+reconnect_delay(n,me<id)));
                    retry.reset_immediately();
                    false
                });
            }
            Some(addr) = events.recv() => {
                if addr.id == me { continue; }
                if addr.addrs.is_empty() { nearby.remove(&addr.id); }
                else if nearby.len() < 128 || identity.trusted.contains(&addr.id) || nearby.contains_key(&addr.id) {
                    if nearby.get(&addr.id)!=Some(&addr) {
                        failures.remove(&addr.id);
                        // A restarted peer advertises a different port. Retire only
                        // an unfinished outbound dial to a superseded LAN address.
                        if !internet && identity.routes.get(&addr.id.to_string()).is_none_or(|r|r.direction==Direction::Auto) && nearby.contains_key(&addr.id) &&
                            sessions.get(&addr.id).is_some_and(|s| s.dial &&
                                !s.online.load(Ordering::Relaxed)) {
                            sessions.remove(&addr.id);
                        }
                        if identity.trusted.contains(&addr.id) && !sessions.contains_key(&addr.id) {
                            retry.reset_immediately();
                        }
                    }
                    nearby.insert(addr.id, addr);
                }
            }
            Some(message)=alerts.recv()=>error=Some(message),
            cmd = commands.recv() => {
                let (id,enabled) = match cmd {
                    None => break,
                    #[cfg(feature = "agent")]
                    Some(Command::Agent(peer,request))=>{
                        let conn = sessions.get(&peer)
                            .filter(|s| s.online.load(Ordering::Relaxed) && identity.trusted.contains(&peer))
                            .and_then(|s| s.link.borrow().clone());
                        pulls.spawn(services.agent.clone().run(*request,conn));
                        continue
                    }
                    Some(Command::Browse(peer,epoch,id,query,rx))=>{
                        let conn=sessions.get(&peer)
                           .filter(|s|s.epoch==epoch&&s.online.load(Ordering::Relaxed)&&identity.trusted.contains(&peer))
                           .and_then(|s|s.link.borrow().clone());
                        let (board,files)=(board.clone(),files.clone());
                        pulls.spawn(async move{board.browse(conn,files,id,query,rx).await;});
                        continue
                    }
                    Some(Command::Share(peer,epoch,id,text))=>{
                        let conn=sessions.get(&peer)
                           .filter(|s|s.epoch==epoch&&s.online.load(Ordering::Relaxed)&&identity.trusted.contains(&peer)&&identity.clipboard.get(&peer.to_string())!=Some(&Policy::Block))
                           .and_then(|s|s.link.borrow().clone());
                        let board=board.clone();
                        pulls.spawn(async move{board.share(peer,conn,epoch,id,text).await;});
                        continue
                    }
                    Some(Command::Fetch(id,token,rx))=>{
                        let conn=sessions.get(&id).and_then(|s|s.link.borrow().clone());
                        let board=board.clone();
                        pulls.spawn(async move{board.fetch(conn,token,rx).await;});
                        continue
                    }
                    Some(Command::Policy(id,policy))=>{
                        if !identity.trusted.contains(&id){continue;}
                        let previous=identity.clipboard.clone();
                        identity.clipboard.insert(id.to_string(),policy);
                        if identity.save(&dir).is_err(){
                            identity.clipboard=previous;
                            error=Some("无法保存剪贴板授权".into());
                        } else {error=None;}
                        board.policies(&identity.clipboard);
                        board.invalidate(id);
                        continue
                    }
                    Some(Command::NetworkChange)=>{
                        endpoint.network_change().await;
                        failures.clear();
                        retry.reset_immediately();
                        continue;
                    }
                    Some(Command::Send(id,token,name,item))=>{
                        let source=match item {
                            None=>SendSource::Temporary(files::Cleanup(dir.join("outbox").join(token))),
                            Some(key)=>match key.open(&dir) {
                                Ok(file)=>SendSource::Queued(file,token),
                                Err(_)=>{error=Some("无法读取队列文件".into());continue;}
                            },
                        };
                        error=if sessions.get(&id).filter(|s|s.online.load(Ordering::Relaxed)).is_some_and(|s|s.send.try_send((source,name)).is_ok()) {
                            None
                        }else{Some("设备未连接，请重试".into())};
                        continue
                    }
                    Some(Command::Respond(id,answer))=>{
                        if !files.respond(&id,answer){error=Some("接收邀请已过期".into());}
                        continue
                    }
                    Some(Command::Trust(id, enabled)) => (id, enabled),
                    Some(Command::Port(port))=>{
                        let old=identity.listen_port;
                        identity.listen_port=port;
                        if identity.save(&dir).is_err(){identity.listen_port=old;error=Some("无法保存端口".into());}else{error=None;}
                        continue;
                    }
                    Some(Command::Route(id,route))=>{
                        if !identity.trusted.contains(&id){continue;}
                        let old=identity.routes.clone();
                        if route==Route::default() {identity.routes.remove(&id.to_string());}
                        else {identity.routes.insert(id.to_string(),route);}
                        if identity.save(&dir).is_err(){identity.routes=old;error=Some("无法保存直连地址".into());}
                        else {
                            error=None;
                            reserves.remove(&id);
                            if sessions.get(&id).is_some_and(|s|!s.online.load(Ordering::Acquire)){sessions.remove(&id);}
                            failures.remove(&id);
                            retry.reset_immediately();
                        }
                        continue;
                    }
                    Some(Command::Ticket(peer,ticket,route)) => {
                        ticket_route=route;
                        calls.abort_all();
                        calls = JoinSet::new();
                        offer=None;
                        paired=None;
                        pairing_failed=false;
                        match (peer,ticket) {
                            (None,Some(token))=>offer=Some((token,Instant::now())),
                            (Some(id),Some(token)) if id!=me && !identity.trusted.contains(&id)=>{
                                let ep=endpoint.clone();
                                let addr=mode.paired_addr(id,&nearby);
                                let direct=ticket_route.clone();
                                let request=async move {
                                    let target=if let Some(hints)=direct {
                                        ensure!(!relay_only);
                                        hints.resolve(EndpointAddr::new(id)).await?
                                    } else {addr};
                                    redeem(ep,target,token).await
                                };
                                calls.spawn(async move {(id,matches!(timeout(Duration::from_secs(25),request).await,Ok(Ok(()))))});
                            }
                            (Some(_),_)=>pairing_failed=true,
                            _=>{}
                        }
                        continue;
                    }
                    Some(Command::Invite(id)) => {
                        // Manual, mutual ID entry. Show the same comparison code as LAN
                        // pairing, without opening incoming streams to untrusted IDs.
                        if internet && id != me && !identity.trusted.contains(&id)
                            && !nearby.contains_key(&id)
                            && (invitations.len() < 64 || invitations.contains_key(&id)) {
                            invitations.insert(id, Instant::now());
                        }
                        if let Some(addr) = nearby.get(&id).cloned()
                            && !identity.trusted.contains(&id) && outgoing.len() < 4 {
                            let ep = endpoint.clone();
                            outgoing.spawn(async move {
                                if let Ok(Ok(conn)) = timeout(DEADLINE, ep.connect(addr, ALPN)).await {
                                    let _ = timeout(DEADLINE, conn.closed()).await;
                                }
                            });
                        }
                        continue;
                    }
                };
                if enabled && !nearby.contains_key(&id) && !invitations.contains_key(&id) && !paired.is_some_and(|(p,_)|p==id) { error = Some("设备已离线".into()); continue }
                let previous = identity.trusted.clone();
                let policies=identity.clipboard.clone();
                let routes=identity.routes.clone();
                if !enabled {identity.routes.remove(&id.to_string());}
                else if paired.is_some_and(|(p,_)|p==id) && let Some(route)=ticket_route.clone() {
                    identity.routes.insert(id.to_string(),route);
                }
                if !enabled{identity.clipboard.remove(&id.to_string());}
                if enabled { identity.trusted.insert(id); } else { identity.trusted.remove(&id); }
                if identity.save(&dir).is_err() {
                    identity.trusted = previous;
                    identity.clipboard=policies;identity.routes=routes;
                    error = Some("无法保存配对设置".into());
                } else {
                    error = None;
                    if !enabled { reserves.remove(&id);sessions.remove(&id); board.invalidate(id);board.policies(&identity.clipboard); }
                    failures.remove(&id);
                    retry.reset_immediately();
                }
            }
            _ = retry.tick() => {
                // Either side can initiate if only one received multicast.
                let now = Instant::now();
                let mut next = now + Duration::from_secs(60);
                for &id in &identity.trusted {
                    let route=identity.routes.get(&id.to_string()).cloned().unwrap_or_default();
                    if !sessions.contains_key(&id) && route.can_dial(nearby.contains_key(&id),internet,relay_only) {
                        if let Some((_, at)) = failures.get(&id) && *at > now {
                            next = next.min(*at);
                            continue;
                        }
                        let ep = endpoint.clone();
                        let addr=if route.direction==Direction::Dial {EndpointAddr::new(id)}else{mode.paired_addr(id, &nearby)};
                        // A restarted LAN peer may have a new port while discovery still
                        // points to the old one. Keep the longer budget for relay setup.
                        sessions.insert(id, Session::start(async move {
                            let addr=if relay_only || route.addresses.is_empty(){addr}else{route.resolve(addr).await?};
                            let connect = ep.connect(addr, ALPN);
                            if internet { Ok(connect.await?) }
                            else { Ok(timeout(Duration::from_secs(5), connect).await??) }
                        }, true,files.clone(),errors.clone(),services.clone()));
                    }
                }
                retry.reset_at(next.into());
            }
            Some(_) = outgoing.join_next(), if !outgoing.is_empty() => {}
            Some(result) = calls.join_next(), if !calls.is_empty() => {
                if let Ok((id,true))=result {paired=Some((id,Instant::now()));}
                else {pairing_failed=true;}
            }
            Some(result) = requests.join_next(), if !requests.is_empty() => {
                if let Ok(Ok(Ok((conn,mut tx,token))))=result {
                    let id=conn.remote_id();
                    if id!=me && !identity.trusted.contains(&id) &&
                       offer.is_some_and(|(secret,at)|at.elapsed()<TICKET_TTL && secret==token) {
                        offer=None;
                        paired=Some((id,Instant::now()));
                        outgoing.spawn(async move {
                            if tx.write_all(&[1]).await.is_ok() && tx.finish().is_ok(){
                                let _=timeout(DEADLINE,conn.closed()).await;
                            }
                        });
                    }else {conn.close(0u32.into(),b"invalid ticket");}
                }
            }
            Some(request) = endpoint.accept() => {
                if incoming.len() >= 16 {request.refuse();}
                else {incoming.spawn(async move {timeout(DEADLINE, async { request.await }).await});}
            }
            Some(result) = incoming.join_next(), if !incoming.is_empty() => {
                if let Ok(Ok(Ok(conn))) = result {
                    let id = conn.remote_id();
                    if conn.alpn() == PAIR_ALPN {
                        if offer.is_none() || requests.len() >= 8 {
                            conn.close(0u32.into(), b"no invite");
                        }else{
                            requests.spawn(timeout(DEADLINE,async move {
                                let (tx,mut rx)=conn.accept_bi().await?;
                                let mut token=[0u8;32];
                                rx.read_exact(&mut token).await?;
                                Ok::<_,anyhow::Error>((conn,tx,token))
                            }));
                        }
                        continue;
                    }
                    let local = conn.paths().iter().any(|path| {
                        path.is_selected() && matches!(path.remote_addr(), iroh::TransportAddr::Ip(addr) if private(addr.ip()).is_some())
                    });
                    let route=identity.routes.get(&id.to_string());
                    if route.is_some_and(|r|r.direction==Direction::Dial)
                        || !(local || (internet || route.is_some()) && identity.trusted.contains(&id)) || id == me {
                        conn.close(0u32.into(), b"LAN only");
                        continue;
                    }
                    if local && (invitations.len() < 64 || invitations.contains_key(&id)) {
                        invitations.insert(id, Instant::now());
                    }
                    // Simultaneous dials converge on the lower key's outbound connection.
                    let accept = sessions.get(&id).is_none_or(|s| s.task.is_finished() ||
                        prefer_inbound(s.online.load(Ordering::Acquire), id < me, s.dial));
                    if accept && identity.trusted.contains(&id) {
                        reserves.remove(&id);
                        sessions.insert(id, Session::start(async move {Ok(conn)}, false,files.clone(),errors.clone(),services.clone()));
                    } else if identity.trusted.contains(&id) && sessions.get(&id).is_some_and(|s|
                        s.dial && !s.online.load(Ordering::Acquire)) {
                        reserves.entry(id).or_insert((Instant::now(),conn));
                    } else {
                        conn.close(0u32.into(), b"not paired or duplicate");
                    }
                }
            }
        }
        let ids: BTreeSet<_> = identity
            .trusted
            .iter()
            .chain(nearby.keys())
            .chain(invitations.keys())
            .chain(paired.as_ref().map(|v| &v.0))
            .copied()
            .collect();
        let devices = ids
            .into_iter()
            .map(|id| {
                let info = sessions.get(&id).and_then(|s| {
                    s.link
                        .borrow()
                        .as_ref()
                        .and_then(|conn| path_info(conn, &nets))
                });
                Device {
                    initiated: sessions.get(&id).is_some_and(|s| s.dial),
                    route: identity
                        .routes
                        .get(&id.to_string())
                        .cloned()
                        .unwrap_or_default(),
                    session: sessions.get(&id).map(|s| s.epoch.clone()),
                    path: info.as_ref().map(|p| p.0.clone()),
                    relay_host: info.as_ref().and_then(|p| p.2.clone()),
                    rtt_ms: info.map(|p| p.1),
                    id: id.to_string(),
                    code: pairing_code(me, id),
                    trusted: identity.trusted.contains(&id),
                    clipboard: identity
                        .clipboard
                        .get(&id.to_string())
                        .copied()
                        .unwrap_or_default(),
                    nearby: nearby.contains_key(&id) || invitations.contains_key(&id),
                    connected: sessions
                        .get(&id)
                        .is_some_and(|s| !s.task.is_finished() && s.online.load(Ordering::Relaxed)),
                }
            })
            .collect();
        state.send_replace(Snapshot {
            id: me.to_string(),
            internet,
            pairing_peer: paired.map(|v| v.0.to_string()),
            pairing_failed,
            relay_ready: relay_status.get().iter().any(|r| r.is_connected()),
            interfaces: interfaces.len(),
            listen_port: identity.listen_port,
            bound: endpoint.addr().ip_addrs().copied().collect(),
            transfers: files.snapshot(),
            devices,
            error: error
                .clone()
                .or_else(|| port_error.clone())
                .or_else(|| discovery_error.clone()),
        });
    }
    drop(discovery);
    drop(sessions);
    endpoint.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_writer_per_runtime_directory() {
        let root =
            std::env::temp_dir().join(format!("abox-lock-{}", SecretKey::generate().public()));
        let first = lock_runtime(&root, Duration::ZERO).unwrap();
        assert!(lock_runtime(&root, Duration::ZERO).is_err());
        let other = lock_runtime(&root.join("other"), Duration::ZERO).unwrap();
        drop(first);
        drop(lock_runtime(&root, Duration::ZERO).unwrap());
        drop(other);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn inbound_arbitration_preserves_live_links() {
        assert!(!prefer_inbound(true, true, true));
        assert!(!prefer_inbound(false, false, true));
        assert!(prefer_inbound(false, true, true));
    }

    #[test]
    fn queued_payload_is_borrowed_and_rejects_path_traversal() -> Result<()> {
        let tmp = std::env::temp_dir().join(format!("abox-q-{}", SecretKey::generate().public()));
        let dir = tmp.join("abox/lan");
        let batch = "12345678-1234-1234-1234-1234567890ab";
        let token = "a".repeat(32);
        let key = QueueItem::parse(&format!("{batch}/{token}"))?;
        let base = tmp.join("ShareQueue").join(batch);
        fs::create_dir_all(&base)?;
        let path = base.join(&token);
        fs::write(&path, b"abcd")?;
        drop(key.open(&dir)?);
        assert_eq!(fs::read(&path)?, b"abcd");
        assert!(QueueItem::parse(&format!("../{token}")).is_err());
        assert!(QueueItem::parse(&format!("{batch}/../{token}")).is_err());
        #[cfg(unix)]
        {
            fs::rename(&path, base.join("original"))?;
            std::os::unix::fs::symlink("original", &path)?;
            assert!(key.open(&dir).is_err());
        }
        fs::remove_dir_all(tmp)?;
        Ok(())
    }

    #[test]
    fn retry_is_staggered_fast_and_bounded() {
        assert!(reconnect_delay(0, true) < reconnect_delay(0, false));
        assert!(reconnect_delay(0, false) < Duration::from_secs(1));
        for n in 0..16 {
            assert!(reconnect_delay(n, true) <= reconnect_delay(n + 1, true));
        }
        assert_eq!(reconnect_delay(u32::MAX, false), Duration::from_secs(60));
    }

    #[test]
    fn both_endpoints_compare_the_same_code() {
        let [a, b, c] = std::array::from_fn(|_| SecretKey::generate().public());
        assert_eq!(pairing_code(a, b), pairing_code(b, a));
        assert_ne!(pairing_code(a, b), pairing_code(a, c));
    }

    #[test]
    fn private_addresses_only() {
        for ip in ["127.0.0.1", "224.0.0.251", "0.0.0.0", "8.8.8.8", "::1"] {
            assert!(private(ip.parse().unwrap()).is_none());
        }
        for ip in ["192.168.1.2", "10.1.2.3", "172.16.0.1"] {
            assert!(private(ip.parse().unwrap()).is_some());
        }
    }

    #[test]
    fn private_relay_https_ports() {
        assert!(Mode::private("192.0.2.1:18443", false).is_ok());
        let id = SecretKey::generate().public();
        for (authority, port) in [
            ("relay.example.com", 443),
            ("relay.example.com:443", 443),
            ("relay.example.com:1", 1),
            ("relay.example.com:8443", 8443),
            ("relay.example.com:65535", 65535),
        ] {
            for only in [true, false] {
                let mode = Mode::private(authority, only).unwrap();
                let addr = mode.paired_addr(id, &Nearby::new());
                let url = addr.relay_urls().next().unwrap();
                assert_eq!(url.scheme(), "https");
                assert_eq!(url.port_or_known_default(), Some(port));
                assert_eq!(
                    url.host_str().unwrap().trim_end_matches('.'),
                    "relay.example.com"
                );
                assert_eq!(
                    relay_authority(url).as_deref(),
                    Some(if port == 443 {
                        "relay.example.com"
                    } else {
                        authority
                    })
                );
            }
        }
    }

    #[test]
    fn private_uses_only_explicit_relay_and_paired_id() {
        for invalid in [
            "",
            "localhost",
            "https://relay.example.com",
            "127.0.0.1",
            "a.b:",
            "a.b:0",
            "a.b:65536",
            "a.b:+443",
            "a.b:-1",
            "a.b:443:8443",
            "a.b:8443/path",
            "a.b:8443?query",
            "a.b:8443#fragment",
            "a.b: 443",
            "a.b:443@other.example",
            "127.0.0.1:8443",
            "user@a.b",
            "a..b",
            "x.y/path",
            "-a.b",
            "a.b?x",
        ] {
            assert!(Mode::private(invalid, false).is_err(), "{invalid}");
        }
        let id = SecretKey::generate().public();
        let mut nearby = Nearby::new();
        nearby.insert(
            id,
            EndpointAddr::new(id).with_ip_addr("192.168.0.3:1234".parse().unwrap()),
        );
        for only in [true, false] {
            let mode = Mode::private("relay-cn1.example.com", only).unwrap();
            let addr = mode.paired_addr(id, &nearby);
            assert_eq!(addr.id, id);
            assert_eq!(addr.ip_addrs().count(), usize::from(!only));
            assert_eq!(addr.relay_urls().count(), 1);
            let remote = mode.paired_addr(id, &Nearby::new());
            assert_eq!(remote.relay_urls().count(), 1);
            assert_eq!(remote.ip_addrs().count(), 0);
        }
    }

    // Run only with a disposable loopback TLS relay. No multicast or direct
    // transport is available, so a successful connection requires the ticket.
    #[test]
    #[ignore = "requires a loopback relay, ABOX_TEST_RELAY_IP and ABOX_TEST_CA_HEX"]
    fn ticket_via_loopback_relay() {
        #[track_caller]
        fn wait(mut ready: impl FnMut() -> bool) {
            for _ in 0..250 {
                if ready() {
                    return;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            panic!(
                "relay state timed out at {}",
                std::panic::Location::caller()
            );
        }
        let root =
            std::env::temp_dir().join(format!("abox-relay-{}", SecretKey::generate().public()));
        let mode = Mode::Private {
            relay: "https://127.0.0.1:38443/".parse().unwrap(),
            relay_only: true,
        };
        let a = Lan::open(root.join("a"), mode.clone()).unwrap();
        let b = Lan::open(root.join("b"), mode).unwrap();
        wait(|| a.snapshot().relay_ready && b.snapshot().relay_ready);
        let aid = a.snapshot().id;
        let bid = b.snapshot().id;
        assert!(a.snapshot().devices.is_empty() && b.snapshot().devices.is_empty());
        let token = "42".repeat(32);
        a.ticket(&format!("offer:{token}")).unwrap();
        b.ticket(&format!("{aid}:{token}")).unwrap();
        wait(|| {
            a.snapshot().pairing_peer.as_ref() == Some(&bid)
                && b.snapshot().pairing_peer.as_ref() == Some(&aid)
        });
        assert_eq!(a.snapshot().devices[0].code, b.snapshot().devices[0].code);
        a.trust(&bid, true).unwrap();
        std::thread::sleep(Duration::from_millis(1250));
        assert!(!b.snapshot().devices[0].connected);
        b.trust(&aid, true).unwrap();
        wait(|| {
            [&a, &b].into_iter().all(|node| {
                node.snapshot()
                    .devices
                    .iter()
                    .any(|p| p.connected && p.path.as_deref() == Some("relay"))
            })
        });
        drop((a, b));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    #[ignore = "requires LAN multicast and UDP sockets"]
    fn discovery_pair_restart_and_forget() {
        fn wait(mut ready: impl FnMut() -> bool) {
            for _ in 0..350 {
                if ready() {
                    return;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            panic!("timed out waiting for peer state");
        }
        fn connected(lan: &Lan, id: &str) -> bool {
            lan.snapshot()
                .devices
                .iter()
                .any(|p| p.id == id && p.connected)
        }
        let root =
            std::env::temp_dir().join(format!("abox-test-{}", SecretKey::generate().public()));
        let a = Lan::start(root.join("a")).unwrap();
        let b = Lan::start(root.join("b")).unwrap();
        wait(|| !a.snapshot().id.is_empty() && !b.snapshot().id.is_empty());
        let aid = a.snapshot().id;
        let bid = b.snapshot().id;
        wait(|| a.snapshot().devices.iter().any(|p| p.id == bid));
        wait(|| b.snapshot().devices.iter().any(|p| p.id == aid));
        let token = "01".repeat(32);
        a.ticket(&format!("offer:{token}")).unwrap();
        b.ticket(&format!("{aid}:{}", "02".repeat(32))).unwrap();
        wait(|| b.snapshot().pairing_failed);
        assert!(a.snapshot().pairing_peer.is_none());
        b.ticket(&format!("{aid}:{token}")).unwrap();
        wait(|| {
            a.snapshot().pairing_peer.as_ref() == Some(&bid)
                && b.snapshot().pairing_peer.as_ref() == Some(&aid)
        });
        assert!(!connected(&a, &bid));
        b.ticket(&format!("{aid}:{token}")).unwrap();
        wait(|| b.snapshot().pairing_failed);
        a.invite(&bid).unwrap();
        wait(|| b.snapshot().devices.iter().any(|p| p.id == aid));
        a.trust(&bid, true).unwrap();
        wait(|| {
            a.snapshot()
                .devices
                .iter()
                .any(|p| p.id == bid && p.trusted)
        });
        std::thread::sleep(Duration::from_secs(2));
        assert!(!connected(&a, &bid) && !connected(&b, &aid));
        b.trust(&aid, true).unwrap();
        wait(|| connected(&a, &bid) && connected(&b, &aid));
        drop(a);
        wait(|| !connected(&b, &aid));
        let a = Lan::start(root.join("a")).unwrap();
        wait(|| connected(&a, &bid) && connected(&b, &aid));
        assert_eq!(aid, a.snapshot().id);
        a.trust(&bid, false).unwrap();
        wait(|| !connected(&a, &bid) && !connected(&b, &aid));
        assert!(
            !Identity::load(&root.join("a"))
                .unwrap()
                .trusted
                .contains(&bid.parse::<EndpointId>().unwrap())
        );
        drop((a, b));
        fs::remove_dir_all(root).unwrap();
    }
}
