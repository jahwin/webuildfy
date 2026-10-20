//! Deterministic non-interactive shell environment for GUI-launched hosts.
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};
use std::process::Command;

pub(super) const SHELL: &str = "/bin/sh";

pub(super) fn executable(path: &Path) -> bool {
    let Ok(metadata) = path.metadata() else {
        return false;
    };
    if !metadata.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        metadata.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

fn merged_path(inherited: Option<&OsStr>, home: Option<&Path>, rg: Option<&Path>) -> OsString {
    let mut dirs: Vec<PathBuf> = inherited
        .map(std::env::split_paths)
        .into_iter()
        .flatten()
        .filter(|p| p.is_absolute())
        .collect();
    if let Some(home) = home {
        for relative in [
            ".cargo/bin",
            ".local/bin",
            ".volta/bin",
            ".asdf/shims",
            ".local/share/mise/shims",
            ".nvm/current/bin",
            ".local/share/pnpm",
            ".bun/bin",
            "go/bin",
        ] {
            dirs.push(home.join(relative));
        }
    }
    dirs.extend(
        [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        .map(PathBuf::from),
    );
    if let Some(parent) = rg.and_then(Path::parent) {
        dirs.push(parent.to_path_buf());
    }
    let mut seen = std::collections::HashSet::new();
    dirs.retain(|dir| dir.is_dir() && seen.insert(dir.clone()));
    std::env::join_paths(dirs).unwrap_or_else(|_| OsString::from("/usr/bin:/bin:/usr/sbin:/sbin"))
}

pub(super) fn path() -> OsString {
    let inherited = std::env::var_os("PATH");
    let home = std::env::var_os("HOME").map(PathBuf::from);
    merged_path(
        inherited.as_deref(),
        home.as_deref(),
        super::tools::ripgrep_path(),
    )
}

pub(super) fn command(text: &str, cwd: &Path) -> Command {
    let mut command = Command::new(SHELL);
    // Login profiles can replace PATH and print unrelated text. Resolve the
    // host's paths once at launch, then use precisely the shell we advertise.
    command
        .args(["-c", text])
        .current_dir(cwd)
        .env("PATH", path())
        .env("SHELL", SHELL);
    command
}

pub(super) fn quote(text: &str) -> String {
    format!("'{}'", text.replace('\'', "'\\''"))
}

/// Also works with a supervisor retained from an older application version:
/// applying PATH in the command itself happens after its login startup files.
pub(super) fn session_command(text: &str) -> String {
    format!(
        "export PATH={}; export SHELL={};\n{text}",
        quote(&path().to_string_lossy()),
        quote(SHELL)
    )
}

pub(super) fn guidance(restricted: &[String]) -> String {
    let platform = if cfg!(target_os = "macos") {
        "macOS with BSD utilities"
    } else {
        std::env::consts::OS
    };
    let rg = match super::tools::ripgrep_path() {
        Some(path) => format!(" ripgrep: {}.", path.display()),
        None => " ripgrep is unavailable.".into(),
    };
    format!(
        "Shell: {platform}, {}, non-interactive {SHELL}.{rg} Treat successful tool output as authoritative. When multiple independent reads, searches, or checks are needed, issue their tool calls together so they run concurrently. Keep dependent steps and overlapping writes sequential. For one simple shell request, combine safe discovery, action, and verification in one command when practical. Once output confirms the requested action and verification succeeded, finish immediately: do not inspect shell logs or call another tool to verify the same result. Workspace roots are context, not a sandbox. Commands blocked outside those roots: {}. Never bypass a blocked command.",
        std::env::consts::ARCH,
        if restricted.is_empty() {
            "none".into()
        } else {
            restricted.join(", ")
        }
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gui_path_keeps_selected_tools_and_adds_sdk_ripgrep_and_cargo() {
        let root = std::env::temp_dir().join(format!("shell-path-{}", uuid::Uuid::new_v4()));
        for dir in ["chosen", ".cargo/bin", "bundled rg"] {
            std::fs::create_dir_all(root.join(dir)).unwrap();
        }
        let chosen = root.join("chosen");
        let inherited =
            std::env::join_paths([chosen.clone(), PathBuf::from("/usr/bin"), chosen.clone()])
                .unwrap();
        let merged = merged_path(
            Some(&inherited),
            Some(&root),
            Some(&root.join("bundled rg/rg")),
        );
        let paths: Vec<_> = std::env::split_paths(&merged).collect();
        assert_eq!(paths[0], chosen);
        assert_eq!(paths.iter().filter(|p| **p == chosen).count(), 1);
        assert!(paths.contains(&root.join(".cargo/bin")));
        assert!(paths.contains(&root.join("bundled rg")));
        let output = Command::new(SHELL)
            .args(["-c", &format!("printf %s {}", quote("a'b $HOME `false`"))])
            .output()
            .unwrap();
        assert_eq!(output.stdout, b"a'b $HOME `false`");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn shell_can_run_the_ripgrep_discovered_by_file_tools() {
        if super::super::tools::ripgrep_path().is_none() {
            return;
        }
        let output = command("rg --version", &std::env::temp_dir())
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert!(String::from_utf8_lossy(&output.stdout).contains("ripgrep"));
    }
}
