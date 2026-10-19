//! A short, opt-in check of billed local usage against Cursor's API.
use cursor_sdk::{read_frame, Client};
use serde_json::{json, Value};
fn main() {
    let key = std::env::var("CURSOR_API_KEY").expect("CURSOR_API_KEY");
    let root = std::env::temp_dir().join(format!("cursor-usage-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&root).unwrap();
    let client = Client::launch(&root, &key, None).unwrap();
    let agent = client
        .post_json(
            "SdkAgentService",
            "CreateAgent",
            json!({"options":{"model":{"id":"composer-2.5"},"local":{"cwd":root}}}),
        )
        .unwrap()["agentId"]
        .as_str()
        .unwrap()
        .to_string();
    let mut reader = client
        .open_stream(
            "SdkAgentService",
            "Send",
            json!({"agentId":agent,"message":{"text":"Reply exactly PONG. Do not use tools."}}),
        )
        .unwrap();
    while let Some(frame) = read_frame(&mut *reader).unwrap() {
        let value: Value = serde_json::from_slice(&frame.payload).unwrap();
        assert!(value.get("error").is_none(), "{value}");
        if frame.end {
            break;
        }
    }
    drop(reader);
    let verified = match client.post_json("SdkAgentService", "GetUsage", json!({"agentId":agent})) {
        Ok(usage) => {
            println!("Billed usage response: {usage}");
            assert!(usage["usage"]["usage"].is_object());
            true
        }
        Err(error) if error.to_string().contains("403") => {
            println!("SKIP: account has no access to billed usage: {error}");
            false
        }
        Err(error) => panic!("Billed usage request failed: {error}"),
    };
    client
        .post_json("SdkAgentService", "DeleteAgent", json!({"agentId":agent}))
        .unwrap();
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
    if verified {
        println!("PASS: billed local usage endpoint");
    }
}
