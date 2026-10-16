use std::fs;
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const INDEX_VERSION: i64 = 1;
const MAX_STORED_CHECKPOINTS: usize = 80;
const TITLE_MAX: usize = 90;

static CHECKPOINT_LOCK: Mutex<()> = Mutex::new(());
static ID_COUNTER: AtomicU64 = AtomicU64::new(1);

const EXTRA_EXCLUDE_PATTERNS: &[&str] = &[
    ".git/",
    "**/.git/",
    "node_modules/",
    "bower_components/",
    ".pnpm-store/",
    "dist/",
    "build/",
    "out/",
    ".next/",
    ".nuxt/",
    ".output/",
    ".svelte-kit/",
    ".turbo/",
    ".cache/",
    "coverage/",
    "__pycache__/",
    ".venv/",
    "venv/",
    "env/",
    "vendor/",
    "Pods/",
    "target/",
    ".idea/",
    ".vscode/",
    ".webuildfy/",
    "*.map",
    ".DS_Store",
    "Thumbs.db",
    "*.log",
    "*.tmp",
    "*.swp",
    "*.pack",
    "*.zip",
    "*.tar",
    "*.gz",
    "*.7z",
    "*.rar",
    "*.iso",
    "*.dmg",
    "*.exe",
    "*.dll",
    "*.so",
    "*.dylib",
    "*.mp4",
    "*.mov",
    "*.avi",
    "*.mkv",
    "*.mp3",
    "*.wav",
    "*.woff",
    "*.woff2",
    "*.eot",
    "*.ttf",
    "*.otf",
];

pub struct Snapshot {
    pub work_tree: String,
    pub folder_name: String,
    pub before_sha: String,
}

pub struct CheckpointSession {
    pub project_root: String,
    pub title: String,
    pub task: String,
    pub snapshots: Vec<Snapshot>,
}

struct GitResult {
    ok: bool,
    stdout: String,
    stderr: String,
}

pub fn begin(primary: &str, folders: &[(String, String)], task: &str) -> Result<CheckpointSession, String> {
    let _lock = CHECKPOINT_LOCK.lock().expect("checkpoint lock");
    let project_root = resolve_path(primary);
    if project_root.as_os_str().is_empty() {
        return Err("Project folder path is not configured.".into());
    }
    let work_trees = work_trees(primary, folders);
    if work_trees.is_empty() {
        return Err("No project folders to snapshot.".into());
    }

    let title = build_title(task);
    let mut snapshots = Vec::new();
    for (name, path) in work_trees {
        let before_sha = commit_snapshot(Path::new(&path), &format!("before: {title}"))?;
        snapshots.push(Snapshot {
            work_tree: path,
            folder_name: name,
            before_sha,
        });
    }

    Ok(CheckpointSession {
        project_root: project_root.to_string_lossy().into_owned(),
        title,
        task: task.trim().to_string(),
        snapshots,
    })
}

pub fn finish(session: &CheckpointSession, run_id: &str) -> Result<Value, String> {
    let _lock = CHECKPOINT_LOCK.lock().expect("checkpoint lock");
    if session.snapshots.is_empty() {
        return Ok(public_list(&session.project_root));
    }

    let mut files = Vec::new();
    let mut work_trees = Vec::new();
    for snapshot in &session.snapshots {
        let after_sha = commit_snapshot(Path::new(&snapshot.work_tree), &format!("after: {}", session.title))?;
        let changed = list_changed_files(&snapshot.work_tree, &snapshot.before_sha, &after_sha)?;
        work_trees.push(json!({
            "workTree": snapshot.work_tree,
            "folderName": snapshot.folder_name,
            "beforeSha": snapshot.before_sha,
            "afterSha": after_sha,
        }));
        for file in changed {
            let absolute = resolve_work_tree_file(&snapshot.work_tree, &file.path)?.1;
            files.push(json!({
                "workTree": snapshot.work_tree,
                "folderName": snapshot.folder_name,
                "path": file.path,
                "oldPath": file.old_path,
                "absolutePath": absolute,
                "status": file.status,
                "decision": Value::Null,
            }));
        }
    }

    let root = session.project_root.clone();
    if files.is_empty() {
        return Ok(public_list(&root));
    }

    let mut index = load_index(&root);
    let checkpoints = index.get_mut("checkpoints").and_then(Value::as_array_mut).ok_or("Checkpoint index is invalid.")?;
    checkpoints.push(json!({
        "id": new_checkpoint_id(),
        "runId": run_id,
        "title": session.title,
        "task": session.task,
        "createdAt": now_ms(),
        "workTrees": work_trees,
        "files": files,
    }));
    save_index(&root, &index)?;
    Ok(public_list(&root))
}

