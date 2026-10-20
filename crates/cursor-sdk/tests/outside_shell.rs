#![cfg(unix)]
use cursor_sdk::Client;
use serde_json::{json, Value};
use std::path::Path;
use std::time::{Duration, Instant};

fn completed(client: &Client, agent: &str, shell: &Value) -> Value {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let state = client
            .post_json(
                "SdkAgentService",
                "ReadShellSession",
                json!({"agentId":agent, "shellId":shell["shellId"]}),
            )
            .unwrap();
        if state["running"] == false {
            return state;
        }
        assert!(Instant::now() < deadline, "shell did not complete");
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn outside_shells_obey_settings_and_gui_launch_finds_tools() {
    if let Ok(root) = std::env::var("CURSOR_OUTSIDE_TEST_CHILD") {
        let root = Path::new(&root);
        let workspace = root.join("workspace");
        let outside = root.join("outside");
        let client = Client::launch(&workspace, "test", None).unwrap();
        let agent = client
            .post_json(
                "SdkAgentService",
                "CreateAgent",
                json!({"options":{"local":{"outsideCommands":"rm, mkdir"}}}),
            )
            .unwrap()["agentId"]
            .as_str()
            .unwrap()
            .to_string();
        let shell = client.post_json("SdkAgentService", "SpawnShellSession", json!({"agentId":agent, "cwd":outside, "command":"rg --version; printf '%s' \"$SHELL\""})).unwrap();
        let state = completed(&client, &agent, &shell);
        assert_eq!(state["exitCode"], 0);
        assert!(state["stdout"]
            .as_str()
            .unwrap()
            .contains("ripgrep fixture"));
        assert!(state["stdout"].as_str().unwrap().contains("/bin/sh"));
        assert!(client
            .post_json(
                "SdkAgentService",
                "SpawnShellSession",
                json!({"agentId":agent, "cwd":outside, "command":"rm keep.txt"})
            )
            .unwrap_err()
            .to_string()
            .contains("Blocked by Outside project settings"));
        assert_eq!(
            std::fs::read_to_string(outside.join("keep.txt")).unwrap(),
            "keep"
        );
        let shell = client
            .post_json(
                "SdkAgentService",
                "SpawnShellSession",
                json!({"agentId":agent, "cwd":workspace, "command":"mkdir allowed"}),
            )
            .unwrap();
        assert_eq!(completed(&client, &agent, &shell)["exitCode"], 0);
        assert!(workspace.join("allowed").is_dir());
        let shell = client.post_json("SdkAgentService", "SpawnShellSession", json!({"agentId":agent, "cwd":workspace, "command":"read line; printf '%s' \"$line\""})).unwrap();
        assert!(client
            .post_json(
                "SdkAgentService",
                "WriteShellStdin",
                json!({"agentId":agent, "shellId":shell["shellId"], "chars":"rm keep.txt\n"})
            )
            .unwrap_err()
            .to_string()
            .contains("Blocked by Outside project settings"));
        client
            .post_json(
                "SdkAgentService",
                "WriteShellStdin",
                json!({"agentId":agent, "shellId":shell["shellId"], "chars":"hello\n"}),
            )
            .unwrap();
        assert_eq!(completed(&client, &agent, &shell)["stdout"], "hello");
        client
            .post_json("SdkAgentService", "CloseAgent", json!({"agentId":agent}))
            .unwrap();
        return;
    }
    let root = std::env::temp_dir().join(format!("cursor-outside-shell-{}", uuid::Uuid::new_v4()));
    for name in ["workspace", "outside", "bundled tools"] {
        std::fs::create_dir_all(root.join(name)).unwrap();
    }
    std::fs::write(root.join("outside/keep.txt"), "keep").unwrap();
    let rg = root.join("bundled tools/rg");
    std::fs::write(&rg, "#!/bin/sh\nprintf 'ripgrep fixture\\n'\n").unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&rg, std::fs::Permissions::from_mode(0o700)).unwrap();
    let output = std::process::Command::new(std::env::current_exe().unwrap())
        .args([
            "--exact",
            "outside_shells_obey_settings_and_gui_launch_finds_tools",
            "--nocapture",
        ])
        .env("CURSOR_OUTSIDE_TEST_CHILD", &root)
        .env(
            "CURSOR_SHELL_SUPERVISOR",
            env!("CARGO_BIN_EXE_cursor-shell-supervisor"),
        )
        .env("CURSOR_RIPGREP_PATH", &rg)
        .env("CURSOR_SDK_STATE_DIR", root.join("state"))
        .env("HOME", &root)
        .env("PATH", "/usr/bin:/bin")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    std::fs::remove_dir_all(root).unwrap();
}
