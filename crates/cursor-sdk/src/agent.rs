use std::path::Path;
use std::sync::Arc;

use serde_json::{json, Value};

use crate::error::SdkError;
use crate::options::{AgentOptions, SendOptions};
use crate::runtime::Client;

pub struct AgentHandle {
    client: Arc<Client>,
    pub agent_id: String,
}

impl AgentHandle {
    pub fn create(client: Arc<Client>, options: &AgentOptions) -> Result<Self, SdkError> {
        let response = client.post_json(
            "SdkAgentService",
            "CreateAgent",
            json!({ "options": options }),
        )?;
        let agent_id = response
            .get("agentId")
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
            .ok_or_else(|| SdkError::Agent("CreateAgent did not return agentId.".into()))?
            .to_string();
        Ok(Self { client, agent_id })
    }

    pub fn resume(
        client: Arc<Client>,
        agent_id: &str,
        options: &AgentOptions,
    ) -> Result<Self, SdkError> {
        let response = client.post_json(
            "SdkAgentService",
            "ResumeAgent",
            json!({ "agentId": agent_id, "options": options }),
        )?;
        let agent_id = response
            .get("agentId")
            .and_then(Value::as_str)
            .unwrap_or(agent_id)
            .to_string();
        Ok(Self { client, agent_id })
    }

    pub fn send(
        &self,
        text: &str,
        options: Option<&SendOptions>,
    ) -> Result<crate::run::RunStream, SdkError> {
        self.send_message(
            &crate::options::UserMessage {
                text: text.into(),
                images: Vec::new(),
                ..Default::default()
            },
            options,
        )
    }

    pub fn send_message(
        &self,
        message: &crate::options::UserMessage,
        options: Option<&SendOptions>,
    ) -> Result<crate::run::RunStream, SdkError> {
        let reader = self.client.open_stream(
            "SdkAgentService",
            "Send",
            json!({"agentId":self.agent_id,"message":message,"options":options}),
        )?;
        crate::run::RunStream::start(Arc::clone(&self.client), &self.agent_id, reader)
    }
    pub fn reload(&self) -> Result<(), SdkError> {
        self.operation("ReloadAgent", json!({}))?;
        Ok(())
    }
    pub fn info(&self) -> Result<Value, SdkError> {
        self.operation("GetAgent", json!({}))
    }
    pub fn list_runs(&self, options: Value) -> Result<Value, SdkError> {
        self.operation("ListRuns", json!({"options":options}))
    }
    pub fn messages(&self, options: Value) -> Result<Value, SdkError> {
        self.operation("ListAgentMessages", json!({"options":options}))
    }
    pub fn archive(&self) -> Result<(), SdkError> {
        self.operation("ArchiveAgent", json!({}))?;
        Ok(())
    }
    pub fn unarchive(&self) -> Result<(), SdkError> {
        self.operation("UnarchiveAgent", json!({}))?;
        Ok(())
    }
    pub fn delete(&self) -> Result<(), SdkError> {
        self.operation("DeleteAgent", json!({}))?;
        Ok(())
    }
    pub fn usage(&self, run_id: Option<&str>) -> Result<Value, SdkError> {
        self.operation("GetUsage", json!({"runId":run_id}))
    }
    pub fn token_usage(&self, run_id: Option<&str>) -> Result<Value, SdkError> {
        self.operation("GetTokenUsage", json!({"runId":run_id}))
    }
    pub fn list_artifacts(&self) -> Result<Value, SdkError> {
        self.operation("ListArtifacts", json!({}))
    }
    pub fn list_interactions(&self, run_id: Option<&str>) -> Result<Value, SdkError> {
        self.operation("ListInteractions", json!({"runId":run_id}))
    }
    pub fn respond(&self, request_id: &str, response: Value) -> Result<(), SdkError> {
        self.operation(
            "RespondInteraction",
            json!({"requestId":request_id,"response":response}),
        )?;
        Ok(())
    }
    pub fn spawn_shell(&self, command: &str, cwd: Option<&str>) -> Result<Value, SdkError> {
        self.operation("SpawnShellSession", json!({"command":command,"cwd":cwd}))
    }
    pub fn shell_sessions(&self) -> Result<Value, SdkError> {
        self.operation("ListShellSessions", json!({}))
    }
    pub fn shell_output(&self, id: u32) -> Result<Value, SdkError> {
        self.operation("ReadShellSession", json!({"shellId":id}))
    }
    pub fn write_stdin(&self, id: u32, chars: &str) -> Result<Value, SdkError> {
        self.operation("WriteShellStdin", json!({"shellId":id,"chars":chars}))
    }
    pub fn terminate_shell(&self, id: u32) -> Result<(), SdkError> {
        self.operation("TerminateShellSession", json!({"shellId":id}))?;
        Ok(())
    }
    fn operation(&self, method: &str, mut body: Value) -> Result<Value, SdkError> {
        body["agentId"] = json!(self.agent_id);
        self.client.post_json("SdkAgentService", method, body)
    }

    pub fn close(&self) -> Result<(), SdkError> {
        let _ = self.client.post_json(
            "SdkAgentService",
            "CloseAgent",
            json!({ "agentId": self.agent_id }),
        )?;
        Ok(())
    }
}

pub struct Agent;

impl Agent {
    pub fn list(client: &Client, options: Value) -> Result<Value, SdkError> {
        client.post_json("SdkAgentService", "ListAgents", json!({"options":options}))
    }
    pub fn get(client: &Client, id: &str) -> Result<Value, SdkError> {
        client.post_json("SdkAgentService", "GetAgent", json!({"agentId":id}))
    }
    pub fn get_run(client: Arc<Client>, id: &str) -> Result<crate::run::RunHandle, SdkError> {
        crate::run::RunHandle::get(client, id)
    }
    pub fn search_conversations(
        client: &Client,
        query: &str,
        limit: usize,
    ) -> Result<Value, SdkError> {
        client.post_json(
            "SdkAgentService",
            "SearchConversations",
            json!({"query":query,"limit":limit}),
        )
    }
    pub fn launch_client(workspace: &Path, api_key: &str) -> Result<Arc<Client>, SdkError> {
        Client::launch(workspace, api_key, None)
    }
}