pub fn list(project_root: &str) -> Result<Value, String> {
    let _lock = CHECKPOINT_LOCK.lock().expect("checkpoint lock");
    Ok(public_list(&resolve_path(project_root).to_string_lossy()))
}

pub fn diff(project_root: &str, checkpoint_id: &str, path: &str, work_tree: Option<&str>) -> Result<Value, String> {
    let _lock = CHECKPOINT_LOCK.lock().expect("checkpoint lock");
    let root = resolve_path(project_root).to_string_lossy().into_owned();
    let index = load_index(&root);
    let checkpoint = find_checkpoint(&index, checkpoint_id).ok_or("Checkpoint not found.")?;
    let file = find_file(checkpoint, path, work_tree, false).ok_or("Checkpoint file not found.")?;
    let tree = find_tree(checkpoint, str_field(file, "workTree").as_str()).ok_or("Missing snapshot for this file.")?;
    let before_sha = str_field(tree, "beforeSha");
    if before_sha.is_empty() {
        return Err("Missing snapshot for this file.".into());
    }
    let diff_text = file_diff(str_field(file, "workTree").as_str(), &before_sha, str_field(file, "path").as_str())?;
    let is_binary = diff_text.to_ascii_lowercase().contains("binary files") && diff_text.to_ascii_lowercase().contains("differ");
    Ok(json!({
        "path": str_field(file, "path"),
        "absolutePath": str_field(file, "absolutePath"),
        "folderName": str_field(file, "folderName"),
        "status": str_field(file, "status"),
        "diff": diff_text,
        "isBinary": is_binary,
    }))
}

pub fn decide(
    project_root: &str,
    decision: &str,
    checkpoint_id: Option<&str>,
    path: Option<&str>,
    work_tree: Option<&str>,
) -> Result<Value, String> {
    let _lock = CHECKPOINT_LOCK.lock().expect("checkpoint lock");
    if decision != "accepted" && decision != "declined" {
        return Err("Unknown checkpoint decision.".into());
    }
    let root = resolve_path(project_root).to_string_lossy().into_owned();
    let mut index = load_index(&root);
    let targets = collect_targets(&index, checkpoint_id, path, work_tree);

    if targets.is_empty() {
        let mut listed = public_list(&root);
        listed["decidedCount"] = json!(0);
        return Ok(listed);
    }

    if decision == "declined" {
        let restore_plan = earliest_by_key(&index, &targets);
        for (checkpoint_index, file_index) in restore_plan {
            let checkpoint = index["checkpoints"][checkpoint_index].clone();
            let file = checkpoint["files"][file_index].clone();
            restore_checkpoint_file(&checkpoint, &file)?;
        }
    }

    let source_by_key = earliest_source_by_key(&index, &targets);
    for (checkpoint_index, file_index) in &targets {
        index["checkpoints"][*checkpoint_index]["files"][*file_index]["decision"] = json!(decision);
    }
    for (key, source_index) in source_by_key {
        propagate(&mut index, source_index, &key, decision);
    }

    save_index(&root, &index)?;
    let mut listed = public_list(&root);
    listed["decidedCount"] = json!(targets.len());
    Ok(listed)
}

fn collect_targets(index: &Value, checkpoint_id: Option<&str>, path: Option<&str>, work_tree: Option<&str>) -> Vec<(usize, usize)> {
    let Some(checkpoints) = index.get("checkpoints").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut targets = Vec::new();
    for (checkpoint_index, checkpoint) in checkpoints.iter().enumerate() {
        if let Some(id) = checkpoint_id {
            if str_field(checkpoint, "id") != id {
                continue;
            }
        }
        let Some(files) = checkpoint.get("files").and_then(Value::as_array) else {
            continue;
        };
        for (file_index, file) in files.iter().enumerate() {
            if !is_pending(file) {
                continue;
            }
            if let Some(path) = path {
                if str_field(file, "path") != path {
                    continue;
                }
                if let Some(work_tree) = work_tree {
                    if resolve_path(str_field(file, "workTree").as_str()) != resolve_path(work_tree) {
                        continue;
                    }
                }
            }
            targets.push((checkpoint_index, file_index));
        }
        if checkpoint_id.is_some() {
            break;
        }
    }
    targets
}

