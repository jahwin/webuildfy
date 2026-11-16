import Foundation

struct GitParentRepo: Identifiable, Equatable, Sendable {
    var path: String
    var relativePath: String
    var id: String { path }
}

struct GitChangedFile: Identifiable, Equatable, Sendable {
    var path: String
    var stagedStatus: String
    var unstagedStatus: String
    var isUntracked: Bool
    var id: String { path }
}

struct GitBranchInfo: Identifiable, Equatable, Sendable {
    var name: String
    var upstream: String?
    var isCurrent: Bool
    var isRemote: Bool = false
    var id: String { isRemote ? "remote:\(name)" : name }
}

struct GitStatus: Equatable, Sendable {
    var isRepo: Bool
    var folderPath: String
    var gitRootPath: String?
    var usesParentRepo: Bool
    var parentGitRepos: [GitParentRepo]
    var branch: String?
    var upstream: String?
    var ahead: Int
    var behind: Int
    var files: [GitChangedFile]
    var stagedCount: Int
    var unstagedCount: Int
    var untrackedCount: Int
    var hasChanges: Bool
    var changeCount: Int

    static func empty(folderPath: String, parentGitRepos: [GitParentRepo] = []) -> GitStatus {
        GitStatus(
            isRepo: false,
            folderPath: folderPath,
            gitRootPath: nil,
            usesParentRepo: false,
            parentGitRepos: parentGitRepos,
            branch: nil,
            upstream: nil,
            ahead: 0,
            behind: 0,
            files: [],
            stagedCount: 0,
            unstagedCount: 0,
            untrackedCount: 0,
            hasChanges: false,
            changeCount: 0
        )
    }
}

struct GitFileDiff: Equatable, Sendable {
    var path: String
    var diff: String
    var isUntracked: Bool
}

struct GitBranchesResult: Equatable, Sendable {
    var currentBranch: String?
    var branches: [GitBranchInfo]
    var baseBranches: [GitBranchInfo]
}

struct GitCommandResult: Equatable, Sendable {
    var ok: Bool
    var stdout: String
    var stderr: String
}

struct GitManagementError: Error, LocalizedError, Sendable {
    var message: String
    var errorDescription: String? { message }
}

enum GitBaseBranchPreference {
    static func branchID(for repository: String) -> String? {
        UserDefaults.standard.string(forKey: key(repository))
    }

    static func save(branchID: String?, for repository: String) {
        UserDefaults.standard.set(branchID, forKey: key(repository))
    }

    private static func key(_ repository: String) -> String {
        "webuildfy:git-base:\(repository)"
    }
}

enum GitRootPreference {
    private static let prefix = "webuildfy:git-root:"

    static func path(for projectId: Int) -> String? {
        let value = UserDefaults.standard.string(forKey: key(projectId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func save(projectId: Int, path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: key(projectId))
        } else {
            UserDefaults.standard.set(trimmed, forKey: key(projectId))
        }
    }

    private static func key(_ projectId: Int) -> String {
        prefix + String(projectId)
    }
}

enum GitManagementService {
    static func loadStatus(folderPath: String, gitRootOverride: String?) throws -> GitStatus {
        let context = try resolveContext(folderPath: folderPath, gitRootOverride: gitRootOverride)
        return try buildStatus(context)
    }

    static func initializeRepository(folderPath: String) throws -> GitStatus {
        let folder = standardized(folderPath)
        if hasGitMetadata(folder) {
            throw GitManagementError(message: "This folder is already a git repository.")
        }
        let result = runGit(in: folder, arguments: ["init"])
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to initialize repository."))
        }
        return try buildStatus(try resolveContext(folderPath: folder, gitRootOverride: nil))
    }

