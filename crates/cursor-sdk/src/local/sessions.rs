//! Reconnectable shell client. The supervisor owns PTYs independently of SDK hosts.
use crate::error::SdkError;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;

pub struct Sessions {
    pub directory: PathBuf,
}
impl Sessions {
    pub fn new(directory: PathBuf) -> Arc<Self> {
        let _ = std::fs::create_dir_all(&directory);
        Arc::new(Self {
            directory: directory.canonicalize().unwrap_or(directory),
        })
    }
    #[cfg(unix)]
    fn request(&self, body: Value, start: bool) -> Result<Value, SdkError> {
        use std::os::unix::{net::UnixStream, process::CommandExt};
        let socket = socket_path(&self.directory)?;
        let connect = || UnixStream::connect(&socket);
        let mut stream = match connect() {
            Ok(s) => s,
            Err(_) if start => {
                let exe = supervisor_exe()?;
                let mut command = std::process::Command::new(exe);
                command
                    .arg(&self.directory)
                    .stdin(std::process::Stdio::null())
                    .stdout(std::process::Stdio::null())
                    .stderr(std::process::Stdio::null());
                unsafe {
                    command.pre_exec(|| {
                        if libc::setsid() == -1 {
                            return Err(std::io::Error::last_os_error());
                        }
                        Ok(())
                    });
                }
                let mut child = command.spawn()?;
                // Reap the daemon if it exits while this host remains alive.
                std::thread::spawn(move || {
                    let _ = child.wait();
                });
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
                loop {
                    if let Ok(s) = connect() {
                        break s;
                    }
                    if std::time::Instant::now() >= deadline {
                        return Err(SdkError::Agent("Shell supervisor did not start".into()));
                    }
                    std::thread::sleep(std::time::Duration::from_millis(10));
                }
            }
            Err(e) => return Err(e.into()),
        };
        stream.set_read_timeout(Some(std::time::Duration::from_secs(5)))?;
        stream.set_write_timeout(Some(std::time::Duration::from_secs(5)))?;
        let bytes = serde_json::to_vec(&body)?;
        stream.write_all(&(bytes.len() as u32).to_be_bytes())?;
        stream.write_all(&bytes)?;
        let value = read_packet(&mut stream)?;
        if let Some(e) = value["error"].as_str() {
            return Err(SdkError::Agent(e.into()));
        }
        Ok(value["result"].clone())
    }
    #[cfg(not(unix))]
    fn request(&self, _: Value, _: bool) -> Result<Value, SdkError> {
        Err(SdkError::Configuration(
            "Persistent PTY sessions require Unix".into(),
        ))
    }
    pub fn spawn(
        &self,
        command: &str,
        cwd: &Path,
        tool: &str,
        background: bool,
    ) -> Result<u32, SdkError> {
        let v = self.request(
            json!({"op":"spawn","command":super::shell_env::session_command(command),"displayCommand":command,"cwd":cwd,"tool":tool,"background":background}),
            true,
        )?;
        v.as_u64()
            .and_then(|v| v.try_into().ok())
            .ok_or_else(|| SdkError::Agent("Invalid shell ID".into()))
    }
    pub fn snapshot(&self, id: u32) -> Result<Value, SdkError> {
        self.request(json!({"op":"snapshot","id":id}), false)
    }
    pub fn write(&self, id: u32, chars: &str) -> Result<usize, SdkError> {
        Ok(self
            .request(json!({"op":"write","id":id,"chars":chars}), false)?
            .as_u64()
            .unwrap_or(0) as usize)
    }
    pub fn resize(&self, id: u32, rows: u16, cols: u16) -> Result<(), SdkError> {
        self.request(
            json!({"op":"resize","id":id,"rows":rows,"cols":cols}),
            false,
        )
        .map(|_| ())
    }
    pub fn background(&self, tool: &str) -> Result<u32, SdkError> {
        Ok(self
            .request(json!({"op":"background","tool":tool}), false)?
            .as_u64()
            .unwrap_or(0) as u32)
    }
    pub fn terminate(&self, id: u32) -> Result<(), SdkError> {
        self.request(json!({"op":"terminate","id":id}), false)
            .map(|_| ())
    }
    pub fn list(&self) -> Result<Value, SdkError> {
        #[cfg(unix)]
        if !socket_path(&self.directory)?.exists() {
            return Ok(json!([]));
        }
        self.request(json!({"op":"list"}), false)
    }

    pub fn stop_all(&self) {
        let _ = self.request(json!({"op":"stopAll"}), false);
    }
    pub fn stop_foreground(&self) {
        let _ = self.request(json!({"op":"stopForeground"}), false);
    }
}
#[cfg(unix)]
pub(super) fn socket_path(directory: &Path) -> Result<PathBuf, SdkError> {
    use std::os::unix::fs::{DirBuilderExt, MetadataExt};
    let base = std::env::temp_dir().join(format!("cursor-pty-{}", unsafe { libc::getuid() }));
    match std::fs::DirBuilder::new().mode(0o700).create(&base) {
        Ok(()) => (),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => (),
        Err(e) => return Err(e.into()),
    }
    let meta = std::fs::symlink_metadata(&base)?;
    if !meta.is_dir() || meta.uid() != unsafe { libc::getuid() } || meta.mode() & 0o077 != 0 {
        return Err(SdkError::Configuration(
            "Shell socket directory must be private and owned by this user".into(),
        ));
    }
    Ok(base.join(format!(
        "{}.sock",
        &hex::encode(Sha256::digest(directory.as_os_str().as_encoded_bytes()))[..32]
    )))
}
#[cfg(unix)]
fn supervisor_exe() -> Result<PathBuf, SdkError> {
    if let Some(path) = std::env::var_os("CURSOR_SHELL_SUPERVISOR") {
        return Ok(path.into());
    }
    let exe = std::env::current_exe()?;
    let parent = exe.parent().unwrap_or(Path::new("."));
    for dir in [parent, parent.parent().unwrap_or(parent)] {
        let path = dir.join("cursor-shell-supervisor");
        if path.is_file() {
            return Ok(path);
        }
    }
    Err(SdkError::Configuration("cursor-shell-supervisor must be installed next to the host executable (or set CURSOR_SHELL_SUPERVISOR)".into()))
}
#[cfg(unix)]
pub(super) fn read_packet(stream: &mut impl Read) -> Result<Value, SdkError> {
    let mut size = [0; 4];
    stream.read_exact(&mut size)?;
    let size = u32::from_be_bytes(size) as usize;
    if size > 4 * 1024 * 1024 {
        return Err(SdkError::Agent("Shell request exceeds size limit".into()));
    }
    let mut body = vec![0; size];
    stream.read_exact(&mut body)?;
    Ok(serde_json::from_slice(&body)?)
}