fn earliest_by_key(index: &Value, targets: &[(usize, usize)]) -> Vec<(usize, usize)> {
    let mut chosen: Vec<(String, u64, usize, usize)> = Vec::new();
    for (checkpoint_index, file_index) in targets {
        let checkpoint = &index["checkpoints"][*checkpoint_index];
        let file = &checkpoint["files"][*file_index];
        let key = file_key(str_field(file, "workTree").as_str(), str_field(file, "path").as_str());
        let created = checkpoint.get("createdAt").and_then(Value::as_u64).unwrap_or(0);
        if let Some(existing) = chosen.iter_mut().find(|entry| entry.0 == key) {
            if created < existing.1 {
                *existing = (key, created, *checkpoint_index, *file_index);
            }
        } else {
            chosen.push((key, created, *checkpoint_index, *file_index));
        }
    }
    chosen.into_iter().map(|entry| (entry.2, entry.3)).collect()
}

fn earliest_source_by_key(index: &Value, targets: &[(usize, usize)]) -> Vec<(String, usize)> {
    let mut chosen: Vec<(String, u64, usize)> = Vec::new();
    for (checkpoint_index, file_index) in targets {
        let checkpoint = &index["checkpoints"][*checkpoint_index];
        let file = &checkpoint["files"][*file_index];
        let key = file_key(str_field(file, "workTree").as_str(), str_field(file, "path").as_str());
        let created = checkpoint.get("createdAt").and_then(Value::as_u64).unwrap_or(0);
        if let Some(existing) = chosen.iter_mut().find(|entry| entry.0 == key) {
            if created < existing.1 {
                *existing = (key, created, *checkpoint_index);
            }
        } else {
            chosen.push((key, created, *checkpoint_index));
        }
    }
    chosen.into_iter().map(|entry| (entry.0, entry.2)).collect()
}

fn propagate(index: &mut Value, source_index: usize, key: &str, decision: &str) {
    let source_created = index["checkpoints"][source_index].get("createdAt").and_then(Value::as_u64).unwrap_or(0);
    let Some(checkpoints) = index.get_mut("checkpoints").and_then(Value::as_array_mut) else {
        return;
    };
    for (index, checkpoint) in checkpoints.iter_mut().enumerate() {
        if index == source_index {
            continue;
        }
        let created = checkpoint.get("createdAt").and_then(Value::as_u64).unwrap_or(0);
        if created <= source_created {
            continue;
        }
        let Some(files) = checkpoint.get_mut("files").and_then(Value::as_array_mut) else {
            continue;
        };
        for file in files {
            if !is_pending(file) {
                continue;
            }
            let file_key = file_key(str_field(file, "workTree").as_str(), str_field(file, "path").as_str());
            if file_key == key {
                file["decision"] = json!(decision);
            }
        }
    }
}

fn restore_checkpoint_file(checkpoint: &Value, file: &Value) -> Result<(), String> {
    let work_tree = str_field(file, "workTree");
    let tree = find_tree(checkpoint, &work_tree).ok_or_else(|| format!("Missing snapshot for {}.", str_field(file, "path")))?;
    let before_sha = str_field(tree, "beforeSha");
    if before_sha.is_empty() {
        return Err(format!("Missing snapshot for {}.", str_field(file, "path")));
    }
    restore_file(&work_tree, &before_sha, file)
}

