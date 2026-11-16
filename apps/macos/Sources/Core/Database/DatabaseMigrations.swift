import Foundation

enum DatabaseMigrations {
    /// Keep in sync with `crates/db/migrations/V1__init.sql`.
    static let v1Init = """
    CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS schema_meta (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        product TEXT NOT NULL DEFAULT 'webuildfy-macos',
        schema_version INTEGER NOT NULL DEFAULT 1,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    INSERT OR IGNORE INTO schema_meta (id, product, schema_version)
    VALUES (1, 'webuildfy-macos', 1);
    """

    /// Keep in sync with `crates/db/migrations/V2__spaces.sql`.
    static let v2Spaces = """
    CREATE TABLE IF NOT EXISTS spaces (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        image_path TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS projects (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        space_id INTEGER REFERENCES spaces(id) ON DELETE SET NULL,
        workspace_id INTEGER,
        name TEXT NOT NULL DEFAULT '',
        path TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE INDEX IF NOT EXISTS idx_projects_space_id ON projects(space_id);

    UPDATE schema_meta SET schema_version = 2, updated_at = datetime('now') WHERE id = 1;
    """

    /// Keep in sync with `crates/db/migrations/V3__project_fields.sql`.
    static let v3ProjectFields = """
    ALTER TABLE projects ADD COLUMN display_name TEXT;
    ALTER TABLE projects ADD COLUMN is_pinned INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE projects ADD COLUMN last_opened_at TEXT;
    ALTER TABLE projects ADD COLUMN project_type TEXT;

    CREATE UNIQUE INDEX IF NOT EXISTS idx_projects_path ON projects(path);

    UPDATE schema_meta SET schema_version = 3, updated_at = datetime('now') WHERE id = 1;
    """

    /// Keep in sync with `crates/db/migrations/V4__workspaces_and_summaries.sql`.
    static let v4WorkspacesAndSummaries = """
    CREATE TABLE IF NOT EXISTS workspaces (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    ALTER TABLE projects ADD COLUMN download_folder_paths TEXT;
    ALTER TABLE projects ADD COLUMN last_activity_at TEXT;

    CREATE TABLE IF NOT EXISTS project_notes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        content TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS project_actions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        command TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE INDEX IF NOT EXISTS idx_project_notes_project_id ON project_notes(project_id);
    CREATE INDEX IF NOT EXISTS idx_project_actions_project_id ON project_actions(project_id);

    UPDATE schema_meta SET schema_version = 4, updated_at = datetime('now') WHERE id = 1;
    """

    /// Keep in sync with `crates/db/migrations/V5__preview_bookmarks.sql`.
    static let v5PreviewBookmarks = """
    CREATE TABLE IF NOT EXISTS project_preview_bookmarks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        url TEXT NOT NULL,
        label TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE INDEX IF NOT EXISTS idx_project_preview_bookmarks_project_id
        ON project_preview_bookmarks(project_id);

    UPDATE schema_meta SET schema_version = 5, updated_at = datetime('now') WHERE id = 1;
    """

    /// Keep in sync with `crates/db/migrations/V6__project_action_fields.sql`.
    static let v6ProjectActionFields = """
    ALTER TABLE project_actions ADD COLUMN preview_url TEXT;
    ALTER TABLE project_actions ADD COLUMN working_directory TEXT;
    ALTER TABLE project_actions ADD COLUMN run_on_startup INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE project_actions ADD COLUMN run_on_close INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE project_actions ADD COLUMN is_long_running INTEGER NOT NULL DEFAULT 1;
    ALTER TABLE project_actions ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0;

    UPDATE project_actions SET sort_order = id WHERE sort_order = 0;

    UPDATE schema_meta SET schema_version = 6, updated_at = datetime('now') WHERE id = 1;
    """

    /// Keep in sync with `crates/db/migrations/V7__project_skills.sql`.
    static let v7ProjectSkills = """
    CREATE TABLE IF NOT EXISTS project_skills (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        content TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE INDEX IF NOT EXISTS idx_project_skills_project_id ON project_skills(project_id);
    CREATE UNIQUE INDEX IF NOT EXISTS idx_project_skills_project_id_name ON project_skills(project_id, name);

    UPDATE schema_meta SET schema_version = 7, updated_at = datetime('now') WHERE id = 1;
    """

    /// Keep in sync with `crates/db/migrations/V10__project_memory.sql`.
    static let v10ProjectMemory = """
    CREATE TABLE IF NOT EXISTS project_memory (
        project_id INTEGER PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
        summary TEXT NOT NULL DEFAULT '',
        learned_through INTEGER NOT NULL DEFAULT 0,
        revision INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS project_memory_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        detail TEXT NOT NULL,
        route TEXT NOT NULL DEFAULT '',
        run_id TEXT NOT NULL DEFAULT '',
        event_key TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        UNIQUE(project_id, event_key)
    );

    CREATE INDEX IF NOT EXISTS idx_project_memory_events_project
        ON project_memory_events(project_id, id);
    CREATE INDEX IF NOT EXISTS idx_project_memory_events_route
        ON project_memory_events(project_id, route, id);
    CREATE INDEX IF NOT EXISTS idx_project_memory_events_kind
        ON project_memory_events(project_id, kind, id);

    UPDATE schema_meta SET schema_version = 10, updated_at = datetime('now') WHERE id = 1;
    """
}
