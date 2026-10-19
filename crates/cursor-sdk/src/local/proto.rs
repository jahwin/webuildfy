#[derive(Debug, Clone)]
pub struct ProtoField {
    pub field_number: u32,
    pub wire_type: u32,
    pub bytes_value: Option<Vec<u8>>,
    pub varint_value: Option<u64>,
}

pub fn encode_varint(mut value: u64) -> Vec<u8> {
    let mut buf = Vec::with_capacity(10);
    loop {
        let mut byte = (value & 0x7f) as u8;
        value >>= 7;
        if value != 0 {
            byte |= 0x80;
        }
        buf.push(byte);
        if value == 0 {
            break;
        }
    }
    buf
}

pub fn decode_varint(data: &[u8], offset: usize) -> (u64, usize) {
    let mut value: u64 = 0;
    let mut shift: u32 = 0;
    let mut n = 0;
    while offset + n < data.len() {
        let byte = data[offset + n];
        value |= ((byte & 0x7f) as u64) << shift;
        n += 1;
        if byte & 0x80 == 0 {
            break;
        }
        shift += 7;
        if shift >= 64 {
            break;
        }
    }
    (value, n)
}

pub fn parse_proto_fields(data: &[u8]) -> Vec<ProtoField> {
    let mut fields = Vec::new();
    let mut offset = 0;
    while offset < data.len() {
        let (tag, tag_len) = decode_varint(data, offset);
        if tag_len == 0 {
            break;
        }
        offset += tag_len;
        let field_number = (tag >> 3) as u32;
        let wire_type = (tag & 0x7) as u32;
        if field_number == 0 {
            break;
        }
        match wire_type {
            0 => {
                let (val, vl) = decode_varint(data, offset);
                offset += vl;
                fields.push(ProtoField {
                    field_number,
                    wire_type,
                    bytes_value: None,
                    varint_value: Some(val),
                });
            }
            2 => {
                let (length, ll) = decode_varint(data, offset);
                offset += ll;
                let Some(end) = usize::try_from(length)
                    .ok()
                    .and_then(|length| offset.checked_add(length))
                else {
                    break;
                };
                if ll == 0 || end > data.len() {
                    break;
                }
                fields.push(ProtoField {
                    field_number,
                    wire_type,
                    bytes_value: Some(data[offset..end].to_vec()),
                    varint_value: None,
                });
                offset = end;
            }
            1 | 5 => {
                let size = if wire_type == 1 { 8 } else { 4 };
                if offset + size > data.len() {
                    break;
                }
                fields.push(ProtoField {
                    field_number,
                    wire_type,
                    bytes_value: Some(data[offset..offset + size].to_vec()),
                    varint_value: None,
                });
                offset += size;
            }
            _ => break,
        }
    }
    fields
}

fn encode_tag(field_number: u32, wire_type: u32) -> Vec<u8> {
    encode_varint((u64::from(field_number) << 3) | u64::from(wire_type))
}

pub fn encode_string_field(field_number: u32, value: &str) -> Vec<u8> {
    if value.is_empty() {
        return Vec::new();
    }
    let tag = encode_tag(field_number, 2);
    let data = value.as_bytes();
    let length = encode_varint(data.len() as u64);
    let mut out = Vec::with_capacity(tag.len() + length.len() + data.len());
    out.extend_from_slice(&tag);
    out.extend_from_slice(&length);
    out.extend_from_slice(data);
    out
}

pub fn encode_uint32_field(field_number: u32, value: u32) -> Vec<u8> {
    if value == 0 {
        return Vec::new();
    }
    encode_uint32_field_always(field_number, value)
}

/// Emit a correlation id explicitly, including zero (valid in proto3).
pub fn encode_uint32_field_always(field_number: u32, value: u32) -> Vec<u8> {
    let tag = encode_tag(field_number, 0);
    let encoded = encode_varint(value as u64);
    let mut out = Vec::with_capacity(tag.len() + encoded.len());
    out.extend_from_slice(&tag);
    out.extend_from_slice(&encoded);
    out
}

pub fn encode_int64_field(field_number: u32, value: u64) -> Vec<u8> {
    if value == 0 {
        return Vec::new();
    }
    let tag = encode_tag(field_number, 0);
    let encoded = encode_varint(value);
    let mut out = Vec::with_capacity(tag.len() + encoded.len());
    out.extend_from_slice(&tag);
    out.extend_from_slice(&encoded);
    out
}

