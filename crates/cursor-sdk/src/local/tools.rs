use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{json, Value};

use crate::error::SdkError;

const MAX_READ_BYTES: u64 = 512 * 1024;
const MAX_GREP_BYTES: usize = 256 * 1024;
const MAX_GLOB_MATCHES: usize = 400;
/// The upstream ls tool lists the whole subtree but stops naming files once
/// this many characters of names have been emitted; deeper content is
/// summarised as per-directory extension counts instead.
const LS_NAME_BUDGET: usize = 2500;
const LS_MAX_FILES: usize = 20_000;

/// ripgrep is required by the grep, glob and ls tools. GUI hosts rarely carry
/// Homebrew or Cargo directories on PATH, so look in the usual places as well.
pub fn ripgrep_path() -> Option<&'static Path> {
    static RG: OnceLock<Option<PathBuf>> = OnceLock::new();
    RG.get_or_init(|| {
        if let Some(explicit) = std::env::var_os("CURSOR_RIPGREP_PATH") {
            let path = PathBuf::from(explicit);
            if path.is_file() {
                return Some(path);
            }
        }
        let mut candidates = Vec::new();
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() {
                candidates.push(dir.join("rg"));
            }
        }
        if let Some(path) = std::env::var_os("PATH") {
            for dir in std::env::split_paths(&path) {
                candidates.push(dir.join("rg"));
            }
        }
        for known in [
            "/opt/homebrew/bin/rg",
            "/usr/local/bin/rg",
            "/usr/bin/rg",
            "/snap/bin/rg",
        ] {
            candidates.push(PathBuf::from(known));
        }
        if let Some(home) = std::env::var_os("HOME") {
            let home = PathBuf::from(home);
            candidates.push(home.join(".cargo/bin/rg"));
            candidates.push(home.join(".local/bin/rg"));
        }
        for bundled in [
            "/Applications/Cursor.app/Contents/Resources/app/node_modules/@vscode/ripgrep/bin/rg",
            "/Applications/Visual Studio Code.app/Contents/Resources/app/node_modules/@vscode/ripgrep/bin/rg",
        ] {
            candidates.push(PathBuf::from(bundled));
        }
        candidates.into_iter().find(|path| path.is_file())
    })
    .as_deref()
}

fn ripgrep() -> Option<Command> {
    ripgrep_path().map(Command::new)
}

/// Runs a non-interactive helper (git, rg, grep) with bounded output and time.
pub fn capture_command(
    command: &mut Command,
    timeout: Duration,
    stdout_limit: usize,
) -> Result<(String, String, i32), SdkError> {
    command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = command
        .spawn()
        .map_err(|error| SdkError::Agent(error.to_string()))?;
    let stdout = capture_pipe(child.stdout.take().expect("piped stdout"), stdout_limit);
    let stderr = capture_pipe(child.stderr.take().expect("piped stderr"), 64 * 1024);
    let started = Instant::now();
    let code = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status.code().unwrap_or(1),
            Ok(None) if started.elapsed() >= timeout => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(SdkError::Agent("command timed out".into()));
            }
            Ok(None) => thread::sleep(Duration::from_millis(10)),
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(SdkError::Agent(error.to_string()));
            }
        }
    };
    Ok((
        stdout.join().unwrap_or_default(),
        stderr.join().unwrap_or_default(),
        code,
    ))
}

fn capture_pipe(mut pipe: impl Read + Send + 'static, limit: usize) -> thread::JoinHandle<String> {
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
    let search_root = match path {
        Some(p) => resolve_in_workspace(workspace, p)?,
        None => workspace.to_path_buf(),
    };
    let mut cmd = match ripgrep() {
        Some(mut cmd) => {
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
            cmd
        }
        None => {
            // System grep keeps the tool working on hosts without ripgrep.
            let mut cmd = Command::new("grep");
            cmd.args(["-rnIE", "--color=never"]);
            for dir in [".git", "node_modules", "target", "dist", "build", ".next"] {
                cmd.arg(format!("--exclude-dir={dir}"));
            }
            if let Some(g) = glob {
                let name = g.rsplit('/').next().unwrap_or(g);
                cmd.arg(format!("--include={name}"));
            }
            cmd.arg("-e").arg(pattern);
            cmd
        }
    };
    cmd.current_dir(workspace).arg("--").arg(&search_root);
    let (stdout, stderr, code) =
        capture_command(&mut cmd, Duration::from_secs(30), MAX_GREP_BYTES)?;
    if code == 0 || code == 1 {
        Ok(clip_text(&stdout, MAX_GREP_BYTES))
    } else {
        Err(SdkError::Agent(stderr))
    }
}

