use std::fs;
use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub type SetupProgress = Arc<dyn Fn(&str, u64, Option<u64>) + Send + Sync>;

use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const BRIDGE_VERSION: &str = "1.0.37";
const READY_PREFIX: &str = "cursor-sdk-bridge ready ";

pub struct SdkBridge {
    pub base_url: String,
    token: String,
    http: ureq::Agent,
    stream_http: ureq::Agent,
    child: Mutex<Child>,
}

impl SdkBridge {
    pub fn launch(workspace: &Path, api_key: &str, on_setup: Option<SetupProgress>) -> Result<Self, String> {
        let binary = ensure_binary(on_setup.as_ref())?;
        let mut child = Command::new(&binary)
            .arg("--workspace")
            .arg(workspace)
            .env("CURSOR_API_KEY", api_key)
            .env("CURSOR_SDK_CLIENT_LANGUAGE", "rust")
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|error| format!("Could not start cursor-sdk-bridge: {error}"))?;

        let stderr = child
            .stderr
            .take()
            .ok_or_else(|| "cursor-sdk-bridge did not provide stderr.".to_string())?;
        let discovery = wait_for_ready(&mut child, stderr)?;
        if discovery.schema_version != 1 {
            let _ = child.kill();
            return Err(format!(
                "Unsupported cursor-sdk-bridge discovery schema {}.",
                discovery.schema_version
            ));
        }
        if discovery.transport != "tcp" || discovery.protocol != "connect" {
            let _ = child.kill();
            return Err("cursor-sdk-bridge did not speak the Connect protocol.".into());
        }

        let token = fs::read_to_string(&discovery.auth_token_file)
            .map_err(|error| format!("Could not read the bridge auth token: {error}"))?
            .trim()
            .to_string();
        if token.is_empty() {
            let _ = child.kill();
            return Err("cursor-sdk-bridge auth token was empty.".into());
        }

        // A zero timeout means "fail immediately" in ureq, so short calls get
        // a real limit and the long run stream gets no read deadline.
        let http = ureq::AgentBuilder::new()
            .timeout(Duration::from_secs(60))
            .build();
        let stream_http = ureq::AgentBuilder::new().build();
        let bridge = Self {
            base_url: discovery.url,
            token,
            http,
            stream_http,
            child: Mutex::new(child),
        };
        let pong = bridge.post_json("SdkBridgeControlService", "Ping", json!({}))?;
        if pong.get("message").and_then(Value::as_str) != Some("pong") {
            return Err("cursor-sdk-bridge did not answer ping.".into());
        }
        Ok(bridge)
    }

    pub fn post_json(&self, service: &str, method: &str, body: Value) -> Result<Value, String> {
        let url = format!("{}/sdk.v1.{service}/{method}", self.base_url);
        let response = self
            .http
            .post(&url)
            .set("Authorization", &format!("Bearer {}", self.token))
            .set("Content-Type", "application/json")
            .send_json(body);
        read_unary(response)
    }

    pub fn open_stream(&self, service: &str, method: &str, body: Value) -> Result<Box<dyn Read + Send>, String> {
        let payload = serde_json::to_vec(&body).map_err(|error| error.to_string())?;
        let framed = frame_message(&payload);
        let url = format!("{}/sdk.v1.{service}/{method}", self.base_url);
        let response = self
            .stream_http
            .post(&url)
            .set("Authorization", &format!("Bearer {}", self.token))
            .set("Content-Type", "application/connect+json")
            .send_bytes(&framed);
        match response {
            Ok(response) => Ok(Box::new(response.into_reader())),
            Err(ureq::Error::Status(_, response)) => Err(connect_error_message(&response.into_string().unwrap_or_default())),
            Err(error) => Err(format!("cursor-sdk-bridge request failed: {error}")),
        }
    }

    pub fn shutdown(&self) {
        let _ = self.post_json("SdkBridgeControlService", "Shutdown", json!({ "graceSeconds": 0 }));
        if let Ok(mut child) = self.child.lock() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }

    /// CancelRun and CloseAgent leave local runs going (bridge 1.0.37), so a
    /// real stop has to end the bridge. Agent shells start their own process
    /// groups, so the whole descendant tree is signalled, not just the group.
    pub fn kill_tree(&self) {
        let Ok(mut child) = self.child.lock() else { return };
        let root = child.id();
        let tree = descendant_pids(root);
        signal_pids(&tree, "-TERM");
        let _ = child.kill();
        std::thread::sleep(Duration::from_millis(300));
        signal_pids(&descendant_pids(root).into_iter().chain(tree).collect::<Vec<_>>(), "-KILL");
        let _ = child.wait();
    }
}

