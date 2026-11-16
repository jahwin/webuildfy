use super::*;
use std::sync::atomic::{AtomicUsize, Ordering};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

fn mock(
    handler: impl Fn(Value) -> Vec<Value> + Send + 'static,
) -> (CodexAgent, tokio::task::JoinHandle<()>) {
    let (transport, server) = Transport::mock();
    let task = tokio::spawn(async move {
        let (read, mut write) = tokio::io::split(server);
        let mut lines = BufReader::new(read).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            let value: Value = serde_json::from_str(&line).unwrap();
            // Write multiple notifications in one frame to exercise read buffering.
            let frames: String = handler(value)
                .into_iter()
                .map(|v| format!("{v}\n"))
                .collect();
            if write.write_all(frames.as_bytes()).await.is_err() {
                break;
            }
        }
    });
    (
        CodexAgent {
            transport,
            config: CodexConfig {
                turn_timeout: std::time::Duration::from_secs(2),
                ..CodexConfig::default()
            },
        },
        task,
    )
}

fn response(request: &Value, result: Value) -> Value {
    json!({"id":request["id"],"result":result})
}
fn account() -> Value {
    json!({"account":{"type":"chatgpt","email":"tester@example.test","planType":"plus"}})
}
fn workspace() -> String {
    std::fs::canonicalize(std::env::temp_dir())
        .unwrap()
        .to_string_lossy()
        .to_string()
}

#[tokio::test]
async fn preview_mcp_config_is_scoped_to_new_and_resumed_sessions() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap_or("") {
        "account/read" => vec![response(&r,account())],
        "thread/start" | "thread/resume" => {
            let servers=&r["params"]["config"]["mcp_servers"];
            assert_eq!(servers["webuildfy_preview"]["url"],"http://127.0.0.1:12345/capability");
            assert_eq!(r["params"]["approvalPolicy"],"on-request");
            assert_eq!(r["params"]["sandbox"],"workspace-write");
            vec![response(&r,json!({"thread":{"id":"preview-thread","cwd":workspace()}}))]
        }
        "thread/read" => vec![response(&r,json!({"thread":{"id":"preview-thread","cwd":workspace()}}))],
        method => panic!("Unexpected method {method}"),
    });
    let servers=json!({"webuildfy_preview":{"url":"http://127.0.0.1:12345/capability","required":true}});
    let session=agent.create_session_with_mcp(workspace(),&[],&servers).await.unwrap();
    let resumed=agent.resume_session_with_mcp(session.id(),workspace(),&[],&servers).await.unwrap();
    assert_eq!(session.id(),resumed.id());
    server.abort();
}

#[tokio::test]
async fn model_catalog_loads_all_pages_and_excludes_hidden_models() {
    let (agent, server) = mock(|r| {
        assert_eq!(r["method"], "model/list");
        if r["params"]["cursor"].is_null() {
            vec![response(
                &r,
                json!({"data":[{"model":"first"},{"model":"hidden","hidden":true}],"nextCursor":"page2"}),
            )]
        } else {
            assert_eq!(r["params"]["cursor"], "page2");
            vec![response(
                &r,
                json!({"data":[{"model":"second"}],"nextCursor":null}),
            )]
        }
    });
    let catalog = agent.models().await.unwrap();
    assert_eq!(
        catalog["data"],
        json!([{"model":"first"},{"model":"second"}])
    );
    server.abort();
}

#[test]
fn auth_status_distinguishes_signed_out_chatgpt_and_api_key() {
    assert!(!AuthStatus::parse(&json!({"account":null})).authenticated);
    let status = AuthStatus::parse(&account());
    assert!(status.authenticated);
    assert_eq!(status.plan_type.as_deref(), Some("plus"));
    let status = AuthStatus::parse(&json!({"account":{"type":"apiKey"}}));
    assert!(!status.authenticated);
    assert_eq!(status.auth_mode.as_deref(), Some("apiKey"));
}

#[tokio::test]
async fn custom_provider_starts_and_resumes_threads_without_chatgpt_auth() {
    let (mut agent, server) = mock(|r| match r["method"].as_str().unwrap_or("") {
        "thread/start" | "thread/resume" => {
            assert_eq!(r["params"]["modelProvider"], "webuildfy_custom");
            assert_eq!(r["params"]["model"], "provider-model");
            vec![response(&r, json!({"thread":{"id":"custom-thread","cwd":workspace()}}))]
        }
        "thread/read" => vec![response(&r, json!({"thread":{"id":"custom-thread","cwd":workspace()}}))],
        method => panic!("Unexpected method {method}"),
    });
    agent.config.model = Some("provider-model".into());
    agent.config.custom_provider = Some(crate::CodexCustomProvider {
        base_url: "https://provider.example/v1".into(),
        api_key: "test-key".into(),
    });
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    let resumed = agent.resume_session(session.id(), workspace(), &[]).await.unwrap();
    assert_eq!(resumed.id(), session.id());
    server.abort();
}

