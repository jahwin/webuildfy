//! Workspace request context: what the server learns about the project before
//! the model takes its first step. Mirrors `LocalRequestContextExecutor` in the
//! vendored @cursor/sdk: project rules (AGENTS.md, CLAUDE.md, .cursorrules,
//! .cursor/rules/*.mdc), agent skills, git state and the host environment.
//! Without this the model starts blind and has to rediscover the project with
//! ls/read/shell calls on every turn.
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde_json::{json, Value};

use super::tools::{capture_command, ripgrep_path};
use crate::error::SdkError;

const MARKDOWN_RULE_LIMIT: usize = 100 * 1024;
const DESCRIPTION_LIMIT: usize = 1536;
const GIT_TIMEOUT: Duration = Duration::from_secs(3);
const DISCOVERY_TIMEOUT: Duration = Duration::from_secs(3);
const MAX_NESTED_FILES: usize = 200;
const CACHE_TTL: Duration = Duration::from_secs(2);
/// A project-open warmup refreshes this window, so a task can send immediately.
const WARM_TTL: Duration = Duration::from_secs(45);
const MARKDOWN_RULES: [&str; 3] = ["AGENTS.md", "CLAUDE.md", "CLAUDE.local.md"];
const SKILL_DIRS: [(&str, &str); 5] = [
    (".cursor", "skills"),
    (".agents", "skills"),
    (".claude", "skills"),
    (".codex", "skills"),
    (".grok", "skills"),
];

/// Where the context is collected from. `terminals` and `project` are the
/// host state folders the server tells the model about.
#[derive(Clone, Copy)]
pub struct ContextSource<'a> {
    pub roots: &'a [PathBuf],
    pub primary: &'a Path,
    pub terminals: Option<&'a Path>,
    pub project: Option<&'a Path>,
}

/// Concurrent requests for the same workspace share one build, without holding
/// the process-wide cache lock during filesystem or Git work.
#[derive(Clone, Hash, PartialEq, Eq)]
struct ContextKey {
    roots: Vec<PathBuf>,
    primary: PathBuf,
    terminals: Option<PathBuf>,
    project: Option<PathBuf>,
}

#[derive(Default)]
struct CachedContext(Mutex<Option<(Instant, Vec<u8>)>>);

impl CachedContext {
    fn get_or_build(
        &self,
        build: impl FnOnce() -> Result<Vec<u8>, SdkError>,
    ) -> Result<Vec<u8>, SdkError> {
        let mut cached = self.0.lock().expect("workspace context cache");
        if let Some((at, bytes)) = &*cached {
            if at.elapsed() < CACHE_TTL {
                return Ok(bytes.clone());
            }
        }
        let bytes = build()?;
        *cached = Some((Instant::now(), bytes.clone()));
        Ok(bytes)
    }

    fn get_if_younger(&self, max_age: Duration) -> Option<Vec<u8>> {
        let cached = self.0.lock().expect("workspace context cache");
        let (at, bytes) = cached.as_ref()?;
        (at.elapsed() < max_age).then(|| bytes.clone())
    }

    fn store(&self, bytes: Vec<u8>) {
        *self.0.lock().expect("workspace context cache") = Some((Instant::now(), bytes));
    }
}

type ContextCache = Mutex<HashMap<ContextKey, (Instant, Arc<CachedContext>)>>;

fn cache_entry(source: ContextSource<'_>) -> Arc<CachedContext> {
    static CACHE: OnceLock<ContextCache> = OnceLock::new();
    let cache = CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    let key = ContextKey {
        roots: source.roots.to_vec(),
        primary: source.primary.to_path_buf(),
        terminals: source.terminals.map(Path::to_path_buf),
        project: source.project.map(Path::to_path_buf),
    };
    let mut cache = cache.lock().expect("workspace context cache registry");
    cache.retain(|_, (at, entry)| at.elapsed() < CACHE_TTL * 30 || Arc::strong_count(entry) > 1);
    // Idle workspaces are evictable; never evict an in-flight build.
    if cache.len() >= 64 && !cache.contains_key(&key) {
        let oldest = cache
            .iter()
            .filter(|(_, (_, entry))| Arc::strong_count(entry) == 1)
            .min_by_key(|(_, (at, _))| *at)
            .map(|(key, _)| key.clone());
        if let Some(oldest) = oldest {
            cache.remove(&oldest);
        }
    }
    let (at, entry) = cache
        .entry(key)
        .or_insert_with(|| (Instant::now(), Arc::new(CachedContext::default())));
    *at = Instant::now();
    Arc::clone(entry)
}