fn public_list(project_root: &str) -> Value {
    let index = load_index(project_root);
    let checkpoints = index.get("checkpoints").and_then(Value::as_array).cloned().unwrap_or_default();
    let pending_count = count_pending(&checkpoints);
    let mut visible = Vec::new();
    for checkpoint in checkpoints {
        let files = checkpoint.get("files").and_then(Value::as_array).cloned().unwrap_or_default();
        let pending: Vec<Value> = files.into_iter().filter(|file| is_pending(file)).map(|mut file| {
            if let Some(object) = file.as_object_mut() {
                object.remove("decision");
            }
            file
        }).collect();
        if pending.is_empty() {
            continue;
        }
        visible.push(json!({
            "id": str_field(&checkpoint, "id"),
            "runId": checkpoint.get("runId").cloned().unwrap_or(Value::Null),
            "title": str_field(&checkpoint, "title"),
            "task": str_field(&checkpoint, "task"),
            "createdAt": checkpoint.get("createdAt").cloned().unwrap_or(json!(0)),
            "files": pending,
        }));
    }
    json!({
        "checkpoints": visible,
        "pendingCount": pending_count,
    })
}

fn count_pending(checkpoints: &[Value]) -> usize {
    checkpoints.iter().map(|checkpoint| {
        checkpoint.get("files").and_then(Value::as_array).map(|files| files.iter().filter(|file| is_pending(file)).count()).unwrap_or(0)
    }).sum()
}

fn find_checkpoint<'a>(index: &'a Value, id: &str) -> Option<&'a Value> {
    index.get("checkpoints")?.as_array()?.iter().find(|checkpoint| str_field(checkpoint, "id") == id)
}

fn find_file<'a>(checkpoint: &'a Value, path: &str, work_tree: Option<&str>, pending_only: bool) -> Option<&'a Value> {
    checkpoint.get("files")?.as_array()?.iter().find(|file| {
        if pending_only && !is_pending(file) {
            return false;
        }
        if str_field(file, "path") != path {
            return false;
        }
        if let Some(work_tree) = work_tree {
            if resolve_path(str_field(file, "workTree").as_str()) != resolve_path(work_tree) {
                return false;
            }
        }
        true
    })
}

fn find_tree<'a>(checkpoint: &'a Value, work_tree: &str) -> Option<&'a Value> {
    let wanted = resolve_path(work_tree);
    checkpoint.get("workTrees")?.as_array()?.iter().find(|tree| resolve_path(str_field(tree, "workTree").as_str()) == wanted)
}

fn is_pending(file: &Value) -> bool {
    match file.get("decision") {
        None | Some(Value::Null) => true,
        Some(Value::String(text)) => text.is_empty(),
        _ => false,
    }
}

fn file_key(work_tree: &str, path: &str) -> String {
    format!("{}::{path}", resolve_path(work_tree).to_string_lossy())
}

fn load_index(project_root: &str) -> Value {
    let path = index_path(project_root);
    if let Ok(text) = fs::read_to_string(path) {
        if let Ok(parsed) = serde_json::from_str::<Value>(&text) {
            if parsed.get("checkpoints").and_then(Value::as_array).is_some() {
                return parsed;
            }
        }
    }
    json!({ "version": INDEX_VERSION, "checkpoints": [] })
}

fn save_index(project_root: &str, index: &Value) -> Result<(), String> {
    let path = index_path(project_root);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|error| error.to_string())?;
    }
    let pruned = prune_index(index);
    let text = serde_json::to_string_pretty(&pruned).map_err(|error| error.to_string())?;
    fs::write(path, text).map_err(|error| error.to_string())
}

fn prune_index(index: &Value) -> Value {
    let checkpoints = index.get("checkpoints").and_then(Value::as_array).cloned().unwrap_or_default();
    let mut pending = Vec::new();
    let mut resolved = Vec::new();
    for checkpoint in checkpoints {
        let has_pending = checkpoint.get("files").and_then(Value::as_array).map(|files| files.iter().any(is_pending)).unwrap_or(false);
        if has_pending {
            pending.push(checkpoint);
        } else {
            resolved.push(checkpoint);
        }
    }
    let keep = MAX_STORED_CHECKPOINTS.saturating_sub(pending.len());
    let skip = resolved.len().saturating_sub(keep);
    let mut next = resolved.split_off(skip);
    next.append(&mut pending);
    next.sort_by_key(|checkpoint| checkpoint.get("createdAt").and_then(Value::as_u64).unwrap_or(0));
    json!({ "version": INDEX_VERSION, "checkpoints": next })
}