fn descendant_pids(root: u32) -> Vec<u32> {
    let Ok(output) = Command::new("ps").args(["-A", "-o", "pid=,ppid="]).output() else {
        return Vec::new();
    };
    let mut children: std::collections::HashMap<u32, Vec<u32>> = std::collections::HashMap::new();
    for line in String::from_utf8_lossy(&output.stdout).lines() {
        let mut parts = line.split_whitespace();
        if let (Some(Ok(pid)), Some(Ok(ppid))) = (parts.next().map(str::parse), parts.next().map(str::parse)) {
            children.entry(ppid).or_default().push(pid);
        }
    }
    let mut found = Vec::new();
    let mut stack = vec![root];
    while let Some(pid) = stack.pop() {
        for child in children.get(&pid).cloned().unwrap_or_default() {
            found.push(child);
            stack.push(child);
        }
    }
    found
}

fn signal_pids(pids: &[u32], signal: &str) {
    if pids.is_empty() {
        return;
    }
    let _ = Command::new("kill")
        .arg(signal)
        .args(pids.iter().map(u32::to_string))
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

impl Drop for SdkBridge {
    fn drop(&mut self) {
        self.shutdown();
    }
}

struct Discovery {
    schema_version: i64,
    transport: String,
    protocol: String,
    url: String,
    auth_token_file: String,
}

fn wait_for_ready(child: &mut Child, stderr: impl Read + Send + 'static) -> Result<Discovery, String> {
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let reader = BufReader::new(stderr);
        for line in reader.lines() {
            let Ok(line) = line else { break };
            if let Some(json) = line.strip_prefix(READY_PREFIX) {
                let _ = tx.send(Ok(json.to_string()));
                continue;
            }
            if !line.trim().is_empty() {
                eprintln!("[cursor-sdk-bridge] {line}");
            }
        }
        let _ = tx.send(Err("cursor-sdk-bridge exited before it was ready.".to_string()));
    });

    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        if let Some(status) = child.try_wait().map_err(|error| error.to_string())? {
            return Err(format!("cursor-sdk-bridge exited during startup (status {status})."));
        }
        match rx.recv_timeout(Duration::from_millis(200)) {
            Ok(Ok(json)) => return parse_discovery(&json),
            Ok(Err(error)) => return Err(error),
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) if Instant::now() < deadline => continue,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                let _ = child.kill();
                return Err("cursor-sdk-bridge took too long to start.".into());
            }
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => {
                return Err("cursor-sdk-bridge closed its startup log.".into());
            }
        }
    }
}

fn parse_discovery(json: &str) -> Result<Discovery, String> {
    let value: Value = serde_json::from_str(json).map_err(|error| format!("Bad bridge ready line: {error}"))?;
    let schema_version = value.get("schemaVersion").and_then(Value::as_i64).unwrap_or(0);
    let transport = value.get("transport").and_then(Value::as_str).unwrap_or("").to_string();
    let protocol = value.get("protocol").and_then(Value::as_str).unwrap_or("").to_string();
    let url = value.get("url").and_then(Value::as_str).unwrap_or("").to_string();
    let auth_token_file = value
        .get("authTokenFile")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string();
    if url.is_empty() || auth_token_file.is_empty() {
        return Err("cursor-sdk-bridge ready line was missing the endpoint.".into());
    }
    Ok(Discovery {
        schema_version,
        transport,
        protocol,
        url,
        auth_token_file,
    })
}

