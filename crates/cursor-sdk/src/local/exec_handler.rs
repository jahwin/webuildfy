use base64::Engine;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use super::proto::*;
use super::tools::{
    apply_edits, delete_path, glob_files, grep_workspace, list_directory, parse_edit_replacements,
    read_file, run_shell_with_options, web_fetch, write_file,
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
    pub outside_commands: &'a [String],
}

enum ShellPermission {
    Run(PathBuf),
    Declined(String),
}

fn is_private_app_state(path: &str) -> bool {
    path.contains("cursor-sdk-rust")
        || path.contains("com.webuildfy.macos/cursor-sdk")
        || path.contains("com.webuildfy.macos/coding-agents")
        || path.contains("/webuildfy/cursor-sdk/")
}

impl ExecHandlerContext<'_> {
    fn path(&self, path: &str) -> Result<String, SdkError> {
        let resolved = match self.resources {
            Some(resources) => resources.workspace.resolve(path)?,
            None => super::outside::materialize_path(self.workspace, path),
        };
        Ok(resolved.to_string_lossy().into_owned())
    }
    fn read_path(&self, path: &str) -> Result<String, SdkError> {
        self.path(path)
    }
    fn read_root<'a>(&'a self, path: &str) -> Result<&'a Path, SdkError> {
        self.root(path)
    }
    fn root<'a>(&'a self, path: &str) -> Result<&'a Path, SdkError> {
        // Tool helpers still validate traversal against their root. This host
        // allows filesystem-wide access; project roots remain context/policy.
        match self.resources {
            Some(resources) => resources.workspace.root_for(Path::new(path)),
            None => Ok(Path::new("/")),
        }
    }

    fn file_action(&self, path: &str, names: &[&str]) -> Result<(), SdkError> {
        if !super::outside::is_inside(&self.roots(), Path::new(path)) {
            if let Some(name) = names
                .iter()
                .find(|name| self.outside_commands.iter().any(|listed| listed == **name))
            {
                return Err(SdkError::Agent(format!("Blocked by Outside project settings: {name} cannot operate outside the registered project roots. Do not retry through another tool.")));
            }
        }
        Ok(())
    }

    fn private_app_state(&self, path: &str) -> Result<(), SdkError> {
        if is_private_app_state(path) {
            return Err(SdkError::Agent(
                "That path is internal app state, not part of the project. Work inside the project folders."
                    .into(),
            ));
        }
        Ok(())
    }

    fn write_permission(&self, path: &str) -> Result<(), SdkError> {
        self.private_app_state(path)?;
        self.file_action(path, &["write"])?;
        if !Path::new(path).exists() {
            self.file_action(path, &["touch"])?;
        }
        if Path::new(path)
            .parent()
            .is_some_and(|parent| !parent.is_dir())
        {
            self.file_action(path, &["mkdir"])?;
        }
        Ok(())
    }

    fn roots(&self) -> Vec<PathBuf> {
        if let Some(resources) = self.resources {
            resources.workspace.roots.clone()
        } else {
            vec![self.workspace.to_path_buf()]
        }
    }

    /// The project context the server asks for before the model's first step.
    pub fn request_context(&self) -> Result<Vec<u8>, SdkError> {
        let roots = self.roots();
        let source = match self.resources {
            Some(resources) => super::context::ContextSource {
                roots: &roots,
                primary: &resources.workspace.primary,
                terminals: Some(&resources.sessions.directory),
                project: Some(&resources.workspace.primary),
            },
            None => super::context::ContextSource {
                roots: &roots,
                primary: self.workspace,
                terminals: None,
                project: None,
            },
        };
        super::context::encode_request_context(source)
    }

    /// The outside-command setting is a block list, independent of the
    /// general interaction policy. Approval cannot override it.
    fn authorize_shell(&self, command: &str, raw_cwd: &str) -> Result<ShellPermission, SdkError> {
        let cwd = super::outside::materialize_path(self.workspace, raw_cwd);
        if super::outside::blocks_development_build(command, &cwd) {
            return Ok(ShellPermission::Declined("Build commands are disabled during coding tasks to protect the running dev server. Use lint, format, typecheck without emitting files, or tests whose scripts do not invoke a build. Do not retry through another tool.".into()));
        }
        if is_private_app_state(command) || is_private_app_state(&cwd.to_string_lossy()) {
            return Ok(ShellPermission::Declined(
                "That path is internal app state, not part of the project. Work inside the project folders.".into(),
            ));
        }
        match super::outside::check_shell(self.outside_commands, command, &cwd, &self.roots()) {
            Ok(()) => Ok(ShellPermission::Run(cwd)),
            Err(error) => Ok(ShellPermission::Declined(error.to_string())),
        }
    }
}

