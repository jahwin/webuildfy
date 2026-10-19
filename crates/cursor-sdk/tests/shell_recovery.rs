#![cfg(unix)]
use cursor_sdk::Client;
use serde_json::{json, Value};
use std::time::{Duration, Instant};
#[test]
fn pty_survives_host_exit_and_keeps_streams_separate() {
    std::env::set_var(
        "CURSOR_SHELL_SUPERVISOR",
        env!("CARGO_BIN_EXE_cursor-shell-supervisor"),
    );
    if let Ok(root) = std::env::var("CURSOR_PTY_TEST_CHILD") {
        let client = Client::launch(std::path::Path::new(&root), "test", None).unwrap();
        let agent = client
            .post_json("SdkAgentService", "CreateAgent", json!({"options":{}}))
            .unwrap()["agentId"]
            .as_str()
            .unwrap()
            .to_string();
        let shell=client.post_json("SdkAgentService","SpawnShellSession",json!({"agentId":agent,"command":"test -t 0 && test -t 1 && test -t 2 || exit 23; printf 'ready-out'; printf 'ready-err' >&2; read line; printf 'received:%s' \"$line\"; printf 'done-err' >&2"})).unwrap();
        println!("RECOVERY:{}", json!({"agent":agent,"shell":shell}));
        // Exit without destructors: the supervisor must survive an abrupt host exit.
        std::io::Write::flush(&mut std::io::stdout()).unwrap();
        std::process::exit(0);
    }
    let root = std::env::temp_dir().join(format!("cursor-pty-recovery-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&root).unwrap();
    let output = std::process::Command::new(std::env::current_exe().unwrap())
        .args([
            "--exact",
            "pty_survives_host_exit_and_keeps_streams_separate",
            "--nocapture",
        ])
        .env("CURSOR_PTY_TEST_CHILD", &root)
        .env("CURSOR_SDK_STATE_DIR", root.join("state"))
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8(output.stdout).unwrap();
    let record: Value = serde_json::from_str(
        stdout
            .lines()
            .find_map(|line| line.strip_prefix("RECOVERY:"))
            .expect(&stdout),
    )
    .unwrap();
    std::env::set_var("CURSOR_SDK_STATE_DIR", root.join("state"));
    let client = Client::launch(&root, "test", None).unwrap();
    let agent = record["agent"].as_str().unwrap();
    let shell = record["shell"]["shellId"].clone();
    let pid = record["shell"]["pid"].clone();
    client
        .post_json(
            "SdkAgentService",
            "ResumeAgent",
            json!({"agentId":agent,"options":{}}),
        )
        .unwrap();
    let until = Instant::now() + Duration::from_secs(5);
    loop {
        let state = client
            .post_json(
                "SdkAgentService",
                "ReadShellSession",
                json!({"agentId":agent,"shellId":shell}),
            )
            .unwrap();
        assert_eq!(state["pid"], pid);
        assert_eq!(state["running"], true);
        if state["stdout"].as_str().unwrap().contains("ready-out")
            && state["stderr"].as_str().unwrap().contains("ready-err")
        {
            break;
        }
        assert!(Instant::now() < until);
        std::thread::sleep(Duration::from_millis(20));
    }
    client
        .post_json(
            "SdkAgentService",
            "ResizeShellSession",
            json!({"agentId":agent,"shellId":shell,"rows":32,"cols":120}),
        )
        .unwrap();
    client
        .post_json(
            "SdkAgentService",
            "WriteShellStdin",
            json!({"agentId":agent,"shellId":shell,"chars":"hello\n"}),
        )
        .unwrap();
    loop {
        let state = client
            .post_json(
                "SdkAgentService",
                "ReadShellSession",
                json!({"agentId":agent,"shellId":shell}),
            )
            .unwrap();
        if state["running"] == false {
            assert_eq!(state["exitCode"], 0);
            assert_eq!(state["pty"], true);
            assert_eq!(state["stdout"], "ready-outreceived:hello");
            assert_eq!(state["stderr"], "ready-errdone-err");
            break;
        }
        assert!(Instant::now() < until);
        std::thread::sleep(Duration::from_millis(20));
    }
    client
        .post_json("SdkAgentService", "CloseAgent", json!({"agentId":agent}))
        .unwrap();
    drop(client);
    let _ = std::fs::remove_dir_all(root);
}
