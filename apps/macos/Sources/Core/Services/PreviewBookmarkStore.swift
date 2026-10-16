import Foundation
import SQLite3

struct PreviewBookmark: Identifiable, Equatable {
    let id: Int
    let projectId: Int
    var url: String
    var label: String
    var sortOrder: Int
}

enum PreviewBookmarkStore {
    static func fetch(databaseURL: URL, projectId: Int) throws -> [PreviewBookmark] {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = """
            SELECT id, project_id, url, label, sort_order
            FROM project_preview_bookmarks
            WHERE project_id = ?
            ORDER BY sort_order ASC, id ASC;
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(projectId))

            var bookmarks: [PreviewBookmark] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                bookmarks.append(
                    PreviewBookmark(
                        id: Int(sqlite3_column_int64(statement, 0)),
                        projectId: Int(sqlite3_column_int64(statement, 1)),
                        url: SQLiteHelpers.stringColumn(statement, index: 2) ?? "",
                        label: SQLiteHelpers.stringColumn(statement, index: 3) ?? "",
                        sortOrder: Int(sqlite3_column_int64(statement, 4))
                    )
                )
            }
            return bookmarks
        }
    }

    static func create(databaseURL: URL, projectId: Int, url: String, label: String) throws -> PreviewBookmark {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, !trimmedLabel.isEmpty else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Project, URL, and label are required.")
        }

        return try withDatabase(databaseURL) { database in
            var maxStatement: OpaquePointer?
            let maxSQL = "SELECT COALESCE(MAX(sort_order), -1) FROM project_preview_bookmarks WHERE project_id = ?;"
            guard sqlite3_prepare_v2(database, maxSQL, -1, &maxStatement, nil) == SQLITE_OK, let maxStatement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            sqlite3_bind_int64(maxStatement, 1, Int64(projectId))
            var nextSort = 0
            if sqlite3_step(maxStatement) == SQLITE_ROW {
                nextSort = Int(sqlite3_column_int64(maxStatement, 0)) + 1
            }
            sqlite3_finalize(maxStatement)

            var statement: OpaquePointer?
            let sql = """
            INSERT INTO project_preview_bookmarks (project_id, url, label, sort_order)
            VALUES (?, ?, ?, ?);
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(projectId))
            SQLiteHelpers.bindText(statement, index: 2, value: trimmedURL)
            SQLiteHelpers.bindText(statement, index: 3, value: trimmedLabel)
            sqlite3_bind_int64(statement, 4, Int64(nextSort))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }

            return PreviewBookmark(
                id: Int(sqlite3_last_insert_rowid(database)),
                projectId: projectId,
                url: trimmedURL,
                label: trimmedLabel,
                sortOrder: nextSort
            )
        }
    }

    static func update(databaseURL: URL, id: Int, url: String?, label: String?) throws {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = """
            UPDATE project_preview_bookmarks
            SET url = COALESCE(?, url),
                label = COALESCE(?, label)
            WHERE id = ?;
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            SQLiteHelpers.bindText(statement, index: 1, value: url)
            SQLiteHelpers.bindText(statement, index: 2, value: label)
            sqlite3_bind_int64(statement, 3, Int64(id))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
        }
    }

    static func delete(databaseURL: URL, id: Int) throws {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = "DELETE FROM project_preview_bookmarks WHERE id = ?;"
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(id))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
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
