ALTER TABLE project_actions ADD COLUMN preview_url TEXT;
ALTER TABLE project_actions ADD COLUMN working_directory TEXT;
ALTER TABLE project_actions ADD COLUMN run_on_startup INTEGER NOT NULL DEFAULT 0;
ALTER TABLE project_actions ADD COLUMN run_on_close INTEGER NOT NULL DEFAULT 0;
ALTER TABLE project_actions ADD COLUMN is_long_running INTEGER NOT NULL DEFAULT 1;
ALTER TABLE project_actions ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0;

UPDATE project_actions SET sort_order = id WHERE sort_order = 0;

UPDATE schema_meta SET schema_version = 6, updated_at = datetime('now') WHERE id = 1;