#[tokio::test]
async fn managed_login_notifications_logout_and_reauthentication() {
    let signed_in = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let state = signed_in.clone();
    let (agent, server) = mock(move |r| match r["method"].as_str().unwrap_or("") {
        "account/read" => vec![response(
            &r,
            if state.load(Ordering::SeqCst) {
                account()
            } else {
                json!({"account":null})
            },
        )],
        "account/login/start" => {
            assert_eq!(r["params"]["type"], "chatgpt");
            state.store(true, Ordering::SeqCst);
            vec![
                response(
                    &r,
                    json!({"loginId":"login-1","type":"chatgpt","authUrl":"https://auth.openai.com/test"}),
                ),
                json!({"method":"account/login/completed","params":{"loginId":"login-1","success":true}}),
            ]
        }
        "account/logout" => {
            state.store(false, Ordering::SeqCst);
            vec![response(&r, json!({}))]
        }
        _ => panic!("unexpected method"),
    });
    assert!(!agent.auth_status(false).await.unwrap().authenticated);
    let mut events = agent.account_events();
    let login = agent.login_with_chatgpt(false).await.unwrap();
    assert_eq!(login.login_id, "login-1");
    assert_eq!(events.recv().await.unwrap()["params"]["success"], true);
    assert!(agent.auth_status(true).await.unwrap().authenticated);
    agent.logout().await.unwrap();
    assert!(!agent.auth_status(false).await.unwrap().authenticated);
    server.abort();
}

#[tokio::test]
async fn device_code_login_and_cancellation_use_managed_methods() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap() {
        "account/login/start" => {
            assert_eq!(r["params"]["type"], "chatgptDeviceCode");
            vec![response(
                &r,
                json!({"loginId":"device-1","type":"chatgptDeviceCode","verificationUrl":"https://auth.openai.com/codex/device","userCode":"ABCD-1234"}),
            )]
        }
        "account/login/cancel" => {
            assert_eq!(r["params"]["loginId"], "device-1");
            vec![response(&r, json!({}))]
        }
        _ => panic!("unexpected method"),
    });
    let login = agent.login_with_chatgpt(true).await.unwrap();
    assert_eq!(login.user_code.as_deref(), Some("ABCD-1234"));
    agent.cancel_login(&login.login_id).await.unwrap();
    server.abort();
}

#[tokio::test]
async fn failed_managed_login_propagates_as_an_authentication_error() {
    let (agent, server) =
        mock(|r| vec![json!({"id":r["id"],"error":{"code":-32000,"message":"Sign-in rejected"}})]);
    assert!(
        matches!(agent.login_with_chatgpt(false).await,Err(Error::AuthenticationFailed(message)) if message == "Sign-in rejected")
    );
    server.abort();
}