pub fn encode_message_field(field_number: u32, data: &[u8]) -> Vec<u8> {
    let tag = encode_tag(field_number, 2);
    let length = encode_varint(data.len() as u64);
    let mut out = Vec::with_capacity(tag.len() + length.len() + data.len());
    out.extend_from_slice(&tag);
    out.extend_from_slice(&length);
    out.extend_from_slice(data);
    out
}

pub fn concat_fields(parts: &[Vec<u8>]) -> Vec<u8> {
    let total: usize = parts.iter().map(|p| p.len()).sum();
    let mut out = Vec::with_capacity(total);
    for part in parts {
        out.extend_from_slice(part);
    }
    out
}

pub fn grpc_web_envelope(data: &[u8], flags: u8) -> Vec<u8> {
    let len = data.len() as u32;
    let mut out = Vec::with_capacity(5 + data.len());
    out.push(flags);
    out.extend_from_slice(&len.to_be_bytes());
    out.extend_from_slice(data);
    out
}

pub struct GrpcFrame {
    pub flags: u8,
    pub data: Vec<u8>,
}

pub fn parse_grpc_frames(buffer: &[u8]) -> (Vec<GrpcFrame>, usize) {
    let mut frames = Vec::new();
    let mut offset = 0;
    while offset + 5 <= buffer.len() {
        let flags = buffer[offset];
        let length = u32::from_be_bytes([
            buffer[offset + 1],
            buffer[offset + 2],
            buffer[offset + 3],
            buffer[offset + 4],
        ]) as usize;
        let end = offset + 5 + length;
        if end > buffer.len() {
            break;
        }
        frames.push(GrpcFrame {
            flags,
            data: buffer[offset + 5..end].to_vec(),
        });
        offset = end;
    }
    (frames, offset)
}

pub fn hex_encode(data: &[u8]) -> String {
    hex::encode(data)
}

pub fn encode_request_context_env(workspace_path: &str) -> Vec<u8> {
    let tz = std::env::var("TZ").unwrap_or_else(|_| "UTC".to_string());
    let os_info = format!("{} {}", std::env::consts::OS, std::env::consts::ARCH);
    let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".to_string());
    concat_fields(&[
        encode_string_field(1, &os_info),
        encode_string_field(2, workspace_path),
        encode_string_field(3, &shell),
        encode_string_field(10, &tz),
        encode_string_field(11, workspace_path),
    ])
}

pub fn encode_request_context(workspace_path: &str) -> Vec<u8> {
    let env = encode_request_context_env(workspace_path);
    encode_message_field(4, &env)
}

pub fn encode_user_message_action(user_message: &[u8], request_context: &[u8]) -> Vec<u8> {
    concat_fields(&[
        encode_message_field(1, user_message),
        encode_message_field(2, request_context),
    ])
}

pub fn encode_conversation_action(user_message_action: &[u8]) -> Vec<u8> {
    encode_message_field(1, user_message_action)
}

pub fn encode_model_details(model: &str) -> Vec<u8> {
    encode_string_field(1, model)
}

pub fn encode_agent_run_request(
    action: &[u8],
    model_details: &[u8],
    conversation_id: &str,
) -> Vec<u8> {
    concat_fields(&[
        encode_message_field(1, &[]),
        encode_message_field(2, action),
        encode_message_field(3, model_details),
        encode_string_field(5, conversation_id),
    ])
}

pub fn encode_agent_client_message(run_request: &[u8]) -> Vec<u8> {
    encode_message_field(1, run_request)
}

pub fn encode_bidi_request_id(request_id: &str) -> Vec<u8> {
    encode_string_field(1, request_id)
}

pub fn encode_bidi_append_request(hex_data: &str, request_id: &str, append_seqno: u64) -> Vec<u8> {
    let request_id_msg = encode_bidi_request_id(request_id);
    concat_fields(&[
        encode_string_field(1, hex_data),
        encode_message_field(2, &request_id_msg),
        encode_int64_field(3, append_seqno),
    ])
}

