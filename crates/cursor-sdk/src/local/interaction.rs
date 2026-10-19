use super::proto::{first_string_field, parse_proto_fields};

#[derive(Debug, Clone)]
pub struct ToolCallEvent {
    pub call_id: String,
    pub name: String,
    pub path: Option<String>,
    pub status: String,
    pub args: Option<serde_json::Value>,
    pub result: Option<serde_json::Value>,
}

#[derive(Debug, Clone)]
pub struct StepEvent {
    pub step_id: u64,
    pub label: String,
    pub status: String,
}

#[derive(Debug, Clone)]
pub enum InteractionEvent {
    TextDelta(String),
    ThinkingDelta(String),
    TurnEnded,
    ToolStarted(ToolCallEvent),
    ToolCompleted(ToolCallEvent),
    StepStarted(StepEvent),
    StepCompleted(StepEvent),
    ShellStdout(String),
    Heartbeat,
}

const TOOL_FIELD_NAMES: &[(u32, &str)] = &[
    (1, "shell"),
    (3, "delete"),
    (4, "glob"),
    (5, "grep"),
    (8, "read"),
    (12, "edit"),
    (13, "ls"),
    (16, "sem_search"),
    (18, "web_search"),
    (19, "task"),
    (24, "fetch"),
    (37, "web_fetch"),
    (61, "read"),
    (62, "shell"),
    (63, "edit"),
    (64, "write"),
    (65, "grep"),
    (66, "glob"),
    (67, "ls"),
];

fn tool_name_from_call(bytes: &[u8]) -> (String, Option<String>) {
    for field in parse_proto_fields(bytes) {
        if field.wire_type != 2 {
            continue;
        }
        let Some(inner) = field.bytes_value.as_deref() else {
            continue;
        };
        for (num, name) in TOOL_FIELD_NAMES {
            if field.field_number == *num {
                let args = parse_proto_fields(inner)
                    .into_iter()
                    .find(|field| field.field_number == 1)
                    .and_then(|field| field.bytes_value);
                let path = if matches!(*name, "shell" | "task" | "sem_search" | "web_search") {
                    None
                } else {
                    args.as_deref().and_then(extract_path_from_tool_args)
                };
                return (name.to_string(), path);
            }
        }
    }
    ("tool".into(), None)
}

fn extract_path_from_tool_args(args: &[u8]) -> Option<String> {
    for key in [1, 2, 3, 4] {
        if let Some(value) = first_string_field(args, key) {
            if !value.chars().any(char::is_control)
                && (value.contains('/') || value.contains('.') || key == 1)
            {
                return Some(value);
            }
        }
    }
    None
}

fn parse_tool_call_update(bytes: &[u8], status: &str) -> Option<ToolCallEvent> {
    let call_id = first_string_field(bytes, 1).unwrap_or_else(|| "tool".into());
    let parsed = parse_proto_fields(bytes);
    let tool_bytes = parsed
        .iter()
        .find(|f| f.field_number == 2 && f.wire_type == 2)
        .and_then(|f| f.bytes_value.as_deref());
    let (name, path) = tool_bytes
        .map(tool_name_from_call)
        .unwrap_or_else(|| ("tool".into(), None));
    let details = tool_bytes
        .and_then(|bytes| super::wire::decode("ToolCall", bytes).ok())
        .and_then(|value| {
            value.as_object().and_then(|object| {
                object
                    .iter()
                    .find(|(key, _)| key.ends_with("ToolCall"))
                    .map(|(_, v)| v.clone())
            })
        });
    Some(ToolCallEvent {
        call_id,
        args: details.as_ref().and_then(|v| v.get("args")).cloned(),
        result: details.as_ref().and_then(|v| v.get("result")).cloned(),
        name,
        path,
        status: status.to_string(),
    })
}

pub fn parse_interaction_events(data: &[u8]) -> Vec<InteractionEvent> {
    let mut events = Vec::new();
    for field in parse_proto_fields(data) {
        match (field.field_number, field.wire_type) {
            (14, 0) | (14, 2) => events.push(InteractionEvent::TurnEnded),
            (13, 2) => events.push(InteractionEvent::Heartbeat),
            (2, 2) => {
                if let Some(bytes) = field.bytes_value {
                    if let Some(event) = parse_tool_call_update(&bytes, "running") {
                        events.push(InteractionEvent::ToolStarted(event));
                    }
                }
            }
            (3, 2) => {
                if let Some(bytes) = field.bytes_value {
                    if let Some(event) = parse_tool_call_update(&bytes, "completed") {
                        events.push(InteractionEvent::ToolCompleted(event));
                    }
                }
            }
            (1, 2) => {
                if let Some(bytes) = field.bytes_value {
                    if let Some(text) = first_string_field(&bytes, 1) {
                        if !text.is_empty() {
                            events.push(InteractionEvent::TextDelta(text));
                        }
                    }
                }
            }
            (4, 2) => {
                if let Some(bytes) = field.bytes_value {
                    if let Some(text) = first_string_field(&bytes, 1) {
                        if !text.is_empty() {
                            events.push(InteractionEvent::ThinkingDelta(text));
                        }
                    }
                }
            }
            (16, 2) => {
                let step_id = field
                    .bytes_value
                    .as_deref()
                    .and_then(|b| {
                        parse_proto_fields(b)
                            .iter()
                            .find(|f| f.field_number == 1)
                            .and_then(|f| f.varint_value)
                    })
                    .unwrap_or(0);
                events.push(InteractionEvent::StepStarted(StepEvent {
                    step_id,
                    label: "Working".into(),
                    status: "in_progress".into(),
                }));
            }
            (17, 2) => {
                let step_id = field
                    .bytes_value
                    .as_deref()
                    .and_then(|b| {
                        parse_proto_fields(b)
                            .iter()
                            .find(|f| f.field_number == 1)
                            .and_then(|f| f.varint_value)
                    })
                    .unwrap_or(0);
                events.push(InteractionEvent::StepCompleted(StepEvent {
                    step_id,
                    label: "Step done".into(),
                    status: "completed".into(),
                }));
            }
            (12, 2) => {
                if let Some(bytes) = field.bytes_value {
                    for stream in parse_proto_fields(&bytes) {
                        if matches!(stream.field_number, 1 | 2) {
                            if let Some(data) = stream.bytes_value {
                                if let Some(text) = first_string_field(&data, 1) {
                                    events.push(InteractionEvent::ShellStdout(text));
                                }
                            }
                        }
                    }
                }
            }
            _ => {}
        }
    }
    events
}
