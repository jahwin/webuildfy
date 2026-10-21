import AppKit
import SQLite3
import XCTest
@testable import WebuildfyMac

@MainActor
final class WorkspaceEndSessionTests: XCTestCase {
    func testEndSessionWaitsForCloseActionsBeforeStoppingOtherActions() async throws {
        let fixture = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let client = ProjectActionsClient.shared
        let configured = await client.configure(databasePath: fixture.database.path)
        XCTAssertTrue(configured.ok, configured.error ?? "")
        let server = try await create(fixture, name: "Server", command: "touch server-ready; while :; do sleep 1; done", onClose: false)
        let first = try await create(fixture, name: "First close", command: "printf 'first-start\\n' >> order; sleep 2; printf 'first-end\\n' >> order", onClose: true)
        let second = try await create(fixture, name: "Second close", command: "test -e server-ready && printf 'second\\n' >> order", onClose: true)
        fixture.model.projectActions = [server, first, second]
        let started = await client.run(project: fixture.context, actionId: server.id)
        XCTAssertTrue(started.ok, started.error ?? "")
        await waitUntil { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("server-ready").path) }

        var completed = false
        let ending = Task { @MainActor in
            let success = await fixture.model.prepareEndSession()
            completed = true
            return success
        }
        let orderURL = fixture.root.appendingPathComponent("order")
        await waitUntil { (try? String(contentsOf: orderURL))?.contains("first-start") == true }
        XCTAssertTrue(fixture.model.isEndingSession)
        XCTAssertFalse(completed, "End Session must wait while the close action is working")
        XCTAssertEqual(try String(contentsOf: orderURL), "first-start\n")
        let duringClose = await client.getLogs(projectId: fixture.projectId, actionId: server.id)
        XCTAssertTrue(duringClose.logsRunning, "Other actions must remain available until close actions finish")

        let success = await ending.value
        XCTAssertTrue(success, fixture.model.endSessionError ?? "")
        XCTAssertEqual(try String(contentsOf: orderURL), "first-start\nfirst-end\nsecond\n")
        let afterClose = await client.getLogs(projectId: fixture.projectId, actionId: server.id)
        XCTAssertFalse(afterClose.logsRunning)
        XCTAssertNil(fixture.model.endSessionError)
    }

    func testFailedCloseActionKeepsSessionOpenAndReportsFailure() async throws {
        let fixture = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let client = ProjectActionsClient.shared
        let configured = await client.configure(databasePath: fixture.database.path)
        XCTAssertTrue(configured.ok, configured.error ?? "")
        let failed = try await create(fixture, name: "Close database", command: "printf 'database still busy\\n'; exit 7", onClose: true)
        let next = try await create(fixture, name: "Other cleanup", command: "touch cleanup-complete", onClose: true)
        fixture.model.projectActions = [failed, next]

        let success = await fixture.model.prepareEndSession()
        XCTAssertFalse(success, "Navigation must wait for successful close actions")
        XCTAssertFalse(fixture.model.isEndingSession, "The workspace must be usable after a close action fails")
        XCTAssertTrue(fixture.model.endSessionError?.contains("Close database: Process exited with code 7.") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("cleanup-complete").path), "All configured close actions should be attempted")
        let logs = await client.getLogs(projectId: fixture.projectId, actionId: failed.id)
        XCTAssertTrue(logs.logs?.contains("database still busy") == true)
    }

    private struct Fixture {
        let root: URL
        let database: URL
        let model: ProjectWorkspaceViewModel
        let projectId = 987653
        var context: [String: Any] { ["path": root.path, "isWorkspace": false, "workspaceFolders": [root.path]] }
    }

    private func makeWorkspace() throws -> Fixture {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("end-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("test.db")
        try SQLiteDatabaseBootstrap.bootstrap(at: database)
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "INSERT INTO projects(id,name,path) VALUES (987653,'End session test','/tmp');", nil, nil, nil), SQLITE_OK)
        let model = ProjectWorkspaceViewModel(projectId: 987653)
        model.project = Project(id: 987653, name: "End session test", displayName: nil, path: root.path, spaceId: nil, workspaceId: nil, projectType: nil, isPinned: false, createdAt: "", lastOpenedAt: nil, lastActivityAt: nil, downloadFolderPaths: [], iconPath: nil, iconSourcePath: nil, iconSourceMtime: nil, iconDeepScanRootMtime: nil, workspace: nil)
        model.setDatabaseURL(database)
        return Fixture(root: root, database: database, model: model)
    }

    private func create(_ fixture: Fixture, name: String, command: String, onClose: Bool) async throws -> ProjectAction {
        let result = await ProjectActionsClient.shared.create(project: fixture.context, payload: [
            "projectId": fixture.projectId, "name": name, "command": command,
            "runOnClose": onClose, "isLongRunning": false,
        ])
        return try XCTUnwrap(result.action, result.error ?? "")
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(condition(), "Timed out waiting for the action")
    }
}
