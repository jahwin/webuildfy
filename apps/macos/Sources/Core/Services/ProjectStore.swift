import AppKit
import Foundation
import SQLite3

enum ProjectStore {
    static func fetchAll(databaseURL: URL, backfillTypes: Bool = true) throws -> [Project] {
        try withDatabaseConnection(databaseURL) { database in
            try fetchAll(database: database, backfillTypes: backfillTypes)
        }
    }

    static func fetchById(databaseURL: URL, id: Int) throws -> Project? {
        try fetchAll(databaseURL: databaseURL).first { $0.id == id }
    }

    static func withDatabaseConnection<T>(
        _ databaseURL: URL,
        _ work: (OpaquePointer) throws -> T
    ) throws -> T {
        try withDatabase(databaseURL, work)
    }

    static func create(
        databaseURL: URL,
        name: String,
        path: String,
        spaceId: Int?
    ) throws -> Project {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedPath.isEmpty else {
            throw ProjectStoreError.validation("Project name and folder path are required.")
        }
        guard FileManager.default.fileExists(atPath: trimmedPath) else {
            throw ProjectStoreError.validation("Selected folder does not exist.")
        }
        if let spaceId, try SpaceStore.fetchById(databaseURL: databaseURL, id: spaceId) == nil {
            throw ProjectStoreError.validation("Space not found.")
        }

        let projectType = ProjectTypeDetector.detect(folderPath: trimmedPath)

        return try withTransaction(databaseURL) { database in
            if try projectExists(at: trimmedPath, database: database) {
                throw ProjectStoreError.validation("A project with this folder is already in WeBuildfy.")
            }

            var statement: OpaquePointer?
            let sql = """
            INSERT INTO projects (name, path, space_id, display_name, project_type, last_activity_at)
            VALUES (?, ?, ?, ?, ?, datetime('now'));
            """

            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }

            SQLiteHelpers.bindText(statement, index: 1, value: trimmedName)
            SQLiteHelpers.bindText(statement, index: 2, value: trimmedPath)
            if let spaceId { sqlite3_bind_int64(statement, 3, Int64(spaceId)) } else { sqlite3_bind_null(statement, 3) }
            SQLiteHelpers.bindText(statement, index: 4, value: trimmedName)
            SQLiteHelpers.bindText(statement, index: 5, value: projectType)

            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }

