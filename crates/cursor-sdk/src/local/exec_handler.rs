use base64::Engine;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use super::proto::*;
use super::tools::{
    apply_edits, delete_path, glob_files, grep_workspace, list_directory, parse_edit_replacements,
    read_file, resolve_in_workspace, run_shell_with_options, web_fetch, write_file,
};
use crate::error::SdkError;

pub type ShellOutput<'a> = &'a dyn Fn(bool, &[u8]) -> Result<(), SdkError>;

pub type SubagentRunner<'a> = &'a dyn Fn(&str) -> Result<String, String>;

pub struct ExecHandlerContext<'a> {
    pub workspace: &'a Path,
    pub resources: Option<&'a super::agent_run::RunOptions>,
    pub cancel: &'a AtomicBool,
    pub web_fetch_allowed: bool,
    pub subagent_runner: Option<SubagentRunner<'a>>,
    pub on_shell_output: Option<ShellOutput<'a>>,
}

impl ExecHandlerContext<'_> {
    fn path(&self, path: &str) -> Result<String, SdkError> {
        if let Some(resources) = self.resources {
            Ok(resources
                .workspace
                .resolve(path)?
                .to_string_lossy()
                .into_owned())
        } else {
            Ok(resolve_in_workspace(self.workspace, path)?
                .to_string_lossy()
                .into_owned())
        }
    }
    fn read_path(&self, path: &str) -> Result<String, SdkError> {
        if let Some(r) = self.resources {
            if let Ok(canonical) = Path::new(path).canonicalize() {
                if canonical.starts_with(&r.sessions.directory) {
                    return Ok(canonical.to_string_lossy().into_owned());
                }
            }
        }
        self.path(path)
    }
    fn read_root<'a>(&'a self, path: &str) -> Result<&'a Path, SdkError> {
        if let Some(r) = self.resources {
            if Path::new(path).starts_with(&r.sessions.directory) {
                return Ok(&r.sessions.directory);
            }
        }
        self.root(path)
    }
    fn root<'a>(&'a self, path: &str) -> Result<&'a Path, SdkError> {
        if let Some(resources) = self.resources {
            resources.workspace.root_for(Path::new(path))
        } else {
            Ok(self.workspace)
        }
    }
}

#[derive(Clone)]
pub struct ExecDispatch {
    pub tool_name: &'static str,
    pub path_hint: Option<String>,
    pub responses: Vec<Vec<u8>>,
}