    static func stage(folderPath: String, gitRootOverride: String?, paths: [String]?) throws -> GitStatus {
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        var args = ["add", "--"]
        if let paths, !paths.isEmpty {
            args.append(contentsOf: paths)
        } else {
            args.append(".")
        }
        let result = runGit(in: context.gitRootPath, arguments: args)
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to stage changes."))
        }
        return try buildStatus(context)
    }

    static func unstage(folderPath: String, gitRootOverride: String?, paths: [String]?) throws -> GitStatus {
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        var args = ["reset", "HEAD", "--"]
        if let paths, !paths.isEmpty {
            args.append(contentsOf: paths)
        } else {
            args.append(".")
        }
        let result = runGit(in: context.gitRootPath, arguments: args)
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to unstage changes."))
        }
        return try buildStatus(context)
    }

    static func commit(folderPath: String, gitRootOverride: String?, message: String) throws -> GitStatus {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitManagementError(message: "Commit message is required.")
        }
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        let stageResult = runGit(in: context.gitRootPath, arguments: ["add", "--all"])
        guard stageResult.ok else {
            throw GitManagementError(message: failureMessage(stageResult, fallback: "Failed to stage changes."))
        }
        let result = runGit(in: context.gitRootPath, arguments: ["commit", "-m", trimmed])
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to commit changes."))
        }
        return try buildStatus(context)
    }

    static func pull(folderPath: String, gitRootOverride: String?) throws -> GitStatus {
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        let result = runGit(in: context.gitRootPath, arguments: ["pull", "--ff-only"])
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to pull changes."))
        }
        return try buildStatus(context)
    }

    static func fetch(folderPath: String, gitRootOverride: String?) throws -> GitStatus {
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        _ = try preferredRemote(gitRootPath: context.gitRootPath)
        let result = runGit(in: context.gitRootPath, arguments: ["fetch", "--all", "--prune"])
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to fetch from remote."))
        }
        return try buildStatus(context)
    }

    static func push(
        folderPath: String, gitRootOverride: String?, expectedBranch: String? = nil, proposedName: String? = nil
    ) throws -> GitStatus {
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        let status = try buildStatus(context)
        if let expectedBranch, status.branch != expectedBranch {
            throw GitManagementError(message: "The current branch changed. Refresh and try pushing again.")
        }
        if let proposedName, let branch = publishableBranchName(status.branch), proposedName != branch {
            return try publishRenamedBranch(context, status: status, branch: branch, name: proposedName)
        }
        let result: GitCommandResult
        if status.upstream == nil {
            guard let branch = publishableBranchName(status.branch) else {
                throw GitManagementError(message: "Create a branch before pushing. Detached HEAD cannot be published.")
            }
            let remote = try preferredRemote(gitRootPath: context.gitRootPath)
            let ref = "refs/heads/\(branch)"
            result = runGit(in: context.gitRootPath, arguments: ["push", "--set-upstream", "--", remote, "\(ref):\(ref)"])
        } else {
            result = runGit(in: context.gitRootPath, arguments: ["push"])
        }
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to push changes."))
        }
        return try buildStatus(context)
    }

    private static func publishRenamedBranch(
        _ context: RepoGitContext, status: GitStatus, branch: String, name: String
    ) throws -> GitStatus {
        let root = context.gitRootPath
        guard status.upstream == nil else {
            throw GitManagementError(message: "This branch already has an upstream. Refresh and push it under its current name.")
        }
        try validateNewBranchName(name, in: root)
        let remote = try preferredRemote(gitRootPath: root)
        let ref = "refs/heads/\(name)"
        let existing = runGit(in: root, arguments: ["ls-remote", "--refs", "--", remote, ref])
        guard existing.ok else {
            throw GitManagementError(message: failureMessage(existing, fallback: "Could not check the suggested branch name on the remote."))
        }
        guard existing.stdout.isEmpty else {
            throw GitManagementError(message: "A remote branch named \(name) already exists. Edit the suggested name or push as-is.")
        }
        let renamed = runGit(in: root, arguments: ["branch", "-m", "--", branch, name])
        guard renamed.ok else {
            throw GitManagementError(message: failureMessage(renamed, fallback: "Failed to rename branch."))
        }
        // The empty lease requires a new remote branch, even if an existing one could fast-forward.
        let pushed = runGit(in: root, arguments: ["push", "--set-upstream", "--force-with-lease=\(ref):", "--", remote, "\(ref):\(ref)"])
        guard pushed.ok else {
            let restored = runGit(in: root, arguments: ["branch", "-m", "--", name, branch])
            let message = failureMessage(pushed, fallback: "Failed to publish the new branch name.")
            throw GitManagementError(message: restored.ok ? message : "\(message)\nThe local branch is still named \(name).")
        }
        return try buildStatus(context)
    }

    static func discard(folderPath: String, gitRootOverride: String?, paths: [String]?) throws -> GitStatus {
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        let status = try buildStatus(context)
        guard status.hasChanges else { return status }
        try discardPaths(gitRootPath: context.gitRootPath, status: status, paths: paths)
        return try buildStatus(context)
    }

    static func fileDiff(folderPath: String, gitRootOverride: String?, filePath: String) throws -> GitFileDiff {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitManagementError(message: "File path is required.")
        }
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        let status = try buildStatus(context)
        guard let file = status.files.first(where: { $0.path == trimmed }) else {
            throw GitManagementError(message: "File not found in git status.")
        }

        if file.isUntracked {
            let absolute = childURL(root: context.gitRootPath, relative: trimmed)
            let content: String
            if let text = try? String(contentsOf: absolute, encoding: .utf8) {
                content = text
            } else {
                content = "(binary or unreadable)"
            }
            let diff = (["--- /dev/null", "+++ b/\(trimmed)"] + content.split(separator: "\n", omittingEmptySubsequences: false).map { "+\($0)" })
                .joined(separator: "\n")
            return GitFileDiff(path: trimmed, diff: diff, isUntracked: true)
        }

        var sections: [String] = []
        if !file.stagedStatus.isEmpty {
            let staged = runGit(in: context.gitRootPath, arguments: ["diff", "--cached", "--", trimmed])
            if !staged.stdout.isEmpty {
                sections.append(staged.stdout)
            }
        }
        if !file.unstagedStatus.isEmpty {
            let unstaged = runGit(in: context.gitRootPath, arguments: ["diff", "--", trimmed])
            if !unstaged.stdout.isEmpty {
                sections.append(unstaged.stdout)
            }
        }
        return GitFileDiff(path: trimmed, diff: sections.joined(separator: "\n\n"), isUntracked: false)
    }

    static func branches(gitRootPath: String) throws -> GitBranchesResult {
        let listed = runGit(
            in: gitRootPath,
            arguments: [
                "for-each-ref",
                "--sort=-committerdate",
                "--format=%(refname:lstrip=2)|%(upstream:lstrip=2)",
                "refs/heads/",
            ]
        )
        guard listed.ok else {
            throw GitManagementError(message: failureMessage(listed, fallback: "Failed to list branches."))
        }
        let currentResult = runGit(in: gitRootPath, arguments: ["rev-parse", "--abbrev-ref", "HEAD"])
        let current = currentResult.ok && currentResult.stdout != "HEAD" ? currentResult.stdout : nil
        let localBranches = listed.stdout.split(separator: "\n", omittingEmptySubsequences: true).map { line -> GitBranchInfo in
            let parts = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let name = parts.first ?? ""
            let upstream = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return GitBranchInfo(name: name, upstream: upstream.isEmpty ? nil : upstream, isCurrent: name == current)
        }
        let remoteBranches = listRemoteBranches(gitRootPath: gitRootPath)
        let localNames = Set(localBranches.map(\.name))
        let localUpstreams = Set(localBranches.compactMap(\.upstream))
        let remoteOnly = remoteBranches.filter {
            !localUpstreams.contains($0.name) && !localNames.contains(localBranchName(forRemoteRef: $0.name))
        }
        return GitBranchesResult(
            currentBranch: current, branches: localBranches + remoteOnly, baseBranches: localBranches + remoteBranches
        )
    }

    static func checkout(folderPath: String, gitRootOverride: String?, branchName: String, trackRemote: Bool = false) throws -> GitStatus {
        let name = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw GitManagementError(message: "Branch name is required.")
        }
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        if trackRemote {
            let localName = localBranchName(forRemoteRef: name)
            guard isValidBranchName(localName) else {
                throw GitManagementError(message: "Branch name contains invalid characters.")
            }
            let tracked = runGit(in: context.gitRootPath, arguments: ["switch", "--track", name])
            if tracked.ok {
                return try buildStatus(context)
            }
            if tracked.stderr.localizedCaseInsensitiveContains("already exists") {
                let existing = runGit(in: context.gitRootPath, arguments: ["switch", localName])
                guard existing.ok else {
                    throw GitManagementError(message: failureMessage(existing, fallback: "Failed to switch branch."))
                }
                return try buildStatus(context)
            }
            throw GitManagementError(message: failureMessage(tracked, fallback: "Failed to switch branch."))
        }
        let result = runGit(in: context.gitRootPath, arguments: ["switch", name])
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to switch branch."))
        }
        return try buildStatus(context)
    }

    static func createBranch(
        folderPath: String, gitRootOverride: String?, branchName: String, startPoint: String? = nil,
        baseBranchID: String? = nil
    ) throws -> GitStatus {
        let name = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = try requireRepo(folderPath: folderPath, gitRootOverride: gitRootOverride)
        let root = context.gitRootPath
        try validateNewBranchName(name, in: root)
        let start: String
        if let baseBranchID {
            let status = try buildStatus(context)
            guard !status.hasChanges else {
                throw GitManagementError(message: "Commit or stash your changes before creating a branch from the base.")
            }
            start = try syncBaseBranch(baseBranchID, currentBranch: status.branch, in: root)
        } else {
            start = startPoint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let base = runGit(in: root, arguments: ["rev-parse", "--verify", "--end-of-options", "\(start.isEmpty ? "HEAD" : start)^{commit}"])
        var args = ["switch", "-c", name]
        if baseBranchID != nil { args.append("--no-track") }
        if !start.isEmpty { args.append(contentsOf: ["--", baseBranchID != nil && base.ok ? base.stdout : start]) }
        let result = runGit(in: root, arguments: args)
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to create branch."))
        }
        if base.ok {
            let saved = runGit(in: root, arguments: ["config", "--local", "branch.\(name).webuildfy-base", base.stdout])
            guard saved.ok else {
                throw GitManagementError(message: "Created \(name), but could not save its starting commit. \(saved.stderr)")
            }
        }
        return try buildStatus(context)
    }

    private static func validateNewBranchName(_ name: String, in root: String) throws {
        guard isValidBranchName(name), !name.hasPrefix("-"),
              runGit(in: root, arguments: ["check-ref-format", "--branch", name]).ok else {
            throw GitManagementError(message: "Enter a valid branch name.")
        }
        guard !runGit(in: root, arguments: ["show-ref", "--verify", "--quiet", "refs/heads/\(name)"]).ok else {
            throw GitManagementError(message: "A local branch named \(name) already exists.")
        }
    }

    private static func syncBaseBranch(_ branchID: String, currentBranch: String?, in root: String) throws -> String {
        let target: String
        let remote: String
        let source: String
        let isRemote = branchID.hasPrefix("remote:")
        if isRemote {
            let name = String(branchID.dropFirst("remote:".count))
            let remotes = runGit(in: root, arguments: ["remote"]).stdout.split(whereSeparator: \.isNewline).map(String.init)
            guard let match = remotes.filter({ name.hasPrefix("\($0)/") }).max(by: { $0.count < $1.count }) else {
                throw GitManagementError(message: "The selected base branch's remote is no longer configured.")
            }
            remote = match
            source = "refs/heads/\(name.dropFirst(match.count + 1))"
            target = "refs/remotes/\(name)"
        } else {
            let name = branchID
            target = "refs/heads/\(name)"
            guard runGit(in: root, arguments: ["show-ref", "--verify", "--quiet", target]).ok else {
                throw GitManagementError(message: "The selected base branch no longer exists. Select another base branch.")
            }
            let configuredRemote = runGit(in: root, arguments: ["config", "--get", "branch.\(name).remote"]).stdout
            let configuredSource = runGit(in: root, arguments: ["config", "--get", "branch.\(name).merge"]).stdout
            let tracksRemote = !configuredRemote.isEmpty && configuredRemote != "." && configuredSource.hasPrefix("refs/heads/")
            remote = try tracksRemote ? configuredRemote : preferredRemote(gitRootPath: root)
            source = tracksRemote ? configuredSource : target
        }
        guard [target, source].allSatisfy({ runGit(in: root, arguments: ["check-ref-format", $0]).ok }) else {
            throw GitManagementError(message: "The selected base branch's ref is invalid.")
        }
        let updated: GitCommandResult
        if !isRemote && currentBranch == branchID {
            updated = runGit(in: root, arguments: ["pull", "--ff-only", "--no-rebase", "--", remote, source])
        } else if isRemote {
            updated = runGit(in: root, arguments: ["fetch", "--no-tags", "--", remote, "+\(source):\(target)"])
        } else {
            let trackingRef = "refs/remotes/\(remote)/\(source.dropFirst("refs/heads/".count))"
            let fetched = runGit(in: root, arguments: ["fetch", "--no-tags", "--", remote, "+\(source):\(trackingRef)"])
            if fetched.ok, !runGit(in: root, arguments: ["merge-base", "--is-ancestor", trackingRef, target]).ok {
                // Git enforces a fast-forward and protects branches checked out in other worktrees.
                updated = runGit(in: root, arguments: ["fetch", "--no-write-fetch-head", "--no-tags", "--", ".", "\(trackingRef):\(target)"])
            } else {
                updated = fetched
            }
        }
        guard updated.ok else {
            let name = branchID.replacingOccurrences(of: "remote:", with: "", options: .anchored)
            let details = failureMessage(updated, fallback: "Check the remote branch and try again.")
            throw GitManagementError(message: "Could not update base \(name).\n\(details)")
        }
        return target
    }

    static func branchChangeSummary(gitRootPath root: String, branch: String) throws -> String {
        let head = "refs/heads/\(branch)"
        let stored = runGit(in: root, arguments: ["config", "--get", "branch.\(branch).webuildfy-base"])
        let base: String
        if stored.ok {
            base = stored.stdout
        } else {
            let baseID = GitBaseBranchPreference.branchID(for: root)
            let defaultBase: String
            if let baseID, baseID.hasPrefix("remote:") {
                defaultBase = "refs/remotes/\(baseID.dropFirst("remote:".count))"
            } else if let baseID {
                defaultBase = "refs/heads/\(baseID)"
            } else {
                defaultBase = "refs/remotes/\(try preferredRemote(gitRootPath: root))/HEAD"
            }
            let fork = runGit(in: root, arguments: ["merge-base", "--", defaultBase, head])
            guard fork.ok else {
                throw GitManagementError(message: "Could not find the base for this branch. Select its base branch or push under the current name.")
            }
            base = fork.stdout
        }
        let diff = runGit(in: root, arguments: ["diff", "--no-ext-diff", "--no-textconv", base, head, "--"])
        guard diff.ok else {
            throw GitManagementError(message: failureMessage(diff, fallback: "Could not read the branch changes."))
        }
        let commits = runGit(in: root, arguments: ["log", "-20", "--format=%s", "\(base)..\(head)", "--"])
        guard !diff.stdout.isEmpty || (commits.ok && !commits.stdout.isEmpty) else {
            throw GitManagementError(message: "Commit your changes before generating a branch name.")
        }
        return truncate("Commits:\n\(commits.stdout)", limit: 2_000) + "\n\nDiff:\n" + truncate(diff.stdout, limit: 10_000)
    }

    static func changeSummary(gitRootPath: String, status: GitStatus) -> String {
        var parts: [String] = []
        let fileList = status.files.map { file -> String in
            if file.isUntracked { return "- \(file.path) (untracked)" }
            return "- \(file.path) (staged: \(file.stagedStatus.isEmpty ? "-" : file.stagedStatus), unstaged: \(file.unstagedStatus.isEmpty ? "-" : file.unstagedStatus))"
        }.joined(separator: "\n")
        parts.append("Changed files:\n\(fileList)")

        let staged = runGit(in: gitRootPath, arguments: ["diff", "--cached"])
        if !staged.stdout.isEmpty {
            parts.append("\nStaged diff:\n\(staged.stdout)")
        }
        let unstaged = runGit(in: gitRootPath, arguments: ["diff"])
        if !unstaged.stdout.isEmpty {
            parts.append("\nUnstaged diff:\n\(unstaged.stdout)")
        }
        for file in status.files.filter(\.isUntracked).prefix(6) {
            let absolute = childURL(root: gitRootPath, relative: file.path)
            if let content = try? String(contentsOf: absolute, encoding: .utf8) {
                parts.append("\nNew file \(file.path):\n\(truncate(content, limit: 1_800))")
            } else {
                parts.append("\nNew file \(file.path): (binary or unreadable)")
            }
        }
        return truncate(parts.joined(separator: "\n"), limit: 12_000)
    }

    static func parsePorcelainStatus(_ output: String) -> (
        branch: String?,
        upstream: String?,
        ahead: Int,
        behind: Int,
        files: [GitChangedFile]
    ) {
        var branch: String?
        var upstream: String?
        var ahead = 0
        var behind = 0
        var files: [GitChangedFile] = []
        let normalized = output.replacingOccurrences(of: "\r", with: "")

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.isEmpty { continue }
            if line.hasPrefix("##") {
                let header = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if let fresh = freshRepositoryBranch(header) {
                    branch = fresh
                    upstream = nil
                    continue
                }
                if let separator = header.range(of: "...") {
                    let name = String(header[..<separator.lowerBound]).trimmingCharacters(in: .whitespaces)
                    branch = name.isEmpty ? nil : name
                    let rest = header[separator.upperBound...].trimmingCharacters(in: .whitespaces)
                    let upstreamToken = rest.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    upstream = upstreamToken.isEmpty ? nil : upstreamToken
                } else {
                    let name = header.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    branch = name.isEmpty ? nil : name
                    upstream = nil
                }
                if let aheadMatch = header.range(of: #"ahead (\d+)"#, options: .regularExpression) {
                    let digits = header[aheadMatch].filter(\.isNumber)
                    ahead = Int(digits) ?? 0
                }
                if let behindMatch = header.range(of: #"behind (\d+)"#, options: .regularExpression) {
                    let digits = header[behindMatch].filter(\.isNumber)
                    behind = Int(digits) ?? 0
                }
                continue
            }

            guard line.count >= 3 else { continue }
            let stagedChar = line[line.startIndex]
            let unstagedChar = line[line.index(after: line.startIndex)]
            var rawPath = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if let rename = rawPath.range(of: " -> ") {
                rawPath = String(rawPath[rename.upperBound...])
            }
            let filePath = unescapeGitPath(rawPath)
            let stagedStatus = stagedChar == "?" ? "" : String(stagedChar).trimmingCharacters(in: .whitespaces)
            let unstagedStatus = unstagedChar == "?" ? "" : String(unstagedChar).trimmingCharacters(in: .whitespaces)
            files.append(
                GitChangedFile(
                    path: filePath,
                    stagedStatus: stagedStatus,
                    unstagedStatus: unstagedStatus,
                    isUntracked: stagedChar == "?" && unstagedChar == "?"
                )
            )
        }

        return (branch, upstream, ahead, behind, files)
    }

    static func freshRepositoryBranch(_ header: String) -> String? {
        let prefixes = ["No commits yet on ", "Initial commit on "]
        for prefix in prefixes where header.hasPrefix(prefix) {
            let name = String(header.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
        return nil
    }

    static func parentDepthLabel(relativePath: String) -> String {
        if relativePath == "." { return "same folder" }
        let upCount = relativePath.split(whereSeparator: { $0 == "/" || $0 == "\\" }).filter { $0 == ".." }.count
        return upCount == 1 ? "1 level up" : "\(upCount) levels up"
    }

    static func isValidBranchName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.hasSuffix("/"), !name.contains("..") else { return false }
        return name.range(of: #"^[A-Za-z0-9._/-]+$"#, options: .regularExpression) != nil
    }

    static func localBranchName(forRemoteRef ref: String) -> String {
        guard let slash = ref.firstIndex(of: "/") else { return ref }
        let local = String(ref[ref.index(after: slash)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? ref : local
    }

    static func publishableBranchName(_ branch: String?) -> String? {
        let name = branch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, name != "HEAD" else { return nil }
        return name
    }

    private struct GitContext {
        var folderPath: String
        var gitRootPath: String?
        var usesParentRepo: Bool
        var parentGitRepos: [GitParentRepo]
    }

    private struct RepoGitContext {
        var folderPath: String
        var gitRootPath: String
        var usesParentRepo: Bool
        var parentGitRepos: [GitParentRepo]
    }

    private static func requireRepo(folderPath: String, gitRootOverride: String?) throws -> RepoGitContext {
        let context = try resolveContext(folderPath: folderPath, gitRootOverride: gitRootOverride)
        guard let gitRootPath = context.gitRootPath else {
            throw GitManagementError(message: "This folder is not a git repository.")
        }
        return RepoGitContext(
            folderPath: context.folderPath,
            gitRootPath: gitRootPath,
            usesParentRepo: context.usesParentRepo,
            parentGitRepos: context.parentGitRepos
        )
    }

    private static func buildStatus(_ context: RepoGitContext) throws -> GitStatus {
        try buildStatus(
            GitContext(
                folderPath: context.folderPath,
                gitRootPath: context.gitRootPath,
                usesParentRepo: context.usesParentRepo,
                parentGitRepos: context.parentGitRepos
            )
        )
    }

    private static func resolveContext(folderPath: String, gitRootOverride: String?) throws -> GitContext {
        let folder = standardized(folderPath)
        let override = gitRootOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !override.isEmpty {
            let resolved = standardized(override)
            guard hasGitMetadata(resolved) else {
                throw GitManagementError(message: "Selected git repository path is invalid.")
            }
            return GitContext(
                folderPath: folder,
                gitRootPath: resolved,
                usesParentRepo: resolved != folder,
                parentGitRepos: []
            )
        }
        if hasGitMetadata(folder) {
            return GitContext(folderPath: folder, gitRootPath: folder, usesParentRepo: false, parentGitRepos: [])
        }
        return GitContext(
            folderPath: folder,
            gitRootPath: nil,
            usesParentRepo: false,
            parentGitRepos: findParentGitRepos(folderPath: folder)
        )
    }

    private static func buildStatus(_ context: GitContext) throws -> GitStatus {
        guard let gitRootPath = context.gitRootPath else {
            return .empty(folderPath: context.folderPath, parentGitRepos: context.parentGitRepos)
        }
        let statusResult = runGit(in: gitRootPath, arguments: ["status", "--porcelain=v1", "-b"])
        if !statusResult.ok && statusResult.stdout.isEmpty {
            throw GitManagementError(message: failureMessage(statusResult, fallback: "Failed to read git status."))
        }
        let parsed = parsePorcelainStatus(statusResult.stdout)
        let stagedCount = parsed.files.filter { !$0.stagedStatus.isEmpty && $0.stagedStatus != "?" }.count
        let unstagedCount = parsed.files.filter { !$0.unstagedStatus.isEmpty && $0.unstagedStatus != "?" && !$0.isUntracked }.count
        let untrackedCount = parsed.files.filter(\.isUntracked).count
        return GitStatus(
            isRepo: true,
            folderPath: context.folderPath,
            gitRootPath: gitRootPath,
            usesParentRepo: context.usesParentRepo,
            parentGitRepos: [],
            branch: parsed.branch,
            upstream: parsed.upstream,
            ahead: parsed.ahead,
            behind: parsed.behind,
            files: parsed.files,
            stagedCount: stagedCount,
            unstagedCount: unstagedCount,
            untrackedCount: untrackedCount,
            hasChanges: !parsed.files.isEmpty,
            changeCount: parsed.files.count
        )
    }

    private static func discardPaths(gitRootPath: String, status: GitStatus, paths: [String]?) throws {
        let targets = (paths?.isEmpty == false ? paths! : status.files.map(\.path))
        for filePath in targets {
            guard let file = status.files.first(where: { $0.path == filePath }) else { continue }
            if file.isUntracked {
                let clean = runGit(in: gitRootPath, arguments: ["clean", "-f", "--", filePath])
                guard clean.ok else {
                    throw GitManagementError(message: failureMessage(clean, fallback: "Failed to discard untracked file: \(filePath)"))
                }
                continue
            }
            let restore = runGit(
                in: gitRootPath,
                arguments: ["restore", "--source=HEAD", "--staged", "--worktree", "--", filePath]
            )
            guard restore.ok else {
                throw GitManagementError(message: failureMessage(restore, fallback: "Failed to discard changes: \(filePath)"))
            }
        }
    }

    private static func findParentGitRepos(folderPath: String) -> [GitParentRepo] {
        var repos: [GitParentRepo] = []
        var current = URL(fileURLWithPath: folderPath, isDirectory: true).standardizedFileURL
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        while current.standardizedFileURL.path != root.path {
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            if hasGitMetadata(parent.path) {
                repos.append(
                    GitParentRepo(
                        path: parent.path,
                        relativePath: relativePath(from: folderPath, to: parent.path)
                    )
                )
            }
            current = parent
        }
        return repos
    }

    static func relativePath(from folderPath: String, to parentPath: String) -> String {
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true).standardizedFileURL
        let parent = URL(fileURLWithPath: parentPath, isDirectory: true).standardizedFileURL
        if folder.path == parent.path { return "." }
        var current = folder
        var ups: [String] = []
        while current.path != parent.path && current.path != "/" {
            ups.append("..")
            let next = current.deletingLastPathComponent()
            if next.path == current.path { break }
            current = next
        }
        guard current.path == parent.path else { return parent.path }
        return ups.joined(separator: "/")
    }

    private static func preferredRemote(gitRootPath: String) throws -> String {
        let result = runGit(in: gitRootPath, arguments: ["remote"])
        guard result.ok else {
            throw GitManagementError(message: failureMessage(result, fallback: "Failed to read git remotes."))
        }
        let remotes = result.stdout
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if remotes.contains("origin") { return "origin" }
        if let first = remotes.first { return first }
        throw GitManagementError(message: "No git remote is configured. Add a remote before pushing or fetching.")
    }

    private static func listRemoteBranches(gitRootPath: String) -> [GitBranchInfo] {
        let listed = runGit(
            in: gitRootPath,
            arguments: ["for-each-ref", "--sort=-committerdate", "--format=%(refname:lstrip=2)", "refs/remotes/"]
        )
        guard listed.ok else { return [] }
        return listed.stdout.split(whereSeparator: \.isNewline).compactMap { line -> GitBranchInfo? in
            let name = String(line)
            guard !name.hasSuffix("/HEAD") else { return nil }
            return GitBranchInfo(name: name, upstream: nil, isCurrent: false, isRemote: true)
        }
    }

    private static func hasGitMetadata(_ folderPath: String) -> Bool {
        FileManager.default.fileExists(atPath: (folderPath as NSString).appendingPathComponent(".git"))
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func childURL(root: String, relative: String) -> URL {
        var url = URL(fileURLWithPath: root, isDirectory: true)
        for part in relative.split(separator: "/") where part != "." && part != ".." && !part.isEmpty {
            url.appendPathComponent(String(part))
        }
        return url
    }

    static func unescapeGitPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else { return trimmed }
        let inner = trimmed.dropFirst().dropLast()
        var result = ""
        var index = inner.startIndex
        while index < inner.endIndex {
            if inner[index] == "\\", inner.index(after: index) < inner.endIndex {
                let nextIndex = inner.index(after: index)
                let next = inner[nextIndex]
                if next == "n" {
                    result.append("\n")
                    index = inner.index(after: nextIndex)
                    continue
                }
                if next == "t" {
                    result.append("\t")
                    index = inner.index(after: nextIndex)
                    continue
                }
                if next == "\\" || next == "\"" {
                    result.append(next)
                    index = inner.index(after: nextIndex)
                    continue
                }
                if let octal = octalEscape(in: inner, from: nextIndex) {
                    if let scalar = UnicodeScalar(octal.value) {
                        result.append(Character(scalar))
                    }
                    index = octal.end
                    continue
                }
            }
            result.append(inner[index])
            index = inner.index(after: index)
        }
        return result
    }

    private static func octalEscape(in text: Substring, from index: Substring.Index) -> (value: UInt32, end: Substring.Index)? {
        var value: UInt32 = 0
        var cursor = index
        var digits = 0
        while digits < 3, cursor < text.endIndex, let number = text[cursor].wholeNumberValue, number < 8 {
            value = value * 8 + UInt32(number)
            cursor = text.index(after: cursor)
            digits += 1
        }
        guard digits == 3 else { return nil }
        return (value, cursor)
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let end = text.index(text.startIndex, offsetBy: limit)
        return "\(text[..<end])\n\n...[truncated]"
    }

    private static func failureMessage(_ result: GitCommandResult, fallback: String) -> String {
        if !result.stderr.isEmpty { return result.stderr }
        if !result.stdout.isEmpty { return result.stdout }
        return fallback
    }

    static func runGit(in directory: String, arguments: [String]) -> GitCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitExecutable())
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GCM_INTERACTIVE"] = "Never"
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        let group = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutData = stdoutHandle.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrData = stderrHandle.readDataToEndOfFile()
            group.leave()
        }

        do {
            try process.run()
            process.waitUntilExit()
            group.wait()
            let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
            let stderr = String(data: stderrData, encoding: .utf8) ?? ""
            return GitCommandResult(
                ok: process.terminationStatus == 0,
                stdout: stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                stderr: stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        } catch {
            group.wait()
            return GitCommandResult(ok: false, stdout: "", stderr: error.localizedDescription)
        }
    }

    private static func gitExecutable() -> String {
        let candidates = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        if let match = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return match
        }
        return "/usr/bin/git"
    }
}
