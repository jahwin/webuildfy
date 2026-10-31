use std::path::{Component, Path, PathBuf};

use serde_json::Value;

pub const DEFAULT_OUTSIDE_COMMANDS: &str = "rm, mkdir";

/// Commands the user listed. A blank setting keeps the built-in default so
/// listed commands remain blocked outside the project.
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
    for part in raw.split([',', '\n', ';']) {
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

pub fn check_shell(
    restricted: &[String],
    command: &str,
    cwd: &Path,
    roots: &[PathBuf],
) -> Result<(), crate::error::SdkError> {
    if let Some(hit) = restricted_outside_use(restricted, command, cwd, roots) {
        return Err(crate::error::SdkError::Agent(format!(
            "Blocked by Outside project settings: {} cannot operate outside the registered project roots ({}). Change Settings to allow this action; do not retry through another tool or script.",
            hit.commands.join(", "), hit.paths.join(", ")
        )));
    }
    Ok(())
}

/// A persistent program may have changed its own cwd since launch. Do not
/// assume that its initial directory still makes a listed stdin command safe.
pub(super) fn check_stdin(
    restricted: &[String],
    chars: &str,
    roots: &[PathBuf],
) -> Result<(), crate::error::SdkError> {
    if blocks_development_build(chars, Path::new("/__unresolved_stdin_directory__")) {
        return Err(crate::error::SdkError::Agent("Build commands are disabled during coding tasks. Use lint, formatting or non-emitting checks instead.".into()));
    }
    check_shell(
        restricted,
        chars,
        Path::new("/__unresolved_stdin_directory__"),
        roots,
    )
}

/// `Some` when a listed command would run or create something outside `roots`.
pub fn restricted_outside_use(
    restricted: &[String],
    command: &str,
    cwd: &Path,
    roots: &[PathBuf],
) -> Option<OutsideHit> {
    restricted_use(restricted, command, cwd, roots, 0)
}

fn restricted_use(
    restricted: &[String],
    command: &str,
    cwd: &Path,
    roots: &[PathBuf],
    depth: usize,
) -> Option<OutsideHit> {
    if restricted.is_empty() {
        return None;
    }
    if depth > 8 {
        return Some(OutsideHit {
            commands: restricted.to_vec(),
            paths: vec!["nested shell command could not be resolved".into()],
        });
    }
    let start = locate(cwd);
    let mut current = start.clone();
    let mut commands = Vec::new();
    let mut paths = Vec::new();
    for script in substitutions(command) {
        if let Some(hit) = restricted_use(
            restricted,
            &script,
            Path::new("/__unresolved_substitution_directory__"),
            roots,
            depth + 1,
        ) {
            commands.extend(hit.commands);
            paths.extend(hit.paths);
        }
    }
    for (words, carry_cwd) in shell_segments(command) {
        let Some((name, args, wrapper_cwd)) = command_invocation(&words) else {
            if !carry_cwd {
                current = start.clone();
            }
            continue;
        };
        let invocation_cwd = wrapper_cwd
            .as_deref()
            .map(|path| cd_target(&current, Some(path)))
            .unwrap_or_else(|| current.clone());
        if words.iter().any(|word| command_basename(word) == "env") {
            if let Some(index) = words
                .iter()
                .position(|word| word == "-S" || word == "--split-string")
            {
                if let Some(script) = words.get(index + 1) {
                    if let Some(hit) =
                        restricted_use(restricted, script, &invocation_cwd, roots, depth + 1)
                    {
                        commands.extend(hit.commands);
                        paths.extend(hit.paths);
                    }
                }
            }
        }
        if name == "eval" {
            if let Some(hit) = restricted_use(
                restricted,
                &args.join(" "),
                &invocation_cwd,
                roots,
                depth + 1,
            ) {
                commands.extend(hit.commands);
                paths.extend(hit.paths);
            }
        }
        // Inspect explicit shell wrappers as commands, not opaque strings.
        if matches!(name.as_str(), "sh" | "bash" | "zsh" | "dash" | "ksh") {
            if let Some(index) = args
                .iter()
                .position(|arg| arg.starts_with('-') && arg[1..].contains('c'))
            {
                if let Some(script) = args.get(index + 1) {
                    // Positional parameters and substitutions cannot safely be
                    // resolved statically; the recursive check fails closed.
                    if let Some(hit) =
                        restricted_use(restricted, script, &invocation_cwd, roots, depth + 1)
                    {
                        commands.extend(hit.commands);
                        paths.extend(hit.paths);
                    }
                }
            }
        }
        // xargs/find can invoke a listed command without naming it as the
        // first executable. Conservatively refuse these indirect invocations;
        // use an explicit command with inspectable target paths instead.
        if matches!(name.as_str(), "xargs" | "find") {
            for arg in &args {
                let invoked = command_basename(arg);
                if restricted.contains(&invoked)
                    || (arg == "-delete" && restricted.iter().any(|c| c == "rm"))
                {
                    commands.push(if arg == "-delete" {
                        "rm".into()
                    } else {
                        invoked
                    });
                    paths.push(
                        "indirect target paths; use an explicit command inside the project".into(),
                    );
                }
            }
        }
        if restricted.iter().any(|item| item == &name) {
            let mut outside = Vec::new();
            if !is_inside(roots, &invocation_cwd) {
                outside.push(invocation_cwd.display().to_string());
            }
            for arg in &args {
                let expanded = expand_home(arg);
                if expanded.contains(['$', '`'])
                    || (expanded.starts_with('~') && !expanded.starts_with("~/"))
                {
                    outside.push("unresolved shell expansion; use explicit project paths".into());
                    continue;
                }
                if let Some(path) = path_argument(&invocation_cwd, arg) {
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
        if name.contains(['$', '`']) {
            commands.extend_from_slice(restricted);
            paths.push("unresolved command name; use an explicit executable and paths".into());
        }
        if name == "cd" {
            current = cd_target(
                &current,
                args.iter()
                    .find(|arg| !arg.starts_with('-') || arg.as_str() == "-")
                    .map(String::as_str),
            );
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

fn command_invocation(words: &[String]) -> Option<(String, Vec<String>, Option<String>)> {
    let mut index = 0;
    let mut wrapper_cwd = None;
    while index < words.len()
        && matches!(
            words[index].as_str(),
            "then" | "do" | "else" | "!" | "{" | "("
        )
    {
        index += 1;
    }
    while index < words.len() && is_env_assignment(&words[index]) {
        index += 1;
    }
    while index < words.len() {
        let base = command_basename(words[index].trim_start_matches(['(', '{']));
        if matches!(
            base.as_str(),
            "sudo" | "command" | "builtin" | "exec" | "nohup" | "nice" | "time" | "env"
        ) {
            index += 1;
            while index < words.len() && words[index].starts_with('-') {
                let option = words[index].as_str();
                if matches!(base.as_str(), "env" | "sudo") {
                    if let Some(path) = option.strip_prefix("--chdir=") {
                        wrapper_cwd = Some(path.to_string());
                    }
                }
                index += 1;
                if matches!(
                    (base.as_str(), option),
                    (
                        "sudo",
                        "-u" | "-g"
                            | "-h"
                            | "-p"
                            | "-C"
                            | "-T"
                            | "--user"
                            | "--group"
                            | "-D"
                            | "--chdir"
                    ) | ("env", "-u" | "--unset" | "-C" | "--chdir")
                        | ("nice", "-n" | "--adjustment")
                ) {
                    if matches!(
                        (base.as_str(), option),
                        ("env", "-C" | "--chdir") | ("sudo", "-D" | "--chdir")
                    ) {
                        if let Some(path) = words.get(index) {
                            wrapper_cwd = Some(path.clone());
                        }
                    }
                    index += usize::from(index < words.len());
                }
            }
            while index < words.len() && is_env_assignment(&words[index]) {
                index += 1;
            }
            continue;
        }
        if base.is_empty() {
            return None;
        }
        return Some((base, words[index + 1..].to_vec(), wrapper_cwd));
    }
    None
}

/// Extract executable substitutions, respecting literal single quotes. The
/// extracted commands pass through the same checks, including nested shells.
fn substitutions(command: &str) -> Vec<String> {
    let chars: Vec<_> = command.chars().collect();
    let mut found = Vec::new();
    let mut index = 0;
    let mut single = false;
    let mut double = false;
    while index < chars.len() {
        let ch = chars[index];
        if ch == '\\' && !single {
            index += 2;
            continue;
        }
        if ch == '\'' && !double {
            single = !single;
            index += 1;
            continue;
        }
        if ch == '"' && !single {
            double = !double;
            index += 1;
            continue;
        }
        if !single && ch == '`' {
            let start = index + 1;
            index = start;
            while index < chars.len() && chars[index] != '`' {
                if chars[index] == '\\' {
                    index += 1;
                }
                index += 1;
            }
            found.push(chars[start..index.min(chars.len())].iter().collect());
        } else if !single && matches!(ch, '$' | '<' | '>') && chars.get(index + 1) == Some(&'(') {
            let start = index + 2;
            index = start;
            let mut depth = 1;
            let mut quote = None;
            while index < chars.len() {
                let current = chars[index];
                if current == '\\' && quote != Some('\'') {
                    index += 2;
                    continue;
                }
                if let Some(mark) = quote {
                    if current == mark {
                        quote = None;
                    }
                } else if current == '\'' || current == '"' {
                    quote = Some(current);
                } else if current == '(' {
                    depth += 1;
                } else if current == ')' {
                    depth -= 1;
                    if depth == 0 {
                        break;
                    }
                }
                index += 1;
            }
            found.push(chars[start..index.min(chars.len())].iter().collect());
        }
        index += 1;
    }
    found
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
        Some("-") => PathBuf::from("/__unresolved_previous_directory__"),
        Some(arg) if expand_home(arg).contains(['$', '`']) => {
            PathBuf::from("/__unresolved_shell_directory__")
        }
        Some(arg) => path_argument(cwd, arg).unwrap_or_else(|| cwd.to_path_buf()),
    }
}

fn path_argument(cwd: &Path, token: &str) -> Option<PathBuf> {
    let expanded = expand_home(token);
    let token = expanded.as_str();
    let token = if token.starts_with('-') {
        token
            .split_once('=')
            .map(|(_, value)| value)
            .unwrap_or(token)
    } else {
        token
    };
    let token = token.trim().trim_matches(|c: char| c == '"' || c == '\'');
    if token.is_empty()
        || token.starts_with('-')
        || token.starts_with("http://")
        || token.starts_with("https://")
    {
        return None;
    }
    // Bare filenames matter too: they may be symlinks to outside targets.
    Some(locate(&join_path(cwd, token)))
}

fn expand_home(token: &str) -> String {
    let Some(home) = home_dir() else {
        return token.to_string();
    };
    token
        .replace("${HOME}", &home.to_string_lossy())
        .replace("$HOME/", &format!("{}/", home.display()))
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

pub(super) fn is_inside(roots: &[PathBuf], path: &Path) -> bool {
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

    #[test]
    fn restrictions_cover_wrappers_expansions_and_relative_symlink_targets() {
        let (root, outside) = fixture();
        let roots = std::slice::from_ref(&root);
        let restricted = parse_command_list("rm, mkdir, cp");
        for command in [
            format!("sudo -u root rm {}/file", outside.display()),
            format!("env -C {} rm file", outside.display()),
            format!("env -C {} sh -c 'rm file'", outside.display()),
            format!("cd -- {} && rm file", outside.display()),
            format!("sudo -D {} rm file", outside.display()),
            format!("env --chdir={} rm file", outside.display()),
            format!("env -S 'rm {}/file'", outside.display()),
            format!("sh -c 'rm {}/file'", outside.display()),
            format!("cp file --target-directory={}", outside.display()),
            format!("echo \"$(rm {}/file)\"", outside.display()),
            format!("echo `rm {}/file`", outside.display()),
            format!("if true; then rm {}/file; fi", outside.display()),
            format!("eval 'rm {}/file'", outside.display()),
            "rm \"$DEST/file\"".into(),
            "cd \"$DEST\"; rm file".into(),
            "xargs rm".into(),
        ] {
            assert!(
                restricted_outside_use(&restricted, &command, &root, roots).is_some(),
                "missed {command}"
            );
        }
        for command in [
            "rm local.txt",
            "mkdir src",
            "printf '%s' '$(rm /outside/file)'",
            "cd src && rm local.txt",
            "sh -c 'rm local.txt'",
        ] {
            assert!(
                restricted_outside_use(&restricted, command, &root, roots).is_none(),
                "unexpected restriction for {command}"
            );
        }
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&outside, root.join("external")).unwrap();
            assert!(
                restricted_outside_use(&restricted, "cd external; rm file", &root, roots).is_some()
            );
            assert!(restricted_outside_use(&restricted, "rm external", &root, roots).is_some());
        }
        std::fs::remove_dir_all(root).unwrap();
        std::fs::remove_dir_all(outside).unwrap();
    }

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
        assert!(restricted_outside_use(
            &restricted,
            "rm notes.txt",
            &root,
            std::slice::from_ref(&root)
        )
        .is_none());
        let hit = restricted_outside_use(
            &restricted,
            &format!("rm {}", outside.join("gone.txt").display()),
            &root,
            std::slice::from_ref(&root),
        )
        .unwrap();
        assert_eq!(hit.commands, vec!["rm".to_string()]);
        assert!(restricted_outside_use(
            &restricted,
            &format!("cd {} && mkdir nested", outside.display()),
            &root,
            std::slice::from_ref(&root),
        )
        .is_some());
        assert!(restricted_outside_use(
            &restricted,
            &format!("sudo /bin/rm -rf {}", outside.display()),
            &root,
            std::slice::from_ref(&root),
        )
        .is_some());
        assert!(restricted_outside_use(
            &restricted,
            &format!("ls {}", outside.display()),
            &root,
            std::slice::from_ref(&root),
        )
        .is_none());
        assert!(restricted_outside_use(
            &restricted,
            "rm file",
            &outside,
            std::slice::from_ref(&root)
        )
        .is_some());
        std::fs::remove_dir_all(root).unwrap();
        std::fs::remove_dir_all(outside).unwrap();
    }
}

/// Protect running previews from build output being overwritten by agent checks.
pub fn blocks_development_build(command: &str, cwd: &Path) -> bool {
    development_build(command, cwd, 0)
}
fn development_build(command: &str, cwd: &Path, depth: usize) -> bool {
    if depth > 8 { return true; }
    if substitutions(command).iter().any(|s| development_build(s, cwd, depth + 1)) { return true; }
    let mut directory = cwd.to_path_buf();
    for (words, _) in shell_segments(command) {
        let Some((name, args, _)) = command_invocation(&words) else { continue; };
        if name == "cd" { if let Some(path) = args.first() { directory = materialize_path(&directory, path); } continue; }
        if matches!(name.as_str(), "sh"|"bash"|"zsh"|"fish") && args.iter().any(|s| s.starts_with('-') && s.contains('c')) {
            if args.last().is_some_and(|s| development_build(s, &directory, depth+1)) { return true; }
        }
        if matches!(name.as_str(), "npx"|"bunx") {
            let inner=args.iter().filter(|a| !a.starts_with('-')).cloned().collect::<Vec<_>>().join(" ");
            if development_build(&inner, &directory, depth+1) { return true; }
        }
        let build_word=|s: &str| s=="build" || s.starts_with("build:") || s.ends_with(":build");
        if matches!(name.as_str(), "make"|"gmake"|"ninja"|"xcodebuild"|"msbuild"|"webpack"|"rollup") { return true; }
        if matches!(name.as_str(), "next"|"vite"|"nuxt"|"astro"|"ng"|"cargo"|"swift"|"dotnet"|"go"|"docker"|"cmake") && args.iter().any(|a| build_word(a) || a=="--build" || a=="buildx") { return true; }
        if name=="tsc" && (!args.iter().any(|a| a=="--noEmit" || a=="--noEmit=true") || args.windows(2).any(|a| a[0]=="--noEmit" && a[1]=="false") || args.iter().any(|a| a=="-b" || a=="--build")) { return true; }
        if matches!(name.as_str(), "npm"|"pnpm"|"yarn"|"bun") {
            if args.iter().any(|a| build_word(a)) { return true; }
            let mut rest=args.iter().filter(|a| !a.starts_with('-'));
            let first=rest.next().map(String::as_str).unwrap_or("");
            let script=if matches!(first,"run"|"run-script") { rest.next().map(String::as_str).unwrap_or("") } else { first };
            if matches!(script,"exec"|"dlx") {
                if development_build(&rest.cloned().collect::<Vec<_>>().join(" "), &directory, depth+1) { return true; }
            } else if !script.is_empty() {
                if let Ok(bytes)=std::fs::read(directory.join("package.json")) {
                    if let Ok(package)=serde_json::from_slice::<Value>(&bytes) {
                        for key in [format!("pre{script}"),script.to_string(),format!("post{script}")] {
                            if package["scripts"][&key].as_str().is_some_and(|s| development_build(s,&directory,depth+1)) { return true; }
                        }
                    }
                }
            }
        }
    }
    false
}

#[cfg(test)]
mod development_checks_tests {
    use super::*;
    #[test]
    fn permits_checks_but_blocks_builds_and_wrappers() {
        let root=std::env::temp_dir().join(format!("development-policy-{}",uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        for cmd in ["npm run lint", "pnpm format", "npx prettier --check .", "npx eslint .", "tsc --noEmit", "npm test", "echo npm run build"] { assert!(!blocks_development_build(cmd,&root),"{cmd}"); }
        for cmd in ["npm run build", "pnpm build:prod", "yarn workspace web build", "npx next build", "npm exec vite build", "npm run lint && npm run build", "bash -lc 'npm run build'", "tsc -b", "tsc", "cargo build", "swift build"] { assert!(blocks_development_build(cmd,&root),"{cmd}"); }
        std::fs::write(root.join("package.json"),r#"{"scripts":{"lint":"eslint .","prelint":"npm run build","build":"vite build"}}"#).unwrap();
        assert!(blocks_development_build("npm run lint",&root));
        std::fs::remove_dir_all(root).unwrap();
    }
}