#[tokio::test]
async fn streams_early_events_and_followup_turns_without_losing_frames() {
    let calls = Arc::new(AtomicUsize::new(0));
    let called = calls.clone();
    let (agent, server) = mock(move |r| match r["method"].as_str().unwrap_or("") {
        "account/read" => vec![response(&r, account())],
        "thread/start" => {
            assert_eq!(r["params"]["sandbox"], "workspace-write");
            assert_eq!(r["params"]["approvalPolicy"], "on-request");
            vec![response(
                &r,
                json!({"thread":{"id":"thread-1","cwd":workspace()}}),
            )]
        }
        "turn/start" => {
            called.fetch_add(1, Ordering::SeqCst);
            assert_eq!(r["params"]["sandboxPolicy"]["networkAccess"], false);
            vec![
                json!({"method":"turn/started","params":{"threadId":"thread-1","turn":{"id":"turn-1"}}}),
                json!({"method":"item/agentMessage/delta","params":{"threadId":"thread-1","itemId":"msg","delta":"Hello…"}}),
                response(&r, json!({"turn":{"id":"turn-1"}})),
                json!({"method":"item/completed","params":{"threadId":"thread-1","item":{"id":"msg","type":"agentMessage","text":"Hello…"}}}),
                json!({"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"completed"}}}),
            ]
        }
        _ => panic!("unexpected method"),
    });
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    assert_eq!(session.id(), "thread-1");
    for _ in 0..2 {
        let mut stream = session.run_stream("hello", &[]).await.unwrap();
        assert!(matches!(
            session.run_stream("overlap", &[]).await,
            Err(Error::SessionBusy)
        ));
        assert!(matches!(stream.recv().await, Some(Event::Started { .. })));
        assert!(
            matches!(stream.recv().await,Some(Event::AssistantDelta {text,..}) if text == "Hello…")
        );
        assert!(matches!(
            stream.recv().await,
            Some(Event::AssistantMessage { .. })
        ));
        assert!(matches!(stream.recv().await, Some(Event::Completed)));
        assert!(stream.recv().await.is_none());
    }
    assert_eq!(calls.load(Ordering::SeqCst), 2);
    server.abort();
}

#[tokio::test]
async fn cancellation_interrupts_the_correct_turn_and_releases_session() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/start" => vec![response(
            &r,
            json!({"thread":{"id":"thread-1","cwd":workspace()}}),
        )],
        "turn/start" => vec![response(&r, json!({"turn":{"id":"turn-1"}}))],
        "turn/interrupt" => {
            assert_eq!(
                r["params"],
                json!({"threadId":"thread-1","turnId":"turn-1"})
            );
            vec![
                response(&r, json!({})),
                json!({"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"interrupted"}}}),
            ]
        }
        _ => panic!("unexpected method"),
    });
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    let mut stream = session.run_stream("work", &[]).await.unwrap();
    session.cancel().await.unwrap();
    assert!(matches!(stream.recv().await, Some(Event::Cancelled)));
    assert!(session.active_turn_id().is_none());
    server.abort();
}

#[tokio::test]
async fn transport_failure_is_explicit_and_a_fresh_client_can_restart() {
    let (agent, server) = mock(|_| vec![]);
    server.abort();
    assert!(matches!(
        agent.auth_status(false).await,
        Err(Error::Disconnected | Error::ProcessExited)
    ));
    let (fresh, server) = mock(|r| vec![response(&r, account())]);
    assert!(fresh.auth_status(true).await.unwrap().authenticated);
    server.abort();
}

#[tokio::test]
async fn request_timeouts_remove_pending_requests() {
    let (agent, server) = mock(|_| vec![]);
    assert!(matches!(
        agent.auth_status(false).await,
        Err(Error::Timeout(_))
    ));
    server.abort();
}

#[tokio::test]
async fn concurrent_sessions_receive_only_their_own_events() {
    let count = Arc::new(AtomicUsize::new(0));
    let created = count.clone();
    let (agent, server) = mock(move |r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/start" => {
            let id = format!("thread-{}", created.fetch_add(1, Ordering::SeqCst));
            vec![response(&r, json!({"thread":{"id":id,"cwd":workspace()}}))]
        }
        "turn/start" => {
            let thread = &r["params"]["threadId"];
            vec![
                response(&r, json!({"turn":{"id":format!("turn-{thread}")}})),
                json!({"method":"item/completed","params":{"threadId":thread,"item":{"id":"msg","type":"agentMessage","text":thread}}}),
                json!({"method":"turn/completed","params":{"threadId":thread,"turn":{"status":"completed"}}}),
            ]
        }
        _ => panic!("unexpected method"),
    });
    let a = agent.create_session(workspace(), &[]).await.unwrap();
    let b = agent.create_session(workspace(), &[]).await.unwrap();
    let (a_result, b_result) = tokio::join!(a.run("A"), b.run("B"));
    assert_eq!(a_result.unwrap().text, a.id());
    assert_eq!(b_result.unwrap().text, b.id());
    server.abort();
}

