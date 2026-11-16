//! Maps Codex onto the existing coding host commands and UI event contract.
use super::*;
use std::sync::OnceLock;
use webuildfy_codex_sdk::{
    ApprovalRequest, CodexAgent, CodexConfig, CodexCustomProvider, CodexSession, Error, Event,
    SandboxMode,
};

fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("Codex runtime")
    })
}

pub(super) fn is_selected(state: &Shared) -> bool {
    state.lock().unwrap().codex_selected
}
pub(super) fn runtime_name(state: &State) -> &str {
    if state.codex_selected {
        "codex"
    } else {
        state.backend.as_str()
    }
}

fn configuration(credentials: &Value) -> Result<CodexConfig, String> {
    let mut config = CodexConfig::default();
    let executable = text_field(credentials, "codexExecutable");
    if !executable.is_empty() {
        if !Path::new(&executable).is_absolute() {
            return Err("The Codex executable path must be absolute.".into());
        }
        config.executable = executable.into();
    }
    config.model = Some(text_field(credentials, "codexModel")).filter(|s| !s.is_empty());
    match text_field(credentials, "codexProvider").as_str() {
        "" | "chatgpt" => {}
        "custom" => {
            let base_url = text_field(credentials, "codexCustomBaseUrl").trim_end_matches('/').to_owned();
            let api_key = text_field(credentials, "codexCustomApiKey");
            let endpoint = hex::encode(Sha256::digest(base_url.as_bytes()));
            config.home = config.home.join("providers").join(endpoint);
            config.custom_provider = Some(CodexCustomProvider { base_url, api_key });
        }
        _ => return Err("Choose a Codex provider in Coding Agent settings.".into()),
    }
    config.effort = Some(text_field(credentials, "codexEffort")).filter(|s| !s.is_empty());
    config.sandbox = match text_field(credentials, "codexSandbox").as_str() {
        "" | "workspace-write" => SandboxMode::WorkspaceWrite,
        "read-only" => SandboxMode::ReadOnly,
        "danger-full-access" if text_field(credentials, "fullAccess") == "true" => SandboxMode::FullAccess,
        _ => return Err("Choose read-only, workspace-write, or explicitly enable Full Access.".into()),
    };
    let timeout = text_field(credentials, "codexTimeoutSeconds");
    if !timeout.is_empty() {
        let seconds = timeout
            .parse::<u64>()
            .ok()
            .filter(|s| (30..=86400).contains(s))
            .ok_or("Codex task timeout must be between 30 and 86400 seconds.")?;
        config.turn_timeout = Duration::from_secs(seconds);
    }
    Ok(config)
}

fn has_work(state: &State) -> bool {
    state.runs.values().flatten().any(|r| r.status == "working")
}

fn client(state: &Shared, config: CodexConfig) -> Result<CodexAgent, String> {
    static LAUNCH: Mutex<()> = Mutex::new(());
    let _launch = LAUNCH.lock().unwrap();
    let previous = {
        let mut guard = state.lock().unwrap();
        if guard.codex_config.as_ref() == Some(&config) {
            if let Some(client) = guard.codex_client.as_ref().filter(|c| c.is_alive()) {
                return Ok(client.clone());
            }
        }
        if has_work(&guard) {
            return Err("Stop active coding tasks before changing or restarting Codex.".into());
        }
        guard.codex_sessions.clear();
        guard.codex_runs.clear();
        guard.codex_pending.clear();
        if guard.codex_selected {
            guard.agents.clear();
        }
        guard.codex_client.take()
    };
    if let Some(previous) = previous {
        runtime().block_on(previous.shutdown());
    }
    let agent = runtime()
        .block_on(CodexAgent::new(config.clone()))
        .map_err(|e| e.to_string())?;
    let mut notifications = agent.account_events();
    runtime().spawn(async move {
        loop {
            match notifications.recv().await {
                Ok(event) => {
                    let disconnected = event["method"] == "transport/disconnected";
                    emit(&json!({"kind":"codexAccountEvent", "payload":event}));
                    if disconnected { break; }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                    emit(&json!({"kind":"codexAccountEvent", "payload":{"method":"account/updated"}}));
                }
                Err(_) => break,
            }
        }
    });
    let mut guard = state.lock().unwrap();
    guard.codex_config = Some(config);
    guard.codex_client = Some(agent.clone());
    Ok(agent)
}

fn selected_client(state: &Shared) -> Result<CodexAgent, String> {
    let config = state
        .lock()
        .unwrap()
        .codex_config
        .clone()
        .ok_or("Codex is not configured.")?;
    client(state, config)
}

