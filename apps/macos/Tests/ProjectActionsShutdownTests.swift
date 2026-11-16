import AppKit
import SQLite3
import XCTest
@testable import WebuildfyMac

@MainActor
final class ProjectActionsShutdownTests: XCTestCase {
    private let projectId = 987656

    func testShutdownStopsEveryDevServerAndEndsTheHost() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("actions-shutdown-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("test.db")
        try SQLiteDatabaseBootstrap.bootstrap(at: database)
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &connection), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(
                connection,
                "INSERT INTO projects(id,name,path) VALUES (\(projectId),'Shutdown test','/tmp');",
                nil, nil, nil
            ),
            SQLITE_OK
        )
        sqlite3_close(connection)

        let client = ProjectActionsClient.shared
        let configured = await client.configure(databasePath: database.path)
        XCTAssertTrue(configured.ok, configured.error ?? "")
        let context: [String: Any] = [
            "path": root.path,
            "isWorkspace": false,
            "workspaceFolders": [root.path],
        ]
        let created = await client.create(project: context, payload: [
            "projectId": projectId,
            "name": "Dev server",
            "command": "printf 'READY\\n'; while :; do sleep 1; done",
            "isLongRunning": true,
        ])
        let action = try XCTUnwrap(created.action, created.error ?? "")
        let started = await client.run(project: context, actionId: action.id)
        XCTAssertTrue(started.ok, started.error ?? "")
        let live = await waitForLiveLogs(client, actionId: action.id)
        XCTAssertTrue(live, "the dev server must be running before the quit cleanup")

        // This is the Cmd+Q path: stop every project this session served.
        await client.shutdown()
        XCTAssertFalse(client.hostIsRunning)

        // The next request relaunches the host; the saved action must be idle.
        let listed = await client.list(project: context, projectId: projectId)
        XCTAssertTrue(listed.ok, listed.error ?? "")
        XCTAssertFalse(
            listed.actions.contains { $0.id == action.id && $0.isRunning },
            "quitting the app must not leave the dev server running"
        )
        _ = await client.delete(projectId: projectId, actionId: action.id)
        await client.shutdown()
    }

    private func waitForLiveLogs(
        _ client: ProjectActionsClient,
        actionId: Int
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let result = await client.getLogs(projectId: projectId, actionId: actionId)
            if result.logsRunning, result.logs?.contains("READY") == true {
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
