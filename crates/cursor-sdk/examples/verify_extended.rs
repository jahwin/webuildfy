//! Opt-in live tests. All files, state, approvals, and processes belong to this fixture.
use base64::Engine;
use cursor_sdk::{read_frame, Client};
use serde_json::{json, Value};
use std::sync::Arc;

fn send(client: &Arc<Client>, agent: &str, message: Value) -> (String, String, usize) {
    let mut stream = client
        .open_stream(
            "SdkAgentService",
            "Send",
            json!({"agentId":agent,"message":message}),
        )
        .unwrap();
    let mut id = String::new();
    let mut result = String::new();
    let mut approvals = 0;
    while let Some(frame) = read_frame(&mut *stream).unwrap() {
        let event: Value = serde_json::from_slice(&frame.payload).unwrap();
        if let Some(error) = event.get("error") {
            panic!("Run error: {error}");
        }
        if let Some(run) = event["runId"].as_str() {
            id = run.into();
        }
        if let Some(request) = event.get("interaction") {
            approvals += 1;
            let query = &request["payload"];
            let mut decision = json!({"approved":true});
            if let Some(questions) = query
                .pointer("/askQuestionInteractionQuery/args/questions")
                .and_then(Value::as_array)
            {
                decision["answers"]=json!(questions.iter().map(|q|json!({"questionId":q["id"],"selectedOptionIds":[q["options"][0]["id"]],"freeformText":""})).collect::<Vec<_>>());
            }
            client
                .post_json(
                    "SdkAgentService",
                    "RespondInteraction",
                    json!({"requestId":request["id"],"response":decision}),
                )
                .unwrap();
        }
        if let Some(text) = event
            .pointer("/result/result/result")
            .and_then(Value::as_str)
        {
            result = text.into();
        }
        if frame.end {
            break;
        }
    }
    println!("Completed run: {result} ({approvals} approval requests)");
    (id, result, approvals)
}
fn main() {
    let key = std::env::var("CURSOR_API_KEY").expect("CURSOR_API_KEY");
    let temp = std::env::temp_dir().join(format!("cursor-extended-{}", uuid::Uuid::new_v4()));
    let a = temp.join("a");
    let b = temp.join("b");
    std::fs::create_dir_all(&a).unwrap();
    std::fs::create_dir_all(&b).unwrap();
    struct Cleanup(std::path::PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
    let _cleanup = Cleanup(temp);
    std::fs::write(a.join("a.txt"), "orchid_alpha").unwrap();
    std::fs::write(b.join("b.txt"), "orchid_beta").unwrap();
    let client = Client::launch(&a, &key, None).unwrap();
    let options = json!({"apiKey":key,"model":{"id":"composer-2.5","params":[{"id":"fast","value":"true"}]},"local":{"cwd":a,"dirs":[b],"interactionPolicy":"ask"},"tools":["read","edit","shell","askQuestion"],"name":"Extended verification"});
    let agent = client
        .post_json("SdkAgentService", "CreateAgent", json!({"options":options}))
        .unwrap()["agentId"]
        .as_str()
        .unwrap()
        .to_string();
    let image = base64::engine::general_purpose::STANDARD
        .encode(include_bytes!("../tests/fixtures/red-blue.png"));
    let (run, result, count) = send(
        &client,
        &agent,
        json!({"text":format!("Read a.txt in the primary root and {} in the second workspace root. Create {} with exactly the two file contents joined by a single plus sign, no newline. Then describe the two colors in the attached image, from left to right. Do not use other files or tools beyond what this task needs.",b.join("b.txt").display(),b.join("out.txt").display()),"images":[{"data":image,"mimeType":"image/png"}]}),
    );
    assert_eq!(
        std::fs::read_to_string(b.join("out.txt")).unwrap(),
        "orchid_alpha+orchid_beta"
    );
    let answer = result.to_lowercase();
    assert!(answer.contains("red") && answer.contains("blue"));
    assert!(count > 0);
    let snapshot = client
        .post_json("SdkAgentService", "GetRun", json!({"runId":run}))
        .unwrap();
    assert_eq!(snapshot["run"]["status"], "finished");
    assert!(snapshot["run"].get("usage").is_some());
    let search = client
        .post_json(
            "SdkAgentService",
            "SearchConversations",
            json!({"query":"orchid_alpha","limit":10}),
        )
        .unwrap();
    assert!(!search["hits"].as_array().unwrap().is_empty());
    if std::env::var_os("CURSOR_VERIFY_QUESTIONS").is_some() {
        let (_, answer, questions) = send(
            &client,
            &agent,
            json!({"text":"Use the AskQuestion tool with the choices Alpha and Beta to ask which layout I prefer. After I answer, repeat the selected choice. Do not ask as plain text."}),
        );
        assert!(questions > 0 && answer.to_lowercase().contains("alpha"));
    }
    if std::env::var_os("CURSOR_VERIFY_BILLING").is_some() {
        let usage = client
            .post_json("SdkAgentService", "GetUsage", json!({"agentId":agent}))
            .unwrap();
        println!("Billed usage endpoint: {}", usage);
    }
    let shell = client
        .post_json(
            "SdkAgentService",
            "SpawnShellSession",
            json!({"agentId":agent,"command":"read line; printf 'received:%s' \"$line\""}),
        )
        .unwrap()["shellId"]
        .as_u64()
        .unwrap();
    client
        .post_json(
            "SdkAgentService",
            "WriteShellStdin",
            json!({"agentId":agent,"shellId":shell,"chars":"hello\n"}),
        )
        .unwrap();
    std::thread::sleep(std::time::Duration::from_millis(300));
    let output = client
        .post_json(
            "SdkAgentService",
            "ReadShellSession",
            json!({"agentId":agent,"shellId":shell}),
        )
        .unwrap();
    assert!(output["output"]
        .as_str()
        .unwrap()
        .contains("received:hello"));
    let mut replay = client
        .open_stream(
            "SdkAgentService",
            "ObserveRun",
            json!({"runId":run,"afterOffset":"0"}),
        )
        .unwrap();
    let first = read_frame(&mut *replay).unwrap().unwrap();
    let first: Value = serde_json::from_slice(&first.payload).unwrap();
    assert_eq!(first["offset"], "1");
    drop(replay);
    client
        .post_json("SdkAgentService", "ArchiveAgent", json!({"agentId":agent}))
        .unwrap();
    assert!(client
        .post_json("SdkAgentService", "ListAgents", json!({}))
        .unwrap()["items"]
        .as_array()
        .unwrap()
        .is_empty());
    client
        .post_json(
            "SdkAgentService",
            "UnarchiveAgent",
            json!({"agentId":agent}),
        )
        .unwrap();
    client
        .post_json("SdkAgentService", "CloseAgent", json!({"agentId":agent}))
        .unwrap();
    client
        .post_json("SdkAgentService", "ResumeAgent", json!({"agentId":agent}))
        .unwrap();
    let (_, result, _) = send(
        &client,
        &agent,
        json!({"text":"Without using tools, repeat the two orchid file contents from the preceding message, joined by a plus sign."}),
    );
    assert!(result.contains("orchid_alpha") && result.contains("orchid_beta"));
    client
        .post_json("SdkAgentService", "DeleteAgent", json!({"agentId":agent}))
        .unwrap();
    println!("PASS: multiple roots, model parameters, image input, approvals, background stdin/output, history, event replay, usage, conversation search, archive/unarchive, close/resume and delete");
}
