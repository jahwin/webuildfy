use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::sync::{broadcast, mpsc};

use crate::transport::Transport;
use crate::{ApprovalRequest, CodexConfig, Error, Event, Result};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AuthStatus {
    pub authenticated: bool,
    pub auth_mode: Option<String>,
    pub email: Option<String>,
    pub plan_type: Option<String>,
}

impl AuthStatus {
    fn parse(value: &Value) -> Self {
        let account = &value["account"];
        let mode = account["type"].as_str();
        Self {
            authenticated: mode == Some("chatgpt"),
            auth_mode: mode.map(str::to_string),
            email: account["email"].as_str().map(str::to_string),
            plan_type: account["planType"].as_str().map(str::to_string),
        }
    }
}

/// No access/refresh tokens cross this interface.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Login {
    pub login_id: String,
    pub auth_url: Option<String>,
    pub verification_url: Option<String>,
    pub user_code: Option<String>,
}

#[derive(Clone)]
pub struct CodexAgent {
    pub(crate) transport: Arc<Transport>,
    config: CodexConfig,
}

impl CodexAgent {
    pub async fn new(config: CodexConfig) -> Result<Self> {
        Ok(Self {
            transport: Transport::launch(&config).await?,
            config,
        })
    }
    pub fn is_alive(&self) -> bool {
        self.transport.is_alive()
    }
    pub fn version(&self) -> String {
        self.transport.version.lock().unwrap().clone()
    }
    pub fn account_events(&self) -> broadcast::Receiver<Value> {
        self.transport.account_events.subscribe()
    }

    pub fn custom_provider_base_url(&self) -> Option<&str> {
        self.config.custom_provider.as_ref().map(|provider| provider.base_url.as_str())
    }

    pub async fn auth_status(&self, refresh: bool) -> Result<AuthStatus> {
        if self.config.custom_provider.is_some() {
            // The provider checks its API key on the first model request.
            return Ok(AuthStatus {
                authenticated: true,
                auth_mode: Some("custom".into()),
                ..AuthStatus::default()
            });
        }
        self.transport
            .request("account/read", json!({"refreshToken":refresh}))
            .await
            .map(|v| AuthStatus::parse(&v))
    }
    pub async fn login_with_chatgpt(&self, device_code: bool) -> Result<Login> {
        let result = self
            .transport
            .request(
                "account/login/start",
                json!({"type":if device_code {"chatgptDeviceCode"} else {"chatgpt"}}),
            )
            .await
            .map_err(|error| match error {
                Error::Execution(message) => Error::AuthenticationFailed(message),
                other => other,
            })?;
        serde_json::from_value(result).map_err(|_| Error::Protocol("Invalid login response".into()))
    }
    pub async fn cancel_login(&self, login_id: &str) -> Result<()> {
        self.transport
            .request("account/login/cancel", json!({"loginId":login_id}))
            .await
            .map(|_| ())
    }
    pub async fn logout(&self) -> Result<()> {
        self.transport
            .request("account/logout", json!({}))
            .await
            .map(|_| ())
    }
    pub async fn rate_limits(&self) -> Result<Value> {
        self.transport
            .request("account/rateLimits/read", json!({}))
            .await
    }
    pub async fn models(&self) -> Result<Value> {
        let mut models = Vec::new();
        let mut cursor = Value::Null;
        let mut seen = std::collections::HashSet::new();
        loop {
            let page = self
                .transport
                .request("model/list", json!({"cursor":cursor,"limit":100}))
                .await?;
            let data = page["data"]
                .as_array()
                .ok_or_else(|| Error::Protocol("Invalid Codex model catalog".into()))?;
            models.extend(data.iter().filter(|m| m["hidden"] != true).cloned());
            cursor = page["nextCursor"].clone();
            if cursor.is_null() {
                break;
            }
            if !seen.insert(cursor.to_string()) {
                return Err(Error::Protocol("Repeated Codex catalog cursor".into()));
            }
        }
        Ok(json!({"data":models}))
    }

