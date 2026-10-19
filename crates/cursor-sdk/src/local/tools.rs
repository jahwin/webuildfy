use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use crate::error::SdkError;

const MAX_READ_BYTES: u64 = 512 * 1024;
const MAX_GREP_BYTES: usize = 256 * 1024;
const MAX_GLOB_MATCHES: usize = 400;

#[derive(Debug, Clone)]
pub struct EditReplacement {
    pub old_text: String,
    pub new_text: String,
}

pub fn resolve_in_workspace(workspace: &Path, relative: &str) -> Result<PathBuf, SdkError> {
    let path = PathBuf::from(relative);
    let resolved = if path.is_absolute() {
        path
    } else {
        workspace.join(path)
    };
    // Resolve the nearest existing ancestor too: a new file can contain `..`
    // or be below a symlink even though canonicalize(new_file) fails.
    let mut ancestor = resolved.as_path();
    let mut suffix = Vec::new();
    let base = loop {
        match std::fs::canonicalize(ancestor) {
            Ok(base) => break base,
            Err(_) => {
                let component = ancestor
                    .components()
                    .next_back()
                    .ok_or_else(|| SdkError::Agent("Cannot resolve workspace path.".into()))?;
                suffix.push(component.as_os_str().to_owned());
                ancestor = ancestor
                    .parent()
                    .ok_or_else(|| SdkError::Agent("Cannot resolve workspace path.".into()))?;
            }
        }
    };
    let mut canonical = base;
    for part in suffix.into_iter().rev() {
        if part == ".." {
            canonical.pop();
        } else if part != "." {
            canonical.push(part);
        }
    }
    let workspace_canonical =
        std::fs::canonicalize(workspace).unwrap_or_else(|_| workspace.to_path_buf());
    if !canonical.starts_with(&workspace_canonical) {
        return Err(SdkError::Agent(format!(
            "Path escapes workspace: {}",
            canonical.display()
        )));
    }
    Ok(canonical)
}

pub fn run_shell_with_options(
    workspace: &Path,
    command: &str,
    timeout: Duration,
    cancel: &AtomicBool,
) -> (String, String, i32) {
    let mut process = Command::new("/bin/sh");
    process
        .arg("-lc")
        .arg(command)
        .current_dir(workspace)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        process.process_group(0);
    }
    let mut child = match process.spawn() {
        Ok(child) => child,
        Err(error) => return (String::new(), error.to_string(), 1),
    };
    fn capture(mut pipe: impl Read + Send + 'static, limit: usize) -> thread::JoinHandle<String> {
        thread::spawn(move || {
            let mut captured = Vec::new();
            let mut chunk = [0; 8192];
            loop {
                match pipe.read(&mut chunk) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        let keep = n.min(limit.saturating_sub(captured.len()));
                        captured.extend_from_slice(&chunk[..keep]);
                    }
                }
            }
            String::from_utf8_lossy(&captured).into_owned()
        })
    }
    // Drain both pipes while waiting. Waiting first deadlocks once a command
    // fills either OS pipe (e.g. a normal build with lots of output).
    let stdout = capture(child.stdout.take().expect("piped stdout"), MAX_GREP_BYTES);
    let stderr = capture(child.stderr.take().expect("piped stderr"), 64 * 1024);
    let started = Instant::now();
    let mut failure = None;
    let code = loop {
        if cancel.load(Ordering::Relaxed) || started.elapsed() >= timeout {
            #[cfg(unix)]
            unsafe {
                libc::kill(-(child.id() as i32), libc::SIGKILL);
            }
            let _ = child.kill();
            let _ = child.wait();
            let cancelled = cancel.load(Ordering::Relaxed);
            failure = Some(
                if cancelled {
                    "command cancelled"
                } else {
                    "command timed out"
                }
                .to_string(),
            );
            break if cancelled { 130 } else { 124 };
        }
        match child.try_wait() {
            Ok(Some(status)) => break status.code().unwrap_or(1),
            Ok(None) => thread::sleep(Duration::from_millis(15)),
            Err(error) => {
                failure = Some(error.to_string());
                let _ = child.kill();
                let _ = child.wait();
                break 1;
            }
        }
    };
    let stdout = stdout.join().unwrap_or_default();
    let mut stderr = stderr.join().unwrap_or_default();
    if let Some(message) = failure {
        stderr.push_str(&message);
    }
    (stdout, stderr, code)
}

