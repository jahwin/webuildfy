import AppKit
import SwiftUI

struct WorkspaceGitManagementModal: View {
    let project: Project
    let databaseURL: URL?
    let onClose: () -> Void
    let onProjectBadge: (_ branch: String?, _ changeCount: Int) -> Void

    @State private var activeFolderProjectId: Int
    @State private var gitRootPath: String?
    @State private var status: GitStatus
    @State private var branchList: GitBranchesResult?
    @State private var baseBranchID: String?
    @State private var isLoading = false
    @State private var isBusy = false
    @State private var isGeneratingMessage = false
    @State private var isGeneratingBranchName = false
    @State private var isPublishOpen = false
    @State private var publishBranchName = ""
    @State private var suggestedBranchName: String?
    @State private var publishError: String?
    @State private var isLoadingBranches = false
    @State private var isFetching = false
    @State private var error: String?
    @State private var commitMessage = ""
    @State private var selectedFile: GitChangedFile?
    @State private var selectedDiff: GitFileDiff?
    @State private var isDiffLoading = false
    @State private var diffError: String?
    @State private var hasLoaded = false
    @State private var confirmDiscardAll = false
    @State private var commitFocused = false

    init(
        project: Project,
        databaseURL: URL?,
        onClose: @escaping () -> Void,
        onProjectBadge: @escaping (_ branch: String?, _ changeCount: Int) -> Void
    ) {
        self.project = project
        self.databaseURL = databaseURL
        self.onClose = onClose
        self.onProjectBadge = onProjectBadge
        _activeFolderProjectId = State(initialValue: project.id)
        _gitRootPath = State(initialValue: GitRootPreference.path(for: project.id))
        _status = State(initialValue: .empty(folderPath: project.path))
    }