    pub async fn create_session(
        &self,
        workspace: impl AsRef<Path>,
        roots: &[String],
    ) -> Result<CodexSession> {
        self.session(workspace.as_ref(), roots, None, None).await
    }
    pub async fn resume_session(
        &self,
        id: &str,
        workspace: impl AsRef<Path>,
        roots: &[String],
    ) -> Result<CodexSession> {
        self.session(workspace.as_ref(), roots, Some(id), None).await
    }
    /// App-owned test tools, scoped to this workspace session rather than global config.
    pub async fn create_session_with_mcp(&self, workspace: impl AsRef<Path>, roots: &[String], servers: &Value) -> Result<CodexSession> {
        self.session(workspace.as_ref(), roots, None, Some(servers)).await
    }
    pub async fn resume_session_with_mcp(&self, id: &str, workspace: impl AsRef<Path>, roots: &[String], servers: &Value) -> Result<CodexSession> {
        self.session(workspace.as_ref(), roots, Some(id), Some(servers)).await
    }
    async fn session(
        &self,
        workspace: &Path,
        roots: &[String],
        id: Option<&str>,
        mcp_servers: Option<&Value>,
    ) -> Result<CodexSession> {
        let status = self.auth_status(true).await?;
        if !status.authenticated {
            return Err(match status.auth_mode {
                Some(mode) => Error::UnsupportedAuthMode(mode),
                None => Error::AuthenticationRequired,
            });
        }
        let workspace = std::fs::canonicalize(workspace)
            .map_err(|e| Error::Initialization(format!("Invalid workspace: {e}")))?;
        if !workspace.is_dir() {
            return Err(Error::Initialization("Workspace is not a directory".into()));
        }
        let workspace = workspace.to_string_lossy().to_string();
        let mut canonical_roots = vec![workspace.clone()];
        for root in roots {
            let root = std::fs::canonicalize(root)
                .map_err(|e| Error::Initialization(format!("Invalid workspace root: {e}")))?;
            if !root.is_dir() {
                return Err(Error::Initialization(
                    "Workspace root is not a directory".into(),
                ));
            }
            let root = root.to_string_lossy().to_string();
            if !canonical_roots.contains(&root) {
                canonical_roots.push(root);
            }
        }
        let mut params = self.config.thread_params(&workspace, &canonical_roots);
        if let Some(servers) = mcp_servers { params["config"]["mcp_servers"] = servers.clone(); }
        if let Some(id) = id {
            let stored = self
                .transport
                .request("thread/read", json!({"threadId":id,"includeTurns":false}))
                .await?;
            let cwd = stored
                .pointer("/thread/cwd")
                .and_then(Value::as_str)
                .ok_or_else(|| Error::Protocol("Saved Codex session has no workspace".into()))?;
            if std::fs::canonicalize(cwd).ok().as_deref() != Some(Path::new(&workspace)) {
                return Err(Error::Protocol(
                    "Codex session belongs to a different workspace".into(),
                ));
            }
        }
        let method = if let Some(id) = id {
            params["threadId"] = json!(id);
            "thread/resume"
        } else {
            "thread/start"
        };
        let result = self.transport.request(method, params).await?;
        let thread = &result["thread"];
        let thread_id = thread["id"]
            .as_str()
            .filter(|s| !s.is_empty())
            .ok_or_else(|| Error::Protocol("Missing thread ID".into()))?;
        if let Some(cwd) = thread["cwd"].as_str() {
            let cwd = std::fs::canonicalize(cwd)
                .map_err(|_| Error::Protocol("Invalid resumed workspace".into()))?;
            if cwd != Path::new(&workspace) {
                return Err(Error::Protocol(
                    "Codex session belongs to a different workspace".into(),
                ));
            }
        }
        Ok(CodexSession {
            inner: Arc::new(Session {
                agent: self.clone(),
                id: thread_id.into(),
                workspace,
                roots: canonical_roots,
                active: Mutex::new(None),
                cancel_requested: AtomicBool::new(false),
                interrupt_sent: AtomicBool::new(false),
                closed: AtomicBool::new(false),
            }),
        })
    }
    pub async fn list_sessions(
        &self,
        workspace: impl AsRef<Path>,
        cursor: Option<&str>,
    ) -> Result<Value> {
        let workspace =
            std::fs::canonicalize(workspace).map_err(|e| Error::Initialization(e.to_string()))?;
        self.transport
            .request(
                "thread/list",
                json!({"cwd":workspace, "cursor":cursor, "limit":50}),
            )
            .await
    }
    pub async fn respond(&self, request: &ApprovalRequest, result: Value) -> Result<()> {
        self.transport
            .send(json!({"id":request.id,"result":result}))
            .await
    }
    pub async fn reject_request(&self, request: &ApprovalRequest) -> Result<()> {
        self.transport.send(json!({"id":request.id,"error":{"code":-32601,"message":"Unsupported client request"}})).await
    }
    pub async fn shutdown(&self) {
        self.transport.shutdown().await;
    }
}

