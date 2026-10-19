//! Opt-in live verification against Cursor. Uses only a temporary workspace.
use std::io::Read;
use std::sync::Arc;

use cursor_sdk::{read_frame, Client};
use serde_json::{json, Value};

fn send(client: &Arc<Client>, agent: &str, prompt: &str) -> String {
    let mut reader = client
        .open_stream(
            "SdkAgentService",
            "Send",
            json!({"agentId": agent, "message": {"text": prompt}}),
        )
        .unwrap();
    let mut result = None;
    let mut tool_count = 0;
    while let Some(frame) = read_frame(&mut *reader as &mut dyn Read).unwrap() {
        let value: Value = serde_json::from_slice(&frame.payload).unwrap();
        if let Some(error) = value.pointer("/error/message").and_then(Value::as_str) {
            panic!("Cursor run failed: {error}");
        }
        if frame.end {
            break;
        }
        if value.pointer("/sdkMessage/type").and_then(Value::as_str) == Some("tool_call") {
            tool_count += 1;
            println!("Tool: {}", value["sdkMessage"]);
        }
        if let Some(text) = value
            .pointer("/result/result/result")
            .and_then(Value::as_str)
        {
            result = Some(text.to_string());
        }
    }
    let result = result.expect("run must produce a result");
    println!("Run completed ({tool_count} tool events): {result}");
    result
}

fn main() {
    let api_key = std::env::var("CURSOR_API_KEY").expect("CURSOR_API_KEY is required");
    let model = std::env::var("CURSOR_MODEL")
        .ok()
        .filter(|model| !model.trim().is_empty())
        .unwrap_or_else(|| "composer-2.5".into());
    let workspace = std::env::temp_dir().join(format!("cursor-sdk-live-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&workspace).unwrap();
    struct Cleanup(std::path::PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
    let _cleanup = Cleanup(workspace.clone());
    let options = json!({"apiKey":api_key,"model":{"id":model},"local":{"cwd":[workspace],"interactionPolicy":"approve","webFetch":"deny"}});
    let client = Client::launch(&workspace, &api_key, None).unwrap();
    let agent = client
        .post_json(
            "SdkAgentService",
            "CreateAgent",
            json!({"options": options}),
        )
        .unwrap()["agentId"]
        .as_str()
        .unwrap()
        .to_string();
    if std::env::var_os("CURSOR_SMOKE_SINGLE").is_some() {
        send(&client, &agent, "Create hello.txt containing exactly alpha using the Write tool. Reply DONE after success.");
        assert_eq!(
            std::fs::read_to_string(workspace.join("hello.txt"))
                .unwrap()
                .trim(),
            "alpha"
        );
        client
            .post_json("SdkAgentService", "CloseAgent", json!({"agentId":agent}))
            .unwrap();
        return;
    }
    let nonce = uuid::Uuid::new_v4().to_string();
    let result = send(&client, &agent, &format!("Remember this secret conversation marker: {nonce}. Do not save it in any file. Create hello.txt with exactly alpha, read it using a file reading tool, edit it to exactly beta, then run a shell command to verify its contents. Use file tools for creating, reading and editing. Reply with exactly TOOLS_OK after all steps succeed."));
    assert!(result.contains("TOOLS_OK"));
    assert_eq!(
        std::fs::read_to_string(workspace.join("hello.txt"))
            .unwrap()
            .trim(),
        "beta"
    );
    let result = send(&client, &agent, "Without using tools, reply with the secret conversation marker I gave you in the previous message, and nothing else.");
    assert!(
        result.contains(&nonce),
        "follow-up must preserve conversation context"
    );
    drop(client);
    let client = Client::launch(&workspace, &api_key, None).unwrap();
    client
        .post_json(
            "SdkAgentService",
            "ResumeAgent",
            json!({"agentId":agent,"options":options}),
        )
        .unwrap();
    let result = send(&client, &agent, "Without using tools, reply with the secret conversation marker from my first message again, and nothing else.");
    assert!(
        result.contains(&nonce),
        "relaunch must restore conversation context and blobs"
    );
    client
        .post_json("SdkAgentService", "CloseAgent", json!({"agentId":agent}))
        .unwrap();
    println!("PASS: file tools, shell, follow-up, and relaunch resume");
}
