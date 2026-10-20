use std::path::Path;
use std::sync::Arc;

use serde_json::Value;

use super::SetupProgress;
use crate::error::SdkError;
use crate::local::LocalPlatform;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum RuntimeBackend {
    #[default]
    Rust,
    Bridge,
}
impl RuntimeBackend {
    pub fn parse(value: &str) -> Result<Self, SdkError> {
        match value.trim() {
            "" | "rust" => Ok(Self::Rust),
            "bridge" => Ok(Self::Bridge),
            _ => Err(SdkError::Configuration(format!(
                "Unknown coding runtime: {value}"
            ))),
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Rust => "rust",
            Self::Bridge => "bridge",
        }
    }
}

/// Shared agent API backed by either the Rust runtime or Cursor's official bridge.
pub struct Client {
    platform: Option<Arc<LocalPlatform>>,
    bridge: Option<super::bridge::Bridge>,
}

impl Client {
    pub fn launch(
        workspace: &Path,
        api_key: &str,
        on_setup: Option<SetupProgress>,
    ) -> Result<Arc<Self>, SdkError> {
        Self::launch_with_backend(workspace, api_key, on_setup, RuntimeBackend::Rust)
    }

    pub fn launch_with_backend(
        workspace: &Path,
        api_key: &str,
        on_setup: Option<SetupProgress>,
        backend: RuntimeBackend,
    ) -> Result<Arc<Self>, SdkError> {
        if backend == RuntimeBackend::Bridge {
            return Ok(Arc::new(Self {
                platform: None,
                bridge: Some(super::bridge::Bridge::launch(
                    workspace,
                    api_key,
                    on_setup.as_ref(),
                )?),
            }));
        }
        if let Some(progress) = &on_setup {
            progress("starting", 0, None);
        }
        let platform = Arc::new(LocalPlatform::new(workspace, api_key));
        let _ = platform.ping();
        if let Some(progress) = &on_setup {
            progress("ready", 0, None);
        }
        Ok(Arc::new(Self {
            platform: Some(platform),
            bridge: None,
        }))
    }

    pub fn backend(&self) -> RuntimeBackend {
        if self.bridge.is_some() {
            RuntimeBackend::Bridge
        } else {
            RuntimeBackend::Rust
        }
    }

    pub fn post_json(&self, service: &str, method: &str, body: Value) -> Result<Value, SdkError> {
        if let Some(bridge) = &self.bridge {
            return bridge.post(service, method, body);
        }
        let platform = self.platform.as_ref().unwrap();
        match (service, method) {
            ("SdkBridgeControlService", "Ping") => Ok(platform.ping()),
            ("SdkBridgeControlService", "Shutdown") => Ok(Value::Null),
            ("SdkAgentService", "CreateAgent") => {
                let options = body.get("options").cloned().unwrap_or(body);
                platform.create_agent(&options)
            }
            ("SdkAgentService", "ResumeAgent") => {
                let agent_id = body
                    .get("agentId")
                    .and_then(Value::as_str)
                    .ok_or_else(|| SdkError::Agent("ResumeAgent requires agentId.".into()))?;
                let options = body.get("options").cloned().unwrap_or(Value::Null);
                platform.resume_agent(agent_id, &options)
            }
            ("SdkAgentService", "CloseAgent") => {
                if let Some(agent_id) = body.get("agentId").and_then(Value::as_str) {
                    platform.close_agent(agent_id);
                }
                Ok(Value::Null)
            }
            ("SdkAgentService", method) => platform.rpc(method, &body),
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
        if let Some(bridge) = &self.bridge {
            return bridge.stream(service, method, body);
        }
        let platform = self.platform.as_ref().unwrap();
        if service == "SdkAgentService" && method == "ObserveRun" {
            let id = body["runId"]
                .as_str()
                .ok_or_else(|| SdkError::Configuration("runId is required".into()))?;
            return platform.observe(id, body["afterOffset"].as_str());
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
        platform.send_stream(agent_id, &message, &options)
    }

    /// Open the Cursor session for an existing agent: access token, project
    /// context and the host connection. A following send only delivers the task.
    pub fn warm(&self, agent_id: &str) -> Result<(), SdkError> {
        if let Some(platform) = &self.platform {
            platform.warm(agent_id)
        } else {
            self.post_json("SdkBridgeControlService", "Ping", serde_json::json!({}))
                .map(|_| ())
        }
    }

    pub fn shutdown(&self) {
        if let Some(platform) = &self.platform {
            platform.kill_all();
        }
        if let Some(bridge) = &self.bridge {
            bridge.shutdown();
        }
    }

    pub fn kill_tree(&self) {
        if let Some(platform) = &self.platform {
            platform.kill_all();
        }
        if let Some(bridge) = &self.bridge {
            bridge.kill();
        }
    }

    /// Stop one local agent's in-flight send without tearing down the others.
    pub fn cancel_agent(&self, agent_id: &str) {
        if let Some(platform) = &self.platform {
            platform.cancel_agent(agent_id);
        }
        // The host uses CancelRun once a run ID arrives. Never close the agent
        // here: CloseAgent can detach a live run without actually cancelling it.
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        self.shutdown();
    }
}