struct Session {
    agent: CodexAgent,
    id: String,
    workspace: String,
    roots: Vec<String>,
    active: Mutex<Option<String>>,
    cancel_requested: AtomicBool,
    interrupt_sent: AtomicBool,
    closed: AtomicBool,
}

#[derive(Clone)]
pub struct CodexSession {
    inner: Arc<Session>,
}

#[derive(Debug)]
pub struct Response {
    pub text: String,
}

impl CodexSession {
    pub fn id(&self) -> &str {
        &self.inner.id
    }
    pub fn workspace(&self) -> &str {
        &self.inner.workspace
    }
    pub fn active_turn_id(&self) -> Option<String> {
        self.inner
            .active
            .lock()
            .unwrap()
            .clone()
            .filter(|s| !s.is_empty())
    }

    pub async fn run_stream(&self, text: &str, image_paths: &[String]) -> Result<TurnStream> {
        {
            let mut active = self.inner.active.lock().unwrap();
            if self.inner.closed.load(Ordering::SeqCst) {
                return Err(Error::SessionNotFound(self.id().into()));
            }
            if active.is_some() {
                return Err(Error::SessionBusy);
            }
            *active = Some(String::new());
            self.inner.cancel_requested.store(false, Ordering::SeqCst);
            self.inner.interrupt_sent.store(false, Ordering::SeqCst);
        }
        let transport = &self.inner.agent.transport;
        let events = match transport.subscribe(self.id()) {
            Ok(events) => events,
            Err(error) => {
                *self.inner.active.lock().unwrap() = None;
                return Err(error);
            }
        };
        let mut stream = TurnStream {
            session: self.clone(),
            events,
            terminal: false,
            deadline: tokio::time::Instant::now() + self.inner.agent.config.turn_timeout,
        };
        let config = &self.inner.agent.config;
        let mut input = vec![json!({"type":"text", "text":text, "text_elements":[]})];
        input.extend(
            image_paths
                .iter()
                .map(|path| json!({"type":"localImage", "path":path})),
        );
        let mut params = json!({"threadId":self.id(), "input":input, "cwd":self.workspace(),
            "approvalPolicy":config.approval_policy(), "sandboxPolicy":config.sandbox_policy(&self.inner.roots)});
        if let Some(model) = &config.model {
            params["model"] = json!(model);
        }
        if let Some(effort) = &config.effort {
            params["effort"] = json!(effort);
        }
        let result = transport.request("turn/start", params).await;
        match result {
            Ok(value) => match value
                .pointer("/turn/id")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                Some(id) => {
                    *self.inner.active.lock().unwrap() = Some(id.into());
                    if self.inner.cancel_requested.swap(false, Ordering::SeqCst) {
                        self.cancel().await?;
                    }
                    Ok(stream)
                }
                None => {
                    transport.shutdown().await;
                    stream.finish();
                    Err(Error::Protocol("Missing turn ID".into()))
                }
            },
            Err(error) => {
                // A timed-out start may have executed. Never replay a prompt with side effects.
                if matches!(error, Error::Timeout(_) | Error::Disconnected) {
                    transport.shutdown().await;
                }
                stream.finish();
                Err(error)
            }
        }
    }

    /// Noninteractive convenience API. Approvals are declined, never auto-approved.
    pub async fn run(&self, text: &str) -> Result<Response> {
        let mut stream = self.run_stream(text, &[]).await?;
        let mut response = String::new();
        while let Some(event) = stream.recv().await {
            match event {
                Event::AssistantMessage { text, .. } => response = text,
                Event::ApprovalRequested(request) => match request.method.as_str() {
                    "item/commandExecution/requestApproval" | "item/fileChange/requestApproval" => {
                        self.inner
                            .agent
                            .respond(&request, json!({"decision":"decline"}))
                            .await?
                    }
                    "item/permissions/requestApproval" => {
                        self.inner
                            .agent
                            .respond(&request, json!({"permissions":{}, "scope":"turn"}))
                            .await?
                    }
                    _ => self.inner.agent.reject_request(&request).await?,
                },
                Event::Failed(error) => return Err(error),
                Event::Cancelled => return Err(Error::Cancelled),
                _ => {}
            }
        }
        Ok(Response { text: response })
    }
    pub async fn cancel(&self) -> Result<()> {
        let id = {
            let active = self.inner.active.lock().unwrap();
            match active.as_ref() {
                None => return Ok(()),
                Some(id) if id.is_empty() => {
                    self.inner.cancel_requested.store(true, Ordering::SeqCst);
                    return Ok(());
                }
                Some(id) => {
                    if self.inner.interrupt_sent.swap(true, Ordering::SeqCst) {
                        return Ok(());
                    }
                    id.clone()
                }
            }
        };
        let transport = &self.inner.agent.transport;
        let result = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            transport.request("turn/interrupt", json!({"threadId":self.id(),"turnId":id})),
        )
        .await
        .map_err(|_| Error::Timeout("turn interruption".into()))
        .and_then(|result| result.map(|_| ()));
        if matches!(
            result,
            Err(Error::Timeout(_) | Error::Disconnected | Error::ProcessExited)
        ) {
            transport.shutdown().await;
        }
        result
    }
    pub async fn steer(&self, text: &str) -> Result<()> {
        let id = self
            .active_turn_id()
            .ok_or_else(|| Error::Execution("The task is still starting or has finished".into()))?;
        self.inner
            .agent
            .transport
            .request(
                "turn/steer",
                json!({"threadId":self.id(),"expectedTurnId":id,
            "input":[{"type":"text","text":text,"text_elements":[]}]}),
            )
            .await
            .map(|_| ())
    }

    /// Release the server's subscription; durable history remains resumable.
    pub async fn close(&self) -> Result<()> {
        {
            let active = self.inner.active.lock().unwrap();
            if active.is_some() {
                return Err(Error::SessionBusy);
            }
            if self.inner.closed.swap(true, Ordering::SeqCst) {
                return Ok(());
            }
        }
        self.inner
            .agent
            .transport
            .request("thread/unsubscribe", json!({"threadId":self.id()}))
            .await
            .map(|_| ())
    }
}