fn read_unary(response: Result<ureq::Response, ureq::Error>) -> Result<Value, String> {
    match response {
        Ok(response) => response
            .into_json()
            .map_err(|error| format!("Could not read the bridge response: {error}")),
        Err(ureq::Error::Status(_, response)) => Err(connect_error_message(&response.into_string().unwrap_or_default())),
        Err(error) => Err(format!("cursor-sdk-bridge request failed: {error}")),
    }
}

fn connect_error_message(body: &str) -> String {
    let Ok(value) = serde_json::from_str::<Value>(body) else {
        return if body.trim().is_empty() {
            "cursor-sdk-bridge request failed.".into()
        } else {
            body.trim().to_string()
        };
    };
    value
        .get("message")
        .and_then(Value::as_str)
        .filter(|message| !message.is_empty())
        .unwrap_or("cursor-sdk-bridge request failed.")
        .to_string()
}

pub fn frame_message(payload: &[u8]) -> Vec<u8> {
    let mut framed = Vec::with_capacity(5 + payload.len());
    framed.push(0);
    framed.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    framed.extend_from_slice(payload);
    framed
}

pub struct StreamFrame {
    pub end: bool,
    pub payload: Vec<u8>,
}

pub fn read_frame(reader: &mut dyn Read) -> std::io::Result<Option<StreamFrame>> {
    let mut header = [0u8; 5];
    let mut filled = 0;
    while filled < header.len() {
        match reader.read(&mut header[filled..]) {
            Ok(0) if filled == 0 => return Ok(None),
            Ok(0) => {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "stream ended mid-frame",
                ))
            }
            Ok(count) => filled += count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        }
    }
    let flags = header[0];
    let length = u32::from_be_bytes([header[1], header[2], header[3], header[4]]) as usize;
    let mut payload = vec![0u8; length];
    if length > 0 {
        reader.read_exact(&mut payload)?;
    }
    Ok(Some(StreamFrame {
        end: flags & 0x02 != 0,
        payload,
    }))
}

fn ensure_binary(on_setup: Option<&SetupProgress>) -> Result<PathBuf, String> {
    if let Some(override_path) = std::env::var_os("CURSOR_SDK_BRIDGE_BIN") {
        let path = PathBuf::from(override_path);
        if path.is_file() {
            return Ok(path);
        }
        return Err(format!(
            "CURSOR_SDK_BRIDGE_BIN does not point at cursor-sdk-bridge: {}",
            path.display()
        ));
    }

    let destination = support_dir()?
        .join("cursor-sdk-bridge")
        .join(BRIDGE_VERSION)
        .join("bin")
        .join(binary_name());
    if destination.is_file() {
        return Ok(destination);
    }

    let (archive_name, sha256) = platform_archive()?;
    let url = format!(
        "https://github.com/cursor/sdk-bridge/releases/download/v{BRIDGE_VERSION}/{archive_name}"
    );
    if let Some(progress) = on_setup {
        progress("downloading", 0, None);
    }
    let bytes = download(&url, on_setup)?;
    let actual = hex::encode(Sha256::digest(&bytes));
    if actual != sha256 {
        return Err("Downloaded cursor-sdk-bridge archive failed its checksum.".into());
    }

    if let Some(progress) = on_setup {
        progress("unpacking", 0, None);
    }
    let parent = destination
        .parent()
        .ok_or_else(|| "Could not prepare the bridge folder.".to_string())?;
    fs::create_dir_all(parent).map_err(|error| error.to_string())?;
    let decoder = flate2::read::GzDecoder::new(bytes.as_slice());
    let mut archive = tar::Archive::new(decoder);
    let root = destination
        .parent()
        .and_then(|path| path.parent())
        .ok_or_else(|| "Could not prepare the bridge folder.".to_string())?;
    archive.unpack(root).map_err(|error| format!("Could not unpack cursor-sdk-bridge: {error}"))?;
    make_executable(&destination)?;
    if !destination.is_file() {
        return Err("cursor-sdk-bridge unpacked without its executable.".into());
    }
    Ok(destination)
}

