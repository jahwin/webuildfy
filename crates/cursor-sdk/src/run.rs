use crate::{
    connect::{read_frame, StreamFrame},
    error::SdkError,
    runtime::Client,
};
use serde_json::{json, Value};
use std::io::Read;
use std::sync::Arc;

#[derive(Clone)]
pub struct RunHandle {
    pub id: String,
    pub agent_id: String,
    client: Arc<Client>,
}
impl RunHandle {
    pub fn get(client: Arc<Client>, id: &str) -> Result<Self, SdkError> {
        let value = client.post_json("SdkAgentService", "GetRun", json!({"runId":id}))?;
        Ok(Self {
            id: id.into(),
            agent_id: value["run"]["agentId"].as_str().unwrap_or("").into(),
            client,
        })
    }
    pub fn supports(&self, operation: &str) -> bool {
        if operation == "steer" && self.client.backend() == crate::RuntimeBackend::Bridge {
            return false;
        }
        matches!(
            operation,
            "stream" | "wait" | "cancel" | "conversation" | "steer"
        )
    }
    pub fn unsupported_reason(&self, operation: &str) -> Option<&'static str> {
        if self.supports(operation) {
            None
        } else {
            Some("This run operation is unavailable with the selected runtime")
        }
    }
    pub fn snapshot(&self) -> Result<Value, SdkError> {
        self.call("GetRun")
    }
    pub fn wait(&self) -> Result<Value, SdkError> {
        self.call("WaitLiveRun")
    }
    /// Apply context to an active turn. Acknowledged delivery is distinct from
    /// rejection/turn completion, where the caller should submit a follow-up.
    pub fn steer(&self, text: &str) -> Result<Value, SdkError> {
        self.client.post_json(
            "SdkAgentService",
            "SteerRun",
            json!({"runId":self.id,"text":text}),
        )
    }
    pub fn cancel(&self) -> Result<(), SdkError> {
        self.call("CancelRun")?;
        Ok(())
    }
    pub fn conversation(&self) -> Result<Value, SdkError> {
        let v = self.call("GetRunConversation")?;
        Ok(serde_json::from_str(
            v["conversationJson"].as_str().unwrap_or("[]"),
        )?)
    }
    pub fn observe(&self, after_offset: Option<&str>) -> Result<RunStream, SdkError> {
        let reader = self.client.open_stream(
            "SdkAgentService",
            "ObserveRun",
            json!({"runId":self.id,"afterOffset":after_offset}),
        )?;
        Ok(RunStream {
            reader,
            handle: self.clone(),
            pending: None,
        })
    }
    fn call(&self, method: &str) -> Result<Value, SdkError> {
        self.client.post_json(
            "SdkAgentService",
            method,
            json!({"runId":self.id,"agentId":self.agent_id}),
        )
    }
}
pub struct RunStream {
    pub handle: RunHandle,
    pub(crate) reader: Box<dyn Read + Send>,
    pending: Option<StreamFrame>,
}
impl RunStream {
    pub(crate) fn start(
        client: Arc<Client>,
        agent: &str,
        mut reader: Box<dyn Read + Send>,
    ) -> Result<Self, SdkError> {
        let (frame, id) = loop {
            let frame = read_frame(&mut reader)?.ok_or_else(|| {
                SdkError::Transport("Run stream ended before initialization".into())
            })?;
            let value: Value = serde_json::from_slice(&frame.payload)?;
            if frame.end {
                return Err(SdkError::Transport(
                    value
                        .pointer("/error/message")
                        .and_then(Value::as_str)
                        .unwrap_or("Run stream ended before initialization")
                        .into(),
                ));
            }
            let id = value["runId"]
                .as_str()
                .or_else(|| {
                    value
                        .pointer("/sdkMessage/message/run_id")
                        .and_then(Value::as_str)
                })
                .or_else(|| {
                    value
                        .pointer("/sdkMessage/message/runId")
                        .and_then(Value::as_str)
                })
                .or_else(|| value.pointer("/result/runId").and_then(Value::as_str));
            if let Some(id) = id.filter(|id| !id.is_empty()) {
                let id = id.to_owned();
                break (frame, id);
            }
            // Empty envelopes are keepalives; unknown envelopes are compatible.
        };
        Ok(Self {
            reader,
            handle: RunHandle {
                id,
                agent_id: agent.into(),
                client,
            },
            pending: Some(frame),
        })
    }
    pub fn next_frame(&mut self) -> Result<Option<StreamFrame>, SdkError> {
        if let Some(frame) = self.pending.take() {
            return Ok(Some(frame));
        }
        Ok(read_frame(&mut self.reader)?)
    }
    pub fn wait(&self) -> Result<Value, SdkError> {
        self.handle.wait()
    }
    pub fn cancel(&self) -> Result<(), SdkError> {
        self.handle.cancel()
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RunResultStatus {
    Finished,
    Error,
    Cancelled,
}