pub struct TurnStream {
    session: CodexSession,
    events: mpsc::UnboundedReceiver<Event>,
    terminal: bool,
    deadline: tokio::time::Instant,
}

impl TurnStream {
    pub async fn recv(&mut self) -> Option<Event> {
        if self.terminal {
            return None;
        }
        let event = match tokio::time::timeout_at(self.deadline, self.events.recv()).await {
            Ok(Some(event)) => event,
            Ok(None) => Event::Failed(Error::Disconnected),
            Err(_) => {
                let _ = self.session.cancel().await;
                // Enforce the timeout even if an interrupt acknowledgement arrives before
                // the tool process has stopped. Other sessions receive an explicit failure.
                self.session.inner.agent.shutdown().await;
                Event::Failed(Error::Timeout("turn execution".into()))
            }
        };
        if let Event::Started { ref turn_id } = event {
            *self.session.inner.active.lock().unwrap() = Some(turn_id.clone());
        }
        if matches!(
            event,
            Event::Completed | Event::Cancelled | Event::Failed(_)
        ) {
            self.finish();
        }
        Some(event)
    }
    fn finish(&mut self) {
        self.terminal = true;
        self.session
            .inner
            .agent
            .transport
            .unsubscribe(self.session.id());
        *self.session.inner.active.lock().unwrap() = None;
    }
}

impl Drop for TurnStream {
    fn drop(&mut self) {
        if self.terminal {
            return;
        }
        let session = self.session.clone();
        let (_, replacement) = mpsc::unbounded_channel();
        let mut events = std::mem::replace(&mut self.events, replacement);
        // A caller dropping its stream cancels work, including an ambiguous pending start.
        if let Ok(handle) = tokio::runtime::Handle::try_current() {
            handle.spawn(async move {
                let cancelled =
                    session.active_turn_id().is_some() && session.cancel().await.is_ok();
                let drained = if cancelled {
                    tokio::time::timeout(std::time::Duration::from_secs(5), async {
                        while let Some(event) = events.recv().await {
                            if matches!(
                                event,
                                Event::Completed | Event::Cancelled | Event::Failed(_)
                            ) {
                                return;
                            }
                        }
                    })
                    .await
                    .is_ok()
                } else {
                    false
                };
                if !drained {
                    session.inner.agent.shutdown().await;
                }
                session.inner.agent.transport.unsubscribe(session.id());
                *session.inner.active.lock().unwrap() = None;
            });
        }
    }
}

#[cfg(test)]
mod tests;