pub fn encode_request_context(source: ContextSource<'_>) -> Result<Vec<u8>, SdkError> {
    cache_entry(source).get_or_build(|| super::wire::encode("RequestContext", &request_context_json(source)))
}

/// Context prepared while the project is open. A task uses it immediately
/// instead of scanning rules, skills and git again.
pub fn encode_request_context_fast(source: ContextSource<'_>) -> Result<Vec<u8>, SdkError> {
    let entry = cache_entry(source);
    if let Some(bytes) = entry.get_if_younger(WARM_TTL) {
        return Ok(bytes);
    }
    entry.get_or_build(|| super::wire::encode("RequestContext", &request_context_json(source)))
}

/// Rebuild project context and keep it warm for the next task.
pub fn refresh_request_context(source: ContextSource<'_>) -> Result<(), SdkError> {
    let entry = cache_entry(source);
    let bytes = super::wire::encode("RequestContext", &request_context_json(source))?;
    entry.store(bytes);
    Ok(())
}

fn collect_rules(roots: &[PathBuf], home: Option<&Path>) -> (Vec<Rule>, Vec<Value>) {
    let mut rules = Vec::new();
    let mut skills = Vec::new();
    let mut seen = HashSet::new();
    for root in roots {
        collect_root_rules(root, &mut rules, &mut seen);
        collect_skills(root, &mut rules, &mut skills, &mut seen);
        collect_nested(root, &mut rules, &mut skills, &mut seen);
    }
    if let Some(home) = home {
        collect_skills(home, &mut rules, &mut skills, &mut seen);
    }
    (dedupe_markdown_rules(rules), skills)
}

pub fn request_context_json(source: ContextSource<'_>) -> Value {
    let home = std::env::var_os("HOME").map(PathBuf::from);
    // These independent reads overlap, with a fixed number of workers even
    // for workspaces containing many roots.
    let ((rules, skills), (git_repos, status_complete), layouts) = std::thread::scope(|scope| {
        let rules = scope.spawn(|| collect_rules(source.roots, home.as_deref()));
        let git = scope.spawn(|| git_repos(source.roots));
        let layouts = super::project_layout::project_layouts(source.roots);
        (
            rules.join().expect("project rules"),
            git.join().expect("project git state"),
            layouts,
        )
    });
    let mut env = json!({
        "osVersion": os_version(),
        "workspacePaths": source.roots.iter().map(|r| r.to_string_lossy()).collect::<Vec<_>>(),
        "shell": super::shell_env::SHELL,
        "timeZone": local_time_zone(),
        "processWorkingDirectory": source.primary.to_string_lossy(),
        "isWorkingDirHomeDir": home.as_deref().is_some_and(|h| h == source.primary),
    });
    if let Some(project) = source.project {
        env["projectFolder"] = json!(project.to_string_lossy());
    }
    if let Some(terminals) = source.terminals {
        env["terminalsFolder"] = json!(terminals.to_string_lossy());
    }
    json!({
        "rules": rules.iter().map(Rule::to_json).collect::<Vec<_>>(),
        "agentSkills": skills,
        "env": env,
        "gitRepos": git_repos,
        "projectLayouts": layouts,
        "gitRepoInfoComplete": true,
        "gitStatusInfoComplete": status_complete,
        "commitAttributionMessage": "enabled",
        "prAttributionMessage": "enabled",
        "searchConversationsEnabled": true,
        "rulesInfoComplete": true,
        "envInfoComplete": true,
        "customSubagentsInfoComplete": true,
        "agentSkillsInfoComplete": true,
        "mcpInfoComplete": true,
    })
}

/// IANA zone name, matching what the Node SDK reports through `Intl`.
pub fn local_time_zone() -> String {
    if let Ok(tz) = std::env::var("TZ") {
        let tz = tz.trim_start_matches(':').trim();
        if !tz.is_empty() && !tz.starts_with('/') {
            return tz.to_string();
        }
    }
    if let Ok(link) = std::fs::read_link("/etc/localtime") {
        let link = link.to_string_lossy();
        if let Some(index) = link.find("zoneinfo/") {
            let zone = &link[index + "zoneinfo/".len()..];
            if !zone.is_empty() {
                return zone.to_string();
            }
        }
    }
    if let Ok(text) = std::fs::read_to_string("/etc/timezone") {
        let zone = text.trim();
        if !zone.is_empty() {
            return zone.to_string();
        }
    }
    "UTC".to_string()
}

