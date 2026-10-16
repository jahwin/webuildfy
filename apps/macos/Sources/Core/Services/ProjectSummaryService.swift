import Foundation
import SQLite3

enum ProjectSummaryService {
    static func fetchSummaries(databaseURL: URL, projectIds: [Int]) throws -> [ProjectSummary] {
        guard !projectIds.isEmpty else { return [] }

        return try ProjectStore.withDatabaseConnection(databaseURL) { database in
            let projects = try ProjectStore.fetchAll(database: database, backfillTypes: false)
                .filter { projectIds.contains($0.id) }

            return projects.map { project in
                let counts = try? noteAndActionCounts(projectId: project.id, database: database)
                let git = GitSummaryService.summary(for: project.path)

                return ProjectSummary(
                    projectId: project.id,
                    noteCount: counts?.notes ?? 0,
                    latestNoteTitle: counts?.latestNoteTitle,
                    actionCount: counts?.actions ?? 0,
                    git: git
                )
            }
        }
    }

    private static func noteAndActionCounts(
        projectId: Int,
        database: OpaquePointer
    ) throws -> (notes: Int, actions: Int, latestNoteTitle: String?) {
        var noteStatement: OpaquePointer?
        let noteSQL = """
        SELECT title FROM project_notes
        WHERE project_id = ?
        ORDER BY datetime(updated_at) DESC, datetime(created_at) DESC
        LIMIT 1;
        """
        guard sqlite3_prepare_v2(database, noteSQL, -1, &noteStatement, nil) == SQLITE_OK,
              let noteStatement
        else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(noteStatement) }
        sqlite3_bind_int64(noteStatement, 1, Int64(projectId))
        var latestTitle: String?
        if sqlite3_step(noteStatement) == SQLITE_ROW {
            latestTitle = SQLiteHelpers.stringColumn(noteStatement, index: 0)
        }

        let noteCount = try count(table: "project_notes", projectId: projectId, database: database)
        let actionCount = try count(table: "project_actions", projectId: projectId, database: database)
        return (noteCount, actionCount, latestTitle)
    }

    private static func count(table: String, projectId: Int, database: OpaquePointer) throws -> Int {
        var statement: OpaquePointer?
        let sql = "SELECT COUNT(*) FROM \(table) WHERE project_id = ?;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(projectId))
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }
}
