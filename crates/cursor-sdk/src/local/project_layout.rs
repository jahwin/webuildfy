//! Compact orientation sent with the first request, using the upstream
//! projectLayouts field. Names only: source contents remain on-demand.
use std::collections::BTreeMap;
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::time::Duration;

use serde_json::{json, Value};

use super::tools::{capture_command, ripgrep_path};

const SCAN_BYTES: usize = 1024 * 1024;
const SCAN_TIMEOUT: Duration = Duration::from_secs(1);
const MAX_NODES: usize = 256;
const MAX_PATH_BYTES: usize = 16 * 1024;
const MAX_DEPTH: usize = 12;
const EXCLUDED: &[&str] = &[
    ".git",
    "node_modules",
    "target",
    "dist",
    "build",
    ".next",
    "vendor",
    ".venv",
    "venv",
    "__pycache__",
    ".build",
    "Pods",
];

#[derive(Default)]
struct Directory {
    dirs: BTreeMap<String, Directory>,
    files: Vec<String>,
}

impl Directory {
    fn insert(&mut self, parts: &[&str], root: &Path, budget: &mut Budget) {
        let Some((name, rest)) = parts.split_first() else {
            return;
        };
        let path = root.join(name);
        if rest.is_empty() {
            if budget.take(name.len()) {
                self.files.push((*name).to_string());
            }
        } else {
            if !self.dirs.contains_key(*name) {
                if !budget.take(path.as_os_str().len()) {
                    return;
                }
                self.dirs.insert((*name).to_string(), Self::default());
            }
            self.dirs
                .get_mut(*name)
                .expect("layout directory")
                .insert(rest, &path, budget);
        }
    }

    fn json(&self, root: &Path) -> Value {
        json!({
            "absPath": root.to_string_lossy(),
            "childrenDirs": self.dirs.iter().map(|(name, dir)| dir.json(&root.join(name))).collect::<Vec<_>>(),
            "childrenFiles": self.files.iter().map(|name| json!({"name": name})).collect::<Vec<_>>(),
            // A map is a bounded orientation aid, never an exhaustive listing.
            "childrenWereProcessed": false,
        })
    }
}

struct Budget {
    nodes: usize,
    bytes: usize,
}

impl Budget {
    fn take(&mut self, bytes: usize) -> bool {
        if self.nodes == 0 || self.bytes < bytes {
            return false;
        }
        self.nodes -= 1;
        self.bytes -= bytes;
        true
    }
}

fn priority(path: &str) -> (bool, usize, &str) {
    let name = path.rsplit('/').next().unwrap_or(path);
    let landmark = matches!(
        name,
        "Cargo.toml"
            | "package.json"
            | "Package.swift"
            | "pyproject.toml"
            | "go.mod"
            | "CMakeLists.txt"
            | "Makefile"
            | "README.md"
            | "AGENTS.md"
            | "tsconfig.json"
            | "main.rs"
            | "lib.rs"
            | "main.go"
            | "main.py"
            | "app.py"
            | "index.ts"
            | "index.tsx"
            | "App.swift"
    );
    (!landmark, path.bytes().filter(|b| *b == b'/').count(), path)
}

fn layout_from_files(root: &Path, mut files: Vec<String>, budget: &mut Budget) -> Value {
    files.sort_by(|a, b| priority(a).cmp(&priority(b)));
    files.dedup();
    let mut tree = Directory::default();
    for file in files {
        let path = Path::new(&file);
        if !path.components().all(|c| matches!(c, Component::Normal(_))) {
            continue;
        }
        let parts: Vec<_> = file.split('/').collect();
        if parts.len() > MAX_DEPTH || parts.iter().any(|part| EXCLUDED.contains(part)) {
            continue;
        }
        tree.insert(&parts, root, budget);
        if budget.nodes == 0 {
            break;
        }
    }
    tree.json(root)
}

fn files(root: &Path) -> Vec<String> {
    if let Some(rg) = ripgrep_path() {
        let mut command = Command::new(rg);
        command.args([
            "--files",
            "--null",
            "--hidden",
            "--no-require-git",
            "--no-config",
            "--color=never",
        ]);
        // Do not follow symlinks or enumerate dependency/build trees.
        for name in EXCLUDED {
            command.arg("--glob").arg(format!("!**/{name}/**"));
        }
        command.current_dir(root);
        if let Ok((stdout, _, code)) = capture_command(&mut command, SCAN_TIMEOUT, SCAN_BYTES) {
            if code == 0 || code == 1 {
                // Ignore any trailing path cut off by the capture limit. NUL
                // delimiters also preserve filenames containing newlines.
                return stdout
                    .split_inclusive('\0')
                    .filter_map(|p| p.strip_suffix('\0'))
                    .filter(|p| !p.is_empty())
                    .map(str::to_string)
                    .collect();
            }
        }
    }
    // Without rg, avoid inventing gitignore semantics: show only top-level
    // entries, leaving deeper inspection to explicit tools.
    std::fs::read_dir(root)
        .into_iter()
        .flatten()
        .flatten()
        .take(MAX_NODES)
        .filter_map(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            let kind = entry.file_type().ok()?;
            (kind.is_file() && !name.starts_with('.')).then_some(name)
        })
        .collect()
}

