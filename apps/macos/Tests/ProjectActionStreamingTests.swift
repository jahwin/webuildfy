import AppKit
import SwiftUI
import SQLite3
import XCTest
@testable import WebuildfyMac

final class ProjectActionStreamingTests: XCTestCase {
    func testPipeMessagesSurviveEveryByteBoundaryIncludingUnicode() throws {
        let payload = Data("{\"kind\":\"event\",\"output\":\"building ✓ 🚀\\nready\"}\n{\"kind\":\"reply\",\"ok\":true}\n".utf8)
        for split in 0...payload.count {
            var decoder = ProjectActionsMessageDecoder()
            var messages = decoder.consume(payload.prefix(split))
            messages += decoder.consume(payload.dropFirst(split))
            XCTAssertEqual(messages.count, 2)
            XCTAssertEqual(messages.first?["output"] as? String, "building ✓ 🚀\nready")
            XCTAssertEqual(messages.last?["ok"] as? Bool, true)
        }
    }

    func testLargeLogSnapshotAndFollowingReplyDecodeAcrossSmallReads() {
        let log = String(repeating: "module ✓\n", count: 60_000)
        let snapshot = try! JSONSerialization.data(withJSONObject: ["kind": "reply", "data": ["output": log]])
        var bytes = Data("invalid\n".utf8)
        bytes.append(snapshot)
        bytes.append(Data("\n{\"kind\":\"ready\"}\n".utf8))
        var decoder = ProjectActionsMessageDecoder()
        var messages: [[String: Any]] = []
        for start in stride(from: 0, to: bytes.count, by: 4096) {
            messages += decoder.consume(bytes.subdata(in: start..<min(start + 4096, bytes.count)))
        }
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual((messages.first?["data"] as? [String: Any])?["output"] as? String, log)
        XCTAssertEqual(messages.last?["kind"] as? String, "ready")
    }

    func testLogRetentionKeepsLatestOutputWithoutSplittingUnicode() {
        let log = String(repeating: "✓🚀", count: 100_000) + "\nBUILD COMPLETE\n"
        let retained = ProjectActionLogText.tail(log, maximumBytes: 512 * 1024)
        XCTAssertLessThanOrEqual(retained.utf8.count, 512 * 1024)
        XCTAssertFalse(retained.contains("�"))
        let displayed = ProjectActionLogText.displayed(retained)
        XCTAssertLessThan(displayed.utf8.count, 66_000)
        XCTAssertTrue(displayed.hasSuffix("BUILD COMPLETE\n"))
        XCTAssertFalse(displayed.contains("�"))
    }

    @MainActor func testLiveLogsSurviveDiscardedWorkspaceViewModels() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("action-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appendingPathComponent("test.db")
        try SQLiteDatabaseBootstrap.bootstrap(at: db)
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(db.path, &connection), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(connection, "INSERT INTO projects(id,name,path) VALUES (987654,'Log test','/tmp');", nil, nil, nil), SQLITE_OK)
        sqlite3_close(connection)
        let client = ProjectActionsClient.shared
        let configured = await client.configure(databasePath: db.path)
        XCTAssertTrue(configured.ok, configured.error ?? "")
        let context: [String: Any] = ["path": root.path, "isWorkspace": false, "workspaceFolders": [root.path]]
        let created = await client.create(project: context, payload: [
            "projectId": 987654, "name": "Live logs", "command": "printf 'FIRST LOG\\n'; sleep 2; printf 'LAST LOG\\n'; sleep 2", "isLongRunning": false,
        ])
        let action = try XCTUnwrap(created.action, created.error ?? "")
        _ = NSApplication.shared
        let active = ProjectWorkspaceViewModel(projectId: 987654)
        active.projectActions = [action]
        active.projectActionLogsActionId = action.id
        let host = NSHostingView(rootView: WorkspaceProjectActionLogsModal(viewModel: active))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        // SwiftUI can construct and discard a State initial value when rebuilding
        // the parent. That temporary model must not steal the active subscription.
        do {
            let discarded = ProjectWorkspaceViewModel(projectId: 987654)
            withExtendedLifetime(discarded) {}
        }
        let started = await client.run(project: context, actionId: action.id)
        XCTAssertTrue(started.ok, started.error ?? "")
        let deadline = Date().addingTimeInterval(5)
        while !(active.projectActionLogs[action.id] ?? "").contains("FIRST LOG"), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let streamed = active.projectActionLogs[action.id] ?? ""
        XCTAssertTrue(streamed.contains("FIRST LOG"), "the visible workspace must receive live output even after a temporary model is discarded")
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        func textView(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.compactMap { textView(in: $0) }.first
        }
        let liveView = try XCTUnwrap(textView(in: host))
        XCTAssertTrue(liveView.string.contains("FIRST LOG"), "live command output must reach the actual modal")
        XCTAssertGreaterThan(liveView.visibleRect.height, 100)

