use super::agent_run::{run_agent_turn, CheckpointCallback, RunConfig, RunOptions};
use super::checkpoint::{CheckpointState, CheckpointStore};
use super::outside::outside_commands_from_options;
use super::policy::{interaction_policy_from_options, web_fetch_allowed_from_options};
use super::{
    approval::Approvals,
    sessions::Sessions,
    store::{now_ms, Store},
    workspace::Workspace,
};
use crate::{connect::write_frame, error::SdkError};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};

#[derive(Clone)]
struct AgentRecord {
    api_key: String,
    defaults: Value,
    sessions: Arc<Sessions>,
}
struct ActiveRun {
    id: String,
    cancel: Arc<AtomicBool>,
    handle: JoinHandle<()>,
}
pub struct LocalPlatform {
    workspace: PathBuf,
    default_api_key: String,
    agents: Mutex<HashMap<String, AgentRecord>>,
    runs: Mutex<HashMap<String, ActiveRun>>,
    lifecycle: Mutex<()>,
    checkpoints: Arc<CheckpointStore>,
    pub(crate) store: Arc<Store>,
    approvals: Arc<Approvals>,
}
impl LocalPlatform {
    pub fn new(workspace: &Path, default_api_key: &str) -> Self {
        let checkpoints = CheckpointStore::for_workspace(workspace);
        let directory = checkpoints
            .directory
            .clone()
            .unwrap_or_else(|| std::env::temp_dir().join("webuildfy-cursor-sdk"))
            .join("catalog");
        let store = Store::new(directory);
        // Runs cannot remain live after their owning process exits.
        if let Ok(runs) = store.list("runs") {
            for run in runs {
                if run["status"] == "running" && !owner_alive(&run) {
                    if let Some(id) = run["id"].as_str() {
                        let _=store.append(id,&json!({"error":{"message":"Agent process exited before this run completed","code":"interrupted"}}));
                    }
                }
            }
        }
        Self {
            workspace: workspace.into(),
            default_api_key: default_api_key.into(),
            agents: Mutex::new(HashMap::new()),
            runs: Mutex::new(HashMap::new()),
            lifecycle: Mutex::new(()),
            checkpoints,
            store,
            approvals: Approvals::new(),
        }
    }
    pub fn ping(&self) -> Value {
        json!({"message":"pong"})
    }

