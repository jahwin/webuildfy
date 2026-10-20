use std::path::Path;
use std::sync::Arc;

use serde_json::Value;

use super::SetupProgress;
use crate::error::SdkError;
use crate::local::LocalPlatform;

/// In-process Cursor SDK session (pure Rust local agent runtime).
pub struct Client {
    platform: Arc<LocalPlatform>,
}

impl Client {
    pub fn launch(
        workspace: &Path,
        api_key: &str,
        on_setup: Option<SetupProgress>,
    ) -> Result<Arc<Self>, SdkError> {
        if let Some(progress) = &on_setup {
            progress("starting", 0, None);
        }
        let platform = Arc::new(LocalPlatform::new(workspace, api_key));
        let _ = platform.ping();
        if let Some(progress) = &on_setup {
            progress("ready", 0, None);
        }
        Ok(Arc::new(Self { platform }))
    }

    pub fn post_json(&self, service: &str, method: &str, body: Value) -> Result<Value, SdkError> {
        match (service, method) {
            ("SdkBridgeControlService", "Ping") => Ok(self.platform.ping()),
            ("SdkBridgeControlService", "Shutdown") => Ok(Value::Null),
            ("SdkAgentService", "CreateAgent") => {
                let options = body.get("options").cloned().unwrap_or(body);
                self.platform.create_agent(&options)
            }
            ("SdkAgentService", "ResumeAgent") => {
                let agent_id = body
                    .get("agentId")
                    .and_then(Value::as_str)
                    .ok_or_else(|| SdkError::Agent("ResumeAgent requires agentId.".into()))?;
                let options = body.get("options").cloned().unwrap_or(Value::Null);
                self.platform.resume_agent(agent_id, &options)
            }
            ("SdkAgentService", "CloseAgent") => {
                if let Some(agent_id) = body.get("agentId").and_then(Value::as_str) {
                    self.platform.close_agent(agent_id);
                }
                Ok(Value::Null)
            }
            ("SdkAgentService", method) => self.platform.rpc(method, &body),
            _ => Err(SdkError::Configuration(format!(
                "Unsupported RPC {service}/{method}"
            ))),
        }
    }

    pub fn open_stream(
        &self,
        service: &str,
        method: &str,
        body: Value,
    ) -> Result<Box<dyn std::io::Read + Send>, SdkError> {
        if service == "SdkAgentService" && method == "ObserveRun" {
            let id = body["runId"]
                .as_str()
                .ok_or_else(|| SdkError::Configuration("runId is required".into()))?;
            return self.platform.observe(id, body["afterOffset"].as_str());
        }
        if service != "SdkAgentService" || method != "Send" {
            return Err(SdkError::Configuration(format!(
                "Unsupported stream {service}/{method}"
            )));
        }
        let agent_id = body
            .get("agentId")
            .and_then(Value::as_str)
            .ok_or_else(|| SdkError::Agent("Send requires agentId.".into()))?;
        let message = body
            .get("message")
            .cloned()
            .unwrap_or_else(|| Value::Object(Default::default()));
        let options = body
            .get("options")
            .cloned()
            .unwrap_or_else(|| Value::Object(Default::default()));
        self.platform.send_stream(agent_id, &message, &options)
    }

    /// Open the Cursor session for an existing agent: access token, project
    /// context and the host connection. A following send only delivers the task.
    pub fn warm(&self, agent_id: &str) -> Result<(), SdkError> {
        self.platform.warm(agent_id)
    }

    pub fn shutdown(&self) {
        self.platform.kill_all();
    }

    pub fn kill_tree(&self) {
        self.platform.kill_all();
    }

    /// Stop one local agent's in-flight send without tearing down the others.
    pub fn cancel_agent(&self, agent_id: &str) {
        self.platform.cancel_agent(agent_id);
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        self.shutdown();
    }
}