fn os_version() -> String {
    let platform = match std::env::consts::OS {
        "macos" => "darwin",
        "windows" => "win32",
        other => other,
    };
    #[cfg(unix)]
    {
        let mut info: libc::utsname = unsafe { std::mem::zeroed() };
        if unsafe { libc::uname(&mut info) } == 0 {
            let release = unsafe { std::ffi::CStr::from_ptr(info.release.as_ptr()) }
                .to_string_lossy()
                .into_owned();
            if !release.is_empty() {
                return format!("{platform} {release} ({})", std::env::consts::ARCH);
            }
        }
    }
    format!("{platform} {}", std::env::consts::ARCH)
}

#[derive(Clone, Debug, PartialEq)]
enum RuleKind {
    Global,
    Globs(Vec<String>),
    AgentFetched(String),
    Manual,
    /// A skill the agent cannot use because its front matter is invalid.
    Broken(String),
}

#[derive(Clone, Debug)]
struct Rule {
    path: PathBuf,
    content: String,
    frontmatter: String,
    kind: RuleKind,
    markdown: bool,
}

impl Rule {
    fn to_json(&self) -> Value {
        let mut rule = json!({ "fullPath": self.path.to_string_lossy() });
        if !self.frontmatter.is_empty() {
            rule["frontmatter"] = json!(self.frontmatter);
        }
        match &self.kind {
            RuleKind::Broken(error) => {
                rule["parseError"] = json!(error);
                rule["type"] = json!({"agentFetched": {}});
            }
            kind => {
                rule["content"] = json!(self.content);
                rule["type"] = match kind {
                    RuleKind::Global => json!({"global": {}}),
                    RuleKind::Globs(globs) => json!({"fileGlobbed": {"globs": globs}}),
                    RuleKind::AgentFetched(description) => {
                        json!({"agentFetched": {"description": description}})
                    }
                    RuleKind::Manual | RuleKind::Broken(_) => json!({"manuallyAttached": {}}),
                };
            }
        }
        rule
    }
}

#[derive(Default, Debug)]
pub(crate) struct FrontMatter {
    pub raw: String,
    pub body: String,
    pub values: BTreeMap<String, Value>,
}

impl FrontMatter {
    fn text(&self, key: &str) -> Option<String> {
        match self.values.get(key)? {
            Value::String(text) if !text.trim().is_empty() => Some(text.trim().to_string()),
            Value::Bool(flag) => Some(flag.to_string()),
            Value::Number(number) => Some(number.to_string()),
            _ => None,
        }
    }
    fn flag(&self, key: &str) -> bool {
        matches!(self.values.get(key), Some(Value::Bool(true)))
            || self.text(key).is_some_and(|v| v == "true")
    }
    fn list(&self, key: &str) -> Vec<String> {
        match self.values.get(key) {
            Some(Value::Array(items)) => items
                .iter()
                .filter_map(|item| item.as_str().map(|s| s.trim().to_string()))
                .filter(|s| !s.is_empty())
                .collect(),
            Some(Value::String(text)) => split_globs(text),
            _ => Vec::new(),
        }
    }
}

/// Comma separated globs, keeping braces like `*.{ts,tsx}` intact.
fn split_globs(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut depth = 0usize;
    let mut current = String::new();
    for ch in text.chars() {
        match ch {
            '{' => {
                depth += 1;
                current.push(ch);
            }
            '}' => {
                depth = depth.saturating_sub(1);
                current.push(ch);
            }
            ',' if depth == 0 => {
                let item = current.trim();
                if !item.is_empty() {
                    out.push(item.to_string());
                }
                current.clear();
            }
            _ => current.push(ch),
        }
    }
    let item = current.trim();
    if !item.is_empty() {
        out.push(item.to_string());
    }
    out
}

