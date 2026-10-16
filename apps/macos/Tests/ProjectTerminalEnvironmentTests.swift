import XCTest
@testable import WebuildfyMac

final class ProjectTerminalEnvironmentTests: XCTestCase {
    func testMergedPathKeepsPreferredDirectoriesFirstAndDropsDuplicates() {
        let path = ProjectTerminalEnvironment.mergedPath(
            preferred: ["/opt/homebrew/bin", "/Users/me/.nvm/versions/node/v22.0.0/bin"],
            login: ["/opt/homebrew/bin", "/usr/bin"],
            current: ["/usr/bin", "/bin", ""]
        )

        XCTAssertEqual(
            path,
            "/opt/homebrew/bin:/Users/me/.nvm/versions/node/v22.0.0/bin:/usr/bin:/bin"
        )
    }

    func testMissingDirectoryIsRejected() {
        let missing = NSTemporaryDirectory() + "webuildfy-terminal-missing-\(UUID().uuidString)"
        XCTAssertEqual(
            ProjectTerminalEnvironment.directoryError(at: missing),
            "Working directory does not exist."
        )
    }

    func testEnvironmentUsesAColorTerminal() {
        let directory = FileManager.default.temporaryDirectory.path
        let values = ProjectTerminalEnvironment.environment(for: directory)
        XCTAssertTrue(values.contains("TERM=xterm-256color"))
        XCTAssertTrue(values.contains("FORCE_COLOR=1"))
        XCTAssertTrue(values.contains("NODE_OPTIONS=--dns-result-order=ipv4first"))
        XCTAssertTrue(values.contains { $0.hasPrefix("PWD=") })
        XCTAssertFalse(values.contains { $0.hasPrefix("NODE_PATH=") })
    }

    func testFileIsNotAWorkingDirectory() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-terminal-file-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: Data("ok".utf8))
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(
            ProjectTerminalEnvironment.directoryError(at: url.path),
            "Working directory is not a folder."
        )
    }
}