pub fn encode_exec_client(id: u32, result_field: u32, result_body: &[u8]) -> Vec<u8> {
    concat_fields(&[
        encode_uint32_field_always(1, id),
        encode_message_field(result_field, result_body),
    ])
}

pub fn encode_exec_client_shell_result(
    id: u32,
    command: &str,
    cwd: &str,
    stdout: &str,
    stderr: &str,
    exit_code: i32,
) -> Vec<u8> {
    let success = concat_fields(&[
        encode_string_field(1, command),
        encode_string_field(2, cwd),
        encode_int64_field(3, exit_code as i64 as u64),
        encode_string_field(5, stdout),
        encode_string_field(6, stderr),
    ]);
    encode_exec_client(id, 2, &encode_message_field(1, &success))
}

pub fn encode_exec_client_read_result(id: u32, path: &str, content: &str) -> Vec<u8> {
    let success = concat_fields(&[
        encode_string_field(1, path),
        encode_string_field(2, content),
        encode_uint32_field(3, content.lines().count() as u32),
        encode_int64_field(4, content.len() as u64),
    ]);
    let read_result = encode_message_field(1, &success);
    encode_exec_client(id, 7, &read_result)
}

pub fn encode_exec_client_read_error(id: u32, message: &str) -> Vec<u8> {
    let error = encode_string_field(2, message);
    let read_result = encode_message_field(2, &error);
    encode_exec_client(id, 7, &read_result)
}

pub fn encode_exec_client_write_result(id: u32, path: &str, content: &str) -> Vec<u8> {
    let success = concat_fields(&[
        encode_string_field(1, path),
        encode_uint32_field(2, content.lines().count() as u32),
        encode_uint32_field(3, content.len() as u32),
        encode_string_field(4, content),
    ]);
    let write_result = encode_message_field(1, &success);
    encode_exec_client(id, 3, &write_result)
}

pub fn encode_exec_client_write_error(id: u32, message: &str) -> Vec<u8> {
    let err = encode_string_field(2, message);
    let write_result = encode_message_field(5, &err);
    encode_exec_client(id, 3, &write_result)
}

pub fn encode_exec_client_delete_result(id: u32, path: &str, prev: &str, size: u64) -> Vec<u8> {
    let success = concat_fields(&[
        encode_string_field(1, path),
        encode_string_field(2, path),
        encode_int64_field(3, size),
        encode_string_field(4, prev),
    ]);
    let delete_result = encode_message_field(1, &success);
    encode_exec_client(id, 4, &delete_result)
}

pub fn encode_exec_client_delete_error(id: u32, message: &str) -> Vec<u8> {
    let err = encode_string_field(2, message);
    let delete_result = encode_message_field(7, &err);
    encode_exec_client(id, 4, &delete_result)
}

pub fn encode_exec_client_grep_result(id: u32, pattern: &str, path: &str, output: &str) -> Vec<u8> {
    let mut by_file = std::collections::BTreeMap::<&str, Vec<Vec<u8>>>::new();
    for line in output.lines() {
        let mut parts = line.splitn(3, ':');
        if let (Some(file), Some(number), Some(content)) =
            (parts.next(), parts.next(), parts.next())
        {
            if let Ok(number) = number.parse::<u32>() {
                by_file.entry(file).or_default().push(concat_fields(&[
                    encode_uint32_field(1, number),
                    encode_string_field(2, content),
                ]));
            }
        }
    }
    let mut content_result = Vec::new();
    for (file, matches) in by_file {
        let mut file_match = encode_string_field(1, file);
        for line_match in matches {
            file_match.extend(encode_message_field(2, &line_match));
        }
        content_result.extend(encode_message_field(1, &file_match));
    }
    let union = encode_message_field(3, &content_result);
    let entry = concat_fields(&[
        encode_string_field(1, path),
        encode_message_field(2, &union),
    ]);
    let success = concat_fields(&[
        encode_string_field(1, pattern),
        encode_string_field(2, path),
        encode_string_field(3, "content"),
        encode_message_field(4, &entry),
    ]);
    let grep_result = encode_message_field(1, &success);
    encode_exec_client(id, 5, &grep_result)
}

pub fn encode_exec_client_grep_error(id: u32, message: &str) -> Vec<u8> {
    let err = encode_string_field(1, message);
    let grep_result = encode_message_field(2, &err);
    encode_exec_client(id, 5, &grep_result)
}