/// Minimal YAML front matter reader: scalars, inline `[a, b]` lists and
/// `- item` block lists, which is all rule and skill files use.
pub(crate) fn parse_front_matter(text: &str) -> Option<FrontMatter> {
    let trimmed = text.trim_start_matches('\u{feff}').trim_start();
    let mut lines = trimmed.lines();
    if lines.next()?.trim() != "---" {
        return None;
    }
    let rest = &trimmed[trimmed.find('\n')? + 1..];
    let mut raw_lines = Vec::new();
    let mut consumed = 0usize;
    let mut closed = false;
    for line in rest.split_inclusive('\n') {
        consumed += line.len();
        let bare = line.trim_end_matches(['\n', '\r']);
        if bare.trim() == "---" {
            closed = true;
            break;
        }
        raw_lines.push(bare.to_string());
    }
    if !closed {
        return None;
    }
    let body = rest[consumed..].trim().to_string();
    let mut values = BTreeMap::new();
    let mut list_key: Option<String> = None;
    for line in &raw_lines {
        if line.trim().is_empty() || line.trim_start().starts_with('#') {
            continue;
        }
        if let Some(item) = line.trim_start().strip_prefix("- ") {
            if let Some(key) = &list_key {
                if let Some(Value::Array(items)) = values.get_mut(key) {
                    items.push(Value::String(unquote(item)));
                }
            }
            continue;
        }
        if line.starts_with(' ') || line.starts_with('\t') {
            // Nested mappings (metadata.*) are flattened by their last key.
            if let Some((key, value)) = line.trim().split_once(':') {
                values.insert(key.trim().to_string(), scalar(value.trim()));
            }
            continue;
        }
        let Some((key, value)) = line.split_once(':') else {
            continue;
        };
        let key = key.trim().to_string();
        let value = value.trim();
        if value.is_empty() {
            values.insert(key.clone(), Value::Array(Vec::new()));
            list_key = Some(key);
        } else {
            list_key = None;
            values.insert(key, scalar(value));
        }
    }
    Some(FrontMatter {
        raw: raw_lines.join("\n"),
        body,
        values,
    })
}

fn scalar(value: &str) -> Value {
    if let Some(inner) = value.strip_prefix('[').and_then(|v| v.strip_suffix(']')) {
        return Value::Array(
            split_globs(inner)
                .into_iter()
                .map(|item| Value::String(unquote(&item)))
                .collect(),
        );
    }
    match value {
        "true" => Value::Bool(true),
        "false" => Value::Bool(false),
        other => Value::String(unquote(other)),
    }
}

fn unquote(value: &str) -> String {
    let value = value.trim();
    if value.len() >= 2
        && ((value.starts_with('"') && value.ends_with('"'))
            || (value.starts_with('\'') && value.ends_with('\'')))
    {
        value[1..value.len() - 1].to_string()
    } else {
        value.to_string()
    }
}

fn read_text(path: &Path) -> Option<String> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() > 4 * 1024 * 1024 {
        return None;
    }
    std::fs::read_to_string(path).ok()
}

fn remember(path: &Path, seen: &mut HashSet<PathBuf>) -> Option<PathBuf> {
    let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    seen.insert(canonical).then(|| path.to_path_buf())
}

fn collect_root_rules(root: &Path, rules: &mut Vec<Rule>, seen: &mut HashSet<PathBuf>) {
    let top = git_toplevel(root).unwrap_or_else(|| root.to_path_buf());
    let cursorrules = top.join(".cursorrules");
    if let Some(path) = remember(&cursorrules, seen) {
        if let Some(content) = read_text(&path) {
            rules.push(Rule {
                path,
                content,
                frontmatter: String::new(),
                kind: RuleKind::Global,
                markdown: false,
            });
        }
    }
    let mut dir = Some(root);
    while let Some(current) = dir {
        load_mdc_rules(&current.join(".cursor").join("rules"), rules, seen);
        for name in MARKDOWN_RULES {
            load_markdown_rule(&current.join(name), rules, seen);
        }
        dir = current.parent();
    }
}

fn load_mdc_rules(dir: &Path, rules: &mut Vec<Rule>, seen: &mut HashSet<PathBuf>) {
    if !dir.is_dir() {
        return;
    }
    let mut stack = vec![dir.to_path_buf()];
    let mut budget = 500usize;
    while let Some(dir) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        let mut entries: Vec<_> = entries.flatten().map(|e| e.path()).collect();
        entries.sort();
        for path in entries {
            budget = budget.saturating_sub(1);
            if budget == 0 {
                return;
            }
            if path.is_dir() {
                stack.push(path);
            } else if path.extension().is_some_and(|e| e == "mdc") {
                load_mdc_rule(&path, rules, seen);
            }
        }
    }
}

