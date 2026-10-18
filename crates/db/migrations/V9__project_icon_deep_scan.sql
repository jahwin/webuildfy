ALTER TABLE projects ADD COLUMN icon_deep_scan_root_mtime REAL;

UPDATE schema_meta SET schema_version = 9, updated_at = datetime('now') WHERE id = 1;