/// Files below `root`, newline separated and relative to it, honouring
/// .gitignore the same way the upstream ls executor does.
fn tracked_files(root: &Path, ignore: &[String], timeout: Duration) -> Option<(Vec<String>, bool)> {
    let mut cmd = ripgrep()?;
    cmd.args([
        "--files",
        "--hidden",
        "--follow",
        "--no-require-git",
        "--no-config",
        "--color=never",
        "--glob",
        "!.git/",
    ]);
    for pattern in ignore {
        let pattern = pattern.trim();
        if !pattern.is_empty() {
            cmd.arg("--glob").arg(format!("!{pattern}"));
        }
    }
    cmd.current_dir(root);
    match capture_command(&mut cmd, timeout, 8 * 1024 * 1024) {
        Ok((stdout, _, code)) if code == 0 || code == 1 => Some((
            stdout
                .lines()
                .filter(|l| !l.is_empty())
                .map(str::to_string)
                .collect(),
            false,
        )),
        Ok(_) => None,
        Err(error) if error.to_string().contains("timed out") => Some((Vec::new(), true)),
        Err(_) => None,
    }
}

fn walk_files(
    dir: &Path,
    root: &Path,
    ignore: &[String],
    out: &mut Vec<String>,
    deadline: Instant,
) -> bool {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return false;
    };
    let mut entries: Vec<_> = entries.flatten().collect();
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        if Instant::now() >= deadline || out.len() >= LS_MAX_FILES {
            return true;
        }
        let path = entry.path();
        let name = entry.file_name().to_string_lossy().into_owned();
        if ignore.iter().any(|g| simple_glob_match(g, &name)) {
            continue;
        }
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() {
            if should_skip_dir(&path) || name == ".git" {
                continue;
            }
            if walk_files(&path, root, ignore, out, deadline) {
                return true;
            }
        } else if let Ok(rel) = path.strip_prefix(root) {
            out.push(rel.to_string_lossy().into_owned());
        }
    }
    false
}

#[derive(Default)]
struct TreeDir {
    subdirs: std::collections::BTreeSet<String>,
    files: Vec<String>,
    children_processed: bool,
    extension_counts: BTreeMap<String, u64>,
    num_files: u64,
}

fn tree_json(dirs: &BTreeMap<String, TreeDir>, key: &str, abs_path: &Path) -> Value {
    let Some(dir) = dirs.get(key) else {
        return json!({"absPath": abs_path.to_string_lossy(), "childrenWereProcessed": true});
    };
    let mut files = dir.files.clone();
    files.sort();
    let mut node = json!({
        "absPath": abs_path.to_string_lossy(),
        "childrenDirs": dir
            .subdirs
            .iter()
            .map(|name| {
                let child_key = if key.is_empty() { name.clone() } else { format!("{key}/{name}") };
                tree_json(dirs, &child_key, &abs_path.join(name))
            })
            .collect::<Vec<_>>(),
        "childrenFiles": files.iter().map(|name| json!({"name": name})).collect::<Vec<_>>(),
        "childrenWereProcessed": dir.children_processed,
    });
    if !dir.extension_counts.is_empty() {
        node["fullSubtreeExtensionCounts"] = json!(dir.extension_counts);
    }
    if dir.num_files > 0 {
        node["numFiles"] = json!(dir.num_files);
    }
    node
}