fn work_trees(primary: &str, folders: &[(String, String)]) -> Vec<(String, String)> {
    let mut seen = Vec::new();
    let mut trees = Vec::new();
    let source: Vec<(String, String)> = if folders.is_empty() {
        vec![(String::new(), primary.to_string())]
    } else {
        folders.to_vec()
    };
    for (name, path) in source {
        let resolved = resolve_path(&path);
        if !resolved.is_dir() {
            continue;
        }
        let text = resolved.to_string_lossy().into_owned();
        if seen.iter().any(|existing: &String| existing == &text) {
            continue;
        }
        seen.push(text.clone());
        let folder_name = if name.trim().is_empty() {
            resolved.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_else(|| "Project".into())
        } else {
            name
        };
        trees.push((folder_name, text));
    }
    trees
}

fn build_title(task: &str) -> String {
    let first = task.lines().map(str::trim).find(|line| !line.is_empty()).unwrap_or("Coding task");
    if first.chars().count() > TITLE_MAX {
        let trimmed: String = first.chars().take(TITLE_MAX - 1).collect();
        format!("{trimmed}…")
    } else if first.is_empty() {
        "Coding task".into()
    } else {
        first.to_string()
    }
}

fn commit_snapshot(work_tree: &Path, message: &str) -> Result<String, String> {
    ensure_shadow_repo(work_tree)?;
    let add = run_git(work_tree, &["add", "-A"]);
    if !add.ok {
        return Err(if add.stderr.is_empty() { "Failed to stage shadow git snapshot.".into() } else { add.stderr });
    }
    let head = run_git(work_tree, &["rev-parse", "--verify", "HEAD"]);
    let status = run_git(work_tree, &["status", "--porcelain"]);
    if head.ok && !head.stdout.is_empty() && status.stdout.is_empty() {
        return Ok(head.stdout);
    }
    let note = {
        let chars: String = message.chars().take(200).collect();
        if chars.is_empty() { "WeBuildfy checkpoint".into() } else { chars }
    };
    let commit = run_git(work_tree, &["commit", "--allow-empty", "--no-verify", "-m", &note]);
    if !commit.ok {
        return Err(if commit.stderr.is_empty() { "Failed to commit shadow git snapshot.".into() } else { commit.stderr });
    }
    let sha = run_git(work_tree, &["rev-parse", "HEAD"]);
    if !sha.ok || sha.stdout.is_empty() {
        return Err(if sha.stderr.is_empty() { "Failed to read shadow git snapshot.".into() } else { sha.stderr });
    }
    Ok(sha.stdout)
}

struct ChangedFile {
    path: String,
    old_path: Option<String>,
    status: String,
}

fn list_changed_files(work_tree: &str, before_sha: &str, after_sha: &str) -> Result<Vec<ChangedFile>, String> {
    let result = run_git(Path::new(work_tree), &["diff", "--name-status", "--find-renames=50", before_sha, after_sha]);
    if !result.ok {
        return Err(if result.stderr.is_empty() { "Failed to diff shadow git snapshot.".into() } else { result.stderr });
    }
    Ok(parse_name_status(&result.stdout))
}

fn parse_name_status(output: &str) -> Vec<ChangedFile> {
    let mut files = Vec::new();
    for line in output.lines().filter(|line| !line.is_empty()) {
        let parts: Vec<&str> = line.split('\t').collect();
        let code = parts.first().copied().unwrap_or("").trim();
        let Some(status_char) = code.chars().next() else { continue };
        if status_char == 'R' || status_char == 'C' {
            let Some(next_path) = parts.get(2).copied() else { continue };
            if next_path.is_empty() {
                continue;
            }
            files.push(ChangedFile {
                path: next_path.to_string(),
                old_path: parts.get(1).map(|path| (*path).to_string()),
                status: if status_char == 'R' { "renamed" } else { "copied" }.into(),
            });
            continue;
        }
        let Some(file_path) = parts.get(1).copied() else { continue };
        if file_path.is_empty() {
            continue;
        }
        let status = match status_char {
            'A' => "added",
            'D' => "deleted",
            'M' | 'T' | 'U' => "modified",
            _ => "modified",
        };
        files.push(ChangedFile { path: file_path.to_string(), old_path: None, status: status.into() });
    }
    files
}

