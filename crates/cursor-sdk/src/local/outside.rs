use std::path::{Component, Path, PathBuf};

use serde_json::Value;

pub const DEFAULT_OUTSIDE_COMMANDS: &str = "rm, mkdir";

/// Commands the user listed. A blank setting keeps the built-in default so
/// destructive commands still ask before they leave the project.
pub fn outside_commands_from_options(options: &Value) -> Vec<String> {
    let raw = options
        .pointer("/local/outsideCommands")
        .or_else(|| options.get("outsideCommands"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let parsed = parse_command_list(raw);
    if parsed.is_empty() && raw.trim().is_empty() {
        parse_command_list(DEFAULT_OUTSIDE_COMMANDS)
    } else {
        parsed
    }
}

pub fn parse_command_list(raw: &str) -> Vec<String> {
    let mut names = Vec::new();
    for part in raw.split(|c: char| c == ',' || c == '\n' || c == ';') {
        let token = part.trim().trim_matches(|c: char| c == '"' || c == '\'');
        if token.is_empty() {
            continue;
        }
        let base = command_basename(token);
        if base.is_empty()
            || !base
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.')
        {
            continue;
        }
        if !names.contains(&base) {
            names.push(base);
        }
    }
    names
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutsideHit {
    pub commands: Vec<String>,
    pub paths: Vec<String>,
}

/// `Some` when a listed command would run or create something outside `roots`.
pub fn restricted_outside_use(
    restricted: &[String],
    command: &str,
    cwd: &Path,
    roots: &[PathBuf],
) -> Option<OutsideHit> {
    if restricted.is_empty() {
        return None;
    }
    let start = locate(cwd);
    let mut current = start.clone();
    let mut commands = Vec::new();
    let mut paths = Vec::new();
    for (words, carry_cwd) in shell_segments(command) {
        let Some((name, args)) = command_invocation(&words) else {
            if !carry_cwd {
                current = start.clone();
            }
            continue;
        };
        if restricted.iter().any(|item| item == &name) {
            let mut outside = Vec::new();
            if !is_inside(roots, &current) {
                outside.push(current.display().to_string());
            }
            for arg in &args {
                if let Some(path) = path_argument(&current, arg) {
                    if !is_inside(roots, &path) {
                        outside.push(path.display().to_string());
                    }
                }
            }
            if !outside.is_empty() {
                if !commands.contains(&name) {
                    commands.push(name.clone());
                }
                for path in outside {
                    if !paths.contains(&path) {
                        paths.push(path);
                    }
                }
            }
        }
        if name == "cd" {
            current = cd_target(&current, args.first().map(String::as_str));
        }
        if !carry_cwd {
            current = start.clone();
        }
    }
    if commands.is_empty() {
        None
    } else {
        Some(OutsideHit { commands, paths })
    }
}

pub fn materialize_path(workspace: &Path, raw: &str) -> PathBuf {
    let trimmed = raw.trim().trim_matches(|c: char| c == '"' || c == '\'');
    if trimmed.is_empty() || trimmed == "." {
        return locate(workspace);
    }
    locate(&join_path(workspace, trimmed))
}

fn command_invocation(words: &[String]) -> Option<(String, Vec<String>)> {
    let mut index = 0;
    while index < words.len() && is_env_assignment(&words[index]) {
        index += 1;
    }
    while index < words.len() {
        let base = command_basename(&words[index]);
        if matches!(
            base.as_str(),
            "sudo" | "command" | "builtin" | "exec" | "nohup" | "nice" | "time" | "env"
        ) {
            index += 1;
            while index < words.len() && words[index].starts_with('-') {
                index += 1;
            }
            while index < words.len() && is_env_assignment(&words[index]) {
                index += 1;
            }
            continue;
        }
        if base.is_empty() {
            return None;
        }
        return Some((base, words[index + 1..].to_vec()));
    }
    None
}

fn is_env_assignment(word: &str) -> bool {
    let Some((name, _)) = word.split_once('=') else {
        return false;
    };
    !name.is_empty()
        && !name.starts_with('/')
        && !name.starts_with('.')
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
}

fn command_basename(token: &str) -> String {
    Path::new(token)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or(token)
        .to_ascii_lowercase()
}

fn cd_target(cwd: &Path, arg: Option<&str>) -> PathBuf {
    match arg {
        None => home_dir()
            .as_deref()
            .map(locate)
            .unwrap_or_else(|| cwd.to_path_buf()),
        Some("-") => cwd.to_path_buf(),
        Some(arg) => path_argument(cwd, arg).unwrap_or_else(|| cwd.to_path_buf()),
    }
}

fn path_argument(cwd: &Path, token: &str) -> Option<PathBuf> {
    let token = token.trim().trim_matches(|c: char| c == '"' || c == '\'');
    if token.is_empty()
        || token.starts_with('-')
        || token.starts_with("http://")
        || token.starts_with("https://")
    {
        return None;
    }
    let looks_like_path = token.starts_with('/')
        || token.starts_with('~')
        || token == "."
        || token == ".."
        || token.starts_with("./")
        || token.starts_with("../")
        || token.contains('/');
    if !looks_like_path {
        return None;
    }
    Some(locate(&join_path(cwd, token)))
}

fn join_path(cwd: &Path, token: &str) -> PathBuf {
    if let Some(rest) = token.strip_prefix('~') {
        let home = home_dir().unwrap_or_else(|| PathBuf::from("/"));
        return home.join(rest.trim_start_matches('/'));
    }
    let path = Path::new(token);
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        cwd.join(path)
    }
}

fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME").map(PathBuf::from)
}

fn is_inside(roots: &[PathBuf], path: &Path) -> bool {
    let path = locate(path);
    roots.iter().any(|root| {
        let root = locate(root);
        path == root || path.starts_with(&root)
    })
}

fn locate(path: &Path) -> PathBuf {
    let mut ancestor = path;
    let mut suffix = Vec::new();
    let base = loop {
        if let Ok(canonical) = std::fs::canonicalize(ancestor) {
            break canonical;
        }
        match ancestor.file_name() {
            Some(name) => {
                suffix.push(name.to_owned());
                match ancestor.parent() {
                    Some(parent) if parent != ancestor => ancestor = parent,
                    _ => return lexical_normalize(path),
                }
            }
            None => return lexical_normalize(path),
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
    lexical_normalize(&canonical)
}

fn lexical_normalize(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for component in path.components() {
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

/// Words in each simple command. The bool is whether `cd` carries into the next segment.
fn shell_segments(command: &str) -> Vec<(Vec<String>, bool)> {
    let chars: Vec<char> = command.chars().collect();
    let mut segments = Vec::new();
    let mut words = Vec::new();
    let mut current = String::new();
    let mut quote = None;
    let mut index = 0;
    let flush_word = |current: &mut String, words: &mut Vec<String>| {
        if !current.is_empty() {
            words.push(std::mem::take(current));
        }
    };
    let flush_segment =
        |words: &mut Vec<String>, segments: &mut Vec<(Vec<String>, bool)>, carry: bool| {
            if !words.is_empty() {
                segments.push((std::mem::take(words), carry));
            }
        };
    while index < chars.len() {
        let ch = chars[index];
        if let Some(mark) = quote {
            if ch == mark {
                quote = None;
            } else {
                current.push(ch);
            }
            index += 1;
            continue;
        }
        if ch == '"' || ch == '\'' {
            quote = Some(ch);
            index += 1;
            continue;
        }
        if ch == '\\' && index + 1 < chars.len() {
            current.push(chars[index + 1]);
            index += 2;
            continue;
        }
        if ch == '\n' || ch == ';' {
            flush_word(&mut current, &mut words);
            flush_segment(&mut words, &mut segments, true);
            index += 1;
            continue;
        }
        if ch == '|' {
            flush_word(&mut current, &mut words);
            if index + 1 < chars.len() && chars[index + 1] == '|' {
                flush_segment(&mut words, &mut segments, true);
                index += 2;
            } else {
                flush_segment(&mut words, &mut segments, false);
                index += 1;
            }
            continue;
        }
        if ch == '&' {
            flush_word(&mut current, &mut words);
            if index + 1 < chars.len() && chars[index + 1] == '&' {
                flush_segment(&mut words, &mut segments, true);
                index += 2;
            } else {
                flush_segment(&mut words, &mut segments, true);
                index += 1;
            }
            continue;
        }
        if ch.is_whitespace() {
            flush_word(&mut current, &mut words);
            index += 1;
            continue;
        }
        current.push(ch);
        index += 1;
    }
    flush_word(&mut current, &mut words);
    flush_segment(&mut words, &mut segments, true);
    segments
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> (PathBuf, PathBuf) {
        let root = std::env::temp_dir().join(format!("outside-root-{}", uuid::Uuid::new_v4()));
        let outside = std::env::temp_dir().join(format!("outside-other-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        std::fs::create_dir_all(&outside).unwrap();
        (root, outside)
    }

    #[test]
    fn blank_settings_keep_rm_and_mkdir() {
        assert_eq!(
            outside_commands_from_options(&serde_json::json!({})),
            vec!["rm".to_string(), "mkdir".to_string()]
        );
        assert_eq!(
            outside_commands_from_options(
                &serde_json::json!({"local":{"outsideCommands":"mv, cp"}})
            ),
            vec!["mv".to_string(), "cp".to_string()]
        );
    }

    #[test]
    fn listed_commands_outside_the_project_are_reported() {
        let (root, outside) = fixture();
        let restricted = parse_command_list("rm, mkdir");
        assert!(
            restricted_outside_use(&restricted, "rm notes.txt", &root, &[root.clone()]).is_none()
        );
        let hit = restricted_outside_use(
            &restricted,
            &format!("rm {}", outside.join("gone.txt").display()),
            &root,
            &[root.clone()],
        )
        .unwrap();
        assert_eq!(hit.commands, vec!["rm".to_string()]);
        assert!(restricted_outside_use(
            &restricted,
            &format!("cd {} && mkdir nested", outside.display()),
            &root,
            &[root.clone()],
        )
        .is_some());
        assert!(restricted_outside_use(
            &restricted,
            &format!("sudo /bin/rm -rf {}", outside.display()),
            &root,
            &[root.clone()],
        )
        .is_some());
        assert!(restricted_outside_use(
            &restricted,
            &format!("ls {}", outside.display()),
            &root,
            &[root.clone()],
        )
        .is_none());
        assert!(
            restricted_outside_use(&restricted, "rm file", &outside, &[root.clone()]).is_some()
        );
        std::fs::remove_dir_all(root).unwrap();
        std::fs::remove_dir_all(outside).unwrap();
    }
}