pub(super) fn account_command(state: &Shared, message: &Value) -> Result<Value, String> {
    let _configuration = configuration_gate();
    let cmd = text_field(message, "cmd");
    let config = configuration(&message["credentials"])?;
    if config.custom_provider.is_some() {
        return Err("ChatGPT account commands require the ChatGPT Codex provider.".into());
    }
    let agent = client(state, config)?;
    if ["codexLogin", "codexLogout", "codexCancelLogin"].contains(&cmd.as_str())
        && has_work(&state.lock().unwrap())
    {
        return Err("Stop active coding tasks before changing the Codex account.".into());
    }
    runtime()
        .block_on(async {
            match cmd.as_str() {
                "codexAccount" => {
                    let status = agent.auth_status(true).await?;
                    let mut result = json!({"account":status, "version":agent.version()});
                    if status.authenticated {
                        match agent.rate_limits().await {
                            Ok(limits) => result["rateLimits"] = limits,
                            Err(error) => result["rateLimitsError"] = json!(error.to_string()),
                        }
                    }
                    Ok(result)
                }
                "codexLogin" => Ok(
                    json!({"login":agent.login_with_chatgpt(message["deviceCode"] == true).await?}),
                ),
                "codexCancelLogin" => {
                    agent
                        .cancel_login(message["loginId"].as_str().unwrap_or_default())
                        .await?;
                    Ok(json!({"cancelled":true}))
                }
                "codexLogout" => {
                    agent.logout().await?;
                    Ok(json!({"loggedOut":true}))
                }
                "codexModels" => agent.models().await,
                _ => Err(Error::Protocol("Unknown Codex account command".into())),
            }
        })
        .map_err(|e| e.to_string())
}

pub(super) fn select_cursor(state: &Shared) -> Result<(), String> {
    let previous = {
        let mut guard = state.lock().unwrap();
        if !guard.codex_selected {
            return Ok(());
        }
        if has_work(&guard) {
            return Err("Stop active coding tasks before switching engines.".into());
        }
        guard.codex_selected = false;
        guard.agents.clear();
        guard.codex_sessions.clear();
        guard.codex_pending.clear();
        guard.input_tokens = 0;
        guard.codex_client.take()
    };
    if let Some(previous) = previous {
        runtime().block_on(previous.shutdown());
    }
    Ok(())
}

pub(super) fn configure(state: &Shared, message: &Value) -> Result<Value, String> {
    let _agents = agent_gate();
    let project = parse_project(
        message
            .get("project")
            .ok_or("Project folder path is not configured.")?,
    )?;
    let project_id = project_id_of(message.get("project"))?;
    let config = configuration(&message["credentials"])?;
    {
        let guard = state.lock().unwrap();
        let changed = !guard.codex_selected || guard.codex_config.as_ref() != Some(&config);
        let roots_changed = guard
            .projects
            .get(&project_id)
            .is_some_and(|p| p.primary != project.primary || p.folders != project.folders);
        if (changed || roots_changed) && has_work(&guard) {
            return Err(
                "Stop active coding tasks before changing Codex settings or workspace folders."
                    .into(),
            );
        }
    }
    // Verify that Codex can launch before replacing an idle Cursor runtime.
    client(state, config.clone())?;
    let previous = {
        let mut guard = state.lock().unwrap();
        let changed = !guard.codex_selected || guard.codex_config.as_ref() != Some(&config);
        let roots_changed = guard
            .projects
            .get(&project_id)
            .is_some_and(|p| p.primary != project.primary || p.folders != project.folders);
        if (changed || roots_changed) && has_work(&guard) {
            return Err(
                "Stop active coding tasks before changing Codex settings or workspace folders."
                    .into(),
            );
        }
        if changed {
            guard.agents.clear();
            guard.input_tokens = 0;
            guard.warm_generation = guard.warm_generation.wrapping_add(1);
        }
        if roots_changed {
            guard.codex_sessions.remove(&project_id);
            guard.agents.remove(&project_id);
        }
        guard.codex_selected = true;
        guard.bridge_workspace = None;
        guard.projects.insert(project_id, project);
        guard.bridge.take()
    };
    if let Some(previous) = previous {
        previous.shutdown();
    }
    publish_info(state, project_id);
    Ok(json!({"configured":true,"runtime":"codex","runs":serialize_runs(state, project_id)}))
}