pub fn encode_exec_client_ls_result(id: u32, abs_path: &str, files: &[String]) -> Vec<u8> {
    let mut tree = encode_string_field(1, abs_path);
    for file in files {
        tree.extend(encode_message_field(3, &encode_string_field(1, file)));
    }
    tree.extend(encode_uint32_field(4, 1));
    let success = encode_message_field(1, &tree);
    let ls_result = encode_message_field(1, &success);
    encode_exec_client(id, 8, &ls_result)
}

pub fn encode_exec_client_fetch_result(
    id: u32,
    url: &str,
    content: &str,
    status: u32,
    content_type: &str,
) -> Vec<u8> {
    let success = concat_fields(&[
        encode_string_field(1, url),
        encode_string_field(2, content),
        encode_uint32_field(3, status),
        encode_string_field(4, content_type),
    ]);
    let fetch_result = encode_message_field(1, &success);
    encode_exec_client(id, 20, &fetch_result)
}

pub fn encode_exec_client_fetch_error(id: u32, url: &str, message: &str) -> Vec<u8> {
    let err = concat_fields(&[encode_string_field(1, url), encode_string_field(2, message)]);
    let fetch_result = encode_message_field(2, &err);
    encode_exec_client(id, 20, &fetch_result)
}

pub fn encode_exec_client_pi_edit_result(id: u32, output: &str) -> Vec<u8> {
    let success = concat_fields(&[
        encode_string_field(1, output),
        encode_string_field(2, output),
    ]);
    let tool_result = encode_message_field(1, &success);
    encode_exec_client(id, 48, &tool_result)
}

pub fn encode_exec_client_pi_edit_error(id: u32, message: &str) -> Vec<u8> {
    let err = encode_string_field(1, message);
    let tool_result = encode_message_field(2, &err);
    encode_exec_client(id, 48, &tool_result)
}

pub fn encode_exec_client_subagent_result(id: u32, agent_id: &str, message: &str) -> Vec<u8> {
    let success = concat_fields(&[
        encode_string_field(1, agent_id),
        encode_string_field(2, message),
    ]);
    let subagent_result = encode_message_field(1, &success);
    encode_exec_client(id, 28, &subagent_result)
}

pub fn encode_agent_client_heartbeat(_heartbeat_id: u32) -> Vec<u8> {
    encode_message_field(7, &[])
}

/// The Pi exec result fields are offset from their request fields.
pub fn encode_pi_result(id: u32, request_field: u32, output: &str, error: bool) -> Vec<u8> {
    let body = encode_string_field(1, output);
    let result = encode_message_field(if error { 2 } else { 1 }, &body);
    encode_exec_client(id, request_field + 1, &result)
}

pub fn encode_agent_run_request_with_state(
    action: &[u8],
    model_details: &[u8],
    conversation_id: &str,
    conversation_state: &[u8],
) -> Vec<u8> {
    concat_fields(&[
        encode_message_field(1, conversation_state),
        encode_message_field(2, action),
        encode_message_field(3, model_details),
        encode_string_field(5, conversation_id),
    ])
}

pub fn encode_agent_exec_client_message(exec_client: &[u8]) -> Vec<u8> {
    encode_message_field(2, exec_client)
}

pub fn encode_agent_kv_client_message(id: u32, is_get: bool, result: &[u8]) -> Vec<u8> {
    let field_num = if is_get { 2u32 } else { 3 };
    let kv = concat_fields(&[
        encode_uint32_field_always(1, id),
        encode_message_field(field_num, result),
    ]);
    encode_message_field(3, &kv)
}

pub fn first_string_field(data: &[u8], field_number: u32) -> Option<String> {
    for field in parse_proto_fields(data) {
        if field.field_number == field_number && field.wire_type == 2 {
            if let Some(bytes) = field.bytes_value {
                return String::from_utf8(bytes).ok();
            }
        }
    }
    None
}