            let projectId = Int(sqlite3_last_insert_rowid(database))
            return try fetchAll(database: database, backfillTypes: false).first { $0.id == projectId } ?? { throw ProjectStoreError.notFound }()
        }
    }

    static func delete(databaseURL: URL, projectId: Int) throws {
        try withTransaction(databaseURL, foreignKeys: true) { database in
            try runUpdate(
                database: database,
                sql: "DELETE FROM projects WHERE id = ?;",
                bind: { sqlite3_bind_int64($0, 1, Int64(projectId)) }
            )
        }
        ProjectIconStorage.removeProjectDirectory(projectId: projectId)
    }

    static func updateDisplayName(databaseURL: URL, projectId: Int, displayName: String) throws -> Project {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectStoreError.validation("Project name is required.") }

        return try withTransaction(databaseURL) { database in
            try runUpdate(
                database: database,
                sql: "UPDATE projects SET display_name = ? WHERE id = ?;",
                bind: { statement in
                    SQLiteHelpers.bindText(statement, index: 1, value: trimmed)
                    sqlite3_bind_int64(statement, 2, Int64(projectId))
                }
            )
            return try projectById(projectId, database: database)
        }
    }

    static func updateWorkspaceName(databaseURL: URL, workspaceId: Int, name: String) throws -> Project {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectStoreError.validation("Workspace name is required.") }

        return try withTransaction(databaseURL) { database in
            try runUpdate(
                database: database,
                sql: "UPDATE workspaces SET name = ? WHERE id = ?;",
                bind: { statement in
                    SQLiteHelpers.bindText(statement, index: 1, value: trimmed)
                    sqlite3_bind_int64(statement, 2, Int64(workspaceId))
                }
            )
            guard let primary = try primaryProjectInWorkspace(workspaceId, database: database) else {
                throw ProjectStoreError.notFound
            }
            return primary
        }
    }

    static func updatePinned(databaseURL: URL, projectId: Int, isPinned: Bool) throws {
        try withTransaction(databaseURL) { database in
            try runUpdate(
                database: database,
                sql: "UPDATE projects SET is_pinned = ? WHERE id = ?;",
                bind: { statement in
                    sqlite3_bind_int(statement, 1, isPinned ? 1 : 0)
                    sqlite3_bind_int64(statement, 2, Int64(projectId))
                }
            )
        }
    }

    static func touchLastOpened(databaseURL: URL, projectId: Int) throws {
        try withTransaction(databaseURL) { database in
            try runUpdate(
                database: database,
                sql: """
                UPDATE projects
                SET last_opened_at = datetime('now'), last_activity_at = datetime('now')
                WHERE id = ?;
                """,
                bind: { sqlite3_bind_int64($0, 1, Int64(projectId)) }
            )
        }
    }

    static func addFolderToWorkspace(
        databaseURL: URL,
        projectId: Int,
        folderName: String,
        folderPath: String
    ) throws -> Project {
        let trimmedName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedPath.isEmpty else {
            throw ProjectStoreError.validation("Folder name and path are required.")
        }
        guard FileManager.default.fileExists(atPath: trimmedPath) else {
            throw ProjectStoreError.validation("Selected folder does not exist.")
        }

        return try withTransaction(databaseURL) { database in
            let all = try fetchRawRows(database: database)
            guard let anchor = all.first(where: { $0.id == projectId }) else {
                throw ProjectStoreError.validation("Project not found.")
            }
            if trimmedPath == anchor.path {
                throw ProjectStoreError.validation("This folder is already part of the project.")
            }

            if let existing = all.first(where: { $0.path == trimmedPath }) {
                if existing.id == projectId {
                    throw ProjectStoreError.validation("This folder is already part of the project.")
                }
                if let existingWorkspace = existing.workspaceId {
                    if anchor.workspaceId == existingWorkspace {
                        throw ProjectStoreError.validation("This folder is already in this workspace.")
                    }
                    throw ProjectStoreError.validation("This folder belongs to another workspace.")
                }
            }

            var workspaceId = anchor.workspaceId
            if workspaceId == nil {
                workspaceId = try insertWorkspace(name: anchor.name, database: database)
                try runUpdate(
                    database: database,
                    sql: "UPDATE projects SET workspace_id = ? WHERE id = ?;",
                    bind: { statement in
                        sqlite3_bind_int64(statement, 1, Int64(workspaceId!))
                        sqlite3_bind_int64(statement, 2, Int64(projectId))
                    }
                )
            }

            guard let workspaceId else { throw ProjectStoreError.notFound }

            if let existing = all.first(where: { $0.path == trimmedPath }) {
                try runUpdate(
                    database: database,
                    sql: "UPDATE projects SET workspace_id = ?, space_id = ? WHERE id = ?;",
                    bind: { statement in
                        sqlite3_bind_int64(statement, 1, Int64(workspaceId))
                        if let spaceId = anchor.spaceId { sqlite3_bind_int64(statement, 2, Int64(spaceId)) }
                        else { sqlite3_bind_null(statement, 2) }
                        sqlite3_bind_int64(statement, 3, Int64(existing.id))
                    }
                )
            } else {
                let projectType = ProjectTypeDetector.detect(folderPath: trimmedPath)
                var statement: OpaquePointer?
                let sql = """
                INSERT INTO projects (name, path, workspace_id, space_id, project_type, last_activity_at)
                VALUES (?, ?, ?, ?, ?, datetime('now'));
                """
                guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
                }
                defer { sqlite3_finalize(statement) }
                SQLiteHelpers.bindText(statement, index: 1, value: trimmedName)
                SQLiteHelpers.bindText(statement, index: 2, value: trimmedPath)
                sqlite3_bind_int64(statement, 3, Int64(workspaceId))
                if let spaceId = anchor.spaceId { sqlite3_bind_int64(statement, 4, Int64(spaceId)) }
                else { sqlite3_bind_null(statement, 4) }
                SQLiteHelpers.bindText(statement, index: 5, value: projectType)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
                }
            }

            return try projectById(projectId, database: database)
        }
    }

    static func removeFolderFromWorkspace(
        databaseURL: URL,
        workspaceId: Int,
        memberProjectId: Int
    ) throws -> Project {
        try withTransaction(databaseURL) { database in
            let members = try fetchRawRows(database: database).filter { $0.workspaceId == workspaceId }
            guard members.contains(where: { $0.id == memberProjectId }) else {
                throw ProjectStoreError.validation("Folder not found in this workspace.")
            }
            guard members.count > 1 else {
                throw ProjectStoreError.validation("Workspace must contain at least one folder.")
            }

            try runUpdate(
                database: database,
                sql: "UPDATE projects SET workspace_id = NULL WHERE id = ?;",
                bind: { sqlite3_bind_int64($0, 1, Int64(memberProjectId)) }
            )

            let remaining = members.filter { $0.id != memberProjectId }
            if remaining.count == 1, let last = remaining.first {
                try runUpdate(
                    database: database,
                    sql: "UPDATE projects SET workspace_id = NULL WHERE id = ?;",
                    bind: { sqlite3_bind_int64($0, 1, Int64(last.id)) }
                )
                try runUpdate(
                    database: database,
                    sql: "DELETE FROM workspaces WHERE id = ?;",
                    bind: { sqlite3_bind_int64($0, 1, Int64(workspaceId)) }
                )
                return try projectById(last.id, database: database)
            }

            return try projectById(remaining[0].id, database: database)
        }
    }

    static func addDownloadFolder(databaseURL: URL, projectId: Int, folderPath: String) throws -> Project {
        let trimmed = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectStoreError.validation("Download folder path is required.") }
        guard FileManager.default.fileExists(atPath: trimmed) else {
            throw ProjectStoreError.validation("Selected folder does not exist.")
        }

        return try withTransaction(databaseURL) { database in
            let project = try projectById(projectId, database: database)
            let roots = projectRootPaths(for: project)
            guard isPathWithinProjectRoots(trimmed, roots: roots) else {
                throw ProjectStoreError.validation("Download folder must be inside this project.")
            }

            var paths = project.downloadFolderPaths
            let normalized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            if paths.map({ URL(fileURLWithPath: $0).standardizedFileURL.path }).contains(normalized) {
                throw ProjectStoreError.validation("This folder is already added.")
            }
            paths.append(trimmed)
            try updateDownloadPaths(projectId: projectId, paths: paths, database: database)
            return try projectById(projectId, database: database)
        }
    }

    static func removeDownloadFolder(databaseURL: URL, projectId: Int, folderPath: String) throws -> Project {
        let trimmed = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectStoreError.validation("Download folder path is required.") }

        return try withTransaction(databaseURL) { database in
            let project = try projectById(projectId, database: database)
            let normalized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            let next = project.downloadFolderPaths.filter {
                URL(fileURLWithPath: $0).standardizedFileURL.path != normalized
            }
            if next.count == project.downloadFolderPaths.count {
                throw ProjectStoreError.validation("Download folder not found.")
            }
            try updateDownloadPaths(projectId: projectId, paths: next, database: database)
            return try projectById(projectId, database: database)
        }
    }

    static func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - Assembly

    static func fetchAll(database: OpaquePointer, backfillTypes: Bool) throws -> [Project] {
        var rows = try fetchRawRows(database: database)
        if backfillTypes {
            for index in rows.indices where rows[index].projectType?.isEmpty != false {
                if let detected = ProjectTypeDetector.detect(folderPath: rows[index].path) {
                    try runUpdate(
                        database: database,
                        sql: "UPDATE projects SET project_type = ? WHERE id = ?;",
                        bind: { statement in
                            SQLiteHelpers.bindText(statement, index: 1, value: detected)
                            sqlite3_bind_int64(statement, 2, Int64(rows[index].id))
                        }
                    )
                    rows[index].projectType = detected
                }
            }
        }

        let workspaceNames = try loadWorkspaceNames(database: database)
        let grouped = Dictionary(grouping: rows.filter { $0.workspaceId != nil }) { $0.workspaceId! }

        return rows.map { row in
            let workspace: ProjectWorkspace?
            if let workspaceId = row.workspaceId, let members = grouped[workspaceId] {
                let sortedMembers = members.sorted {
                    ($0.createdAt, $0.id) < ($1.createdAt, $1.id)
                }
                workspace = ProjectWorkspace(
                    id: workspaceId,
                    name: workspaceNames[workspaceId] ?? sortedMembers.first?.name,
                    projects: sortedMembers.map {
                        ProjectWorkspaceMember(id: $0.id, name: $0.name, path: $0.path, createdAt: $0.createdAt)
                    }
                )
            } else {
                workspace = nil
            }

            return Project(
                id: row.id,
                name: row.name,
                displayName: row.displayName,
                path: row.path,
                spaceId: row.spaceId,
                workspaceId: row.workspaceId,
                projectType: row.projectType,
                isPinned: row.isPinned,
                createdAt: row.createdAt,
                lastOpenedAt: row.lastOpenedAt,
                lastActivityAt: row.lastActivityAt,
                downloadFolderPaths: row.downloadFolderPaths,
                iconPath: row.iconPath,
                iconSourcePath: row.iconSourcePath,
                iconSourceMtime: row.iconSourceMtime,
                iconDeepScanRootMtime: row.iconDeepScanRootMtime,
                workspace: workspace
            )
        }
    }

    // MARK: - Private

    private struct RawProjectRow {
        var id: Int
        var name: String
        var displayName: String?
        var path: String
        var spaceId: Int?
        var workspaceId: Int?
        var projectType: String?
        var isPinned: Bool
        var createdAt: String
        var lastOpenedAt: String?
        var lastActivityAt: String?
        var downloadFolderPaths: [String]
        var iconPath: String?
        var iconSourcePath: String?
        var iconSourceMtime: Double?
        var iconDeepScanRootMtime: Double?
    }

    private static func withDatabase<T>(
        _ databaseURL: URL,
        _ work: (OpaquePointer) throws -> T
    ) throws -> T {
        var database: OpaquePointer?
        let path = databaseURL.path(percentEncoded: false)
        guard sqlite3_open(path, &database) == SQLITE_OK, let database else {
            throw ProjectStoreError.openFailed
        }
        defer { sqlite3_close(database) }
        return try work(database)
    }

    private static func withTransaction<T>(
        _ databaseURL: URL,
        foreignKeys: Bool = false,
        _ work: (OpaquePointer) throws -> T
    ) throws -> T {
        try withDatabase(databaseURL) { database in
            if foreignKeys, sqlite3_exec(database, "PRAGMA foreign_keys = ON;", nil, nil, nil) != SQLITE_OK {
                throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            guard sqlite3_exec(database, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil) == SQLITE_OK else {
                throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            do {
                let result = try work(database)
                guard sqlite3_exec(database, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
                    throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
                }
                return result
            } catch {
                _ = sqlite3_exec(database, "ROLLBACK;", nil, nil, nil)
                throw error
            }
        }
    }

    private static func fetchRawRows(database: OpaquePointer) throws -> [RawProjectRow] {
        var statement: OpaquePointer?
        let sql = """
        SELECT id, name, display_name, path, space_id, workspace_id, project_type,
               is_pinned, created_at, last_opened_at, last_activity_at, download_folder_paths,
               icon_path, icon_source_path, icon_source_mtime, icon_deep_scan_root_mtime
        FROM projects
        ORDER BY datetime(created_at) DESC;
        """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }

        var rows: [RawProjectRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(
                RawProjectRow(
                    id: Int(sqlite3_column_int64(statement, 0)),
                    name: SQLiteHelpers.stringColumn(statement, index: 1) ?? "",
                    displayName: SQLiteHelpers.stringColumn(statement, index: 2),
                    path: SQLiteHelpers.stringColumn(statement, index: 3) ?? "",
                    spaceId: sqlite3_column_type(statement, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 4)),
                    workspaceId: sqlite3_column_type(statement, 5) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 5)),
                    projectType: SQLiteHelpers.stringColumn(statement, index: 6),
                    isPinned: sqlite3_column_int64(statement, 7) != 0,
                    createdAt: SQLiteHelpers.stringColumn(statement, index: 8) ?? "",
                    lastOpenedAt: SQLiteHelpers.stringColumn(statement, index: 9),
                    lastActivityAt: SQLiteHelpers.stringColumn(statement, index: 10),
                    downloadFolderPaths: parseDownloadFolderPaths(SQLiteHelpers.stringColumn(statement, index: 11)),
                    iconPath: SQLiteHelpers.stringColumn(statement, index: 12),
                    iconSourcePath: SQLiteHelpers.stringColumn(statement, index: 13),
                    iconSourceMtime: sqlite3_column_type(statement, 14) == SQLITE_NULL
                        ? nil
                        : sqlite3_column_double(statement, 14),
                    iconDeepScanRootMtime: sqlite3_column_type(statement, 15) == SQLITE_NULL
                        ? nil
                        : sqlite3_column_double(statement, 15)
                )
            )
        }
        return rows
    }

    private static func projectById(_ id: Int, database: OpaquePointer) throws -> Project {
        guard let project = try fetchAll(database: database, backfillTypes: false).first(where: { $0.id == id }) else {
            throw ProjectStoreError.notFound
        }
        return project
    }

    private static func primaryProjectInWorkspace(_ workspaceId: Int, database: OpaquePointer) throws -> Project? {
        let projects = try fetchAll(database: database, backfillTypes: false)
            .filter { $0.workspaceId == workspaceId }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        return projects.first
    }

    private static func loadWorkspaceNames(database: OpaquePointer) throws -> [Int: String] {
        var statement: OpaquePointer?
        let sql = "SELECT id, name FROM workspaces;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return [:]
        }
        defer { sqlite3_finalize(statement) }
        var names: [Int: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            names[id] = SQLiteHelpers.stringColumn(statement, index: 1)
        }
        return names
    }

    private static func insertWorkspace(name: String, database: OpaquePointer) throws -> Int {
        var statement: OpaquePointer?
        let sql = "INSERT INTO workspaces (name) VALUES (?);"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }
        SQLiteHelpers.bindText(statement, index: 1, value: name)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        return Int(sqlite3_last_insert_rowid(database))
    }

    private static func updateDownloadPaths(projectId: Int, paths: [String], database: OpaquePointer) throws {
        let json = serializeDownloadFolderPaths(paths)
        try runUpdate(
            database: database,
            sql: "UPDATE projects SET download_folder_paths = ? WHERE id = ?;",
            bind: { statement in
                SQLiteHelpers.bindText(statement, index: 1, value: paths.isEmpty ? nil : json)
                sqlite3_bind_int64(statement, 2, Int64(projectId))
            }
        )
    }

    private static func projectRootPaths(for project: Project) -> [String] {
        if let members = project.workspace?.projects, !members.isEmpty {
            return members.map(\.path)
        }
        return [project.path]
    }

    private static func isPathWithinProjectRoots(_ folderPath: String, roots: [String]) -> Bool {
        let normalizedFolder = URL(fileURLWithPath: folderPath).standardizedFileURL.path
        return roots.contains { root in
            let normalizedRoot = URL(fileURLWithPath: root).standardizedFileURL.path
            return normalizedFolder == normalizedRoot || normalizedFolder.hasPrefix(normalizedRoot + "/")
        }
    }

    private static func parseDownloadFolderPaths(_ json: String?) -> [String] {
        guard let json, let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [String]
        else { return [] }
        return array.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func serializeDownloadFolderPaths(_ paths: [String]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: paths)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    private static func projectExists(at path: String, database: OpaquePointer?) throws -> Bool {
        var statement: OpaquePointer?
        let sql = "SELECT 1 FROM projects WHERE path = ? LIMIT 1;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }
        SQLiteHelpers.bindText(statement, index: 1, value: path)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private static func runUpdate(
        database: OpaquePointer?,
        sql: String,
        bind: (OpaquePointer?) throws -> Void
    ) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }
        try bind(statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
    }
}

enum ProjectStoreError: LocalizedError {
    case openFailed
    case queryFailed(String)
    case validation(String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .openFailed: "Could not open the database."
        case .queryFailed(let message): message
        case .validation(let message): message
        case .notFound: "Project not found."
        }
    }
}
