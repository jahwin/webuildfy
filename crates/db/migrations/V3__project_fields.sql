ALTER TABLE projects ADD COLUMN display_name TEXT;
ALTER TABLE projects ADD COLUMN is_pinned INTEGER NOT NULL DEFAULT 0;
ALTER TABLE projects ADD COLUMN last_opened_at TEXT;
ALTER TABLE projects ADD COLUMN project_type TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_projects_path ON projects(path);

UPDATE schema_meta SET schema_version = 3, updated_at = datetime('now') WHERE id = 1;
