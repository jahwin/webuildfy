import Foundation
import SQLite3

struct ProjectNote: Identifiable, Equatable, Sendable {
    let id: Int
    let projectId: Int
    var title: String
    var content: String
    var createdAt: String
    var updatedAt: String
}

enum ProjectNoteStore {
    static func fetch(databaseURL: URL, projectId: Int) throws -> [ProjectNote] {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = """
            SELECT id, project_id, title, content, created_at, updated_at
            FROM project_notes
            WHERE project_id = ?
            ORDER BY updated_at DESC, created_at DESC;
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(projectId))

            var notes: [ProjectNote] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                notes.append(
                    ProjectNote(
                        id: Int(sqlite3_column_int64(statement, 0)),
                        projectId: Int(sqlite3_column_int64(statement, 1)),
                        title: SQLiteHelpers.stringColumn(statement, index: 2) ?? "",
                        content: SQLiteHelpers.stringColumn(statement, index: 3) ?? "",
                        createdAt: SQLiteHelpers.stringColumn(statement, index: 4) ?? "",
                        updatedAt: SQLiteHelpers.stringColumn(statement, index: 5) ?? ""
                    )
                )
            }
            return notes
        }
    }

    static func update(databaseURL: URL, projectId: Int, id: Int, title: String, content: String) throws {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedContent.isEmpty else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Title and content are required.")
        }

        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = """
            UPDATE project_notes
            SET title = ?, content = ?, updated_at = datetime('now')
            WHERE id = ? AND project_id = ?;
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            SQLiteHelpers.bindText(statement, index: 1, value: String(trimmedTitle.prefix(80)))
            SQLiteHelpers.bindText(statement, index: 2, value: trimmedContent)
            sqlite3_bind_int64(statement, 3, Int64(id))
            sqlite3_bind_int64(statement, 4, Int64(projectId))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            guard sqlite3_changes(database) > 0 else {
                throw SettingsKeyValueStore.StoreError.queryFailed("Project note not found.")
            }
        }
    }

    static func delete(databaseURL: URL, projectId: Int, id: Int) throws {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = "DELETE FROM project_notes WHERE id = ? AND project_id = ?;"
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(id))
            sqlite3_bind_int64(statement, 2, Int64(projectId))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
        }
    }

    static func create(databaseURL: URL, projectId: Int, title: String, content: String) throws {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        var database: OpaquePointer?
        let path = databaseURL.path(percentEncoded: false)
        guard sqlite3_open(path, &database) == SQLITE_OK, let database else {
            throw SettingsKeyValueStore.StoreError.openFailed
        }
        defer { sqlite3_close(database) }
        sqlite3_exec(database, "PRAGMA foreign_keys = ON;", nil, nil, nil)

        var statement: OpaquePointer?
        let sql = """
        INSERT INTO project_notes (project_id, title, content)
        VALUES (?, ?, ?);
        """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(projectId))
        SQLiteHelpers.bindText(statement, index: 2, value: String(trimmedTitle.prefix(80)))
        SQLiteHelpers.bindText(statement, index: 3, value: trimmedContent)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
    }

    private static func withDatabase<T>(_ databaseURL: URL, _ work: (OpaquePointer) throws -> T) throws -> T {
        var database: OpaquePointer?
        let path = databaseURL.path(percentEncoded: false)
        guard sqlite3_open(path, &database) == SQLITE_OK, let database else {
            throw SettingsKeyValueStore.StoreError.openFailed
        }
        defer { sqlite3_close(database) }
        sqlite3_exec(database, "PRAGMA foreign_keys = ON;", nil, nil, nil)
        return try work(database)
    }
}
