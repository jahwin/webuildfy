use std::collections::HashMap;
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use serde_json::{json, Value};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::process::Command;
use tokio::sync::{broadcast, mpsc, oneshot, watch};

use crate::config::{CUSTOM_PROVIDER_ID, CUSTOM_PROVIDER_KEY_ENV};
use crate::{ApprovalRequest, CodexConfig, Error, Event, Result};

type Pending = oneshot::Sender<Result<Value>>;
type SessionEvents = mpsc::UnboundedSender<Event>;

pub(crate) struct Transport {
    output: mpsc::Sender<Value>,
    pending: Mutex<HashMap<u64, Pending>>,
    sessions: Mutex<HashMap<String, SessionEvents>>,
    pub account_events: broadcast::Sender<Value>,
    next_id: AtomicU64,
    disconnected: AtomicBool,
    timeout: std::time::Duration,
    shutdown: Mutex<Option<oneshot::Sender<()>>>,
    terminated: watch::Receiver<bool>,
    pub version: Mutex<String>,
}

impl Transport {
    pub async fn launch(config: &CodexConfig) -> Result<Arc<Self>> {
        config.validate()?;
        std::fs::create_dir_all(&config.home).map_err(|e| Error::Initialization(e.to_string()))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&config.home, std::fs::Permissions::from_mode(0o700))
                .map_err(|e| Error::Initialization(e.to_string()))?;
        }
        let mut command = Command::new(&config.executable);
        command
            .args(["app-server", "--listen", "stdio://"])
            .env("CODEX_HOME", &config.home)
            .env_remove(CUSTOM_PROVIDER_KEY_ENV)
            .env_remove("OPENAI_API_KEY")
            .env_remove("CODEX_API_KEY")
            .env_remove("CODEX_ACCESS_TOKEN")
            .env_remove("OPENAI_BASE_URL")
            .env_remove("CODEX_LOGIN_CLIENT_ID")
            .env_remove("CODEX_APP_SERVER_LOGIN_CLIENT_ID")
            .env_remove("CODEX_REFRESH_TOKEN_URL_OVERRIDE")
            .env_remove("CODEX_REVOKE_TOKEN_URL_OVERRIDE")
            .env_remove("CODEX_INTERNAL_ORIGINATOR_OVERRIDE")
            .env_remove("CODEX_CHATGPT_TOKEN")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true);
        if let Some(provider) = &config.custom_provider {
            let prefix = format!("model_providers.{CUSTOM_PROVIDER_ID}");
            let overrides = [
                "forced_login_method=\"api\"".into(),
                format!("model_provider={}", json!(CUSTOM_PROVIDER_ID)),
                format!("model={}", json!(config.model)),
                format!("{prefix}.name=\"Custom API provider\""),
                format!("{prefix}.base_url={}", json!(provider.base_url)),
                format!("{prefix}.env_key={}", json!(CUSTOM_PROVIDER_KEY_ENV)),
                format!("{prefix}.wire_api=\"responses\""),
                format!("{prefix}.requires_openai_auth=false"),
                format!("{prefix}.supports_websockets=false"),
                format!("shell_environment_policy.exclude={}", json!([CUSTOM_PROVIDER_KEY_ENV])),
            ];
            for entry in overrides {
                command.arg("-c").arg(entry);
            }
            command.env(CUSTOM_PROVIDER_KEY_ENV, &provider.api_key);
        } else {
            command.args(["-c", "forced_login_method=\"chatgpt\"", "-c", "model_provider=\"openai\""]);
        }
        #[cfg(unix)]
        command.process_group(0);
        let mut child = command.spawn().map_err(|_| Error::Initialization(
            "Codex executable could not be launched. Install the official Codex CLI or set its absolute path in Coding Agent settings.".into()))?;
        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| Error::Initialization("Missing stdin".into()))?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| Error::Initialization("Missing stdout".into()))?;
        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let (terminated_tx, terminated_rx) = watch::channel(false);
        let (transport, reader, writer) = Self::connect(
            stdout,
            stdin,
            config.request_timeout,
            Some(shutdown_tx),
            terminated_rx,
        );
        let weak = Arc::downgrade(&transport);
        tokio::spawn(async move {
            #[cfg(unix)]
            let pid = child.id();
            tokio::select! {
                _ = child.wait() => {},
                _ = &mut shutdown_rx => {
                    #[cfg(unix)] if let Some(pid) = pid {
                        // Only signal the dedicated process group created above.
                        unsafe { libc::kill(-(pid as i32), libc::SIGTERM); }
                    }
                    if tokio::time::timeout(std::time::Duration::from_secs(3), child.wait()).await.is_err() {
                        #[cfg(unix)] if let Some(pid) = pid {
                            unsafe { libc::kill(-(pid as i32), libc::SIGKILL); }
                        }
                        let _ = child.kill().await;
                        let _ = child.wait().await;
                    }
                }
            }
            #[cfg(unix)]
            if let Some(pid) = pid {
                unsafe {
                    libc::kill(-(pid as i32), libc::SIGKILL);
                }
            }
            if let Some(t) = weak.upgrade() {
                t.disconnect(Error::ProcessExited);
            }
            reader.abort();
            writer.abort();
            let _ = terminated_tx.send(true);
        });
        let initialized = transport.request("initialize", json!({
            "clientInfo":{"name":"webuildfy", "title":"Webuildfy", "version":env!("CARGO_PKG_VERSION")},
            "capabilities":{"experimentalApi":true}
        })).await;
        match initialized {
            Ok(info) => {
                *transport.version.lock().unwrap() = info["userAgent"]
                    .as_str()
                    .unwrap_or("Codex App Server")
                    .into();
                transport.notify("initialized", json!({})).await?;
                Ok(transport)
            }
            Err(error) => {
                transport.shutdown().await;
                Err(error)
            }
        }
    }

    fn connect<R, W>(
        reader: R,
        mut writer: W,
        timeout: std::time::Duration,
        shutdown: Option<oneshot::Sender<()>>,
        terminated: watch::Receiver<bool>,
    ) -> (
        Arc<Self>,
        tokio::task::JoinHandle<()>,
        tokio::task::JoinHandle<()>,
    )
    where
        R: AsyncRead + Unpin + Send + 'static,
        W: AsyncWrite + Unpin + Send + 'static,
    {
        let (output, mut outbound) = mpsc::channel::<Value>(256);
        let (account_events, _) = broadcast::channel(64);
        let t = Arc::new(Self {
            output,
            pending: Mutex::new(HashMap::new()),
            sessions: Mutex::new(HashMap::new()),
            account_events,
            next_id: AtomicU64::new(1),
            disconnected: AtomicBool::new(false),
            timeout,
            shutdown: Mutex::new(shutdown),
            terminated,
            version: Mutex::new(String::new()),
        });
        let weak = Arc::downgrade(&t);
        let writer_task = tokio::spawn(async move {
            while let Some(value) = outbound.recv().await {
                let mut data = value.to_string().into_bytes();
                data.push(b'\n');
                if writer.write_all(&data).await.is_err() || writer.flush().await.is_err() {
                    if let Some(t) = weak.upgrade() {
                        t.disconnect(Error::Disconnected);
                    }
                    break;
                }
            }
        });
        let weak = Arc::downgrade(&t);
        let reader_task = tokio::spawn(async move {
            let mut reader = BufReader::new(reader);
            loop {
                // Bound individual protocol frames, including partial lines from a broken server.
                let read = read_frame(&mut reader).await;
                let Some(t) = weak.upgrade() else { break };
                match read {
                    Ok(bytes) if bytes.is_empty() => {
                        t.disconnect(Error::Disconnected);
                        break;
                    }
                    Ok(bytes) => match serde_json::from_slice::<Value>(&bytes) {
                        Ok(value) => t.route(value).await,
                        Err(_) => {
                            t.disconnect(Error::Protocol("Invalid JSON from Codex".into()));
                            break;
                        }
                    },
                    _ => {
                        t.disconnect(Error::Protocol(
                            "Incomplete or oversized Codex message".into(),
                        ));
                        break;
                    }
                }
            }
        });
        (t, reader_task, writer_task)
    }

    pub fn is_alive(&self) -> bool {
        !self.disconnected.load(Ordering::SeqCst)
    }

    pub async fn request(&self, method: &str, params: Value) -> Result<Value> {
        if !self.is_alive() {
            return Err(Error::Disconnected);
        }
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        {
            let mut pending = self.pending.lock().unwrap();
            if !self.is_alive() {
                return Err(Error::Disconnected);
            }
            pending.insert(id, tx);
        }
        let cleanup = PendingGuard {
            transport: self,
            id,
        };
        let result = tokio::time::timeout(self.timeout, async {
            self.output
                .send(json!({"id":id, "method":method, "params":params}))
                .await
                .map_err(|_| Error::Disconnected)?;
            rx.await.map_err(|_| Error::Disconnected)?
        })
        .await
        .map_err(|_| Error::Timeout(method.into()))?;
        drop(cleanup);
        result
    }

    pub async fn notify(&self, method: &str, params: Value) -> Result<()> {
        self.send(json!({"method":method, "params":params})).await
    }

    pub async fn send(&self, value: Value) -> Result<()> {
        if !self.is_alive() {
            return Err(Error::Disconnected);
        }
        tokio::time::timeout(self.timeout, self.output.send(value))
            .await
            .map_err(|_| Error::Timeout("write".into()))?
            .map_err(|_| Error::Disconnected)
    }

    pub fn subscribe(&self, thread_id: &str) -> Result<mpsc::UnboundedReceiver<Event>> {
        let mut sessions = self.sessions.lock().unwrap();
        if sessions.contains_key(thread_id) {
            return Err(Error::SessionBusy);
        }
        if !self.is_alive() {
            return Err(Error::Disconnected);
        }
        let (tx, rx) = mpsc::unbounded_channel();
        sessions.insert(thread_id.into(), tx);
        Ok(rx)
    }

    pub fn unsubscribe(&self, thread_id: &str) {
        self.sessions.lock().unwrap().remove(thread_id);
    }

    async fn route(&self, value: Value) {
        let Some(method) = value["method"].as_str() else {
            if let Some(id) = value["id"].as_u64() {
                if let Some(tx) = self.pending.lock().unwrap().remove(&id) {
                    let result = if let Some(error) = value.get("error") {
                        Err(Error::rpc(error))
                    } else if let Some(result) = value.get("result") {
                        Ok(result.clone())
                    } else {
                        Err(Error::Protocol("Response has no result or error".into()))
                    };
                    let _ = tx.send(result);
                }
            }
            return;
        };
        let params = &value["params"];
        if matches!(
            method,
            "account/updated" | "account/login/completed" | "account/rateLimits/updated"
        ) {
            let _ = self.account_events.send(value.clone());
        }
        let thread = params["threadId"].as_str().unwrap_or_default();
        let sender = self.sessions.lock().unwrap().get(thread).cloned();
        if let Some(id) = value.get("id") {
            if let Some(sender) = sender {
                if sender
                    .send(Event::ApprovalRequested(ApprovalRequest {
                        id: id.clone(),
                        method: method.into(),
                        params: params.clone(),
                    }))
                    .is_ok()
                {
                    return;
                }
            }
            // Never approve a server request without a live owner/user decision.
            let _ = self.send(json!({"id":id, "error":{"code":-32601,"message":"No active client handler for this request"}})).await;
        } else if let (Some(sender), Some(event)) = (sender, Event::notification(method, params)) {
            let _ = sender.send(event);
        }
    }

    fn disconnect(&self, error: Error) {
        if self.disconnected.swap(true, Ordering::SeqCst) {
            return;
        }
        for (_, tx) in self.pending.lock().unwrap().drain() {
            let _ = tx.send(Err(error.clone()));
        }
        for (_, tx) in self.sessions.lock().unwrap().drain() {
            let _ = tx.send(Event::Failed(error.clone()));
        }
        let _ = self
            .account_events
            .send(json!({"method":"transport/disconnected"}));
        if let Some(tx) = self.shutdown.lock().unwrap().take() {
            let _ = tx.send(());
        }
    }

    pub async fn shutdown(&self) {
        self.disconnect(Error::Disconnected);
        let mut terminated = self.terminated.clone();
        if !*terminated.borrow() {
            let _ =
                tokio::time::timeout(std::time::Duration::from_secs(5), terminated.changed()).await;
        }
    }

    #[cfg(test)]
    pub fn mock() -> (Arc<Self>, tokio::io::DuplexStream) {
        let (client, server) = tokio::io::duplex(65536);
        let (r, w) = tokio::io::split(client);
        let (_, terminated) = watch::channel(true);
        (
            Self::connect(
                r,
                w,
                std::time::Duration::from_millis(200),
                None,
                terminated,
            )
            .0,
            server,
        )
    }
}

struct PendingGuard<'a> {
    transport: &'a Transport,
    id: u64,
}
impl Drop for PendingGuard<'_> {
    fn drop(&mut self) {
        self.transport.pending.lock().unwrap().remove(&self.id);
    }
}

async fn read_frame<R: AsyncRead + Unpin>(reader: &mut BufReader<R>) -> std::io::Result<Vec<u8>> {
    let mut frame = Vec::new();
    loop {
        let buf = reader.fill_buf().await?;
        if buf.is_empty() {
            if frame.is_empty() {
                return Ok(frame);
            }
            return Err(std::io::Error::from(std::io::ErrorKind::UnexpectedEof));
        }
        let newline = buf.iter().position(|b| *b == b'\n');
        let len = newline.map_or(buf.len(), |n| n + 1);
        if frame.len() + len > 16 * 1024 * 1024 {
            return Err(std::io::Error::from(std::io::ErrorKind::InvalidData));
        }
        frame.extend_from_slice(&buf[..len]);
        reader.consume(len);
        if newline.is_some() {
            return Ok(frame);
        }
    }
}
