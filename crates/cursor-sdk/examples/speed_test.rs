//! Compare local-agent startup and send latency against a warmed session.
//! Usage: CURSOR_API_KEY=... cargo run -p cursor-sdk --example speed_test
use std::io::Read;
use std::time::Instant;

use cursor_sdk::{read_frame, Client};
use serde_json::{json, Value};

struct Timing {
    open_ms: f64,
    first_event_ms: f64,
    first_model_ms: Option<f64>,
    finished_ms: f64,
}

fn send(client: &std::sync::Arc<Client>, agent: &str, message: Value) -> Timing {
    let started = Instant::now();
    let mut reader = client
        .open_stream(
            "SdkAgentService",
            "Send",
            json!({"agentId": agent, "message": message}),
        )
        .expect("send");
    let open_ms = started.elapsed().as_secs_f64() * 1000.0;
    let mut first_event_ms = None;
    let mut first_model_ms = None;
    loop {
        let frame = read_frame(&mut *reader as &mut dyn Read)
            .expect("frame")
            .expect("stream ended");
        let elapsed = started.elapsed().as_secs_f64() * 1000.0;
        if first_event_ms.is_none() {
            first_event_ms = Some(elapsed);
        }
        let value: Value = serde_json::from_slice(&frame.payload).expect("json");
        if let Some(error) = value.pointer("/error/message").and_then(Value::as_str) {
            panic!("Cursor run failed: {error}");
        }
        let kind = value
            .pointer("/sdkMessage/type")
            .and_then(Value::as_str)
            .unwrap_or("");
        if first_model_ms.is_none()
            && matches!(
                kind,
                "assistant" | "thinking" | "tool_call" | "step" | "status"
            )
        {
            first_model_ms = Some(elapsed);
        }
        if frame.end
            || value.pointer("/result/result/status").and_then(Value::as_str) == Some("finished")
            || value.pointer("/result/status").and_then(Value::as_str) == Some("FINISHED")
        {
            return Timing {
                open_ms,
                first_event_ms: first_event_ms.unwrap_or(elapsed),
                first_model_ms,
                finished_ms: elapsed,
            };
        }
    }
}

fn print_timing(label: &str, timing: &Timing) {
    println!(
        "{label}: open={:.0}ms first_event={:.0}ms first_model={} finished={:.0}ms",
        timing.open_ms,
        timing.first_event_ms,
        timing
            .first_model_ms
            .map(|ms| format!("{ms:.0}ms"))
            .unwrap_or_else(|| "n/a".into()),
        timing.finished_ms
    );
}

fn main() {
    let api_key = std::env::var("CURSOR_API_KEY").expect("CURSOR_API_KEY is required");
    let model = std::env::var("CURSOR_MODEL")
        .ok()
        .filter(|model| !model.trim().is_empty())
        .unwrap_or_else(|| "composer-2.5".into());
    let workspace = std::env::temp_dir().join(format!("cursor-sdk-speed-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&workspace).unwrap();
    struct Cleanup(std::path::PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
    let _cleanup = Cleanup(workspace.clone());
    let image = base64::Engine::encode(
        &base64::engine::general_purpose::STANDARD,
        include_bytes!("../tests/fixtures/red-blue.png"),
    );
    let options = json!({
        "apiKey": api_key,
        "model": {"id": model},
        "local": {
            "cwd": workspace,
            "interactionPolicy": "approve",
            "webFetch": "deny",
            "tools": []
        }
    });

    let launched = Instant::now();
    let client = Client::launch(&workspace, &api_key, None).unwrap();
    println!(
        "launch: {:.0}ms",
        launched.elapsed().as_secs_f64() * 1000.0
    );

    let created = Instant::now();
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
    println!(
        "create_agent: {:.0}ms ({agent})",
        created.elapsed().as_secs_f64() * 1000.0
    );

    let warmed = Instant::now();
    client.warm(&agent).unwrap();
    println!("warm: {:.0}ms", warmed.elapsed().as_secs_f64() * 1000.0);

    let prompt = "Reply with exactly the single word PONG. Do not use tools.";
    print_timing(
        "send_text_1",
        &send(&client, &agent, json!({"text": prompt})),
    );
    print_timing(
        "send_text_2",
        &send(&client, &agent, json!({"text": prompt})),
    );
    print_timing(
        "send_image",
        &send(
            &client,
            &agent,
            json!({
                "text": "Reply with exactly the single word IMAGE. Do not use tools.",
                "images": [{"data": image, "mimeType": "image/png"}]
            }),
        ),
    );

    client
        .post_json("SdkAgentService", "CloseAgent", json!({"agentId": agent}))
        .unwrap();
}
