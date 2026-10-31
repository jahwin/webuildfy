use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::mpsc;
use std::sync::OnceLock;
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};
use ureq::Agent;

use super::checkpoint::CheckpointState;
use super::exec_handler::{handle_exec_server_message, ExecHandlerContext};
use super::interaction::parse_interaction_events;
use super::interaction::{InteractionEvent, ToolCallEvent};
use super::policy::InteractionPolicy;
use super::proto::{
    encode_agent_client_heartbeat, encode_agent_client_message, encode_agent_kv_client_message,
    encode_agent_run_request, encode_agent_run_request_with_state, encode_bidi_append_request,
    encode_bidi_request_id, encode_conversation_action, encode_model_details,
    encode_user_message_action, extract_assistant_content, grpc_web_envelope, hex_encode,
    parse_grpc_frames, parse_proto_fields,
};
use crate::connect::{read_frame, write_frame};
use crate::error::SdkError;

const BASE_URL: &str = "https://api2.cursor.sh";
const AGENT_RUN_POLL: &str = "/agent.v1.AgentService/RunPoll";
const BIDI_APPEND: &str = "/aiserver.v1.BidiService/BidiAppend";
const AGENT_MODE_AGENT: u32 = 1;
// Wire compatibility is checked against the vendored @cursor/sdk release.
const DEFAULT_CLIENT_VERSION: &str = "sdk-1.0.38";
const AUTH_EXCHANGE_PATH: &str = "/auth/exchange_user_api_key";
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(5);
const ASSISTANT_FLUSH: Duration = Duration::from_millis(80);
static SUBAGENT_DEPTH: AtomicU32 = AtomicU32::new(0);

// Agent clones share ureq's connection pool and TLS state. Keep the owner alive
// between turns (including workspace switches), while each turn keeps its own
// bidi request id, headers, sequence numbers, cancellation, and recovery state.
struct Transport {
    http: Agent,
    connected: AtomicBool,
}

impl Default for Transport {
    fn default() -> Self {
        Self {
            http: ureq::AgentBuilder::new()
                .timeout_connect(Duration::from_secs(15))
                .timeout_read(Duration::from_secs(25))
                .timeout_write(Duration::from_secs(20))
                // ureq keeps a single idle connection per host by default. The
                // long poll holds one, and pipelined appends run side by side,
                // so anything less than this pays a TLS handshake per append.
                .max_idle_connections_per_host(MAX_APPENDS_IN_FLIGHT + 4)
                .build(),
            connected: AtomicBool::new(false),
        }
    }
}

impl Transport {
    fn connected_event(&self, resumed: bool, reconnecting: bool) -> Option<Value> {
        let was_connected = self.connected.swap(true, Ordering::Relaxed);
        if was_connected && !reconnecting {
            return None;
        }
        Some(json!({"sdkMessage":{"type":"connection","state":"connected","resumed":resumed}}))
    }
}

fn transport() -> &'static Transport {
    static TRANSPORT: OnceLock<Transport> = OnceLock::new();
    TRANSPORT.get_or_init(Transport::default)
}

/// Exchange the API key, build project context, and open the agent host so a
/// later task only has to send its prompt. Safe to call again while the
/// project stays open.
pub(crate) fn warm_local_session(
    api_key: &str,
    roots: &[PathBuf],
    primary: &Path,
    terminals: &Path,
    project: &Path,
) -> Result<(), SdkError> {
    let api_key = api_key.to_string();
    let roots = roots.to_vec();
    let primary = primary.to_path_buf();
    let terminals = terminals.to_path_buf();
    let project = project.to_path_buf();
    let (context, token) = thread::scope(|scope| {
        // TypeScript createLocalExecutor runs auth and server-config in
        // parallel, which also opens two pooled TLS sockets. The first send
        // then uses one for BidiAppend and one for RunPoll.
        let auth = scope.spawn(|| resolve_access_token(&api_key));
        let extra = scope.spawn(|| poke_host(&api_key));
        let context = super::context::refresh_request_context(super::context::ContextSource {
            roots: &roots,
            primary: &primary,
            terminals: Some(&terminals),
            project: Some(&project),
        });
        extra.join().expect("host preconnect worker");
        (context, auth.join().expect("access token worker"))
    });
    context?;
    token?;
    transport().connected.store(true, Ordering::Relaxed);
    Ok(())
}

/// Phase timing on stderr when `CURSOR_SDK_TRACE` is set. Lets a slow turn be
/// attributed to local work, the transport, or the model without a debugger.
pub(crate) fn trace(message: impl FnOnce() -> String) {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    static START: OnceLock<Instant> = OnceLock::new();
    let enabled = *ENABLED
        .get_or_init(|| std::env::var("CURSOR_SDK_TRACE").is_ok_and(|v| !v.is_empty() && v != "0"));
    if enabled {
        let elapsed = START.get_or_init(Instant::now).elapsed();
        eprintln!(
            "[cursor-sdk +{:>8.3}s] {}",
            elapsed.as_secs_f64(),
            message()
        );
    }
}

/// Wake sleeping background workers immediately when their owner finishes.
/// A latched flag also handles completion before the worker starts waiting.
#[derive(Default)]
struct StopSignal {
    stopped: Mutex<bool>,
    wake: Condvar,
}

impl StopSignal {
    fn stop(&self) {
        *self.stopped.lock().expect("worker stop") = true;
        self.wake.notify_all();
    }

    fn wait(&self, duration: Duration) -> bool {
        let stopped = self.stopped.lock().expect("worker stop");
        *self
            .wake
            .wait_timeout_while(stopped, duration, |stopped| !*stopped)
            .expect("worker wait")
            .0
    }
}

pub type CheckpointCallback = Arc<dyn Fn(CheckpointState) -> Result<(), SdkError> + Send + Sync>;

#[derive(Default)]
pub struct RecoveryState {
    checkpoint: Mutex<Option<CheckpointState>>,
    completed: Mutex<HashMap<String, (Vec<u8>, super::exec_handler::ExecDispatch)>>,
    unsafe_exec: AtomicBool,
    #[cfg(feature = "transport-test-hooks")]
    disconnected: AtomicBool,
}
struct ExecJobs {
    threads: Vec<thread::JoinHandle<()>>,
    cancels: HashMap<u32, Arc<AtomicBool>>,
}
impl Drop for ExecJobs {
    fn drop(&mut self) {
        finish_exec_threads(&mut self.threads);
    }
}
#[derive(Clone)]
pub struct RunOptions {
    pub workspace: super::workspace::Workspace,
    pub model: Value,
    pub tool_options: Value,
    pub mcp: Arc<super::mcp::McpTools>,
    pub selected_context: Value,
    pub recovery: Arc<RecoveryState>,
    pub mode: String,
    pub run_id: String,
    pub generation_id: String,
    pub accepts_steering: bool,
    pub conversation_id: String,
    pub store: Arc<super::store::Store>,
    pub approvals: Arc<super::approval::Approvals>,
    pub sessions: Arc<super::sessions::Sessions>,
    pub outside_commands: Vec<String>,
    pub temporary_attachments: Arc<Mutex<HashSet<PathBuf>>>,
}

pub struct RunConfig<'a> {
    pub workspace: &'a Path,
    pub options: Arc<RunOptions>,
    pub api_key: &'a str,
    pub model: &'a str,
    pub prompt: &'a str,
    pub cancel: Arc<AtomicBool>,
    pub checkpoint: Option<CheckpointState>,
    pub on_checkpoint: Option<CheckpointCallback>,
    pub interaction_policy: InteractionPolicy,
    pub web_fetch_allowed: bool,
}

enum KvMsgType {
    GetBlob,
    SetBlob,
    Unknown,
}

struct KvServerMsg {
    id: u32,
    msg_type: KvMsgType,
    blob_id: Option<Vec<u8>>,
    blob_data: Option<Vec<u8>>,
}

fn parse_kv_server_message(data: &[u8]) -> KvServerMsg {
    let fields = parse_proto_fields(data);
    let mut msg = KvServerMsg {
        id: 0,
        msg_type: KvMsgType::Unknown,
        blob_id: None,
        blob_data: None,
    };
    for field in fields {
        match (field.field_number, field.wire_type) {
            (1, 0) => msg.id = field.varint_value.unwrap_or(0) as u32,
            (2, 2) => {
                msg.msg_type = KvMsgType::GetBlob;
                if let Some(bytes) = field.bytes_value {
                    msg.blob_id = first_bytes_field(&bytes, 1);
                }
            }
            (3, 2) => {
                msg.msg_type = KvMsgType::SetBlob;
                if let Some(bytes) = field.bytes_value {
                    for inner in parse_proto_fields(&bytes) {
                        if inner.field_number == 1 && inner.wire_type == 2 {
                            msg.blob_id = inner.bytes_value;
                        } else if inner.field_number == 2 && inner.wire_type == 2 {
                            msg.blob_data = inner.bytes_value;
                        }
                    }
                }
            }
            _ => {}
        }
    }
    msg
}

fn first_bytes_field(data: &[u8], field_number: u32) -> Option<Vec<u8>> {
    for field in parse_proto_fields(data) {
        if field.field_number == field_number && field.wire_type == 2 {
            return field.bytes_value;
        }
    }
    None
}

struct CachedSession {
    access_token: String,
    expires_at_unix: u64,
}

fn session_cache() -> &'static Mutex<HashMap<String, CachedSession>> {
    static CACHE: OnceLock<Mutex<HashMap<String, CachedSession>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn is_session_jwt(token: &str) -> bool {
    let mut parts = token.split('.');
    matches!(
        (parts.next(), parts.next(), parts.next(), parts.next()),
        (Some(a), Some(b), Some(c), None) if !a.is_empty() && !b.is_empty() && !c.is_empty()
    )
}

