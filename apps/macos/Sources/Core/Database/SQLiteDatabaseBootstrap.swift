import Foundation
import SQLite3

enum SQLiteDatabaseBootstrap {
    static func bootstrap(at url: URL) throws {
        var database: OpaquePointer?
        let path = url.path(percentEncoded: false)

        let openResult = sqlite3_open(path, &database)
        guard openResult == SQLITE_OK, let database else {
            throw DatabaseBootstrapError.bootstrap(sqliteMessage(for: database, code: openResult))
        }
        defer { sqlite3_close(database) }

        try exec("PRAGMA foreign_keys = ON;", on: database)
        try exec(DatabaseMigrations.v1Init, on: database)
        try exec(DatabaseMigrations.v2Spaces, on: database)
        try applyV3ProjectFields(on: database)
        try applyV4WorkspacesAndSummaries(on: database)
        try exec(DatabaseMigrations.v5PreviewBookmarks, on: database)
        try applyV6ProjectActionFields(on: database)
        try exec(DatabaseMigrations.v7ProjectSkills, on: database)
        try applyV8ProjectIcons(on: database)
        try applyV9ProjectIconDeepScan(on: database)
        try exec(DatabaseMigrations.v10ProjectMemory, on: database)
    }

    private static func applyV9ProjectIconDeepScan(on database: OpaquePointer?) throws {
        let statements = [
            "ALTER TABLE projects ADD COLUMN icon_deep_scan_root_mtime REAL;",
            """
            UPDATE schema_meta SET schema_version = 9, updated_at = datetime('now') WHERE id = 1;
            """,
        ]

        for sql in statements {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
            if result != SQLITE_OK {
                let message = errorMessage.map { String(cString: $0) } ?? ""
                if let errorMessage { sqlite3_free(errorMessage) }
                if message.contains("duplicate column") {
                    continue
                }
                throw DatabaseBootstrapError.bootstrap(message.isEmpty ? "Migration V9 failed." : message)
            }
        }
    }

    private static func applyV8ProjectIcons(on database: OpaquePointer?) throws {
        let statements = [
            "ALTER TABLE projects ADD COLUMN icon_path TEXT;",
            "ALTER TABLE projects ADD COLUMN icon_source_path TEXT;",
            "ALTER TABLE projects ADD COLUMN icon_source_mtime REAL;",
            """
            UPDATE schema_meta SET schema_version = 8, updated_at = datetime('now') WHERE id = 1;
            """,
        ]

        for sql in statements {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
            if result != SQLITE_OK {
                let message = errorMessage.map { String(cString: $0) } ?? ""
                if let errorMessage { sqlite3_free(errorMessage) }
                if message.contains("duplicate column") {
                    continue
                }
                throw DatabaseBootstrapError.bootstrap(message.isEmpty ? "Migration V8 failed." : message)
            }
        }
    }

    private static func applyV6ProjectActionFields(on database: OpaquePointer?) throws {
        let statements = [
            "ALTER TABLE project_actions ADD COLUMN preview_url TEXT;",
            "ALTER TABLE project_actions ADD COLUMN working_directory TEXT;",
            "ALTER TABLE project_actions ADD COLUMN run_on_startup INTEGER NOT NULL DEFAULT 0;",
            "ALTER TABLE project_actions ADD COLUMN run_on_close INTEGER NOT NULL DEFAULT 0;",
            "ALTER TABLE project_actions ADD COLUMN is_long_running INTEGER NOT NULL DEFAULT 1;",
            "ALTER TABLE project_actions ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0;",
            "UPDATE project_actions SET sort_order = id WHERE sort_order = 0;",
            """
            UPDATE schema_meta SET schema_version = 6, updated_at = datetime('now') WHERE id = 1;
            """,
        ]

        for sql in statements {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
            if result != SQLITE_OK {
                let message = errorMessage.map { String(cString: $0) } ?? ""
                if let errorMessage { sqlite3_free(errorMessage) }
                if message.contains("duplicate column") {
                    continue
                }
                throw DatabaseBootstrapError.bootstrap(message.isEmpty ? "Migration V6 failed." : message)
            }
        }
    }

    /// Idempotent V3 alters (safe when columns/index already exist).
    private static func applyV3ProjectFields(on database: OpaquePointer?) throws {
        let statements = [
            "ALTER TABLE projects ADD COLUMN display_name TEXT;",
            "ALTER TABLE projects ADD COLUMN is_pinned INTEGER NOT NULL DEFAULT 0;",
            "ALTER TABLE projects ADD COLUMN last_opened_at TEXT;",
            "ALTER TABLE projects ADD COLUMN project_type TEXT;",
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_projects_path ON projects(path);",
            """
            UPDATE schema_meta SET schema_version = 3, updated_at = datetime('now') WHERE id = 1;
            """,
        ]

        for sql in statements {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
            if result != SQLITE_OK {
                let message = errorMessage.map { String(cString: $0) } ?? ""
                if let errorMessage { sqlite3_free(errorMessage) }
                if message.contains("duplicate column") {
                    continue
                }
                throw DatabaseBootstrapError.bootstrap(message.isEmpty ? "Migration V3 failed." : message)
            }
        }
    }

    private static func applyV4WorkspacesAndSummaries(on database: OpaquePointer?) throws {
        let statements = [
            """
            CREATE TABLE IF NOT EXISTS workspaces (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT,
                created_at TEXT NOT NULL DEFAULT (datetime('now'))
            );
            """,
            "ALTER TABLE projects ADD COLUMN download_folder_paths TEXT;",
            "ALTER TABLE projects ADD COLUMN last_activity_at TEXT;",
            """
            CREATE TABLE IF NOT EXISTS project_notes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                title TEXT NOT NULL,
                content TEXT NOT NULL DEFAULT '',
                created_at TEXT NOT NULL DEFAULT (datetime('now')),
                updated_at TEXT NOT NULL DEFAULT (datetime('now'))
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS project_actions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                name TEXT NOT NULL,
                command TEXT NOT NULL DEFAULT '',
                created_at TEXT NOT NULL DEFAULT (datetime('now'))
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_project_notes_project_id ON project_notes(project_id);",
            "CREATE INDEX IF NOT EXISTS idx_project_actions_project_id ON project_actions(project_id);",
            """
            UPDATE schema_meta SET schema_version = 4, updated_at = datetime('now') WHERE id = 1;
            """,
        ]

        for sql in statements {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
            if result != SQLITE_OK {
                let message = errorMessage.map { String(cString: $0) } ?? ""
                if let errorMessage { sqlite3_free(errorMessage) }
                if message.contains("duplicate column") {
                    continue
                }
                throw DatabaseBootstrapError.bootstrap(message.isEmpty ? "Migration V4 failed." : message)
            }
        }
    }

    private static func exec(_ sql: String, on database: OpaquePointer?) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? sqliteMessage(for: database, code: result)
            if let errorMessage {
                sqlite3_free(errorMessage)
            }
            throw DatabaseBootstrapError.bootstrap(message)
        }
    }

    private static func sqliteMessage(for database: OpaquePointer?, code: Int32) -> String {
        if let database, let message = sqlite3_errmsg(database) {
            return String(cString: message)
        }
        return "SQLite error (code \(code))."
    }
}
