import XCTest
@testable import WebuildfyMac

final class GitManagementTests: XCTestCase {
    func testPorcelainParsesBranchSyncAndFiles() {
        let output = """
        ## main...origin/main [ahead 2, behind 1]
         M src/App.swift
        M  src/Staged.swift
        MM src/Both.swift
        ?? src/New File.swift
        R  old/Name.swift -> new/Name.swift
        """
        let parsed = GitManagementService.parsePorcelainStatus(output)
        XCTAssertEqual(parsed.branch, "main")
        XCTAssertEqual(parsed.upstream, "origin/main")
        XCTAssertEqual(parsed.ahead, 2)
        XCTAssertEqual(parsed.behind, 1)
        XCTAssertEqual(parsed.files.map(\.path), [
            "src/App.swift",
            "src/Staged.swift",
            "src/Both.swift",
            "src/New File.swift",
            "new/Name.swift",
        ])
        XCTAssertEqual(parsed.files[0].unstagedStatus, "M")
        XCTAssertTrue(parsed.files[0].stagedStatus.isEmpty)
        XCTAssertEqual(parsed.files[1].stagedStatus, "M")
        XCTAssertTrue(parsed.files[3].isUntracked)
        XCTAssertFalse(parsed.files[2].stagedStatus.isEmpty)
        XCTAssertFalse(parsed.files[2].unstagedStatus.isEmpty)
    }

    func testFreshRepositoryHeaderUsesRealBranch() {
        let parsed = GitManagementService.parsePorcelainStatus("## No commits yet on master\n")
        XCTAssertEqual(parsed.branch, "master")
        XCTAssertNil(parsed.upstream)
    }

    func testDetachedHeadIsReported() {
        let parsed = GitManagementService.parsePorcelainStatus("## HEAD (no branch)\n")
        XCTAssertEqual(parsed.branch, "HEAD")
        XCTAssertNil(parsed.upstream)
        XCTAssertTrue(parsed.files.isEmpty)
    }

    func testParentDepthLabel() {
        XCTAssertEqual(GitManagementService.parentDepthLabel(relativePath: "."), "same folder")
        XCTAssertEqual(GitManagementService.parentDepthLabel(relativePath: ".."), "1 level up")
        XCTAssertEqual(GitManagementService.parentDepthLabel(relativePath: "../.."), "2 levels up")
    }

    func testBranchNameRules() {
        XCTAssertTrue(GitManagementService.isValidBranchName("feature/login"))
        XCTAssertFalse(GitManagementService.isValidBranchName("feature..login"))
        XCTAssertFalse(GitManagementService.isValidBranchName("/feature"))
        XCTAssertFalse(GitManagementService.isValidBranchName("feature/"))
        XCTAssertFalse(GitManagementService.isValidBranchName("feature name"))
    }

    func testQuotedGitPathUnescapes() {
        XCTAssertEqual(GitManagementService.unescapeGitPath(#""src/My\tFile.swift""#), "src/My\tFile.swift")
        XCTAssertEqual(GitManagementService.unescapeGitPath("src/Plain.swift"), "src/Plain.swift")
    }

    func testRepositoryRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("webuildfy-git-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let child = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)

        var status = try GitManagementService.loadStatus(folderPath: child.path, gitRootOverride: nil)
        XCTAssertFalse(status.isRepo)

        let initResult = GitManagementService.runGit(in: root.path, arguments: ["init"])
        XCTAssertTrue(initResult.ok, initResult.stderr)

        status = try GitManagementService.loadStatus(folderPath: child.path, gitRootOverride: nil)
        XCTAssertFalse(status.isRepo)
        XCTAssertFalse(status.parentGitRepos.isEmpty)

        status = try GitManagementService.loadStatus(folderPath: child.path, gitRootOverride: root.path)
        XCTAssertTrue(status.isRepo)
        XCTAssertTrue(status.usesParentRepo)

        XCTAssertThrowsError(try GitManagementService.loadStatus(folderPath: child.path, gitRootOverride: child.path)) { error in
            XCTAssertTrue(error.localizedDescription.lowercased().contains("invalid"))
        }

        try "hello\n".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        status = try GitManagementService.loadStatus(folderPath: root.path, gitRootOverride: nil)
        let initialBranch = try XCTUnwrap(status.branch)
        XCTAssertEqual(status.files.map(\.path), ["notes.txt"])
        XCTAssertTrue(status.files[0].isUntracked)

        let diff = try GitManagementService.fileDiff(folderPath: root.path, gitRootOverride: nil, filePath: "notes.txt")
        XCTAssertTrue(diff.isUntracked)
        XCTAssertTrue(diff.diff.contains("+hello"))

        status = try GitManagementService.stage(folderPath: root.path, gitRootOverride: nil, paths: ["notes.txt"])
        XCTAssertEqual(status.files.first?.stagedStatus, "A")
        status = try GitManagementService.unstage(folderPath: root.path, gitRootOverride: nil, paths: ["notes.txt"])
        XCTAssertTrue(status.files.first?.isUntracked == true)

        XCTAssertTrue(GitManagementService.runGit(in: root.path, arguments: ["config", "user.email", "test@example.com"]).ok)
        XCTAssertTrue(GitManagementService.runGit(in: root.path, arguments: ["config", "user.name", "Test"]).ok)

        status = try GitManagementService.commit(folderPath: root.path, gitRootOverride: nil, message: "feat: add notes")
        XCTAssertEqual(status.changeCount, 0)
        XCTAssertEqual(status.branch, initialBranch)

        status = try GitManagementService.createBranch(folderPath: root.path, gitRootOverride: nil, branchName: "feature/login")
        XCTAssertEqual(status.branch, "feature/login")
        let branches = try GitManagementService.branches(gitRootPath: root.path)
        XCTAssertTrue(branches.branches.contains { $0.name == "feature/login" && $0.isCurrent })

        try "changed\n".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let editDiff = try GitManagementService.fileDiff(folderPath: root.path, gitRootOverride: nil, filePath: "notes.txt")
        XCTAssertTrue(editDiff.diff.contains("-hello"))
        XCTAssertTrue(editDiff.diff.contains("+changed"))

        status = try GitManagementService.discard(folderPath: root.path, gitRootOverride: nil, paths: ["notes.txt"])
        XCTAssertEqual(status.changeCount, 0)

        status = try GitManagementService.checkout(folderPath: root.path, gitRootOverride: nil, branchName: initialBranch)
        XCTAssertEqual(status.branch, initialBranch)
    }

    func testCommitMessageDropsReasoning() {
        let message = try? GitCommitMessageService.normalizeCommitMessage(
            "<think>planning the summary</think>\nfeat: add source control\n\nShows changed files and commits them."
        )
        XCTAssertEqual(message, "feat: add source control\n\nShows changed files and commits them.")
    }
}
