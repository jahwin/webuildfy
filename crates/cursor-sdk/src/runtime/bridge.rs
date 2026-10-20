//! Adapter for the unmodified, pinned Cursor sdk.v1 standalone bridge.
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{mpsc, Mutex};
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use super::SetupProgress;
use crate::{connect::frame_message, error::SdkError};

pub const BRIDGE_VERSION: &str = "1.0.39";
const READY: &str = "cursor-sdk-bridge ready ";

pub struct Bridge {
    endpoint: String,
    token: String,
    http: ureq::Agent,
    child: Mutex<Option<Child>>,
}

impl Bridge {
    pub fn launch(
        workspace: &Path,
        api_key: &str,
        progress: Option<&SetupProgress>,
    ) -> Result<Self, SdkError> {
        let binary = locate(progress)?;
        Self::launch_binary(
            &binary,
            workspace,
            api_key,
            progress,
            Duration::from_secs(30),
        )
    }

    fn launch_binary(
        binary: &Path,
        workspace: &Path,
        api_key: &str,
        progress: Option<&SetupProgress>,
        startup_timeout: Duration,
    ) -> Result<Self, SdkError> {
        report(progress, "starting", 0, None);
        #[cfg(not(unix))]
        let mut command = Command::new(&binary);
        // The wrapper watches the parent's stdin pipe, including on crashes. The
        // whole process group (bridge and tools) is terminated when it closes.
        #[cfg(unix)]
        let mut command = {
            use std::os::unix::process::CommandExt;
            let mut command = Command::new("/bin/sh");
            command.args(["-c", r#"
trap '' TERM INT
parent=$$
exec 3<&0
(trap - TERM INT; "$@" </dev/null 3<&-) &
bridge=$!
(cat <&3 >/dev/null; /bin/kill -TERM -- "-$parent" 2>/dev/null; sleep 5; /bin/kill -KILL -- "-$parent" 2>/dev/null) &
watcher=$!
wait "$bridge"
status=$?
/bin/kill -TERM "$watcher" 2>/dev/null
/bin/kill -KILL -- "-$parent" 2>/dev/null
exit "$status"
"#, "cursor-bridge-supervisor"]);
            command.arg(&binary);
            command.process_group(0);
            command
        };
        let child = command
            .args(["--workspace"])
            .arg(workspace)
            .env("CURSOR_API_KEY", api_key)
            .env("CURSOR_SDK_CLIENT_LANGUAGE", "rust")
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()?;
        let mut bridge = Self {
            endpoint: String::new(),
            token: String::new(),
            http: ureq::AgentBuilder::new()
                .timeout_connect(Duration::from_secs(10))
                .timeout_read(Duration::from_secs(90))
                .timeout_write(Duration::from_secs(30))
                .build(),
            child: Mutex::new(Some(child)),
        };
        let stderr = bridge
            .child
            .get_mut()
            .unwrap()
            .as_mut()
            .unwrap()
            .stderr
            .take()
            .unwrap();
        let (tx, rx) = mpsc::sync_channel(1);
        let secret = api_key.to_owned();
        std::thread::spawn(move || {
            let mut diagnostics = String::new();
            let mut announced = false;
            for line in BufReader::new(stderr).lines() {
                let Ok(line) = line else { break };
                if let Some(payload) = line.strip_prefix(READY) {
                    if !announced {
                        let _ = tx.send(
                            serde_json::from_str::<Value>(payload)
                                .map_err(|_| "Invalid bridge discovery JSON".to_string()),
                        );
                        announced = true;
                    }
                } else if !announced {
                    // Never forward discovery/token lines. Bound startup diagnostics.
                    let safe = if secret.is_empty() {
                        line
                    } else {
                        line.replace(&secret, "[redacted]")
                    };
                    if diagnostics.len() < 8192 {
                        diagnostics.push_str(&safe);
                        diagnostics.push('\n');
                    }
                }
                // Keep draining stderr after discovery to prevent a full pipe.
            }
            if !announced {
                let _ = tx.send(Err(format!(
                    "Cursor bridge exited before becoming ready: {diagnostics}"
                )));
            }
        });
        let ready = rx
            .recv_timeout(startup_timeout)
            .map_err(|_| {
                SdkError::Transport(format!(
                    "Cursor bridge startup timed out after {} seconds.",
                    startup_timeout.as_secs_f64()
                ))
            })?
            .map_err(SdkError::Transport)?;
        let (endpoint, token) = discovery(&ready)?;
        bridge.endpoint = endpoint;
        bridge.token = token;
        bridge.post("SdkBridgeControlService", "Ping", json!({}))?;
        let version = bridge.post("SdkBridgeControlService", "GetVersion", json!({}))?;
        if version["protocolVersion"] != "sdk.v1" {
            return Err(SdkError::Configuration(
                "Cursor bridge does not support sdk.v1.".into(),
            ));
        }
        report(progress, "ready", 0, None);
        Ok(bridge)
    }

    fn request(&self, service: &str, method: &str) -> ureq::Request {
        self.http
            .post(&format!("{}/sdk.v1.{service}/{method}", self.endpoint))
            .set("Authorization", &format!("Bearer {}", self.token))
            .set("Connect-Protocol-Version", "1")
    }

    pub fn post(&self, service: &str, method: &str, body: Value) -> Result<Value, SdkError> {
        if matches!(
            method,
            "SteerRun" | "RespondInteraction" | "ListInteractions"
        ) {
            return Err(SdkError::Configuration(format!("The official Cursor bridge does not support {method}. Select Rust SDK in Settings for this feature.")));
        }
        let body = wire_body(method, body)?;
        let request = self
            .request(service, method)
            .set("Content-Type", "application/json");
        let request = if method == "Shutdown" {
            request.timeout(Duration::from_secs(2))
        } else {
            request
        };
        let response = request.send_json(body).map_err(rpc_error)?;
        response.into_json().map_err(SdkError::Io)
    }

    pub fn stream(
        &self,
        service: &str,
        method: &str,
        body: Value,
    ) -> Result<Box<dyn Read + Send>, SdkError> {
        let body = wire_body(method, body)?;
        let response = self
            .request(service, method)
            .set("Content-Type", "application/connect+json")
            .send_bytes(&frame_message(&serde_json::to_vec(&body)?))
            .map_err(rpc_error)?;
        let content_type = response.header("Content-Type").unwrap_or("");
        if !content_type.starts_with("application/connect+json") {
            return Err(SdkError::Transport(format!(
                "Unexpected bridge stream content type: {content_type}"
            )));
        }
        Ok(response.into_reader())
    }

    pub fn shutdown(&self) {
        let mut guard = self.child.lock().unwrap();
        if let Some(mut child) = guard.take() {
            if !self.endpoint.is_empty() {
                let _ = self.post(
                    "SdkBridgeControlService",
                    "Shutdown",
                    json!({"graceSeconds": 0}),
                );
            }
            child.stdin.take(); // Parent lifetime pipe also triggers group cleanup.
            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                if matches!(child.try_wait(), Ok(Some(_))) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            kill_group(&mut child);
        }
    }

    pub fn kill(&self) {
        if let Some(mut child) = self.child.lock().unwrap().take() {
            kill_group(&mut child);
        }
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn kill_group(child: &mut Child) {
    #[cfg(unix)]
    unsafe {
        libc::kill(-(child.id() as i32), libc::SIGKILL);
    }
    let _ = child.kill();
    let _ = child.wait();
}

fn discovery(value: &Value) -> Result<(String, String), SdkError> {
    if value["schemaVersion"] != 1 || value["transport"] != "tcp" || value["protocol"] != "connect"
    {
        return Err(SdkError::Configuration(
            "Unsupported Cursor bridge discovery schema or transport.".into(),
        ));
    }
    let url = value["url"]
        .as_str()
        .map(str::to_owned)
        .or_else(|| {
            let host = value["host"].as_str()?;
            let host = if host.contains(':') {
                format!("[{host}]")
            } else {
                host.to_owned()
            };
            Some(format!("http://{host}:{}", value["port"].as_u64()?))
        })
        .ok_or_else(|| SdkError::Configuration("Bridge discovery omitted its endpoint.".into()))?;
    let valid = ["http://127.0.0.1:", "http://[::1]:", "http://localhost:"]
        .iter()
        .any(|prefix| {
            url.strip_prefix(prefix)
                .and_then(|p| p.parse::<u16>().ok())
                .is_some_and(|p| p > 0)
        });
    if !valid {
        return Err(SdkError::Configuration(
            "Bridge endpoint must be an HTTP loopback address.".into(),
        ));
    }
    let token = if let Some(path) = value["authTokenFile"].as_str() {
        fs::read_to_string(path)?
    } else {
        value["authToken"].as_str().unwrap_or("").to_owned()
    };
    let token = token.trim().to_owned();
    if token.is_empty() || token.contains(['\r', '\n']) {
        return Err(SdkError::Configuration(
            "Bridge returned an invalid auth token.".into(),
        ));
    }
    Ok((url, token))
}

// The Rust runtime has extensions outside sdk.v1. Never silently discard a
// restrictive policy: the caller must explicitly select the bridge's policies.
fn wire_body(method: &str, mut body: Value) -> Result<Value, SdkError> {
    if let Some(local) = body
        .pointer_mut("/options/local")
        .and_then(Value::as_object_mut)
    {
        for (key, permitted) in [
            ("interactionPolicy", "approve"),
            ("webFetch", "allow"),
            ("outsideCommands", ""),
        ] {
            if let Some(value) = local.remove(key) {
                if !value.is_null() && value.as_str() != Some(permitted) {
                    return Err(SdkError::Configuration(format!("The official Cursor bridge cannot enforce {key}. Use the Rust SDK to retain this policy.")));
                }
            }
        }
    }
    if method == "Send" {
        if let Some(message) = body.get_mut("message") {
            *message = bridge_message(message)?;
        }
    }
    // Get/Wait/Conversation accept runId only (GetRun uses options for hints).
    if matches!(method, "GetRun" | "WaitLiveRun" | "GetRunConversation") {
        if let Some(map) = body.as_object_mut() {
            map.remove("agentId");
        }
    }
    Ok(body)
}

/// Reuse the application's media processing, then encode the official wire
/// contract (text + nested image data). PDF/video/audio are text and previews.
fn bridge_message(message: &Value) -> Result<Value, SdkError> {
    let mut normalized = message.clone();
    if let Some(images) = normalized.get_mut("images").and_then(Value::as_array_mut) {
        for image in images {
            if image["data"].is_object() {
                let data = image["data"].clone();
                image["mimeType"] = data["mimeType"].clone();
                image["data"] = data["data"].clone();
            }
        }
    }
    let media = crate::local::prepare_media(&normalized)?;
    let mut text = message["text"].as_str().unwrap_or("").to_owned();
    if !media.extra_context.is_empty() {
        text.push_str("\n\n");
        text.push_str(&media.extra_context.join("\n\n"));
    }
    let images: Vec<Value> = media
        .images
        .into_iter()
        .map(|image| {
            let mut wire = json!({"data":{"data":image["data"],"mimeType":image["mimeType"]}});
            if let Some(dimension) = image.get("dimension") {
                wire["dimension"] = dimension.clone();
            }
            wire
        })
        .collect();
    Ok(json!({"text":text,"images":images}))
}

fn rpc_error(error: ureq::Error) -> SdkError {
    match error {
        ureq::Error::Status(status, response) => {
            let value: Value = response.into_json().unwrap_or(json!({}));
            SdkError::Bridge {
                status,
                code: value["code"].as_str().unwrap_or("unknown").into(),
                message: value["message"]
                    .as_str()
                    .unwrap_or("Cursor bridge request failed")
                    .into(),
                details: value.get("details").cloned().unwrap_or(json!([])),
            }
        }
        ureq::Error::Transport(error) => {
            SdkError::Transport(format!("Cursor bridge connection failed: {error}"))
        }
    }
}

fn report(progress: Option<&SetupProgress>, phase: &str, received: u64, total: Option<u64>) {
    if let Some(progress) = progress {
        progress(phase, received, total);
    }
}

fn locate(progress: Option<&SetupProgress>) -> Result<PathBuf, SdkError> {
    if let Some(path) = std::env::var_os("CURSOR_SDK_BRIDGE_BIN") {
        let path = PathBuf::from(path);
        if !path.is_file() {
            return Err(SdkError::Configuration(
                "CURSOR_SDK_BRIDGE_BIN is not a file.".into(),
            ));
        }
        return Ok(path);
    }
    let os = match std::env::consts::OS {
        "macos" => "darwin",
        "linux" => "linux",
        "windows" => "win32",
        other => {
            return Err(SdkError::Configuration(format!(
                "No Cursor bridge distribution for {other}"
            )))
        }
    };
    let arch = match std::env::consts::ARCH {
        "aarch64" => "arm64",
        "x86_64" => "x64",
        other => {
            return Err(SdkError::Configuration(format!(
                "No Cursor bridge distribution for {other}"
            )))
        }
    };
    let archive = format!("cursor-sdk-bridge-standalone-{os}-{arch}.tar.gz");
    let expected = include_str!("../../bridge-contract/SHA256SUMS.txt")
        .lines()
        .find_map(|line| {
            let (hash, name) = line.split_once("  ")?;
            (name == archive).then_some(hash)
        })
        .ok_or_else(|| {
            SdkError::Configuration("This platform has no verified bridge release.".into())
        })?;
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .ok_or_else(|| {
            SdkError::Configuration("Cannot locate bridge cache without a home directory.".into())
        })?;
    let root = PathBuf::from(home)
        .join(".cache/webuildfy/cursor-sdk-bridge")
        .join(BRIDGE_VERSION)
        .join(format!("{os}-{arch}"));
    let executable = if os == "win32" {
        "bin/cursor-sdk-bridge.exe"
    } else {
        "bin/cursor-sdk-bridge"
    };
    let binary = root.join(executable);
    if binary.is_file()
        && fs::read_to_string(root.join(".verified-sha256"))
            .ok()
            .as_deref()
            == Some(expected)
    {
        return Ok(binary);
    }
    fs::create_dir_all(root.parent().unwrap())?;
    let staging = root.with_file_name(format!("{os}-{arch}-{}", uuid::Uuid::new_v4()));
    fs::create_dir(&staging)?;
    let result = (|| {
        report(progress, "downloading", 0, None);
        let url = format!(
            "https://github.com/cursor/sdk-bridge/releases/download/v{BRIDGE_VERSION}/{archive}"
        );
        let response = ureq::get(&url)
            .timeout(Duration::from_secs(300))
            .call()
            .map_err(rpc_error)?;
        let total = response
            .header("Content-Length")
            .and_then(|v| v.parse().ok());
        let mut reader = response.into_reader();
        let archive_path = staging.join("bridge.tar.gz");
        let mut file = fs::File::create(&archive_path)?;
        let mut digest = Sha256::new();
        let mut buffer = [0u8; 65536];
        let mut received = 0;
        let mut updated = Instant::now();
        loop {
            let n = reader.read(&mut buffer)?;
            if n == 0 {
                break;
            }
            digest.update(&buffer[..n]);
            file.write_all(&buffer[..n])?;
            received += n as u64;
            if updated.elapsed() > Duration::from_millis(200) {
                report(progress, "downloading", received, total);
                updated = Instant::now();
            }
        }
        if hex::encode(digest.finalize()) != expected {
            return Err(SdkError::Configuration(
                "Cursor bridge download failed SHA-256 verification.".into(),
            ));
        }
        report(progress, "extracting", received, total);
        let output = Command::new("tar")
            .arg("-xzf")
            .arg(&archive_path)
            .arg("-C")
            .arg(&staging)
            .output()?;
        if !output.status.success() {
            return Err(SdkError::Configuration(format!(
                "Could not extract Cursor bridge: {}",
                String::from_utf8_lossy(&output.stderr)
            )));
        }
        fs::remove_file(archive_path)?;
        let manifest: Value = serde_json::from_slice(&fs::read(staging.join("manifest.json"))?)?;
        if manifest["protocol"] != "sdk.v1"
            || manifest["sdkVersion"] != BRIDGE_VERSION
            || !staging.join(executable).is_file()
        {
            return Err(SdkError::Configuration(
                "Cursor bridge archive has an incompatible manifest.".into(),
            ));
        }
        fs::write(staging.join(".verified-sha256"), expected)?;
        match fs::rename(&staging, &root) {
            Ok(()) => {}
            Err(_)
                if binary.is_file()
                    && fs::read_to_string(root.join(".verified-sha256"))
                        .ok()
                        .as_deref()
                        == Some(expected) => {}
            Err(error) => return Err(error.into()),
        }
        Ok(binary)
    })();
    let _ = fs::remove_dir_all(staging);
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    #[cfg(unix)]
    #[test]
    fn launch_failures_are_bounded_redacted_and_reap_children() {
        use std::os::unix::fs::PermissionsExt;
        let directory = std::env::temp_dir().join(format!("bridge-test-{}", uuid::Uuid::new_v4()));
        fs::create_dir(&directory).unwrap();
        let binary = directory.join("bridge");
        for (script, expected) in [
            ("echo failed with secret-api-key >&2; exit 2", "failed with [redacted]"),
            ("echo 'cursor-sdk-bridge ready {\"schemaVersion\":2,\"authToken\":\"private-token\"}' >&2; sleep 60", "Unsupported Cursor bridge discovery"),
            ("sleep 60", "timed out"),
        ] {
            fs::write(&binary, format!("#!/bin/sh\necho $$ > \"$1/child.pid\"\n{script}\n").replace("$1/child.pid", &format!("{}/child.pid", directory.display()))).unwrap();
            fs::set_permissions(&binary, fs::Permissions::from_mode(0o700)).unwrap();
            let result = Bridge::launch_binary(&binary, &directory, "secret-api-key", None, if expected == "timed out" { Duration::from_millis(200) } else { Duration::from_secs(3) });
            let error = match result { Ok(_) => panic!("Expected startup failure"), Err(error) => error.to_string() };
            assert!(error.contains(expected), "{error}");
            assert!(!error.contains("secret-api-key") && !error.contains("private-token"));
            let pid: i32 = fs::read_to_string(directory.join("child.pid")).unwrap().trim().parse().unwrap();
            assert_eq!(unsafe { libc::kill(pid, 0) }, -1, "Startup failure left a bridge process alive");
        }
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn discovery_requires_loopback_protocol_and_private_token() {
        let ready = json!({"schemaVersion":1,"transport":"tcp","protocol":"connect", "url":"http://127.0.0.1:1234","authToken":" secret ","futureField":true});
        assert_eq!(
            discovery(&ready).unwrap(),
            ("http://127.0.0.1:1234".into(), "secret".into())
        );
        for (key, value) in [
            ("schemaVersion", json!(2)),
            ("protocol", json!("grpc")),
            ("url", json!("http://127.0.0.1:1234@evil.test")),
            ("authToken", json!("")),
        ] {
            let mut invalid = ready.clone();
            invalid[key] = value;
            assert!(discovery(&invalid).is_err());
        }
        let path = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        fs::write(&path, "file-token\n").unwrap();
        let mut ready = ready;
        ready["authTokenFile"] = json!(path);
        assert_eq!(discovery(&ready).unwrap().1, "file-token");
        fs::remove_file(path).unwrap();
    }

    #[test]
    fn bridge_rejects_policies_it_cannot_enforce() {
        for local in [
            json!({"interactionPolicy":"deny"}),
            json!({"interactionPolicy":"ask"}),
            json!({"webFetch":"deny"}),
            json!({"outsideCommands":"rm"}),
        ] {
            assert!(wire_body("CreateAgent", json!({"options":{"local":local}})).is_err());
        }
        let options = wire_body("Send", json!({"agentId":"a","message":{"text":"hello"},"options":{"local":{"force":true,"interactionPolicy":"approve","webFetch":"allow","outsideCommands":""}}})).unwrap();
        assert_eq!(options["options"]["local"], json!({"force":true}));
    }

    #[test]
    fn host_attachments_use_nested_bridge_images_and_audio_text() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/red-blue.png");
        let wire = bridge_message(
            &json!({"text":"Describe", "images":[{"path":path,"mimeType":"image/png"}]}),
        )
        .unwrap();
        assert_eq!(wire["text"], "Describe");
        assert_eq!(wire["images"][0]["data"]["mimeType"], "image/png");
        assert!(wire["images"][0]["data"]["data"].as_str().unwrap().len() > 20);
        assert!(wire["images"][0].get("path").is_none());
        assert_eq!(bridge_message(&wire).unwrap(), wire);
        assert!(bridge_message(&json!({"images":[{"data":"bad"}]})).is_err());
    }

    #[test]
    fn transport_authenticates_unary_and_stream_and_preserves_errors() {
        let server = TcpListener::bind("127.0.0.1:0").unwrap();
        let endpoint = format!("http://{}", server.local_addr().unwrap());
        let worker = std::thread::spawn(move || {
            for index in 0..3 {
                let (mut socket, _) = server.accept().unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut headers = String::new();
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    headers.push_str(&line);
                    if line == "\r\n" {
                        break;
                    }
                }
                assert!(headers
                    .to_lowercase()
                    .contains("authorization: bearer test-token"));
                assert!(headers
                    .to_lowercase()
                    .contains("connect-protocol-version: 1"));
                let length: usize = headers
                    .lines()
                    .find_map(|line| {
                        let (name, value) = line.split_once(':')?;
                        name.eq_ignore_ascii_case("content-length")
                            .then(|| value.trim().parse().unwrap())
                    })
                    .unwrap();
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                let (status, content_type, payload) = if index == 1 {
                    assert!(headers.contains("/sdk.v1.SdkAgentService/Send"));
                    let frame = crate::read_frame(&mut &body[..]).unwrap().unwrap();
                    assert_eq!(
                        serde_json::from_slice::<Value>(&frame.payload).unwrap()["agentId"],
                        "a"
                    );
                    (
                        "200 OK",
                        "application/connect+json",
                        frame_message(
                            br#"{"sdkMessage":{"type":"system","message":{"run_id":"run-1"}}}"#,
                        ),
                    )
                } else if index == 2 {
                    ("401 Unauthorized", "application/json", br#"{"code":"unauthenticated","message":"Unauthorized","details":[{"type":"sdk.v1.SdkErrorDetails","value":"opaque"}]}"#.to_vec())
                } else {
                    (
                        "200 OK",
                        "application/json",
                        br#"{"message":"pong"}"#.to_vec(),
                    )
                };
                write!(socket, "HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", payload.len()).unwrap();
                socket.write_all(&payload).unwrap();
            }
        });
        let bridge = Bridge {
            endpoint,
            token: "test-token".into(),
            http: ureq::Agent::new(),
            child: Mutex::new(None),
        };
        assert_eq!(
            bridge
                .post("SdkBridgeControlService", "Ping", json!({}))
                .unwrap()["message"],
            "pong"
        );
        let mut stream = bridge
            .stream("SdkAgentService", "Send", json!({"agentId":"a"}))
            .unwrap();
        assert!(crate::read_frame(&mut stream).unwrap().is_some());
        assert!(
            matches!(bridge.post("SdkBridgeControlService", "Ping", json!({})), Err(SdkError::Bridge { status:401, details, .. }) if details[0]["value"] == "opaque")
        );
        worker.join().unwrap();
    }
}
