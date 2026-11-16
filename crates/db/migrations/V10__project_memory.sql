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