fn file_diff(work_tree: &str, before_sha: &str, relative_path: &str) -> Result<String, String> {
    let (safe_path, _) = resolve_work_tree_file(work_tree, relative_path)?;
    let result = run_git(Path::new(work_tree), &["diff", "--no-color", "--find-renames=50", before_sha, "--", &safe_path]);
    if !result.ok {
        return Err(if result.stderr.is_empty() { "Failed to load checkpoint diff.".into() } else { result.stderr });
    }
    Ok(result.stdout)
}

fn restore_file(work_tree: &str, before_sha: &str, file: &Value) -> Result<(), String> {
    let relative = str_field(file, "path");
    let (safe_path, absolute) = resolve_work_tree_file(work_tree, &relative)?;
    let status = str_field(file, "status");
    if status == "added" {
        remove_path(&absolute);
        let _ = run_git(Path::new(work_tree), &["rm", "--cached", "--ignore-unmatch", "-f", "--", &safe_path]);
        return Ok(());
    }
    if status == "renamed" {
        let old_path = str_field(file, "oldPath");
        if !old_path.is_empty() {
            let (old_relative, _) = resolve_work_tree_file(work_tree, &old_path)?;
            remove_path(&absolute);
            let checkout = run_git(Path::new(work_tree), &["checkout", before_sha, "--", &old_relative]);
            if !checkout.ok {
                return Err(if checkout.stderr.is_empty() { format!("Failed to restore {old_path}.") } else { checkout.stderr });
            }
            return Ok(());
        }
    }
    let checkout = run_git(Path::new(work_tree), &["checkout", before_sha, "--", &safe_path]);
    if !checkout.ok {
        return Err(if checkout.stderr.is_empty() { format!("Failed to restore {safe_path}.") } else { checkout.stderr });
    }
    Ok(())
}

fn remove_path(path: &str) {
    let target = Path::new(path);
    if target.is_dir() {
        let _ = fs::remove_dir(target);
    } else {
        let _ = fs::remove_file(target);
    }
}

fn ensure_shadow_repo(work_tree: &Path) -> Result<(), String> {
    let git_dir = shadow_git_dir(work_tree);
    fs::create_dir_all(git_dir.join("hooks-disabled")).map_err(|error| error.to_string())?;
    write_exclude(&git_dir)?;
    if !git_dir.join("HEAD").exists() {
        let init = run_git(work_tree, &["init"]);
        if !init.ok {
            return Err(if init.stderr.is_empty() { "Failed to initialize shadow git.".into() } else { init.stderr });
        }
    }
    let resolved = work_tree.to_string_lossy().into_owned();
    let _ = run_git(work_tree, &["config", "core.worktree", &resolved]);
    let hooks = git_dir.join("hooks-disabled").to_string_lossy().into_owned();
    let _ = run_git(work_tree, &["config", "core.hooksPath", &hooks]);
    let _ = run_git(work_tree, &["config", "commit.gpgsign", "false"]);
    let _ = run_git(work_tree, &["config", "user.name", "WeBuildfy"]);
    let _ = run_git(work_tree, &["config", "user.email", "checkpoints@webuildfy.local"]);
    Ok(())
}

fn write_exclude(git_dir: &Path) -> Result<(), String> {
    let info = git_dir.join("info");
    fs::create_dir_all(&info).map_err(|error| error.to_string())?;
    let body = format!("{}\n", EXTRA_EXCLUDE_PATTERNS.join("\n"));
    fs::write(info.join("exclude"), body).map_err(|error| error.to_string())
}

fn run_git(work_tree: &Path, args: &[&str]) -> GitResult {
    let git_dir = shadow_git_dir(work_tree);
    let hooks = git_dir.join("hooks-disabled");
    let mut command = Command::new("git");
    command
        .current_dir(work_tree)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_OPTIONAL_LOCKS", "0")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE")
        .arg("--git-dir")
        .arg(&git_dir)
        .arg("--work-tree")
        .arg(work_tree)
        .arg("-c")
        .arg(format!("core.hooksPath={}", hooks.display()))
        .arg("-c")
        .arg("core.quotePath=false")
        .arg("-c")
        .arg("commit.gpgsign=false")
        .arg("-c")
        .arg("user.name=WeBuildfy")
        .arg("-c")
        .arg("user.email=checkpoints@webuildfy.local");
    for arg in args {
        command.arg(arg);
    }
    match command.output() {
        Ok(output) => GitResult {
            ok: output.status.success(),
            stdout: String::from_utf8_lossy(&output.stdout).trim().to_string(),
            stderr: String::from_utf8_lossy(&output.stderr).trim().to_string(),
        },
        Err(error) => GitResult { ok: false, stdout: String::new(), stderr: error.to_string() },
    }
}

