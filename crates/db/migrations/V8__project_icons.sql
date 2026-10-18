ALTER TABLE projects ADD COLUMN icon_path TEXT;
ALTER TABLE projects ADD COLUMN icon_source_path TEXT;
ALTER TABLE projects ADD COLUMN icon_source_mtime REAL;

UPDATE schema_meta SET schema_version = 8, updated_at = datetime('now') WHERE id = 1;