fn load_mdc_rule(path: &Path, rules: &mut Vec<Rule>, seen: &mut HashSet<PathBuf>) {
    let Some(path) = remember(path, seen) else {
        return;
    };
    let Some(text) = read_text(&path) else {
        return;
    };
    let Some(front) = parse_front_matter(&text) else {
        return;
    };
    let kind = if front.flag("alwaysApply") {
        RuleKind::Global
    } else {
        let globs = front.list("globs");
        if !globs.is_empty() {
            RuleKind::Globs(globs)
        } else if let Some(description) = front.text("description") {
            RuleKind::AgentFetched(truncate(&description, DESCRIPTION_LIMIT))
        } else {
            RuleKind::Manual
        }
    };
    rules.push(Rule {
        path,
        content: front.body,
        frontmatter: front.raw,
        kind,
        markdown: false,
    });
}

fn load_markdown_rule(path: &Path, rules: &mut Vec<Rule>, seen: &mut HashSet<PathBuf>) {
    let Some(path) = remember(path, seen) else {
        return;
    };
    let Some(text) = read_text(&path) else {
        return;
    };
    let content = if text.len() > MARKDOWN_RULE_LIMIT {
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        format!(
            "{}\n\n[truncated: {name} is {} KB; only the first 100 KB is included]",
            truncate(&text, MARKDOWN_RULE_LIMIT),
            text.len() / 1024
        )
    } else {
        text
    };
    rules.push(Rule {
        path,
        content,
        frontmatter: String::new(),
        kind: RuleKind::Global,
        markdown: true,
    });
}

fn collect_skills(
    base: &Path,
    rules: &mut Vec<Rule>,
    skills: &mut Vec<Value>,
    seen: &mut HashSet<PathBuf>,
) {
    for (config, subdir) in SKILL_DIRS {
        let dir = base.join(config).join(subdir);
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        let mut entries: Vec<_> = entries.flatten().map(|e| e.path()).collect();
        entries.sort();
        for entry in entries {
            load_skill(&entry.join("SKILL.md"), rules, skills, seen);
        }
    }
}

fn load_skill(
    path: &Path,
    rules: &mut Vec<Rule>,
    skills: &mut Vec<Value>,
    seen: &mut HashSet<PathBuf>,
) {
    if !path.is_file() {
        return;
    }
    let Some(path) = remember(path, seen) else {
        return;
    };
    let Some(text) = read_text(&path) else {
        return;
    };
    let front = parse_front_matter(&text).unwrap_or_default();
    let frontmatter = if front.raw.trim().is_empty() {
        String::new()
    } else {
        format!("---\n{}\n---", front.raw.trim())
    };
    let description = front
        .text("description")
        .map(|d| truncate(&d, DESCRIPTION_LIMIT));
    let no_model = front.flag("disable-model-invocation");
    let parse_error = (description.is_none() && !no_model).then(|| {
        "SKILL.md needs a `description` in its front matter so the agent knows when to use it."
            .to_string()
    });
    if front.flag("alwaysApply") {
        rules.push(Rule {
            path,
            content: text,
            frontmatter,
            kind: RuleKind::Global,
            markdown: false,
        });
        return;
    }
    rules.push(Rule {
        path: path.clone(),
        content: text.clone(),
        frontmatter: frontmatter.clone(),
        kind: match &parse_error {
            Some(error) => RuleKind::Broken(error.clone()),
            None => RuleKind::AgentFetched(description.clone().unwrap_or_default()),
        },
        markdown: false,
    });
    let mut globs = front.list("paths");
    if globs.is_empty() {
        globs = front.list("globs");
    }
    let mut skill = json!({
        "fullPath": path.to_string_lossy(),
        "content": text,
        "description": description.unwrap_or_default(),
        "globs": globs,
        "disableModelInvocation": no_model,
    });
    if let Some(error) = parse_error {
        skill["parseError"] = json!(error);
    }
    if let Some(hint) = front.text("argument-hint") {
        skill["argumentHint"] = json!(hint);
    }
    skills.push(skill);
}