        let otherCreated = await client.create(project: context, payload: [
            "projectId": 987654, "name": "Other logs", "command": "printf 'OTHER ACTION LOG\\n'", "isLongRunning": false,
        ])
        let otherAction = try XCTUnwrap(otherCreated.action, otherCreated.error ?? "")
        active.projectActions.append(otherAction)
        let otherStarted = await client.run(project: context, actionId: otherAction.id)
        XCTAssertTrue(otherStarted.ok, otherStarted.error ?? "")
        let otherDeadline = Date().addingTimeInterval(5)
        while !(active.projectActionLogs[otherAction.id] ?? "").contains("OTHER ACTION LOG"), Date() < otherDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        // Reopening an existing log must fetch its snapshot, even with no more
        // output arriving from a completed command.
        active.projectActionLogs[otherAction.id] = ""
        active.projectActionLogsActionId = otherAction.id
        host.layoutSubtreeIfNeeded()
        let modalDeadline = Date().addingTimeInterval(5)
        while !(textView(in: host)?.string ?? "").contains("OTHER ACTION LOG"), Date() < modalDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(textView(in: host)?.string.contains("OTHER ACTION LOG") == true, "navigating to another action must load its saved output")
        active.projectActionLogsActionId = action.id
        host.layoutSubtreeIfNeeded()
        let snapshot = await active.fetchProjectActionLogs(action)
        _ = await client.stop(projectId: 987654, actionId: action.id)
        XCTAssertTrue(snapshot.contains("FIRST LOG"), "opening logs must recover output from the running host")
        try await Task.sleep(nanoseconds: 100_000_000)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("webuildfy-live-action-modal.png"))
    }

    @MainActor func testNativeLogViewHandlesSustainedBuildOutput() throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: ProjectActionLogView(text: "Starting build\n"))
        host.frame = NSRect(x: 0, y: 0, width: 650, height: 340)
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        var logs = ""
        let burst = String(repeating: "Compiling module with webpack ✓\n", count: 3000)
        let started = Date()
        for index in 0..<40 {
            logs = ProjectActionLogText.tail(logs + burst + "batch \(index) complete\n", maximumBytes: 512 * 1024)
            host.rootView = ProjectActionLogView(text: logs)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "log rendering must keep up with a noisy build")
        func textView(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.compactMap { textView(in: $0) }.first
        }
        let text = try XCTUnwrap(textView(in: host))
        XCTAssertTrue(text.string.hasSuffix("batch 39 complete\n"))
        XCTAssertLessThan(text.string.utf8.count, 66_000)
        XCTAssertGreaterThan(text.bounds.width, 400)
        let scroll = try XCTUnwrap(text.enclosingScrollView)
        XCTAssertGreaterThanOrEqual(scroll.contentView.bounds.maxY, text.bounds.maxY - 30, "live logs should follow the latest output")
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("webuildfy-action-logs.png"))
    }
}