    /// Auth, project context and the Cursor connection for an agent that is
    /// waiting for a task.
    pub fn warm(&self, id: &str) -> Result<(), SdkError> {
        let record = self
            .agents
            .lock()
            .expect("agents")
            .get(id)
            .cloned()
            .ok_or_else(|| SdkError::Agent(format!("Unknown agent {id}")))?;
        let workspace = self.validate_options(&record.defaults)?;
        super::agent_run::warm_local_session(
            &record.api_key,
            &workspace.roots,
            &workspace.primary,
            &record.sessions.directory,
            &workspace.primary,
        )
    }
    fn validate_options(&self, options: &Value) -> Result<Workspace, SdkError> {
        if options.get("cloud").is_some_and(|v| !v.is_null()) {
            return Err(SdkError::Configuration(
                "Use CloudApiClient for cloud execution".into(),
            ));
        }
        if options
            .pointer("/local/sandboxOptions/enabled")
            .and_then(Value::as_bool)
            == Some(true)
        {
            return Err(SdkError::Configuration(
                "OS sandboxing is not implemented".into(),
            ));
        }
        super::mcp::validate(&options["mcpServers"])?;
        if options.get("model").is_some_and(|v| !v.is_null()) {
            let _: crate::options::ModelSelection =
                serde_json::from_value(options["model"].clone())?;
        }
        if let Some(params) = options.pointer("/model/params") {
            let _: Vec<crate::options::ModelParameterValue> =
                serde_json::from_value(params.clone())?;
        }
        super::wire::tool_headers(options)?;
        Workspace::from_options(&self.workspace, options)
    }
    fn selection(options: &Value) -> Value {
        let mut m = options.get("model").cloned().unwrap_or_else(|| json!({}));
        if m["id"].as_str().is_none_or(|id| id.trim().is_empty()) {
            m["id"] = json!("composer-2.5");
        }
        m
    }
    fn durable_options(options: &Value) -> Value {
        let mut v = options.clone();
        if let Some(v) = v.as_object_mut() {
            v.remove("apiKey");
        }
        v
    }
    fn record(&self, id: &str, options: &Value) -> AgentRecord {
        AgentRecord {
            api_key: options
                .get("apiKey")
                .and_then(Value::as_str)
                .unwrap_or(&self.default_api_key)
                .into(),
            defaults: Self::durable_options(options),
            sessions: Sessions::new(self.store.directory.join("shells").join(id)),
        }
    }
    pub fn create_agent(&self, options: &Value) -> Result<Value, SdkError> {
        let workspace = self.validate_options(options)?;
        let id = format!("agent-{}", uuid::Uuid::new_v4());
        let model = Self::selection(options);
        self.store.put("agents",&id,&json!({"id":id,"agentId":id,"runtime":"local","cwd":workspace.primary,"name":options.get("name").and_then(Value::as_str).unwrap_or("Untitled agent"),"summary":"","createdAt":now_ms(),"lastModified":now_ms(),"archived":false,"model":model,"options":Self::durable_options(options)}))?;
        self.agents
            .lock()
            .expect("agents")
            .insert(id.clone(), self.record(&id, options));
        Ok(json!({"agentId":id,"model":model}))
    }
    pub fn resume_agent(&self, id: &str, options: &Value) -> Result<Value, SdkError> {
        let _gate = self.lifecycle.lock().expect("lifecycle");
        let saved = self.store.get("agents", id)?;
        let mut effective = saved["options"].clone();
        merge(&mut effective, options);
        self.validate_options(&effective)?;
        if self
            .runs
            .lock()
            .expect("runs")
            .get(id)
            .is_some_and(|r| !r.handle.is_finished())
        {
            return Err(SdkError::Agent(
                "Cannot change options during an active run".into(),
            ));
        }
        self.store.update("agents", id, |v| {
            v["options"] = Self::durable_options(&effective);
            v["model"] = Self::selection(&effective);
        })?;
        self.agents
            .lock()
            .expect("agents")
            .insert(id.into(), self.record(id, &effective));
        Ok(json!({"agentId":id,"model":Self::selection(&effective)}))
    }
    pub fn close_agent(&self, id: &str) {
        let _gate = self.lifecycle.lock().expect("lifecycle");
        self.cancel_runs_for_agent(id);
        if let Some(record) = self.agents.lock().expect("agents").remove(id) {
            record.sessions.stop_all();
        } else if self.store.get("agents", id).is_ok() {
            Sessions::new(self.store.directory.join("shells").join(id)).stop_all();
        }
    }
    pub fn send_stream(
        self: &Arc<Self>,
        id: &str,
        message: &Value,
        options: &Value,
    ) -> Result<Box<dyn Read + Send>, SdkError> {
        let record = self
            .agents
            .lock()
            .expect("agents")
            .get(id)
            .cloned()
            .ok_or_else(|| SdkError::Agent(format!("Unknown agent {id}")))?;
        let text = message["text"].as_str().unwrap_or("").to_string();
        if text.trim().is_empty()
            && !["images", "videos", "documents", "audio"].iter().any(|k| {
                message
                    .get(k)
                    .and_then(Value::as_array)
                    .is_some_and(|v| !v.is_empty())
            })
        {
            return Err(SdkError::Configuration("Message cannot be empty".into()));
        }
        let mut effective = record.defaults.clone();
        merge(&mut effective, options);
        let workspace = self.validate_options(&effective)?;
        let model = Self::selection(&effective);
        let model_id = model["id"].as_str().unwrap().to_string();
        // The pinned service accepts native video only on Gemini. Other vision
        // models receive the processor's explicitly labelled timestamped frames.
        let native_video = model_id.to_ascii_lowercase().contains("gemini");
        let message = message.clone();

        let _gate = self.lifecycle.lock().expect("lifecycle");
        if let Some(old) = self.runs.lock().expect("runs").get(id) {
            if !old.handle.is_finished()
                && options.pointer("/local/force").and_then(Value::as_bool) != Some(true)
            {
                return Err(SdkError::Agent("active run".into()));
            }
        }
        self.cancel_runs_for_agent(id);
        let checkpoint = if options.pointer("/local/resume").and_then(Value::as_bool) == Some(false)
        {
            None
        } else {
            self.checkpoints.get(id)?
        };
        let run_id = format!("run-{}", uuid::Uuid::new_v4());
        let cancel = Arc::new(AtomicBool::new(false));
        self.store.put("runs",&run_id,&json!({"id":run_id,"agentId":id,"status":"running","ownerPid":std::process::id(),"createdAt":now_ms(),"model":model}))?;
        self.store.update("agents", id, |v| {
            v["model"] = model.clone();
            v["status"] = json!("running");
            v["lastModified"] = json!(now_ms());
            v["options"] = Self::durable_options(&effective);
        })?;
        if let Some(record) = self.agents.lock().expect("agents").get_mut(id) {
            record.defaults = Self::durable_options(&effective);
        }
        let (reader, writer) = pipe::pipe();
        let mut writer = RecordingWriter {
            inner: Box::new(writer),
            store: Arc::clone(&self.store),
            id: run_id.clone(),
            buffer: Vec::new(),
            offset: 0,
        };
        let initial = json!({"runId":run_id,"sdkMessage":{"type":"system","subtype":"init","agent_id":id,"run_id":run_id,"model":model}});
        write_frame(&mut writer, false, &serde_json::to_vec(&initial)?)?;
        write_frame(
            &mut writer,
            false,
            &serde_json::to_vec(
                &json!({"sdkMessage":{"type":"user","agent_id":id,"run_id":run_id,"message":{"role":"user","content":[{"type":"text","text":text}]}}}),
            )?,
        )?;
        let checkpoints = Arc::clone(&self.checkpoints);
        let conversation_id = id.to_string();
        let agent_id = id.to_string();
        let callback: CheckpointCallback =
            Arc::new(move |state: CheckpointState| checkpoints.save(&agent_id, state));
        let tool_options = json!({"tools":effective.get("tools"),"disallowedTools":effective.get("disallowedTools")});
        let mcp_config = effective["mcpServers"].clone();
        let mode = effective
            .get("mode")
            .and_then(Value::as_str)
            .unwrap_or("agent")
            .to_string();
        let outside_commands = outside_commands_from_options(&effective);
        let sessions = Arc::clone(&record.sessions);
        let api_key = record.api_key.clone();
        let store = Arc::clone(&self.store);
        let approvals = Arc::clone(&self.approvals);
        let cancel_thread = Arc::clone(&cancel);
        let policy = interaction_policy_from_options(&effective);
        let web_fetch = web_fetch_allowed_from_options(&effective);
        let run_id_thread = run_id.clone();
        let handle = thread::spawn(move || {
            let mcp = match super::mcp::McpTools::load(&mcp_config) {
                Ok(tools) => Arc::new(tools),
                Err(error) => {
                    let bytes = serde_json::to_vec(&json!({"error":{"message":error.to_string()}})).unwrap_or_default();
                    let _ = write_frame(&mut writer, true, &bytes);
                    return;
                }
            };
            // TypeScript decodes images inside executor.run(), after the run is
            // already marked starting. Keep Send returning as soon as the stream
            // exists so the UI is not blocked on attachment bytes.
            let media = match super::attachments::prepare_media(&message) {
                Ok(mut media) => {
                    if !native_video {
                        media.videos.clear();
                    }
                    media
                }
                Err(error) => {
                    let bytes = serde_json::to_vec(&json!({"error":{"message":error.to_string()}}))
                        .unwrap_or_default();
                    let _ = write_frame(&mut writer, true, &bytes);
                    return;
                }
            };
            let run_options = Arc::new(RunOptions {
                workspace: workspace.clone(),
                model,
                recovery: Arc::new(super::agent_run::RecoveryState::default()),
                tool_options,
                mcp,
                selected_context: json!({"selectedImages":media.images,"selectedVideos":media.videos,"selectedDocuments":media.documents,"extraContext":media.extra_context}),
                mode,
                run_id: run_id_thread.clone(),
                generation_id: run_id_thread
                    .strip_prefix("run-")
                    .unwrap_or(&run_id_thread)
                    .to_string(),
                accepts_steering: true,
                conversation_id,
                store,
                approvals,
                sessions,
                outside_commands,
                temporary_attachments: Arc::new(Mutex::new(std::collections::HashSet::new())),
            });
            let config = RunConfig {
                workspace: &workspace.primary,
                options: run_options,
                api_key: &api_key,
                model: &model_id,
                prompt: &text,
                cancel: cancel_thread,
                checkpoint,
                on_checkpoint: Some(callback),
                interaction_policy: policy,
                web_fetch_allowed: web_fetch,
            };
            let _ = run_agent_turn(config, Box::new(writer));
        });
        self.runs.lock().expect("runs").insert(
            id.into(),
            ActiveRun {
                id: run_id,
                cancel: Arc::clone(&cancel),
                handle,
            },
        );
        Ok(Box::new(StreamCleanup {
            agent_id: id.into(),
            platform: Arc::clone(self),
            cancel,
            inner: reader,
        }))
    }
    pub fn rpc(&self, method: &str, body: &Value) -> Result<Value, SdkError> {
        let id = body.get("agentId").and_then(Value::as_str).unwrap_or("");
        let run = body.get("runId").and_then(Value::as_str).unwrap_or("");
        let options = body.get("options").cloned().unwrap_or_else(|| json!({}));
        match method {
            "GetAgent" => {
                let mut info = self.store.get("agents", id)?;
                info.as_object_mut().unwrap().remove("options");
                Ok(json!({"agent":info}))
            }
            "ListAgents" => {
                let mut items = self
                    .store
                    .list("agents")?
                    .into_iter()
                    .filter(|v| options["includeArchived"] == true || v["archived"] != true)
                    .collect::<Vec<_>>();
                for v in &mut items {
                    v.as_object_mut().unwrap().remove("options");
                }
                Store::page(items, &options)
            }
            "ArchiveAgent" | "UnarchiveAgent" => {
                self.store.update("agents", id, |v| {
                    v["archived"] = json!(method == "ArchiveAgent")
                })?;
                Ok(json!({}))
            }
            "DeleteAgent" => {
                self.close_agent(id);
                self.store.delete_agent(id)?;
                self.checkpoints.clear(id);
                Ok(json!({}))
            }
            "ReloadAgent" => {
                self.store.get("agents", id)?;
                self.checkpoints.reload(id)?;
                Ok(json!({}))
            }
            "ListRuns" => Store::page(
                self.store
                    .list("runs")?
                    .into_iter()
                    .filter(|v| v["agentId"] == id)
                    .collect(),
                &options,
            ),
            "GetRun" => Ok(json!({"run":self.store.get("runs",run)?})),
            "WaitLiveRun" => loop {
                let snapshot = self.store.get("runs", run)?;
                if snapshot["status"] != "running" {
                    return Ok(json!({"result":snapshot}));
                }
                thread::sleep(std::time::Duration::from_millis(50));
            },
            "SteerRun" => {
                let text = body["text"].as_str().unwrap_or("").trim();
                if text.is_empty() {
                    return Err(SdkError::Configuration(
                        "Steering text cannot be empty".into(),
                    ));
                }
                if self.store.get("runs", run)?["status"] != "running" {
                    return Ok(json!({"outcome":"revert_to_followup"}));
                }
                let injection = uuid::Uuid::new_v4().to_string();
                self.store.put("steering", &injection, &json!({"id":injection,"runId":run,"text":text,"state":"pending","createdAt":now_ms()}))?;
                let until = std::time::Instant::now() + std::time::Duration::from_secs(15);
                loop {
                    let value = self.store.get("steering", &injection)?;
                    let state = value["state"].as_str().unwrap_or("pending");
                    if state == "delivered" {
                        return Ok(json!({"injectionId":injection,"outcome":"complete_delivered"}));
                    }
                    if matches!(state, "rejected" | "cancelled" | "queuedForNextTurn")
                        || self.store.get("runs", run)?["status"] != "running"
                    {
                        return Ok(json!({"injectionId":injection,"outcome":"revert_to_followup"}));
                    }
                    if state != "queued" && std::time::Instant::now() >= until {
                        self.store.update("steering", &injection, |v| {
                            if v["state"] == "pending" {
                                v["state"] = json!("cancelled");
                            }
                        })?;
                        return Ok(json!({"injectionId":injection,"outcome":"revert_to_followup"}));
                    }
                    thread::sleep(std::time::Duration::from_millis(25));
                }
            }
            "CancelRun" => {
                self.store
                    .update("runs", run, |value| value["cancelRequested"] = json!(true))?;
                for active in self.runs.lock().expect("runs").values() {
                    if active.id == run {
                        active.cancel.store(true, Ordering::Relaxed);
                    }
                }
                Ok(json!({}))
            }
            "GetRunConversation" => Ok(
                json!({"conversationJson":serde_json::to_string(&self.store.turns_through(run)?)?}),
            ),
            "ListAgentMessages" => {
                self.store.get("agents", id)?;
                let offset = options["offset"].as_u64().unwrap_or(0) as usize;
                let limit = options["limit"].as_u64().unwrap_or(50) as usize;
                Ok(
                    json!({"messages":self.store.conversation(id)?.into_iter().skip(offset).take(limit).map(|message|json!({"type":message["type"],"uuid":format!("{}-{}",message["run_id"].as_str().unwrap_or(""),message["type"].as_str().unwrap_or("")),"agent_id":id,"message":message["message"]})).collect::<Vec<_>>()}),
                )
            }
            "ListInteractions" => {
                Ok(json!({"items":self.approvals.list(if run.is_empty(){None}else{Some(run)})}))
            }
            "RespondInteraction" => {
                let request = body["requestId"]
                    .as_str()
                    .ok_or_else(|| SdkError::Configuration("requestId is required".into()))?;
                self.approvals.respond(request, body["response"].clone())?;
                Ok(json!({}))
            }
            "SpawnShellSession" => {
                let record = self.agent_record(id)?;
                let workspace = self.validate_options(&record.defaults)?;
                let cwd = super::outside::materialize_path(
                    &workspace.primary,
                    body["cwd"].as_str().unwrap_or("."),
                );
                let command = body["command"]
                    .as_str()
                    .ok_or_else(|| SdkError::Configuration("command is required".into()))?;
                super::outside::check_shell(
                    &outside_commands_from_options(&record.defaults),
                    command,
                    &cwd,
                    &workspace.roots,
                )?;
                let shell = record.sessions.spawn(command, &cwd, "host", true)?;
                record.sessions.snapshot(shell)
            }
            "ListShellSessions" => Ok(json!({"items":self.agent_record(id)?.sessions.list()?})),
            "ReadShellSession" => self
                .agent_record(id)?
                .sessions
                .snapshot(body["shellId"].as_u64().unwrap_or(0) as u32),
            "WriteShellStdin" => {
                let record = self.agent_record(id)?;
                let workspace = self.validate_options(&record.defaults)?;
                super::outside::check_stdin(
                    &outside_commands_from_options(&record.defaults),
                    body["chars"].as_str().unwrap_or(""),
                    &workspace.roots,
                )?;
                let n = record.sessions.write(
                    body["shellId"].as_u64().unwrap_or(0) as u32,
                    body["chars"].as_str().unwrap_or(""),
                )?;
                Ok(json!({"lengthBefore":n}))
            }
            "ResizeShellSession" => {
                self.agent_record(id)?.sessions.resize(
                    body["shellId"].as_u64().unwrap_or(0) as u32,
                    body["rows"].as_u64().unwrap_or(24).clamp(1, 4096) as u16,
                    body["cols"].as_u64().unwrap_or(80).clamp(1, 4096) as u16,
                )?;
                Ok(json!({}))
            }
            "TerminateShellSession" => {
                self.agent_record(id)?
                    .sessions
                    .terminate(body["shellId"].as_u64().unwrap_or(0) as u32)?;
                Ok(json!({}))
            }
            "SearchConversations" => self.store.search(
                body["query"].as_str().unwrap_or(""),
                body["limit"].as_u64().unwrap_or(25).min(1000) as usize,
            ),
            "ListArtifacts" | "DownloadArtifact" => Err(SdkError::Configuration(
                "Artifacts are cloud-only; use CloudApiClient".into(),
            )),
            "GetUsage" => {
                self.store.get("agents", id)?;
                if run.starts_with("run-") {
                    return Err(SdkError::Configuration("Billed local usage is filtered by a server usage UUID, not a client run id; use GetTokenUsage for client run token counts".into()));
                }
                let record = self.agents.lock().expect("agents").get(id).cloned();
                let key = record
                    .as_ref()
                    .map(|r| r.api_key.as_str())
                    .unwrap_or(&self.default_api_key);
                let conversation = self
                    .checkpoints
                    .get(id)?
                    .map(|c| c.conversation_id)
                    .unwrap_or_else(|| id.into());
                let usage = crate::cloud::CloudApiClient::new(key, None).get_agent_usage(
                    &conversation,
                    if run.is_empty() { None } else { Some(run) },
                )?;
                Ok(json!({"usage":crate::cloud::sdk_usage(usage)}))
            }
            "GetTokenUsage" => {
                self.store.get("agents", id)?;
                let runs = self
                    .store
                    .list("runs")?
                    .into_iter()
                    .filter(|v| v["agentId"] == id && (run.is_empty() || v["id"] == run))
                    .collect::<Vec<_>>();
                let mut totals = json!({"inputTokens":0,"outputTokens":0,"cacheReadTokens":0,"cacheWriteTokens":0,"totalTokens":0});
                for r in &runs {
                    for key in [
                        "inputTokens",
                        "outputTokens",
                        "cacheReadTokens",
                        "cacheWriteTokens",
                        "totalTokens",
                    ] {
                        totals[key] = json!(
                            totals[key].as_u64().unwrap_or(0)
                                + r["usage"][key].as_u64().unwrap_or(0)
                        );
                    }
                }
                Ok(
                    json!({"usage":{"totalUsage":totals,"runs":runs.iter().map(|r|json!({"runId":r["id"],"usage":r["usage"]})).collect::<Vec<_>>(),"billingAvailable":false}}),
                )
            }
            _ => Err(SdkError::Configuration(format!(
                "Unsupported RPC SdkAgentService/{method}"
            ))),
        }
    }
    fn agent_record(&self, id: &str) -> Result<AgentRecord, SdkError> {
        self.agents
            .lock()
            .expect("agents")
            .get(id)
            .cloned()
            .ok_or_else(|| SdkError::Agent("Agent is not attached".into()))
    }
    pub fn observe(
        self: &Arc<Self>,
        id: &str,
        after: Option<&str>,
    ) -> Result<Box<dyn Read + Send>, SdkError> {
        self.store.get("runs", id)?;
        let mut offset = after
            .map(|v| v.parse::<usize>().map(|n| n + 1))
            .transpose()
            .map_err(|_| SdkError::Configuration("Invalid event offset".into()))?
            .unwrap_or(0);
        let (reader, mut writer) = std::io::pipe()?;
        let store = Arc::clone(&self.store);
        let id = id.to_string();
        let cancel = Arc::new(AtomicBool::new(false));
        let stop = Arc::clone(&cancel);
        thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                let Ok(events) = store.events(&id) else { break };
                for event in events.iter().skip(offset) {
                    if write_frame(
                        &mut writer,
                        false,
                        &serde_json::to_vec(event).unwrap_or_default(),
                    )
                    .is_err()
                    {
                        return;
                    }
                    offset += 1;
                }
                if store
                    .get("runs", &id)
                    .map(|r| r["status"] != "running")
                    .unwrap_or(true)
                {
                    let _ = write_frame(&mut writer, true, b"{}");
                    break;
                }
                thread::sleep(std::time::Duration::from_millis(50));
            }
        });
        Ok(Box::new(Observer {
            inner: reader,
            cancel,
        }))
    }
    pub fn cancel_agent(&self, id: &str) {
        self.cancel_runs_for_agent(id);
    }

    pub fn kill_all(&self) {
        let ids = self
            .runs
            .lock()
            .expect("runs")
            .keys()
            .cloned()
            .collect::<Vec<_>>();
        for id in ids {
            self.cancel_runs_for_agent(&id);
        }
        for record in self.agents.lock().expect("agents").values() {
            record.sessions.stop_foreground();
        }
    }
    fn cancel_runs_for_agent(&self, id: &str) {
        let run = self.runs.lock().expect("runs").remove(id);
        if let Some(run) = run {
            run.cancel.store(true, Ordering::Relaxed);
            // Join off this thread. A hung poll must not block the next send
            // while the lifecycle lock is held.
            thread::spawn(move || {
                let _ = run.handle.join();
            });
        }
    }
    fn finish_run(&self, id: &str, expected: &Arc<AtomicBool>) {
        let run = {
            let mut runs = self.runs.lock().expect("runs");
            if runs
                .get(id)
                .is_some_and(|r| Arc::ptr_eq(&r.cancel, expected))
            {
                runs.remove(id)
            } else {
                None
            }
        };
        if let Some(run) = run {
            run.cancel.store(true, Ordering::Relaxed);
            let _ = run.handle.join();
        }
    }
}
fn owner_alive(run: &Value) -> bool {
    let Some(pid) = run["ownerPid"].as_u64() else {
        return false;
    };
    #[cfg(unix)]
    unsafe {
        libc::kill(pid as i32, 0) == 0
    }
    #[cfg(not(unix))]
    {
        pid == u64::from(std::process::id())
    }
}
fn merge(target: &mut Value, source: &Value) {
    if let Some(source) = source.as_object() {
        if !target.is_object() {
            *target = json!({});
        }
        for (k, v) in source {
            if k == "model" {
                target[k] = v.clone();
            } else if v.is_object() {
                merge(&mut target[k], v);
            } else if !v.is_null() {
                target[k] = v.clone();
            }
        }
    }
}
struct Observer {
    inner: std::io::PipeReader,
    cancel: Arc<AtomicBool>,
}
impl Read for Observer {
    fn read(&mut self, b: &mut [u8]) -> std::io::Result<usize> {
        self.inner.read(b)
    }
}
impl Drop for Observer {
    fn drop(&mut self) {
        self.cancel.store(true, Ordering::Relaxed);
    }
}
struct StreamCleanup {
    agent_id: String,
    platform: Arc<LocalPlatform>,
    cancel: Arc<AtomicBool>,
    inner: pipe::Reader,
}
impl Read for StreamCleanup {
    fn read(&mut self, b: &mut [u8]) -> std::io::Result<usize> {
        self.inner.read(b)
    }
}
impl Drop for StreamCleanup {
    fn drop(&mut self) {
        self.platform.finish_run(&self.agent_id, &self.cancel);
    }
}
struct RecordingWriter {
    inner: Box<dyn Write + Send>,
    store: Arc<Store>,
    id: String,
    buffer: Vec<u8>,
    offset: usize,
}
impl Write for RecordingWriter {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.buffer.extend(bytes);
        loop {
            if self.buffer.len() < 5 {
                break;
            }
            let length = u32::from_be_bytes(self.buffer[1..5].try_into().unwrap()) as usize;
            if length > 64 * 1024 * 1024 {
                return Err(std::io::Error::other("Oversized event"));
            }
            if self.buffer.len() < 5 + length {
                break;
            }
            let end = self.buffer[0] & 2 != 0;
            let mut event: Value = serde_json::from_slice(&self.buffer[5..5 + length])?;
            event["offset"] = json!(self.offset.to_string());
            self.offset += 1;
            if let Some(message) = event.get_mut("sdkMessage") {
                message["run_id"] = json!(self.id);
                if message.get("agent_id").is_none() {
                    if let Ok(run) = self.store.get("runs", &self.id) {
                        message["agent_id"] = run["agentId"].clone();
                    }
                }
            }
            self.store
                .append(&self.id, &event)
                .map_err(std::io::Error::other)?;
            write_frame(&mut self.inner, end, &serde_json::to_vec(&event)?)?;
            self.buffer.drain(..5 + length);
        }
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        self.inner.flush()
    }
}
mod pipe {
    use std::io::{self, Read, Write};
    use std::sync::{Arc, Condvar, Mutex};