    var body: some View {
        ZStack {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(0.62)
            }
            .ignoresSafeArea()
            .onTapGesture(perform: onClose)

            panel
                .frame(minWidth: 520, idealWidth: 640, maxWidth: 640, minHeight: 420, idealHeight: 640, maxHeight: 704)
                .padding(24)

            if let selectedFile {
                GitFileDiffModal(
                    file: selectedFile,
                    diff: selectedDiff,
                    isLoading: isDiffLoading,
                    isBusy: isBusy,
                    error: diffError,
                    onClose: closeDiff,
                    onDiscard: { Task { await discard(paths: [selectedFile.path], closeDiffOnSuccess: true) } }
                )
            }
        }
        .background(GitKeyMonitor(onEscape: handleEscape, onCommit: commitFromKeyboard, isCommitEnabled: { commitFocused && !isPublishOpen }))
        .onExitCommand(perform: handleEscape)
        .task(id: statusLoadID) {
            await reloadStatus()
        }
        .alert("Discard all changes?", isPresented: $confirmDiscardAll) {
            Button("Discard", role: .destructive) {
                Task { await discard(paths: nil, closeDiffOnSuccess: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Discard all \(status.changeCount) changed file\(status.changeCount == 1 ? "" : "s")? This cannot be undone.")
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            if !hasLoaded && isLoading {
                loadingBody
            } else if !status.isRepo {
                emptyBody
            } else {
                repoBody
            }
            if let message = error, !message.isEmpty {
                errorFooter(message)
            }
        }
        .background(GitChrome.panel.opacity(0.98))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.55), radius: 32, y: 24)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(GitChrome.violet.opacity(0.9))

            HStack(spacing: 6) {
                Text("Source Control")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(Color.white.opacity(0.28))
                Text(ProjectDisplayLogic.displayName(for: project))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(1)

            if showFolderSwitcher {
                GitFolderMenu(
                    folders: workspaceFolders,
                    activeFolderId: activeFolderProjectId,
                    disabled: controlsDisabled,
                    onSelect: changeFolder
                )
            }

            if status.isRepo {
                GitBranchMenu(
                    currentBranch: status.branch,
                    syncLabel: syncLabel,
                    branches: branchList?.branches ?? [],
                    baseBranches: branchList?.baseBranches ?? [],
                    baseBranchID: baseBranchID,
                    onSetBase: setBaseBranch,
                    isLoadingBranches: isLoadingBranches,
                    disabled: controlsDisabled,
                    onOpen: { Task { await loadBranches() } },
                    onCheckout: { name, trackRemote in
                        await checkout(name, trackRemote: trackRemote)
                    },
                    onCreate: { name in
                        await createBranch(name)
                    },
                    isFetching: isFetching,
                    onFetch: {
                        await fetch()
                    }
                )
            } else if hasLoaded {
                Text(branchLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.62))
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                iconButton(systemImage: "arrow.clockwise", help: "Refresh", isEnabled: !isLoading && !controlsDisabled, showsSpinner: isLoading) {
                    Task { await reloadStatus() }
                }
                iconButton(systemImage: "xmark", help: "Close", isEnabled: true, showsSpinner: false, action: onClose)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(GitChrome.panel)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .zIndex(3)
    }

    private var loadingBody: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading git status...")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.62))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("This folder is not a git repository.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.72))
                Text(activeFolder.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .textSelection(.enabled)
                    .padding(.top, 8)

                Button {
                    Task { await initializeRepository() }
                } label: {
                    HStack(spacing: 6) {
                        if isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text("Initialize repository")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(GitChrome.violet.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(GitChrome.violet.opacity(0.32), lineWidth: 1)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(controlsDisabled)
                .padding(.top, 16)

                if !status.parentGitRepos.isEmpty {
                    Text("PARENT FOLDERS WITH GIT")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(Color.white.opacity(0.42))
                        .padding(.top, 20)
                        .padding(.bottom, 10)

                    VStack(spacing: 6) {
                        ForEach(status.parentGitRepos) { repo in
                            Button {
                                useParentRepository(repo.path)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(repo.path)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(Color.white.opacity(0.82))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(GitManagementService.parentDepthLabel(relativePath: repo.relativePath))
                                            .font(.system(size: 9))
                                            .foregroundStyle(Color.white.opacity(0.42))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Text("Use repo")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(GitChrome.sky)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.02), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                                }
                            }
                            .buttonStyle(WorkspaceButtonStyle())
                            .disabled(controlsDisabled)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var repoBody: some View {
        VStack(spacing: 0) {
            if status.usesParentRepo, let root = status.gitRootPath {
                HStack(alignment: .center, spacing: 12) {
                    Text("Using parent repository at \(root)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color(red: 224 / 255, green: 242 / 255, blue: 254 / 255).opacity(0.92))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Use this folder only") {
                        updateGitRoot(nil)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .disabled(controlsDisabled)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.2), lineWidth: 1)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }

            commitCard
                .padding(.horizontal, 16)
                .padding(.top, 12)

            HStack {
                Text("CHANGES")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(0.55))
                Spacer()
                Text("\(status.changeCount)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ScrollView {
                if status.files.isEmpty {
                    Text("Working tree clean.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 12)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(status.files) { file in
                            fileRow(file)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            actionsBar
        }
    }

    private var commitCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("COMMIT MESSAGE")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Color.white.opacity(0.45))

            ZStack(alignment: .topTrailing) {
                GitCommitEditor(text: $commitMessage, isFocused: $commitFocused, isDisabled: controlsDisabled)
                    .frame(minHeight: 68)
                    .padding(.trailing, 58)
                    .padding(6)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(commitFocused ? GitChrome.violet.opacity(0.45) : Color.white.opacity(0.1), lineWidth: 1)
                    }

                if commitMessage.isEmpty {
                    Text("Summarize your changes (⌘↩ to commit on \"\(branchLabel)\")")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.32))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    Task { await generateCommitMessage() }
                } label: {
                    HStack(spacing: 4) {
                        if isGeneratingMessage {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text("AI")
                    }
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.18), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(GitChrome.violet.opacity(0.28), lineWidth: 1)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(controlsDisabled || status.changeCount == 0)
                .help("Generate commit message with OpenAI")
                .padding(8)
            }

            HStack(alignment: .center, spacing: 12) {
                Text(commitHint)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.42))
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    syncButton(title: "Fetch", systemImage: "arrow.triangle.2.circlepath", help: "Download remote branches") {
                        Task { await fetch() }
                    }
                    if status.behind > 0 {
                        syncButton(title: "Pull \(status.behind)", systemImage: "arrow.down.to.line", help: "Update this branch from its upstream") {
                            Task { await pull() }
                        }
                    }
                    if showPush {
                        syncButton(
                            title: pushTitle,
                            systemImage: "arrow.up.from.line",
                            help: status.upstream == nil ? "Publish this branch and set its upstream" : "Push commits to the remote"
                        ) {
                            beginPush()
                        }
                        .popover(isPresented: $isPublishOpen, arrowEdge: .bottom) {
                            publishOptions
                        }
                    }
                    Button {
                        Task { await commit() }
                    } label: {
                        HStack(spacing: 6) {
                            if isBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            Text("Commit")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 239 / 255, green: 246 / 255, blue: 255 / 255))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(GitChrome.commit.opacity(0.88), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(controlsDisabled || commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || status.changeCount == 0)
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.02), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private var actionsBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                actionButton(title: "Stage all", systemImage: "plus", isEnabled: !controlsDisabled && status.changeCount > 0) {
                    Task { await stage(paths: nil) }
                }
                actionButton(title: "Unstage all", systemImage: "minus", isEnabled: !controlsDisabled && status.stagedCount > 0) {
                    Task { await unstage(paths: nil) }
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
            }

            Spacer(minLength: 8)

            actionButton(
                title: "Discard all",
                systemImage: "arrow.uturn.backward",
                isEnabled: !controlsDisabled && status.changeCount > 0,
                isDanger: true
            ) {
                confirmDiscardAll = true
            }
            .padding(2)
            .background(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.16), lineWidth: 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.02))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func fileRow(_ file: GitChangedFile) -> some View {
        GitFileRow(
            file: file,
            disabled: controlsDisabled,
            onOpen: { Task { await openDiff(file) } },
            onDiscard: { Task { await discard(paths: [file.path], closeDiffOnSuccess: selectedFile?.path == file.path) } },
            onStage: { Task { await stage(paths: [file.path]) } },
            onUnstage: { Task { await unstage(paths: [file.path]) } }
        )
    }

    private func errorFooter(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 11))
            .foregroundStyle(GitChrome.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.03))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
    }

    private func iconButton(
        systemImage: String,
        help: String,
        isEnabled: Bool,
        showsSpinner: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if showsSpinner {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .frame(width: 28, height: 28)
            .foregroundStyle(Color.white.opacity(0.82))
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(!isEnabled)
        .help(help)
    }

    private func syncButton(title: String, systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.84))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(controlsDisabled)
        .help(help)
    }

    private func actionButton(
        title: String,
        systemImage: String,
        isEnabled: Bool,
        isDanger: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isDanger ? Color(red: 254 / 255, green: 202 / 255, blue: 202 / 255) : Color.white.opacity(0.84))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.38)
    }

    private var workspaceFolders: [ProjectWorkspaceMember] {
        project.workspace?.projects ?? []
    }

    private var showFolderSwitcher: Bool {
        project.isWorkspace && workspaceFolders.count > 1
    }

    private var activeFolder: ProjectWorkspaceMember {
        if let match = workspaceFolders.first(where: { $0.id == activeFolderProjectId }) {
            return match
        }
        if let first = workspaceFolders.first {
            return first
        }
        return ProjectWorkspaceMember(
            id: project.id,
            name: ProjectDisplayLogic.displayName(for: project),
            path: project.path,
            createdAt: project.createdAt
        )
    }

    private var statusLoadID: String {
        "\(activeFolderProjectId)|\(gitRootPath ?? "")"
    }

    private var controlsDisabled: Bool {
        isBusy || isLoading || isGeneratingMessage || isGeneratingBranchName
    }

    private var branchLabel: String {
        let branch = status.branch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return branch.isEmpty ? "detached" : branch
    }

    private var syncLabel: String {
        if status.upstream != nil, status.ahead > 0 || status.behind > 0 {
            return "\(status.ahead)↑ \(status.behind)↓"
        }
        if status.upstream != nil { return "synced" }
        return "no upstream"
    }

    private var showPush: Bool {
        if status.ahead > 0 { return true }
        guard status.upstream == nil else { return false }
        return GitManagementService.publishableBranchName(status.branch) != nil
    }

    private var pushTitle: String {
        if status.upstream == nil { return "Push" }
        return "Push \(status.ahead)"
    }

    private var commitHint: String {
        if status.changeCount > 0 {
            return "All \(status.changeCount) changed file\(status.changeCount == 1 ? "" : "s") will be staged and committed"
        }
        return "No changes to commit"
    }

    private func handleEscape() {
        if isPublishOpen {
            if !isBusy { isPublishOpen = false }
            return
        }
        if selectedFile != nil {
            closeDiff()
            return
        }
        onClose()
    }

    private func commitFromKeyboard() {
        guard commitFocused, !isPublishOpen else { return }
        Task { await commit() }
    }

    private func closeDiff() {
        selectedFile = nil
        selectedDiff = nil
        diffError = nil
    }

    private func changeFolder(_ folderProjectId: Int) {
        guard folderProjectId != activeFolderProjectId else { return }
        activeFolderProjectId = folderProjectId
        gitRootPath = GitRootPreference.path(for: folderProjectId)
        commitMessage = ""
        error = nil
        closeDiff()
        branchList = nil
        baseBranchID = nil
        hasLoaded = false
        status = .empty(folderPath: activeFolder.path)
    }

    private func updateGitRoot(_ path: String?) {
        gitRootPath = path
        GitRootPreference.save(projectId: activeFolderProjectId, path: path)
        commitMessage = ""
        closeDiff()
        error = nil
        branchList = nil
        baseBranchID = nil
    }

    private func useParentRepository(_ path: String) {
        updateGitRoot(path)
    }

    private func publishBadge(_ status: GitStatus) {
        guard activeFolder.id == project.id, activeFolder.path == project.path else { return }
        onProjectBadge(status.branch, status.changeCount)
    }

    private func setBaseBranch(_ branchID: String?) {
        guard let root = status.gitRootPath else { return }
        GitBaseBranchPreference.save(branchID: branchID, for: root)
        baseBranchID = branchID
    }

    @MainActor
    private func reloadStatus() async {
        let token = statusLoadID
        let folder = activeFolder.path
        let root = gitRootPath
        isLoading = true
        error = nil
        let outcome = await GitWork.perform {
            try GitManagementService.loadStatus(folderPath: folder, gitRootOverride: root)
        }
        guard statusLoadID == token, !Task.isCancelled else { return }
        isLoading = false
        hasLoaded = true
        if let status = outcome.value {
            self.status = status
            baseBranchID = status.gitRootPath.flatMap { GitBaseBranchPreference.branchID(for: $0) }
            publishBadge(status)
            if status.isRepo {
                await loadBranches()
            } else {
                branchList = nil
            }
            return
        }
        let message = outcome.error ?? "Failed to load git status."
        if gitRootPath != nil, message.lowercased().contains("invalid") {
            error = nil
            GitRootPreference.save(projectId: activeFolderProjectId, path: nil)
            gitRootPath = nil
            return
        }
        error = message
    }

    @MainActor
    private func loadBranches() async {
        guard let root = status.gitRootPath else {
            branchList = nil
            return
        }
        isLoadingBranches = true
        let outcome = await GitWork.perform {
            try GitManagementService.branches(gitRootPath: root)
        }
        guard status.gitRootPath == root, !Task.isCancelled else { return }
        isLoadingBranches = false
        if let value = outcome.value {
            branchList = value
        } else if let message = outcome.error {
            error = message
        }
    }

    @MainActor
    private func mutate(_ work: @escaping @Sendable () throws -> GitStatus) async -> Bool {
        isBusy = true
        error = nil
        let outcome = await GitWork.perform(work)
        isBusy = false
        if let status = outcome.value {
            self.status = status
            publishBadge(status)
            return true
        }
        error = outcome.error ?? "Git operation failed."
        return false
    }

    private func gitCall(_ work: @escaping @Sendable (String, String?) throws -> GitStatus) async -> Bool {
        let folder = activeFolder.path
        let root = gitRootPath
        return await mutate { try work(folder, root) }
    }

    private func stage(paths: [String]?) async {
        let folder = activeFolder.path
        let root = gitRootPath
        let targets = paths
        let ok = await mutate {
            try GitManagementService.stage(folderPath: folder, gitRootOverride: root, paths: targets)
        }
        if !ok, paths != nil { error = error ?? "Could not update staged files." }
    }

    private func unstage(paths: [String]?) async {
        let folder = activeFolder.path
        let root = gitRootPath
        let targets = paths
        let ok = await mutate {
            try GitManagementService.unstage(folderPath: folder, gitRootOverride: root, paths: targets)
        }
        if !ok, paths != nil { error = error ?? "Could not update staged files." }
    }

    private func commit() async {
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, status.changeCount > 0 else { return }
        let folder = activeFolder.path
        let root = gitRootPath
        if await mutate({ try GitManagementService.commit(folderPath: folder, gitRootOverride: root, message: message) }) {
            commitMessage = ""
            await loadBranches()
        }
    }

    private func pull() async {
        _ = await gitCall { folder, root in
            try GitManagementService.pull(folderPath: folder, gitRootOverride: root)
        }
    }

    private func beginPush() {
        guard let branch = GitManagementService.publishableBranchName(status.branch) else { return }
        if status.upstream != nil {
            Task { await push(expectedBranch: branch) }
            return
        }
        publishBranchName = branch
        suggestedBranchName = nil
        publishError = nil
        isPublishOpen = true
    }

    private var publishOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Publish branch")
                .font(.headline)
            Text(publishBranchName)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if let suggestedBranchName {
                let name = suggestedBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
                TextField("Suggested name", text: Binding(
                    get: { self.suggestedBranchName ?? "" },
                    set: { self.suggestedBranchName = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .disabled(controlsDisabled)
                Button("Push with suggested name") {
                    submitPublish(proposedName: name)
                }
                .disabled(controlsDisabled || name.isEmpty)
            } else {
                Button {
                    Task { await generateBranchName() }
                } label: {
                    if isGeneratingBranchName {
                        Label("Generating name…", systemImage: "sparkles")
                    } else {
                        Label("Generate name with AI", systemImage: "sparkles")
                    }
                }
                .disabled(controlsDisabled)
                .help("Uses committed changes and the model in Commit settings")
            }

            if let publishError {
                Text(publishError)
                    .font(.caption)
                    .foregroundStyle(GitChrome.danger)
                    .textSelection(.enabled)
            }

            HStack {
                Button("Cancel") { isPublishOpen = false }
                    .disabled(isBusy)
                Spacer()
                Button("Push as-is") { submitPublish(proposedName: nil) }
                    .disabled(controlsDisabled)
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .presentationBackground(GitChrome.menu)
        .preferredColorScheme(.dark)
    }

    private func submitPublish(proposedName: String?) {
        let branch = publishBranchName
        Task { await push(expectedBranch: branch, proposedName: proposedName) }
    }

    private func generateBranchName() async {
        guard !controlsDisabled, let root = status.gitRootPath else { return }
        let branch = publishBranchName
        let database = databaseURL
        isGeneratingBranchName = true
        publishError = nil
        defer { isGeneratingBranchName = false }
        do {
            let name = try await Task.detached {
                let credentials = try GitCommitMessageService.credentials(databaseURL: database)
                let summary = try GitManagementService.branchChangeSummary(gitRootPath: root, branch: branch)
                return try await GitCommitMessageService.generateBranchName(credentials: credentials, summary: summary)
            }.value
            if isPublishOpen { suggestedBranchName = name }
        } catch {
            if isPublishOpen { publishError = error.localizedDescription }
        }
    }

    private func push(expectedBranch: String, proposedName: String? = nil) async {
        guard !controlsDisabled else { return }
        publishError = nil
        let ok = await gitCall { folder, root in
            try GitManagementService.push(
                folderPath: folder, gitRootOverride: root, expectedBranch: expectedBranch, proposedName: proposedName
            )
        }
        if ok {
            isPublishOpen = false
            await loadBranches()
        } else if isPublishOpen {
            publishError = error
            if proposedName != nil {
                let message = error
                await reloadStatus()
                error = message
                if status.branch != expectedBranch { isPublishOpen = false }
            }
        }
    }

    private func fetch() async -> String? {
        isFetching = true
        let ok = await gitCall { folder, root in
            try GitManagementService.fetch(folderPath: folder, gitRootOverride: root)
        }
        if ok { await loadBranches() }
        let message = ok ? nil : (error ?? "Could not fetch from remote.")
        isFetching = false
        return message
    }

    private func discard(paths: [String]?, closeDiffOnSuccess: Bool) async {
        let folder = activeFolder.path
        let root = gitRootPath
        let targets = paths
        let ok = await mutate {
            try GitManagementService.discard(folderPath: folder, gitRootOverride: root, paths: targets)
        }
        if ok {
            if closeDiffOnSuccess { closeDiff() }
        } else if paths == nil {
            error = error ?? "Could not discard all changes."
        } else {
            error = error ?? "Could not discard file changes."
        }
    }

    private func openDiff(_ file: GitChangedFile) async {
        selectedFile = file
        selectedDiff = nil
        diffError = nil
        isDiffLoading = true
        let folder = activeFolder.path
        let root = gitRootPath
        let path = file.path
        let outcome = await GitWork.perform {
            try GitManagementService.fileDiff(folderPath: folder, gitRootOverride: root, filePath: path)
        }
        guard selectedFile?.path == path else { return }
        isDiffLoading = false
        if let diff = outcome.value {
            selectedDiff = diff
        } else {
            diffError = outcome.error ?? "Could not load file diff."
        }
    }

    private func generateCommitMessage() async {
        guard status.changeCount > 0, let root = status.gitRootPath else { return }
        isGeneratingMessage = true
        error = nil
        let credentials: GitTextCredentials
        do {
            credentials = try GitCommitMessageService.credentials(databaseURL: databaseURL)
        } catch {
            self.error = error.localizedDescription
            isGeneratingMessage = false
            return
        }
        let snapshot = status
        let outcome: GitWorkOutcome<String> = await Task.detached {
            do {
                let message = try await GitCommitMessageService.generate(
                    credentials: credentials,
                    gitRootPath: root,
                    status: snapshot
                )
                return GitWorkOutcome(value: message, error: nil)
            } catch {
                return GitWorkOutcome(value: nil, error: error.localizedDescription)
            }
        }.value
        isGeneratingMessage = false
        if let message = outcome.value {
            commitMessage = message
        } else {
            error = outcome.error ?? "Failed to generate commit message."
        }
    }

    private func initializeRepository() async {
        let folder = activeFolder.path
        let projectId = activeFolderProjectId
        let ok = await mutate {
            try GitManagementService.initializeRepository(folderPath: folder)
        }
        guard ok else {
            error = error ?? "Could not initialize git repository."
            return
        }
        GitRootPreference.save(projectId: projectId, path: nil)
        if gitRootPath != nil {
            gitRootPath = nil
        } else {
            await loadBranches()
        }
    }

    private func checkout(_ branchName: String, trackRemote: Bool = false) async -> Bool {
        if !trackRemote, branchName == status.branch { return true }
        let folder = activeFolder.path
        let root = gitRootPath
        let ok = await mutate {
            try GitManagementService.checkout(
                folderPath: folder,
                gitRootOverride: root,
                branchName: branchName,
                trackRemote: trackRemote
            )
        }
        if ok { await loadBranches() }
        return ok
    }

    private func createBranch(_ branchName: String?) async -> String? {
        let folder = activeFolder.path
        let root = gitRootPath
        let base = baseBranchID
        let name = branchName ?? "work/\(UUID().uuidString.lowercased().prefix(12))"
        let ok = await mutate {
            try GitManagementService.createBranch(
                folderPath: folder, gitRootOverride: root, branchName: name, baseBranchID: base
            )
        }
        if ok {
            await loadBranches()
            return nil
        }
        let message = error ?? "Could not create branch."
        await reloadStatus()
        error = message
        return message
    }
}

private struct GitWorkOutcome<T: Sendable>: Sendable {
    var value: T?
    var error: String?
}

private enum GitWork {
    static func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> GitWorkOutcome<T> {
        await Task.detached {
            do {
                return GitWorkOutcome(value: try work(), error: nil)
            } catch {
                return GitWorkOutcome(value: nil, error: error.localizedDescription)
            }
        }.value
    }
}

private enum GitChrome {
    static let violet = Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255)
    static let panel = Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255)
    static let sky = Color(red: 125 / 255, green: 211 / 255, blue: 252 / 255)
    static let danger = Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)
    static let commit = Color(red: 37 / 255, green: 99 / 255, blue: 235 / 255)
    static let menu = Color(red: 12 / 255, green: 12 / 255, blue: 14 / 255)
}