#[tokio::test]
async fn cancellation_during_start_is_not_lost_before_a_turn_id_exists() {
    let (transport, server) = Transport::mock();
    let agent = CodexAgent {
        transport,
        config: CodexConfig::default(),
    };
    let (seen_tx, seen_rx) = tokio::sync::oneshot::channel();
    let (release_tx, release_rx) = tokio::sync::oneshot::channel();
    let task = tokio::spawn(async move {
        let (read, mut write) = tokio::io::split(server);
        let mut lines = BufReader::new(read).lines();
        let mut seen = Some(seen_tx);
        let mut release = Some(release_rx);
        while let Some(line) = lines.next_line().await.unwrap() {
            let r: Value = serde_json::from_str(&line).unwrap();
            let replies = match r["method"].as_str().unwrap() {
                "account/read" => vec![response(&r, account())],
                "thread/start" => vec![response(
                    &r,
                    json!({"thread":{"id":"thread-1","cwd":workspace()}}),
                )],
                "turn/start" => {
                    seen.take().unwrap().send(()).unwrap();
                    release.take().unwrap().await.unwrap();
                    vec![response(&r, json!({"turn":{"id":"turn-1"}}))]
                }
                "turn/interrupt" => vec![
                    response(&r, json!({})),
                    json!({"method":"turn/completed","params":{"threadId":"thread-1","turn":{"status":"interrupted"}}}),
                ],
                _ => panic!("unexpected method"),
            };
            for reply in replies {
                write
                    .write_all(format!("{reply}\n").as_bytes())
                    .await
                    .unwrap();
            }
        }
    });
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    let running = session.clone();
    let start = tokio::spawn(async move { running.run_stream("work", &[]).await });
    seen_rx.await.unwrap();
    session.cancel().await.unwrap();
    assert!(session.active_turn_id().is_none());
    release_tx.send(()).unwrap();
    let mut stream = start.await.unwrap().unwrap();
    assert!(matches!(stream.recv().await, Some(Event::Cancelled)));
    task.abort();
}

#[tokio::test]
async fn ambiguous_start_timeout_never_replays_a_prompt() {
    let sent = Arc::new(AtomicUsize::new(0));
    let calls = sent.clone();
    let (agent, server) = mock(move |r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/start" => vec![response(
            &r,
            json!({"thread":{"id":"thread-1","cwd":workspace()}}),
        )],
        "turn/start" => {
            calls.fetch_add(1, Ordering::SeqCst);
            vec![]
        }
        _ => panic!("unexpected method"),
    });
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    assert!(matches!(
        session.run_stream("edit", &[]).await,
        Err(Error::Timeout(_))
    ));
    assert_eq!(sent.load(Ordering::SeqCst), 1);
    assert!(!agent.is_alive());
    server.abort();
}

#[tokio::test]
async fn turn_timeout_enforces_cleanup_and_reports_failure() {
    let (mut agent, server) = mock(|r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/start" => vec![response(
            &r,
            json!({"thread":{"id":"thread-1","cwd":workspace()}}),
        )],
        "turn/start" => vec![response(&r, json!({"turn":{"id":"turn-1"}}))],
        "turn/interrupt" => vec![response(&r, json!({}))],
        _ => panic!("unexpected method"),
    });
    agent.config.turn_timeout = std::time::Duration::from_millis(20);
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    let mut stream = session.run_stream("work", &[]).await.unwrap();
    assert!(matches!(
        stream.recv().await,
        Some(Event::Failed(Error::Timeout(_)))
    ));
    assert!(!agent.is_alive());
    assert!(session.active_turn_id().is_none());
    server.abort();
}

#[tokio::test]
async fn a_new_adapter_reads_codex_managed_auth_after_restart() {
    // The simulated Codex boundary owns the persistent credential store.
    // The adapter only starts login and rereads account/read in a new connection.
    let saved = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let store = saved.clone();
    let (first, server) = mock(move |r| match r["method"].as_str().unwrap() {
        "account/login/start" => {
            store.store(true, Ordering::SeqCst);
            vec![response(
                &r,
                json!({"loginId":"login","authUrl":"https://auth.openai.com/test"}),
            )]
        }
        _ => panic!("unexpected method"),
    });
    first.login_with_chatgpt(false).await.unwrap();
    server.abort();
    drop(first);
    let (restarted, server) = mock(move |r| {
        assert_eq!(r["method"], "account/read");
        vec![response(
            &r,
            if saved.load(Ordering::SeqCst) {
                account()
            } else {
                json!({"account":null})
            },
        )]
    });
    assert!(restarted.auth_status(true).await.unwrap().authenticated);
    server.abort();
}

#[tokio::test]
async fn resume_checks_the_saved_workspace_before_overriding_settings() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/read" => vec![response(
            &r,
            json!({"thread":{"id":"thread-1","cwd":"/a-different-workspace"}}),
        )],
        _ => panic!("must not resume a thread from another workspace"),
    });
    assert!(matches!(
        agent.resume_session("thread-1", workspace(), &[]).await,
        Err(Error::Protocol(_))
    ));
    server.abort();
}