/// Rules and skills in subdirectories, found the way the SDK's nested
/// extensibility scan does (gitignore aware, bounded).
fn collect_nested(
    root: &Path,
    rules: &mut Vec<Rule>,
    skills: &mut Vec<Value>,
    seen: &mut HashSet<PathBuf>,
) {
    let files = match ripgrep_path() {
        Some(rg) => {
            let mut cmd = Command::new(rg);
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
            for name in MARKDOWN_RULES {
                cmd.arg("--glob").arg(name);
            }
            cmd.arg("--glob").arg("**/.cursor/rules/**/*.mdc");
            for (config, subdir) in SKILL_DIRS {
                cmd.arg("--glob")
                    .arg(format!("**/{config}/{subdir}/*/SKILL.md"));
            }
            cmd.current_dir(root);
            match capture_command(&mut cmd, DISCOVERY_TIMEOUT, 2 * 1024 * 1024) {
                Ok((stdout, _, code)) if code == 0 || code == 1 => stdout
                    .lines()
                    .filter(|l| !l.is_empty())
                    .map(|l| root.join(l))
                    .collect(),
                _ => Vec::new(),
            }
        }
        None => {
            let mut found = Vec::new();
            walk_for_nested(root, 0, &mut found, Instant::now() + DISCOVERY_TIMEOUT);
            found
        }
    };
    for path in files.into_iter().take(MAX_NESTED_FILES) {
        let Some(name) = path.file_name().map(|n| n.to_string_lossy().into_owned()) else {
            continue;
        };
        if name == "SKILL.md" {
            load_skill(&path, rules, skills, seen);
        } else if name.ends_with(".mdc") {
            load_mdc_rule(&path, rules, seen);
        } else if MARKDOWN_RULES.contains(&name.as_str()) {
            load_markdown_rule(&path, rules, seen);
        }
    }
}

fn walk_for_nested(dir: &Path, depth: usize, out: &mut Vec<PathBuf>, deadline: Instant) {
    if depth > 8 || out.len() >= MAX_NESTED_FILES || Instant::now() >= deadline {
        return;
    }
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    let mut entries: Vec<_> = entries.flatten().collect();
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        let path = entry.path();
        let name = entry.file_name().to_string_lossy().into_owned();
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() {
            if matches!(
                name.as_str(),
                ".git" | "node_modules" | "target" | "dist" | "build" | ".next" | "vendor"
            ) {
                continue;
            }
            walk_for_nested(&path, depth + 1, out, deadline);
        } else if MARKDOWN_RULES.contains(&name.as_str())
            || name == "SKILL.md"
            || (name.ends_with(".mdc") && path.to_string_lossy().contains("/.cursor/rules/"))
        {
            out.push(path);
        }
    }
}

/// AGENTS.md and CLAUDE.md are often copies of each other; the SDK keeps one
/// per directory chain, preferring the shallower file and AGENTS.md.
fn dedupe_markdown_rules(rules: Vec<Rule>) -> Vec<Rule> {
    let mut markdown: Vec<&Rule> = rules.iter().filter(|r| r.markdown).collect();
    markdown.sort_by_key(|rule| {
        let depth = rule.path.components().count();
        let agents = rule.path.file_name().is_some_and(|n| n == "AGENTS.md");
        (depth, !agents)
    });
    let mut kept: Vec<(PathBuf, String)> = Vec::new();
    let mut dropped = HashSet::new();
    for rule in markdown {
        let dir = rule.path.parent().unwrap_or(Path::new("/")).to_path_buf();
        let content = rule.content.trim().to_string();
        let duplicate = kept
            .iter()
            .any(|(kept_dir, kept_content)| dir.starts_with(kept_dir) && *kept_content == content);
        if duplicate {
            dropped.insert(rule.path.clone());
        } else {
            kept.push((dir, content));
        }
    }
    rules
        .into_iter()
        .filter(|rule| !dropped.contains(&rule.path))
        .collect()
}

fn git(dir: &Path, args: &[&str]) -> Option<String> {
    let mut cmd = Command::new("git");
    cmd.args(args)
        .current_dir(dir)
        .env("GIT_OPTIONAL_LOCKS", "0");
    match capture_command(&mut cmd, GIT_TIMEOUT, 256 * 1024) {
        Ok((stdout, _, 0)) => Some(stdout),
        _ => None,
    }
}

fn git_toplevel(dir: &Path) -> Option<PathBuf> {
    let top = git(dir, &["rev-parse", "--show-toplevel"])?;
    let top = top.trim();
    (!top.is_empty()).then(|| PathBuf::from(top))
}

