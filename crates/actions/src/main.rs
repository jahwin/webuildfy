mod process_manager;

use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use process_manager::{ActionStatusEvent, ProcessManager};
use rusqlite::Connection;
use serde_json::{json, Value};
use webuildfy_db::{
    action_cwd, create_project_action, delete_project_action, get_project_action_by_id,
    list_close_project_actions, list_project_actions, list_startup_project_actions,
    resolve_working_directory, update_project_action, CreateProjectAction,
    ProjectAction, UpdateProjectAction,
};

struct AppState {
    conn: Mutex<Option<Connection>>,
    processes: ProcessManager,
}

fn main() {
    let stdout = Arc::new(std::sync::Mutex::new(std::io::stdout()));
    let emit_event = {
        let stdout = Arc::clone(&stdout);
        Arc::new(move |event: ActionStatusEvent| {
            let payload = json!({
                "actionId": event.action_id,
                "status": event.status,
                "previewUrl": event.preview_url,
                "isLongRunning": event.is_long_running,
                "output": event.output,
                "exitCode": event.exit_code,
                "error": event.error,
            });
            emit_raw(
                &stdout,
                &json!({
                    "kind": "event",
                    "projectId": event.project_id,
                    "payload": payload,
                }),
            );
        })
    };

    let processes = ProcessManager::new(emit_event);
    let state = Arc::new(AppState {
        conn: Mutex::new(None),
        processes,
    });

    emit_raw(&stdout, &json!({ "kind": "ready" }));

    let stdin = std::io::stdin();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let message: Value = match serde_json::from_str(line) {
            Ok(v) => v,
            Err(_) => continue,
        };
        if message["cmd"].as_str() == Some("runClose") {
            // Close hooks may take minutes. Keep logs and stop controls available.
            let state = Arc::clone(&state);
            let stdout = Arc::clone(&stdout);
            std::thread::spawn(move || handle_message(state, &stdout, message));
        } else {
            handle_message(Arc::clone(&state), &stdout, message);
        }
    }
    // Input closed: the UI quit, crashed, or was killed. Never leave dev servers
    // orphaned; every process group is stopped before this host exits.
    state.processes.stop_all();
}

fn handle_message(state: Arc<AppState>, stdout: &Arc<Mutex<std::io::Stdout>>, message: Value) {
    let id = message.get("id").and_then(|v| v.as_str()).unwrap_or("");
    let cmd = message.get("cmd").and_then(|v| v.as_str()).unwrap_or("");

    let result = match cmd {
        "configure" => cmd_configure(&state, &message),
        "list" => cmd_list(&state, &message),
        "create" => cmd_create(&state, &message),
        "update" => cmd_update(&state, &message),
        "delete" => cmd_delete(&state, &message),
        "run" => cmd_run(&state, &message),
        "stop" => cmd_stop(&state, &message),
        "runStartup" => cmd_run_startup(&state, &message),
        "stopAll" => cmd_stop_all(&state, &message),
        "runClose" => cmd_run_close(&state, &message),
        "getLogs" => cmd_get_logs(&state, &message),
        "setVoiceSessionActive" => cmd_voice_session(&state, &message),
        _ => Err("Unknown command.".to_string()),
    };

    match result {
        Ok(data) => reply(stdout, id, true, data, None),
        Err(error) => reply(stdout, id, false, None, Some(error)),
    }
}

fn cmd_configure(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let path = message
        .get("databasePath")
        .and_then(|v| v.as_str())
        .ok_or_else(|| "databasePath is required.".to_string())?;
    let path = PathBuf::from(path);
    let conn = webuildfy_db::connect(&path).map_err(|e| e.to_string())?;
    *state.conn.lock().unwrap() = Some(conn);
    Ok(None)
}

fn with_conn<T>(state: &AppState, f: impl FnOnce(&Connection) -> Result<T, String>) -> Result<T, String> {
    let guard = state.conn.lock().unwrap();
    let conn = guard.as_ref().ok_or_else(|| "Actions host is not configured.".to_string())?;
    f(conn)
}