private struct GitFolderMenu: View {
    let folders: [ProjectWorkspaceMember]
    let activeFolderId: Int
    var disabled: Bool
    let onSelect: (Int) -> Void

    @State private var open = false

    private var activeFolder: ProjectWorkspaceMember? {
        folders.first { $0.id == activeFolderId } ?? folders.first
    }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.system(size: 10, weight: .semibold))
                Text(activeFolder?.name ?? "Folder")
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(open ? Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255) : Color.white.opacity(0.82))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                open ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.18) : Color.white.opacity(0.04),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(open ? GitChrome.violet.opacity(0.35) : Color.white.opacity(0.12), lineWidth: 1)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(disabled && !open)
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(folders) { folder in
                    Button {
                        onSelect(folder.id)
                        open = false
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.9))
                                Text(folder.path)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(0.42))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            if folder.id == activeFolderId {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(GitChrome.violet)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(folder.id == activeFolderId ? Color.white.opacity(0.06) : Color.clear)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                }
            }
            .padding(.vertical, 6)
            .frame(width: 280)
            .background(GitChrome.menu)
            .presentationBackground(GitChrome.menu)
            .preferredColorScheme(.dark)
        }
    }
}

private struct GitBranchMenu: View {
    let currentBranch: String?
    let syncLabel: String
    let branches: [GitBranchInfo]
    let baseBranches: [GitBranchInfo]
    let baseBranchID: String?
    let onSetBase: (String?) -> Void
    let isLoadingBranches: Bool
    var disabled: Bool
    let onOpen: () -> Void
    let onCheckout: (String, Bool) async -> Bool
    let onCreate: (String?) async -> String?
    var isFetching: Bool
    let onFetch: () async -> String?