fn git_repos(roots: &[PathBuf]) -> (Vec<Value>, bool) {
    let mut repos = Vec::new();
    let mut seen = HashSet::new();
    let mut complete = true;
    for root in roots {
        let Some(top) = git_toplevel(root) else {
            continue;
        };
        if !seen.insert(top.clone()) {
            continue;
        }
        let (status, branch, remote) = std::thread::scope(|scope| {
            let status = scope.spawn(|| {
                git(
                    &top,
                    &["--no-optional-locks", "status", "--short", "--branch"],
                )
            });
            let branch = scope.spawn(|| {
                git(&top, &["symbolic-ref", "--quiet", "--short", "HEAD"])
                    .map(|b| b.trim().to_string())
                    .filter(|b| !b.is_empty())
            });
            let remote = git(&top, &["remote", "get-url", "origin"])
                .map(|r| r.trim().to_string())
                .filter(|r| !r.is_empty());
            (
                status.join().expect("git status"),
                branch.join().expect("git branch"),
                remote,
            )
        });
        if status.is_none() {
            complete = false;
        }
        let mut repo = json!({ "path": top.to_string_lossy() });
        if let Some(status) = status {
            repo["status"] = json!(status);
        }
        if let Some(branch) = branch {
            repo["branchName"] = json!(branch);
        }
        if let Some(remote) = remote {
            repo["isOriginBacked"] = json!(remote.contains("origin.cursor.com"));
            repo["remoteUrl"] = json!(remote);
        }
        repos.push(repo);
    }
    (repos, complete)
}