fn session_path(primary: &str, agent: &CodexAgent) -> PathBuf {
    let mut digest = Sha256::new();
    digest.update(primary.as_bytes());
    if let Some(base_url) = agent.custom_provider_base_url() {
        digest.update(b"\0");
        digest.update(base_url.as_bytes());
    }
    support_dir()
        .join("coding-agents")
        .join(format!("{}.codex.json", hex::encode(digest.finalize())))
}

fn save_session(path: &Path, primary: &str, id: &str) -> Result<(), String> {
    fs::create_dir_all(path.parent().unwrap()).map_err(|e| e.to_string())?;
    let temporary = path.with_extension(format!("{}.tmp", new_id()));
    let bytes = serde_json::to_vec(&json!({"workspace":primary,"threadId":id}))
        .map_err(|e| e.to_string())?;
    fs::write(&temporary, bytes).map_err(|e| format!("Could not save Codex session: {e}"))?;
    fs::rename(&temporary, path).map_err(|e| format!("Could not save Codex session: {e}"))
}

fn acquire(
    state: &Shared,
    project_id: i64,
    project: &Project,
    agent: &CodexAgent,
    busy: bool,
) -> Result<(CodexSession, bool), String> {
    let _agents = agent_gate();
    let primary = fs::canonicalize(&project.primary)
        .map_err(|e| e.to_string())?
        .to_string_lossy()
        .to_string();
    let roots: Vec<String> = project.folders.iter().map(|(_, p)| p.clone()).collect();
    let mut preview_servers = json!({});
    if let Some(url) = project.preview_tools.pointer("/webuildfy_preview/http/url").and_then(Value::as_str) {
        // Only this app-owned server is trusted here. Its executor enforces task,
        // origin and side-effect approvals before any browser input can execute.
        preview_servers["webuildfy_preview"] = json!({"url":url,"required":true,"tool_timeout_sec":170,"default_tools_approval_mode":"approve"});
    }
    if busy {
        let cached = {
            let guard = state.lock().unwrap();
            if guard.agents.get(&project_id).is_some_and(|s| s.busy) {
                None
            } else {
                guard.codex_sessions.get(&project_id).cloned()
            }
        };
        if let Some(cached) = cached {
            // A saved ID or cached handle does not guarantee the server still has
            // the thread loaded. Resume before sending any prompt or tool work.
            match runtime().block_on(agent.resume_session_with_mcp(cached.id(), &primary, &roots, &preview_servers)) {
                Ok(session) => {
                    let mut guard = state.lock().unwrap();
                    guard.codex_sessions.insert(project_id, session.clone());
                    guard.agents.insert(
                        project_id,
                        AgentSlot {
                            agent_id: session.id().into(),
                            busy: true,
                        },
                    );
                    return Ok((session, false));
                }
                Err(Error::SessionNotFound(_)) => {
                    let mut guard = state.lock().unwrap();
                    guard.codex_sessions.remove(&project_id);
                    guard.agents.remove(&project_id);
                }
                Err(error) => return Err(error.to_string()),
            }
        }
    }
    let ephemeral = {
        let mut guard = state.lock().unwrap();
        let in_use = guard.agents.get(&project_id).is_some_and(|s| s.busy);
        if !in_use {
            if let Some(session) = guard.codex_sessions.get(&project_id).cloned() {
                if let Some(slot) = guard.agents.get_mut(&project_id) {
                    slot.busy = busy;
                }
                return Ok((session, false));
            }
        }
        in_use
    };
    let path = session_path(&primary, agent);
    let saved = if !ephemeral {
        match fs::read(&path) {
            Ok(bytes) => {
                let value: Value = serde_json::from_slice(&bytes).map_err(|_| {
                    "Saved Codex session is invalid. Reset the conversation to continue."
                })?;
                if value["workspace"] != primary {
                    return Err("Saved Codex session belongs to another workspace.".into());
                }
                Some(
                    value["threadId"]
                        .as_str()
                        .ok_or("Saved Codex session has no thread ID.")?
                        .to_string(),
                )
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
            Err(e) => return Err(format!("Could not read Codex session: {e}")),
        }
    } else {
        None
    };
    let session = runtime()
        .block_on(async {
            if let Some(id) = saved {
                match agent.resume_session_with_mcp(&id, &primary, &roots, &preview_servers).await {
                    Ok(session) => return Ok(session),
                    Err(Error::SessionNotFound(_)) => {}
                    Err(error) => return Err(error),
                }
            }
            agent.create_session_with_mcp(&primary, &roots, &preview_servers).await
        })
        .map_err(|e| e.to_string())?;
    if !ephemeral {
        save_session(&path, &primary, session.id())?;
        let mut guard = state.lock().unwrap();
        guard.codex_sessions.insert(project_id, session.clone());
        guard.agents.insert(
            project_id,
            AgentSlot {
                agent_id: session.id().into(),
                busy,
            },
        );
    }
    Ok((session, ephemeral))
}

pub(super) fn prepare(state: &Shared, message: &Value) -> Result<Value, String> {
    let project_id = project_id_of(message.get("project"))?;
    let agent = selected_client(state)?;
    let status = runtime()
        .block_on(agent.auth_status(true))
        .map_err(|e| e.to_string())?;
    if !status.authenticated {
        return Ok(json!({"configured":true,"ready":false,"runtime":"codex"}));
    }
    let project = state
        .lock()
        .unwrap()
        .projects
        .get(&project_id)
        .ok_or("Project not configured")?
        .clone_project();
    let (session, _) = acquire(state, project_id, &project, &agent, false)?;
    publish_info(state, project_id);
    Ok(json!({"ready":true,"hasAgent":true,"agentId":session.id(),"runtime":"codex"}))
}

fn codex_memory_activity(project_id: i64, run_id: &str, id: &str, item: &Value, failed: bool) {
    match item["type"].as_str() {
        Some("commandExecution") => {
            let Some(command) = item["command"].as_str() else { return };
            let cwd = item["cwd"].as_str().unwrap_or("");
            let outcome = if let Some(code) = item["exitCode"].as_i64() {
                format!("Exit code {code}")
            } else {
                item["status"].as_str().unwrap_or("Exit status unavailable").to_owned()
            };
            let mut detail = format!("{command}\nWorking directory: {cwd}\n{outcome}");
            if failed {
                if let Some(error) = item["aggregatedOutput"].as_str().filter(|text| !text.is_empty()) {
                    detail.push_str(&format!("\n{}", error.chars().rev().take(800).collect::<Vec<_>>().into_iter().rev().collect::<String>()));
                }
            }
            publish_memory(project_id, run_id, if failed { "failure" } else { "command" }, id, &detail, None);
        }
        Some("fileChange") if !failed => {
            for change in item["changes"].as_array().into_iter().flatten() {
                if let Some(path) = change["path"].as_str().filter(|path| !is_internal_state_path(path)) {
                    publish_memory(project_id, run_id, "edit", &format!("{id}:{path}"), path, None);
                }
            }
        }
        _ => {}
    }
}

pub(super) fn run(state: &Shared, message: &Value) -> Result<Value, String> {
    let project_id = number_id(message.get("projectId"));
    let task = text_field(message, "task");
    if task.is_empty() {
        return Err("Task description cannot be empty.".into());
    }
    let agent = selected_client(state)?;
    let project = state
        .lock()
        .unwrap()
        .projects
        .get(&project_id)
        .ok_or("Coding agent is not configured for this project.")?
        .clone_project();
    let run_id = new_id();
    {
        let mut guard = state.lock().unwrap();
        if working_count_locked(&guard, project_id) >= MAX_CONCURRENT_RUNS {
            return Err(
                "Already running four coding tasks. Stop one before starting another.".into(),
            );
        }
        guard.runs.entry(project_id).or_default().push(RunRecord {
            run_id: run_id.clone(),
            sdk_run_id: None,
            agent_id: String::new(),
            ephemeral: false,
            task: task.clone(),
            status: "working".into(),
            started_at: now_ms(),
            input_tokens: 0,
            context_window: 0,
        });
        prune_runs(&mut guard, project_id);
    }
    publish_memory(project_id, &run_id, "task", "start", &task, message["previewUrl"].as_str());
    broadcast_runs(state, project_id);
    publish_ui(
        state,
        project_id,
        &run_id,
        "working",
        &task,
        vec![step("start", "Starting a task", "in_progress")],
        None,
        "idle",
    );
    let state = Arc::clone(state);
    let run = run_id.clone();
    let message = message.clone();
    std::thread::spawn(move || drive(&state, project_id, &run, &task, &project, &agent, &message));
    Ok(json!({"ok":true,"running":true,"runId":run_id,"message":"Coding task started."}))
}

fn drive(
    state: &Shared,
    project_id: i64,
    run_id: &str,
    task: &str,
    project: &Project,
    agent: &CodexAgent,
    message: &Value,
) {
    let (session, ephemeral) = match acquire(state, project_id, project, agent, true) {
        Ok(session) => session,
        Err(error) => {
            fail_start(state, project_id, run_id, task, &error);
            return;
        }
    };
    {
        let mut guard = state.lock().unwrap();
        guard.codex_runs.insert(run_id.into(), session.clone());
        if let Some(run) = guard
            .runs
            .get_mut(&project_id)
            .and_then(|runs| runs.iter_mut().find(|r| r.run_id == run_id))
        {
            run.agent_id = session.id().into();
            run.ephemeral = ephemeral;
        }
    }
    let mut items = vec![
        step("start", "Starting a task", "completed"),
        step("project", "Working on Project", "in_progress"),
    ];
    let mut summary = String::new();
    let mut failed = false;
    let mut cancelled = false;
    let mut checkpoint = None;
    let result = (|| -> Result<(), String> {
        if stop_was_requested(state, project_id, run_id) {
            cancelled = true;
            return Ok(());
        }
        let context = message["contextItems"].as_array();
        let images = task_images(context)?;
        let paths: Vec<String> = images["images"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v["path"].as_str().map(str::to_string))
            .collect();
        let prompt = format!("{}\n\nWebuildfy runId for every preview tool call: {run_id}", prepare_task(project, task, context, message["previewUrl"].as_str()));
        checkpoint = Some(checkpoints::begin(
            &project.primary,
            &project.folders,
            task,
        )?);
        if stop_was_requested(state, project_id, run_id) {
            cancelled = true;
            return Ok(());
        }
        runtime().block_on(async {
            let mut stream = session
                .run_stream(&prompt, &paths)
                .await
                .map_err(|e| e.to_string())?;
            if stop_was_requested(state, project_id, run_id) {
                session.cancel().await.map_err(|e| e.to_string())?;
            }
            let mut delta = String::new();
            let mut last_ui = Instant::now() - Duration::from_secs(1);
            while let Some(event) = stream.recv().await {
                let mut immediate = true;
                match event {
                    Event::Started { turn_id } => {
                        remember_sdk_run(state, project_id, run_id, &turn_id);
                        if stop_was_requested(state, project_id, run_id) {
                            session.cancel().await.map_err(|e| e.to_string())?;
                        }
                    }
                    Event::Thinking { text, .. } => {
                        upsert_step(
                            &mut items,
                            step("thinking", &progress_label(&text), "in_progress"),
                        );
                        immediate = false;
                    }
                    Event::AssistantDelta { text, .. } => {
                        delta.push_str(&text);
                        upsert_step(
                            &mut items,
                            step("assistant-progress", &progress_label(&delta), "in_progress"),
                        );
                        immediate = false;
                    }
                    Event::AssistantMessage { item_id, text } => {
                        publish_memory(project_id, run_id, "progress", &item_id, &text, None);
                        summary = text;
                        delta.clear();
                    }
                    Event::ToolStarted { item_id, title } => upsert_step(
                        &mut items,
                        step(
                            &format!("codex-{item_id}"),
                            &trim_text(&title, 240),
                            "in_progress",
                        ),
                    ),
                    Event::ToolCompleted { item_id, title, item } => {
                        codex_memory_activity(project_id, run_id, &item_id, &item, false);
                        upsert_step(
                            &mut items,
                            step(&format!("codex-{item_id}"), &trim_text(&title, 240), "completed"),
                        );
                    }
                    Event::ToolFailed { item_id, title, item } => {
                        codex_memory_activity(project_id, run_id, &item_id, &item, true);
                        upsert_step(
                            &mut items,
                            step(&format!("codex-{item_id}"), &trim_text(&title, 240), "error"),
                        );
                    }
                    Event::ApprovalRequested(request) => {
                        show_request(state, project_id, run_id, agent, request).await?
                    }
                    Event::ApprovalResolved { request_id } => {
                        resolve_request(state, project_id, run_id, &request_id)
                    }
                    Event::Usage {
                        input_tokens,
                        context_window,
                    } => {
                        let mut guard = state.lock().unwrap();
                        if let Some(run) = guard
                            .runs
                            .get_mut(&project_id)
                            .and_then(|r| r.iter_mut().find(|r| r.run_id == run_id))
                        {
                            run.input_tokens = input_tokens;
                            if let Some(window) = context_window {
                                run.context_window = window;
                            }
                        }
                    }
                    Event::Completed => break,
                    Event::Cancelled => {
                        cancelled = true;
                        break;
                    }
                    Event::Failed(error) => {
                        return Err(error.to_string());
                    }
                }
                if immediate || last_ui.elapsed() >= Duration::from_millis(70) {
                    publish_ui(
                        state,
                        project_id,
                        run_id,
                        "working",
                        task,
                        items.clone(),
                        None,
                        "idle",
                    );
                    last_ui = Instant::now();
                }
            }
            Ok(())
        })
    })();
    if let Err(error) = result {
        failed = true;
        summary = error;
    }
    if stop_was_requested(state, project_id, run_id) {
        cancelled = true;
    }
    if cancelled {
        summary = "Stopped.".into();
        failed = false;
    }
    if let Some(checkpoint) = checkpoint {
        match checkpoints::finish(&checkpoint, run_id) {
            Ok(update) => {
                publish_checkpoint_memory(project_id, run_id, &update);
                publish_checkpoints(project_id, &update);
            }
            Err(error) => {
                upsert_step(
                    &mut items,
                    step(
                        "checkpoint",
                        &format!("Could not record changes: {error}"),
                        "error",
                    ),
                );
            }
        }
    }
    let pending: Vec<Value> = state
        .lock()
        .unwrap()
        .codex_pending
        .values()
        .filter(|(p, r, _)| *p == project_id && r == run_id)
        .map(|(_, _, r)| r.id.clone())
        .collect();
    for id in pending {
        resolve_request(state, project_id, run_id, &id);
    }
    if ephemeral && agent.is_alive() {
        if let Err(error) = runtime().block_on(session.close()) {
            upsert_step(
                &mut items,
                step(
                    "session-close",
                    &format!("Could not release Codex session: {error}"),
                    "error",
                ),
            );
        }
    }
    for item in &mut items {
        if item.status == "in_progress" {
            item.status = "completed".into();
        }
    }
    upsert_step(
        &mut items,
        step(
            "done",
            if cancelled {
                "Stopped"
            } else if failed {
                "Task failed"
            } else {
                "Task completed"
            },
            if failed { "error" } else { "completed" },
        ),
    );
    publish_ui(
        state,
        project_id,
        run_id,
        "idle",
        task,
        items,
        Some(&summary),
        if cancelled {
            "stopped"
        } else if failed {
            "error"
        } else {
            "done"
        },
    );
    {
        let mut guard = state.lock().unwrap();
        guard.codex_runs.remove(run_id);
        if !ephemeral {
            if let Some(slot) = guard.agents.get_mut(&project_id) {
                if slot.agent_id == session.id() {
                    slot.busy = false;
                }
            }
        }
        // A crashed process must resume the durable thread in a fresh process next time.
        if !agent.is_alive() {
            guard.codex_sessions.clear();
            guard.agents.clear();
        }
    }
    finish_record(state, project_id, run_id);
    broadcast_runs(state, project_id);
    publish_info(state, project_id);
}

async fn show_request(
    state: &Shared,
    project_id: i64,
    run_id: &str,
    agent: &CodexAgent,
    request: ApprovalRequest,
) -> Result<(), String> {
    if request.method == "item/commandExecution/requestApproval" {
        let command=request.params["command"].as_str().unwrap_or("");
        let cwd=request.params["cwd"].as_str().unwrap_or(".");
        if cursor_sdk::local::blocks_development_build(command, Path::new(cwd)) {
            return agent.respond(&request,json!({"decision":"decline"})).await.map_err(|e|e.to_string());
        }
    }
    let payload = match request.method.as_str() {
        "item/tool/requestUserInput" => {
            let questions: Vec<Value> = request.params["questions"].as_array().into_iter().flatten().map(|q| {
                let options: Vec<Value> = q["options"].as_array().into_iter().flatten().map(|o| json!({"id":o["label"],"label":o["label"]})).collect();
                json!({"id":q["id"],"prompt":q["question"],"options":options,"allowMultiple":false,"isSecret":q["isSecret"] == true})
            }).collect();
            json!({"askQuestionInteractionQuery":{"args":{"title":"Codex needs your input","questions":questions}}})
        }
        "item/commandExecution/requestApproval"
        | "item/fileChange/requestApproval"
        | "item/permissions/requestApproval" => {
            let mut payload = request.params.clone();
            payload["title"] = json!(if request.method == "item/fileChange/requestApproval" {
                "Allow Codex to change these files?"
            } else if request.method == "item/permissions/requestApproval" {
                "Allow Codex additional permissions for this turn?"
            } else {
                "Allow this Codex command?"
            });
            payload
        }
        _ => {
            return agent
                .reject_request(&request)
                .await
                .map_err(|e| e.to_string());
        }
    };
    let id = request.id.to_string();
    state
        .lock()
        .unwrap()
        .codex_pending
        .insert(id.clone(), (project_id, run_id.into(), request));
    emit(
        &json!({"kind":"event","projectId":project_id,"payload":{"type":"webuildfy-interaction","runId":run_id,
        "request":{"id":id,"kind":"tool","payload":payload}}}),
    );
    Ok(())
}

fn resolve_request(state: &Shared, project_id: i64, run_id: &str, id: &Value) {
    let key = id.to_string();
    state.lock().unwrap().codex_pending.remove(&key);
    emit(
        &json!({"kind":"event","projectId":project_id,"payload":{"type":"webuildfy-interaction-resolved","requestId":key,"runId":run_id}}),
    );
}

pub(super) fn respond(state: &Shared, message: &Value) -> Result<Value, String> {
    let project_id = number_id(message.get("projectId"));
    let key = text_field(message, "requestId");
    let (request, agent) = {
        let guard = state.lock().unwrap();
        let (project, _, request) = guard
            .codex_pending
            .get(&key)
            .ok_or("This request is no longer pending.")?;
        if *project != project_id {
            return Err("This request belongs to another project.".into());
        }
        (
            request.clone(),
            guard.codex_client.clone().ok_or("Codex is unavailable.")?,
        )
    };
    let result = approval_result(&request, &message["response"])?;
    runtime()
        .block_on(agent.respond(&request, result))
        .map_err(|e| e.to_string())?;
    state.lock().unwrap().codex_pending.remove(&key);
    Ok(json!({"ok":true}))
}

fn approval_result(request: &ApprovalRequest, response: &Value) -> Result<Value, String> {
    let approved = response["approved"] == true;
    Ok(match request.method.as_str() {
        "item/commandExecution/requestApproval" | "item/fileChange/requestApproval" => {
            json!({"decision":if approved {"accept"} else {"decline"}})
        }
        "item/permissions/requestApproval" => {
            json!({"permissions":if approved {request.params["permissions"].clone()} else {json!({})},"scope":"turn"})
        }
        "item/tool/requestUserInput" => {
            let mut answers = serde_json::Map::new();
            for q in request.params["questions"].as_array().into_iter().flatten() {
                let id = q["id"].as_str().ok_or("Invalid Codex question ID")?;
                let row = response["answers"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .find(|a| a["questionId"] == id);
                let mut values = Vec::new();
                if approved {
                    if let Some(row) = row {
                        values.extend(
                            row["selectedOptionIds"]
                                .as_array()
                                .into_iter()
                                .flatten()
                                .filter_map(Value::as_str)
                                .map(str::to_string),
                        );
                        if let Some(text) = row["freeformText"]
                            .as_str()
                            .filter(|s| !s.trim().is_empty())
                        {
                            values.push(text.into());
                        }
                    }
                    if values.is_empty() {
                        return Err("Answer each Codex question before continuing.".into());
                    }
                }
                answers.insert(id.into(), json!({"answers":values}));
            }
            json!({"answers":answers})
        }
        _ => return Err("Unsupported Codex request.".into()),
    })
}

pub(super) fn stop(state: &Shared, message: &Value) -> Result<Value, String> {
    let project = number_id(message.get("projectId"));
    let requested = text_field(message, "runId");
    let all = message["all"] == true;
    let (ids, sessions) = {
        let mut guard = state.lock().unwrap();
        let mut ids: Vec<String> = guard
            .runs
            .get(&project)
            .into_iter()
            .flatten()
            .filter(|r| {
                r.status == "working" && (all || requested.is_empty() || r.run_id == requested)
            })
            .map(|r| r.run_id.clone())
            .collect();
        if !all && requested.is_empty() {
            ids = ids.into_iter().rev().take(1).collect();
        }
        guard.stop_requested.extend(ids.clone());
        let sessions: Vec<CodexSession> = ids
            .iter()
            .filter_map(|id| guard.codex_runs.get(id).cloned())
            .collect();
        (ids, sessions)
    };
    for session in sessions {
        runtime()
            .block_on(session.cancel())
            .map_err(|e| e.to_string())?;
    }
    Ok(
        json!({"ok":true,"stopped":!ids.is_empty(),"message":if ids.is_empty() {"No coding task is running."} else {"Coding task is stopping."}}),
    )
}

pub(super) fn steer(state: &Shared, message: &Value) -> Result<Value, String> {
    let project = number_id(message.get("projectId"));
    let run = text_field(message, "runId");
    let text = text_field(message, "text");
    if text.is_empty() {
        return Err("Instruction cannot be empty.".into());
    }
    let session = {
        let guard = state.lock().unwrap();
        if !guard
            .runs
            .get(&project)
            .into_iter()
            .flatten()
            .any(|r| r.run_id == run && r.status == "working")
        {
            return Err("This task has finished.".into());
        }
        guard
            .codex_runs
            .get(&run)
            .cloned()
            .ok_or("The task is still starting.")?
    };
    runtime()
        .block_on(session.steer(&scoped_request(&text)))
        .map_err(|e| e.to_string())?;
    Ok(json!({"ok":true}))
}

pub(super) fn reset(state: &Shared, message: &Value) -> Result<Value, String> {
    let project_id = number_id(message.get("projectId"));
    if working_count(state, project_id) > 0 {
        return Err("Stop active tasks before resetting the conversation.".into());
    }
    let agent = selected_client(state)?;
    unload_primary(state, project_id)?;
    let project = state
        .lock()
        .unwrap()
        .projects
        .get(&project_id)
        .ok_or("Project not configured")?
        .clone_project();
    let primary = fs::canonicalize(&project.primary)
        .map_err(|e| e.to_string())?
        .to_string_lossy()
        .to_string();
    match fs::remove_file(session_path(&primary, &agent)) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e.to_string()),
    }
    {
        let mut guard = state.lock().unwrap();
        guard.codex_sessions.remove(&project_id);
        guard.agents.remove(&project_id);
        guard.runs.remove(&project_id);
    }
    let (session, _) = acquire(state, project_id, &project, &agent, false)?;
    broadcast_runs(state, project_id);
    publish_info(state, project_id);
    Ok(
        json!({"ok":true,"agentId":session.id(),"message":"Started a fresh coding agent conversation."}),
    )
}

