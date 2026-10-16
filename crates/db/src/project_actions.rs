use crate::{DbError, Result};
use rusqlite::{params, Connection, OptionalExtension};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectAction {
    pub id: i64,
    pub project_id: i64,
    pub name: String,
    pub command: String,
    pub preview_url: Option<String>,
    pub working_directory: Option<String>,
    pub run_on_startup: bool,
    pub run_on_close: bool,
    pub is_long_running: bool,
    pub sort_order: i32,
    pub created_at: String,
}

#[derive(Debug, Clone, Default)]
pub struct CreateProjectAction {
    pub project_id: i64,
    pub name: String,
    pub command: String,
    pub preview_url: Option<String>,
    pub working_directory: Option<String>,
    pub run_on_startup: bool,
    pub run_on_close: bool,
    pub is_long_running: bool,
}

#[derive(Debug, Clone, Default)]
pub struct UpdateProjectAction {
    pub name: Option<String>,
    pub command: Option<String>,
    pub preview_url: Option<Option<String>>,
    pub working_directory: Option<Option<String>>,
    pub run_on_startup: Option<bool>,
    pub run_on_close: Option<bool>,
    pub is_long_running: Option<bool>,
}

fn row_to_action(row: &rusqlite::Row<'_>) -> rusqlite::Result<ProjectAction> {
    Ok(ProjectAction {
        id: row.get(0)?,
        project_id: row.get(1)?,
        name: row.get(2)?,
        command: row.get(3)?,
        preview_url: row.get(4)?,
        working_directory: row.get(5)?,
        run_on_startup: row.get::<_, i32>(6)? != 0,
        run_on_close: row.get::<_, i32>(7)? != 0,
        is_long_running: row.get::<_, i32>(8)? != 0,
        sort_order: row.get(9)?,
        created_at: row.get(10)?,
    })
}

const SELECT_COLS: &str = "id, project_id, name, command, preview_url, working_directory, \
    run_on_startup, run_on_close, is_long_running, sort_order, created_at";

pub fn list_by_project(conn: &Connection, project_id: i64) -> Result<Vec<ProjectAction>> {
    let sql = format!(
        "SELECT {SELECT_COLS} FROM project_actions WHERE project_id = ?1 \
         ORDER BY sort_order ASC, created_at ASC, id ASC;"
    );
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map([project_id], row_to_action)?;
    rows.collect::<rusqlite::Result<Vec<_>>>()
        .map_err(DbError::from)
}

pub fn get_by_id(conn: &Connection, id: i64) -> Result<Option<ProjectAction>> {
    let sql = format!("SELECT {SELECT_COLS} FROM project_actions WHERE id = ?1;");
    conn.query_row(&sql, [id], row_to_action)
        .optional()
        .map_err(DbError::from)
}

pub fn list_startup(conn: &Connection, project_id: i64) -> Result<Vec<ProjectAction>> {
    let sql = format!(
        "SELECT {SELECT_COLS} FROM project_actions \
         WHERE project_id = ?1 AND run_on_startup = 1 \
         ORDER BY sort_order ASC, created_at ASC, id ASC;"
    );
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map([project_id], row_to_action)?;
    rows.collect::<rusqlite::Result<Vec<_>>>()
        .map_err(DbError::from)
}

pub fn list_close(conn: &Connection, project_id: i64) -> Result<Vec<ProjectAction>> {
    let sql = format!(
        "SELECT {SELECT_COLS} FROM project_actions \
         WHERE project_id = ?1 AND run_on_close = 1 \
         ORDER BY sort_order ASC, created_at ASC, id ASC;"
    );
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map([project_id], row_to_action)?;
    rows.collect::<rusqlite::Result<Vec<_>>>()
        .map_err(DbError::from)
}

pub fn resolve_working_directory(
    project_path: &str,
    is_workspace: bool,
    workspace_folder_paths: &[String],
    working_directory: Option<&str>,
) -> Result<Option<String>> {
    if !is_workspace {
        if let Some(dir) = working_directory {
            let trimmed = dir.trim();
            if !trimmed.is_empty() && trimmed != project_path {
                return Err(DbError::Message(
                    "Invalid working directory for this project.".into(),
                ));
            }
        }
        return Ok(None);
    }

    let allowed: Vec<String> = if workspace_folder_paths.is_empty() {
        vec![project_path.to_string()]
    } else {
        workspace_folder_paths.to_vec()
    };

    let selected = working_directory
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(project_path);

    if !allowed.iter().any(|p| p == selected) {
        return Err(DbError::Message(
            "Select a workspace folder for this action.".into(),
        ));
    }

    Ok(Some(selected.to_string()))
}

