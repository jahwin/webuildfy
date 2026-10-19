mod error;
mod path;
pub mod project_actions;
pub mod project_export;

pub use error::{DbError, Result};
pub use path::default_database_path;
pub use project_actions::{
    action_cwd, create as create_project_action, delete as delete_project_action,
    get_by_id as get_project_action_by_id, list_by_project as list_project_actions,
    list_close as list_close_project_actions, list_startup as list_startup_project_actions,
    project_path as project_path_by_id, resolve_working_directory, update as update_project_action,
    CreateProjectAction, ProjectAction, UpdateProjectAction,
};

use rusqlite::Connection;
use std::path::{Path, PathBuf};

refinery::embed_migrations!("migrations");

/// Open (or create) the SQLite database at `path`, run pending migrations, and return the path used.
pub fn bootstrap(path: impl AsRef<Path>) -> Result<PathBuf> {
    let path = path.as_ref();
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }

    let mut conn = Connection::open(path)?;
    conn.execute_batch("PRAGMA foreign_keys = ON;")?;
    migrations::runner().run(&mut conn)?;

    Ok(path.to_path_buf())
}

/// Convenience bootstrap using the default Application Support location.
pub fn bootstrap_default() -> Result<PathBuf> {
    bootstrap(default_database_path())
}

const MIN_SCHEMA_VERSION: i64 = 6;

/// Open an existing database without running Refinery migrations.
///
/// The macOS app migrates via Swift; re-running embedded migrations here fails on duplicate columns.
pub fn connect(path: impl AsRef<Path>) -> Result<Connection> {
    let conn = Connection::open(path.as_ref())?;
    conn.execute_batch("PRAGMA foreign_keys = ON;")?;
    ensure_schema_ready(&conn)?;
    Ok(conn)
}

fn ensure_schema_ready(conn: &Connection) -> Result<()> {
    let version: i64 = conn
        .query_row(
            "SELECT schema_version FROM schema_meta WHERE id = 1",
            [],
            |row| row.get(0),
        )
        .map_err(|_| DbError::Message("Database schema is not initialized.".into()))?;
    if version < MIN_SCHEMA_VERSION {
        return Err(DbError::Message(format!(
            "Database schema version {version} is too old. Open Webuildfy once to migrate, then try again."
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_db_path() -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("clock")
            .as_nanos();
        std::env::temp_dir().join(format!("webuildfy-db-test-{nanos}.sqlite"))
    }

    #[test]
    fn bootstrap_runs_migrations() {
        let path = temp_db_path();
        let _ = std::fs::remove_file(&path);

        bootstrap(&path).expect("bootstrap");

        let conn = Connection::open(&path).expect("open");
        let version: i64 = conn
            .query_row("SELECT schema_version FROM schema_meta WHERE id = 1", [], |row| {
                row.get(0)
            })
            .expect("schema_meta row");

        let expected_version = migrations::runner()
            .get_migrations()
            .iter()
            .map(|migration| i64::from(migration.version()))
            .max()
            .expect("embedded migrations");
        assert_eq!(version, expected_version);

        let _ = std::fs::remove_file(path);
    }
}
