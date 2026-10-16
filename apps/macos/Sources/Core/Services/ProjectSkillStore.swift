import Foundation
import SQLite3

struct ProjectSkill: Identifiable, Equatable, Sendable {
    let id: Int
    let projectId: Int
    var name: String
    var description: String
    var content: String
    var createdAt: String
    var updatedAt: String
}

enum ProjectSkillMatching {
    static let nameMax = 64
    static let descriptionMax = 240

    static func storedName(_ name: String) -> String {
        let collapsed = name
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(collapsed.prefix(nameMax))
    }

    static func matchKey(_ name: String) -> String {
        let lowered = storedName(name).lowercased()
        let hyphenated = lowered.replacingOccurrences(
            of: "[_\\s]+",
            with: "-",
            options: .regularExpression
        )
        return hyphenated.replacingOccurrences(
            of: "-+",
            with: "-",
            options: .regularExpression
        )
    }

    static func sanitizeDescription(_ description: String) -> String {
        String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(descriptionMax))
    }

    static func match(_ skills: [ProjectSkill], names: [String]) -> (matched: [ProjectSkill], missing: [String]) {
        var matched: [ProjectSkill] = []
        var missing: [String] = []
        for raw in names {
            let needle = matchKey(raw)
            guard !needle.isEmpty else { continue }
            if let skill = skills.first(where: { matchKey($0.name) == needle })
                ?? skills.first(where: { matchKey($0.name).contains(needle) })
                ?? skills.first(where: { needle.contains(matchKey($0.name)) && !matchKey($0.name).isEmpty }) {
                if !matched.contains(where: { $0.id == skill.id }) {
                    matched.append(skill)
                }
            } else {
                missing.append(raw)
            }
        }
        return (matched, missing)
    }
}

enum ProjectSkillStore {
    static func fetch(databaseURL: URL, projectId: Int) throws -> [ProjectSkill] {
        try withDatabase(databaseURL) { database in
            try fetch(database: database, projectId: projectId)
        }
    }

    static func create(
        databaseURL: URL,
        projectId: Int,
        name: String,
        description: String,
        content: String
    ) throws -> Int {
        let storedName = ProjectSkillMatching.storedName(name)
        let storedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard projectId > 0, !storedName.isEmpty, !storedContent.isEmpty else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Project, name, and instructions are required.")
        }

        return try withDatabase(databaseURL) { database in
            if let taken = try conflictingName(database: database, projectId: projectId, name: storedName, excludeId: nil) {
                throw SettingsKeyValueStore.StoreError.queryFailed("A skill named \"\(taken)\" already exists.")
            }

            var statement: OpaquePointer?
            let sql = """
            INSERT INTO project_skills (project_id, name, description, content)
            VALUES (?, ?, ?, ?);
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(projectId))
            SQLiteHelpers.bindText(statement, index: 2, value: storedName)
            SQLiteHelpers.bindText(statement, index: 3, value: ProjectSkillMatching.sanitizeDescription(description))
            SQLiteHelpers.bindText(statement, index: 4, value: storedContent)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            return Int(sqlite3_last_insert_rowid(database))
        }
    }

    static func update(
        databaseURL: URL,
        projectId: Int,
        id: Int,
        name: String,
        description: String,
        content: String
    ) throws {
        let storedName = ProjectSkillMatching.storedName(name)
        let storedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !storedName.isEmpty else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Skill name cannot be empty.")
        }
        guard !storedContent.isEmpty else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Skill instructions cannot be empty.")
        }

        try withDatabase(databaseURL) { database in
            guard try skillExists(database: database, projectId: projectId, id: id) else {
                throw SettingsKeyValueStore.StoreError.queryFailed("Skill not found.")
            }
            if let taken = try conflictingName(database: database, projectId: projectId, name: storedName, excludeId: id) {
                throw SettingsKeyValueStore.StoreError.queryFailed("A skill named \"\(taken)\" already exists.")
            }

            var statement: OpaquePointer?
            let sql = """
            UPDATE project_skills
            SET name = ?, description = ?, content = ?, updated_at = datetime('now')
            WHERE id = ? AND project_id = ?;
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            SQLiteHelpers.bindText(statement, index: 1, value: storedName)
            SQLiteHelpers.bindText(statement, index: 2, value: ProjectSkillMatching.sanitizeDescription(description))
            SQLiteHelpers.bindText(statement, index: 3, value: storedContent)
            sqlite3_bind_int64(statement, 4, Int64(id))
            sqlite3_bind_int64(statement, 5, Int64(projectId))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
        }
    }

    static func delete(databaseURL: URL, projectId: Int, id: Int) throws {
        try withDatabase(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = "DELETE FROM project_skills WHERE id = ? AND project_id = ?;"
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

    private static func fetch(database: OpaquePointer, projectId: Int) throws -> [ProjectSkill] {
        var statement: OpaquePointer?
        let sql = """
        SELECT id, project_id, name, description, content, created_at, updated_at
        FROM project_skills
        WHERE project_id = ?
        ORDER BY updated_at DESC, created_at DESC;
        """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(projectId))

        var skills: [ProjectSkill] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            skills.append(
                ProjectSkill(
                    id: Int(sqlite3_column_int64(statement, 0)),
                    projectId: Int(sqlite3_column_int64(statement, 1)),
                    name: SQLiteHelpers.stringColumn(statement, index: 2) ?? "",
                    description: SQLiteHelpers.stringColumn(statement, index: 3) ?? "",
                    content: SQLiteHelpers.stringColumn(statement, index: 4) ?? "",
                    createdAt: SQLiteHelpers.stringColumn(statement, index: 5) ?? "",
                    updatedAt: SQLiteHelpers.stringColumn(statement, index: 6) ?? ""
                )
            )
        }
        return skills
    }

    private static func conflictingName(
        database: OpaquePointer,
        projectId: Int,
        name: String,
        excludeId: Int?
    ) throws -> String? {
        let key = ProjectSkillMatching.matchKey(name)
        let skills = try fetch(database: database, projectId: projectId)
        return skills.first { skill in
            skill.id != excludeId && ProjectSkillMatching.matchKey(skill.name) == key
        }?.name
    }

    private static func skillExists(database: OpaquePointer, projectId: Int, id: Int) throws -> Bool {
        var statement: OpaquePointer?
        let sql = "SELECT 1 FROM project_skills WHERE id = ? AND project_id = ? LIMIT 1;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SettingsKeyValueStore.StoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(id))
        sqlite3_bind_int64(statement, 2, Int64(projectId))
        return sqlite3_step(statement) == SQLITE_ROW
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
