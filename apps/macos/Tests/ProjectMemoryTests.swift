import Foundation
import SQLite3
import XCTest
@testable import WebuildfyMac

final class ProjectMemoryTests: XCTestCase {
    func testRouteContextIsScopedToProjectAndKeepsFailedCommands() throws {
        try withStores { first, second in
            let route = ProjectMemoryText.route("https://localhost:5173/settings?token=private#/account")
            XCTAssertEqual(route, "https://localhost:5173/settings#/account")
            XCTAssertTrue(try first.append(kind: .edit, detail: "src/Settings.swift", route: route, runId: "one", key: "edit"))
            XCTAssertFalse(try first.append(kind: .edit, detail: "src/Settings.swift", route: route, runId: "one", key: "edit"))
            XCTAssertTrue(try first.append(kind: .failure, detail: "API_KEY=private npm test\nExit code 1", route: route, runId: "one", key: "failure"))
            XCTAssertTrue(try second.append(kind: .edit, detail: "src/Other.swift", route: route, runId: "two", key: "edit"))

            let context = try first.context(for: route)
            XCTAssertTrue(context.contains("Activity for the current route"))
            XCTAssertTrue(context.contains("src/Settings.swift"))
            XCTAssertTrue(context.contains("npm test\nExit code 1"))
            XCTAssertFalse(context.contains("private"))
            XCTAssertFalse(context.contains("src/Other.swift"))
            XCTAssertEqual(try first.recent(limit: 10).count, 2)
        }
    }

    func testManualEditAndClearInvalidateInFlightLearning() throws {
        try withStores { first, second in
            XCTAssertTrue(try first.append(kind: .task, detail: "Update settings", route: "", runId: "one", key: "start"))
            XCTAssertTrue(try second.append(kind: .task, detail: "Update account", route: "", runId: "two", key: "start"))
            let initial = try first.snapshot()
            let event = try XCTUnwrap(first.pending(after: initial.learnedThrough).last)

            XCTAssertTrue(try first.edit("User correction", revision: initial.revision))
            XCTAssertFalse(try first.saveLearned("Old result", through: event.id, basedOn: initial))
            let edited = try first.snapshot()
            XCTAssertEqual(edited.summary, "User correction")
            XCTAssertTrue(try first.saveLearned("Updated result", through: event.id, basedOn: edited))
            let learned = try first.snapshot()
            XCTAssertTrue(try first.pending(after: learned.learnedThrough).isEmpty)

            try first.clear()
            XCTAssertFalse(try first.saveLearned("Late result", through: event.id, basedOn: learned))
            XCTAssertEqual(try first.context(for: ""), "")
            XCTAssertEqual(try second.recent(limit: 10).count, 1)
            XCTAssertTrue(try first.append(kind: .task, detail: "New work", route: "", runId: "three", key: "start"))
            XCTAssertEqual(try first.pending(after: first.snapshot().learnedThrough).map(\.detail), ["New work"])
        }
    }

    private func withStores(_ test: (ProjectMemoryStore, ProjectMemoryStore) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("project-memory-\(UUID()).db")
        defer { try? FileManager.default.removeItem(at: url) }
        try SQLiteDatabaseBootstrap.bootstrap(at: url)
        // A database reopened by the app must keep the V10 schema and existing memory.
        try SQLiteDatabaseBootstrap.bootstrap(at: url)
        try ProjectStore.withDatabaseConnection(url) { database in
            XCTAssertEqual(sqlite3_exec(database, "INSERT INTO projects(id, name, path) VALUES (1, 'One', '/one'), (2, 'Two', '/two');", nil, nil, nil), SQLITE_OK)
        }
        try test(ProjectMemoryStore(databaseURL: url, projectId: 1), ProjectMemoryStore(databaseURL: url, projectId: 2))
    }
}