    @State private var open = false
    @State private var isCreating = false
    @State private var newBranchName = ""
    @State private var formError: String?
    @State private var isSubmitting = false
    @FocusState private var nameFocused: Bool

    private var branchLabel: String {
        let name = currentBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "detached" : name
    }

    private var localBranches: [GitBranchInfo] {
        branches.filter { !$0.isRemote }
    }

    private var remoteBranches: [GitBranchInfo] {
        branches.filter(\.isRemote)
    }

    var body: some View {
        Button {
            open.toggle()
            if open { onOpen() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 10, weight: .semibold))
                Text(branchLabel)
                    .lineLimit(1)
                    .frame(maxWidth: 110, alignment: .leading)
                Text(syncLabel.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.white.opacity(0.08), in: Capsule())
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(open ? Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255) : Color.white.opacity(0.82))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                open ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.18) : Color.white.opacity(0.04),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(open ? GitChrome.violet.opacity(0.35) : Color.white.opacity(0.12), lineWidth: 1)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(disabled && !open)
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Branches")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Spacer()
                    if isLoadingBranches || isSubmitting {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)

                Button {
                    Task { await fetch() }
                } label: {
                    HStack(spacing: 6) {
                        if isFetching {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11, weight: .bold))
                        }
                        Text(isFetching ? "Fetching..." : "Fetch")
                        Spacer(minLength: 6)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.86))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(isSubmitting || isFetching)

                baseBranchPicker

                Divider().overlay(Color.white.opacity(0.08))

                ScrollView {
                    VStack(spacing: 1) {
                        if localBranches.isEmpty && remoteBranches.isEmpty && !isLoadingBranches {
                            Text("No branches found.")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.42))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(localBranches) { branch in
                                branchRow(branch)
                            }
                            if !remoteBranches.isEmpty {
                                Text("REMOTE")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(0.5)
                                    .foregroundStyle(Color.white.opacity(0.42))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 8)
                                    .padding(.bottom, 4)
                                ForEach(remoteBranches) { branch in
                                    branchRow(branch)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 220)

                Divider().overlay(Color.white.opacity(0.08))

                if isCreating {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("new-branch-name", text: $newBranchName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                            }
                            .focused($nameFocused)
                            .disabled(isSubmitting)
                            .onSubmit { Task { await createNamedBranch() } }

                        HStack(spacing: 6) {
                            Button {
                                Task { await createNamedBranch() }
                            } label: {
                                Text(isSubmitting ? "Creating..." : "Create")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(GitChrome.violet.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(WorkspaceButtonStyle())
                            .disabled(isSubmitting)

                            Button("Cancel") {
                                isCreating = false
                                formError = nil
                            }
                            .buttonStyle(WorkspaceButtonStyle())
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .disabled(isSubmitting)
                        }
                    }
                    .padding(10)
                } else {
                    Button {
                        isCreating = true
                        formError = nil
                        nameFocused = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                            Text("New branch")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(isSubmitting || disabled)

                    Button {
                        Task { await create(nil) }
                    } label: {
                        Label("Temporary branch", systemImage: "bolt")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(baseBranchID == nil ? 0.4 : 0.86))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(isSubmitting || disabled || baseBranchID == nil)
                    .help(baseBranchID == nil ? "Select a base branch first" : "Create a branch with a temporary name")
                }

                if let formError {
                    Text(formError)
                        .font(.system(size: 11))
                        .foregroundStyle(GitChrome.danger)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }
            }
            .frame(width: 280)
            .background(GitChrome.menu)
            .presentationBackground(GitChrome.menu)
            .preferredColorScheme(.dark)
        }
        .onChange(of: open) { _, isOpen in
            if !isOpen {
                isCreating = false
                formError = nil
            }
        }
        .onChange(of: isCreating) { _, creating in
            if creating { nameFocused = true }
        }
    }

    private var baseBranchPicker: some View {
        Picker("Base branch", selection: Binding(
            get: { baseBranchID ?? "" },
            set: { selected in
                formError = nil
                onSetBase(selected.isEmpty ? nil : selected)
            }
        )) {
            Text("Current branch (no sync)").tag("")
            if let baseBranchID, !baseBranches.contains(where: { $0.id == baseBranchID }) {
                Text(baseBranchID.replacingOccurrences(of: "remote:", with: "", options: .anchored)).tag(baseBranchID)
            }
            ForEach(baseBranches) { branch in
                Text(branch.name).tag(branch.id)
            }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .disabled(disabled || isSubmitting || isFetching)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .help("Update this branch from its remote before creating a branch")
    }

    private func branchRow(_ branch: GitBranchInfo) -> some View {
        Button {
            Task { await checkout(branch) }
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(branch.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .lineLimit(1)
                    if branch.isRemote {
                        Text("Fetched branch")
                            .font(.system(size: 10))
                            .foregroundStyle(GitChrome.sky.opacity(0.85))
                            .lineLimit(1)
                    } else if let upstream = branch.upstream, !upstream.isEmpty {
                        Text(upstream)
                            .font(.system(size: 10))
                            .foregroundStyle(Color.white.opacity(0.4))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if branch.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(GitChrome.violet)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(branch.isCurrent ? Color.white.opacity(0.06) : Color.clear)
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(isSubmitting || isFetching)
    }

    private func checkout(_ branch: GitBranchInfo) async {
        if !branch.isRemote, branch.name == currentBranch {
            open = false
            return
        }
        isSubmitting = true
        formError = nil
        let success = await onCheckout(branch.name, branch.isRemote)
        isSubmitting = false
        if success {
            open = false
            isCreating = false
        } else {
            formError = branch.isRemote ? "Could not switch to fetched branch." : "Could not switch branch."
        }
    }

    private func fetch() async {
        guard !isFetching else { return }
        formError = nil
        if let message = await onFetch() {
            formError = message
        }
    }

    private func createNamedBranch() async {
        let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            formError = "Enter a branch name."
            return
        }
        await create(name)
    }

    private func create(_ name: String?) async {
        guard !isSubmitting, !isFetching, !disabled else { return }
        isSubmitting = true
        formError = nil
        let message = await onCreate(name)
        isSubmitting = false
        if let message {
            formError = message
        } else {
            newBranchName = ""
            isCreating = false
            open = false
        }
    }
}

private struct GitFileRow: View {
    let file: GitChangedFile
    var disabled: Bool
    let onOpen: () -> Void
    let onDiscard: () -> Void
    let onStage: () -> Void
    let onUnstage: () -> Void

    @State private var hovered = false

    private var isStaged: Bool {
        !file.stagedStatus.isEmpty && file.stagedStatus != "?"
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    Text(statusLabel)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(statusColor)
                        .frame(width: 22)
                    Text(file.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(disabled)
            .help(file.path)

            HStack(spacing: 3) {
                fileButton(systemImage: "arrow.uturn.backward", help: "Discard changes", isDanger: true, action: onDiscard)
                if isStaged {
                    fileButton(systemImage: "minus", help: "Unstage file", isDanger: false, action: onUnstage)
                } else {
                    fileButton(systemImage: "plus", help: "Stage file", isDanger: false, action: onStage)
                }
            }
            .opacity(hovered ? 1 : 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(hovered ? Color.white.opacity(0.04) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hovered = $0 }
    }

    private var statusLabel: String {
        if file.isUntracked { return "U" }
        if !file.stagedStatus.isEmpty, !file.unstagedStatus.isEmpty {
            return file.stagedStatus + file.unstagedStatus
        }
        if !file.stagedStatus.isEmpty { return file.stagedStatus }
        if !file.unstagedStatus.isEmpty { return file.unstagedStatus }
        return "?"
    }

    private var statusColor: Color {
        if file.isUntracked { return Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255) }
        if !file.stagedStatus.isEmpty { return Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255) }
        return Color(red: 253 / 255, green: 186 / 255, blue: 116 / 255)
    }

    private func fileButton(systemImage: String, help: String, isDanger: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 22)
                .foregroundStyle(isDanger ? GitChrome.danger : Color.white.opacity(0.82))
                .background(
                    isDanger ? Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.14) : Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(disabled)
        .help(help)
    }
}

private struct GitFileDiffModal: View {
    let file: GitChangedFile
    let diff: GitFileDiff?
    var isLoading: Bool
    var isBusy: Bool
    var error: String?
    let onClose: () -> Void
    let onDiscard: () -> Void

    private var lines: [String] {
        guard let diff, !diff.diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return diff.diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.path)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(file.isUntracked ? "New file" : "Review additions and removals")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.48))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button(action: onDiscard) {
                        HStack(spacing: 4) {
                            if isBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            Text("Discard file")
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(GitChrome.danger)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(isBusy)

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .foregroundStyle(Color.white.opacity(0.82))
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help("Close")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.03))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                }

                ScrollView {
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading diff...")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.white.opacity(0.62))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    } else if let error {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(GitChrome.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    } else if lines.isEmpty {
                        Text("No diff available for this file.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.48))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                Text(line.isEmpty ? " " : line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(lineColor(line))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 1)
                                    .background(lineBackground(line))
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.95))
            }
            .frame(minWidth: 560, idealWidth: 768, maxWidth: 768, minHeight: 360, idealHeight: 520, maxHeight: 576)
            .background(GitChrome.panel.opacity(0.98))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.55), radius: 32, y: 24)
            .padding(24)
        }
    }

    private func lineColor(_ line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("@@") {
            return Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255).opacity(0.72)
        }
        if line.hasPrefix("+") { return Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255) }
        if line.hasPrefix("-") { return GitChrome.danger }
        return Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255).opacity(0.78)
    }

    private func lineBackground(_ line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("@@") {
            return Color.white.opacity(0.02)
        }
        if line.hasPrefix("+") { return Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.12) }
        if line.hasPrefix("-") { return Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.12) }
        return .clear
    }
}

