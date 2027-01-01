//! Rig conversations with scoped tools for
//! the peer selected by the user. The model cannot supply a peer, path or URL.
use super::{Command, Connection, EndpointId, Lan};
use anyhow::{Result, ensure};
use futures_util::{FutureExt, StreamExt};
use iroh::endpoint::{RecvStream, SendStream};
use rig_agent::{prelude::*, tool::ToolContext};
use rig_core::{
    completion::message::Message,
    providers::{anthropic::AnthropicConfig, openai::OpenAIConfig},
    streaming::{Item, StreamEvent},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    convert::Infallible,
    panic::AssertUnwindSafe,
    sync::{Arc, Mutex, MutexGuard},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tokio::{
    sync::{mpsc, oneshot},
    time::timeout,
};

mod shared;
pub(super) use shared::FILE_MAGIC;
use shared::RemoteFiles;
pub(super) const MAGIC: &[u8; 4] = b"AG01";
const TTL: Duration = Duration::from_secs(60);
const MAX_TEXT: usize = 32768;

#[derive(Default, Clone)]
pub(super) struct Agent(Arc<Mutex<Inner>>);

#[derive(Default)]
struct Inner {
    reader: Option<LocalReader>,
    files: Option<super::Files>,
    next_id: u64,
    pending: Option<Approval>,
    cancel: Option<mpsc::Sender<()>>,
    view: View,
}

struct Approval {
    session: String,
    detail: String,
    name: &'static str,
    id: u64,
    peer: EndpointId,
    expires: Instant,
    answer: oneshot::Sender<bool>,
}

#[derive(Default, Serialize)]
struct View {
    peer: String,
    status: &'static str,
    text: String,
    chunks: usize,
    tool: &'static str,
    result: Option<Value>,
    tool_name: &'static str,
    first_ms: Option<u64>,
    elapsed_ms: u64,
    tokens: Option<u64>,
    output_tokens: Option<u64>,
    error: Option<String>,
    rounds: usize,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(deny_unknown_fields)]
struct Info {
    platform: String,
    unix_time: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Protocol {
    Chat,
    Responses,
    Anthropic,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Model {
    protocol: Protocol,
    window: usize,
    url: String,
    name: String,
    key: String,
}

impl Model {
    fn valid(&self) -> bool {
        let Ok(url) = reqwest::Url::parse(&self.url) else {
            return false;
        };
        let local = matches!(url.host_str(), Some("127.0.0.1" | "[::1]"));
        let safe = |s: &str, max| {
            !s.is_empty() && s.len() <= max && s.bytes().all(|b| b.is_ascii_graphic())
        };
        safe(&self.url, 1024)
            && matches!(self.window, 262144 | 524288 | 1048576 | 2097152)
            && safe(&self.name, 160)
            && safe(&self.key, 4096)
            && url.has_host()
            && url.username().is_empty()
            && url.password().is_none()
            && url.query().is_none()
            && url.fragment().is_none()
            && (url.scheme() == "https"
                || (url.scheme() == "http" && local && self.key == "abox-loopback"))
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Context {
    #[serde(default)]
    workspace: bool,
    #[serde(default)]
    workflow: bool,
    #[serde(default)]
    system: String,
    model: Model,
    // Only the explicitly authorized snapshot, never the LAN handle.
    local_devices: Option<Vec<String>>,
    #[serde(default)]
    history: Vec<(String, String)>,
}

impl Context {
    fn valid(&self) -> bool {
        (!self.workspace || (self.local_devices.is_none() && self.history.is_empty()))
            && self.system.len() <= 8192
            && !self.system.contains('\0')
            && self.model.valid()
            && self.local_devices.as_ref().is_none_or(|ids| {
                ids.len() <= 64
                    && ids
                        .iter()
                        .all(|id| id.len() == 10 && id.bytes().all(|b| b.is_ascii_hexdigit()))
            })
            && self.history.len() <= 4096
            && self.history.iter().all(|(q, a)| {
                !q.trim().is_empty()
                    && !a.trim().is_empty()
                    && q.len() <= 16384
                    && a.len() <= MAX_TEXT
            })
            && self
                .history
                .iter()
                .map(|(q, a)| q.len() + a.len())
                .sum::<usize>()
                <= self.model.window
    }
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum Action {
    Start {
        peer: String,
        prompt: String,
        tool: bool,
        context: Box<Context>,
    },
    Answer {
        id: u64,
        allow: bool,
    },
    Cancel,
}

pub(super) struct Request {
    context: Context,
    prompt: String,
    tool: bool,
    cancel: mpsc::Receiver<()>,
}

/// Plain conversations never start discovery, multicast or the relay.
pub struct Chat {
    engine: Agent,
    runtime: tokio::runtime::Runtime,
}

pub type LocalReader = Arc<dyn Fn(Value) -> Value + Send + Sync>;
#[derive(Clone)]
struct ReadLibrary(LocalReader);
impl Tool for ReadLibrary {
    const NAME: &'static str = "linux_library";
    type Args = Value;
    type Output = Value;
    type Error = Infallible;
    fn description(&self) -> String {
        "Query Linux device usage or search authorized files by name. No mutations.".into()
    }
    fn parameters(&self) -> Value {
        json!({"type":"object","properties":{"operation":{"type":"string","enum":["status","search"]},"keyword":{"type":"string"}},"required":["operation"],"additionalProperties":false})
    }
    async fn call(&self, _: &mut ToolContext, args: Value) -> Result<Value, Infallible> {
        let read = self.0.clone();
        Ok(tokio::task::spawn_blocking(move || read(args))
            .await
            .unwrap_or_else(|_| json!({"error":"unavailable"})))
    }
}
impl Chat {
    pub fn with_reader(read: LocalReader) -> Result<Self> {
        let chat = Self::open()?;
        chat.engine.lock().reader = Some(read);
        Ok(chat)
    }
    pub fn open() -> Result<Self> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()?;
        Ok(Self {
            engine: Agent::default(),
            runtime,
        })
    }
    pub fn state(&self) -> Value {
        self.engine.state()
    }
    pub fn command(&self, bytes: &[u8]) -> bool {
        self.engine.command(bytes, |peer, request| {
            if peer.is_some() {
                return false;
            }
            self.runtime.spawn(self.engine.clone().run(request, None));
            true
        })
    }
}

impl Lan {
    pub fn agent_state(&self) -> Value {
        self.agent.state()
    }
    pub fn agent_command(&self, bytes: &[u8]) -> bool {
        self.agent.command(bytes, |peer, request| {
            peer.is_some_and(|id| {
                self.commands
                    .try_send(Command::Agent(id, Box::new(request)))
                    .is_ok()
            })
        })
    }
}

impl Agent {
    fn state(&self) -> Value {
        let state = self.lock();
        let pending = state
            .pending
            .as_ref()
            .map(|a| json!({"id":a.id,"peer":a.peer.to_string(),"name":a.name,"session":a.session,"detail":a.detail}));
        json!({"run":state.view,"busy":state.cancel.is_some(),"pending":pending})
    }
    fn command(
        &self,
        bytes: &[u8],
        dispatch: impl FnOnce(Option<EndpointId>, Request) -> bool,
    ) -> bool {
        let Ok(action) = serde_json::from_slice::<Action>(bytes) else {
            return false;
        };
        let mut state = self.lock();
        match action {
            Action::Answer { id, allow } => state.decide(id, allow),
            Action::Cancel => state
                .cancel
                .as_ref()
                .is_some_and(|tx| tx.try_send(()).is_ok()),
            Action::Start {
                peer,
                prompt,
                tool,
                context,
            } => {
                let target = if peer.is_empty() {
                    None
                } else {
                    let Ok(id) = peer.parse::<EndpointId>() else {
                        return false;
                    };
                    Some(id)
                };
                if (tool && target.is_none())
                    || (context.workspace && (tool || target.is_some()))
                    || (context.local_devices.is_some() && (target.is_some() || tool))
                    || prompt.trim().is_empty()
                    || prompt.len() > 16384
                    || !context.valid()
                    || state.cancel.is_some()
                {
                    return false;
                }
                let (tx, cancel) = mpsc::channel(1);
                if !dispatch(
                    target,
                    Request {
                        prompt,
                        tool,
                        context: *context,
                        cancel,
                    },
                ) {
                    return false;
                }
                state.cancel = Some(tx);
                state.view = View {
                    peer,
                    status: "starting",
                    ..View::default()
                };
                true
            }
        }
    }
}

impl Inner {
    fn decide(&mut self, id: u64, allow: bool) -> bool {
        if self
            .pending
            .as_ref()
            .is_none_or(|p| p.id != id || Instant::now() >= p.expires)
        {
            return false;
        }
        self.pending.take().unwrap().answer.send(allow).is_ok()
    }
}

// Dropping the receive task (including trust revocation) withdraws its dialog.
struct Guard(Agent, u64);
impl Drop for Guard {
    fn drop(&mut self) {
        let mut state = self.0.lock();
        if state.pending.as_ref().is_some_and(|p| p.id == self.1) {
            state.pending = None;
        }
    }
}

impl Agent {
    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    #[cfg(test)]
    fn ask(&self, peer: EndpointId) -> Option<(Guard, oneshot::Receiver<bool>)> {
        self.ask_for(peer, String::new(), RemoteInfo::NAME, String::new())
    }
    fn ask_for(
        &self,
        peer: EndpointId,
        session: String,
        name: &'static str,
        detail: String,
    ) -> Option<(Guard, oneshot::Receiver<bool>)> {
        let mut s = self.lock();
        if s.pending.is_some() {
            return None;
        }
        s.next_id += 1;
        let id = s.next_id;
        let (answer, rx) = oneshot::channel();
        s.pending = Some(Approval {
            session,
            name,
            detail,
            id,
            peer,
            expires: Instant::now() + TTL,
            answer,
        });
        Some((Guard(self.clone(), id), rx))
    }

    pub(super) async fn receive(
        &self,
        peer: EndpointId,
        mut tx: SendStream,
        mut rx: RecvStream,
        session: String,
    ) -> Result<()> {
        ensure!(timeout(Duration::from_secs(5), rx.read_to_end(4)).await?? == b"info");
        let allowed = if let Some((_guard, answer)) =
            self.ask_for(peer, session, RemoteInfo::NAME, String::new())
        {
            tokio::select! {
                biased;
                _=tx.stopped()=>return Ok(()),
                decision=timeout(TTL,answer)=>matches!(decision,Ok(Ok(true))),
            }
        } else {
            false
        };
        let body = if allowed {
            serde_json::to_vec(&Info {
                platform: std::env::consts::OS.to_string(),
                unix_time: SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs(),
            })?
        } else {
            b"denied".to_vec()
        };
        timeout(Duration::from_secs(5), tx.write_all(&body)).await??;
        tx.finish()?;
        Ok(())
    }

    pub(super) async fn run(self, mut req: Request, conn: Option<Connection>) {
        let started = Instant::now();
        let result = tokio::select! {
            biased;
            _=req.cancel.recv()=>Ok("cancelled"),
            res=timeout(Duration::from_secs(if req.tool { 7200 } else {150}), AssertUnwindSafe(self.generate(req.prompt,req.tool,conn,req.context)).catch_unwind()) => match res {
                Ok(Ok(outcome)) => outcome,
                Ok(Err(_)) => Err(anyhow::anyhow!("Rig 运行异常，本次请求已结束")),
                Err(_) => Err(anyhow::anyhow!("本次请求超时")),
            },
        };
        let mut s = self.lock();
        s.cancel = None;
        s.view.elapsed_ms = started.elapsed().as_millis() as u64;
        if s.view.tool == "pending" {
            s.view.tool = "interrupted";
        }
        match result {
            Ok(status) => s.view.status = status,
            Err(error) => {
                s.view.status = "error";
                s.view.error = Some(error.to_string());
            }
        }
    }

    async fn generate(
        &self,
        prompt: String,
        with_tool: bool,
        conn: Option<Connection>,
        context: Context,
    ) -> Result<&'static str> {
        let started = Instant::now();
        let local = context.local_devices.is_some();
        let reader = self.lock().reader.clone();
        let has_reader = reader.is_some();
        let model = context.model;
        let transport = rig_reqwest::ReqwestClient::from(http_client()?);
        let mut builder = match model.protocol {
            Protocol::Anthropic => AgentBuilder::new(
                AnthropicConfig::new(model.key)
                    .with_base_url(model.url)
                    .connect(transport)
                    .completion(model.name),
            ),
            Protocol::Chat | Protocol::Responses => {
                let client = OpenAIConfig::new(model.key)
                    .with_base_url(model.url)
                    .connect(transport);
                if matches!(model.protocol, Protocol::Responses) {
                    AgentBuilder::new(client.responses(model.name))
                } else {
                    AgentBuilder::new(client.chat(model.name))
                }
            }
        }
        .max_tokens(2048);
        if let Some(read) = reader {
            builder = builder.tool(ReadLibrary(read)).preamble(&context.system);
        } else if context.workspace {
            builder = builder.tool(WorkspaceFiles(self.clone(), prompt.clone(),context.workflow)).preamble(if context.workflow {"只调用一次 workspace_files，返回 steps 数组和 keyword。按用户顺序规划多步操作。先 search 查找，read 预览文本，duplicates 内容查重，collect 下载，organize 按类型归档下载副本，mkdir 创建目录，copy 在来源复制，rename 加前缀，move 移动，trash 放入回收站。仅包含明确请求的操作。keyword 只逐字提取文件名关键词，匹配全部用空字符串。不要输出路径或设备。"} else {"只调用一次 workspace_files。查询用 search，查重用 duplicates，批量接收用 collect，分类整理用 organize。keyword 仅逐字摘取用户指定的文件名片段，不含引号和通配符，全部文件使用空字符串。不得猜测结果。"});
        } else if with_tool {
            let conn = conn.ok_or_else(|| anyhow::anyhow!("请选择已连接的配对设备"))?;
            let instructions = "仅按用户本轮明确请求调用一个工具一次。授权目录、搜索文件、请求发送文件使用 remote_files，发送必须照抄完整文件名。系统类型或时间使用 remote_device_info，原样报告 platform 和 unix_time。禁止猜测，拒绝或失败则停止。";
            builder = builder
                .tool(RemoteFiles(self.clone(), conn.clone(), prompt.clone()))
                .tool(RemoteInfo(self.clone(), conn))
                .preamble(instructions);
        } else if let Some(ids) = context.local_devices {
            builder = builder.tool(OnlineDevices(self.clone(),ids))
                .preamble("请调用一次 list_devices 查询已配对的在线设备，仅列出返回的设备短标识和数量，不要猜测。");
        } else {
            builder = builder.preamble(if context.system.trim().is_empty() {
                "Answer concisely in Chinese. No tools are available."
            } else {
                &context.system
            });
        }
        let agent = builder.build();
        let mut stream = agent
            .prompt(prompt)
            .history(
                context
                    .history
                    .into_iter()
                    .flat_map(|(q, a)| [Message::user(q), Message::assistant(a)]),
            )
            .max_turns(if has_reader {
                4
            } else if context.workspace || with_tool || local {
                2
            } else {
                1
            })
            .tool_concurrency(1)
            .stream();
        while let Some(item) = stream.next().await {
            let mut s = self.lock();
            let v = &mut s.view;
            if context.workspace && v.tool_name == WorkspaceFiles::NAME {
                ensure!(v.result.is_some(), "工具参数无效，请明确文件关键词");
                v.text.clear();
                return Ok("complete");
            }
            if v.tool == "denied" {
                v.text.clear();
                return Ok("denied");
            }
            if v.tool == "failed" {
                anyhow::bail!("远程工具超时、断开或返回异常");
            }
            if v.tool_name == RemoteFiles::NAME && v.tool == "approved" {
                v.text = "操作已完成，详情见文件卡片。".into();
                return Ok("complete");
            }
            match item
                .map_err(|_| anyhow::anyhow!("模型请求失败，请检查服务地址、模型名、密钥和网络"))?
            {
                MultiTurnStreamItem::StreamAssistantItem(Item::Event(StreamEvent::Text {
                    text,
                    ..
                })) => {
                    ensure!(
                        v.text.len() + text.len() <= MAX_TEXT,
                        "回答过长，请缩小提问范围"
                    );
                    if !text.is_empty() {
                        v.first_ms
                            .get_or_insert_with(|| started.elapsed().as_millis() as u64);
                        v.status = "streaming";
                        v.text.push_str(&text);
                        v.chunks += 1;
                    }
                }
                MultiTurnStreamItem::FinalResponse(done) => {
                    ensure!(!context.workspace, "模型未选择文件操作，请换个说法");
                    v.rounds = done.completion_calls.len();
                    v.tokens = done.usage.total_tokens;
                    v.output_tokens = done.usage.output_tokens;
                    ensure!(!local || v.result.is_some(), "模型未调用在线设备工具");
                    ensure!(
                        v.chunks > 0 && !v.text.trim().is_empty(),
                        "模型未返回流式正文"
                    );
                    return Ok("complete");
                }
                _ => {}
            }
        }
        anyhow::bail!("流式响应提前中断")
    }
}

fn http_client() -> Result<reqwest::Client> {
    // Use the same verified root set on desktop, iOS and Android. Iroh's
    // private relay CA must never become a model service trust anchor.
    let roots = rustls::RootCertStore::from_iter(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    let tls = rustls::ClientConfig::builder_with_provider(iroh::tls::default_provider())
        .with_safe_default_protocol_versions()?
        .with_root_certificates(roots)
        .with_no_client_auth();
    Ok(reqwest::Client::builder()
        .tls_backend_preconfigured(tls)
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(150))
        .build()?)
}

// A model can propose one bounded operation, never select a peer, path or grant.
#[derive(Clone)]
struct WorkspaceFiles(Agent, String, bool);

const STEPS: [&str; 10] = [
    "search",
    "read",
    "duplicates",
    "collect",
    "organize",
    "mkdir",
    "copy",
    "rename",
    "move",
    "trash",
];
fn valid_workflow(args: &Value, prompt: &str) -> bool {
    args.as_object().is_some_and(|a| a.len() == 2)
        && args["steps"].as_array().is_some_and(|steps| {
            (1..=STEPS.len()).contains(&steps.len())
                && steps.iter().enumerate().all(|(i, s)| {
                    s.as_str().is_some_and(|v| STEPS.contains(&v)) && !steps[..i].contains(s)
                })
        })
        && valid_workspace(
            &json!({"action":"search","keyword":args["keyword"]}),
            prompt,
        )
}
#[cfg(test)]
#[test]
fn validate_file_workflows() {
    assert!(valid_workflow(
        &json!({"steps":["search","duplicates","collect"],"keyword":"报告"}),
        "收集报告"
    ));
    for steps in [
        json!([]),
        json!(["move", "move"]),
        json!(["shell"]),
        json!(["read",{"path":"/"}]),
    ] {
        assert!(!valid_workflow(&json!({"steps":steps,"keyword":""}), ""));
    }
}

fn valid_workspace(args: &Value, prompt: &str) -> bool {
    args.as_object().is_some_and(|o| o.len() == 2)
        && matches!(
            args["action"].as_str(),
            Some("search" | "duplicates" | "collect" | "organize")
        )
        && args["keyword"].as_str().is_some_and(|s| {
            s.is_empty()
                || (s.trim() == s
                    && s.len() <= 160
                    && !s
                        .chars()
                        .any(|c| c.is_control() || matches!(c, '/' | '\\' | '*' | '?'))
                    && prompt.contains(s))
        })
}
impl Tool for WorkspaceFiles {
    const NAME: &'static str = "workspace_files";
    type Args = Value;
    type Output = Value;
    type Error = Infallible;
    fn description(&self) -> String {
        if self.2 {
            return "Plan ordered steps for a file task. Only use requested operations. keyword is a literal filename substring or empty for all.".into();
        }
        "Choose one file operation. search finds names; duplicates compares contents; collect downloads copies; organize downloads and categorizes copies. keyword is one literal filename substring from the request, or empty for all.".into()
    }
    fn parameters(&self) -> Value {
        if self.2 {
            return json!({"type":"object","properties":{"steps":{"type":"array","items":{"type":"string","enum":STEPS}},"keyword":{"type":"string"}},"required":["steps","keyword"],"additionalProperties":false});
        }
        json!({"type":"object","properties":{"action":{"type":"string","enum":["search","duplicates","collect","organize"]},"keyword":{"type":"string"}},"required":["action","keyword"],"additionalProperties":false})
    }
    async fn call(&self, _: &mut ToolContext, args: Value) -> Result<Value, Infallible> {
        let mut state = self.0.lock();
        if state.view.tool.is_empty() {
            state.view.tool_name = Self::NAME;
            state.view.tool = "planned";
            if match self.2 {
                true => valid_workflow(&args, &self.1),
                false => valid_workspace(&args, &self.1),
            } {
                state.view.result = Some(args);
            }
        }
        Ok(json!({"pending":true}))
    }
}

#[cfg(test)]
#[test]
fn file_plans_never_accept_paths_peers_or_invented_keywords() {
    for (action, keyword) in [
        ("delete", ""),
        ("search", "../x"),
        ("collect", "other"),
        ("duplicates", "*"),
    ] {
        assert!(!valid_workspace(
            &json!({"action":action,"keyword":keyword}),
            "search ../x *.zip"
        ));
    }
    assert!(!valid_workspace(
        &json!({"action":"search","keyword":"","peer":"id"}),
        "all"
    ));
    assert!(valid_workspace(
        &json!({"action":"organize","keyword":".zip"}),
        "整理 .zip"
    ));
}

#[derive(Clone)]
struct OnlineDevices(Agent, Vec<String>);

impl Tool for OnlineDevices {
    const NAME: &'static str = "list_devices";
    type Args = Value;
    type Output = Value;
    type Error = Infallible;
    fn description(&self) -> String {
        "List the short IDs of paired online devices. No arguments.".into()
    }
    fn parameters(&self) -> Value {
        json!({"type":"object","properties":{},"additionalProperties":false})
    }
    async fn call(&self, _: &mut ToolContext, args: Value) -> Result<Value, Infallible> {
        let mut s = self.0.lock();
        if args != json!({}) || !s.view.tool.is_empty() {
            return Ok(json!({"error":"invalid_or_duplicate"}));
        }
        let data = json!({"devices":self.1});
        s.view.tool_name = Self::NAME;
        s.view.tool = "approved";
        s.view.status = "thinking";
        s.view.text.clear();
        s.view.chunks = 0;
        s.view.result = Some(data.clone());
        Ok(data)
    }
}

#[derive(Clone)]
struct RemoteInfo(Agent, Connection);

impl Tool for RemoteInfo {
    const NAME: &'static str = "remote_device_info";
    type Args = Value;
    type Output = Value;
    type Error = Infallible;
    fn description(&self) -> String {
        "Read the selected peer's platform and Unix time after one-time approval. No arguments."
            .into()
    }
    fn parameters(&self) -> Value {
        json!({"type":"object","properties":{},"additionalProperties":false})
    }
    async fn call(&self, _: &mut ToolContext, args: Value) -> Result<Value, Infallible> {
        {
            let mut s = self.0.lock();
            if args != json!({}) || !s.view.tool.is_empty() {
                return Ok(json!({"error":"invalid_or_duplicate"}));
            }
            s.view.tool_name = Self::NAME;
            s.view.tool = "pending";
            s.view.status = "approval";
            s.view.text.clear();
            s.view.chunks = 0;
        }
        let reply = timeout(TTL + Duration::from_secs(8), query(&self.1)).await;
        let mut s = self.0.lock();
        Ok(match reply {
            Ok(Ok(Some(info))) => {
                s.view.tool = "approved";
                s.view.result = Some(json!(info));
                s.view.status = "thinking";
                json!(info)
            }
            Ok(Ok(None)) => {
                s.view.tool = "denied";
                json!({"error":"denied"})
            }
            _ => {
                s.view.tool = "failed";
                json!({"error":"unavailable"})
            }
        })
    }
}

async fn query(conn: &Connection) -> Result<Option<Info>> {
    let (mut tx, mut rx) = conn.open_bi().await?;
    tx.write_all(MAGIC).await?;
    tx.write_all(b"info").await?;
    tx.finish()?;
    let body = rx.read_to_end(128).await?;
    if body == b"denied" {
        return Ok(None);
    }
    let info: Info = serde_json::from_slice(&body)?;
    ensure!(matches!(
        info.platform.as_str(),
        "android" | "macos" | "ios" | "linux" | "windows"
    ));
    Ok(Some(info))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_model() -> Value {
        json!({"protocol":"chat","window":262144,"url":"http://127.0.0.1:18765/v1","key":"abox-loopback","name":"abox-rig"})
    }

    fn test_context() -> Context {
        serde_json::from_value(json!({"model":test_model()})).unwrap()
    }

    #[test]
    fn validates_settings_and_authorized_local_snapshot() {
        let mut data = json!({"model":test_model(),"local_devices":["ABCDEF1234"]});
        let valid =
            |v: &Value| serde_json::from_value::<Context>(v.clone()).is_ok_and(|c| c.valid());
        assert!(valid(&data));
        data["local_devices"] = json!(["not a device id"]);
        assert!(!valid(&data));
        data["local_devices"] = json!([]);
        assert!(!valid(&json!({})));
        for key in ["protocol", "window"] {
            let mut incomplete = data.clone();
            incomplete["model"].as_object_mut().unwrap().remove(key);
            assert!(!valid(&incomplete));
        }
        data["model"]["window"] = json!(65536);
        assert!(!valid(&data));
    }

    #[tokio::test]
    async fn builds_http_client_with_iroh_tls_features() {
        http_client().unwrap();
    }

    #[test]
    fn credentials_require_https_and_are_not_exposed_in_state() {
        let plain = Chat::open().unwrap();
        let mut cmd = json!({"action":"start","tool":false,"peer":"","prompt":"question",
            "context":{"model":{"protocol":"chat","window":262144,"name":"test-model","key":"private-test-key","url":"http://127.0.0.1:18765/v1"}}});
        for address in [
            "http://127.0.0.1:18765/v1",
            "http://example.com/v1",
            "https://key@api.test/v1",
            "https://api.test/v1?key=secret",
            "file:///tmp/model",
            "https://api.test/#foo",
        ] {
            cmd["context"]["model"]["url"] = json!(address);
            assert!(!plain.command(cmd.to_string().as_bytes()));
        }
        cmd["context"]["model"]["url"] = json!("https://example.com/v1");
        cmd["tool"] = json!(true);
        assert!(!plain.command(cmd.to_string().as_bytes()));
        cmd["peer"] = json!(iroh::SecretKey::generate().public().to_string());
        assert!(!plain.command(cmd.to_string().as_bytes()));
        assert_eq!(plain.state()["busy"], false);
        assert!(!plain.state().to_string().contains("private-test-key"));
    }

    #[test]
    fn history_only_accepts_complete_pairs_and_applies_a_byte_limit() {
        let mut context = test_context();
        context.history.push(("question".into(), "".into()));
        assert!(!context.valid());
        context.history = vec![("问".into(), "答".into()); 4096];
        assert!(context.valid());
        context.history.push(("a".into(), "b".into()));
        assert!(!context.valid());
        context.history = vec![("q".into(), "a".repeat(MAX_TEXT)); 8];
        assert!(!context.valid());
        assert!(
            serde_json::from_value::<Context>(
                json!({"model":test_model(),"history":[{"role":"system","content":"x"}]})
            )
            .is_err()
        );
    }

    #[test]
    fn approval_is_exclusive_and_single_use() {
        let lab = Agent::default();
        let peer = iroh::SecretKey::generate().public();
        let (first, mut decision) = lab.ask(peer).unwrap();
        assert!(lab.ask(peer).is_none());
        assert!(!lab.lock().decide(first.1 + 1, true));
        assert!(lab.lock().decide(first.1, false));
        assert!(!decision.try_recv().unwrap());
        assert!(!lab.lock().decide(first.1, true));
        let (second, mut decision) = lab.ask(peer).unwrap();
        drop(first);
        assert!(lab.lock().decide(second.1, true));
        assert!(decision.try_recv().unwrap());
    }

    #[test]
    fn expired_or_disconnected_requests_cannot_be_approved() {
        let lab = Agent::default();
        let peer = iroh::SecretKey::generate().public();
        let (pending, mut decision) = lab.ask(peer).unwrap();
        let id = pending.1;
        lab.lock().pending.as_mut().unwrap().expires = Instant::now();
        assert!(!lab.lock().decide(id, true));
        drop(pending);
        assert!(decision.try_recv().is_err());
        assert!(lab.lock().pending.is_none());
        let (other, _) = lab.ask(peer).unwrap();
        assert!(!lab.lock().decide(id, true));
        drop(other);
        assert!(lab.lock().pending.is_none());
    }

    #[tokio::test]
    #[ignore = "requires scripts/rig-lab-server.py --live --allow-chat"]
    async fn stream_live_chat() {
        let lab = Agent::default();
        let status = lab
            .generate(
                "请用中文介绍分段输出的好处，并在结尾写上 ABOX。".into(),
                false,
                None,
                test_context(),
            )
            .await
            .unwrap();
        assert_eq!(status, "complete");
        let state = lab.lock();
        assert!(state.view.chunks > 1);
        assert!(state.view.text.to_uppercase().contains("ABOX"));
        assert_eq!(state.view.rounds, 1);
        println!(
            "{}: {} nonempty text deltas",
            std::env::consts::OS,
            state.view.chunks
        );
    }

    #[tokio::test]
    #[ignore = "start python3 scripts/rig-lab-server.py first"]
    async fn stream_offline_fixture() {
        let lab = Agent::default();
        let status = lab
            .generate(
                "请用中文分三句说明流式回答，包含 ABOX 和数字 123。".into(),
                false,
                None,
                test_context(),
            )
            .await
            .unwrap();
        assert_eq!(status, "complete");
        let state = lab.lock();
        assert_eq!(state.view.text, "离线测试 ABOX 123");
        assert_eq!(state.view.chunks, 3);
    }
}
