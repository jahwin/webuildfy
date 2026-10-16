import Foundation
import SQLite3

enum SpaceStore {
    static func fetchAll(databaseURL: URL) throws -> [Space] {
        try withDatabase(databaseURL) { database in
            try fetchAll(database: database)
        }
    }

    static func fetchById(databaseURL: URL, id: Int) throws -> Space? {
        try withDatabase(databaseURL) { database in
            try fetchById(databaseURL: databaseURL, id: id, database: database)
        }
    }

    fileprivate static func fetchById(
        databaseURL: URL,
        id: Int,
        database: OpaquePointer
    ) throws -> Space? {
        try fetchAll(database: database).first { $0.id == id }
    }

    static func create(databaseURL: URL, name: String, imagePath: String?) throws -> Space {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SpaceStoreError.validation("Space name is required.")
        }

        return try withTransaction(databaseURL) { database in
            var statement: OpaquePointer?
            let insertSQL = """
            INSERT INTO spaces (name) VALUES (?);
            """

            guard sqlite3_prepare_v2(database, insertSQL, -1, &statement, nil) == SQLITE_OK,
                  let statement
            else {
                throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }

            SQLiteHelpers.bindText(statement, index: 1, value: trimmedName)

            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }

            let spaceId = Int(sqlite3_last_insert_rowid(database))

            if let imagePath, let storedPath = try SpaceImageStorage.copyCover(spaceId: spaceId, sourcePath: imagePath) {
                try updateImagePath(database: database, spaceId: spaceId, imagePath: storedPath)
            }

