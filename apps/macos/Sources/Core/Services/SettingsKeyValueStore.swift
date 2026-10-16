import Foundation
import SQLite3

enum SettingsKeyValueStore {
    enum StoreError: LocalizedError {
        case openFailed
        case queryFailed(String)

        var errorDescription: String? {
            switch self {
            case .openFailed: "Could not open the database."
            case .queryFailed(let message): message
            }
        }
    }

    static func readValue(databaseURL: URL, key: String) throws -> String? {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = "SELECT value FROM app_settings WHERE key = ? LIMIT 1;"
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            SQLiteHelpers.bindText(statement, index: 1, value: key)

            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return SQLiteHelpers.stringColumn(statement, index: 0)
        }
    }

    static func writeValue(databaseURL: URL, key: String, value: String) throws {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = """
            INSERT INTO app_settings (key, value, updated_at)
            VALUES (?, ?, datetime('now'))
            ON CONFLICT(key) DO UPDATE SET
                value = excluded.value,
                updated_at = datetime('now');
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            SQLiteHelpers.bindText(statement, index: 1, value: key)
            SQLiteHelpers.bindText(statement, index: 2, value: value)

            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
        }
    }

    private static func withDatabase<T>(_ databaseURL: URL, _ work: (OpaquePointer) throws -> T) throws -> T {
        var database: OpaquePointer?
        let path = databaseURL.path(percentEncoded: false)
        guard sqlite3_open(path, &database) == SQLITE_OK, let database else {
            throw StoreError.openFailed
        }
        defer { sqlite3_close(database) }
        return try work(database)
    }
}