pub fn handle_exec_server_message(
    ctx: &ExecHandlerContext<'_>,
    data: &[u8],
) -> Result<ExecDispatch, SdkError> {
    let fields = parse_proto_fields(data);
    let id = fields
        .iter()
        .find(|f| f.field_number == 1)
        .and_then(|f| f.varint_value)
        .unwrap_or(0) as u32;
    let exec_id = first_string_field(data, 15).unwrap_or_default();
    let args = fields
        .iter()
        .find(|f| f.wire_type == 2 && !matches!(f.field_number, 15 | 19 | 57))
        .ok_or_else(|| SdkError::Agent("Exec request has no tool arguments.".into()))?;
    let kind = args.field_number;
    let inner = args.bytes_value.as_deref().unwrap_or_default();
    let string = |n| first_string_field(inner, n).unwrap_or_default();
    let integer = |n| {
        parse_proto_fields(inner)
            .iter()
            .find(|f| f.field_number == n)
            .and_then(|f| f.varint_value)
    };
    let mut path_hint = None;
    let mut replies = Vec::new();
    let name;
    let result;
    match kind {
        2 | 14 | 46 | 52 => {
            name = "shell";
            let command = string(1);
            let cwd = if matches!(kind, 2 | 14 | 52) && !string(2).is_empty() {
                Path::new(&ctx.path(&string(2))?).to_path_buf()
            } else {
                ctx.workspace.to_path_buf()
            };
            let timeout = if kind == 46 {
                parse_proto_fields(inner)
                    .into_iter()
                    .find(|f| f.field_number == 2 && f.wire_type == 1)
                    .and_then(|f| f.bytes_value)
                    .and_then(|v| <[u8; 8]>::try_from(v).ok())
                    .map(f64::from_le_bytes)
                    .filter(|v| v.is_finite() && *v > 0.0)
                    .map(|v| Duration::from_secs_f64(v.min(90.0)))
            } else {
                integer(3)
                    .filter(|v| *v > 0)
                    .map(|v| Duration::from_millis(v.min(90_000)))
            };
            let (stdout, stderr, code) = if let Some(resources) = ctx.resources {
                let background = integer(11) == Some(1);
                let tool = first_string_field(inner, 4).unwrap_or_else(|| exec_id.clone());
                let shell_id = resources
                    .sessions
                    .spawn(&command, &cwd, &tool, background)?;
                let started = std::time::Instant::now();
                let mut cursors = [0u64; 2];
                loop {
                    let snapshot = resources.sessions.snapshot(shell_id)?;
                    if let Some(emit) = ctx.on_shell_output {
                        for (index, key) in ["stdout", "stderr"].iter().enumerate() {
                            let end = snapshot[format!("{key}Bytes")].as_u64().unwrap_or(0);
                            let bytes = base64::engine::general_purpose::STANDARD
                                .decode(snapshot[format!("{key}Data")].as_str().unwrap_or(""))
                                .map_err(|e| SdkError::Agent(e.to_string()))?;
                            let available =
                                end.saturating_sub(cursors[index]).min(bytes.len() as u64) as usize;
                            if available > 0 {
                                emit(index == 1, &bytes[bytes.len() - available..])?;
                            }
                            cursors[index] = end;
                        }
                    }
                    if snapshot["background"] == true {
                        let info = serde_json::json!({"shellId":shell_id,"command":command,"workingDirectory":cwd,"pid":snapshot["pid"]});
                        let key = if kind == 14 {
                            "shellStream"
                        } else {
                            "shellResult"
                        };
                        let body = if kind == 14 {
                            serde_json::json!({"backgrounded":info})
                        } else {
                            serde_json::json!({"success":{"command":command,"workingDirectory":cwd,"shellId":shell_id},"isBackground":true,"pid":snapshot["pid"]})
                        };
                        return dynamic_reply(id, &exec_id, "shell", key, body);
                    }
                    if snapshot["running"] == false {
                        break (
                            snapshot["stdout"].as_str().unwrap_or("").to_string(),
                            snapshot["stderr"].as_str().unwrap_or("").to_string(),
                            snapshot["exitCode"].as_i64().unwrap_or(1) as i32,
                        );
                    }
                    if ctx.cancel.load(std::sync::atomic::Ordering::Relaxed)
                        || started.elapsed() >= timeout.unwrap_or(Duration::from_secs(90))
                    {
                        if integer(13) == Some(2)
                            && !ctx.cancel.load(std::sync::atomic::Ordering::Relaxed)
                        {
                            resources.sessions.background(&tool)?;
                            continue;
                        }
                        resources.sessions.terminate(shell_id)?;
                        break (String::new(), "Shell cancelled or timed out".into(), 124);
                    }
                    std::thread::sleep(Duration::from_millis(80));
                }
            } else {
                run_shell_with_options(
                    &cwd,
                    &command,
                    timeout.unwrap_or(Duration::from_secs(90)),
                    ctx.cancel,
                )
            };
            if kind == 46 {
                result = encode_pi_result(id, kind, &format!("{stdout}{stderr}"), code != 0);
            } else if kind == 14 {
                if !stdout.is_empty() && ctx.on_shell_output.is_none() {
                    replies.push(encode_exec_client(
                        id,
                        14,
                        &encode_message_field(1, &encode_string_field(1, &stdout)),
                    ));
                }
                if !stderr.is_empty() && ctx.on_shell_output.is_none() {
                    replies.push(encode_exec_client(
                        id,
                        14,
                        &encode_message_field(2, &encode_string_field(1, &stderr)),
                    ));
                }
                let exit = concat_fields(&[
                    encode_uint32_field(1, code as u32),
                    encode_string_field(2, &cwd.to_string_lossy()),
                ]);
                result = encode_exec_client(id, 14, &encode_message_field(3, &exit));
            } else {
                let mut shell = encode_exec_client_shell_result(
                    id,
                    &command,
                    &cwd.to_string_lossy(),
                    &stdout,
                    &stderr,
                    code,
                );
                if kind == 52 {
                    shell = encode_exec_client(id, 55, &first_bytes(&shell, 2));
                }
                result = shell;
            }
        }
        7 | 29 | 45 => {
            name = "read";
            let path = ctx.read_path(&string(1))?;
            path_hint = Some(path.clone());
            let read = read_file(ctx.read_root(&path)?, &path).map(|content| {
                let offset = integer(if kind == 45 { 2 } else { 4 }).unwrap_or(1).max(1) as usize;
                let limit = integer(if kind == 45 { 3 } else { 5 });
                if offset == 1 && limit.is_none() {
                    content
                } else {
                    content
                        .lines()
                        .skip(offset - 1)
                        .take(limit.unwrap_or(usize::MAX as u64) as usize)
                        .collect::<Vec<_>>()
                        .join("\n")
                }
            });
            result = match read {
                Ok(content) if kind == 45 => encode_pi_result(id, kind, &content, false),
                Err(error) if kind == 45 => encode_pi_result(id, kind, &error.to_string(), true),
                Ok(content) => {
                    let raw = encode_exec_client_read_result(id, &path, &content);
                    if kind == 29 {
                        encode_exec_client(id, 29, &first_bytes(&raw, 7))
                    } else {
                        raw
                    }
                }
                Err(error) => {
                    let raw = if !ctx.workspace.join(&path).exists() {
                        encode_exec_client(
                            id,
                            7,
                            &encode_message_field(4, &encode_string_field(1, &path)),
                        )
                    } else {
                        encode_exec_client_read_error(id, &error.to_string())
                    };
                    if kind == 29 {
                        encode_exec_client(id, 29, &first_bytes(&raw, 7))
                    } else {
                        raw
                    }
                }
            };
        }
        3 | 48 => {
            name = "write";
            let path = ctx.path(&string(1))?;
            let content = string(2);
            path_hint = Some(path.clone());
            result = match write_file(ctx.root(&path)?, &path, &content) {
                Ok(()) if kind == 48 => {
                    encode_pi_result(id, kind, "File written successfully.", false)
                }
                Err(error) if kind == 48 => encode_pi_result(id, kind, &error.to_string(), true),
                Ok(()) => encode_exec_client_write_result(id, &path, &content),
                Err(error) => encode_exec_client_write_error(id, &error.to_string()),
            };
        }
        47 => {
            name = "edit";
            let path = ctx.path(&string(1))?;
            path_hint = Some(path.clone());
            let edits = parse_edit_replacements(inner);
            result = match apply_edits(ctx.root(&path)?, &path, &edits) {
                Ok(_) => encode_exec_client_pi_edit_result(id, "File edited successfully."),
                Err(error) => encode_exec_client_pi_edit_error(id, &error.to_string()),
            };
        }
        4 => {
            name = "delete";
            let path = ctx.path(&string(1))?;
            path_hint = Some(path.clone());
            result = match delete_path(ctx.root(&path)?, &path) {
                Ok((prev, size)) => encode_exec_client_delete_result(id, &path, &prev, size),
                Err(error) => encode_exec_client_delete_error(id, &error.to_string()),
            };
        }
        5 | 49 => {
            name = "grep";
            let pattern = string(1);
            let path = first_string_field(inner, 2)
                .map(|p| ctx.path(&p))
                .transpose()?;
            let glob = first_string_field(inner, 3);
            path_hint = path.clone();
            let roots = ctx
                .resources
                .map(|r| r.workspace.roots.clone())
                .unwrap_or_else(|| vec![ctx.workspace.to_path_buf()]);
            let output = if let Some(path) = &path {
                grep_workspace(ctx.root(path)?, &pattern, Some(path), glob.as_deref())
            } else {
                roots
                    .iter()
                    .map(|root| grep_workspace(root, &pattern, None, glob.as_deref()))
                    .collect::<Result<Vec<_>, _>>()
                    .map(|v| v.join("\n"))
            };
            result = match output {
                Ok(output) if kind == 49 => encode_pi_result(id, kind, &output, false),
                Err(error) if kind == 49 => encode_pi_result(id, kind, &error.to_string(), true),
                Ok(output) => encode_exec_client_grep_result(
                    id,
                    &pattern,
                    path.as_deref().unwrap_or("."),
                    &output,
                ),
                Err(error) => encode_exec_client_grep_error(id, &error.to_string()),
            };
        }
        8 | 50 | 51 => {
            let path = if kind == 50 {
                first_string_field(inner, 2)
            } else {
                first_string_field(inner, 1)
            };
            let path = path.map(|p| ctx.path(&p)).transpose()?;
            path_hint = path.clone();
            name = if kind == 50 { "glob" } else { "ls" };
            let output = if kind == 50 {
                glob_files(
                    path.as_deref()
                        .map(|p| ctx.root(p))
                        .transpose()?
                        .unwrap_or(ctx.workspace),
                    &string(1),
                    path.as_deref(),
                )
            } else {
                list_directory(
                    path.as_deref()
                        .map(|p| ctx.root(p))
                        .transpose()?
                        .unwrap_or(ctx.workspace),
                    path.as_deref().unwrap_or("."),
                )
                .map(|files| files.join("\n"))
            };
            result = match output {
                Ok(output) if kind != 8 => encode_pi_result(id, kind, &output, false),
                Err(error) if kind != 8 => encode_pi_result(id, kind, &error.to_string(), true),
                Ok(output) => encode_exec_client_ls_result(
                    id,
                    path.as_deref().unwrap_or("."),
                    &output.lines().map(str::to_string).collect::<Vec<_>>(),
                ),
                Err(error) => encode_exec_client(
                    id,
                    8,
                    &encode_message_field(2, &encode_string_field(1, &error.to_string())),
                ),
            };
        }
        10 => {
            name = "context";
            let context = if let Some(r) = ctx.resources {
                encode_workspace_context(&r.workspace, &r.sessions.directory)
            } else {
                encode_request_context(&ctx.workspace.to_string_lossy())
            };
            result = encode_exec_client(
                id,
                10,
                &encode_message_field(1, &encode_message_field(1, &context)),
            );
        }
        16 => {
            let r = ctx
                .resources
                .ok_or_else(|| SdkError::Agent("Background sessions unavailable".into()))?;
            let cwd = if string(2).is_empty() {
                ctx.workspace.to_path_buf()
            } else {
                PathBuf::from(ctx.path(&string(2))?)
            };
            let shell = r.sessions.spawn(&string(1), &cwd, &string(3), true)?;
            let snapshot = r.sessions.snapshot(shell)?;
            return dynamic_reply(
                id,
                &exec_id,
                "shell",
                "backgroundShellSpawnResult",
                serde_json::json!({"success":{"shellId":shell,"command":string(1),"workingDirectory":cwd,"pid":snapshot["pid"]}}),
            );
        }
        23 => {
            let r = ctx
                .resources
                .ok_or_else(|| SdkError::Agent("Background sessions unavailable".into()))?;
            let shell = integer(1).unwrap_or(0) as u32;
            let result = match r.sessions.write(shell, &string(2)) {
                Ok(before) => {
                    serde_json::json!({"success":{"shellId":shell,"terminalFileLengthBeforeInputWritten":before}})
                }
                Err(e) => serde_json::json!({"error":{"error":e.to_string()}}),
            };
            return dynamic_reply(id, &exec_id, "shell", "writeShellStdinResult", result);
        }
        30 => {
            let r = ctx
                .resources
                .ok_or_else(|| SdkError::Agent("Background sessions unavailable".into()))?;
            let accepted = r.sessions.background(&string(1)).is_ok();
            return dynamic_reply(
                id,
                &exec_id,
                "shell",
                "forceBackgroundShellResult",
                serde_json::json!({"status":if accepted{1}else{2}}),
            );
        }
        20 => {
            name = "web_fetch";
            let url = string(1);
            path_hint = Some(url.clone());
            result = if !ctx.web_fetch_allowed {
                encode_exec_client_fetch_error(id, &url, "Web fetch is disabled for this run.")
            } else {
                match web_fetch(&url) {
                    Ok((content, status, content_type)) => {
                        encode_exec_client_fetch_result(id, &url, &content, status, &content_type)
                    }
                    Err(error) => encode_exec_client_fetch_error(id, &url, &error.to_string()),
                }
            };
        }
        28 => {
            name = "task";
            result = match ctx
                .subagent_runner
                .ok_or_else(|| "Subagents are unavailable.".to_string())
                .and_then(|runner| runner(&string(4)))
            {
                Ok(message) => encode_exec_client_subagent_result(
                    id,
                    &uuid::Uuid::new_v4().to_string(),
                    &message,
                ),
                Err(error) => encode_exec_client(
                    id,
                    28,
                    &encode_message_field(2, &encode_string_field(1, &error)),
                ),
            };
        }
        53 => {
            name = "conversation_search";
            let resources = ctx
                .resources
                .ok_or_else(|| SdkError::Agent("Conversation store unavailable".into()))?;
            let hits = resources
                .store
                .search(&string(1), integer(3).unwrap_or(25).min(1000) as usize)?;
            let success = super::wire::encode("ConversationSearchSuccess", &hits)?;
            result = encode_exec_client(id, 53, &encode_message_field(1, &success));
        }
        _ => {
            return Err(SdkError::Agent(format!(
                "Cursor requested an unsupported tool (exec field {kind})."
            )))
        }
    }
    replies.push(result);
    let responses = replies
        .into_iter()
        .map(|mut reply| {
            reply.extend(encode_string_field(15, &exec_id));
            encode_agent_exec_client_message(&reply)
        })
        .collect();
    Ok(ExecDispatch {
        tool_name: name,
        path_hint,
        responses,
    })
}