            guard let space = try fetchOne(spaceId: spaceId, database: database) else {
                throw SpaceStoreError.notFound
            }
            return space
        }
    }

    static func update(
        databaseURL: URL,
        spaceId: Int,
        name: String? = nil,
        imagePath: String? = nil,
        removeImage: Bool = false
    ) throws -> Space {
        try withTransaction(databaseURL) { database in
            guard try fetchOne(spaceId: spaceId, database: database) != nil else {
                throw SpaceStoreError.notFound
            }

            if let name {
                let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty else {
                    throw SpaceStoreError.validation("Space name is required.")
                }
                try runUpdate(
                    database: database,
                    sql: """
                    UPDATE spaces
                    SET name = ?, updated_at = datetime('now')
                    WHERE id = ?;
                    """,
                    bind: { statement in
                        SQLiteHelpers.bindText(statement, index: 1, value: trimmedName)
                        sqlite3_bind_int64(statement, 2, Int64(spaceId))
                    }
                )
            }

            if removeImage {
                SpaceImageStorage.removeCoverDirectory(spaceId: spaceId)
                try updateImagePath(database: database, spaceId: spaceId, imagePath: nil)
            } else if let imagePath {
                SpaceImageStorage.removeCoverDirectory(spaceId: spaceId)
                if let storedPath = try SpaceImageStorage.copyCover(spaceId: spaceId, sourcePath: imagePath) {
                    try updateImagePath(database: database, spaceId: spaceId, imagePath: storedPath)
                }
            }

            guard let space = try fetchOne(spaceId: spaceId, database: database) else {
                throw SpaceStoreError.notFound
            }
            return space
        }
    }

    static func delete(databaseURL: URL, spaceId: Int) throws {
        try withTransaction(databaseURL) { database in
            guard try fetchOne(spaceId: spaceId, database: database) != nil else {
                throw SpaceStoreError.notFound
            }

            try runUpdate(
                database: database,
                sql: "UPDATE projects SET space_id = NULL WHERE space_id = ?;",
                bind: { statement in
                    sqlite3_bind_int64(statement, 1, Int64(spaceId))
                }
            )

            try runUpdate(
                database: database,
                sql: "DELETE FROM spaces WHERE id = ?;",
                bind: { statement in
                    sqlite3_bind_int64(statement, 1, Int64(spaceId))
                }
            )

            SpaceImageStorage.removeCoverDirectory(spaceId: spaceId)
        }
    }

    static func assignProject(
        databaseURL: URL,
        projectId: Int,
        spaceId: Int?
    ) throws {
        try withTransaction(databaseURL) { database in
            var statement: OpaquePointer?
            let fetchSQL = "SELECT id, workspace_id FROM projects WHERE id = ? LIMIT 1;"

            guard sqlite3_prepare_v2(database, fetchSQL, -1, &statement, nil) == SQLITE_OK,
                  let statement
            else {
                throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }

            sqlite3_bind_int64(statement, 1, Int64(projectId))

            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw SpaceStoreError.validation("Project not found.")
            }

            let workspaceId = sqlite3_column_type(statement, 1) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_int64(statement, 1))

            if let spaceId {
                guard try fetchOne(spaceId: spaceId, database: database) != nil else {
                    throw SpaceStoreError.validation("Space not found.")
                }
            }

            if let workspaceId {
                try runUpdate(
                    database: database,
                    sql: """
                    UPDATE projects
                    SET space_id = ?
                    WHERE workspace_id = ?;
                    """,
                    bind: { updateStatement in
                        if let spaceId {
                            sqlite3_bind_int64(updateStatement, 1, Int64(spaceId))
                        } else {
                            sqlite3_bind_null(updateStatement, 1)
                        }
                        sqlite3_bind_int64(updateStatement, 2, Int64(workspaceId))
                    }
                )
            } else {
                try runUpdate(
                    database: database,
                    sql: """
                    UPDATE projects
                    SET space_id = ?
                    WHERE id = ?;
                    """,
                    bind: { updateStatement in
                        if let spaceId {
                            sqlite3_bind_int64(updateStatement, 1, Int64(spaceId))
                        } else {
                            sqlite3_bind_null(updateStatement, 1)
                        }
                        sqlite3_bind_int64(updateStatement, 2, Int64(projectId))
                    }
                )
            }
        }
    }

    // MARK: - Private

    private static func withDatabase<T>(
        _ databaseURL: URL,
        _ work: (OpaquePointer) throws -> T
    ) throws -> T {
        var database: OpaquePointer?
        let path = databaseURL.path(percentEncoded: false)

        guard sqlite3_open(path, &database) == SQLITE_OK, let database else {
            throw SpaceStoreError.openFailed
        }
        defer { sqlite3_close(database) }

        return try work(database)
    }

    private static func withTransaction<T>(
        _ databaseURL: URL,
        _ work: (OpaquePointer) throws -> T
    ) throws -> T {
        try withDatabase(databaseURL) { database in
            guard sqlite3_exec(database, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil) == SQLITE_OK else {
                throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }

            do {
                let result = try work(database)
                guard sqlite3_exec(database, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
                    throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
                }
                return result
            } catch {
                _ = sqlite3_exec(database, "ROLLBACK;", nil, nil, nil)
                throw error
            }
        }
    }

    private static func fetchAll(database: OpaquePointer?) throws -> [Space] {
        var statement: OpaquePointer?
        let sql = """
        SELECT id, name, image_path, created_at, updated_at
        FROM spaces
        ORDER BY datetime(created_at) DESC;
        """

        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }

        var spaces: [Space] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let name = SQLiteHelpers.stringColumn(statement, index: 1) ?? ""
            let imagePath = SQLiteHelpers.stringColumn(statement, index: 2)
            let createdAt = SQLiteHelpers.stringColumn(statement, index: 3) ?? ""
            let updatedAt = SQLiteHelpers.stringColumn(statement, index: 4) ?? ""
            let projectCount = try countDisplayProjects(spaceId: id, database: database)

            spaces.append(
                Space(
                    id: id,
                    name: name,
                    imagePath: imagePath,
                    projectCount: projectCount,
                    createdAt: createdAt,
                    updatedAt: updatedAt
                )
            )
        }

        return spaces
    }

    private static func fetchOne(spaceId: Int, database: OpaquePointer?) throws -> Space? {
        try fetchAll(database: database).first { $0.id == spaceId }
    }

    private static func updateImagePath(database: OpaquePointer?, spaceId: Int, imagePath: String?) throws {
        try runUpdate(
            database: database,
            sql: """
            UPDATE spaces
            SET image_path = ?, updated_at = datetime('now')
            WHERE id = ?;
            """,
            bind: { statement in
                SQLiteHelpers.bindText(statement, index: 1, value: imagePath)
                sqlite3_bind_int64(statement, 2, Int64(spaceId))
            }
        )
    }

    private static func runUpdate(
        database: OpaquePointer?,
        sql: String,
        bind: (OpaquePointer?) throws -> Void
    ) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }

        try bind(statement)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
    }

    private static func countDisplayProjects(spaceId: Int, database: OpaquePointer?) throws -> Int {
        var statement: OpaquePointer?
        let sql = """
        SELECT id, workspace_id
        FROM projects
        WHERE space_id = ?;
        """

        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SpaceStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int64(statement, 1, Int64(spaceId))

        var seen = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            let projectId = Int(sqlite3_column_int64(statement, 0))
            let workspaceId = sqlite3_column_type(statement, 1) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_int64(statement, 1))

            let key = workspaceId.map { "workspace-\($0)" } ?? "project-\(projectId)"
            seen.insert(key)
        }

        return seen.count
    }
}

enum SpaceStoreError: LocalizedError {
    case openFailed
    case queryFailed(String)
    case validation(String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .openFailed:
            "Could not open the database."
        case .queryFailed(let message):
            message
        case .validation(let message):
            message
        case .notFound:
            "Space not found."
        }
    }
}