pub fn read_file(workspace: &Path, path: &str) -> Result<String, SdkError> {
    let resolved = resolve_in_workspace(workspace, path)?;
    let file = File::open(&resolved).map_err(|error| SdkError::Agent(error.to_string()))?;
    let len = file.metadata().map(|meta| meta.len()).unwrap_or(0);
    let mut limited = file.take(MAX_READ_BYTES);
    let mut content = String::new();
    limited
        .read_to_string(&mut content)
        .map_err(|error| SdkError::Agent(error.to_string()))?;
    if len > MAX_READ_BYTES {
        content.push_str("\n…[truncated]");
    }
    Ok(content)
}

pub fn write_file(workspace: &Path, path: &str, content: &str) -> Result<(), SdkError> {
    let resolved = resolve_in_workspace(workspace, path)?;
    if let Some(parent) = resolved.parent() {
        std::fs::create_dir_all(parent).map_err(|error| SdkError::Agent(error.to_string()))?;
    }
    std::fs::write(resolved, content).map_err(|error| SdkError::Agent(error.to_string()))
}

pub fn delete_path(workspace: &Path, path: &str) -> Result<(String, u64), SdkError> {
    let resolved = resolve_in_workspace(workspace, path)?;
    let meta = std::fs::metadata(&resolved).map_err(|error| SdkError::Agent(error.to_string()))?;
    if !meta.is_file() {
        return Err(SdkError::Agent("not a file".into()));
    }
    let size = meta.len();
    let prev = read_file(workspace, path).unwrap_or_default();
    std::fs::remove_file(&resolved).map_err(|error| SdkError::Agent(error.to_string()))?;
    Ok((prev, size))
}

pub fn grep_workspace(
    workspace: &Path,
    pattern: &str,
    path: Option<&str>,
    glob: Option<&str>,
) -> Result<String, SdkError> {
    let mut cmd = Command::new("rg");
    cmd.arg("--with-filename")
        .arg("--line-number")
        .arg("--color=never")
        .arg("--max-columns")
        .arg("240")
        .arg("--max-filesize")
        .arg("1M")
        .arg("-m")
        .arg("200")
        .arg("--regexp")
        .arg(pattern);
    if let Some(g) = glob {
        cmd.arg("--glob").arg(g);
    }
    let search_root = match path {
        Some(p) => resolve_in_workspace(workspace, p)?,
        None => workspace.to_path_buf(),
    };
    cmd.current_dir(workspace).arg("--").arg(search_root);
    let output = cmd
        .output()
        .map_err(|error| SdkError::Agent(error.to_string()))?;
    if output.status.success() || output.status.code() == Some(1) {
        Ok(clip_text(
            &String::from_utf8_lossy(&output.stdout),
            MAX_GREP_BYTES,
        ))
    } else {
        Err(SdkError::Agent(format!(
            "{}",
            String::from_utf8_lossy(&output.stderr)
        )))
    }
}