fn truncate(text: &str, max: usize) -> String {
    if text.len() <= max {
        return text.to_string();
    }
    let mut end = max;
    while end > 0 && !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn concurrent_context_requests_share_a_build_and_expired_entries_refresh() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let entry = CachedContext::default();
        let builds = AtomicUsize::new(0);
        let barrier = std::sync::Barrier::new(8);
        std::thread::scope(|scope| {
            for _ in 0..8 {
                scope.spawn(|| {
                    barrier.wait();
                    assert_eq!(
                        entry
                            .get_or_build(|| {
                                builds.fetch_add(1, Ordering::SeqCst);
                                std::thread::sleep(Duration::from_millis(20));
                                Ok(vec![1])
                            })
                            .unwrap(),
                        vec![1]
                    );
                });
            }
        });
        assert_eq!(builds.load(Ordering::SeqCst), 1);
        entry.0.lock().unwrap().as_mut().unwrap().0 = Instant::now() - CACHE_TTL;
        assert!(entry
            .get_or_build(|| Err(SdkError::Agent("retryable build failure".into())))
            .is_err());
        assert_eq!(entry.get_or_build(|| Ok(vec![2])).unwrap(), vec![2]);
    }

    #[test]
    fn warm_context_is_reused_after_the_short_cache_expires() {
        let entry = CachedContext::default();
        assert_eq!(entry.get_or_build(|| Ok(vec![7])).unwrap(), vec![7]);
        entry.0.lock().unwrap().as_mut().unwrap().0 = Instant::now() - CACHE_TTL;
        assert_eq!(entry.get_if_younger(WARM_TTL).unwrap(), vec![7]);
        entry.0.lock().unwrap().as_mut().unwrap().0 = Instant::now() - WARM_TTL;
        assert!(entry.get_if_younger(WARM_TTL).is_none());
    }

    #[test]
    fn primary_directory_is_part_of_the_context_cache_identity() {
        let root = workspace();
        std::fs::create_dir(root.join("child")).unwrap();
        let roots = vec![root.clone()];
        let child = root.join("child");
        for primary in [&root, &child] {
            let bytes = encode_request_context(ContextSource {
                roots: &roots,
                primary,
                terminals: None,
                project: None,
            })
            .unwrap();
            let context = super::super::wire::decode("RequestContext", &bytes).unwrap();
            assert_eq!(
                context["env"]["processWorkingDirectory"],
                json!(primary.to_string_lossy())
            );
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    fn workspace() -> PathBuf {
        let path = std::env::temp_dir().join(format!("cursor-context-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&path).unwrap();
        path
    }

    #[test]
    fn front_matter_supports_scalars_inline_and_block_lists() {
        let front = parse_front_matter(
            "---\ndescription: \"Use for API work\"\nglobs: src/**/*.ts, *.{js,jsx}\nalwaysApply: false\npaths:\n  - docs/**\n  - 'README.md'\n---\nBody text\n",
        )
        .unwrap();
        assert_eq!(
            front.text("description").as_deref(),
            Some("Use for API work")
        );
        assert_eq!(front.list("globs"), vec!["src/**/*.ts", "*.{js,jsx}"]);
        assert_eq!(front.list("paths"), vec!["docs/**", "README.md"]);
        assert!(!front.flag("alwaysApply"));
        assert_eq!(front.body, "Body text");
        assert!(parse_front_matter("no front matter").is_none());
    }

    #[test]
    fn project_rules_skills_and_git_state_reach_the_request_context() {
        let root = workspace();
        std::fs::write(root.join("AGENTS.md"), "# Project\nUse pnpm.\n").unwrap();
        std::fs::write(root.join("CLAUDE.md"), "# Project\nUse pnpm.\n").unwrap();
        std::fs::create_dir_all(root.join(".cursor/rules")).unwrap();
        std::fs::write(
            root.join(".cursor/rules/style.mdc"),
            "---\nglobs: *.rs\n---\nFour spaces.\n",
        )
        .unwrap();
        std::fs::write(
            root.join(".cursor/rules/always.mdc"),
            "---\nalwaysApply: true\n---\nAlways on.\n",
        )
        .unwrap();
        std::fs::create_dir_all(root.join(".cursor/skills/deploy")).unwrap();
        std::fs::write(
            root.join(".cursor/skills/deploy/SKILL.md"),
            "---\nname: deploy\ndescription: Ship the app\n---\nRun deploy.sh\n",
        )
        .unwrap();
        std::fs::create_dir_all(root.join("packages/web")).unwrap();
        std::fs::write(root.join("packages/web/AGENTS.md"), "Web specific.\n").unwrap();
        let _ = capture_command(
            Command::new("git")
                .args(["init", "-q", "-b", "main"])
                .current_dir(&root),
            Duration::from_secs(10),
            1024,
        );

        let roots = vec![root.clone()];
        let source = ContextSource {
            roots: &roots,
            primary: &root,
            terminals: Some(Path::new("/tmp/terminals")),
            project: Some(Path::new("/tmp/project")),
        };
        let context = request_context_json(source);
        let rules = context["rules"].as_array().unwrap();
        let by_name = |name: &str| {
            rules
                .iter()
                .find(|r| r["fullPath"].as_str().unwrap().ends_with(name))
                .unwrap_or_else(|| panic!("missing rule {name}"))
        };
        assert_eq!(by_name("/AGENTS.md")["type"], json!({"global": {}}));
        assert!(
            rules
                .iter()
                .all(|r| !r["fullPath"].as_str().unwrap().ends_with("CLAUDE.md")),
            "identical CLAUDE.md next to AGENTS.md is deduplicated"
        );
        assert_eq!(
            by_name("style.mdc")["type"],
            json!({"fileGlobbed": {"globs": ["*.rs"]}})
        );
        assert_eq!(by_name("style.mdc")["content"], "Four spaces.");
        assert_eq!(by_name("always.mdc")["type"], json!({"global": {}}));
        assert_eq!(
            by_name("deploy/SKILL.md")["type"],
            json!({"agentFetched": {"description": "Ship the app"}})
        );
        assert_eq!(
            by_name("packages/web/AGENTS.md")["content"],
            "Web specific.\n"
        );
        // Skills under $HOME are loaded too (as upstream does), so only count
        // the ones that live in this workspace.
        let root_prefix = root.to_string_lossy().into_owned();
        let skills: Vec<&Value> = context["agentSkills"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|s| s["fullPath"].as_str().unwrap().starts_with(&root_prefix))
            .collect();
        assert_eq!(skills.len(), 1);
        assert_eq!(skills[0]["description"], "Ship the app");
        assert_eq!(context["env"]["terminalsFolder"], "/tmp/terminals");
        assert_eq!(context["env"]["projectFolder"], "/tmp/project");
        assert_eq!(
            context["env"]["workspacePaths"][0],
            json!(root.to_string_lossy())
        );
        if context["gitRepos"]
            .as_array()
            .is_some_and(|r| !r.is_empty())
        {
            assert_eq!(context["gitRepos"][0]["branchName"], "main");
            assert!(context["gitRepos"][0]["status"]
                .as_str()
                .unwrap()
                .contains("AGENTS.md"));
        }
        // The whole structure must round-trip through the checked-in schema.
        let encoded = encode_request_context(source).unwrap();
        let decoded = super::super::wire::decode("RequestContext", &encoded).unwrap();
        assert_eq!(decoded["rules"].as_array().unwrap().len(), rules.len());
        assert_eq!(decoded["env"]["timeZone"], context["env"]["timeZone"]);
        assert_eq!(
            decoded["projectLayouts"][0]["absPath"],
            json!(root.to_string_lossy())
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn time_zone_is_an_iana_name() {
        let zone = local_time_zone();
        assert!(!zone.is_empty());
        assert!(!zone.starts_with('/'));
    }
}