pub(super) fn release(state: &Shared, project_id: i64) -> Result<Value, String> {
    let _configuration = configuration_gate();
    if working_count(state, project_id) > 0 {
        return Err("Stop active coding tasks before releasing the session.".into());
    }
    unload_primary(state, project_id)?;
    Ok(json!({"released":true}))
}

fn unload_primary(state: &Shared, project_id: i64) -> Result<(), String> {
    let (previous, alive) = {
        let mut guard = state.lock().unwrap();
        guard.agents.remove(&project_id);
        let previous = guard.codex_sessions.remove(&project_id);
        (
            previous,
            guard
                .codex_client
                .as_ref()
                .is_some_and(CodexAgent::is_alive),
        )
    };
    if alive {
        if let Some(previous) = previous {
            runtime()
                .block_on(previous.close())
                .map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

pub(super) fn shutdown(state: &Shared) {
    let agent = {
        let mut guard = state.lock().unwrap();
        guard.codex_sessions.clear();
        guard.codex_runs.clear();
        guard.codex_client.take()
    };
    if let Some(agent) = agent {
        runtime().block_on(agent.shutdown());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn permissions_are_only_granted_for_the_current_turn() {
        let r = ApprovalRequest {
            id: json!(1),
            method: "item/permissions/requestApproval".into(),
            params: json!({"permissions":{"network":{"enabled":true}}}),
        };
        assert_eq!(
            approval_result(&r, &json!({"approved":false})).unwrap(),
            json!({"permissions":{},"scope":"turn"})
        );
        assert_eq!(
            approval_result(&r, &json!({"approved":true})).unwrap()["permissions"],
            r.params["permissions"]
        );
    }
    #[test]
    fn defaults_do_not_inherit_cursor_auto_approval_or_full_access() {
        let config = configuration(&json!({"interactionPolicy":"approve"})).unwrap();
        assert_eq!(config.sandbox, SandboxMode::WorkspaceWrite);
        assert!(configuration(&json!({"codexSandbox":"danger-full-access"})).is_err());
        assert!(configuration(&json!({"codexTimeoutSeconds":"0"})).is_err());
    }
    #[test]
    fn provider_switch_cannot_interrupt_running_work() {
        let mut state = State {
            codex_selected: true,
            ..State::default()
        };
        state.runs.insert(
            1,
            vec![RunRecord {
                run_id: "r".into(),
                sdk_run_id: None,
                agent_id: "t".into(),
                ephemeral: false,
                task: "task".into(),
                status: "working".into(),
                started_at: 0,
                input_tokens: 0,
                context_window: 0,
            }],
        );
        let shared = Arc::new(Mutex::new(state));
        assert!(select_cursor(&shared).is_err());
        assert!(is_selected(&shared));
    }
}