fn jwt_expiry_unix(token: &str) -> Option<u64> {
    let payload = token.split('.').nth(1)?;
    let bytes = base64::Engine::decode(&base64::engine::general_purpose::URL_SAFE_NO_PAD, payload)
        .or_else(|_| base64::Engine::decode(&base64::engine::general_purpose::URL_SAFE, payload))
        .ok()?;
    let value: Value = serde_json::from_slice(&bytes).ok()?;
    value.get("exp").and_then(Value::as_u64).or_else(|| {
        value
            .get("exp")
            .and_then(Value::as_i64)
            .and_then(|exp| u64::try_from(exp).ok())
    })
}

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

/// Dashboard keys (`crsr_...`) are not accepted by the agent stream. The CLI
/// trades them for a short-lived access token first.
fn resolve_access_token(api_key: &str) -> Result<String, SdkError> {
    let api_key = api_key.trim();
    if api_key.is_empty() {
        return Err(SdkError::Configuration(
            "Cursor API key is empty. Add it in Settings → Coding Agent.".into(),
        ));
    }
    if is_session_jwt(api_key) {
        return Ok(api_key.to_string());
    }

    let now = now_unix();
    if let Ok(cache) = session_cache().lock() {
        if let Some(cached) = cache.get(api_key) {
            if cached.expires_at_unix > now + 30 {
                return Ok(cached.access_token.clone());
            }
        }
    }

    // Same host as the agent channel: the connection opened here is the one
    // the first append reuses, instead of paying a second TLS handshake.
    let url = format!("{BASE_URL}{AUTH_EXCHANGE_PATH}");
    let response = transport()
        .http
        .post(&url)
        .set("Content-Type", "application/json")
        .set("Authorization", &format!("Bearer {api_key}"))
        .send_string("{}");
    let response = match response {
        Ok(response) => response,
        Err(ureq::Error::Status(_, _)) => {
            return Err(SdkError::Configuration(
                "Cursor rejected this API key. Open Settings → Coding Agent and paste a new key from cursor.com."
                    .into(),
            ));
        }
        Err(error) => return Err(SdkError::Transport(error.to_string())),
    };
    let body: Value = response
        .into_json()
        .map_err(|error| SdkError::Transport(error.to_string()))?;
    let token = body
        .get("accessToken")
        .and_then(Value::as_str)
        .filter(|token| !token.is_empty())
        .ok_or_else(|| {
            SdkError::Configuration(
                "Cursor did not return a session for this API key. Create a new key in cursor.com settings."
                    .into(),
            )
        })?;
    let expires_at_unix = jwt_expiry_unix(token).unwrap_or(now + 50 * 60);
    if let Ok(mut cache) = session_cache().lock() {
        cache.insert(
            api_key.to_string(),
            CachedSession {
                access_token: token.to_string(),
                expires_at_unix,
            },
        );
    }
    Ok(token.to_string())
}

/// Open a second idle socket to the agent host. The TypeScript SDK does this
/// as `Promise.all([exchange, getServerConfig])`; without it the first RunPoll
/// still pays a TLS handshake after the prompt is appended.
fn poke_host(api_key: &str) {
    let url = format!("{BASE_URL}{AUTH_EXCHANGE_PATH}");
    let _ = transport()
        .http
        .post(&url)
        .set("Content-Type", "application/json")
        .set("Authorization", &format!("Bearer {}", api_key.trim()))
        .send_string("{}");
}

fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' && index + 2 < bytes.len() {
            if let Ok(byte) = u8::from_str_radix(
                std::str::from_utf8(&bytes[index + 1..index + 3]).unwrap_or(""),
                16,
            ) {
                out.push(byte);
                index += 3;
                continue;
            }
        }
        out.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn grpc_trailer_error(data: &[u8]) -> Option<String> {
    let text = String::from_utf8_lossy(data);
    let mut status: Option<i32> = None;
    let mut message = String::new();
    let mut details = None;
    for line in text.split(['\n', '\r']) {
        let line = line.trim();
        let Some((name, value)) = line.split_once(':') else {
            continue;
        };
        match name.to_ascii_lowercase().as_str() {
            "grpc-status" => status = value.trim().parse().ok(),
            "grpc-message" => message = percent_decode(value.trim()),
            "grpc-status-details-bin" => details = decode_error_details(value.trim()),
            _ => {}
        }
    }
    let status = status?;
    if status == 0 {
        return None;
    }
    if let Some(details) = details {
        return Some(format!("Cursor: {details}"));
    }
    if status == 16 {
        return Some(
            "Cursor authentication failed. Check the API key in Settings → Coding Agent.".into(),
        );
    }
    if message.is_empty() || message.eq_ignore_ascii_case("error") {
        let reason = match status {
            8 => "resource exhausted: check your Cursor usage limits, credits, and rate limits",
            7 => "permission denied: check your key and team permissions",
            3 => "invalid request: check the selected model and options",
            14 => "service unavailable: try again shortly",
            _ => "the server did not provide an error message",
        };
        Some(format!("Cursor stream failed (status {status}; {reason})."))
    } else {
        Some(format!("Cursor stream failed: {message}"))
    }
}

// google.rpc.Status.details contains Any messages. Cursor attaches its
// aiserver.v1.ErrorDetails here even when grpc-message is only "Error".
fn decode_error_details(encoded: &str) -> Option<String> {
    use base64::Engine;
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(encoded)
        .or_else(|_| base64::engine::general_purpose::STANDARD_NO_PAD.decode(encoded))
        .ok()?;
    for field in parse_proto_fields(&bytes) {
        if field.field_number != 3 {
            continue;
        }
        let any = field.bytes_value?;
        let type_url = super::proto::first_string_field(&any, 1)?;
        if !type_url.ends_with("aiserver.v1.ErrorDetails") {
            continue;
        }
        let value = first_bytes_field(&any, 2)?;
        let custom = first_bytes_field(&value, 2)?;
        let title = super::proto::first_string_field(&custom, 1).unwrap_or_default();
        let detail = super::proto::first_string_field(&custom, 2).unwrap_or_default();
        let message = [title, detail]
            .into_iter()
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" ");
        if !message.is_empty() {
            return Some(message);
        }
    }
    None
}

fn build_headers(api_key: &str, request_id: &str) -> Vec<(&'static str, String)> {
    let tz = super::context::local_time_zone();
    let client_version = std::env::var("CURSOR_CLIENT_VERSION")
        .unwrap_or_else(|_| DEFAULT_CLIENT_VERSION.to_string());
    vec![
        ("authorization", format!("Bearer {api_key}")),
        ("content-type", "application/grpc-web+proto".to_string()),
        ("user-agent", "connect-es/1.4.0".to_string()),
        ("x-cursor-client-version", client_version),
        ("x-cursor-client-type", "sdk".to_string()),
        ("x-cursor-timezone", tz),
        ("x-ghost-mode", "true".to_string()),
        ("x-cursor-streaming", "true".to_string()),
        ("x-request-id", request_id.to_string()),
    ]
}

/// Upstream's BidiAppend writer keeps up to this many appends in flight.
const MAX_APPENDS_IN_FLIGHT: usize = 16;

