//! Native protocol smoke test: no account, network inference, login, or project edits.
use serde_json::{json, Value};
use std::io::{BufRead, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

fn next(rx: &mpsc::Receiver<Value>, predicate: impl Fn(&Value) -> bool) -> Value {
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let value = rx
            .recv_timeout(deadline.saturating_duration_since(Instant::now()))
            .expect("coding host response");
        if predicate(&value) {
            return value;
        }
    }
}

#[test]
#[ignore = "Requires WEBUILDFY_CODEX_BIN pointing to an official native Codex executable."]
fn native_codex_uses_existing_host_commands_and_cursor_can_be_selected_again() {
    let executable = std::env::var("WEBUILDFY_CODEX_BIN").expect("Set WEBUILDFY_CODEX_BIN");
    let root = std::env::temp_dir().join(format!("webuildfy-codex-host-{}", std::process::id()));
    std::fs::create_dir_all(root.join("project")).unwrap();
    let mut child = Command::new(env!("CARGO_BIN_EXE_webuildfy-agent"))
        .env("HOME", &root)
        .env("WEBUILDFY_CODEX_BIN", &executable)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let stdout = child.stdout.take().unwrap();
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for line in std::io::BufReader::new(stdout).lines() {
            let Ok(line) = line else { break };
            let Ok(value) = serde_json::from_str::<Value>(&line) else {
                continue;
            };
            if tx.send(value).is_err() {
                break;
            }
        }
    });
    let mut input = child.stdin.take().unwrap();
    let mut send = |value: Value| {
        writeln!(input, "{value}").unwrap();
        input.flush().unwrap();
    };
    next(&rx, |v| v["kind"] == "ready");
    let credentials = json!({"runtime":"codex","codexExecutable":executable});
    send(json!({"id":"account","cmd":"codexAccount","credentials":credentials}));
    let account = next(&rx, |v| v["id"] == "account");
    assert_eq!(account["ok"], true, "{account}");
    assert_eq!(account["data"]["account"]["authenticated"], false);
    let project =
        json!({"projectId":42,"primaryProjectPath":root.join("project"),"name":"Smoke test"});
    send(json!({"id":"prepare","cmd":"prepare","credentials":credentials,"project":project}));
    let prepared = next(&rx, |v| v["id"] == "prepare");
    assert_eq!(prepared["ok"], true, "{prepared}");
    assert_eq!(prepared["data"]["ready"], false);
    send(json!({"id":"run","cmd":"run","projectId":42,"task":"Describe this project"}));
    let run = next(&rx, |v| v["id"] == "run");
    assert_eq!(run["ok"], true, "{run}");
    let finished = next(&rx, |v| {
        v.pointer("/payload/lastCommandSummaryStatus") == Some(&json!("error"))
    });
    assert!(finished["payload"]["lastCommandSummary"]
        .as_str()
        .unwrap()
        .contains("Sign in"));
    // Wait for the run record to finish before switching providers.
    next(&rx, |v| {
        v.pointer("/payload/type") == Some(&json!("webuildfy-coding-runs"))
            && v.pointer("/payload/runs/0/status") == Some(&json!("idle"))
    });
    send(
        json!({"id":"cursor","cmd":"configure","credentials":{"runtime":"rust"},"project":project}),
    );
    let cursor = next(&rx, |v| v["id"] == "cursor");
    assert_eq!(cursor["ok"], true, "{cursor}");
    assert_eq!(cursor["data"]["runtime"], "rust");
    send(json!({"id":"shutdown","cmd":"shutdown"}));
    next(&rx, |v| v["id"] == "shutdown");
    assert!(child.wait().unwrap().success());
    std::fs::remove_dir_all(root).unwrap();
}