fn download(url: &str, on_setup: Option<&SetupProgress>) -> Result<Vec<u8>, String> {
    let agent = ureq::AgentBuilder::new()
        .timeout(Duration::from_secs(300))
        .build();
    let response = agent
        .get(url)
        .call()
        .map_err(|error| format!("Could not download cursor-sdk-bridge: {error}"))?;
    let total = response
        .header("Content-Length")
        .and_then(|value| value.parse::<u64>().ok());
    if let Some(progress) = on_setup {
        progress("downloading", 0, total);
    }
    let mut reader = response.into_reader();
    let mut bytes = Vec::new();
    let mut chunk = [0u8; 64 * 1024];
    let mut last_report = Instant::now();
    let mut last_percent = u64::MAX;
    loop {
        let read = reader
            .read(&mut chunk)
            .map_err(|error| format!("Could not download cursor-sdk-bridge: {error}"))?;
        if read == 0 {
            break;
        }
        bytes.extend_from_slice(&chunk[..read]);
        if let Some(progress) = on_setup {
            let received = bytes.len() as u64;
            let percent = total.filter(|t| *t > 0).map(|t| received.saturating_mul(100) / t);
            let should_report = last_report.elapsed() >= Duration::from_millis(250)
                || percent != Some(last_percent)
                || total.is_none() && last_report.elapsed() >= Duration::from_millis(500);
            if should_report {
                progress("downloading", received, total);
                last_report = Instant::now();
                if let Some(p) = percent {
                    last_percent = p;
                }
            }
        }
    }
    if let Some(progress) = on_setup {
        progress("downloading", bytes.len() as u64, total.or(Some(bytes.len() as u64)));
    }
    Ok(bytes)
}

fn platform_archive() -> Result<(&'static str, &'static str), String> {
    match (std::env::consts::OS, std::env::consts::ARCH) {
        ("macos", "aarch64") => Ok((
            "cursor-sdk-bridge-standalone-darwin-arm64.tar.gz",
            "2d0f69ba7086d32bce1173740a6b89ec5d5cbe377f3a4072a119a4e94bfcb71e",
        )),
        ("macos", "x86_64") => Ok((
            "cursor-sdk-bridge-standalone-darwin-x64.tar.gz",
            "731e2b521eb80316aba37e1d057f4daefebbcbd8ffb173dcb54409210be749ca",
        )),
        ("linux", "x86_64") => Ok((
            "cursor-sdk-bridge-standalone-linux-x64.tar.gz",
            "6076187d12b9e37dc68ad9736bb08424a78cde5acb3c2cd1fa706fa43a20ed5a",
        )),
        ("linux", "aarch64") => Ok((
            "cursor-sdk-bridge-standalone-linux-arm64.tar.gz",
            "d12acaa7fc56c4007802c52b7ad1f7b68904faddd147c716647a3cd620dd841d",
        )),
        ("windows", "x86_64") => Ok((
            "cursor-sdk-bridge-standalone-win32-x64.tar.gz",
            "c86cbd7a192b7538629efd36c96eaf3d11637d4618e12ebb3c3cd83d3fb80937",
        )),
        (os, arch) => Err(format!("cursor-sdk-bridge has no build for {os} {arch}.")),
    }
}

fn binary_name() -> &'static str {
    if std::env::consts::OS == "windows" {
        "cursor-sdk-bridge.exe"
    } else {
        "cursor-sdk-bridge"
    }
}

fn make_executable(path: &Path) -> Result<(), String> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut permissions = fs::metadata(path).map_err(|error| error.to_string())?.permissions();
        permissions.set_mode(0o755);
        fs::set_permissions(path, permissions).map_err(|error| error.to_string())?;
    }
    let _ = path;
    Ok(())
}

fn support_dir() -> Result<PathBuf, String> {
    let home = std::env::var_os("HOME").ok_or_else(|| "HOME is not set.".to_string())?;
    Ok(PathBuf::from(home)
        .join("Library/Application Support/com.webuildfy.macos"))
}