pub fn create(conn: &Connection, input: CreateProjectAction) -> Result<ProjectAction> {
    let name = input.name.trim();
    let command = input.command.trim();
    if input.project_id <= 0 || name.is_empty() || command.is_empty() {
        return Err(DbError::Message(
            "Project, name, and command are required.".into(),
        ));
    }

    let max_sort: i32 = conn.query_row(
        "SELECT COALESCE(MAX(sort_order), -1) FROM project_actions WHERE project_id = ?1;",
        [input.project_id],
        |row| row.get(0),
    )?;

    conn.execute(
        "INSERT INTO project_actions (
            project_id, name, command, preview_url, working_directory,
            run_on_startup, run_on_close, is_long_running, sort_order
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9);",
        params![
            input.project_id,
            name,
            command,
            input
                .preview_url
                .as_ref()
                .map(|s| s.trim())
                .filter(|s| !s.is_empty()),
            input.working_directory,
            i32::from(input.run_on_startup),
            i32::from(input.run_on_close),
            i32::from(input.is_long_running),
            max_sort + 1,
        ],
    )?;

    let id = conn.last_insert_rowid();
    get_by_id(conn, id)?.ok_or_else(|| DbError::Message("Failed to load created action.".into()))
}

pub fn update(conn: &Connection, id: i64, patch: UpdateProjectAction) -> Result<ProjectAction> {
    let existing = get_by_id(conn, id)?.ok_or_else(|| DbError::Message("Action not found.".into()))?;

    let name = patch.name.as_ref().map(|s| s.trim().to_string()).unwrap_or(existing.name);
    let command = patch
        .command
        .as_ref()
        .map(|s| s.trim().to_string())
        .unwrap_or(existing.command);
    let preview_url = match patch.preview_url {
        Some(opt) => opt.and_then(|s| {
            let t = s.trim().to_string();
            if t.is_empty() { None } else { Some(t) }
        }),
        None => existing.preview_url,
    };
    let working_directory = match patch.working_directory {
        Some(opt) => opt,
        None => existing.working_directory,
    };
    let run_on_startup = patch.run_on_startup.unwrap_or(existing.run_on_startup);
    let run_on_close = patch.run_on_close.unwrap_or(existing.run_on_close);
    let is_long_running = patch.is_long_running.unwrap_or(existing.is_long_running);

    conn.execute(
        "UPDATE project_actions SET
            name = ?1, command = ?2, preview_url = ?3, working_directory = ?4,
            run_on_startup = ?5, run_on_close = ?6, is_long_running = ?7
         WHERE id = ?8;",
        params![
            name,
            command,
            preview_url,
            working_directory,
            i32::from(run_on_startup),
            i32::from(run_on_close),
            i32::from(is_long_running),
            id,
        ],
    )?;

    get_by_id(conn, id)?.ok_or_else(|| DbError::Message("Failed to load updated action.".into()))
}

pub fn delete(conn: &Connection, id: i64) -> Result<()> {
    let changed = conn.execute("DELETE FROM project_actions WHERE id = ?1;", [id])?;
    if changed == 0 {
        return Err(DbError::Message("Action not found.".into()));
    }
    Ok(())
}

pub fn project_path(conn: &Connection, project_id: i64) -> Result<Option<String>> {
    conn.query_row(
        "SELECT path FROM projects WHERE id = ?1;",
        [project_id],
        |row| row.get(0),
    )
    .optional()
    .map_err(DbError::from)
}

pub fn action_cwd(
    _conn: &Connection,
    action: &ProjectAction,
    project_path: &str,
    is_workspace: bool,
    workspace_folder_paths: &[String],
) -> Result<String> {
    if let Some(dir) = action.working_directory.as_deref() {
        if !dir.is_empty() {
            return Ok(dir.to_string());
        }
    }
    if !project_path.is_empty() {
        return Ok(project_path.to_string());
    }
    let _ = resolve_working_directory(project_path, is_workspace, workspace_folder_paths, None)?;
    Err(DbError::Message("Project not found.".into()))
}