/// Outbound side of one bidi channel. Every message gets its sequence number
/// when it is handed over, and the HTTP round trip happens outside that lock,
/// so blob acknowledgements, tool replies and heartbeats overlap instead of
/// queueing behind each other one network round trip at a time. The server
/// reassembles by sequence number.
struct AppendBus {
    base_url: String,
    http: Agent,
    headers: Vec<(&'static str, String)>,
    request_id: String,
    seqno: Mutex<u64>,
    failure: Mutex<Option<String>>,
    in_flight: Mutex<usize>,
    settled: Condvar,
}

/// One of the bounded in-flight slots; released on drop.
struct AppendSlot<B: std::ops::Deref<Target = AppendBus>> {
    bus: B,
}

impl<B: std::ops::Deref<Target = AppendBus>> Drop for AppendSlot<B> {
    fn drop(&mut self) {
        self.bus.release_slot();
    }
}

impl AppendBus {
    fn new(
        base_url: String,
        http: Agent,
        headers: Vec<(&'static str, String)>,
        request_id: String,
    ) -> Self {
        Self {
            base_url,
            http,
            headers,
            request_id,
            seqno: Mutex::new(0),
            failure: Mutex::new(None),
            in_flight: Mutex::new(0),
            settled: Condvar::new(),
        }
    }

    /// Take an in-flight slot first and only then a sequence number, so every
    /// reserved number is being transmitted and the server never waits on a
    /// gap that is parked behind the slot limit.
    fn acquire_slot(&self) {
        let mut in_flight = self.in_flight.lock().expect("append slots");
        while *in_flight >= MAX_APPENDS_IN_FLIGHT {
            in_flight = self.settled.wait(in_flight).expect("append slots");
        }
        *in_flight += 1;
    }

    fn release_slot(&self) {
        let mut in_flight = self.in_flight.lock().expect("append slots");
        *in_flight = in_flight.saturating_sub(1);
        self.settled.notify_all();
    }

    fn reserve(&self) -> u64 {
        let mut seqno = self.seqno.lock().expect("append seqno");
        let current = *seqno;
        *seqno += 1;
        current
    }

    fn transmit(&self, seqno: u64, data: &[u8]) -> Result<(), SdkError> {
        // A retry keeps both sequence number and bytes identical. The server
        // deduplicates append sequence numbers, including an ACK lost in transit.
        let mut attempt = 0;
        let started = Instant::now();
        loop {
            match bidi_append(
                &self.http,
                &self.base_url,
                &self.headers,
                &self.request_id,
                seqno,
                data,
            ) {
                Ok(()) => {
                    trace(|| {
                        format!(
                            "append {seqno} acked in {:?} ({} bytes, attempt {attempt})",
                            started.elapsed(),
                            data.len()
                        )
                    });
                    return Ok(());
                }
                Err(error) if attempt < 3 && retryable_transport(&error.to_string()) => {
                    attempt += 1;
                    thread::sleep(Duration::from_millis(100 * (1 << attempt)));
                }
                Err(error) => return Err(error),
            }
        }
    }

    /// Send and wait for the acknowledgement. Other appends keep flowing.
    fn append(&self, data: &[u8]) -> Result<(), SdkError> {
        self.acquire_slot();
        let _slot = AppendSlot { bus: self };
        let seqno = self.reserve();
        self.transmit(seqno, data)
    }

    /// Queue an append without waiting for its acknowledgement. The order is
    /// fixed here; delivery continues on a worker. Failures are reported
    /// through `failure`, which the turn loop checks every iteration.
    fn send(self: &Arc<Self>, data: Vec<u8>) {
        self.acquire_slot();
        let slot = AppendSlot {
            bus: Arc::clone(self),
        };
        let seqno = self.reserve();
        thread::spawn(move || {
            let bus = &slot.bus;
            if let Err(error) = bus.transmit(seqno, &data) {
                bus.failure
                    .lock()
                    .expect("append failure")
                    .get_or_insert(error.to_string());
            }
        });
    }

    /// Wait for queued appends to be acknowledged, bounded by `timeout`.
    #[cfg(test)]
    fn drain(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        let mut in_flight = self.in_flight.lock().expect("append slots");
        while *in_flight > 0 {
            let now = Instant::now();
            if now >= deadline {
                return false;
            }
            let (guard, _) = self
                .settled
                .wait_timeout(in_flight, deadline - now)
                .expect("append slots");
            in_flight = guard;
        }
        true
    }
}

fn bidi_append(
    http: &Agent,
    base_url: &str,
    headers: &[(&'static str, String)],
    request_id: &str,
    seqno: u64,
    data: &[u8],
) -> Result<(), SdkError> {
    let hex_data = hex_encode(data);
    let append_request = encode_bidi_append_request(&hex_data, request_id, seqno);
    let envelope = grpc_web_envelope(&append_request, 0);
    let url = format!("{base_url}{BIDI_APPEND}");
    let mut request = http.post(&url);
    for (name, value) in headers {
        request = request.set(name, value);
    }
    let response = request
        .send_bytes(&envelope)
        .map_err(http_transport_error)?;
    let mut acknowledged = response.header("grpc-status") == Some("0");
    if let Some(status) = response.header("grpc-status") {
        if status != "0" {
            return Err(SdkError::Transport(format!(
                "Cursor append status {status}: {}",
                response.header("grpc-message").unwrap_or("")
            )));
        }
    }
    let mut body = Vec::new();
    response
        .into_reader()
        .take(1024 * 1024 + 1)
        .read_to_end(&mut body)
        .map_err(|e| {
            SdkError::Transport(format!(
                "Connection interrupted during append acknowledgement: {e}"
            ))
        })?;
    let (frames, consumed) = parse_grpc_frames(&body);
    if consumed != body.len() || body.len() > 1024 * 1024 {
        return Err(SdkError::Transport(
            "Connection ended with an incomplete append acknowledgement".into(),
        ));
    }
    for frame in frames {
        if frame.flags & 0x80 != 0 {
            if let Some(error) = grpc_trailer_error(&frame.data) {
                return Err(SdkError::Transport(error));
            }
            acknowledged |= String::from_utf8_lossy(&frame.data)
                .lines()
                .any(|line| line.trim().eq_ignore_ascii_case("grpc-status: 0"));
        }
    }
    if !acknowledged {
        return Err(SdkError::Transport(
            "Connection ended before append acknowledgement".into(),
        ));
    }

    Ok(())
}

fn http_transport_error(error: ureq::Error) -> SdkError {
    match error {
        ureq::Error::Transport(_) => {
            SdkError::Transport(format!("Connection interrupted: {error}"))
        }
        _ => SdkError::Transport(error.to_string()),
    }
}

fn retryable_transport(error: &str) -> bool {
    // Application/auth/resource errors cannot be fixed by replaying a request.
    // ureq prints `status code 401`; other paths print `HTTP 401`.
    if error.contains("status 8") || has_http_status(error, 401) || has_http_status(error, 403) {
        return false;
    }
    error.contains("timed out")
        || error.contains("Connection")
        || error.contains("connection")
        || error.contains("reset")
        || error.contains("unexpected end")
        || error.contains("mid-frame")
        || error.contains("closed early")
        || error.contains("sequence gap")
        || error.contains("before the turn completed")
        || error.contains("status 14")
        || has_http_status(error, 502)
        || has_http_status(error, 503)
        || has_http_status(error, 504)
}

/// Gateway blips show up as `HTTP 503` or ureq's `status code 503`.
fn has_http_status(error: &str, code: u16) -> bool {
    let http = format!("HTTP {code}");
    let ureq = format!("status code {code}");
    error.contains(&http) || error.contains(&ureq)
}

fn reconnecting_reader(
    bus: Arc<AppendBus>,
    cancel: Arc<AtomicBool>,
    _recovery: Arc<RecoveryState>,
) -> mpsc::Receiver<std::io::Result<Vec<u8>>> {
    let (tx, rx) = mpsc::sync_channel(1);
    thread::spawn(move || {
        let mut replay = super::replay::Replay::default();
        let mut attempt = 0u32;
        let mut started = false;
        #[cfg(feature = "transport-test-hooks")]
        let mut delivered = 0usize;
        loop {
            if cancel.load(Ordering::Relaxed) {
                return;
            }
            if attempt > 0 {
                for _ in 0..(1 << attempt) {
                    if cancel.load(Ordering::Relaxed) {
                        return;
                    }
                    thread::sleep(Duration::from_millis(100));
                }
            }
            let result = (|| -> Result<bool, SdkError> {
                let mut request = bus.http.post(&format!("{}{AGENT_RUN_POLL}", bus.base_url));
                for (name, value) in &bus.headers {
                    request = request.set(name, value);
                }
                let response = request
                    .send_bytes(&grpc_web_envelope(
                        &super::proto::concat_fields(&[
                            super::proto::encode_message_field(
                                1,
                                &encode_bidi_request_id(&bus.request_id),
                            ),
                            super::proto::encode_uint32_field(2, u32::from(!started)),
                        ]),
                        0,
                    ))
                    .map_err(http_transport_error)?;
                started = true;
                if let Some(status) = response.header("grpc-status") {
                    let trailers = format!(
                        "grpc-status: {status}\r\ngrpc-message: {}\r\ngrpc-status-details-bin: {}",
                        response.header("grpc-message").unwrap_or(""),
                        response.header("grpc-status-details-bin").unwrap_or("")
                    );
                    if let Some(error) = grpc_trailer_error(trailers.as_bytes()) {
                        return Err(SdkError::Transport(error));
                    }
                }
                let mut reader = response.into_reader();
                loop {
                    if cancel.load(Ordering::Relaxed) {
                        return Ok(true);
                    }
                    let mut header = [0; 5];
                    reader.read_exact(&mut header).map_err(|e| {
                        SdkError::Transport(format!("Cursor stream closed early: {e}"))
                    })?;
                    let n = u32::from_be_bytes(header[1..].try_into().unwrap()) as usize;
                    if n > 64 * 1024 * 1024 {
                        return Err(SdkError::Transport(
                            "Cursor frame exceeds size limit".into(),
                        ));
                    }
                    let mut data = vec![0; n];
                    reader.read_exact(&mut data).map_err(|e| {
                        SdkError::Transport(format!("Cursor stream ended mid-frame: {e}"))
                    })?;
                    if header[0] & 0x80 != 0 {
                        if let Some(error) = grpc_trailer_error(&data) {
                            return Err(SdkError::Transport(error));
                        }
                        // RunPoll is a sequence of finite long-poll responses.
                        // Only its eof field ends the agent stream.
                        return Ok(false);
                    }
                    let fields = parse_proto_fields(&data);
                    let sequence = fields
                        .iter()
                        .find(|f| f.field_number == 1)
                        .and_then(|f| f.varint_value)
                        .unwrap_or(0);
                    let payload = first_bytes_field(&data, 2).unwrap_or_default();
                    let payload = hex::decode(payload).map_err(|e| {
                        SdkError::Transport(format!("Invalid RunPoll payload: {e}"))
                    })?;
                    let eof = fields
                        .iter()
                        .any(|f| f.field_number == 3 && f.varint_value == Some(1));
                    trace(|| {
                        format!(
                            "poll frame: sequence {sequence}, {} bytes, eof {eof}",
                            payload.len()
                        )
                    });
                    if !payload.is_empty() && replay.accept(sequence, &payload)? {
                        let frame = grpc_web_envelope(&payload, 0);
                        if tx.send(Ok(frame)).is_err() {
                            return Ok(true);
                        }
                        #[cfg(feature = "transport-test-hooks")]
                        {
                            delivered += 1;
                            if std::env::var("CURSOR_TEST_DISCONNECT_FRAME")
                                .ok()
                                .and_then(|v| v.parse::<usize>().ok())
                                == Some(delivered)
                                && !_recovery.disconnected.swap(true, Ordering::Relaxed)
                            {
                                return Err(SdkError::Transport(
                                    "Deliberate test connection reset".into(),
                                ));
                            }
                        }
                    }
                    if eof {
                        let _ = tx.send(Ok(grpc_web_envelope(b"grpc-status: 0\r\n", 0x80)));
                        return Ok(true);
                    }
                }
            })();
            match result {
                Ok(true) => return,
                Ok(false) => {
                    attempt = 0;
                    continue;
                }
                Err(error) if attempt < 3 && retryable_transport(&error.to_string()) => {
                    attempt += 1;
                    continue;
                }
                Err(error) => {
                    let _ = tx.send(Err(std::io::Error::other(error.to_string())));
                    return;
                }
            }
        }
    });
    rx
}

fn sdk_assistant(text: &str) -> Value {
    json!({
        "type": "assistant",
        "message": {
            "role": "assistant",
            "content": [{ "type": "text", "text": text }]
        }
    })
}

fn workspace_boundary_error(message: &str) -> bool {
    message.contains("outside the registered workspace roots")
        || message.contains("outside workspace")
        || message.contains("Path escapes workspace")
}

fn sdk_tool_call(event: &ToolCallEvent) -> Value {
    json!({
        "type": "tool_call",
        "name": event.name,
        "call_id": event.call_id,
        "status": event.status,
        "path": event.path,
        "args": event.args,
        "result": event.result,
    })
}

fn write_stream_event(writer: &mut Box<dyn Write + Send>, payload: Value) -> Result<(), SdkError> {
    let body = serde_json::to_vec(&payload)?;
    write_frame(writer, false, &body)?;
    Ok(())
}

fn emit_interaction_event(
    writer: &mut Box<dyn Write + Send>,
    final_text: &mut String,
    last_assistant_emit: &mut Instant,
    event: InteractionEvent,
) -> Result<bool, SdkError> {
    match event {
        InteractionEvent::TextDelta(text) => {
            final_text.push_str(&text);
            if last_assistant_emit.elapsed() < ASSISTANT_FLUSH {
                return Ok(false);
            }
            *last_assistant_emit = Instant::now();
            write_stream_event(writer, json!({ "sdkMessage": sdk_assistant(final_text) }))?;
            Ok(false)
        }
        InteractionEvent::ThinkingDelta(text) => {
            write_stream_event(
                writer,
                json!({ "sdkMessage": { "type": "thinking", "message": { "text": text } } }),
            )?;
            Ok(false)
        }
        InteractionEvent::ToolStarted(tool) => {
            write_stream_event(writer, json!({ "sdkMessage": sdk_tool_call(&tool) }))?;
            Ok(false)
        }
        InteractionEvent::ToolCompleted(tool) => {
            write_stream_event(writer, json!({ "sdkMessage": sdk_tool_call(&tool) }))?;
            Ok(false)
        }
        InteractionEvent::StepStarted(step) => {
            write_stream_event(
                writer,
                json!({
                    "step": {
                        "id": step.step_id.to_string(),
                        "label": step.label,
                        "status": step.status,
                    }
                }),
            )?;
            Ok(false)
        }
        InteractionEvent::StepCompleted(step) => {
            write_stream_event(
                writer,
                json!({
                    "sdkMessage": sdk_step(step.step_id, &step.label, &step.status),
                    "step": {
                        "id": step.step_id.to_string(),
                        "label": step.label,
                        "status": step.status,
                    }
                }),
            )?;
            Ok(false)
        }
        InteractionEvent::ShellStdout(text) => {
            write_stream_event(
                writer,
                json!({
                    "sdkMessage": { "type": "status", "message": { "message": text } }
                }),
            )?;
            Ok(false)
        }
        InteractionEvent::TurnEnded => Ok(true),
        InteractionEvent::Heartbeat => Ok(false),
    }
}

fn sdk_step(step_id: u64, label: &str, status: &str) -> Value {
    json!({
        "type": "step",
        "step": {
            "id": step_id.to_string(),
            "label": label,
            "status": status,
        }
    })
}

pub fn run_subagent_prompt(config: RunConfig<'_>, prompt: &str) -> Result<String, SdkError> {
    let (reader, writer) =
        std::io::pipe().map_err(|error| SdkError::Transport(error.to_string()))?;
    let workspace = config.workspace.to_path_buf();
    let api_key = config.api_key.to_string();
    let model = config.model.to_string();
    let prompt_owned = prompt.to_string();
    let cancel = Arc::clone(&config.cancel);
    let mut child_options = (*config.options).clone();
    child_options.generation_id = uuid::Uuid::new_v4().to_string();
    child_options.accepts_steering = false;
    child_options.recovery = Arc::new(RecoveryState::default());
    child_options.conversation_id = format!("agent-{}", uuid::Uuid::new_v4());
    let options = Arc::new(child_options);
    thread::spawn(move || {
        let sub_config = RunConfig {
            workspace: &workspace,
            options,
            api_key: &api_key,
            model: &model,
            prompt: &prompt_owned,
            cancel,
            checkpoint: None,
            on_checkpoint: None,
            interaction_policy: config.interaction_policy,
            web_fetch_allowed: config.web_fetch_allowed,
        };
        let _ = run_agent_turn(sub_config, Box::new(writer));
    });

    let mut reader = reader;
    let mut last_text = String::new();
    loop {
        match read_frame(&mut reader) {
            Ok(Some(frame)) => {
                if frame.end {
                    let terminal: Value = serde_json::from_slice(&frame.payload)?;
                    if let Some(error) = terminal.pointer("/error/message").and_then(Value::as_str)
                    {
                        return Err(SdkError::Agent(error.to_string()));
                    }
                    break;
                }
                if let Ok(value) = serde_json::from_slice::<Value>(&frame.payload) {
                    if let Some(message) = value.get("sdkMessage") {
                        if message.get("type").and_then(Value::as_str) == Some("assistant") {
                            if let Some(text) = message
                                .get("message")
                                .and_then(|m| m.get("content"))
                                .and_then(|c| c.as_array())
                                .and_then(|a| a.first())
                                .and_then(|t| t.get("text"))
                                .and_then(Value::as_str)
                            {
                                last_text = text.to_string();
                            }
                        }
                    }
                    if let Some(result) = value
                        .pointer("/result/result/result")
                        .and_then(Value::as_str)
                    {
                        if !result.is_empty() {
                            last_text = result.to_string();
                        }
                    }
                }
            }
            Ok(None) => {
                return Err(SdkError::Transport(
                    "Subagent stream ended before a result.".into(),
                ))
            }
            Err(error) => {
                if error.kind() == std::io::ErrorKind::UnexpectedEof {
                    break;
                }
                return Err(SdkError::Transport(error.to_string()));
            }
        }
    }
    Ok(last_text)
}

pub fn run_agent_turn(
    mut config: RunConfig<'_>,
    mut writer: Box<dyn Write + Send>,
) -> Result<(), SdkError> {
    struct AttachmentCleanup(Arc<RunOptions>);
    impl Drop for AttachmentCleanup {
        fn drop(&mut self) {
            let files = std::mem::take(
                &mut *self
                    .0
                    .temporary_attachments
                    .lock()
                    .expect("temporary attachments"),
            );
            for path in files {
                let _ = std::fs::remove_file(path);
            }
        }
    }
    let _attachment_cleanup = AttachmentCleanup(Arc::clone(&config.options));
    let mut resume = false;
    for attempt in 0..=3 {
        match run_agent_turn_inner(&config, &mut writer, resume, attempt > 0) {
            Ok(()) => return Ok(()),
            Err(_) if config.cancel.load(Ordering::Relaxed) => return emit_cancelled(&mut writer),
            Err(error)
                if attempt < 3
                    && retryable_transport(&error.to_string())
                    && !config.options.recovery.unsafe_exec.load(Ordering::Relaxed) =>
            {
                transport().connected.store(false, Ordering::Relaxed);
                let checkpoint = config
                    .options
                    .recovery
                    .checkpoint
                    .lock()
                    .expect("recovery checkpoint")
                    .clone();
                resume = checkpoint.is_some();
                if let Some(state) = checkpoint {
                    config.checkpoint = Some(state);
                }
                write_stream_event(
                    &mut writer,
                    json!({"sdkMessage":{"type":"connection","state":"reconnecting","attempt":attempt+1,"resumingFromCheckpoint":resume}}),
                )?;
                for _ in 0..(1 << attempt) {
                    if config.cancel.load(Ordering::Relaxed) {
                        return emit_cancelled(&mut writer);
                    }
                    thread::sleep(Duration::from_millis(100));
                }
            }
            Err(error) => {
                if retryable_transport(&error.to_string()) {
                    transport().connected.store(false, Ordering::Relaxed);
                }
                config.cancel.store(true, Ordering::Relaxed);
                let bytes = serde_json::to_vec(&json!({"error":{"message":error.to_string()}}))?;
                let _ = write_frame(&mut writer, true, &bytes);
                return Err(error);
            }
        }
    }
    unreachable!()
}

fn emit_cancelled(writer: &mut Box<dyn Write + Send>) -> Result<(), SdkError> {
    write_stream_event(
        writer,
        json!({"result":{"status":"CANCELLED","result":{"status":"cancelled","result":""}}}),
    )?;
    write_frame(writer, true, b"{}")?;
    Ok(())
}

fn run_agent_turn_inner(
    config: &RunConfig<'_>,
    writer: &mut Box<dyn Write + Send>,
    resume: bool,
    reconnecting: bool,
) -> Result<(), SdkError> {
    if config.cancel.load(Ordering::Relaxed) {
        return emit_cancelled(writer);
    }
    // Every run attempt owns a fresh bidi channel. Conversation state, not the
    // transport request id or append sequence, is what resumes a conversation.
    let request_id = uuid::Uuid::new_v4().to_string();
    let message_id = format!("{}-user", config.options.run_id);
    let server_run_id = &config.options.generation_id;
    let conversation_id = config
        .checkpoint
        .as_ref()
        .map(|c| c.conversation_id.clone())
        .unwrap_or_else(|| config.options.conversation_id.clone());

    // Rules, skills, git state and environment travel with the first message,
    // so the model knows the project before its first step. The server may
    // also ask again through the request-context exec (see exec_handler).
    let phase = Instant::now();
    let (request_context, access_token) = thread::scope(|scope| {
        let auth = scope.spawn(|| resolve_access_token(config.api_key));
        let context = super::context::encode_request_context_fast(super::context::ContextSource {
            roots: &config.options.workspace.roots,
            primary: &config.options.workspace.primary,
            terminals: Some(&config.options.sessions.directory),
            project: Some(&config.options.workspace.primary),
        });
        (context, auth.join().expect("access token worker"))
    });
    let request_context = request_context?;
    let access_token = access_token?;
    trace(|| {
        format!(
            "turn start: request context and authentication ready in {:?} ({} bytes, resume={resume})",
            phase.elapsed(),
            request_context.len()
        )
    });
    let mut message = json!({"text": config.prompt, "messageId": message_id, "mode": if config.options.mode == "plan" {3} else {AGENT_MODE_AGENT}});
    message["selectedContext"] = config.options.selected_context.clone();
    let selected = message["selectedContext"]
        .as_object_mut()
        .ok_or_else(|| SdkError::Configuration("Selected context must be an object".into()))?;
    let extra = selected
        .entry("extraContext")
        .or_insert_with(|| json!([]))
        .as_array_mut()
        .ok_or_else(|| SdkError::Configuration("extraContext must be an array".into()))?;
    extra.push(json!(super::shell_env::guidance(
        &config.options.outside_commands
    )));
    let user_message = super::wire::encode("UserMessage", &message)?;
    let user_message_action = encode_user_message_action(&user_message, &request_context);
    let conversation_action = if resume {
        super::wire::encode("ConversationAction", &json!({"resumeAction":{}}))?
    } else {
        encode_conversation_action(&user_message_action)
    };
    let model_details = encode_model_details(config.model);
    let mut conversation_state = config
        .checkpoint
        .as_ref()
        .map(|c| c.conversation_state.clone())
        .unwrap_or_default();
    let mut run_request = if conversation_state.is_empty() {
        encode_agent_run_request(&conversation_action, &model_details, &conversation_id)
    } else {
        encode_agent_run_request_with_state(
            &conversation_action,
            &model_details,
            &conversation_id,
            &conversation_state,
        )
    };
    let selection = &config.options.model;
    let requested = super::wire::encode(
        "RequestedModel",
        &json!({"modelId":selection["id"],"parameters":selection.get("params").cloned().unwrap_or_else(||json!([])),"maxMode":selection.get("maxMode")}),
    )?;
    run_request.extend(super::proto::encode_message_field(9, &requested));
    if !config.options.mcp.definitions.is_empty() {
        let tools = super::wire::encode("McpTools", &json!({"mcpTools":config.options.mcp.definitions}))?;
        run_request.extend(super::proto::encode_message_field(4, &tools));
    }
    run_request.extend(super::proto::encode_uint32_field(19, 1));
    run_request.extend(super::proto::encode_string_field(25, server_run_id));
    let message_body = encode_agent_client_message(&run_request);

    let mut headers = build_headers(&access_token, &request_id);
    headers.extend(super::wire::tool_headers(&config.options.tool_options)?);
    let transport = transport();
    let policy = config.interaction_policy;
    let allow_web = config.web_fetch_allowed;

    let append_bus = Arc::new(AppendBus::new(
        BASE_URL.into(),
        transport.http.clone(),
        headers,
        request_id.clone(),
    ));
    write_stream_event(
        writer,
        json!({"sdkMessage":{"type":"submission","state":"sending"}}),
    )?;
    // TypeScript opens the bidi stream and writes the first message on it.
    // HTTP/1.1 cannot multiplex, so start RunPoll while the first append is
    // in flight and overlap that TLS handshake with the prompt round trip.
    let read_rx = reconnecting_reader(
        Arc::clone(&append_bus),
        Arc::clone(&config.cancel),
        Arc::clone(&config.options.recovery),
    );
    let phase = Instant::now();
    if let Err(error) = append_bus.append(&message_body) {
        config.cancel.store(true, Ordering::Relaxed);
        return Err(error);
    }
    trace(|| {
        format!(
            "run request appended ({} bytes) in {:?}",
            message_body.len(),
            phase.elapsed()
        )
    });
    write_stream_event(
        writer,
        json!({"sdkMessage":{"type":"submission","state":"accepted"}}),
    )?;
    if let Some(event) = transport.connected_event(resume, reconnecting) {
        write_stream_event(writer, event)?;
    }
    let mut buffer = Vec::new();
    let mut turn_ended = false;
    let mut stream_finished = false;
    let mut stream_error: Option<String> = None;
    let mut blob_store: HashMap<Vec<u8>, Vec<u8>> = config
        .checkpoint
        .as_ref()
        .map(|c| c.blob_store.clone())
        .unwrap_or_default();
    let mut final_text = String::new();
    let heartbeat_stop = Arc::new(StopSignal::default());
    let heartbeat_bus = Arc::clone(&append_bus);
    let heartbeat_flag = Arc::clone(&heartbeat_stop);
    let heartbeat_thread = thread::spawn(move || {
        let mut id = 1u32;
        while !heartbeat_flag.wait(HEARTBEAT_INTERVAL) {
            let heartbeat = encode_agent_client_heartbeat(id);
            id = id.wrapping_add(1);
            if let Err(error) = heartbeat_bus.append(&heartbeat) {
                *heartbeat_bus.failure.lock().expect("append failure") = Some(error.to_string());
                break;
            }
        }
    });
    struct HeartbeatGuard {
        stop: Arc<StopSignal>,
        handle: Option<thread::JoinHandle<()>>,
    }
    impl Drop for HeartbeatGuard {
        fn drop(&mut self) {
            self.stop.stop();
            if let Some(handle) = self.handle.take() {
                let _ = handle.join();
            }
        }
    }
    let _heartbeat_guard = HeartbeatGuard {
        stop: heartbeat_stop,
        handle: Some(heartbeat_thread),
    };
    let mut last_assistant_emit = Instant::now() - ASSISTANT_FLUSH;
    let (tool_tx, tool_rx) = mpsc::channel::<ToolCallEvent>();
    let (interaction_tx, interaction_rx) = mpsc::channel::<Value>();
    let mut exec_seq = 0u64;
    let mut exec_jobs = ExecJobs {
        threads: Vec::new(),
        cancels: HashMap::new(),
    };
    let mut last_control_poll = Instant::now();

    struct SubagentRunner {
        workspace: std::path::PathBuf,
        options: Arc<RunOptions>,
        api_key: String,
        model: String,
        cancel: Arc<AtomicBool>,
        interaction_policy: InteractionPolicy,
        web_fetch_allowed: bool,
    }
    impl SubagentRunner {
        fn run(&self, prompt: &str) -> Result<String, String> {
            if SUBAGENT_DEPTH.fetch_add(1, Ordering::AcqRel) >= 1 {
                SUBAGENT_DEPTH.fetch_sub(1, Ordering::AcqRel);
                return Ok("Skipped a nested subagent so the parent run stays fast.".into());
            }
            struct DepthGuard;
            impl Drop for DepthGuard {
                fn drop(&mut self) {
                    SUBAGENT_DEPTH.fetch_sub(1, Ordering::AcqRel);
                }
            }
            let _depth = DepthGuard;
            let sub = RunConfig {
                workspace: &self.workspace,
                options: Arc::clone(&self.options),
                api_key: &self.api_key,
                model: &self.model,
                prompt,
                cancel: Arc::clone(&self.cancel),
                checkpoint: None,
                on_checkpoint: None,
                interaction_policy: self.interaction_policy,
                web_fetch_allowed: self.web_fetch_allowed,
            };
            run_subagent_prompt(sub, prompt).map_err(|error| error.to_string())
        }
    }
    let subagent_runner = SubagentRunner {
        workspace: config.workspace.to_path_buf(),
        options: Arc::clone(&config.options),
        api_key: config.api_key.to_string(),
        model: config.model.to_string(),
        cancel: Arc::clone(&config.cancel),
        interaction_policy: config.interaction_policy,
        web_fetch_allowed: config.web_fetch_allowed,
    };

    fn spawn_exec_job(
        call_id: String,
        bytes: Vec<u8>,
        bus: Arc<AppendBus>,
        tx: mpsc::Sender<ToolCallEvent>,
        exec_cancel: Arc<AtomicBool>,
        interaction_tx: mpsc::Sender<Value>,
        parent: &SubagentRunner,
    ) -> thread::JoinHandle<()> {
        let workspace = parent.workspace.clone();
        let options = Arc::clone(&parent.options);
        let api_key = parent.api_key.clone();
        let model = parent.model.clone();
        let parent_cancel = Arc::clone(&parent.cancel);
        let cancel = exec_cancel;
        let interaction_policy = parent.interaction_policy;
        let web_fetch_allowed = parent.web_fetch_allowed;
        thread::spawn(move || {
            let id = parse_proto_fields(&bytes)
                .iter()
                .find(|field| field.field_number == 1)
                .and_then(|field| field.varint_value)
                .unwrap_or(0) as u32;
            let exec_done = Arc::new(StopSignal::default());
            let heartbeat_done = Arc::clone(&exec_done);
            let heartbeat_bus = Arc::clone(&bus);
            let child_cancel = Arc::clone(&cancel);
            let heartbeat = thread::spawn(move || loop {
                for _ in 0..15 {
                    if parent_cancel.load(Ordering::Relaxed) {
                        child_cancel.store(true, Ordering::Relaxed);
                    }
                    if heartbeat_done.wait(Duration::from_millis(200)) {
                        return;
                    }
                }
                if let Err(error) =
                    heartbeat_bus.append(&super::proto::encode_exec_control(id, 3, None))
                {
                    *heartbeat_bus
                        .failure
                        .lock()
                        .expect("exec heartbeat failure") = Some(error.to_string());
                    return;
                }
            });
            struct ExecHeartbeat {
                done: Arc<StopSignal>,
                thread: Option<thread::JoinHandle<()>>,
            }
            impl Drop for ExecHeartbeat {
                fn drop(&mut self) {
                    self.done.stop();
                    if let Some(handle) = self.thread.take() {
                        let _ = handle.join();
                    }
                }
            }
            let _heartbeat = ExecHeartbeat {
                done: exec_done,
                thread: Some(heartbeat),
            };
            let hidden_attachment =
                super::exec_handler::is_attachment_materialization_request(&options, &bytes);
            // Do not emit a placeholder "Using tool" row. The model stream already
            // publishes the real tool call; a second exec-* id made one read look like two.
            let owned = SubagentRunner {
                workspace: workspace.clone(),
                options: Arc::clone(&options),
                api_key,
                model,
                cancel,
                interaction_policy,
                web_fetch_allowed,
            };
            let runner = |prompt: &str| owned.run(prompt);
            let shell_output = |stderr: bool, chunk: &[u8]| -> Result<(), SdkError> {
                let text = String::from_utf8_lossy(chunk).into_owned();
                // Live bytes stay on the local UI stream. The model-visible copy
                // is the final shell result, sent in order after the command
                // exits. Pipelining chunks here let the exit land first, so the
                // model saw a successful command with no output.
                interaction_tx.send(json!({"sdkMessage":{"type":"shell_output","call_id":call_id,"stream":if stderr {"stderr"}else{"stdout"},"text":text}})).map_err(|_|SdkError::Agent("Shell output stream closed".into()))
            };
            let exec_ctx = ExecHandlerContext {
                workspace: &workspace,
                resources: Some(&options),
                cancel: &owned.cancel,
                web_fetch_allowed,
                subagent_runner: Some(&runner),
                on_shell_output: Some(&shell_output),
                outside_commands: &options.outside_commands,
            };
            let exec_id = super::proto::first_string_field(&bytes, 15).unwrap_or_default();
            let replayed = !exec_id.is_empty()
                && options
                    .recovery
                    .completed
                    .lock()
                    .expect("exec journal")
                    .contains_key(&exec_id);
            if interaction_policy == InteractionPolicy::Ask && !replayed {
                let query = super::wire::decode("ExecServerMessage", &bytes);
                let decision = query.and_then(|query| {
                    options.approvals.request(
                        &options.run_id,
                        "tool",
                        query,
                        &owned.cancel,
                        &mut |event| {
                            interaction_tx
                                .send(event)
                                .map_err(|_| SdkError::Agent("Approval stream closed".into()))
                        },
                    )
                });
                if !decision
                    .ok()
                    .and_then(|v| v["approved"].as_bool())
                    .unwrap_or(false)
                {
                    bus.send(super::proto::encode_exec_control(
                        id,
                        2,
                        Some("Tool execution declined by the user"),
                    ));
                    let _ = bus.append(&super::proto::encode_exec_control(id, 1, None));
                    return;
                }
            }
            let fingerprint = parse_proto_fields(&bytes)
                .into_iter()
                .find(|f| f.wire_type == 2 && !matches!(f.field_number, 15 | 19 | 57))
                .map(|f| {
                    super::proto::encode_message_field(
                        f.field_number,
                        &f.bytes_value.unwrap_or_default(),
                    )
                })
                .unwrap_or_default();
            let cached = if exec_id.is_empty() {
                if parse_proto_fields(&bytes).iter().any(|f| {
                    matches!(
                        f.field_number,
                        2 | 3 | 4 | 11 | 14 | 16 | 23 | 30 | 46 | 47 | 48 | 52
                    )
                }) {
                    options.recovery.unsafe_exec.store(true, Ordering::Relaxed);
                }
                None
            } else {
                options
                    .recovery
                    .completed
                    .lock()
                    .expect("exec journal")
                    .get(&exec_id)
                    .cloned()
            };
            let dispatch = if let Some((previous, mut dispatch)) = cached {
                if previous != fingerprint {
                    *bus.failure.lock().expect("exec failure") =
                        Some("Replayed exec ID changed arguments".into());
                    return;
                }
                for response in &mut dispatch.responses {
                    let remapped = super::wire::decode("AgentClientMessage", response).and_then(
                        |mut value| {
                            let exec = value.get_mut("execClientMessage").ok_or_else(|| {
                                SdkError::Agent("Invalid cached exec reply".into())
                            })?;
                            exec["id"] = json!(id);
                            super::wire::encode("AgentClientMessage", &value)
                        },
                    );
                    match remapped {
                        Ok(value) => *response = value,
                        Err(error) => {
                            *bus.failure.lock().expect("exec replay failure") =
                                Some(error.to_string());
                            return;
                        }
                    }
                }
                dispatch
            } else {
                let started = Instant::now();
                let handled = handle_exec_server_message(&exec_ctx, &bytes);
                trace(|| {
                    format!(
                        "exec {id} {} handled in {:?} ({} replies)",
                        handled.as_ref().map_or("?", |d| d.tool_name),
                        started.elapsed(),
                        handled.as_ref().map_or(0, |d| d.responses.len())
                    )
                });
                match handled {
                    Ok(dispatch) => dispatch,
                    Err(error) => {
                        let message = error.to_string();
                        bus.send(super::proto::encode_exec_control(id, 2, Some(&message)));
                        let _ = bus.append(&super::proto::encode_exec_control(id, 1, None));
                        // A path outside the project is a tool failure the agent can recover
                        // from. Failing the whole run is what surfaced it as a stuck error.
                        if !workspace_boundary_error(&message) {
                            *bus.failure.lock().expect("exec failure") = Some(message.clone());
                        }
                        let _ = tx.send(ToolCallEvent {
                            call_id,
                            name: "tool".into(),
                            args: None,
                            result: Some(json!(message)),
                            path: None,
                            status: "error".into(),
                        });
                        return;
                    }
                }
            };
            if !exec_id.is_empty() {
                options
                    .recovery
                    .completed
                    .lock()
                    .expect("exec journal")
                    .insert(exec_id, (fingerprint, dispatch.clone()));
            }
            let mut status = "completed";
            // Sequence numbers preserve stdout/result/exit order. Pipeline the
            // messages and only wait for the close, matching the bridge's
            // single-round-trip completion path.
            for response in dispatch.responses {
                bus.send(response);
            }
            if let Err(error) = bus.append(&super::proto::encode_exec_control(id, 1, None)) {
                *bus.failure.lock().expect("exec close failure") = Some(error.to_string());
                status = "error";
            }
            if !hidden_attachment {
                let done = ToolCallEvent {
                    call_id,
                    name: dispatch.tool_name.to_string(),
                    args: None,
                    result: None,
                    path: dispatch.path_hint,
                    status: status.into(),
                };
                let _ = tx.send(done);
            }
        })
    }

    loop {
        if last_control_poll.elapsed() >= Duration::from_millis(250) {
            if config
                .options
                .store
                .get("runs", &config.options.run_id)
                .ok()
                .is_some_and(|run| run["cancelRequested"] == true)
            {
                config.cancel.store(true, Ordering::Relaxed);
            }
            for entry in config
                .options
                .store
                .list("steering")?
                .into_iter()
                .filter(|v| {
                    config.options.accepts_steering
                        && v["runId"] == config.options.run_id
                        && v["state"] == "pending"
                })
            {
                let injection = entry["id"].as_str().unwrap_or("");
                // Mark before sending: a timed-out host never resubmits the same action.
                config
                    .options
                    .store
                    .update("steering", injection, |v| v["state"] = json!("submitted"))?;
                let action = super::wire::encode(
                    "AgentClientMessage",
                    &json!({"conversationAction":{"injectContextAction":{"injectionId":injection,"expectedRunId":server_run_id,"userContext":{"userMessage":{"messageId":uuid::Uuid::new_v4().to_string(),"text":entry["text"]}}}}}),
                )?;
                append_bus.append(&action)?;
                write_stream_event(
                    writer,
                    json!({"sdkMessage":{"type":"steering","injectionId":injection,"state":"submitted","text":entry["text"]}}),
                )?;
            }
            last_control_poll = Instant::now();
        }
        if config.cancel.load(Ordering::Relaxed) {
            break;
        }
        drain_tool_events(&tool_rx, writer)?;
        while let Ok(event) = interaction_rx.try_recv() {
            write_stream_event(writer, event)?;
        }

        let append_failure = append_bus.failure.lock().expect("append failure").take();
        if let Some(error) = append_failure {
            return Err(SdkError::Transport(error));
        }
        match read_rx.recv_timeout(Duration::from_millis(100)) {
            Ok(Ok(bytes)) if bytes.is_empty() => break,
            Ok(Ok(bytes)) => buffer.extend_from_slice(&bytes),
            Ok(Err(error)) => return Err(SdkError::Transport(error.to_string())),
            Err(mpsc::RecvTimeoutError::Timeout) => continue,
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
        let (frames, consumed) = parse_grpc_frames(&buffer);
        buffer.drain(..consumed);

        for frame in frames {
            if frame.flags & 0x80 != 0 {
                if let Some(message) = grpc_trailer_error(&frame.data) {
                    stream_error = Some(message);
                }
                stream_finished = true;
                continue;
            }
            if frame.flags != 0 {
                return Err(SdkError::Transport(
                    "Unsupported compressed Cursor stream frame.".into(),
                ));
            }
            for field in parse_proto_fields(&frame.data) {
                if field.wire_type != 2 {
                    continue;
                }
                let Some(bytes) = field.bytes_value.as_deref() else {
                    continue;
                };
                trace(|| {
                    format!(
                        "server message field {} ({} bytes) nested {:?}",
                        field.field_number,
                        bytes.len(),
                        parse_proto_fields(bytes)
                            .iter()
                            .map(|field| (field.field_number, field.wire_type))
                            .collect::<Vec<_>>()
                    )
                });
                match field.field_number {
                    1 => {
                        for part in parse_proto_fields(bytes) {
                            if part.field_number == 23 {
                                if let Some(data) = part.bytes_value.as_ref() {
                                    let update =
                                        super::wire::decode("ContextInjectionStateUpdate", data)?;
                                    let injection = update["injectionId"].as_str().unwrap_or("");
                                    let state = update["state"]
                                        .as_object()
                                        .and_then(|v| v.keys().next())
                                        .map(String::as_str)
                                        .unwrap_or("rejected");
                                    // Only server acknowledgements establish delivery.
                                    if config.options.store.get("steering", injection).is_ok() {
                                        config.options.store.update(
                                            "steering",
                                            injection,
                                            |v| v["state"] = json!(state),
                                        )?;
                                    }
                                    write_stream_event(
                                        writer,
                                        json!({"sdkMessage":{"type":"steering","injectionId":injection,"state":state}}),
                                    )?;
                                }
                            }
                            if part.field_number == 14 {
                                if let Some(data) = part.bytes_value {
                                    let usage = super::wire::decode("TurnEndedUpdate", &data)?;
                                    let input = usage["inputTokens"].as_u64().unwrap_or(0);
                                    let output = usage["outputTokens"].as_u64().unwrap_or(0);
                                    let read = usage["cacheReadTokens"].as_u64().unwrap_or(0);
                                    let write = usage["cacheWriteTokens"].as_u64().unwrap_or(0);
                                    write_stream_event(
                                        writer,
                                        json!({"sdkMessage":{"type":"usage","usage":{"inputTokens":input,"outputTokens":output,"cacheReadTokens":read,"cacheWriteTokens":write,"totalTokens":input+output+read+write}}}),
                                    )?;
                                }
                            }
                        }
                        for event in parse_interaction_events(bytes) {
                            if emit_interaction_event(
                                writer,
                                &mut final_text,
                                &mut last_assistant_emit,
                                event,
                            )? {
                                turn_ended = true;
                            }
                        }
                    }
                    2 => {
                        let id = parse_proto_fields(bytes)
                            .iter()
                            .find(|field| field.field_number == 1)
                            .and_then(|field| field.varint_value)
                            .unwrap_or(0) as u32;
                        let exec_cancel = Arc::new(AtomicBool::new(false));
                        exec_jobs.cancels.insert(id, Arc::clone(&exec_cancel));
                        exec_seq += 1;
                        let call_id = format!("exec-{exec_seq}");
                        exec_jobs.threads.push(spawn_exec_job(
                            call_id,
                            bytes.to_vec(),
                            Arc::clone(&append_bus),
                            tool_tx.clone(),
                            exec_cancel,
                            interaction_tx.clone(),
                            &subagent_runner,
                        ));
                    }
                    3 => {
                        conversation_state = bytes.to_vec();
                        *config
                            .options
                            .recovery
                            .checkpoint
                            .lock()
                            .expect("recovery checkpoint") = Some(CheckpointState {
                            conversation_id: conversation_id.clone(),
                            conversation_state: conversation_state.clone(),
                            blob_store: blob_store.clone(),
                        });
                        if let Some(callback) = &config.on_checkpoint {
                            let state = CheckpointState {
                                conversation_id: conversation_id.clone(),
                                conversation_state: conversation_state.clone(),
                                blob_store: blob_store.clone(),
                            };
                            callback(state)?;
                        }
                    }
                    4 => {
                        let kv = parse_kv_server_message(bytes);
                        match kv.msg_type {
                            KvMsgType::GetBlob => {
                                let result = kv
                                    .blob_id
                                    .as_ref()
                                    .and_then(|id| blob_store.get(id))
                                    .map(|data| super::proto::encode_message_field(1, data))
                                    .unwrap_or_default();
                                // Acknowledgements are pipelined: the server
                                // sends the next blob only after this one is
                                // acked, and waiting here would also hold up
                                // every other inbound message.
                                append_bus
                                    .send(encode_agent_kv_client_message(kv.id, true, &result));
                            }
                            KvMsgType::SetBlob => {
                                if let (Some(blob_id), Some(blob_data)) =
                                    (&kv.blob_id, &kv.blob_data)
                                {
                                    if let Some(content) = extract_assistant_content(blob_data) {
                                        final_text = content.clone();
                                        write_stream_event(
                                            writer,
                                            json!({ "sdkMessage": sdk_assistant(&content) }),
                                        )?;
                                    }
                                    blob_store.insert(blob_id.clone(), blob_data.clone());
                                    if let Some(state) = config
                                        .options
                                        .recovery
                                        .checkpoint
                                        .lock()
                                        .expect("recovery checkpoint")
                                        .as_mut()
                                    {
                                        state.blob_store = blob_store.clone();
                                    }
                                }
                                append_bus.send(encode_agent_kv_client_message(kv.id, false, &[]));
                            }
                            KvMsgType::Unknown => {}
                        }
                    }
                    5 => {
                        if let Some(abort) = first_bytes_field(bytes, 1) {
                            let id = parse_proto_fields(&abort)
                                .iter()
                                .find(|field| field.field_number == 1)
                                .and_then(|field| field.varint_value)
                                .unwrap_or(0) as u32;
                            if let Some(cancel) = exec_jobs.cancels.get(&id) {
                                cancel.store(true, Ordering::Relaxed);
                            }
                        }
                    }
                    7 => {
                        let query = super::wire::decode("InteractionQuery", bytes)?;
                        let always_ask = query.get("askQuestionInteractionQuery").is_some();
                        let decision = if !allow_web && query.get("webFetchRequestQuery").is_some()
                        {
                            json!({"approved":false,"reason":"Web fetch is disabled for this run"})
                        } else if policy == InteractionPolicy::Ask
                            || (always_ask && policy != InteractionPolicy::AutoDeny)
                        {
                            config.options.approvals.request(
                                &config.options.run_id,
                                "interaction",
                                query.clone(),
                                &config.cancel,
                                &mut |event| write_stream_event(writer, event),
                            )?
                        } else {
                            json!({"approved":policy==InteractionPolicy::AutoApprove && (allow_web || query.get("webFetchRequestQuery").is_none())})
                        };
                        let response = super::approval::response_for(&query, &decision)?;
                        append_bus.send(super::proto::encode_message_field(
                            6,
                            &super::wire::encode("InteractionResponse", &response)?,
                        ));
                    }
                    _ => {}
                }
            }
        }
        if turn_ended || stream_finished || stream_error.is_some() {
            break;
        }
    }

    if !buffer.is_empty() {
        return Err(SdkError::Transport("Cursor stream ended mid-frame.".into()));
    }
    let cancelled = config.cancel.load(Ordering::Relaxed);
    if !cancelled && stream_error.is_none() && !turn_ended {
        return Err(SdkError::Transport(
            "Cursor stream ended before the turn completed.".into(),
        ));
    }
    let phase = Instant::now();
    save_checkpoint(config, &conversation_id, &conversation_state, &blob_store)?;
    finish_exec_threads(&mut exec_jobs.threads);
    drain_tool_events(&tool_rx, writer)?;
    trace(|| format!("turn end: checkpoint saved in {:?}", phase.elapsed()));
    if let Some(error) = append_bus.failure.lock().expect("append failure").take() {
        if !cancelled {
            return Err(SdkError::Transport(error));
        }
    }

    if let Some(message) = stream_error {
        return Err(SdkError::Transport(message));
    }

    let result = json!({
        "result": {
            "status": if cancelled { "CANCELLED" } else { "FINISHED" },
            "result": {
                "status": if cancelled { "cancelled" } else { "finished" },
                "result": final_text
            }
        }
    });
    write_stream_event(writer, result)?;
    write_frame(writer, true, b"{}")?;
    // The server has already ended the turn. Acknowledgements for the last
    // blobs finish on their workers (each holds the bus alive); neither the
    // host nor the next turn needs to wait for them.
    trace(|| {
        format!(
            "turn end: {} appends still in flight",
            *append_bus.in_flight.lock().expect("append slots")
        )
    });
    Ok(())
}

fn finish_exec_threads(threads: &mut Vec<thread::JoinHandle<()>>) {
    for handle in threads.drain(..) {
        let _ = handle.join();
    }
}

fn drain_tool_events(
    rx: &mpsc::Receiver<ToolCallEvent>,
    writer: &mut Box<dyn Write + Send>,
) -> Result<(), SdkError> {
    while let Ok(event) = rx.try_recv() {
        write_stream_event(writer, json!({ "sdkMessage": sdk_tool_call(&event) }))?;
    }
    Ok(())
}

fn save_checkpoint(
    config: &RunConfig<'_>,
    conversation_id: &str,
    conversation_state: &[u8],
    blob_store: &HashMap<Vec<u8>, Vec<u8>>,
) -> Result<(), SdkError> {
    if let Some(callback) = &config.on_checkpoint {
        callback(CheckpointState {
            conversation_id: conversation_id.to_string(),
            conversation_state: conversation_state.to_vec(),
            blob_store: blob_store.clone(),
        })?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::super::proto::*;
    use super::*;

    #[test]
    fn gateway_blips_match_ureq_status_code_and_http_status() {
        let bidi = "https://api2.cursor.sh/aiserver.v1.BidiService/BidiAppend";
        for code in [502, 503, 504] {
            assert!(retryable_transport(&format!("{bidi}: status code {code}")));
            assert!(retryable_transport(&format!("HTTP {code}")));
        }
        assert!(!retryable_transport(&format!("{bidi}: status code 401")));
        assert!(!retryable_transport(&format!("{bidi}: status code 403")));
        assert!(!retryable_transport("HTTP 401"));
        assert!(!retryable_transport("HTTP 403"));
        assert!(retryable_transport("Connection interrupted"));
    }

    #[test]
    fn heartbeat_shutdown_wakes_waiters_and_latches_early_completion() {
        let stop = Arc::new(StopSignal::default());
        let (tx, rx) = mpsc::channel();
        let worker_stop = Arc::clone(&stop);
        let worker = thread::spawn(move || {
            tx.send(worker_stop.wait(Duration::from_secs(30))).unwrap();
        });
        stop.stop();
        assert!(rx.recv_timeout(Duration::from_secs(1)).unwrap());
        worker.join().unwrap();
        assert!(stop.wait(Duration::from_secs(30)));
        assert!(!StopSignal::default().wait(Duration::from_millis(1)));
    }

    fn http_request(socket: &mut std::net::TcpStream) -> Vec<u8> {
        use std::io::{BufRead, BufReader};
        let mut reader = BufReader::new(socket);
        let mut length = 0usize;
        loop {
            let mut line = String::new();
            assert!(
                reader.read_line(&mut line).unwrap() > 0,
                "request ended before its headers"
            );
            if line == "\r\n" {
                break;
            }
            if let Some(value) = line.to_lowercase().strip_prefix("content-length:") {
                length = value.trim().parse().unwrap();
            }
        }
        let mut body = vec![0; length];
        reader.read_exact(&mut body).unwrap();
        body
    }
    fn mock_bus(base: String) -> Arc<AppendBus> {
        Arc::new(AppendBus::new(
            base,
            ureq::AgentBuilder::new()
                .timeout(Duration::from_secs(2))
                .build(),
            Vec::new(),
            "test-channel".into(),
        ))
    }

    #[test]
    fn queued_appends_overlap_and_keep_their_sequence_numbers() {
        // A server that holds every append for a while. Serialized appends
        // would need count * delay; pipelined ones finish in about one delay.
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        const COUNT: usize = 8;
        const DELAY: Duration = Duration::from_millis(300);
        let (seq_tx, seq_rx) = mpsc::channel::<u64>();
        thread::spawn(move || {
            for _ in 0..COUNT {
                let (mut socket, _) = listener.accept().unwrap();
                let seq_tx = seq_tx.clone();
                thread::spawn(move || {
                    let body = http_request(&mut socket);
                    let (frames, _) = parse_grpc_frames(&body);
                    let seqno = parse_proto_fields(&frames[0].data)
                        .into_iter()
                        .find(|f| f.field_number == 3)
                        .and_then(|f| f.varint_value)
                        .unwrap_or(0);
                    seq_tx.send(seqno).unwrap();
                    thread::sleep(DELAY);
                    let ack = grpc_web_envelope(b"grpc-status: 0\r\n", 0x80);
                    write!(
                        socket,
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        ack.len()
                    )
                    .unwrap();
                    socket.write_all(&ack).unwrap();
                });
            }
        });
        let bus = mock_bus(base);
        let started = Instant::now();
        for index in 0..COUNT - 1 {
            bus.send(format!("message {index}").into_bytes());
        }
        // The blocking variant shares the pipeline instead of waiting its turn.
        bus.append(b"last").unwrap();
        assert!(bus.drain(Duration::from_secs(5)));
        let elapsed = started.elapsed();
        assert!(
            elapsed < DELAY * 3,
            "appends were serialized: {elapsed:?} for {COUNT} x {DELAY:?}"
        );
        let mut seen: Vec<u64> = seq_rx.try_iter().collect();
        seen.sort_unstable();
        assert_eq!(seen, (0..COUNT as u64).collect::<Vec<_>>());
        assert!(bus.failure.lock().unwrap().is_none());
        assert_eq!(*bus.in_flight.lock().unwrap(), 0);
    }

    #[test]
    fn turns_reuse_the_connection_and_reconnect_after_the_server_closes_it() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let (closed_tx, closed_rx) = mpsc::channel();
        let server = thread::spawn(move || {
            let mut bodies = Vec::new();
            // Two independent task channels must arrive on this single socket.
            let (mut socket, _) = listener.accept().unwrap();
            socket
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            let ack = grpc_web_envelope(b"grpc-status: 0\r\n", 0x80);
            for _ in 0..2 {
                bodies.push(http_request(&mut socket));
                write!(
                    socket,
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n",
                    ack.len()
                )
                .unwrap();
                socket.write_all(&ack).unwrap();
            }
            // Simulate an idle connection lost between tasks, without announcing
            // Connection: close. The next task must replace the stale socket.
            drop(socket);
            closed_tx.send(()).unwrap();
            let (mut socket, _) = listener.accept().unwrap();
            socket
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            bodies.push(http_request(&mut socket));
            write!(
                socket,
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                ack.len()
            )
            .unwrap();
            socket.write_all(&ack).unwrap();
            bodies
        });
        let transport = Transport::default();
        for turn in 0..3 {
            if turn == 2 {
                closed_rx.recv_timeout(Duration::from_secs(3)).unwrap();
            }
            let bus = AppendBus::new(
                base.clone(),
                transport.http.clone(),
                Vec::new(),
                format!("task-{turn}"),
            );
            bus.append(b"prompt").unwrap();
            // Drop the task's client clone; the transport must retain its pool.
        }
        let bodies = server.join().unwrap();
        for (turn, body) in bodies.iter().enumerate() {
            let expected = grpc_web_envelope(
                &encode_bidi_append_request(&hex::encode(b"prompt"), &format!("task-{turn}"), 0),
                0,
            );
            assert_eq!(*body, expected, "each task needs an independent channel");
        }
    }

    #[test]
    fn connection_activity_is_emitted_only_initially_and_after_a_disconnect() {
        let transport = Transport::default();
        assert!(transport.connected_event(false, false).is_some());
        assert!(transport.connected_event(false, false).is_none());
        assert!(transport.connected_event(false, false).is_none());
        transport.connected.store(false, Ordering::Relaxed);
        // A failed attempt can reconnect before a checkpoint exists.
        let event = transport.connected_event(false, true).unwrap();
        assert_eq!(event["sdkMessage"]["state"], "connected");
        assert_eq!(event["sdkMessage"]["resumed"], false);
        assert!(transport.connected_event(false, false).is_none());
        // Another concurrent turn may have already restored the shared state;
        // this turn must still complete its own reconnecting activity.
        assert!(transport.connected_event(true, true).is_some());
    }

    #[test]
    fn append_retries_identical_bytes_and_sequence_after_a_lost_ack() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let server = thread::spawn(move || {
            let mut bodies = Vec::new();
            for phase in 0..3 {
                let (mut socket, _) = listener.accept().unwrap();
                bodies.push(http_request(&mut socket));
                if phase == 0 {
                    continue;
                }
                let ack = grpc_web_envelope(b"grpc-status: 0\r\n", 0x80);
                write!(
                    socket,
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    ack.len()
                )
                .unwrap();
                socket.write_all(&ack).unwrap();
            }
            bodies
        });
        let bus = mock_bus(base);
        bus.append(b"first").unwrap();
        bus.append(b"second").unwrap();
        let bodies = server.join().unwrap();
        assert_eq!(bodies[0], bodies[1]);
        let (frames, _) = parse_grpc_frames(&bodies[2]);
        assert!(parse_proto_fields(&frames[0].data)
            .iter()
            .any(|f| f.field_number == 3 && f.varint_value == Some(1)));
    }
    #[test]
    fn poll_reconnect_deduplicates_replayed_messages_and_preserves_the_channel() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let server = thread::spawn(move || {
            let mut requests = Vec::new();
            for phase in 0..2 {
                let (mut socket, _) = listener.accept().unwrap();
                requests.push(http_request(&mut socket));
                let mut body = Vec::new();
                for (seq, payload, eof) in if phase == 0 {
                    vec![(0, b"a".as_slice(), false), (1, b"b".as_slice(), false)]
                } else {
                    vec![(1, b"b".as_slice(), false), (2, b"c".as_slice(), true)]
                } {
                    let poll = concat_fields(&[
                        encode_uint32_field(1, seq),
                        encode_string_field(2, &hex::encode(payload)),
                        encode_uint32_field(3, u32::from(eof)),
                    ]);
                    body.extend(grpc_web_envelope(&poll, 0));
                }
                write!(
                    socket,
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len() + if phase == 0 { 5 } else { 0 }
                )
                .unwrap();
                socket.write_all(&body).unwrap();
            }
            requests
        });
        let rx = reconnecting_reader(
            mock_bus(base),
            Arc::new(AtomicBool::new(false)),
            Arc::new(RecoveryState::default()),
        );
        let mut payloads = Vec::new();
        while let Ok(chunk) = rx.recv_timeout(Duration::from_secs(4)) {
            let (frames, _) = parse_grpc_frames(&chunk.unwrap());
            for frame in frames {
                if frame.flags == 0 {
                    payloads.push(frame.data);
                }
            }
        }
        assert_eq!(payloads, vec![b"a".to_vec(), b"b".to_vec(), b"c".to_vec()]);
        let requests = server.join().unwrap();
        let (frames, _) = parse_grpc_frames(&requests[0]);
        assert!(parse_proto_fields(&frames[0].data)
            .iter()
            .any(|f| f.field_number == 2 && f.varint_value == Some(1)));
        let (frames, _) = parse_grpc_frames(&requests[1]);
        assert!(!parse_proto_fields(&frames[0].data)
            .iter()
            .any(|f| f.field_number == 2 && f.varint_value == Some(1)));
    }
    #[test]
    fn uses_sdk_identity_without_a_synthetic_machine_checksum() {
        let headers = build_headers("token", "request");
        assert_eq!(
            headers
                .iter()
                .find(|(key, _)| *key == "x-cursor-client-type")
                .unwrap()
                .1,
            "sdk"
        );
        assert!(!headers.iter().any(|(key, _)| *key == "x-cursor-checksum"));
    }

    #[test]
    fn decodes_cursor_error_details_instead_of_hiding_the_server_reason() {
        use base64::Engine;
        let custom = concat_fields(&[
            encode_string_field(1, "Too many computers."),
            encode_string_field(2, "Try again later."),
        ]);
        let cursor = encode_message_field(2, &custom);
        let any = concat_fields(&[
            encode_string_field(1, "type.googleapis.com/aiserver.v1.ErrorDetails"),
            encode_message_field(2, &cursor),
        ]);
        let status = encode_message_field(3, &any);
        let trailer = format!(
            "grpc-status: 8\r\ngrpc-message: Error\r\ngrpc-status-details-bin: {}",
            base64::engine::general_purpose::STANDARD.encode(status)
        );
        assert_eq!(
            grpc_trailer_error(trailer.as_bytes()).unwrap(),
            "Cursor: Too many computers. Try again later."
        );
        assert!(grpc_trailer_error(b"grpc-status: 0\r\n").is_none());
        assert!(grpc_trailer_error(b"grpc-status: 8\r\ngrpc-message: Error")
            .unwrap()
            .contains("resource exhausted"));
        assert!(
            grpc_trailer_error(b"Grpc-Status: 3\r\ngrpc-message: bad%20model")
                .unwrap()
                .contains("bad model")
        );
    }
}
