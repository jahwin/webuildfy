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