#[tokio::test]
async fn resume_preserves_the_durable_thread_id() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/read" | "thread/resume" => vec![response(
            &r,
            json!({"thread":{"id":"saved-thread","cwd":workspace()}}),
        )],
        _ => panic!("unexpected method"),
    });
    assert_eq!(
        agent
            .resume_session("saved-thread", workspace(), &[])
            .await
            .unwrap()
            .id(),
        "saved-thread"
    );
    server.abort();
}

#[tokio::test]
async fn an_unloaded_missing_draft_can_be_replaced_without_sending_a_prompt() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/read" => vec![
            json!({"id":r["id"],"error":{"code":-32600,"message":"thread not loaded: missing-draft"}}),
        ],
        "thread/start" => vec![response(
            &r,
            json!({"thread":{"id":"replacement","cwd":workspace()}}),
        )],
        _ => panic!("Recovery must not send or replay a turn"),
    });
    let error = match agent
        .resume_session("missing-draft", workspace(), &[])
        .await
    {
        Err(error) => error,
        Ok(_) => panic!("Expected missing draft"),
    };
    assert!(matches!(error, Error::SessionNotFound(_)));
    assert_eq!(
        agent.create_session(workspace(), &[]).await.unwrap().id(),
        "replacement"
    );
    server.abort();
}

#[tokio::test]
async fn closing_a_session_releases_its_subscription_and_prevents_reuse() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap() {
        "account/read" => vec![response(&r, account())],
        "thread/start" => vec![response(
            &r,
            json!({"thread":{"id":"thread-1","cwd":workspace()}}),
        )],
        "thread/unsubscribe" => {
            assert_eq!(r["params"]["threadId"], "thread-1");
            vec![response(&r, json!({"status":"unsubscribed"}))]
        }
        _ => panic!("closed sessions cannot start a turn"),
    });
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    session.close().await.unwrap();
    session.close().await.unwrap();
    assert!(matches!(
        session.run_stream("work", &[]).await,
        Err(Error::SessionNotFound(_))
    ));
    server.abort();
}

#[test]
fn parsing_distinguishes_tool_failure_usage_limits_and_interruption() {
    let tool = json!({"item":{"id":"cmd","type":"commandExecution","command":"test","status":"completed","exitCode":1}});
    assert!(matches!(
        Event::notification("item/completed", &tool),
        Some(Event::ToolFailed { .. })
    ));
    let turn = json!({"turn":{"status":"failed","error":{"message":"Quota exhausted","codexErrorInfo":"usageLimitExceeded"}}});
    assert!(matches!(
        Event::notification("turn/completed", &turn),
        Some(Event::Failed(Error::UsageLimit))
    ));
    assert!(Event::notification("unknown/future", &json!({})).is_none());
    assert!(Event::notification("error", &json!({"willRetry":true})).is_none());
}

#[tokio::test]
async fn approval_ids_preserve_wire_types_and_never_auto_approve() {
    let (agent, server) = mock(|r| match r["method"].as_str().unwrap_or("") {
        "account/read" => vec![response(&r, account())],
        "thread/start" => vec![response(
            &r,
            json!({"thread":{"id":"thread-1","cwd":workspace()}}),
        )],
        "turn/start" => vec![
            response(&r, json!({"turn":{"id":"turn-1"}})),
            json!({"id":"approval-7","method":"item/commandExecution/requestApproval","params":{"threadId":"thread-1","turnId":"turn-1","command":"rm file"}}),
        ],
        "" => {
            assert_eq!(r["id"], "approval-7");
            assert_eq!(r["result"]["decision"], "decline");
            vec![
                json!({"method":"turn/completed","params":{"threadId":"thread-1","turn":{"status":"completed"}}}),
            ]
        }
        _ => panic!("unexpected method"),
    });
    let session = agent.create_session(workspace(), &[]).await.unwrap();
    session.run("work").await.unwrap();
    server.abort();
}

#[tokio::test]
#[ignore = "Requires an installed official native Codex binary; uses an isolated, signed-out home. No inference."]
async fn installed_codex_handshake_and_isolated_home_survive_restart() {
    let home = std::env::temp_dir().join(format!("webuildfy-codex-smoke-{}", std::process::id()));
    let config = CodexConfig {
        home: home.clone(),
        ..CodexConfig::default()
    };
    for _ in 0..2 {
        let agent = CodexAgent::new(config.clone()).await.unwrap();
        assert!(!agent.version().is_empty());
        assert!(!agent.auth_status(false).await.unwrap().authenticated);
        agent.shutdown().await;
        assert!(!agent.is_alive());
    }
    std::fs::remove_dir_all(home).unwrap();
}
