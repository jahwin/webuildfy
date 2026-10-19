//! Reflection codec for the checked-in protobuf descriptors from @cursor/sdk.
//! Public JSON follows protobuf JSON names; unknown fields and conflicting
//! oneofs are errors, so newly added server protocols cannot silently degrade.
use super::proto::{encode_varint, parse_proto_fields};
use crate::error::SdkError;
use base64::Engine;
use serde_json::{json, Map, Value};
use std::sync::OnceLock;

fn schemas() -> &'static Value {
    static SCHEMAS: OnceLock<Value> = OnceLock::new();
    SCHEMAS.get_or_init(|| {
        serde_json::from_str(include_str!("wire-schema.json")).expect("generated wire schema")
    })
}
fn fields(name: &str) -> Result<&'static Vec<Value>, SdkError> {
    let messages = schemas()["messages"].as_object().expect("schema messages");
    let schema = messages.get(name).or_else(|| {
        messages
            .iter()
            .find(|(key, _)| key.ends_with(&format!(".{name}")))
            .map(|(_, v)| v)
    });
    schema
        .and_then(Value::as_array)
        .ok_or_else(|| fail(&format!("Unknown protobuf type {name}")))
}
fn fail(message: &str) -> SdkError {
    SdkError::Configuration(message.to_string())
}
fn number(value: &Value) -> Result<u64, SdkError> {
    value
        .as_u64()
        .or_else(|| value.as_i64().map(|v| v as u64))
        .or_else(|| {
            value.as_str().and_then(|v| {
                v.parse::<u64>()
                    .ok()
                    .or_else(|| v.parse::<i64>().ok().map(|v| v as u64))
            })
        })
        .ok_or_else(|| fail("Expected protobuf integer"))
}
fn emit(no: u32, wire: u8, body: &[u8], out: &mut Vec<u8>) {
    out.extend(encode_varint((u64::from(no) << 3) | u64::from(wire)));
    if wire == 2 {
        out.extend(encode_varint(body.len() as u64));
    }
    out.extend(body);
}
pub fn encode(name: &str, value: &Value) -> Result<Vec<u8>, SdkError> {
    encode_depth(name, value, 0)
}
fn encode_depth(name: &str, value: &Value, depth: usize) -> Result<Vec<u8>, SdkError> {
    if depth > 96 {
        return Err(fail("Protobuf nesting is too deep"));
    }
    let object = value
        .as_object()
        .ok_or_else(|| fail("Expected protobuf JSON object"))?;
    let fields = fields(name)?;
    for key in object.keys() {
        if !fields.iter().any(|f| f["name"].as_str() == Some(key)) {
            return Err(fail(&format!("Unknown {name} field {key}")));
        }
    }
    let mut oneofs = std::collections::HashSet::new();
    let mut out = Vec::new();
    let mut ordered = fields.iter().collect::<Vec<_>>();
    ordered.sort_by_key(|field| field["no"].as_u64());
    for field in ordered {
        let Some(value) = object
            .get(field["name"].as_str().unwrap())
            .filter(|v| !v.is_null())
        else {
            continue;
        };
        if let Some(oneof) = field["oneof"].as_str() {
            if !oneofs.insert(oneof) {
                return Err(fail("Conflicting protobuf oneof fields"));
            }
        }
        let no = field["no"].as_u64().unwrap() as u32;
        if field["kind"] == "map" {
            for (key, value) in value
                .as_object()
                .ok_or_else(|| fail("Expected protobuf map"))?
            {
                let mut entry = Vec::new();
                let key_value = if field["key"] == 9 {
                    json!(key)
                } else if field["key"] == 8 {
                    json!(key == "true")
                } else {
                    json!(key.parse::<i64>().map_err(|_| fail("Invalid map key"))?)
                };
                encode_value(
                    1,
                    &json!({"kind":"scalar","scalar":field["key"],"optional":true}),
                    &key_value,
                    depth,
                    &mut entry,
                )?;
                encode_value(2, &field["value"], value, depth, &mut entry)?;
                emit(no, 2, &entry, &mut out);
            }
        } else if field["repeated"] == true {
            for item in value
                .as_array()
                .ok_or_else(|| fail("Expected protobuf array"))?
            {
                encode_value(no, field, item, depth, &mut out)?;
            }
        } else {
            encode_value(no, field, value, depth, &mut out)?;
        }
    }
    Ok(out)
}
fn encode_value(
    no: u32,
    field: &Value,
    value: &Value,
    depth: usize,
    out: &mut Vec<u8>,
) -> Result<(), SdkError> {
    if field["kind"] == "message" {
        emit(
            no,
            2,
            &encode_depth(field["type"].as_str().unwrap(), value, depth + 1)?,
            out,
        );
        return Ok(());
    }
    let scalar = field["scalar"].as_u64().unwrap_or(13);
    let presence =
        field.get("oneof").is_some() || field["optional"] == true || field["repeated"] == true;
    if field["kind"] == "enum" {
        let n = if let Some(name) = value.as_str() {
            field["values"]
                .get(name)
                .and_then(Value::as_u64)
                .ok_or_else(|| fail(&format!("Unknown enum value {name}")))?
        } else {
            number(value)?
        };
        if n != 0 || presence {
            emit(no, 0, &encode_varint(n), out);
        }
    } else if matches!(scalar, 9 | 12) {
        let text = value
            .as_str()
            .ok_or_else(|| fail("Expected protobuf string/base64"))?;
        let bytes = if scalar == 12 {
            base64::engine::general_purpose::STANDARD
                .decode(text)
                .map_err(|_| fail("Invalid base64 bytes"))?
        } else {
            text.as_bytes().to_vec()
        };
        if !bytes.is_empty() || presence {
            emit(no, 2, &bytes, out);
        }
    } else if matches!(scalar, 1 | 2) {
        let n = value
            .as_f64()
            .ok_or_else(|| fail("Expected protobuf float"))?;
        if !n.is_finite() {
            return Err(fail("Non-finite protobuf float"));
        }
        if n != 0.0 || presence {
            if scalar == 1 {
                emit(no, 1, &n.to_le_bytes(), out);
            } else {
                emit(no, 5, &(n as f32).to_le_bytes(), out);
            }
        }
    } else {
        let n = if scalar == 8 {
            u64::from(
                value
                    .as_bool()
                    .ok_or_else(|| fail("Expected protobuf bool"))?,
            )
        } else {
            number(value)?
        };
        if n != 0 || presence {
            match scalar {
                6 | 16 => emit(no, 1, &n.to_le_bytes(), out),
                7 | 15 => emit(no, 5, &(n as u32).to_le_bytes(), out),
                17 | 18 => {
                    let v = n as i64;
                    emit(no, 0, &encode_varint(((v << 1) ^ (v >> 63)) as u64), out);
                }
                _ => emit(no, 0, &encode_varint(n), out),
            }
        }
    }
    Ok(())
}
pub fn decode(name: &str, data: &[u8]) -> Result<Value, SdkError> {
    decode_depth(name, data, 0)
}
fn decode_depth(name: &str, data: &[u8], depth: usize) -> Result<Value, SdkError> {
    if depth > 96 {
        return Err(fail("Protobuf nesting is too deep"));
    }
    let schema = fields(name)?;
    let mut out = Map::new();
    for raw in parse_proto_fields(data) {
        let field = schema
            .iter()
            .find(|f| f["no"].as_u64() == Some(u64::from(raw.field_number)))
            .ok_or_else(|| fail(&format!("Unknown {name} field {}", raw.field_number)))?;
        let key = field["name"].as_str().unwrap();
        let bytes = raw.bytes_value.as_deref().unwrap_or_default();
        if field["kind"] == "map" {
            let mut entry = Map::new();
            for part in parse_proto_fields(bytes) {
                let descriptor = if part.field_number == 1 {
                    json!({"kind":"scalar","scalar":field["key"]})
                } else {
                    field["value"].clone()
                };
                entry.insert(
                    part.field_number.to_string(),
                    decode_value(
                        &descriptor,
                        part.varint_value,
                        part.bytes_value.as_deref().unwrap_or_default(),
                        depth,
                    )?,
                );
            }
            let map_key = entry
                .get("1")
                .map(|v| {
                    v.as_str()
                        .map(str::to_owned)
                        .unwrap_or_else(|| v.to_string())
                })
                .unwrap_or_default();
            out.entry(key)
                .or_insert_with(|| json!({}))
                .as_object_mut()
                .unwrap()
                .insert(map_key, entry.remove("2").unwrap_or(Value::Null));
        } else {
            let value = decode_value(field, raw.varint_value, bytes, depth)?;
            if field["repeated"] == true {
                out.entry(key)
                    .or_insert_with(|| json!([]))
                    .as_array_mut()
                    .unwrap()
                    .push(value);
            } else {
                out.insert(key.to_string(), value);
            }
        }
    }
    Ok(Value::Object(out))
}
fn decode_value(
    field: &Value,
    n: Option<u64>,
    bytes: &[u8],
    depth: usize,
) -> Result<Value, SdkError> {
    if field["kind"] == "message" {
        return decode_depth(field["type"].as_str().unwrap(), bytes, depth + 1);
    }
    let scalar = field["scalar"].as_u64().unwrap_or(13);
    if field["kind"] == "enum" {
        let n = n.unwrap_or(0);
        return Ok(field["values"]
            .as_object()
            .unwrap()
            .iter()
            .find(|(_, v)| v.as_u64() == Some(n))
            .map(|(k, _)| json!(k))
            .unwrap_or(json!(n)));
    }
    Ok(match scalar {
        9 => json!(String::from_utf8(bytes.to_vec()).map_err(|_| fail("Invalid protobuf UTF-8"))?),
        12 => json!(base64::engine::general_purpose::STANDARD.encode(bytes)),
        8 => json!(n.unwrap_or(0) != 0),
        1 | 6 | 16 => {
            let b: [u8; 8] = bytes.try_into().map_err(|_| fail("Invalid fixed64"))?;
            if scalar == 1 {
                json!(f64::from_le_bytes(b))
            } else if scalar == 16 {
                json!(i64::from_le_bytes(b))
            } else {
                json!(u64::from_le_bytes(b))
            }
        }
        2 | 7 | 15 => {
            let b: [u8; 4] = bytes.try_into().map_err(|_| fail("Invalid fixed32"))?;
            if scalar == 2 {
                json!(f32::from_le_bytes(b))
            } else if scalar == 15 {
                json!(i32::from_le_bytes(b))
            } else {
                json!(u32::from_le_bytes(b))
            }
        }
        3 | 5 => json!(n.unwrap_or(0) as i64),
        17 | 18 => {
            let n = n.unwrap_or(0);
            json!(((n >> 1) as i64) ^ (-((n & 1) as i64)))
        }
        _ => json!(n.unwrap_or(0)),
    })
}