private struct GitCommitEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var isDisabled: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = NSColor.white.withAlphaComponent(0.9)
        textView.insertionPointColor = NSColor.white.withAlphaComponent(0.9)
        textView.font = .systemFont(ofSize: 12)
        textView.isEditable = !isDisabled
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text {
            textView.string = text
        }
        textView.isEditable = !isDisabled
        textView.textColor = NSColor.white.withAlphaComponent(0.9)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: GitCommitEditor

        init(_ parent: GitCommitEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.isFocused = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.isFocused = false
        }
    }
}

private struct GitKeyMonitor: NSViewRepresentable {
    var onEscape: () -> Void
    var onCommit: () -> Void
    var isCommitEnabled: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.onEscape = onEscape
        context.coordinator.onCommit = onCommit
        context.coordinator.isCommitEnabled = isCommitEnabled
        context.coordinator.start()
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onEscape = onEscape
        context.coordinator.onCommit = onCommit
        context.coordinator.isCommitEnabled = isCommitEnabled
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onEscape: () -> Void = {}
        var onCommit: () -> Void = {}
        var isCommitEnabled: () -> Bool = { false }
        private var monitor: Any?

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 {
                    self.onEscape()
                    return nil
                }
                let isReturn = event.keyCode == 36 || event.keyCode == 76
                if isReturn, event.modifierFlags.contains(.command), self.isCommitEnabled() {
                    self.onCommit()
                    return nil
                }
                return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