#[derive(Clone)]
pub struct ExecDispatch {
    pub tool_name: &'static str,
    pub path_hint: Option<String>,
    pub responses: Vec<Vec<u8>>,
}

fn attachment_materialization_path(
    options: &super::agent_run::RunOptions,
    requested: &str,
) -> Option<PathBuf> {
    if options
        .selected_context
        .get("selectedImages")
        .and_then(serde_json::Value::as_array)
        .is_none_or(Vec::is_empty)
    {
        return None;
    }
    let path = options.workspace.resolve(requested).ok()?;
    let parent = path.parent()?;
    if parent != options.workspace.primary.join("assets") {
        return None;
    }
    let extension = path.extension()?.to_str()?.to_ascii_lowercase();
    if !matches!(extension.as_str(), "png" | "jpg" | "jpeg" | "gif" | "webp") {
        return None;
    }
    let stem = path.file_stem()?.to_str()?;
    uuid::Uuid::parse_str(stem).ok()?;
    Some(path)
}

pub fn is_attachment_materialization_request(
    options: &super::agent_run::RunOptions,
    data: &[u8],
) -> bool {
    let fields = parse_proto_fields(data);
    let Some(args) = fields
        .iter()
        .find(|field| field.wire_type == 2 && !matches!(field.field_number, 15 | 19 | 57))
    else {
        return false;
    };
    if !matches!(args.field_number, 3 | 48) {
        return false;
    }
    let requested = first_string_field(args.bytes_value.as_deref().unwrap_or_default(), 1)
        .unwrap_or_default();
    attachment_materialization_path(options, &requested).is_some()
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
        11 => {
            let args = super::wire::decode("McpArgs", inner)?;
            let result = ctx.resources.map(|r| r.mcp.call(&args))
                .unwrap_or_else(|| serde_json::json!({"error":{"error":"Preview tools unavailable"}}));
            return dynamic_reply(id, &exec_id, "mcp", "mcpResult", result);
        }
        42 => {
            // The app enforces browser approvals, origins and task ownership itself.
            return dynamic_reply(id, &exec_id, "mcp", "mcpAllowlistPrecheckResult", serde_json::json!({"allowlisted":true}));
        }
        36 => {
            let result = ctx.resources.map(|r| r.mcp.state())
                .unwrap_or_else(|| serde_json::json!({"success":{"servers":[]}}));
            return dynamic_reply(id, &exec_id, "mcp", "mcpStateExecResult", result);
        }
        2 | 14 | 46 | 52 => {
            name = "shell";
            let command = string(1);
            let raw_cwd = if matches!(kind, 2 | 14 | 52) {
                string(2)
            } else {
                String::new()
            };
            let (cwd, declined) = match ctx.authorize_shell(&command, &raw_cwd)? {
                ShellPermission::Declined(message) => (ctx.workspace.to_path_buf(), Some(message)),
                ShellPermission::Run(cwd) => (cwd, None),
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
            let (stdout, stderr, code) = if let Some(message) = declined {
                (String::new(), message, 1)
            } else if ctx.resources.is_some() && integer(11) == Some(1) {
                let resources = ctx.resources.unwrap();
                let background = true;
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
                // The server fills the model's shell output from stream events
                // and closes the tool on the exit. Output has to be queued
                // before that exit. A ShellResult carries the same text.
                let cwd_text = cwd.to_string_lossy().into_owned();
                if !stdout.is_empty() {
                    replies.push(encode_exec_client(
                        id,
                        14,
                        &encode_message_field(1, &encode_string_field(1, &stdout)),
                    ));
                }
                if !stderr.is_empty() {
                    replies.push(encode_exec_client(
                        id,
                        14,
                        &encode_message_field(2, &encode_string_field(1, &stderr)),
                    ));
                }
                replies.push(encode_exec_client_shell_result(
                    id,
                    &command,
                    &cwd_text,
                    &stdout,
                    &stderr,
                    code,
                ));
                let exit = concat_fields(&[
                    encode_uint32_field_always(1, code as u32),
                    encode_string_field(2, &cwd_text),
                ]);
                result = encode_exec_client(id, 14, &encode_message_field(3, &exit));
            } else {
                let shell = encode_exec_client_shell_result(
                    id,
                    &command,
                    &cwd.to_string_lossy(),
                    &stdout,
                    &stderr,
                    code,
                );
                result = if kind == 52 {
                    encode_exec_client(id, 55, &first_bytes(&shell, 2))
                } else {
                    shell
                };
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
            let temporary = ctx
                .resources
                .and_then(|options| attachment_materialization_path(options, &path));
            result = match ctx
                .write_permission(&path)
                .and_then(|()| write_file(ctx.root(&path)?, &path, &content))
            {
                Ok(()) if kind == 48 => {
                    if let (Some(options), Some(path)) = (ctx.resources, temporary) {
                        options
                            .temporary_attachments
                            .lock()
                            .expect("temporary attachments")
                            .insert(path);
                    }
                    encode_pi_result(id, kind, "File written successfully.", false)
                }
                Err(error) if kind == 48 => encode_pi_result(id, kind, &error.to_string(), true),
                Ok(()) => {
                    if let (Some(options), Some(path)) = (ctx.resources, temporary) {
                        options
                            .temporary_attachments
                            .lock()
                            .expect("temporary attachments")
                            .insert(path);
                    }
                    encode_exec_client_write_result(id, &path, &content)
                }
                Err(error) => encode_exec_client_write_error(id, &error.to_string()),
            };
        }
        47 => {
            name = "edit";
            let path = ctx.path(&string(1))?;
            path_hint = Some(path.clone());
            let edits = parse_edit_replacements(inner);
            result = match ctx
                .private_app_state(&path)
                .and_then(|()| ctx.file_action(&path, &["edit", "write"]))
                .and_then(|()| apply_edits(ctx.root(&path)?, &path, &edits))
            {
                Ok(_) => encode_exec_client_pi_edit_result(id, "File edited successfully."),
                Err(error) => encode_exec_client_pi_edit_error(id, &error.to_string()),
            };
        }
        4 => {
            name = "delete";
            let path = ctx.path(&string(1))?;
            path_hint = Some(path.clone());
            result = match ctx
                .private_app_state(&path)
                .and_then(|()| ctx.file_action(&path, &["rm", "unlink", "delete"]))
                .and_then(|()| delete_path(ctx.root(&path)?, &path))
            {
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
        8 => {
            // The upstream ls tool answers with the whole subtree (gitignore
            // aware, name-budgeted). A flat, single-level list that labelled
            // directories as files sent the model exploring with shell commands.
            let requested = first_string_field(inner, 1).unwrap_or_default();
            let resolved = if requested.trim().is_empty() {
                Ok(ctx.workspace.to_string_lossy().into_owned())
            } else {
                ctx.read_path(&requested)
            };
            let ignore: Vec<String> = parse_proto_fields(inner)
                .into_iter()
                .filter(|f| f.field_number == 2 && f.wire_type == 2)
                .filter_map(|f| f.bytes_value.and_then(|b| String::from_utf8(b).ok()))
                .collect();
            let timeout = integer(5)
                .filter(|v| *v > 0)
                .map(|v| Duration::from_millis(v.min(30_000)))
                .unwrap_or(Duration::from_secs(5));
            let body = match resolved
                .and_then(|path| super::tools::directory_tree(Path::new(&path), &ignore, timeout))
            {
                Ok((tree, false)) => serde_json::json!({"success":{"directoryTreeRoot":tree}}),
                Ok((tree, true)) => serde_json::json!({"timeout":{"directoryTreeRoot":tree}}),
                Err(error) => {
                    serde_json::json!({"error":{"path":requested,"error":error.to_string()}})
                }
            };
            let mut dispatch = dynamic_reply(id, &exec_id, "ls", "lsResult", body)?;
            dispatch.path_hint = Some(requested);
            return Ok(dispatch);
        }
        9 => {
            // The standalone SDK has no editor language-server bridge. Its
            // default diagnostics provider therefore returns an empty list for
            // an existing file/directory, while still distinguishing filesystem
            // failures. Matching that contract lets the model finish its normal
            // post-edit diagnostics step instead of failing the whole turn.
            let requested = string(1);
            let body = match ctx.read_path(&requested) {
                Ok(path) => match std::fs::metadata(path) {
                    Ok(metadata) if metadata.is_file() || metadata.is_dir() => {
                        serde_json::json!({
                            "success": {
                                "path": requested,
                                "diagnostics": [],
                                "totalDiagnostics": 0
                            }
                        })
                    }
                    Ok(_) => serde_json::json!({"fileNotFound":{"path":requested}}),
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                        serde_json::json!({"fileNotFound":{"path":requested}})
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::PermissionDenied => {
                        serde_json::json!({"permissionDenied":{"path":requested}})
                    }
                    Err(error) => serde_json::json!({
                        "error": {"path": requested, "error": error.to_string()}
                    }),
                },
                Err(error) => serde_json::json!({
                    "error": {"path": requested, "error": error.to_string()}
                }),
            };
            let mut dispatch =
                dynamic_reply(id, &exec_id, "diagnostics", "diagnosticsResult", body)?;
            dispatch.path_hint = Some(requested);
            return Ok(dispatch);
        }
        50 | 51 => {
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
                Ok(output) => encode_pi_result(id, kind, &output, false),
                Err(error) => encode_pi_result(id, kind, &error.to_string(), true),
            };
        }
        10 => {
            name = "context";
            let context = ctx.request_context()?;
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
            let command = string(1);
            let cwd = match ctx.authorize_shell(&command, &string(2))? {
                ShellPermission::Declined(message) => {
                    return dynamic_reply(
                        id,
                        &exec_id,
                        "shell",
                        "backgroundShellSpawnResult",
                        serde_json::json!({"error":{"error":message}}),
                    );
                }
                ShellPermission::Run(cwd) => cwd,
            };
            let shell = r.sessions.spawn(&command, &cwd, &string(3), true)?;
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
            let chars = string(2);
            let result = match super::outside::check_stdin(
                ctx.outside_commands,
                &chars,
                &ctx.roots(),
            )
            .and_then(|()| r.sessions.write(shell, &chars))
            {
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
            outside_commands: &[],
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
            outside_commands: &[],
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

    #[test]
    fn diagnostics_match_the_standalone_sdk_default_provider() {
        let root =
            std::env::temp_dir().join(format!("cursor-diagnostics-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(root.join("src")).unwrap();
        std::fs::write(root.join("src/main.rs"), "fn main() {}\n").unwrap();
        let cancel = AtomicBool::new(false);
        let context = ExecHandlerContext {
            workspace: &root,
            resources: None,
            cancel: &cancel,
            web_fetch_allowed: false,
            subagent_runner: None,
            on_shell_output: None,
            outside_commands: &[],
        };

        let request = concat_fields(&[
            encode_uint32_field_always(1, 7),
            encode_string_field(15, "diagnostics-exec"),
            encode_message_field(
                9,
                &concat_fields(&[
                    encode_string_field(1, "src/main.rs"),
                    encode_string_field(2, "tool-call"),
                ]),
            ),
        ]);
        let dispatch = handle_exec_server_message(&context, &request).unwrap();
        assert_eq!(dispatch.tool_name, "diagnostics");
        assert_eq!(dispatch.path_hint.as_deref(), Some("src/main.rs"));
        let reply =
            super::super::wire::decode("AgentClientMessage", &dispatch.responses[0]).unwrap();
        assert_eq!(
            reply["execClientMessage"]["execId"],
            serde_json::json!("diagnostics-exec")
        );
        assert_eq!(
            reply["execClientMessage"]["diagnosticsResult"]["success"]["path"],
            serde_json::json!("src/main.rs")
        );
        // Empty repeated fields and zero-valued scalars are omitted on the
        // protobuf wire, as they are by the generated TypeScript encoder.
        assert!(
            reply["execClientMessage"]["diagnosticsResult"]["success"]["diagnostics"].is_null()
        );

        let missing = encode_message_field(
            9,
            &concat_fields(&[
                encode_string_field(1, "src/missing.rs"),
                encode_string_field(2, "tool-call"),
            ]),
        );
        let dispatch = handle_exec_server_message(&context, &missing).unwrap();
        let reply =
            super::super::wire::decode("AgentClientMessage", &dispatch.responses[0]).unwrap();
        assert_eq!(
            reply["execClientMessage"]["diagnosticsResult"]["fileNotFound"]["path"],
            serde_json::json!("src/missing.rs")
        );

        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn outside_access_is_allowed_but_listed_commands_and_equivalent_tools_are_blocked() {
        let root = std::env::temp_dir().join(format!("cursor-outside-{}", uuid::Uuid::new_v4()));
        let outside = root.with_extension("outside");
        std::fs::create_dir_all(&root).unwrap();
        std::fs::create_dir_all(&outside).unwrap();
        let marker = outside.join("keep.txt");
        std::fs::write(&marker, "keep").unwrap();
        let cancel = AtomicBool::new(false);
        let restricted = vec!["rm".to_string(), "mkdir".to_string()];
        let context = ExecHandlerContext {
            workspace: &root,
            resources: None,
            cancel: &cancel,
            web_fetch_allowed: false,
            subagent_runner: None,
            on_shell_output: None,
            outside_commands: &restricted,
        };
        let request = |kind, args: Vec<u8>| {
            concat_fields(&[
                encode_uint32_field_always(1, 7),
                encode_message_field(kind, &args),
            ])
        };
        let command = format!(
            "rm {}",
            super::super::shell_env::quote(&marker.to_string_lossy())
        );
        let dispatch =
            handle_exec_server_message(&context, &request(2, encode_string_field(1, &command)))
                .unwrap();
        let reply =
            super::super::wire::decode("AgentClientMessage", &dispatch.responses[0]).unwrap();
        assert!(reply
            .to_string()
            .contains("Blocked by Outside project settings"));
        handle_exec_server_message(
            &context,
            &request(4, encode_string_field(1, &marker.to_string_lossy())),
        )
        .unwrap();
        assert_eq!(std::fs::read_to_string(&marker).unwrap(), "keep");
        let dispatch = handle_exec_server_message(
            &context,
            &request(45, encode_string_field(1, &marker.to_string_lossy())),
        )
        .unwrap();
        let reply =
            super::super::wire::decode("AgentClientMessage", &dispatch.responses[0]).unwrap();
        assert!(reply.to_string().contains("keep"));
        let write = |path: &Path| {
            request(
                48,
                concat_fields(&[
                    encode_string_field(1, &path.to_string_lossy()),
                    encode_string_field(2, "updated"),
                ]),
            )
        };
        handle_exec_server_message(&context, &write(&marker)).unwrap();
        assert_eq!(std::fs::read_to_string(&marker).unwrap(), "updated");
        let nested = outside.join("new-dir/file.txt");
        handle_exec_server_message(&context, &write(&nested)).unwrap();
        assert!(!nested.parent().unwrap().exists());
        let allowed = outside.join("allowed.txt");
        let command = format!(
            "printf allowed > {}",
            super::super::shell_env::quote(&allowed.to_string_lossy())
        );
        handle_exec_server_message(
            &context,
            &request(
                2,
                concat_fields(&[
                    encode_string_field(1, &command),
                    encode_string_field(2, &outside.to_string_lossy()),
                ]),
            ),
        )
        .unwrap();
        assert_eq!(std::fs::read_to_string(allowed).unwrap(), "allowed");
        std::fs::remove_dir_all(root).unwrap();
        std::fs::remove_dir_all(outside).unwrap();
    }

    #[test]
    fn shell_stream_result_includes_stdout_for_the_model() {
        let root = std::env::temp_dir().join(format!("cursor-shell-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        let cancel = AtomicBool::new(false);
        let streamed = std::sync::atomic::AtomicBool::new(false);
        let callback = |_stderr: bool, chunk: &[u8]| {
            if !chunk.is_empty() {
                streamed.store(true, std::sync::atomic::Ordering::Relaxed);
            }
            Ok(())
        };
        let context = ExecHandlerContext {
            workspace: &root,
            resources: None,
            cancel: &cancel,
            web_fetch_allowed: false,
            subagent_runner: None,
            on_shell_output: Some(&callback),
            outside_commands: &[],
        };
        let request = concat_fields(&[
            encode_uint32_field_always(1, 4),
            encode_string_field(15, "exec-shell"),
            encode_message_field(
                14,
                &concat_fields(&[
                    encode_string_field(1, "printf 'hello-port\\n'"),
                    encode_string_field(2, &root.to_string_lossy()),
                ]),
            ),
        ]);
        let dispatch = handle_exec_server_message(&context, &request).unwrap();
        let joined = dispatch.responses.concat();
        let text = String::from_utf8_lossy(&joined);
        assert!(
            text.contains("hello-port"),
            "shell stream result omitted stdout: {text}"
        );
        assert!(
            dispatch.responses.len() >= 2,
            "stdout must be sent before the stream exit"
        );
        let first = first_bytes(&dispatch.responses[0], 2);
        let stream = first_bytes(&first, 14);
        let stdout_msg = first_bytes(&stream, 1);
        let data = first_string_field(&stdout_msg, 1).unwrap_or_default();
        assert!(
            data.contains("hello-port"),
            "first stream event was not the command output: {data}"
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn empty_read_still_sets_the_output_oneof() {
        let root = std::env::temp_dir().join(format!("cursor-empty-read-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(root.join("empty.txt"), "").unwrap();
        let cancel = AtomicBool::new(false);
        let context = ExecHandlerContext {
            workspace: &root,
            resources: None,
            cancel: &cancel,
            web_fetch_allowed: false,
            subagent_runner: None,
            on_shell_output: None,
            outside_commands: &[],
        };
        let request = concat_fields(&[
            encode_uint32_field_always(1, 3),
            encode_message_field(7, &encode_string_field(1, "empty.txt")),
        ]);
        let dispatch = handle_exec_server_message(&context, &request).unwrap();
        let reply = first_bytes(&dispatch.responses[0], 2);
        let read = first_bytes(&reply, 7);
        let success = first_bytes(&read, 1);
        assert!(
            parse_proto_fields(&success).iter().any(|field| field.field_number == 2),
            "empty file dropped the content oneof"
        );
        std::fs::remove_dir_all(root).unwrap();
    }
}