pub(super) fn project_layouts(roots: &[PathBuf]) -> Vec<Value> {
    let mut budget = Budget {
        nodes: MAX_NODES,
        bytes: MAX_PATH_BYTES,
    };
    roots
        .iter()
        .enumerate()
        .filter_map(|(index, root)| {
            if !budget.take(root.as_os_str().len()) {
                return None;
            }
            // Reserve a fair share for the remaining roots in a workspace.
            let remaining = roots.len() - index;
            let mut share = Budget {
                nodes: budget.nodes / remaining,
                bytes: budget.bytes / remaining,
            };
            let allotted = (share.nodes, share.bytes);
            let layout = layout_from_files(root, files(root), &mut share);
            budget.nodes -= allotted.0 - share.nodes;
            budget.bytes -= allotted.1 - share.bytes;
            Some(layout)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discovery_respects_ignores_and_keeps_multiple_workspace_roots() {
        if ripgrep_path().is_none() {
            return;
        }
        let root = std::env::temp_dir().join(format!("cursor-layout-{}", uuid::Uuid::new_v4()));
        let a = root.join("a");
        let b = root.join("b");
        for root in [&a, &b] {
            std::fs::create_dir_all(root.join("src")).unwrap();
            std::fs::write(root.join("Cargo.toml"), "").unwrap();
            std::fs::write(root.join("src/main.rs"), "").unwrap();
        }
        std::fs::write(a.join(".gitignore"), "ignored/\n").unwrap();
        for name in ["ignored", "node_modules", "target"] {
            std::fs::create_dir(a.join(name)).unwrap();
            std::fs::write(a.join(name).join("secret.rs"), "").unwrap();
        }
        for i in 0..500 {
            std::fs::write(a.join(format!("src/file-{i}.rs")), "").unwrap();
        }
        let layouts = project_layouts(&[a.clone(), b.clone()]);
        assert_eq!(layouts.len(), 2);
        let text = serde_json::to_string(&layouts).unwrap();
        assert!(!text.contains("secret.rs"));
        assert!(text.len() < MAX_PATH_BYTES + MAX_NODES * 150);
        for (layout, root) in layouts.iter().zip([a, b]) {
            assert_eq!(layout["absPath"], json!(root.to_string_lossy()));
            assert!(layout.to_string().contains("main.rs"));
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn landmarks_are_prioritized_and_paths_are_bounded() {
        let mut files: Vec<_> = (0..1000).map(|i| format!("data/{i}/item.txt")).collect();
        files.extend(
            [
                "src/main.rs",
                "Cargo.toml",
                "crates/core/Cargo.toml",
                "target/debug/output",
                "../outside",
                "/absolute",
            ]
            .map(str::to_string),
        );
        let mut budget = Budget {
            nodes: 8,
            bytes: MAX_PATH_BYTES,
        };
        let tree = layout_from_files(Path::new("/project"), files, &mut budget);
        let text = tree.to_string();
        assert!(text.contains("Cargo.toml"));
        assert!(text.contains("main.rs"));
        assert!(text.contains("/project/crates/core"));
        assert!(
            !text.contains("outside") && !text.contains("absolute") && !text.contains("target")
        );
        assert_eq!(tree["childrenWereProcessed"], false);
        assert_eq!(budget.nodes, 0);
    }

    #[test]
    fn names_with_unicode_and_newlines_round_trip_through_wire() {
        let mut budget = Budget {
            nodes: MAX_NODES,
            bytes: MAX_PATH_BYTES,
        };
        let tree = layout_from_files(
            Path::new("/project"),
            vec!["src/café\n.rs".into()],
            &mut budget,
        );
        let wire = super::super::wire::encode("RequestContext", &json!({"projectLayouts": [tree]}))
            .unwrap();
        let decoded = super::super::wire::decode("RequestContext", &wire).unwrap();
        assert_eq!(
            decoded["projectLayouts"][0]["childrenDirs"][0]["childrenFiles"][0]["name"],
            "café\n.rs"
        );
    }
}