pub fn glob_files(
    workspace: &Path,
    pattern: &str,
    target_dir: Option<&str>,
) -> Result<String, SdkError> {
    let root = match target_dir {
        Some(dir) => resolve_in_workspace(workspace, dir)?,
        None => workspace.to_path_buf(),
    };
    let output = Command::new("rg")
        .args([
            "--files",
            "--hidden",
            "--iglob",
            "!**/.git/**",
            "--iglob",
            "!**/node_modules/**",
            "--iglob",
            "!**/target/**",
            "--glob",
            pattern,
        ])
        .current_dir(&root)
        .output();
    if let Ok(output) = output {
        if output.status.success() || output.status.code() == Some(1) {
            let text = String::from_utf8_lossy(&output.stdout);
            let clipped: String = text
                .lines()
                .take(MAX_GLOB_MATCHES)
                .collect::<Vec<_>>()
                .join("\n");
            if !clipped.is_empty() || pattern != "**/*" {
                return Ok(clipped);
            }
        }
    }
    let mut matches = Vec::new();
    collect_glob(&root, workspace, pattern, &mut matches)?;
    matches.truncate(MAX_GLOB_MATCHES);
    matches.sort();
    Ok(matches.join("\n"))
}

fn collect_glob(
    dir: &Path,
    workspace: &Path,
    pattern: &str,
    out: &mut Vec<String>,
) -> Result<(), SdkError> {
    let entries = std::fs::read_dir(dir).map_err(|error| SdkError::Agent(error.to_string()))?;
    for entry in entries {
        let entry = entry.map_err(|error| SdkError::Agent(error.to_string()))?;
        let path = entry.path();
        if path.is_dir() {
            if should_skip_dir(&path) {
                continue;
            }
            if out.len() >= MAX_GLOB_MATCHES {
                return Ok(());
            }
            collect_glob(&path, workspace, pattern, out)?;
        } else if out.len() < MAX_GLOB_MATCHES
            && simple_glob_match(pattern, &entry.file_name().to_string_lossy())
        {
            if let Ok(rel) = path.strip_prefix(workspace) {
                out.push(rel.to_string_lossy().into_owned());
            }
        }
    }
    Ok(())
}

fn should_skip_dir(path: &Path) -> bool {
    path.file_name()
        .and_then(|n| n.to_str())
        .is_some_and(|n| matches!(n, ".git" | "node_modules" | "target"))
}

fn simple_glob_match(pattern: &str, name: &str) -> bool {
    if pattern == "**/*" || pattern == "*" {
        return true;
    }
    if let Some(suffix) = pattern.strip_prefix('*') {
        return name.ends_with(suffix.trim_start_matches('*'));
    }
    if let Some(prefix) = pattern.strip_suffix('*') {
        return name.starts_with(prefix);
    }
    name == pattern
}

pub fn list_directory(workspace: &Path, path: &str) -> Result<Vec<String>, SdkError> {
    let resolved = resolve_in_workspace(workspace, path)?;
    let mut names = Vec::new();
    for entry in std::fs::read_dir(resolved).map_err(|e| SdkError::Agent(e.to_string()))? {
        let entry = entry.map_err(|e| SdkError::Agent(e.to_string()))?;
        names.push(entry.file_name().to_string_lossy().into_owned());
    }
    names.sort();
    Ok(names)
}

pub fn apply_edits(
    workspace: &Path,
    path: &str,
    edits: &[EditReplacement],
) -> Result<String, SdkError> {
    if edits.is_empty() {
        return Err(SdkError::Agent(
            "edit requires at least one replacement".into(),
        ));
    }
    let mut content = read_file(workspace, path)?;
    for edit in edits {
        if edit.old_text.is_empty() {
            return Err(SdkError::Agent("edit old_text must not be empty".into()));
        }
        let count = content.matches(&edit.old_text).count();
        if count != 1 {
            return Err(SdkError::Agent(format!(
                "edit old_text must appear exactly once (found {count})"
            )));
        }
        content = content.replacen(&edit.old_text, &edit.new_text, 1);
    }
    write_file(workspace, path, &content)?;
    Ok(content)
}

fn clip_text(text: &str, max_bytes: usize) -> String {
    if text.len() <= max_bytes {
        return text.to_string();
    }
    let mut end = max_bytes;
    while !text.is_char_boundary(end) && end > 0 {
        end -= 1;
    }
    format!("{}\n…[truncated]", &text[..end])
}