/// `LsDirectoryTreeNode` JSON for `root`: the same recursive, gitignore-aware
/// listing the upstream SDK returns, including its name budget. Directories
/// are reported as directories, so the model never mistakes them for files.
pub fn directory_tree(
    root: &Path,
    ignore: &[String],
    timeout: Duration,
) -> Result<(Value, bool), SdkError> {
    let meta = std::fs::metadata(root)
        .map_err(|_| SdkError::Agent(format!("Path does not exist: {}", root.display())))?;
    if !meta.is_dir() {
        return Err(SdkError::Agent(format!(
            "Path is not a directory: {}",
            root.display()
        )));
    }
    let (files, timed_out) = match tracked_files(root, ignore, timeout) {
        Some(listed) => listed,
        None => {
            let mut out = Vec::new();
            let timed_out = walk_files(root, root, ignore, &mut out, Instant::now() + timeout);
            (out, timed_out)
        }
    };
    let mut dirs: BTreeMap<String, TreeDir> = BTreeMap::new();
    dirs.insert(
        String::new(),
        TreeDir {
            children_processed: true,
            ..TreeDir::default()
        },
    );
    let mut used = root.to_string_lossy().len();
    let mut exceeded = false;
    for file in files {
        let mut parts: Vec<&str> = file.split('/').filter(|p| !p.is_empty()).collect();
        let Some(name) = parts.pop() else { continue };
        // Every ancestor directory is registered first so the structure
        // survives the name budget; only file names are rationed.
        let mut chain = vec![String::new()];
        let mut key = String::new();
        for part in &parts {
            let child = if key.is_empty() {
                (*part).to_string()
            } else {
                format!("{key}/{part}")
            };
            dirs.get_mut(&key)
                .expect("parent registered")
                .subdirs
                .insert((*part).to_string());
            dirs.entry(child.clone()).or_insert_with(|| TreeDir {
                children_processed: !exceeded,
                ..TreeDir::default()
            });
            chain.push(child.clone());
            key = child;
        }
        if !exceeded && used + name.len() <= LS_NAME_BUDGET {
            dirs.get_mut(&key)
                .expect("leaf registered")
                .files
                .push(name.to_string());
            used += name.len();
            continue;
        }
        exceeded = true;
        let extension = Path::new(name)
            .extension()
            .map(|e| format!(".{}", e.to_string_lossy()))
            .unwrap_or_default();
        for ancestor in chain {
            let dir = dirs.get_mut(&ancestor).expect("ancestor registered");
            dir.children_processed = false;
            *dir.extension_counts.entry(extension.clone()).or_default() += 1;
            dir.num_files += 1;
        }
    }
    Ok((tree_json(&dirs, "", root), timed_out))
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
    if let Some(mut cmd) = ripgrep() {
        cmd.args([
            "--files",
            "--hidden",
            "--no-require-git",
            "--no-config",
            "--color=never",
            "--iglob",
            "!**/.git/**",
            "--iglob",
            "!**/node_modules/**",
            "--iglob",
            "!**/target/**",
            "--glob",
            pattern,
        ])
        .current_dir(&root);
        if let Ok((stdout, _, code)) =
            capture_command(&mut cmd, Duration::from_secs(20), 4 * 1024 * 1024)
        {
            if code == 0 || code == 1 {
                let clipped: String = stdout
                    .lines()
                    .take(MAX_GLOB_MATCHES)
                    .collect::<Vec<_>>()
                    .join("\n");
                if !clipped.is_empty() || pattern != "**/*" {
                    return Ok(clipped);
                }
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
        let mut name = entry.file_name().to_string_lossy().into_owned();
        // Text listings (pi_ls) mark directories the way `ls -p` does.
        if entry.file_type().map(|kind| kind.is_dir()).unwrap_or(false) {
            name.push('/');
        }
        names.push(name);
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
    fn ls_reports_the_whole_subtree_with_directories_as_directories() {
        let root = workspace();
        std::fs::create_dir_all(root.join("src/nested")).unwrap();
        std::fs::create_dir_all(root.join("node_modules/pkg")).unwrap();
        std::fs::write(root.join("README.md"), "").unwrap();
        std::fs::write(root.join("src/main.rs"), "").unwrap();
        std::fs::write(root.join("src/nested/deep.rs"), "").unwrap();
        std::fs::write(root.join("node_modules/pkg/index.js"), "").unwrap();
        std::fs::write(root.join(".gitignore"), "node_modules\n").unwrap();
        let (tree, timed_out) = directory_tree(&root, &[], Duration::from_secs(5)).unwrap();
        assert!(!timed_out);
        assert_eq!(tree["childrenWereProcessed"], true);
        let names = |node: &Value| {
            node["childrenFiles"]
                .as_array()
                .unwrap()
                .iter()
                .map(|f| f["name"].as_str().unwrap().to_string())
                .collect::<Vec<_>>()
        };
        assert!(names(&tree).contains(&"README.md".to_string()));
        assert!(
            !names(&tree).contains(&"src".to_string()),
            "src is a directory"
        );
        let dirs = tree["childrenDirs"].as_array().unwrap();
        let src = dirs
            .iter()
            .find(|d| d["absPath"].as_str().unwrap().ends_with("/src"))
            .expect("src directory listed");
        assert_eq!(names(src), vec!["main.rs"]);
        let nested = &src["childrenDirs"][0];
        assert!(nested["absPath"].as_str().unwrap().ends_with("/src/nested"));
        assert_eq!(names(nested), vec!["deep.rs"]);
        if ripgrep_path().is_some() {
            assert!(
                !dirs
                    .iter()
                    .any(|d| d["absPath"].as_str().unwrap().ends_with("node_modules")),
                "gitignored folders stay out of the listing"
            );
        }
        assert!(
            directory_tree(&root.join("README.md"), &[], Duration::from_secs(1))
                .unwrap_err()
                .to_string()
                .contains("not a directory")
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn ls_summarises_files_beyond_the_name_budget_instead_of_dropping_them() {
        let root = workspace();
        std::fs::create_dir_all(root.join("gen")).unwrap();
        for index in 0..400 {
            std::fs::write(
                root.join("gen")
                    .join(format!("generated-file-{index:04}.ts")),
                "",
            )
            .unwrap();
        }
        std::fs::write(root.join("a.rs"), "").unwrap();
        let (tree, _) = directory_tree(&root, &[], Duration::from_secs(5)).unwrap();
        let gen = &tree["childrenDirs"][0];
        let listed = gen["childrenFiles"].as_array().unwrap().len();
        assert!(listed < 400 && listed > 0, "listed {listed}");
        assert_eq!(gen["childrenWereProcessed"], false);
        assert_eq!(gen["numFiles"].as_u64().unwrap() as usize, 400 - listed);
        assert_eq!(
            gen["fullSubtreeExtensionCounts"][".ts"].as_u64().unwrap() as usize,
            400 - listed
        );
        assert!(tree["numFiles"].as_u64().unwrap() >= gen["numFiles"].as_u64().unwrap());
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
