//! Private Unix socket service. A detached process retains controlling terminals,
//! input handles and exit status when the application/SDK client restarts.
use super::sessions::{read_packet, socket_path};
use crate::error::SdkError;
use base64::Engine;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::{fs::PermissionsExt, net::UnixListener, process::CommandExt};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{
    atomic::{AtomicBool, AtomicU32, Ordering},
    Arc, Mutex,
};
struct Capture {
    combined: Vec<u8>,
    stdout: Vec<u8>,
    stderr: Vec<u8>,
    stdout_bytes: u64,
    stderr_bytes: u64,
}
struct Shell {
    child: Mutex<Child>,
    input: Mutex<File>,
    error_terminal: File,
    output: Arc<Mutex<Capture>>,
    drained: Arc<AtomicU32>,
    command: String,
    cwd: PathBuf,
    tool: String,
    background: AtomicBool,
}
struct Service {
    directory: PathBuf,
    next: u32,
    shells: BTreeMap<u32, Arc<Shell>>,
}
fn pty() -> std::io::Result<(File, File)> {
    let (mut master, mut slave) = (0, 0);
    let mut size = libc::winsize {
        ws_row: 24,
        ws_col: 80,
        ws_xpixel: 0,
        ws_ypixel: 0,
    };
    if unsafe {
        libc::openpty(
            &mut master,
            &mut slave,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut size,
        )
    } != 0
    {
        return Err(std::io::Error::last_os_error());
    }
    let (master, slave) = unsafe { (File::from_raw_fd(master), File::from_raw_fd(slave)) };
    let mut term = std::mem::MaybeUninit::<libc::termios>::uninit();
    if unsafe { libc::tcgetattr(slave.as_raw_fd(), term.as_mut_ptr()) } == 0 {
        let mut term = unsafe { term.assume_init() };
        term.c_lflag &= !libc::ECHO;
        term.c_oflag &= !libc::ONLCR;
        if unsafe { libc::tcsetattr(slave.as_raw_fd(), libc::TCSANOW, &term) } != 0 {
            return Err(std::io::Error::last_os_error());
        }
    }
    for fd in [master.as_raw_fd(), slave.as_raw_fd()] {
        unsafe {
            libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
        }
    }
    Ok((master, slave))
}
fn bounded(out: &mut Vec<u8>, bytes: &[u8]) {
    out.extend_from_slice(bytes);
    if out.len() > 512 * 1024 {
        out.drain(..out.len() - 512 * 1024);
    }
}
fn drain(
    mut reader: File,
    output: Arc<Mutex<Capture>>,
    mut log: File,
    mut combined: File,
    stderr: bool,
    drained: Arc<AtomicU32>,
) {
    std::thread::spawn(move || {
        let mut bytes = [0; 8192];
        while let Ok(n) = reader.read(&mut bytes) {
            if n == 0 {
                break;
            }
            let b = &bytes[..n];
            let mut out = output.lock().expect("capture");
            bounded(&mut out.combined, b);
            if stderr {
                bounded(&mut out.stderr, b);
                out.stderr_bytes += n as u64;
            } else {
                bounded(&mut out.stdout, b);
                out.stdout_bytes += n as u64;
            }
            // Serialize combined log writes with the capture ordering. Individual streams
            // have separate logs and monotonic byte cursors, even after ring truncation.
            for file in [&mut log, &mut combined] {
                if file.metadata().is_ok_and(|m| m.len() < 8 * 1024 * 1024) {
                    let _ = file.write_all(b);
                }
            }
        }
        drained.fetch_add(1, Ordering::Release);
    });
}
impl Service {
    fn spawn(&mut self, b: &Value) -> Result<Value, SdkError> {
        let command = b["command"]
            .as_str()
            .ok_or_else(|| SdkError::Configuration("Missing command".into()))?;
        let cwd = PathBuf::from(
            b["cwd"]
                .as_str()
                .ok_or_else(|| SdkError::Configuration("Missing working directory".into()))?,
        )
        .canonicalize()?;
        let id = self.next;
        self.next = self
            .next
            .checked_add(1)
            .ok_or_else(|| SdkError::Agent("Shell IDs exhausted".into()))?;
        let (master, slave) = pty()?;
        let (error_master, error_slave) = pty()?;
        let mut process = Command::new("/bin/sh");
        process
            .args(["-lc", command])
            .current_dir(&cwd)
            .env("TERM", "xterm-256color")
            .stdin(Stdio::from(slave.try_clone()?))
            .stdout(Stdio::from(slave))
            .stderr(Stdio::from(error_slave));
        unsafe {
            process.pre_exec(|| {
                if libc::setsid() == -1 || libc::ioctl(0, libc::TIOCSCTTY as _, 0) == -1 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
        let log = |suffix: &str| -> std::io::Result<File> {
            use std::os::unix::fs::OpenOptionsExt;
            std::fs::OpenOptions::new()
                .append(true)
                .create(true)
                .mode(0o600)
                .open(self.directory.join(format!("{id}{suffix}.txt")))
        };
        let stdout_log = log(".stdout")?;
        let stderr_log = log(".stderr")?;
        let combined = log("")?;
        let child = process.spawn()?;
        let output = Arc::new(Mutex::new(Capture {
            combined: Vec::new(),
            stdout: Vec::new(),
            stderr: Vec::new(),
            stdout_bytes: 0,
            stderr_bytes: 0,
        }));
        let drained = Arc::new(AtomicU32::new(0));
        drain(
            master.try_clone()?,
            output.clone(),
            stdout_log,
            combined.try_clone()?,
            false,
            drained.clone(),
        );
        drain(
            error_master.try_clone()?,
            output.clone(),
            stderr_log,
            combined,
            true,
            drained.clone(),
        );
        self.shells.insert(
            id,
            Arc::new(Shell {
                child: Mutex::new(child),
                input: Mutex::new(master),
                error_terminal: error_master,
                output,
                drained,
                command: command.into(),
                cwd,
                tool: b["tool"].as_str().unwrap_or("").into(),
                background: AtomicBool::new(b["background"] == true),
            }),
        );
        Ok(json!(id))
    }
    fn get(&self, id: u32) -> Result<&Arc<Shell>, SdkError> {
        self.shells
            .get(&id)
            .ok_or_else(|| SdkError::Agent(format!("Unknown shell session {id}")))
    }
    fn snapshot(&self, id: u32) -> Result<Value, SdkError> {
        let s = self.get(id)?;
        let mut c = s.child.lock().expect("child");
        let status = c.try_wait()?;
        if status.is_some() {
            let until = std::time::Instant::now() + std::time::Duration::from_millis(100);
            while s.drained.load(Ordering::Acquire) < 2 && std::time::Instant::now() < until {
                std::thread::sleep(std::time::Duration::from_millis(2));
            }
        }
        let out = s.output.lock().expect("output");
        Ok(
            json!({"shellId":id,"pid":c.id(),"supervisorPid":std::process::id(),"command":s.command,"workingDirectory":s.cwd,"running":status.is_none(),"exitCode":status.map(|v|v.code().unwrap_or(1)),"background":s.background.load(Ordering::Relaxed),"pty":true,"stdout":String::from_utf8_lossy(&out.stdout),"stderr":String::from_utf8_lossy(&out.stderr),"stdoutData":base64::engine::general_purpose::STANDARD.encode(&out.stdout),"stderrData":base64::engine::general_purpose::STANDARD.encode(&out.stderr),"stdoutBytes":out.stdout_bytes,"stderrBytes":out.stderr_bytes,"output":String::from_utf8_lossy(&out.combined),"outputPath":self.directory.join(format!("{id}.txt")),"stdoutPath":self.directory.join(format!("{id}.stdout.txt")),"stderrPath":self.directory.join(format!("{id}.stderr.txt"))}),
        )
    }
    fn terminate(&self, id: u32) -> Result<Value, SdkError> {
        let s = self.get(id)?;
        let mut c = s.child.lock().expect("child");
        if c.try_wait()?.is_none() {
            unsafe {
                libc::kill(-(c.id() as i32), libc::SIGKILL);
            }
            let _ = c.wait();
        }
        Ok(json!({}))
    }
    fn handle(&mut self, b: &Value) -> Result<Value, SdkError> {
        let id = b["id"].as_u64().unwrap_or(0) as u32;
        match b["op"].as_str().unwrap_or("") {
            "spawn" => self.spawn(b),
            "snapshot" => self.snapshot(id),
            "list" => Ok(json!(self
                .shells
                .keys()
                .filter_map(|id| self.snapshot(*id).ok())
                .collect::<Vec<_>>())),
            "write" => {
                let s = self.get(id)?;
                if s.child.lock().expect("child").try_wait()?.is_some() {
                    return Err(SdkError::Agent("Shell stdin is closed".into()));
                }
                let before = s.output.lock().expect("output").combined.len();
                s.input
                    .lock()
                    .expect("input")
                    .write_all(b["chars"].as_str().unwrap_or("").as_bytes())?;
                Ok(json!(before))
            }
            "resize" => {
                let s = self.get(id)?;
                let size = libc::winsize {
                    ws_row: b["rows"].as_u64().unwrap_or(24).clamp(1, 4096) as u16,
                    ws_col: b["cols"].as_u64().unwrap_or(80).clamp(1, 4096) as u16,
                    ws_xpixel: 0,
                    ws_ypixel: 0,
                };
                for fd in [
                    s.input.lock().expect("input").as_raw_fd(),
                    s.error_terminal.as_raw_fd(),
                ] {
                    if unsafe { libc::ioctl(fd, libc::TIOCSWINSZ, &size) } == -1 {
                        return Err(std::io::Error::last_os_error().into());
                    }
                }
                Ok(json!({}))
            }
            "background" => {
                for (id, s) in &self.shells {
                    if s.tool == b["tool"].as_str().unwrap_or("")
                        && s.child.lock().expect("child").try_wait()?.is_none()
                    {
                        s.background.store(true, Ordering::Relaxed);
                        return Ok(json!(id));
                    }
                }
                Err(SdkError::Agent(
                    "No foreground shell for this tool call".into(),
                ))
            }
            "terminate" => self.terminate(id),
            "stopAll" | "stopForeground" => {
                for (id, s) in &self.shells {
                    if b["op"] == "stopAll" || !s.background.load(Ordering::Relaxed) {
                        self.terminate(*id)?;
                    }
                }
                Ok(json!({}))
            }
            _ => Err(SdkError::Agent("Unknown shell operation".into())),
        }
    }
}
pub fn serve(directory: &Path) -> Result<(), SdkError> {
    std::fs::create_dir_all(directory)?;
    let directory = directory.canonicalize()?;
    let path = socket_path(&directory)?;
    // flock lives for the daemon lifetime; competing starters never remove a live socket.
    let lock = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(directory.join("supervisor.lock"))?;
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Ok(());
    }
    let _ = std::fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
    let next = std::fs::read_dir(&directory)?
        .filter_map(Result::ok)
        .filter_map(|entry| {
            entry
                .file_name()
                .to_str()?
                .split('.')
                .next()?
                .parse::<u32>()
                .ok()
        })
        .max()
        .unwrap_or(0)
        .saturating_add(1);
    let mut service = Service {
        directory,
        next,
        shells: BTreeMap::new(),
    };
    for stream in listener.incoming() {
        let mut stream = stream?;
        stream.set_read_timeout(Some(std::time::Duration::from_secs(5)))?;
        let mut stop = false;
        let result = read_packet(&mut stream).and_then(|b| {
            stop = b["op"] == "stopAll";
            service.handle(&b)
        });
        let value = match result {
            Ok(v) => json!({"result":v}),
            Err(e) => json!({"error":e.to_string()}),
        };
        let bytes = serde_json::to_vec(&value)?;
        let _ = stream
            .write_all(&(bytes.len() as u32).to_be_bytes())
            .and_then(|_| stream.write_all(&bytes));
        if stop {
            break;
        }
    }
    let _ = std::fs::remove_file(path);
    Ok(())
}
