import XCTest
@testable import WebuildfyMac

final class ProjectActionLogMergeTests: XCTestCase {
    func testEmptyHostLogKeepsLocalPortError() {
        let local = "\n[error] Preview address http://127.0.0.1:3000/ is already in use. Stop its server or choose another port before starting this action.\n"
        let merged = ProjectWorkspaceViewModel.mergedActionLogs(local: local, remote: "")
        XCTAssertTrue(merged.contains("already in use"))
    }

    func testHostLogKeepsProcessFailureWhenLocalIsEmpty() {
        let remote = "Error: listen EADDRINUSE: address already in use :::3000\n[Process exited with code 1]\n"
        let merged = ProjectWorkspaceViewModel.mergedActionLogs(local: "", remote: remote)
        XCTAssertEqual(merged, remote)
    }

    func testLocalErrorIsAppendedWhenHostSnapshotMissedIt() {
        let remote = "ready on 3000\n"
        let local = "[error] Preview address http://localhost:3000/ is already in use.\n"
        let merged = ProjectWorkspaceViewModel.mergedActionLogs(local: local, remote: remote)
        XCTAssertTrue(merged.contains("ready on 3000"))
        XCTAssertTrue(merged.contains("already in use"))
    }
}