fn dynamic_reply(
    id: u32,
    exec_id: &str,
    name: &'static str,
    field: &str,
    value: serde_json::Value,
) -> Result<ExecDispatch, SdkError> {
    let mut message = serde_json::json!({"id":id,"execId":exec_id});
    message[field] = value;
    Ok(ExecDispatch {
        tool_name: name,
        path_hint: None,
        responses: vec![encode_agent_exec_client_message(&super::wire::encode(
            "ExecClientMessage",
            &message,
        )?)],
    })
}

fn first_bytes(bytes: &[u8], number: u32) -> Vec<u8> {
    parse_proto_fields(bytes)
        .into_iter()
        .find(|f| f.field_number == number)
        .and_then(|f| f.bytes_value)
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pi_file_tools_return_their_own_result_fields_and_echo_exec_id() {
        let root = std::env::temp_dir().join(format!("cursor-dispatch-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        let cancel = AtomicBool::new(false);
        let context = ExecHandlerContext {
            workspace: &root,
            resources: None,
            cancel: &cancel,
            web_fetch_allowed: false,
            subagent_runner: None,
            on_shell_output: None,
        };
        let cases = [
            (
                48,
                concat_fields(&[
                    encode_string_field(1, "hello.txt"),
                    encode_string_field(2, "alpha"),
                ]),
            ),
            (45, encode_string_field(1, "hello.txt")),
            (
                47,
                concat_fields(&[
                    encode_string_field(1, "hello.txt"),
                    encode_message_field(
                        2,
                        &concat_fields(&[
                            encode_string_field(1, "alpha"),
                            encode_string_field(2, "beta"),
                        ]),
                    ),
                ]),
            ),
            (50, encode_string_field(1, "*.txt")),
            (51, encode_string_field(1, ".")),
        ];
        for (kind, args) in cases {
            let request = concat_fields(&[
                encode_uint32_field_always(1, 0),
                encode_string_field(15, "exec-unique"),
                encode_message_field(kind, &args),
            ]);
            let dispatch = handle_exec_server_message(&context, &request).unwrap();
            let reply = first_bytes(&dispatch.responses[0], 2);
            assert_eq!(
                first_string_field(&reply, 15).as_deref(),
                Some("exec-unique")
            );
            let result = first_bytes(&reply, kind + 1);
            assert!(
                !first_bytes(&result, 1).is_empty(),
                "expected success for exec field {kind}"
            );
        }
        assert_eq!(
            std::fs::read_to_string(root.join("hello.txt")).unwrap(),
            "beta"
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn unsupported_tools_fail_instead_of_leaving_the_server_waiting() {
        let cancel = AtomicBool::new(false);
        let context = ExecHandlerContext {
            workspace: Path::new("."),
            resources: None,
            cancel: &cancel,
            web_fetch_allowed: false,
            subagent_runner: None,
            on_shell_output: None,
        };
        let request = encode_message_field(999, &[]);
        assert!(handle_exec_server_message(&context, &request)
            .err()
            .unwrap()
            .to_string()
            .contains("unsupported tool"));
        let request = encode_message_field(20, &encode_string_field(1, "https://example.invalid"));
        let dispatch = handle_exec_server_message(&context, &request).unwrap();
        let reply = first_bytes(&dispatch.responses[0], 2);
        let result = first_bytes(&reply, 20);
        assert!(
            !first_bytes(&result, 2).is_empty(),
            "blocked fetch returns an error without making a request"
        );
    }
}
