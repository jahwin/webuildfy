//! Opt-in paid local inference check for live steering and reconnect replay.
use cursor_sdk::{read_frame, Client, RunHandle};
use serde_json::{json, Value};
use std::time::Duration;
fn main() {
    let key = std::env::var("CURSOR_API_KEY").expect("CURSOR_API_KEY");
    let root = std::env::temp_dir().join(format!("cursor-recovery-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&root).unwrap();
    let client = Client::launch(&root, &key, None).unwrap();
    let agent=client.post_json("SdkAgentService","CreateAgent",json!({"options":{"apiKey":key,"model":{"id":"composer-2.5","params":[{"id":"fast","value":"true"}]},"local":{"cwd":root},"tools":["shell"]}})).unwrap()["agentId"].as_str().unwrap().to_string();
    let mut stream=client.open_stream("SdkAgentService","Send",json!({"agentId":agent,"message":{"text":"Run exactly this shell command and wait for it: printf START; sleep 5; printf END. Then respond with the single word VANILLA. Do not read or write any files."}})).unwrap();
    let first = read_frame(&mut *stream).unwrap().unwrap();
    let init: Value = serde_json::from_slice(&first.payload).unwrap();
    let handle = RunHandle::get(client.clone(), init["runId"].as_str().unwrap()).unwrap();
    let mut steer = None;
    let mut answer = String::new();
    let mut chunks = 0;
    while let Some(frame) = read_frame(&mut *stream).unwrap() {
        let event: Value = serde_json::from_slice(&frame.payload).unwrap();
        if let Some(error) = event.get("error") {
            panic!("{error}");
        }
        if let Some(kind) = event.pointer("/sdkMessage/type").and_then(Value::as_str) {
            if kind == "steering" {
                println!("Steering state: {}", event["sdkMessage"]["state"]);
            }
            if kind == "shell_output" {
                chunks += 1;
                println!("Live shell output: {}", event["sdkMessage"]["text"]);
            }
            if kind == "tool_call" && steer.is_none() {
                let h = handle.clone();
                steer = Some(std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(500));
                    h.steer("Change the final response: say ORCHID instead of VANILLA, after the shell command finishes.").unwrap()
                }));
            }
        }
        if let Some(text) = event
            .pointer("/result/result/result")
            .and_then(Value::as_str)
        {
            answer = text.into();
        }
        if frame.end {
            break;
        }
    }
    println!("Final answer: {answer}");
    let ack = steer.expect("No shell tool").join().unwrap();
    println!("Steer outcome: {ack}");
    client
        .post_json("SdkAgentService", "DeleteAgent", json!({"agentId":agent}))
        .unwrap();
    drop(stream);
    drop(client);
    let _ = std::fs::remove_dir_all(root);
    assert_eq!(ack["outcome"], "complete_delivered");
    assert!(answer.to_uppercase().contains("ORCHID"));
    assert!(chunks >= 2, "Shell output was not delivered live");
}