pub fn tool_headers(options: &Value) -> Result<Vec<(&'static str, String)>, SdkError> {
    let tools = fields("ToolCall")?;
    let mut headers = Vec::new();
    for (key, header) in [
        ("tools", "x-cursor-agent-allowed-tools"),
        ("disallowedTools", "x-cursor-agent-exclude-tools"),
    ] {
        let Some(names) = options.get(key).filter(|v| !v.is_null()) else {
            continue;
        };
        let names = names
            .as_array()
            .ok_or_else(|| fail("Tool filters must be arrays"))?;
        let mut expanded = Vec::new();
        for name in names {
            let name = name
                .as_str()
                .ok_or_else(|| fail("Tool names must be strings"))?;
            let field = tools
                .iter()
                .find(|f| {
                    f["oneof"] == "tool"
                        && (f["name"].as_str() == Some(name)
                            || f["protoName"].as_str() == Some(name)
                            || f["name"]
                                .as_str()
                                .is_some_and(|n| n.strip_suffix("ToolCall") == Some(name)))
                })
                .ok_or_else(|| fail(&format!("Unknown tool {name}")))?;
            let mut group = vec![field["protoName"].as_str().unwrap()];
            if name == "shell" {
                group.push("write_shell_stdin_tool_call");
            }
            if name == "mcp" {
                group.extend([
                    "get_mcp_tools_tool_call",
                    "list_mcp_resources_tool_call",
                    "read_mcp_resource_tool_call",
                    "mcp_auth_tool_call",
                ]);
            }
            for item in group {
                if !expanded.contains(&item) {
                    expanded.push(item);
                }
            }
        }
        headers.push((header, expanded.join(",")));
    }
    Ok(headers)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn model_images_and_questions_match_the_upstream_encoder() {
        let fixtures: Value =
            serde_json::from_str(include_str!("../../tests/fixtures/wire.json")).unwrap();
        for (name, kind, value) in [
            (
                "steering",
                "AgentClientMessage",
                json!({"conversationAction":{"injectContextAction":{"injectionId":"inject-1","expectedRunId":"run-1","userContext":{"userMessage":{"text":"Change direction","messageId":"message-1"}}}}}),
            ),
            (
                "mediaMessage",
                "UserMessage",
                json!({"text":"Review","messageId":"media-test","selectedContext":{"selectedDocuments":[{"data":"JVBERi0xLjc=","mimeType":"application/pdf","uuid":"doc-1","filename":"spec.pdf"}],"selectedVideos":[{"data":"AAAAAGZ0eXA=","mimeType":"video/mp4","uuid":"vid-1","filename":"demo.mp4","fps":1}]}}),
            ),
            (
                "steeringDelivered",
                "InteractionUpdate",
                json!({"contextInjectionState":{"injectionId":"inject-1","state":{"delivered":{"step":2,"deliveryBatchId":"batch-1","deliveredAtMs":"123"}}}}),
            ),
            (
                "requestedModel",
                "RequestedModel",
                json!({"modelId":"composer-2.5","parameters":[{"id":"fast","value":"true"}]}),
            ),
            (
                "imageMessage",
                "UserMessage",
                json!({"text":"Describe","messageId":"image-test","mode":1,"selectedContext":{"selectedImages":[{"data":"aGVsbG8=","uuid":"image-1","mimeType":"image/png"}]}}),
            ),
            (
                "questionResponse",
                "InteractionResponse",
                json!({"id":4,"askQuestionInteractionResponse":{"result":{"success":{"answers":[{"questionId":"q","selectedOptionIds":["a"],"freeformText":"yes"}]}}}}),
            ),
        ] {
            let encoded = encode(kind, &value).unwrap();
            assert_eq!(
                hex::encode(&encoded),
                fixtures[name].as_str().unwrap(),
                "{name}"
            );
            let decoded = decode(kind, &encoded).unwrap();
            assert_eq!(encode(kind, &decoded).unwrap(), encoded);
        }
        assert!(encode("InteractionResponse", &json!({"unknown":{}})).is_err());
        assert!(encode(
            "InteractionResponse",
            &json!({"webSearchRequestResponse":{},"webFetchRequestResponse":{}})
        )
        .is_err());
    }
}