pub fn web_fetch(url: &str) -> Result<(String, u32, String), SdkError> {
    let agent = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(8))
        .timeout_read(Duration::from_secs(12))
        .build();
    let response = agent
        .get(url)
        .set("User-Agent", "cursor-sdk-rust/0.1")
        .call()
        .map_err(|error| SdkError::Transport(error.to_string()))?;
    let status = response.status();
    let content_type = response
        .header("content-type")
        .unwrap_or("text/plain")
        .to_string();
    let mut body = Vec::new();
    response
        .into_reader()
        .take(MAX_READ_BYTES + 1)
        .read_to_end(&mut body)
        .map_err(|error| SdkError::Transport(error.to_string()))?;
    let truncated = clip_text(&String::from_utf8_lossy(&body), MAX_READ_BYTES as usize);
    Ok((truncated, status as u32, content_type))
}

pub fn parse_edit_replacements(data: &[u8]) -> Vec<EditReplacement> {
    use super::proto::parse_proto_fields;
    let mut edits = Vec::new();
    for field in parse_proto_fields(data) {
        if field.field_number == 2 && field.wire_type == 2 {
            if let Some(bytes) = field.bytes_value {
                let inner = parse_proto_fields(&bytes);
                let old = inner
                    .iter()
                    .find(|f| f.field_number == 1)
                    .and_then(|f| f.bytes_value.as_ref())
                    .and_then(|b| String::from_utf8(b.clone()).ok())
                    .unwrap_or_default();
                let new = inner
                    .iter()
                    .find(|f| f.field_number == 2)
                    .and_then(|f| f.bytes_value.as_ref())
                    .and_then(|b| String::from_utf8(b.clone()).ok())
                    .unwrap_or_default();
                if !old.is_empty() {
                    edits.push(EditReplacement {
                        old_text: old,
                        new_text: new,
                    });
                }
            }
        }
    }
    edits
}

#[cfg(test)]
mod tests {
    use super::*;

    fn workspace() -> PathBuf {
        let path = std::env::temp_dir().join(format!("cursor-tools-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&path).unwrap();
        path
    }

    #[test]
    fn new_files_cannot_escape_through_parent_components_or_symlinks() {
        let root = workspace();
        assert!(resolve_in_workspace(&root, "new/../../escaped.txt").is_err());
        assert!(resolve_in_workspace(&root, "new/../valid.txt").is_ok());
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(std::env::temp_dir(), root.join("outside")).unwrap();
            assert!(resolve_in_workspace(&root, "outside/new.txt").is_err());
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn shell_drains_large_stdout_and_stderr_without_deadlocking() {
        let root = workspace();
        let (stdout, stderr, code) = run_shell_with_options(
            &root,
            "head -c 200000 /dev/zero | tr '\\0' x; head -c 100000 /dev/zero | tr '\\0' y >&2",
            Duration::from_secs(5),
            &AtomicBool::new(false),
        );
        assert_eq!(code, 0, "{stderr}");
        assert_eq!(stdout.len(), 200000);
        assert_eq!(stderr.len(), 64 * 1024);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn shell_timeout_kills_children_and_cancellation_is_reported() {
        let root = workspace();
        let started = Instant::now();
        let (_, _, code) = run_shell_with_options(
            &root,
            "sleep 30",
            Duration::from_millis(100),
            &AtomicBool::new(false),
        );
        assert_eq!(code, 124);
        assert!(started.elapsed() < Duration::from_secs(3));
        let (_, _, code) = run_shell_with_options(
            &root,
            "sleep 30",
            Duration::from_secs(30),
            &AtomicBool::new(true),
        );
        assert_eq!(code, 130);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn grep_handles_patterns_starting_with_dash() {
        let root = workspace();
        write_file(&root, "a.txt", "--needle\n").unwrap();
        let result = grep_workspace(&root, "--needle", None, None).unwrap();
        assert!(result.contains("a.txt:1:--needle"));
        std::fs::remove_dir_all(root).unwrap();
    }
}