fn project_ctx(message: &Value) -> Result<(String, bool, Vec<String>), String> {
    let project = message
        .get("project")
        .ok_or_else(|| "project context is required.".to_string())?;
    let path = project
        .get("path")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let is_workspace = project
        .get("isWorkspace")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let folders: Vec<String> = project
        .get("workspaceFolders")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default();
    Ok((path, is_workspace, folders))
}

fn action_to_json(action: &ProjectAction, live: Option<(String, bool)>) -> Value {
    let (status, live_preview, preview_ready) = match live {
        Some((url, ready)) => ("running", Some(url), ready),
        None => ("idle", None, false),
    };
    json!({
        "id": action.id,
        "projectId": action.project_id,
        "name": action.name,
        "command": action.command,
        "previewUrl": action.preview_url,
        "workingDirectory": action.working_directory,
        "runOnStartup": action.run_on_startup,
        "runOnClose": action.run_on_close,
        "isLongRunning": action.is_long_running,
        "sortOrder": action.sort_order,
        "createdAt": action.created_at,
        "status": status,
        "livePreviewUrl": live_preview,
        "previewReady": preview_ready,
    })
}

fn cmd_list(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let project_id = message
        .get("projectId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "projectId is required.".to_string())?;
    with_conn(state, |conn| {
        let actions = list_project_actions(conn, project_id).map_err(|e| e.to_string())?;
        let running: std::collections::HashMap<i64, (Option<String>, bool)> = state
            .processes
            .running_status(project_id)
            .into_iter()
            .map(|(id, url, ready)| (id, (url, ready)))
            .collect();
        let data: Vec<Value> = actions
            .iter()
            .map(|a| {
                let live = running.get(&a.id).cloned().map(|(url, ready)| {
                    (
                        url.unwrap_or_else(|| a.preview_url.clone().unwrap_or_default()),
                        ready,
                    )
                });
                action_to_json(a, live)
            })
            .collect();
        Ok(Some(json!({ "actions": data })))
    })
}

fn cmd_create(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let (project_path, is_workspace, folders) = project_ctx(message)?;
    let payload = message.get("payload").ok_or_else(|| "payload is required.".to_string())?;
    let project_id = payload
        .get("projectId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "projectId is required.".to_string())?;
    let name = payload
        .get("name")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let command = payload
        .get("command")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let preview_url = payload
        .get("previewUrl")
        .and_then(|v| v.as_str())
        .map(str::to_string);
    let working_directory = payload.get("workingDirectory").and_then(|v| v.as_str());
    let run_on_startup = payload
        .get("runOnStartup")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let run_on_close = payload
        .get("runOnClose")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let is_long_running = payload
        .get("isLongRunning")
        .and_then(|v| v.as_bool())
        .unwrap_or(true);

    with_conn(state, |conn| {
        let wd = resolve_working_directory(
            &project_path,
            is_workspace,
            &folders,
            working_directory,
        )
        .map_err(|e| e.to_string())?;
        let action = create_project_action(
            conn,
            CreateProjectAction {
                project_id,
                name,
                command,
                preview_url,
                working_directory: wd,
                run_on_startup,
                run_on_close,
                is_long_running,
            },
        )
        .map_err(|e| e.to_string())?;
        Ok(Some(json!({ "action": action_to_json(&action, None) })))
    })
}

fn cmd_update(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let (project_path, is_workspace, folders) = project_ctx(message)?;
    let payload = message.get("payload").ok_or_else(|| "payload is required.".to_string())?;
    let id = payload
        .get("id")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "id is required.".to_string())?;

    with_conn(state, |conn| {
        let _existing = get_project_action_by_id(conn, id)
            .map_err(|e| e.to_string())?
            .ok_or_else(|| "Action not found.".to_string())?;

        let working_directory = if payload.get("workingDirectory").is_some() {
            let wd = payload
                .get("workingDirectory")
                .and_then(|v| v.as_str());
            Some(
                resolve_working_directory(&project_path, is_workspace, &folders, wd)
                    .map_err(|e| e.to_string())?,
            )
        } else {
            None
        };

        let preview_url = if payload.get("previewUrl").is_some() {
            let value = payload
                .get("previewUrl")
                .and_then(|v| v.as_str())
                .map(|s| {
                    let t = s.trim();
                    if t.is_empty() {
                        None
                    } else {
                        Some(t.to_string())
                    }
                })
                .unwrap_or(None);
            Some(value)
        } else {
            None
        };

        let action = update_project_action(
            conn,
            id,
            UpdateProjectAction {
                name: payload.get("name").and_then(|v| v.as_str()).map(str::to_string),
                command: payload
                    .get("command")
                    .and_then(|v| v.as_str())
                    .map(str::to_string),
                preview_url,
                working_directory,
                run_on_startup: payload.get("runOnStartup").and_then(|v| v.as_bool()),
                run_on_close: payload.get("runOnClose").and_then(|v| v.as_bool()),
                is_long_running: payload.get("isLongRunning").and_then(|v| v.as_bool()),
            },
        )
        .map_err(|e| e.to_string())?;

        Ok(Some(json!({ "action": action_to_json(&action, None) })))
    })
}

fn cmd_delete(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let project_id = message
        .get("projectId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "projectId is required.".to_string())?;
    let action_id = message
        .get("actionId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "actionId is required.".to_string())?;
    if state.processes.is_action_running(project_id, action_id) {
        let _ = state.processes.stop_action(project_id, action_id);
    }
    with_conn(state, |conn| {
        delete_project_action(conn, action_id).map_err(|e| e.to_string())?;
        Ok(None)
    })
}

fn cmd_run(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let (project_path, is_workspace, folders) = project_ctx(message)?;
    let action_id = message
        .get("actionId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "actionId is required.".to_string())?;

    with_conn(state, |conn| {
        let action = get_project_action_by_id(conn, action_id)
            .map_err(|e| e.to_string())?
            .ok_or_else(|| "Action not found.".to_string())?;
        let cwd = action_cwd(conn, &action, &project_path, is_workspace, &folders)
            .map_err(|e| e.to_string())?;
        state
            .processes
            .run_action(
                action.project_id,
                action.id,
                &action.command,
                std::path::Path::new(&cwd),
                action.is_long_running,
                action.preview_url.clone(),
            )
            .map_err(|e| e.to_string())?;
        Ok(Some(json!({
            "actionId": action.id,
            "status": "running",
            "previewUrl": action.preview_url,
        })))
    })
}

fn cmd_stop(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let project_id = message
        .get("projectId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "projectId is required.".to_string())?;
    let action_id = message
        .get("actionId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "actionId is required.".to_string())?;
    state.processes.stop_action(project_id, action_id)?;
    Ok(None)
}

type PreparedHook = (ProjectAction, Result<String, String>);

fn project_hooks(
    state: &AppState,
    message: &Value,
    closing: bool,
) -> Result<(i64, Vec<PreparedHook>), String> {
    let (project_path, is_workspace, folders) = project_ctx(message)?;
    let project_id = message["projectId"]
        .as_i64()
        .ok_or("projectId is required.")?;
    let hooks = with_conn(state, |conn| {
        let actions = if closing {
            list_close_project_actions(conn, project_id)
        } else {
            list_startup_project_actions(conn, project_id)
        }
        .map_err(|e| e.to_string())?;
        Ok(actions
            .into_iter()
            .map(|action| {
                let cwd = action_cwd(conn, &action, &project_path, is_workspace, &folders)
                    .map_err(|e| e.to_string());
                (action, cwd)
            })
            .collect())
    })?;
    Ok((project_id, hooks))
}

fn cmd_run_startup(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let (project_id, actions) = project_hooks(state, message, false)?;
    let mut started = Vec::new();
    let mut results = Vec::new();
    for (action, cwd) in actions {
        if state.processes.is_action_running(project_id, action.id) {
            results.push(json!({"actionId":action.id,"name":action.name,"success":true,"alreadyRunning":true}));
            continue;
        }
        let result = match cwd {
            Ok(cwd) => state.processes.run_action(
                project_id,
                action.id,
                &action.command,
                std::path::Path::new(&cwd),
                action.is_long_running,
                action.preview_url.clone(),
            ),
            Err(error) => {
                state
                    .processes
                    .note_startup_failure(project_id, action.id, &error);
                Err(error)
            }
        };
        if result.is_ok() {
            started.push(json!({"actionId":action.id,"previewUrl":action.preview_url}));
        }
        results.push(json!({"actionId":action.id,"name":action.name,"success":result.is_ok(),"error":result.err()}));
    }
    let failed = results
        .iter()
        .filter(|result| result["success"] == false)
        .count();
    Ok(Some(
        json!({"started":started,"results":results,"failedCount":failed}),
    ))
}

fn cmd_stop_all(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let project_id = message
        .get("projectId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "projectId is required.".to_string())?;
    let stopped = state.processes.stop_all_for_project(project_id);
    Ok(Some(json!({ "stoppedCount": stopped })))
}

fn cmd_run_close(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    // Snapshot the hooks without retaining the database lock during execution.
    // Every hook gets its own result: a bad folder or command cannot skip later hooks.
    let (project_id, actions) = project_hooks(state, message, true)?;
    let mut results = Vec::new();
    for (action, cwd) in actions {
        let result = match cwd {
            Ok(cwd) => {
                // A hook may also have run on open or been started manually. Give
                // it a fresh close run instead of failing with "already running".
                if state.processes.is_action_running(project_id, action.id) {
                    let _ = state.processes.stop_action(project_id, action.id);
                }
                state.processes.run_action_and_wait(
                    project_id,
                    action.id,
                    &action.command,
                    std::path::Path::new(&cwd),
                    action.preview_url.clone(),
                    std::time::Duration::from_secs(300),
                )
            }
            Err(error) => {
                state
                    .processes
                    .note_startup_failure(project_id, action.id, &error);
                Err(error)
            }
        };
        results.push(json!({"actionId":action.id,"name":action.name,"success":result.is_ok(),"error":result.err()}));
    }
    let failed = results
        .iter()
        .filter(|result| result["success"] == false)
        .count();
    // Remaining dev servers stay alive until the UI receives this reply and
    // requests stopAll for this project. Other projects are unaffected.
    Ok(Some(json!({"results":results,"failedCount":failed})))
}

fn cmd_get_logs(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let project_id = message
        .get("projectId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "projectId is required.".to_string())?;
    let action_id = message
        .get("actionId")
        .and_then(|v| v.as_i64())
        .ok_or_else(|| "actionId is required.".to_string())?;
    let (output, is_running) = state.processes.get_action_output(project_id, action_id);
    Ok(Some(json!({ "output": output, "isRunning": is_running })))
}

fn cmd_voice_session(state: &Arc<AppState>, message: &Value) -> Result<Option<Value>, String> {
    let active = message
        .get("active")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    state.processes.set_voice_session_active(active);
    Ok(None)
}

fn reply(
    stdout: &Arc<Mutex<std::io::Stdout>>,
    id: &str,
    ok: bool,
    data: Option<Value>,
    error: Option<String>,
) {
    emit_raw(
        stdout,
        &json!({
            "kind": "reply",
            "id": id,
            "ok": ok,
            "data": data,
            "error": error,
        }),
    );
}

fn emit_raw(stdout: &Arc<Mutex<std::io::Stdout>>, value: &Value) {
    if let Ok(line) = serde_json::to_string(value) {
        if let Ok(mut out) = stdout.lock() {
            let _ = writeln!(out, "{line}");
            let _ = out.flush();
        }
    }
}
