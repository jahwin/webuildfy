use std::collections::HashMap;
use std::fs;
use std::io::Read;
use std::net::{TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use url::Url;

#[cfg(unix)]
use std::os::unix::process::CommandExt;

const MAX_ACTION_OUTPUT_CHARS: usize = 512 * 1024;
const OUTPUT_BROADCAST_INTERVAL_MS: u64 = 250;
const MAX_PENDING_OUTPUT_BYTES: usize = 64 * 1024;

#[derive(Clone, Debug)]
pub struct ActionStatusEvent {
    pub project_id: i64,
    pub action_id: i64,
    pub status: String,
    pub preview_url: Option<String>,
    pub is_long_running: Option<bool>,
    pub output: Option<String>,
    pub exit_code: Option<i32>,
    pub error: Option<String>,
}

pub type EventCallback = Arc<dyn Fn(ActionStatusEvent) + Send + Sync>;

static NEXT_RUN_ID: AtomicU64 = AtomicU64::new(1);

struct RunningEntry {
    run_id: u64,
    child: Child,
    project_id: i64,
    action_id: i64,
    preview_url: Option<String>,
    output_buffer: String,
    probe_started: bool,
    /// Stdout and stderr readers still draining. `finish_run` waits for this
    /// so a fast failure (port already taken) is not dropped when the process exits.
    readers_remaining: Arc<AtomicUsize>,
}

struct OutputQueueEntry {
    pending: String,
    last_flush: Instant,
    truncated: bool,
}

struct Inner {
    lifecycle: Mutex<()>,
    running: Mutex<HashMap<String, RunningEntry>>,
    completed_output: Mutex<HashMap<String, String>>,
    completed_exit: Mutex<HashMap<String, Result<i32, String>>>,
    output_queue: Mutex<HashMap<String, OutputQueueEntry>>,
    preview_ready_sent: Mutex<HashMap<String, bool>>,
    voice_session_active: AtomicBool,
}

pub struct ProcessManager {
    inner: Arc<Inner>,
    on_event: EventCallback,
}

impl ProcessManager {
    pub fn new(on_event: EventCallback) -> Self {
        Self {
            inner: Arc::new(Inner {
                lifecycle: Mutex::new(()),
                running: Mutex::new(HashMap::new()),
                completed_output: Mutex::new(HashMap::new()),
                completed_exit: Mutex::new(HashMap::new()),
                output_queue: Mutex::new(HashMap::new()),
                preview_ready_sent: Mutex::new(HashMap::new()),
                voice_session_active: AtomicBool::new(false),
            }),
            on_event,
        }
    }

    pub fn set_voice_session_active(&self, active: bool) {
        self.inner
            .voice_session_active
            .store(active, Ordering::SeqCst);
        if !active {
            self.flush_all_output();
        }
    }

    fn key(project_id: i64, action_id: i64) -> String {
        format!("{project_id}:{action_id}")
    }

    pub fn is_action_running(&self, project_id: i64, action_id: i64) -> bool {
        self.inner
            .running
            .lock()
            .unwrap()
            .contains_key(&Self::key(project_id, action_id))
    }

    pub fn running_status(&self, project_id: i64) -> Vec<(i64, Option<String>, bool)> {
        let running = self.inner.running.lock().unwrap();
        let ready = self.inner.preview_ready_sent.lock().unwrap();
        running
            .values()
            .filter(|e| e.project_id == project_id)
            .map(|e| {
                let key = Self::key(e.project_id, e.action_id);
                (
                    e.action_id,
                    e.preview_url.clone(),
                    *ready.get(&key).unwrap_or(&false),
                )
            })
            .collect()
    }

    pub fn get_action_output(&self, project_id: i64, action_id: i64) -> (String, bool) {
        let key = Self::key(project_id, action_id);
        if let Some(entry) = self.inner.running.lock().unwrap().get(&key) {
            return (entry.output_buffer.clone(), true);
        }
        let completed = self.inner.completed_output.lock().unwrap();
        (completed.get(&key).cloned().unwrap_or_default(), false)
    }

    pub fn stop_action(&self, project_id: i64, action_id: i64) -> Result<(), String> {
        let _lifecycle = self.inner.lifecycle.lock().unwrap();
        let key = Self::key(project_id, action_id);
        let mut running = self.inner.running.lock().unwrap();
        let Some(mut entry) = running.remove(&key) else {
            return Err("Action is not running.".into());
        };
        Self::kill_process_tree(&mut entry.child);
        let output = entry.output_buffer.clone();
        drop(running);
        self.store_completed(&key, &output);
        self.inner.completed_exit.lock().unwrap().insert(
            key.clone(),
            Err("Action was stopped before it finished.".into()),
        );
        self.flush_output(project_id, action_id, true);
        self.inner.output_queue.lock().unwrap().remove(&key);
        self.inner.preview_ready_sent.lock().unwrap().remove(&key);
        (self.on_event)(ActionStatusEvent {
            project_id,
            action_id,
            status: "stopped".into(),
            preview_url: None,
            is_long_running: None,
            output: None,
            exit_code: None,
            error: None,
        });
        Ok(())
    }

    pub fn stop_all_for_project(&self, project_id: i64) -> usize {
        let ids: Vec<i64> = self
            .inner
            .running
            .lock()
            .unwrap()
            .values()
            .filter(|e| e.project_id == project_id)
            .map(|e| e.action_id)
            .collect();
        for action_id in &ids {
            let _ = self.stop_action(project_id, *action_id);
        }
        ids.len()
    }

    /// Stop every dev server this host started, across all projects. Used when
    /// the UI closes its input so a whole-app quit never orphans servers.
    pub fn stop_all(&self) -> usize {
        let projects: Vec<i64> = {
            let running = self.inner.running.lock().unwrap();
            let mut projects: Vec<i64> = running.values().map(|entry| entry.project_id).collect();
            projects.sort_unstable();
            projects.dedup();
            projects
        };
        projects
            .iter()
            .map(|project_id| self.stop_all_for_project(*project_id))
            .sum()
    }

    pub fn run_action(
        &self,
        project_id: i64,
        action_id: i64,
        command: &str,
        cwd: &Path,
        is_long_running: bool,
        preview_url: Option<String>,
    ) -> Result<(), String> {
        let _lifecycle = self.inner.lifecycle.lock().unwrap();
        let run_id = NEXT_RUN_ID.fetch_add(1, Ordering::Relaxed);
        let key = Self::key(project_id, action_id);
        if self.inner.running.lock().unwrap().contains_key(&key) {
            return Err("Action is already running.".into());
        }

        if is_long_running {
            if let Some(url) = preview_url.as_deref().and_then(|raw| Url::parse(raw).ok()) {
                if matches!(
                    url.host_str(),
                    Some("localhost" | "127.0.0.1" | "0.0.0.0" | "[::1]")
                ) && probe_url(url.as_str())
                {
                    let message = format!(
                        "Preview address {} is already in use. Stop its server or choose another port before starting this action.",
                        url
                    );
                    self.note_startup_failure(project_id, action_id, &message);
                    return Err(message);
                }
            }
        }

        let mut child = match spawn_action_command(command, cwd) {
            Ok(child) => child,
            Err(error) => {
                self.note_startup_failure(project_id, action_id, &error);
                return Err(error);
            }
        };
        let stdout = child.stdout.take();
        let stderr = child.stderr.take();
        let reader_count = usize::from(stdout.is_some()) + usize::from(stderr.is_some());
        let readers_remaining = Arc::new(AtomicUsize::new(reader_count));

        let active_preview = preview_url.as_deref().and_then(normalize_detected_url);

        {
            let mut running = self.inner.running.lock().unwrap();
            self.inner.completed_output.lock().unwrap().remove(&key);
            self.inner.completed_exit.lock().unwrap().remove(&key);
            self.inner.preview_ready_sent.lock().unwrap().remove(&key);
            running.insert(
                key.clone(),
                RunningEntry {
                    run_id,
                    child,
                    project_id,
                    action_id,
                    preview_url: active_preview.clone(),
                    output_buffer: String::new(),
                    probe_started: false,
                    readers_remaining: Arc::clone(&readers_remaining),
                },
            );
        }

        (self.on_event)(ActionStatusEvent {
            project_id,
            action_id,
            status: "running".into(),
            preview_url: active_preview.clone(),
            is_long_running: Some(is_long_running),
            output: None,
            exit_code: None,
            error: None,
        });

        if let Some(url) = active_preview.clone() {
            self.schedule_preview_ready(project_id, action_id, url);
        }

        let inner = Arc::clone(&self.inner);
        let on_event = Arc::clone(&self.on_event);
        let pm = ProcessManager { inner, on_event };

        if let Some(out) = stdout {
            Self::spawn_output_reader(
                pm.clone(),
                out,
                key.clone(),
                run_id,
                project_id,
                action_id,
                Arc::clone(&readers_remaining),
            );
        }
        if let Some(err) = stderr {
            Self::spawn_output_reader(
                pm.clone(),
                err,
                key.clone(),
                run_id,
                project_id,
                action_id,
                Arc::clone(&readers_remaining),
            );
        }

        let pm3 = pm.clone();
        thread::spawn(move || {
            let exit = pm3.wait_for_child(&key, run_id);
            if let Some(exit) = exit {
                pm3.finish_run(&key, run_id, project_id, action_id, exit);
            }
        });

        Ok(())
    }

    pub fn run_action_and_wait(
        &self,
        project_id: i64,
        action_id: i64,
        command: &str,
        cwd: &Path,
        preview_url: Option<String>,
        timeout: Duration,
    ) -> Result<i32, String> {
        self.run_action(project_id, action_id, command, cwd, false, preview_url)?;
        let deadline = Instant::now() + timeout;
        let key = Self::key(project_id, action_id);
        loop {
            // Completion is published under the lifecycle lock. Merely seeing
            // the child disappear can race with recording its exit status.
            {
                let _lifecycle = self.inner.lifecycle.lock().unwrap();
                if !self.is_action_running(project_id, action_id) {
                    return match self.inner.completed_exit.lock().unwrap().get(&key) {
                        Some(Ok(0)) => Ok(0),
                        Some(Ok(code)) => Err(format!("Process exited with code {code}.")),
                        Some(Err(error)) => Err(error.clone()),
                        None => Err("Action ended without an exit status.".into()),
                    };
                }
            }
            if Instant::now() >= deadline {
                let _ = self.stop_action(project_id, action_id);
                return Err(format!("Action timed out after {}s.", timeout.as_secs()));
            }
            thread::sleep(Duration::from_millis(200));
        }
    }
}

impl Clone for ProcessManager {
    fn clone(&self) -> Self {
        Self {
            inner: Arc::clone(&self.inner),
            on_event: Arc::clone(&self.on_event),
        }
    }
}

impl ProcessManager {
    pub(super) fn note_startup_failure(&self, project_id: i64, action_id: i64, message: &str) {
        let key = Self::key(project_id, action_id);
        let line = format!("[error] {message}\n");
        self.append_completed(&key, &line);
        (self.on_event)(ActionStatusEvent {
            project_id,
            action_id,
            status: "output".into(),
            preview_url: None,
            is_long_running: None,
            output: Some(line),
            exit_code: None,
            error: None,
        });
        (self.on_event)(ActionStatusEvent {
            project_id,
            action_id,
            status: "error".into(),
            preview_url: None,
            is_long_running: None,
            output: None,
            exit_code: None,
            error: Some(message.to_string()),
        });
    }

    fn spawn_output_reader<R>(
        pm: ProcessManager,
        mut reader: R,
        key: String,
        run_id: u64,
        project_id: i64,
        action_id: i64,
        readers_remaining: Arc<AtomicUsize>,
    ) where
        R: Read + Send + 'static,
    {
        thread::spawn(move || {
            let mut buf = [0u8; 4096];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => {
                        let text = String::from_utf8_lossy(&buf[..n]).into_owned();
                        pm.handle_output(&key, run_id, project_id, action_id, &text);
                    }
                    Err(_) => break,
                }
            }
            readers_remaining.fetch_sub(1, Ordering::SeqCst);
        });
    }

    fn wait_for_readers(&self, key: &str, run_id: u64) {
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            let remaining = {
                let running = self.inner.running.lock().unwrap();
                match running.get(key).filter(|entry| entry.run_id == run_id) {
                    Some(entry) => entry.readers_remaining.load(Ordering::SeqCst),
                    None => return,
                }
            };
            if remaining == 0 || Instant::now() >= deadline {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
    }

    fn handle_output(&self, key: &str, run_id: u64, project_id: i64, action_id: i64, text: &str) {
        let _lifecycle = self.inner.lifecycle.lock().unwrap();
        let mut detected_url: Option<String> = None;
        {
            let mut running = self.inner.running.lock().unwrap();
            if let Some(entry) = running.get_mut(key).filter(|entry| entry.run_id == run_id) {
                entry.output_buffer.push_str(text);
                if entry.output_buffer.len() > MAX_ACTION_OUTPUT_CHARS {
                    let mut start = entry.output_buffer.len() - MAX_ACTION_OUTPUT_CHARS;
                    while !entry.output_buffer.is_char_boundary(start) {
                        start += 1;
                    }
                    entry.output_buffer = entry.output_buffer[start..].to_string();
                }
                if entry.preview_url.is_none() {
                    // Search only recent output; rescanning the entire retained log for
                    // every chunk makes verbose builds progressively more expensive.
                    let recent = bounded_tail(&entry.output_buffer, 8192);
                    if let Some(url) = extract_dev_url(recent) {
                        entry.preview_url = Some(url.clone());
                        detected_url = Some(url);
                    }
                }
            } else {
                return;
            }
        }
        self.queue_output(project_id, action_id, text);
        if let Some(url) = detected_url {
            self.schedule_preview_ready(project_id, action_id, url);
        }
    }

    fn queue_output(&self, project_id: i64, action_id: i64, text: &str) {
        let key = Self::key(project_id, action_id);
        {
            let mut queue = self.inner.output_queue.lock().unwrap();
            let entry = queue.entry(key).or_insert(OutputQueueEntry {
                pending: String::new(),
                last_flush: Instant::now(),
                truncated: false,
            });
            entry.pending.push_str(text);
            if entry.pending.len() > MAX_PENDING_OUTPUT_BYTES {
                entry.pending = bounded_tail(&entry.pending, MAX_PENDING_OUTPUT_BYTES).to_string();
                entry.truncated = true;
            }
        }
        // The child monitor flushes on a timer, including when a server prints
        // once and then goes idle. Pipe readers never publish per-chunk UI work.
    }

    fn flush_output(&self, project_id: i64, action_id: i64, force: bool) {
        let interval_ms = if self.inner.voice_session_active.load(Ordering::SeqCst) {
            1000
        } else {
            OUTPUT_BROADCAST_INTERVAL_MS
        };
        let key = Self::key(project_id, action_id);
        let chunk = {
            let mut queue = self.inner.output_queue.lock().unwrap();
            let Some(entry) = queue.get_mut(&key) else {
                return;
            };
            if entry.pending.is_empty() {
                return;
            }
            if !force && (entry.last_flush.elapsed().as_millis() as u64) < interval_ms {
                return;
            }
            let mut out = std::mem::take(&mut entry.pending);
            if std::mem::take(&mut entry.truncated) {
                out.insert_str(0, "[Live output truncated; showing latest output]\n");
            }
            entry.last_flush = Instant::now();
            out
        };
        (self.on_event)(ActionStatusEvent {
            project_id,
            action_id,
            status: "output".into(),
            preview_url: None,
            is_long_running: None,
            output: Some(chunk),
            exit_code: None,
            error: None,
        });
    }

    fn flush_all_output(&self) {
        let keys: Vec<(i64, i64)> = self
            .inner
            .output_queue
            .lock()
            .unwrap()
            .keys()
            .filter_map(|k| {
                let mut parts = k.split(':');
                Some((parts.next()?.parse().ok()?, parts.next()?.parse().ok()?))
            })
            .collect();
        for (project_id, action_id) in keys {
            self.flush_output(project_id, action_id, true);
        }
    }

    fn append_completed(&self, key: &str, text: &str) {
        let existing = self
            .inner
            .completed_output
            .lock()
            .unwrap()
            .get(key)
            .cloned()
            .unwrap_or_default();
        let mut output = existing;
        output.push_str(text);
        self.store_completed(key, &output);
    }

    fn store_completed(&self, key: &str, output: &str) {
        let mut completed = self.inner.completed_output.lock().unwrap();
        if output.is_empty() {
            completed.remove(key);
        } else if output.len() > MAX_ACTION_OUTPUT_CHARS {
            let mut start = output.len() - MAX_ACTION_OUTPUT_CHARS;
            while !output.is_char_boundary(start) {
                start += 1;
            }
            completed.insert(key.to_string(), output[start..].to_string());
        } else {
            completed.insert(key.to_string(), output.to_string());
        }
    }

    fn wait_for_child(&self, key: &str, run_id: u64) -> Option<Result<i32, String>> {
        loop {
            let mut running = self.inner.running.lock().unwrap();
            let entry = running
                .get_mut(key)
                .filter(|entry| entry.run_id == run_id)?;
            match entry.child.try_wait() {
                Ok(Some(status)) => {
                    let code = status.code().unwrap_or(1);
                    return Some(Ok(code));
                }
                Ok(None) => {
                    let project_id = entry.project_id;
                    let action_id = entry.action_id;
                    drop(running);
                    // Independent of new output, so the final partial batch is
                    // delivered even while the process remains alive and idle.
                    let _lifecycle = self.inner.lifecycle.lock().unwrap();
                    if self
                        .inner
                        .running
                        .lock()
                        .unwrap()
                        .get(key)
                        .is_some_and(|entry| entry.run_id == run_id)
                    {
                        self.flush_output(project_id, action_id, false);
                    }
                    drop(_lifecycle);
                    thread::sleep(Duration::from_millis(100));
                }
                Err(e) => return Some(Err(e.to_string())),
            }
        }
    }

    fn finish_run(
        &self,
        key: &str,
        run_id: u64,
        project_id: i64,
        action_id: i64,
        exit: Result<i32, String>,
    ) {
        // Drain pipes before taking the lifecycle lock. Otherwise the exit is
        // recorded while stderr still holds the failure, and that text is dropped.
        self.wait_for_readers(key, run_id);
        let _lifecycle = self.inner.lifecycle.lock().unwrap();
        let failure_hint = {
            let mut running = self.inner.running.lock().unwrap();
            if !running.get(key).is_some_and(|entry| entry.run_id == run_id) {
                return;
            }
            let Some(mut entry) = running.remove(key) else {
                return;
            };
            let hint: String = entry
                .output_buffer
                .chars()
                .rev()
                .take(500)
                .collect::<String>()
                .chars()
                .rev()
                .collect();
            if let Err(ref e) = exit {
                entry.output_buffer.push_str(&format!("\n[error] {e}\n"));
            } else if let Ok(code) = exit {
                if code != 0 {
                    entry
                        .output_buffer
                        .push_str(&format!("\n[Process exited with code {code}]\n"));
                }
            }
            let output = entry.output_buffer.clone();
            drop(running);
            self.store_completed(key, &output);
            self.inner
                .completed_exit
                .lock()
                .unwrap()
                .insert(key.to_string(), exit.clone());
            hint
        };
        self.flush_output(project_id, action_id, true);
        if let Ok(code) = exit {
            if code != 0 {
                (self.on_event)(ActionStatusEvent {
                    project_id,
                    action_id,
                    status: "output".into(),
                    preview_url: None,
                    is_long_running: None,
                    output: Some(format!("\n[Process exited with code {code}]\n")),
                    exit_code: Some(code),
                    error: None,
                });
            }
        } else if let Err(ref message) = exit {
            (self.on_event)(ActionStatusEvent {
                project_id,
                action_id,
                status: "output".into(),
                preview_url: None,
                is_long_running: None,
                output: Some(format!("\n[error] {message}\n")),
                exit_code: None,
                error: None,
            });
        }
        self.inner.output_queue.lock().unwrap().remove(key);
        self.inner.preview_ready_sent.lock().unwrap().remove(key);

        match exit {
            Ok(code) if code == 0 => {
                (self.on_event)(ActionStatusEvent {
                    project_id,
                    action_id,
                    status: "stopped".into(),
                    preview_url: None,
                    is_long_running: None,
                    output: None,
                    exit_code: Some(code),
                    error: None,
                });
            }
            Ok(code) => {
                let hint = failure_hint.trim();
                (self.on_event)(ActionStatusEvent {
                    project_id,
                    action_id,
                    status: "error".into(),
                    preview_url: None,
                    is_long_running: None,
                    output: None,
                    exit_code: Some(code),
                    error: if hint.is_empty() {
                        Some(format!("Process exited with code {code}."))
                    } else {
                        Some(hint.to_string())
                    },
                });
            }
            Err(message) => {
                (self.on_event)(ActionStatusEvent {
                    project_id,
                    action_id,
                    status: "error".into(),
                    preview_url: None,
                    is_long_running: None,
                    output: None,
                    exit_code: None,
                    error: Some(message),
                });
            }
        }
    }

    fn schedule_preview_ready(&self, project_id: i64, action_id: i64, url: String) {
        let key = Self::key(project_id, action_id);
        let run_id = {
            let mut running = self.inner.running.lock().unwrap();
            let Some(entry) = running.get_mut(&key) else {
                return;
            };
            // Claim the probe before leaving the lock. Stdout and stderr can both
            // see the same localhost URL and would otherwise each reload the preview.
            if entry.probe_started {
                return;
            }
            entry.probe_started = true;
            entry.run_id
        };

        let inner = Arc::clone(&self.inner);
        let on_event = Arc::clone(&self.on_event);
        thread::spawn(move || {
            if !wait_for_preview_url(&url, || {
                inner
                    .running
                    .lock()
                    .unwrap()
                    .get(&key)
                    .is_some_and(|entry| entry.run_id == run_id)
            }) {
                return;
            }
            let _lifecycle = inner.lifecycle.lock().unwrap();
            if !inner
                .running
                .lock()
                .unwrap()
                .get(&key)
                .is_some_and(|entry| entry.run_id == run_id)
            {
                return;
            }
            if !inner.running.lock().unwrap().contains_key(&key) {
                return;
            }
            {
                let mut flags = inner.preview_ready_sent.lock().unwrap();
                if *flags.get(&key).unwrap_or(&false) {
                    return;
                }
                flags.insert(key, true);
            }
            (on_event)(ActionStatusEvent {
                project_id,
                action_id,
                status: "preview-ready".into(),
                preview_url: Some(url),
                is_long_running: None,
                output: None,
                exit_code: None,
                error: None,
            });
        });
    }

    fn kill_process_tree(child: &mut Child) {
        #[cfg(unix)]
        {
            let pid = child.id();
            // Signal the process group directly: command-line kill implementations
            // disagree on parsing a negative PID and can leave bundler children alive.
            unsafe {
                libc::kill(-(pid as i32), libc::SIGTERM);
            }
            thread::sleep(Duration::from_millis(400));
            unsafe {
                libc::kill(-(pid as i32), libc::SIGKILL);
            }
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

fn bounded_tail(text: &str, max_bytes: usize) -> &str {
    let mut start = text.len().saturating_sub(max_bytes);
    while !text.is_char_boundary(start) {
        start += 1;
    }
    &text[start..]
}

fn build_action_env() -> Vec<(String, String)> {
    // Do not leak the parent app's Node or package-manager context into projects.
    let mut env: HashMap<String, String> = std::env::vars()
        .filter(|(key, _)| !is_parent_app_env(key))
        .collect();
    // Fallbacks help GUI launches; the user's shell startup keeps final control.
    env.insert("PATH".into(), build_action_path());
    env.insert("FORCE_COLOR".into(), "1".into());
    env.insert("NODE_OPTIONS".into(), "--dns-result-order=ipv4first".into());
    env.into_iter().collect()
}

fn is_parent_app_env(key: &str) -> bool {
    matches!(
        key,
        "NODE_OPTIONS"
            | "NODE_PATH"
            | "NODE_ENV"
            | "PWD"
            | "OLDPWD"
            | "INIT_CWD"
            | "PNPM_SCRIPT_SRC_DIR"
    ) || key.starts_with("npm_config_")
        || key.starts_with("NPM_CONFIG_")
        || key.starts_with("npm_package_")
        || key.starts_with("npm_lifecycle_")
}

fn user_shell() -> String {
    let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".into());
    if shell.is_empty() {
        "/bin/zsh".into()
    } else {
        shell
    }
}

fn spawn_action_command(command: &str, cwd: &Path) -> Result<Child, String> {
    let shell = user_shell();
    // Match an ordinary terminal: tool managers, PHP version selection, aliases,
    // and exported variables are frequently configured in .zshrc / .bashrc.
    // Do not overwrite PATH after startup. Restore cwd if a profile changed it.
    let dir = shell_quote(&cwd.to_string_lossy());
    let wrapped = format!("cd {dir} || exit 1\nexport PWD={dir}\n{command}");
    spawn_logged_command(&shell, &["-lic", &wrapped], cwd)
}

fn shell_quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}

fn spawn_logged_command(program: &str, args: &[&str], cwd: &Path) -> Result<Child, String> {
    let mut cmd = Command::new(program);
    cmd.args(args);
    cmd.current_dir(cwd);
    cmd.env_clear();
    cmd.envs(build_action_env());
    cmd.stdin(Stdio::null());
    cmd.stdout(Stdio::piped());
    cmd.stderr(Stdio::piped());
    #[cfg(unix)]
    unsafe {
        // A separate process group still inherits the app's controlling terminal.
        // When the app was launched from Terminal, interactive zsh then tries to
        // acquire that terminal and stops on SIGTTOU before reading its profile.
        // A new session detaches the terminal and also creates the process group
        // used by stop_action to terminate the command and its descendants.
        // setsid is async-signal-safe; do no allocation or locking before exec.
        cmd.pre_exec(|| {
            if libc::setsid() == -1 {
                Err(std::io::Error::last_os_error())
            } else {
                Ok(())
            }
        });
    }
    cmd.spawn().map_err(|e| e.to_string())
}

fn build_action_path() -> String {
    let preferred = resolve_preferred_node_bin_dirs();
    let current = split_path(&std::env::var("PATH").unwrap_or_default());

    let mut seen = std::collections::HashSet::new();
    let mut all = Vec::new();
    for dir in current.into_iter().chain(preferred) {
        if dir.is_empty() || !seen.insert(dir.clone()) {
            continue;
        }
        all.push(dir);
    }
    all.join(":")
}

fn split_path(path: &str) -> Vec<String> {
    path.split(':')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

fn resolve_preferred_node_bin_dirs() -> Vec<String> {
    let mut dirs = Vec::new();
    if let Ok(home) = std::env::var("HOME") {
        let nvm_root = PathBuf::from(&home).join(".nvm/versions/node");
        if let Ok(entries) = fs::read_dir(&nvm_root) {
            let mut versions: Vec<String> = entries
                .filter_map(|e| e.ok())
                .filter(|e| e.path().is_dir())
                .filter_map(|e| e.file_name().into_string().ok())
                .filter(|n| n.starts_with('v'))
                .collect();
            versions.sort_by(|a, b| {
                fn parse(v: &str) -> Vec<u32> {
                    v.trim_start_matches('v')
                        .split('.')
                        .filter_map(|p| p.parse().ok())
                        .collect()
                }
                parse(b).cmp(&parse(a))
            });
            for version in versions {
                let bin = nvm_root.join(&version).join("bin");
                if bin.join("node").exists() {
                    dirs.push(bin.to_string_lossy().into_owned());
                }
            }
        }
        for rel in [
            ".nvm/current/bin",
            ".volta/bin",
            ".asdf/shims",
            ".local/share/fnm",
            ".fnm",
            ".local/share/pnpm",
            ".bun/bin",
            ".cargo/bin",
        ] {
            let p = PathBuf::from(&home).join(rel);
            if p.exists() {
                dirs.push(p.to_string_lossy().into_owned());
            }
        }
    }
    for p in ["/opt/homebrew/bin", "/usr/local/bin"] {
        if Path::new(p).exists() {
            dirs.push(p.into());
        }
    }
    dirs
}

fn normalize_detected_url(raw: &str) -> Option<String> {
    let trimmed = raw.trim().trim_end_matches('/');
    Url::parse(trimmed).ok().map(|mut u| {
        if matches!(
            u.host_str(),
            Some("127.0.0.1") | Some("0.0.0.0") | Some("[::1]")
        ) {
            let _ = u.set_host(Some("localhost"));
        }
        u.to_string()
    })
}

fn extract_dev_url(text: &str) -> Option<String> {
    // Dev servers color their URLs; terminal escape sequences are not URL bytes.
    let mut plain = String::new();
    let mut chars = text.chars();
    while let Some(ch) = chars.next() {
        if ch != '\u{1b}' {
            plain.push(ch);
            continue;
        }
        match chars.next() {
            Some('[') => {
                for ch in chars.by_ref() {
                    if ('@'..='~').contains(&ch) {
                        break;
                    }
                }
            }
            Some(']') => {
                let mut escape = false;
                for ch in chars.by_ref() {
                    if ch == '\u{7}' || (escape && ch == '\\') {
                        break;
                    }
                    escape = ch == '\u{1b}';
                }
            }
            _ => {}
        }
    }
    for token in plain.split_whitespace() {
        if !(token.starts_with("http://") || token.starts_with("https://")) {
            continue;
        }
        let cleaned = token.trim_matches(|c: char| ")],'".contains(c));
        if let Some(url) = normalize_detected_url(cleaned) {
            let parsed = Url::parse(&url).ok()?;
            if matches!(
                parsed.host_str(),
                Some("localhost" | "127.0.0.1" | "0.0.0.0" | "[::1]")
            ) {
                return Some(url);
            }
        }
    }
    None
}

fn wait_for_preview_url(url: &str, is_current: impl Fn() -> bool) -> bool {
    // A slow build can outlive any fixed startup timeout. The run identity is the
    // lifetime of this probe, so stopping or replacing the action cancels it.
    while is_current() {
        if probe_url(url) {
            return true;
        }
        thread::sleep(Duration::from_millis(1500));
    }
    false
}

fn probe_url(url: &str) -> bool {
    let Ok(parsed) = Url::parse(url) else {
        return false;
    };
    let Some(port) = parsed.port_or_known_default() else {
        return false;
    };
    let host = parsed.host_str().unwrap_or("localhost");
    // Check readiness without requesting a page or triggering compilation.
    let hosts: Vec<&str> = if host == "localhost" || host == "127.0.0.1" {
        vec!["127.0.0.1", "localhost"]
    } else {
        vec![host]
    };
    hosts.into_iter().any(|host| port_is_open(host, port))
}

fn port_is_open(host: &str, port: u16) -> bool {
    let Ok(addrs) = (host, port).to_socket_addrs() else {
        return false;
    };
    addrs
        .into_iter()
        .any(|addr| TcpStream::connect_timeout(&addr, Duration::from_millis(400)).is_ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn manager() -> ProcessManager {
        ProcessManager::new(Arc::new(|_| {}))
    }

    #[cfg(unix)]
    #[test]
    fn action_runs_when_host_inherits_a_controlling_terminal() {
        use std::os::fd::{FromRawFd, RawFd};

        // Reproduce scripts/run-macos-app.sh: the app has a controlling terminal,
        // while each action is a background process group with piped output.
        let mut master: RawFd = -1;
        let mut slave: RawFd = -1;
        unsafe {
            assert_eq!(
                libc::openpty(
                    &mut master,
                    &mut slave,
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    std::ptr::null_mut()
                ),
                0
            );
            libc::fcntl(master, libc::F_SETFD, libc::FD_CLOEXEC);
            libc::fcntl(slave, libc::F_SETFD, libc::FD_CLOEXEC);
        }
        let _master = unsafe { fs::File::from_raw_fd(master) };
        let slave = unsafe { fs::File::from_raw_fd(slave) };
        let profile = std::env::temp_dir().join(format!("actions-tty-{}", std::process::id()));
        fs::create_dir_all(&profile).unwrap();
        let mut command = Command::new(std::env::current_exe().unwrap());
        command
            .args([
                "--exact",
                "process_manager::tests::controlling_terminal_child",
                "--ignored",
                "--nocapture",
            ])
            .env("SHELL", "/bin/zsh")
            .env("ZDOTDIR", &profile)
            .stdin(slave)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        unsafe {
            command.pre_exec(|| {
                if libc::setsid() == -1 || libc::ioctl(0, libc::TIOCSCTTY as _, 0) == -1 {
                    return Err(std::io::Error::last_os_error());
                }
                libc::signal(libc::SIGTTIN, libc::SIG_DFL);
                libc::signal(libc::SIGTTOU, libc::SIG_DFL);
                Ok(())
            });
        }
        let output = command.output().unwrap();
        let _ = fs::remove_dir_all(profile);
        assert!(
            output.status.success(),
            "{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    }

    #[cfg(unix)]
    #[test]
    #[ignore = "subprocess helper"]
    fn controlling_terminal_child() {
        unsafe {
            assert_eq!(libc::tcgetpgrp(0), libc::getpgrp());
        }
        let mut child = spawn_action_command(
            "printf 'action-stdout\\n'; printf 'action-stderr\\n' >&2",
            &std::env::temp_dir(),
        )
        .unwrap();
        let deadline = Instant::now() + Duration::from_secs(3);
        while child.try_wait().unwrap().is_none() {
            if Instant::now() >= deadline {
                ProcessManager::kill_process_tree(&mut child);
                panic!("action never executed: interactive shell stopped by inherited terminal job control");
            }
            thread::sleep(Duration::from_millis(20));
        }
        let output = child.wait_with_output().unwrap();
        assert!(output.status.success());
        assert!(String::from_utf8_lossy(&output.stdout).contains("action-stdout"));
        assert!(String::from_utf8_lossy(&output.stderr).contains("action-stderr"));
    }

    #[test]
    fn action_uses_interactive_profile_and_restores_project_directory() {
        use std::os::unix::fs::PermissionsExt;
        let root = std::env::temp_dir().join(format!(
            "actions-profile-{}",
            NEXT_RUN_ID.fetch_add(1, Ordering::Relaxed)
        ));
        let bin = root.join("selected php/bin");
        let cwd = root.join("project's folder");
        fs::create_dir_all(&bin).unwrap();
        fs::create_dir_all(&cwd).unwrap();
        fs::write(bin.join("php"), "#!/bin/sh\nprintf 'selected-php\\n'\n").unwrap();
        fs::set_permissions(bin.join("php"), fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(root.join(".zprofile"), "cd /\n").unwrap();
        fs::write(root.join(".zshrc"), format!(
            "export PATH={}:$PATH\nexport ACTION_PROFILE=loaded\nprofile_tool() {{ printf 'profile-function\\n'; }}\n",
            shell_quote(&bin.to_string_lossy())
        )).unwrap();
        let output = Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "process_manager::tests::shell_profile_child",
                "--ignored",
                "--nocapture",
            ])
            .env("SHELL", "/bin/zsh")
            .env("ZDOTDIR", &root)
            .env("ACTION_TEST_CWD", &cwd)
            .env("PATH", "/usr/bin:/bin")
            .output()
            .unwrap();
        let _ = fs::remove_dir_all(&root);
        assert!(
            output.status.success(),
            "{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    }

    #[test]
    #[ignore = "subprocess helper"]
    fn shell_profile_child() {
        let cwd = PathBuf::from(std::env::var("ACTION_TEST_CWD").unwrap());
        let output = spawn_action_command(
            "php; profile_tool; printf '%s\\n' \"$ACTION_PROFILE\"; pwd",
            &cwd,
        )
        .unwrap()
        .wait_with_output()
        .unwrap();
        let text = String::from_utf8_lossy(&output.stdout);
        assert!(output.status.success(), "{text}");
        assert!(text.contains("selected-php"), "{text}");
        assert!(text.contains("profile-function"), "{text}");
        assert!(text.contains("loaded"), "{text}");
        assert!(text.contains(&*cwd.to_string_lossy()), "{text}");
    }

    #[test]
    fn burst_output_is_batched_and_pending_memory_is_bounded() {
        let events = Arc::new(Mutex::new(Vec::new()));
        let captured = Arc::clone(&events);
        let pm = ProcessManager::new(Arc::new(move |event| captured.lock().unwrap().push(event)));
        for _ in 0..1024 {
            pm.queue_output(1, 1, &"✓".repeat(1024));
        }
        assert!(
            events.lock().unwrap().is_empty(),
            "pipe readers must not flood IPC"
        );
        assert!(
            pm.inner.output_queue.lock().unwrap()["1:1"].pending.len() <= MAX_PENDING_OUTPUT_BYTES
        );
        pm.flush_output(1, 1, true);
        let captured = events.lock().unwrap();
        assert_eq!(captured.len(), 1);
        let text = captured[0].output.as_ref().unwrap();
        assert!(text.starts_with("[Live output truncated;"));
        assert!(text.ends_with('✓'));
    }

    #[test]
    fn close_action_wait_uses_exit_status_instead_of_log_text() {
        let pm = ProcessManager::new(Arc::new(|_| {}));
        let timeout = Duration::from_secs(10);
        assert_eq!(
            pm.run_action_and_wait(
                1,
                901,
                "printf '[Process exited with code is only text\\n'; sleep 1",
                &std::env::temp_dir(),
                None,
                timeout,
            ),
            Ok(0),
        );
        assert_eq!(
            pm.run_action_and_wait(
                1,
                901,
                "exit 7",
                &std::env::temp_dir(),
                None,
                timeout,
            ),
            Err("Process exited with code 7.".into()),
        );
    }

    #[test]
    fn idle_server_delivers_output_without_waiting_for_another_chunk() {
        for voice_active in [false, true] {
            let (tx, rx) = std::sync::mpsc::channel();
            let pm = ProcessManager::new(Arc::new(move |event| {
                let _ = tx.send(event);
            }));
            pm.set_voice_session_active(voice_active);
            pm.run_action(
                1,
                5,
                "printf 'server-ready\\n'; sleep 30",
                &std::env::temp_dir(),
                true,
                None,
            )
            .unwrap();
            let deadline = Instant::now() + Duration::from_secs(5);
            let mut delivered = false;
            while let Ok(event) =
                rx.recv_timeout(deadline.saturating_duration_since(Instant::now()))
            {
                if event
                    .output
                    .as_deref()
                    .is_some_and(|text| text.contains("server-ready"))
                {
                    delivered = true;
                    break;
                }
            }
            let still_running = pm.is_action_running(1, 5);
            pm.stop_action(1, 5).unwrap();
            assert!(
                delivered && still_running,
                "output must arrive while server is idle, voice={voice_active}"
            );
        }
    }

    #[test]
    fn child_environment_drops_parent_node_context() {
        // Run the assertion in a separate process so other tests' environments stay intact.
        let output = Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "process_manager::tests::environment_child",
                "--ignored",
            ])
            .env("NODE_PATH", "/wrong/project/node_modules")
            .env("npm_config_prefix", "/wrong/project")
            .env("INIT_CWD", "/wrong/project")
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stdout)
        );
    }

    #[test]
    #[ignore = "subprocess helper"]
    fn environment_child() {
        let child = spawn_logged_command("/usr/bin/env", &[], &std::env::temp_dir()).unwrap();
        let output = child.wait_with_output().unwrap();
        let env = String::from_utf8_lossy(&output.stdout);
        for prefix in ["NODE_PATH=", "npm_config_prefix=", "INIT_CWD="] {
            assert!(!env.lines().any(|line| line.starts_with(prefix)), "{env}");
        }
        assert!(env.contains("NODE_OPTIONS=--dns-result-order=ipv4first"));
    }

    #[test]
    fn stale_run_cannot_modify_or_finish_replacement() {
        let pm = manager();
        let child = spawn_logged_command("/bin/sleep", &["30"], &std::env::temp_dir()).unwrap();
        pm.inner.running.lock().unwrap().insert(
            "1:1".into(),
            RunningEntry {
                run_id: 2,
                child,
                project_id: 1,
                action_id: 1,
                preview_url: None,
                output_buffer: String::new(),
                probe_started: false,
                readers_remaining: Arc::new(AtomicUsize::new(0)),
            },
        );
        pm.handle_output("1:1", 1, 1, 1, "old output http://localhost:3000");
        assert!(pm.wait_for_child("1:1", 1).is_none());
        pm.finish_run("1:1", 1, 1, 1, Ok(0));
        assert!(pm.is_action_running(1, 1));
        assert_eq!(pm.get_action_output(1, 1).0, "");
        pm.stop_action(1, 1).unwrap();
    }

    #[test]
    fn canceled_readiness_probe_does_not_report_open_port() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        assert!(!wait_for_preview_url(&url, || false));
        assert!(wait_for_preview_url(&url, || true));
    }

    #[test]
    fn readiness_probe_waits_for_late_listener() {
        let reserved = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = reserved.local_addr().unwrap();
        drop(reserved);
        let current = Arc::new(AtomicBool::new(true));
        let probe_current = Arc::clone(&current);
        let (sender, receiver) = std::sync::mpsc::channel();
        let probe = thread::spawn(move || {
            let ready = wait_for_preview_url(&format!("http://{addr}"), || {
                probe_current.load(Ordering::SeqCst)
            });
            sender.send(ready).unwrap();
        });
        thread::sleep(Duration::from_millis(100));
        let listener = std::net::TcpListener::bind(addr).unwrap();
        let ready = receiver.recv_timeout(Duration::from_secs(5));
        current.store(false, Ordering::SeqCst);
        probe.join().unwrap();
        assert!(ready.unwrap());
        drop(listener);
    }

    #[test]
    fn readiness_probe_stops_when_run_ends() {
        let reserved = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", reserved.local_addr().unwrap());
        drop(reserved);
        let checks = AtomicUsize::new(0);
        assert!(!wait_for_preview_url(&url, || {
            checks.fetch_add(1, Ordering::SeqCst) == 0
        }));
        assert_eq!(checks.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn starting_action_leaves_existing_listener_alive() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let pm = manager();
        let error = pm
            .run_action(
                1,
                2,
                "sleep 30",
                &std::env::temp_dir(),
                true,
                Some(format!("http://127.0.0.1:{port}")),
            )
            .unwrap_err();
        assert!(error.contains("already in use"));
        assert!(port_is_open("127.0.0.1", port));
        let output = pm.get_action_output(1, 2).0;
        assert!(
            output.contains("already in use"),
            "port conflict should be stored for the logs modal, got {output:?}"
        );
    }

    #[test]
    fn failed_action_keeps_stderr_in_logs() {
        let pm = manager();
        pm.run_action(
            1,
            3,
            "echo 'port is taken' >&2; exit 1",
            &std::env::temp_dir(),
            false,
            None,
        )
        .unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        while pm.is_action_running(1, 3) && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(!pm.is_action_running(1, 3));
        let output = pm.get_action_output(1, 3).0;
        assert!(
            output.contains("port is taken"),
            "stderr from a fast failure should stay in the logs, got {output:?}"
        );
        assert!(output.contains("exited with code 1"), "{output}");
    }

    #[test]
    fn colored_dev_urls_keep_their_port() {
        assert_eq!(
            extract_dev_url("Local: \u{1b}[36mhttp://localhost:4321\u{1b}[0m\n"),
            Some("http://localhost:4321/".into())
        );
        assert_eq!(
            extract_dev_url("http://[::1]:3001"),
            Some("http://localhost:3001/".into())
        );
        assert_eq!(extract_dev_url("https://example.com:3000/localhost"), None);
    }

    #[test]
    fn unicode_output_truncation_does_not_panic() {
        let pm = manager();
        pm.store_completed("test", &"✓".repeat(MAX_ACTION_OUTPUT_CHARS));
        let output = pm.inner.completed_output.lock().unwrap();
        assert!(output["test"].len() <= MAX_ACTION_OUTPUT_CHARS);
        assert!(output["test"].ends_with('✓'));
    }
}