    struct Shared {
        buffer: Vec<u8>,
        read_at: usize,
        done: bool,
    }

    pub struct Reader {
        shared: Arc<(Mutex<Shared>, Condvar)>,
    }

    pub struct Writer {
        shared: Arc<(Mutex<Shared>, Condvar)>,
    }

    pub fn pipe() -> (Reader, Writer) {
        let shared = Arc::new((
            Mutex::new(Shared {
                buffer: Vec::new(),
                read_at: 0,
                done: false,
            }),
            Condvar::new(),
        ));
        (
            Reader {
                shared: Arc::clone(&shared),
            },
            Writer { shared },
        )
    }

    impl Read for Reader {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            if buf.is_empty() {
                return Ok(0);
            }
            let (lock, ready) = &*self.shared;
            let mut shared = lock.lock().expect("pipe buffer");
            loop {
                let available = shared.buffer.len().saturating_sub(shared.read_at);
                if available > 0 {
                    let count = buf.len().min(available);
                    let start = shared.read_at;
                    buf[..count].copy_from_slice(&shared.buffer[start..start + count]);
                    shared.read_at += count;
                    if shared.read_at > 64 * 1024 && shared.read_at == shared.buffer.len() {
                        shared.buffer.clear();
                        shared.read_at = 0;
                    } else if shared.read_at > 256 * 1024 {
                        let drop_to = shared.read_at;
                        shared.buffer.drain(..drop_to);
                        shared.read_at = 0;
                    }
                    return Ok(count);
                }
                if shared.done {
                    return Ok(0);
                }
                shared = ready.wait(shared).expect("pipe wait");
            }
        }
    }

    impl Write for Writer {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            let (lock, ready) = &*self.shared;
            lock.lock()
                .expect("pipe buffer")
                .buffer
                .extend_from_slice(buf);
            ready.notify_one();
            Ok(buf.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    impl Drop for Writer {
        fn drop(&mut self) {
            let (lock, ready) = &*self.shared;
            lock.lock().expect("pipe buffer").done = true;
            ready.notify_all();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn lifecycle_metadata_pagination_and_old_stream_cleanup() {
        let root = std::env::temp_dir().join(format!("cursor-platform-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        let mut selection = json!({"model":{"id":"first","params":[{"id":"fast","value":"true"}]}});
        merge(&mut selection, &json!({"model":{"id":"second"}}));
        assert!(selection["model"].get("params").is_none());
        let mut platform = LocalPlatform::new(&root, "test-key");
        platform.store = Store::new(root.join("catalog"));
        let first=platform.create_agent(&json!({"local":{"cwd":root},"model":{"id":"composer-2.5","params":[{"id":"fast","value":"true"}]}})).unwrap()["agentId"].as_str().unwrap().to_string();
        let second = platform.create_agent(&json!({})).unwrap()["agentId"]
            .as_str()
            .unwrap()
            .to_string();
        let page = platform
            .rpc("ListAgents", &json!({"options":{"limit":1}}))
            .unwrap();
        assert_eq!(page["items"].as_array().unwrap().len(), 1);
        assert!(page["nextCursor"].is_string());
        platform
            .rpc("ArchiveAgent", &json!({"agentId":first}))
            .unwrap();
        assert_eq!(
            platform.rpc("ListAgents", &json!({})).unwrap()["items"]
                .as_array()
                .unwrap()
                .len(),
            1
        );
        platform.close_agent(&first);
        platform.resume_agent(&first, &json!({})).unwrap();
        assert_eq!(
            platform.rpc("GetAgent", &json!({"agentId":first})).unwrap()["agent"]["model"]
                ["params"][0]["value"],
            "true"
        );
        let old = Arc::new(AtomicBool::new(false));
        let replacement = Arc::new(AtomicBool::new(false));
        platform.runs.lock().unwrap().insert(
            first.clone(),
            ActiveRun {
                id: "run-replacement".into(),
                cancel: Arc::clone(&replacement),
                handle: thread::spawn(|| {}),
            },
        );
        platform.finish_run(&first, &old);
        assert!(platform.runs.lock().unwrap().contains_key(&first));
        assert!(!replacement.load(Ordering::Relaxed));
        platform.finish_run(&first, &replacement);
        platform
            .rpc("DeleteAgent", &json!({"agentId":first}))
            .unwrap();
        platform
            .rpc("DeleteAgent", &json!({"agentId":second}))
            .unwrap();
        assert!(platform.rpc("ListAgents", &json!({})).unwrap()["items"]
            .as_array()
            .unwrap()
            .is_empty());
        drop(platform);
        std::fs::remove_dir_all(root).unwrap();
    }
}