pub fn extract_assistant_content(blob_data: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(blob_data).ok()?;
    let json: serde_json::Value = serde_json::from_str(text).ok()?;
    if json.get("role").and_then(|v| v.as_str()) != Some("assistant") {
        return None;
    }
    match json.get("content") {
        Some(serde_json::Value::String(s)) if !s.is_empty() => Some(s.clone()),
        Some(serde_json::Value::Array(arr)) => {
            let mut buf = String::new();
            for item in arr {
                if let Some(s) = item.as_str() {
                    buf.push_str(s);
                } else if item.get("type").and_then(|v| v.as_str()) == Some("text") {
                    if let Some(t) = item.get("text").and_then(|v| v.as_str()) {
                        buf.push_str(t);
                    }
                }
            }
            if buf.is_empty() {
                None
            } else {
                Some(buf)
            }
        }
        _ => None,
    }
}

/// Exec RPCs are streams even for unary tools; each needs an explicit close.
pub fn encode_exec_control(id: u32, control: u32, error: Option<&str>) -> Vec<u8> {
    let mut body = encode_uint32_field(1, id);
    if let Some(error) = error {
        body.extend(encode_string_field(2, error));
    }
    encode_message_field(5, &encode_message_field(control, &body))
}

pub fn encode_workspace_context(
    workspace: &super::workspace::Workspace,
    terminals: &std::path::Path,
) -> Vec<u8> {
    let mut env = encode_request_context_env(&workspace.primary.to_string_lossy());
    for root in workspace.roots.iter().skip(1) {
        env.extend(encode_string_field(2, &root.to_string_lossy()));
    }
    env.extend(encode_string_field(7, &terminals.to_string_lossy()));
    let mut context = encode_message_field(4, &env);
    context.extend(encode_uint32_field(50, 1));
    context
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    #[test]
    fn matches_vendored_sdk_wire_fixtures() {
        let fixtures: Value =
            serde_json::from_str(include_str!("../../tests/fixtures/wire.json")).unwrap();
        let cases = [
            ("heartbeat", encode_agent_client_heartbeat(1)),
            ("execClose", encode_exec_control(7, 1, None)),
            ("execHeartbeat", encode_exec_control(7, 3, None)),
            (
                "webSearchApproved",
                encode_message_field(
                    6,
                    &super::super::wire::encode(
                        "InteractionResponse",
                        &serde_json::json!({"id":7,"webSearchRequestResponse":{"approved":{}}}),
                    )
                    .unwrap(),
                ),
            ),
            (
                "webFetchRejected",
                encode_message_field(
                    6,
                    &super::super::wire::encode(
                        "InteractionResponse",
                        &serde_json::json!({"id":7,"webFetchRequestResponse":{"rejected":{}}}),
                    )
                    .unwrap(),
                ),
            ),
            (
                "shell",
                encode_agent_exec_client_message(&encode_exec_client_shell_result(
                    7,
                    "echo hello",
                    "/workspace",
                    "hello\n",
                    "",
                    0,
                )),
            ),
            (
                "read",
                encode_agent_exec_client_message(&encode_exec_client_read_result(
                    7, "a.txt", "hello\n",
                )),
            ),
            (
                "write",
                encode_agent_exec_client_message(&encode_exec_client_write_result(
                    7, "a.txt", "hello\n",
                )),
            ),
        ];
        for (name, bytes) in cases {
            assert_eq!(
                hex::encode(bytes),
                fixtures[name].as_str().unwrap(),
                "{name}"
            );
        }
        for (name, field) in [
            ("piRead", 45),
            ("piBash", 46),
            ("piWrite", 48),
            ("piGrep", 49),
            ("piFind", 50),
            ("piLs", 51),
        ] {
            assert_eq!(
                hex::encode(encode_agent_exec_client_message(&encode_pi_result(
                    7, field, "hello", false
                ))),
                fixtures[name].as_str().unwrap(),
                "{name}"
            );
        }
    }

    #[test]
    fn frames_survive_arbitrary_network_chunk_boundaries() {
        let bytes = [
            grpc_web_envelope(b"first", 0),
            grpc_web_envelope(b"grpc-status: 0", 128),
        ]
        .concat();
        let mut buffered = Vec::new();
        let mut output = Vec::new();
        for byte in bytes {
            buffered.push(byte);
            let (frames, consumed) = parse_grpc_frames(&buffered);
            output.extend(frames.into_iter().map(|frame| frame.data));
            buffered.drain(..consumed);
        }
        assert!(buffered.is_empty());
        assert_eq!(output, vec![b"first".to_vec(), b"grpc-status: 0".to_vec()]);
    }
}
