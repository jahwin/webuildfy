//! Opt-in live check. Usage: verify_media /path/to/test.pdf [model-id]
use base64::Engine;
use cursor_sdk::{read_frame, Client};
use serde_json::{json, Value};
fn main() {
    let file = std::env::args().nth(1).expect("media path");
    let model = std::env::args()
        .nth(2)
        .unwrap_or_else(|| "composer-2.5".into());
    let key = std::env::var("CURSOR_API_KEY").expect("CURSOR_API_KEY");
    let root = std::env::temp_dir().join(format!("cursor-media-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&root).unwrap();
    let client = Client::launch(&root, &key, None).unwrap();
    let agent = client
        .post_json(
            "SdkAgentService",
            "CreateAgent",
            json!({"options":{"apiKey":key,"model":{"id":model},"local":{"cwd":root},"tools":[]}}),
        )
        .unwrap()["agentId"]
        .as_str()
        .unwrap()
        .to_string();
    let (kind, mime, prompt) = if file.ends_with(".pdf") {
        ("documents","application/pdf","Read the attached PDF and repeat the verification phrase printed on the page. Do not use tools.")
    } else {
        ("videos","video/mp4","What is the dominant color in this attached video? Reply with that color only. Do not use tools.")
    };
    let mut message = json!({"text":prompt});
    message[kind] = json!([{"data":base64::engine::general_purpose::STANDARD.encode(std::fs::read(&file).unwrap()),"mimeType":mime,"filename":std::path::Path::new(&file).file_name().unwrap().to_string_lossy()}]);
    let mut stream = client
        .open_stream(
            "SdkAgentService",
            "Send",
            json!({"agentId":agent,"message":message}),
        )
        .unwrap();
    let mut answer = String::new();
    let mut error = None;
    while let Some(frame) = read_frame(&mut *stream).unwrap() {
        let event: Value = serde_json::from_slice(&frame.payload).unwrap();
        if let Some(e) = event.get("error") {
            error = Some(e.to_string());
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
    println!("Media answer: {answer}");
    client
        .post_json("SdkAgentService", "DeleteAgent", json!({"agentId":agent}))
        .unwrap();
    drop(stream);
    drop(client);
    let _ = std::fs::remove_dir_all(root);
    assert!(error.is_none(), "{error:?}");
    assert!(answer.to_lowercase().contains(if kind == "documents" {
        "papaya"
    } else {
        "blue"
    }));
}
