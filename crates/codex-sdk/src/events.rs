use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::Error;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApprovalRequest {
    /// JSON-RPC request IDs may be strings or numbers. Preserve the wire value.
    pub id: Value,
    pub method: String,
    pub params: Value,
}

#[derive(Debug, Clone)]
pub enum Event {
    Started {
        turn_id: String,
    },
    Thinking {
        item_id: String,
        text: String,
    },
    AssistantDelta {
        item_id: String,
        text: String,
    },
    AssistantMessage {
        item_id: String,
        text: String,
    },
    ToolStarted {
        item_id: String,
        title: String,
    },
    ToolCompleted {
        item_id: String,
        title: String,
        item: Value,
    },
    ToolFailed {
        item_id: String,
        title: String,
        item: Value,
    },
    ApprovalRequested(ApprovalRequest),
    ApprovalResolved {
        request_id: Value,
    },
    Usage {
        input_tokens: i64,
        context_window: Option<i64>,
    },
    Completed,
    Failed(Error),
    Cancelled,
}

impl Event {
    pub(crate) fn notification(method: &str, p: &Value) -> Option<Self> {
        let item_id = p["itemId"].as_str().unwrap_or_default().to_string();
        match method {
            "turn/started" => Some(Self::Started {
                turn_id: p["turn"]["id"].as_str()?.into(),
            }),
            "item/agentMessage/delta" => Some(Self::AssistantDelta {
                item_id,
                text: p["delta"].as_str()?.into(),
            }),
            "item/reasoning/summaryTextDelta" | "item/reasoning/textDelta" => {
                Some(Self::Thinking {
                    item_id,
                    text: p["delta"].as_str()?.into(),
                })
            }
            "item/started" | "item/completed" => {
                let item = &p["item"];
                let id = item["id"].as_str()?.to_string();
                let kind = item["type"].as_str()?;
                let completed = method == "item/completed";
                if kind == "agentMessage" {
                    return completed.then(|| Self::AssistantMessage {
                        item_id: id,
                        text: item["text"].as_str().unwrap_or_default().into(),
                    });
                }
                let title = match kind {
                    "commandExecution" => {
                        item["command"].as_str().unwrap_or("Running command").into()
                    }
                    "fileChange" => {
                        let paths: Vec<&str> = item["changes"]
                            .as_array()
                            .into_iter()
                            .flatten()
                            .filter_map(|v| v["path"].as_str())
                            .collect();
                        format!("Editing {}", paths.join(", "))
                    }
                    "mcpToolCall" | "dynamicToolCall" => {
                        item["tool"].as_str().unwrap_or("Running tool").into()
                    }
                    "webSearch" => "Searching the web".into(),
                    "imageView" => "Viewing image".into(),
                    _ => return None,
                };
                let failed = matches!(item["status"].as_str(), Some("failed" | "declined"))
                    || item["exitCode"].as_i64().is_some_and(|n| n != 0)
                    || item.get("error").is_some_and(|v| !v.is_null());
                Some(if !completed {
                    Self::ToolStarted { item_id: id, title }
                } else if failed {
                    Self::ToolFailed { item_id: id, title, item: item.clone() }
                } else {
                    Self::ToolCompleted { item_id: id, title, item: item.clone() }
                })
            }
            "thread/tokenUsage/updated" => Some(Self::Usage {
                input_tokens: p
                    .pointer("/tokenUsage/last/inputTokens")
                    .and_then(Value::as_i64)
                    .unwrap_or(0),
                context_window: p
                    .pointer("/tokenUsage/modelContextWindow")
                    .and_then(Value::as_i64),
            }),
            "serverRequest/resolved" => Some(Self::ApprovalResolved {
                request_id: p["requestId"].clone(),
            }),
            "turn/completed" => Some(match p["turn"]["status"].as_str() {
                Some("completed") => Self::Completed,
                Some("interrupted") => Self::Cancelled,
                _ => Self::Failed(Error::execution(
                    p.pointer("/turn/error/message")
                        .and_then(Value::as_str)
                        .unwrap_or("Turn did not complete"),
                    p.pointer("/turn/error/codexErrorInfo"),
                )),
            }),
            // Errors can precede retries or terminal completion. Wait for turn/completed
            // before releasing the session so a new prompt cannot overlap a failing turn.
            _ => None,
        }
    }
}