fn resolve_work_tree_file(work_tree: &str, relative_path: &str) -> Result<(String, String), String> {
    let safe = assert_safe_relative(relative_path)?;
    let root = resolve_path(work_tree);
    let absolute = resolve_path(&root.join(&safe).to_string_lossy());
    if absolute != root && !absolute.starts_with(&root) {
        return Err("Checkpoint file is outside the project folder.".into());
    }
    Ok((safe, absolute.to_string_lossy().into_owned()))
}

fn assert_safe_relative(relative_path: &str) -> Result<String, String> {
    let normalized = relative_path.replace('\\', "/");
    let trimmed = normalized.trim_start_matches('/');
    if trimmed.is_empty() || trimmed.starts_with('/') || trimmed.split('/').any(|part| part == "..") {
        return Err("Invalid checkpoint file path.".into());
    }
    Ok(trimmed.to_string())
}

fn shadow_git_dir(work_tree: &Path) -> PathBuf {
    storage_dir(&work_tree.to_string_lossy()).join("shadow.git")
}

fn index_path(project_root: &str) -> PathBuf {
    storage_dir(project_root).join("checkpoints.json")
}

fn storage_dir(path: &str) -> PathBuf {
    let digest = Sha256::digest(resolve_path(path).to_string_lossy().as_bytes());
    let key = hex::encode(&digest[..8]);
    support_dir().join("webuildfy").join("projects").join(key)
}

fn support_dir() -> PathBuf {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("."));
    home.join("Library/Application Support/com.webuildfy.macos")
}

fn resolve_path(path: &str) -> PathBuf {
    let raw = PathBuf::from(path);
    let absolute = if raw.is_absolute() {
        raw
    } else {
        std::env::current_dir().unwrap_or_else(|_| PathBuf::from(".")).join(raw)
    };
    let mut out = PathBuf::new();
    for component in absolute.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

fn str_field(value: &Value, key: &str) -> String {
    value.get(key).and_then(Value::as_str).unwrap_or("").to_string()
}

fn new_checkpoint_id() -> String {
    let count = ID_COUNTER.fetch_add(1, Ordering::Relaxed);
    format!("cp_{}_{count}", now_ms())
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decline_restores_the_file_and_accept_keeps_it() {
        let root = std::env::temp_dir().join(format!("webuildfy-checkpoint-{}", now_ms()));
        fs::create_dir_all(&root).unwrap();
        let primary = root.to_string_lossy().into_owned();
        let hello = root.join("hello.txt");
        fs::write(&hello, "before\n").unwrap();

        let session = begin(&primary, &[], "Update hello").expect("snapshot");
        fs::write(&hello, "after\n").unwrap();
        fs::write(root.join("added.txt"), "new\n").unwrap();
        let listed = finish(&session, "run-1").expect("finish");
        assert_eq!(listed["pendingCount"].as_u64(), Some(2));

        let checkpoint_id = listed["checkpoints"][0]["id"].as_str().unwrap().to_string();
        let diff = diff(&primary, &checkpoint_id, "hello.txt", Some(&primary)).expect("diff");
        let text = diff["diff"].as_str().unwrap();
        assert!(text.contains("-before"), "{text}");
        assert!(text.contains("+after"), "{text}");

        decide(&primary, "declined", Some(&checkpoint_id), Some("hello.txt"), Some(&primary)).expect("decline");
        assert_eq!(fs::read_to_string(&hello).unwrap(), "before\n");

        decide(&primary, "accepted", Some(&checkpoint_id), Some("added.txt"), Some(&primary)).expect("accept");
        assert_eq!(fs::read_to_string(root.join("added.txt")).unwrap(), "new\n");
        let remaining = list(&primary).unwrap();
        assert_eq!(remaining["pendingCount"].as_u64(), Some(0));

        let _ = fs::remove_dir_all(&root);
        let _ = fs::remove_dir_all(storage_dir(&primary));
    }
}
