import AppKit
import Foundation
import Observation

struct WorkspaceAgentContextItem: Identifiable, Equatable {
    var id: String = UUID().uuidString
    var path: String
    var name: String
    var isDirectory: Bool
    var text: String? = nil
    var kind: String? = nil
    var pageURL: String? = nil
    var ownsFile = false
    var thumbnailJPEG: Data? = nil
    /// Clean capture. Markup is drawn on top of this, then saved into `path` for the agent.
    var sourceJPEG: Data? = nil
    var captureMarkup: WorkspaceCaptureMarkup? = nil
}

struct WorkspaceCapturePoint: Equatable {
    var x: CGFloat
    var y: CGFloat
}

struct WorkspaceCaptureStroke: Equatable, Identifiable {
    var id: String = UUID().uuidString
    var points: [WorkspaceCapturePoint]
    var colorHex: String
}

struct WorkspaceCaptureLabel: Equatable, Identifiable {
    var id: String = UUID().uuidString
    var text: String
    var x: CGFloat
    var y: CGFloat
    var colorHex: String
}

struct WorkspaceCaptureMarkup: Equatable {
    var strokes: [WorkspaceCaptureStroke] = []
    var labels: [WorkspaceCaptureLabel] = []

    var isEmpty: Bool {
        strokes.isEmpty && labels.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

struct WorkspacePreviewTab: Identifiable, Equatable {
    var id: String
    var label: String
    var url: String?
    var isPrimary: Bool
    var isBookmarked: Bool
    var bookmarkId: Int?
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var hasLoadedOnce = false
    var pageTitle: String?
    var faviconData: Data?

    var displayLabel: String {
        let title = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? label : title
    }
}

@MainActor
@Observable
final class ProjectWorkspaceViewModel {
    static let defaultPreviewURL = "http://localhost:5173"

    var project: Project?
    var isLoading = true
    var error: String?

    var previewTabs: [WorkspacePreviewTab] = []
    var activeTabId: String = ""
    var isSettingsPresented = false
    var isNetworkPresented = false
    var networkEntries: [WorkspaceNetworkEntry] = []

    let webHost: WorkspacePreviewWebHost

    var customPreviewDevices: [CustomPreviewDevice] = []
    var previewWelcomeImagePath: String?
    private var previewDevicesByTab: [String: String] = [:]
    private var previewHeightsByTab: [String: CGFloat] = [:]
    /// Bumped when preview device or constrained height changes so chrome can dismiss the URL suggestion panel.
    private(set) var previewViewportRevision = 0
    var voiceAgentStarted = false
    var isVoiceConnecting = false
    var isVoiceReconnecting = false
    var isUserSpeaking = false
    var isAgentSpeaking = false
    var agentAudioLevel = 0.0
    var voiceError: String?
    var isNotesMenuOpen = false
    var isTranscriptOpen = false
    var isSkillsOpen = false
    var isLastCommandOpen = false
    var codingChatDraft = ""
    var codingInteractions: [CodingAgentInteraction] = []
    var previewTesting: CodingPreviewTools?
    @ObservationIgnored private var previewApprovals: [CodingAgentInteraction.Key: CheckedContinuation<Bool, Never>] = [:]
    @ObservationIgnored var approvalSummaryGenerator: (URL?, CodingAgentInteraction) async throws -> String = {
        try await CodingApprovalSummaryService.summarize(databaseURL: $0, request: $1)
    }
    @ObservationIgnored private var approvalSummaryTasks: [CodingAgentInteraction.Key: Task<Void, Never>] = [:]
    var voiceEditorTurn: WorkspaceVoiceEditorTarget?
    var previewComputerUse: PreviewComputerUseOverlayState?
    var computerUseHideTask: Task<Void, Never>?
    var projectSkills: [ProjectSkill] = []
    var selectedCodingSkillIds: [Int] = []
    var skillsError: String?
    var isSavingProjectSkill = false
    var voiceTranscript: [VoiceTranscriptTurn] = []
    let voiceAgent = VoiceAgentController()

    static let constrainedPreviewMinHeight: CGFloat = 320
    static let constrainedPreviewHeightHandle: CGFloat = 26
    var isMuted = false
    var isAgentMuted = false

    var isProgressPanelVisible = true
    var isCodingChatVisible = false
    var isPlanOpen = false
    var isPlanDraftOpen = false
    var planCanvas: ProjectPlanCanvas
    var planDraft: String
    var isGeneratingPlan = false
    var planGenerationPhase = "idle"
    var planGenerationSteps: [CodingAgentStep] = []
    var planGenerationSummary: String?
    var planGenerationError: String?
    var planImplementation: ProjectPlanImplementationState
    var isGitOpen = false
    var isProjectMemoryOpen = false
    let projectMemory = ProjectMemory()
    @ObservationIgnored private var memoryRunRoutes: [String: String] = [:]
    @ObservationIgnored private var clearedMemoryRuns: Set<String> = []
    var isTerminalOpen = false
    var isFilesOpen = false
    var addressHistoryRevision = 0
    private var rememberedPages: [String: (url: String, title: String)] = [:]
    var isCaptureMode = false
    var isCapturingPreview = false
    var captureEditorItemId: String?
    /// Visual feedback while a preview capture is prepared and attached.
    var visualHandoff: WorkspaceVisualHandoffState?
    var isVisualCaptureActive = false
    var previewDownloadPrompt: WorkspacePreviewDownloadPrompt?

    var hidesFloatingPanelsForVisualCapture: Bool {
        isVisualCaptureActive && (visualHandoff?.phase != .attaching || visualHandoff?.crop != nil)
    }

    var gitBranch = "Git"
    var gitChangeCount = 0
    var codingTaskCount = 0
    var agentContextItems: [WorkspaceAgentContextItem] = []
    var codingRuns: [CodingAgentRunState] = []
    private var previewRefreshedCodingRunIds: Set<String> = []
    var selectedCodingRunId: String?
    var codingRuntime: CursorRuntime = .rust
    var contextUsage = CodingAgentContextUsage.empty
    var codingAgentError: String?
    var codingBridgeSetup: CodingBridgeSetupState?
    var isSendingCodingPrompt = false
    var isStoppingCoding = false
    var isResettingCodingAgent = false
    var codingCheckpoints: [CodingCheckpoint] = []
    var pendingCheckpointCount = 0
    var isCheckpointBusy = false
    var checkpointError: String?
    var isCheckpointReviewOpen = false
    var fileExplorer = WorkspaceFileExplorerModel()

    var projectNotes: [ProjectNote] = []
    var projectActions: [ProjectAction] = []
    var projectActionLogs: [Int: String] = [:]
    var projectActionLogsActionId: Int?
    var projectActionsError: String?
    var isSavingProjectAction = false
    /// True while close actions, voice, and the coding agent are shutting down.
    var isEndingSession = false
    var endingSessionMessage = "Ending session..."
    var endSessionError: String?

    private var actionPreviewLoadedURL: [Int: String] = [:]
    /// Tabs whose current document loaded. Cleared when that server is started again.
    private var previewLoadedTabs: Set<String> = []
    /// Actions whose preview address was not known when the process started.
    private var previewRestartedActions: Set<Int> = []
    private var previewProbeAttempt: [PreviewServerIdentity: Int] = [:]
    private var previewWatchTasks: [PreviewServerIdentity: Task<Void, Never>] = [:]
    private var databaseURL: URL?
    private let projectId: Int
    private var dismissedCodingRunIds: Set<String> = []
    private var knownWorkingRunIds: Set<String> = []
    private var captureFilesByRun: [String: [String]] = [:]
    private var voiceEditorContextsByRun: [String: WorkspaceVoiceEditorContext] = [:]
    private var gitBadgeTask: Task<Void, Never>?
    private var planGenerationRunId: String?
    private var planGenerationAgentStarted = false
    private var isFinalizingPlanGeneration = false
    private var planGenerationTimeoutTask: Task<Void, Never>?
    private var planImplementationQueue: [String] = []
    private var planImplementationIndex = 0
    private var planImplementationRunId: String?
    private var planImplementationAgentStarted = false
    private var planImplementationSummaryStatus = "idle"
    private var planImplementationCancelled = false
    private enum PendingPreviewDownloadDelivery {
        case webKit(complete: (URL?) -> Void)
        case fileData(Data)
    }

    private var pendingDownloadDestinations: [(filename: String, delivery: PendingPreviewDownloadDelivery)] = []
    /// Destinations the user asked to attach. WebKit writes these after the dialog closes.
    private var codingAgentDownloadPaths: Set<String> = []
    private var codingAgentPrepared = false

    init(projectId: Int) {
        self.projectId = projectId
        webHost = WorkspacePreviewWebHost(projectId: projectId)
        planCanvas = ProjectPlanStore.loadCanvas(projectId: projectId)
        planDraft = ProjectPlanStore.loadDraft(projectId: projectId)
        planImplementation = ProjectPlanImplementationState(
            statuses: ProjectPlanStore.loadRunStatuses(projectId: projectId)
        )
        webHost.onStateChange = { [weak self] tabId in
            self?.applyWebState(tabId)
        }
        webHost.onDocumentFinished = { [weak self] tabId, succeeded in
            self?.notePreviewDocumentFinished(tabId, succeeded: succeeded)
        }
        webHost.onOpenNewTab = { [weak self] url in
            self?.openURLInNewTab(url)
        }
        webHost.requestDownloadDestination = { [weak self] filename, complete in
            Task { @MainActor in
                self?.enqueuePreviewDownloadDestination(filename: filename, complete: complete)
            }
        }
        webHost.onScriptDownload = { [weak self] filename, data in
            Task { @MainActor in
                self?.enqueuePreviewDownloadFromScript(filename: filename, data: data)
            }
        }
        webHost.onDownloadFinished = { [weak self] url in
            Task { @MainActor in
                self?.handlePreviewDownloadFinished(at: url)
            }
        }
        webHost.onDownloadFailed = { [weak self] url, message in
            Task { @MainActor in
                self?.handlePreviewDownloadFailed(at: url, message: message)
            }
        }
        CodingAgentClient.shared.observeEvents(owner: self) { [weak self] eventProjectId, payload in
            guard let self, self.projectId == eventProjectId else { return }
            self.applyCodingAgentEvent(payload)
        }
        ProjectActionsClient.shared.observeStatusEvents(owner: self) { [weak self] eventProjectId, payload in
            guard let self, self.projectId == eventProjectId else { return }
            self.applyProjectActionStatus(payload)
        }
        previewTesting = CodingPreviewTools(workspace: self, projectId: projectId)
        fileExplorer.onFileSaved = { [weak self] path in
            guard let self else { return }
            self.projectMemory.record(.edit, path, route: self.currentPreviewPageURL())
        }
    }

    var selectedCodingRun: CodingAgentRunState? {
        if let selectedCodingRunId, let run = codingRuns.first(where: { $0.runId == selectedCodingRunId }) {
            return run
        }
        return codingRuns.last
    }

    func setDatabaseURL(_ url: URL?) {
        databaseURL = url
    }

    var displayProjectName: String {
        guard let project else { return "Project" }
        return ProjectDisplayLogic.displayName(for: project)
    }

    var activeTab: WorkspacePreviewTab? {
        previewTabs.first { $0.id == activeTabId }
    }

    func currentPreviewPageURL(for tabId: String? = nil) -> String? {
        let id = tabId ?? activeTabId
        if let live = webHost.currentURL(for: id), !Self.isBlankPreviewURL(live) {
            return live
        }
        if let stored = previewTabs.first(where: { $0.id == id })?.url, !Self.isBlankPreviewURL(stored) {
            return stored
        }
        return nil
    }

    var activePreviewDevice: String {
        previewDevicesByTab[activeTabId] ?? WorkspacePreviewDeviceCatalog.desktopID
    }

    var activePreviewDeviceLabel: String {
        WorkspacePreviewDeviceCatalog.label(for: activePreviewDevice, customDevices: customPreviewDevices)
    }

    var activePreviewMaxWidth: CGFloat? {
        WorkspacePreviewDeviceCatalog.maxPreviewWidth(
            for: activePreviewDevice,
            customDevices: customPreviewDevices
        )
    }

    func setPreviewDevice(_ value: String) {
        let normalized = WorkspacePreviewDeviceCatalog.normalize(value, customDevices: customPreviewDevices)
        guard previewDevicesByTab[activeTabId] != normalized else { return }
        previewDevicesByTab[activeTabId] = normalized
        previewViewportRevision &+= 1
        webHost.notifyViewportResize(tabId: activeTabId)
        persistPreviewSession()
    }

    func resolvedConstrainedPreviewHeight(availableHeight: CGFloat) -> CGFloat {
        let maxHeight = max(
            availableHeight - Self.constrainedPreviewHeightHandle,
            Self.constrainedPreviewMinHeight
        )
        let minHeight = min(Self.constrainedPreviewMinHeight, maxHeight)
        if let stored = previewHeightsByTab[activeTabId] {
            return min(max(stored, minHeight), maxHeight)
        }
        return maxHeight
    }

    func setConstrainedPreviewHeight(_ height: CGFloat, availableHeight: CGFloat) {
        let maxHeight = max(
            availableHeight - Self.constrainedPreviewHeightHandle,
            Self.constrainedPreviewMinHeight
        )
        let minHeight = min(Self.constrainedPreviewMinHeight, maxHeight)
        previewHeightsByTab[activeTabId] = min(max(height, minHeight), maxHeight)
        previewViewportRevision &+= 1
        persistPreviewSession()
    }

    func notifyActivePreviewViewportResize() {
        webHost.notifyViewportResize(tabId: activeTabId)
    }

    func reloadCustomPreviewDevices() {
        guard let databaseURL else {
            customPreviewDevices = []
            sanitizePreviewDeviceSelections()
            return
        }
        customPreviewDevices = (try? PreviewDevicesStore.load(databaseURL: databaseURL)) ?? []
        sanitizePreviewDeviceSelections()
    }

    func reloadPreviewWelcomeBackground() {
        guard let databaseURL else {
            previewWelcomeImagePath = nil
            return
        }
        previewWelcomeImagePath = try? PreviewWelcomeBackgroundStore.load(databaseURL: databaseURL)
    }

    func addCustomPreviewDevice(label: String, width: Int) async -> String? {
        guard let databaseURL else { return nil }
        let before = Set(customPreviewDevices.map(\.id))
        do {
            customPreviewDevices = try PreviewDevicesStore.add(
                databaseURL: databaseURL,
                label: label,
                width: width
            )
            sanitizePreviewDeviceSelections()
            return customPreviewDevices.first(where: { !before.contains($0.id) })?.id
        } catch {
            return nil
        }
    }

    private func sanitizePreviewDeviceSelections() {
        let valid = Set(WorkspacePreviewDeviceCatalog.options(customDevices: customPreviewDevices).map(\.id))
        for tabId in previewDevicesByTab.keys {
            if let value = previewDevicesByTab[tabId], !valid.contains(value) {
                previewDevicesByTab[tabId] = WorkspacePreviewDeviceCatalog.desktopID
            }
        }
    }

    func refresh() async {
        guard let databaseURL else {
            isLoading = false
            error = "Database is not ready."
            return
        }

        isLoading = true
        error = nil

        do {
            guard let loaded = try ProjectStore.fetchById(databaseURL: databaseURL, id: projectId) else {
                error = "Project not found."
                project = nil
                isLoading = false
                return
            }
            project = loaded
            projectMemory.activate(databaseURL: databaseURL, projectId: projectId)
            fileExplorer.activate(loaded)
            try? ProjectStore.touchLastOpened(databaseURL: databaseURL, projectId: projectId)

            if previewTabs.isEmpty {
                _ = restorePreviewSession()
            }
            try loadBookmarks()
            loadPreviewTabsAfterRestore()
            reloadCustomPreviewDevices()
            reloadPreviewWelcomeBackground()
            reloadProjectNotes()
            reloadProjectSkills()
        } catch {
            self.error = error.localizedDescription
            project = nil
        }

        isLoading = false
        if project != nil {
            beginGitBadgeUpdates()
            Task { await bootstrapProjectActions() }
            Task { await prepareCodingAgent() }
        }
    }

    var workspaceDatabaseURL: URL? { databaseURL }

    func applyGitBadge(branch: String?, changeCount: Int) {
        let trimmed = branch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        gitBranch = trimmed.isEmpty ? "Git" : trimmed
        gitChangeCount = changeCount
    }

    func beginGitBadgeUpdates() {
        gitBadgeTask?.cancel()
        gitBadgeTask = Task { [weak self] in
            await self?.refreshGitBadge()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.isGitOpen {
                    await self.refreshGitBadge()
                }
            }
        }
    }

    func refreshGitBadge() async {
        guard let folderPath = project?.path, !folderPath.isEmpty else { return }
        let badge = await Task.detached {
            (try? GitManagementService.loadStatus(folderPath: folderPath, gitRootOverride: nil)).map {
                (branch: $0.branch, changeCount: $0.changeCount)
            }
        }.value
        guard let badge else { return }
        applyGitBadge(branch: badge.branch, changeCount: badge.changeCount)
    }

    func selectTab(_ id: String) {
        guard previewTabs.contains(where: { $0.id == id }) else { return }
        if id != activeTabId, isCaptureMode {
            cancelCaptureMode()
        }
        activeTabId = id
        syncNetworkEntries()
        ensureLoaded(id)
        webHost.notifyViewportResize(tabId: id)
        persistPreviewSession()
    }

    func presentNetwork() {
        syncNetworkEntries()
        isNetworkPresented = true
    }

    func clearNetworkLog() {
        webHost.clearEntries(for: activeTabId)
        networkEntries = []
    }

    func fetchNetworkResponseBody(_ requestId: String) async -> WorkspaceNetworkResponseBody? {
        let loaded = await webHost.fetchResponseBody(tabId: activeTabId, requestId: requestId)
        syncNetworkEntries()
        return loaded
    }

    func sendNetworkRequestToCodingAgent(_ prompt: String) async -> Bool {
        await sendCodingPrompt(prompt)
    }

    func sendCodingPrompt(_ prompt: String, editorContext: WorkspaceVoiceEditorContext? = nil) async -> Bool {
        let task = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty, !isSendingCodingPrompt else { return false }
        guard codingProjectPayload() != nil else {
            codingAgentError = "Project folder path is not configured."
            isProgressPanelVisible = true
            return false
        }

        isSendingCodingPrompt = true
        codingAgentError = nil
        isProgressPanelVisible = true
        defer { isSendingCodingPrompt = false }

        // Read saved engine/settings before each task, including warmed sessions.
        await previewTesting?.start()
        do {
            let configured = await CodingAgentClient.shared.configure(
                project: codingProjectPayload() ?? [:],
                credentials: codingCredentials()
            )
            guard configured.ok else {
                codingAgentError = configured.error ?? "Could not start the coding agent."
                return false
            }
            codingAgentPrepared = true
        }

        var snapshotURL: URL?
        var retainedSnapshot = false
        defer { if !retainedSnapshot, let snapshotURL { try? FileManager.default.removeItem(at: snapshotURL) } }
        if let editorContext {
            do { snapshotURL = try await Task.detached { try editorContext.writeAttachment() }.value }
            catch {
                codingAgentError = "Could not attach the editor selection: \(error.localizedDescription)"
                return false
            }
        }
        let editorInstructions = snapshotURL.flatMap { url in editorContext?.codingInstructions(attachment: url) } ?? ""
        let taskForAgent = taskWithSelectedSkills(task)
        let previewURL = currentPreviewPageURL()
        var context = queuedContextPayload() + codingMemoryContext(for: previewURL)
        if !editorInstructions.isEmpty { context.append(["kind": "text", "label": "Editor target for this spoken request", "text": editorInstructions]) }
        if let snapshotURL { context.append(["kind": "file", "label": "Exact editor buffer and selection", "path": snapshotURL.path]) }
        let result = await CodingAgentClient.shared.run(
            projectId: projectId,
            task: taskForAgent,
            contextItems: context,
            previewUrl: previewURL
        )
        guard result.ok else {
            let message = result.error ?? "Could not start the coding task."
            codingAgentError = message
            projectMemory.record(.failure, "\(task)\nCould not start: \(message)", route: previewURL)
            return false
        }

        let ownedCaptures = agentContextItems.filter(\.ownsFile).map(\.path) + (snapshotURL.map { [$0.path] } ?? [])
        let runId = result.runId ?? "legacy-\(projectId)"
        retainedSnapshot = true
        if let editorContext { voiceEditorContextsByRun[runId] = editorContext }
        registerCodingRunStarted(runId: runId, task: task)
        if !ownedCaptures.isEmpty { captureFilesByRun[runId] = ownedCaptures }

        agentContextItems = []
        return true
    }

    func steerCodingRun(_ text: String) async -> Bool {
        guard let run = selectedCodingRun, run.status == "working", !isSendingCodingPrompt else { return false }
        isSendingCodingPrompt = true
        defer { isSendingCodingPrompt = false }
        let result = await CodingAgentClient.shared.steer(projectId: projectId, runId: run.runId, text: text)
        if !result.ok || result.outcome != "complete_delivered" {
            codingAgentError = result.error ?? "The instruction could not be applied to this run. Send it as a new task."
            return false
        }
        codingAgentError = nil
        if !clearedMemoryRuns.contains(run.runId) {
            projectMemory.record(.instruction, text, route: memoryRunRoutes[run.runId], runId: run.runId)
        }
        return true
    }

    func savePlanDraft(_ value: String) {
        planDraft = value
        ProjectPlanStore.saveDraft(value, projectId: projectId)
    }

    func addPlanNode(kind: ProjectPlanNodeKind, x: Double, y: Double) -> String {
        let specification: (String, String) = switch kind {
        case .goal: ("New goal", "An area of the product to work on")
        case .page: ("New page", "A page in this area of the product")
        case .task: ("New task", "Work to complete on this page")
        }
        let id = "n-\(UUID().uuidString.lowercased())"
        planCanvas.nodes.append(
            ProjectPlanNode(
                id: id,
                kind: kind,
                title: specification.0,
                subtitle: specification.1,
                x: x,
                y: y
            )
        )
        savePlanCanvas()
        return id
    }

    func openVoicePreview(url raw: String, newTab: Bool) -> String {
        guard let normalized = PreviewAddress.normalize(raw) else {
            return "That does not look like a URL I can open."
        }
        if previewTabs.isEmpty {
            addTab()
        }
        if newTab {
            guard let url = URL(string: normalized) else {
                return "That does not look like a URL I can open."
            }
            openURLInNewTab(url)
            return "Opened \(normalized) in a new preview tab."
        }
        submitAddress(normalized)
        return "Opened \(normalized) in the current preview tab."
    }

    func capturePreviewForVoice(task: String) async -> String {
        guard activeTab?.hasLoadedOnce == true else {
            return "The preview is not ready to capture yet."
        }
        if isVisualCaptureActive || isCaptureMode {
            return "A preview capture is already in progress."
        }
        let tabLabel = activeTab?.displayLabel ?? "Preview"
        let pageURL = currentPreviewPageURL()
        isProgressPanelVisible = true
        isVisualCaptureActive = true
        defer {
            visualHandoff = nil
            isVisualCaptureActive = false
        }
        do {
            visualHandoff = WorkspaceVisualHandoffState(
                phase: .framing,
                current: 1,
                total: 1,
                tabLabel: tabLabel
            )
            try await Task.sleep(nanoseconds: 1_250_000_000)
            visualHandoff = nil
            try await Task.sleep(nanoseconds: 80_000_000)

            let image = try await webHost.captureFullPage(tabId: activeTabId)
            guard let jpeg = WorkspacePreviewCapture.jpegData(from: image) else {
                return "Could not encode the preview screenshot."
            }
            let flightJPEG = WorkspacePreviewCapture.thumbnailJPEG(from: image, maxPixelWidth: 720) ?? jpeg
            visualHandoff = WorkspaceVisualHandoffState(
                phase: .captured,
                current: 1,
                total: 1,
                tabLabel: tabLabel,
                thumbnailJPEG: flightJPEG
            )
            try await Task.sleep(nanoseconds: 420_000_000)

            let fileURL = try WorkspacePreviewCapture.writeJPEG(jpeg, projectId: projectId)
            agentContextItems.append(
                WorkspaceAgentContextItem(
                    path: fileURL.path,
                    name: "Preview capture",
                    isDirectory: false,
                    kind: "image",
                    pageURL: pageURL,
                    ownsFile: true,
                    thumbnailJPEG: WorkspacePreviewCapture.thumbnailJPEG(from: image),
                    sourceJPEG: jpeg
                )
            )
            visualHandoff = WorkspaceVisualHandoffState(
                phase: .attaching,
                current: 1,
                total: 1,
                tabLabel: "Coding Agent",
                thumbnailJPEG: flightJPEG
            )
            try await Task.sleep(nanoseconds: 980_000_000)
            visualHandoff = nil
            isVisualCaptureActive = false

            let request = task.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = request.isEmpty
                ? "Look at the attached preview screenshot and do what it shows needs doing."
                : request
            let started = await sendCodingPrompt(prompt)
            if started {
                return "Captured the active preview and started the coding task."
            }
            return codingAgentError ?? "Could not start the coding task from the preview."
        } catch {
            return error.localizedDescription
        }
    }

    func addVoicePlanItem(kind rawKind: String, title rawTitle: String, subtitle rawSubtitle: String, parent rawParent: String) -> String {
        guard let kind = ProjectPlanNodeKind.normalize(rawKind) else {
            return "Say whether this should be a goal, a page, or a task."
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            return "The \(kind.rawValue) needs a title before I can add it to the plan."
        }
        if let existing = planCanvas.nodes.first(where: {
            $0.kind == kind && $0.title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(title) == .orderedSame
        }) {
            isPlanOpen = true
            return "The plan already has \(kind.rawValue) \"\(existing.title)\". Leave it unless the user asked to change it."
        }

        let parentQuery = rawParent.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent: ProjectPlanNode?
        switch kind {
        case .goal:
            parent = nil
        case .page:
            let goals = planCanvas.nodes.filter { $0.kind == .goal }
            parent = Self.matchPlanParent(goals, query: parentQuery)
            if parent == nil, !parentQuery.isEmpty || goals.count != 1 {
                if goals.isEmpty {
                    return "Add a goal before adding a page."
                }
                let names = goals.map(\.title).joined(separator: ", ")
                return "Which goal should this page sit under? Current goals: \(names)."
            }
        case .task:
            let pages = planCanvas.nodes.filter { $0.kind == .page }
            parent = Self.matchPlanParent(pages, query: parentQuery)
            if parent == nil, !parentQuery.isEmpty || pages.count != 1 {
                if pages.isEmpty {
                    return "Add a page before adding a task."
                }
                let names = pages.map(\.title).joined(separator: ", ")
                return "Which page should this task sit under? Current pages: \(names)."
            }
        }
        let resolvedParent: ProjectPlanNode?
        if kind == .goal {
            resolvedParent = nil
        } else {
            let pool = planCanvas.nodes.filter { $0.kind == (kind == .page ? .goal : .page) }
            if parent != nil {
                resolvedParent = parent
            } else if pool.count == 1, parentQuery.isEmpty {
                resolvedParent = pool[0]
            } else {
                resolvedParent = parent
            }
        }
        if kind != .goal, resolvedParent == nil {
            return kind == .page
                ? "Which goal should this page sit under?"
                : "Which page should this task sit under?"
        }

        let position = Self.placePlanNode(canvas: planCanvas, parent: resolvedParent)
        let subtitle = rawSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = switch kind {
        case .goal: "An area of the product to work on"
        case .page: "A page in this area of the product"
        case .task: "Work to complete on this page"
        }
        let id = "n-\(UUID().uuidString.lowercased())"
        planCanvas.nodes.append(
            ProjectPlanNode(
                id: id,
                kind: kind,
                title: title,
                subtitle: subtitle.isEmpty ? fallback : subtitle,
                x: position.x,
                y: position.y
            )
        )
        if let resolvedParent {
            planCanvas.wires.append(
                ProjectPlanWire(id: "w-\(UUID().uuidString.lowercased())", from: resolvedParent.id, to: id)
            )
        }
        savePlanCanvas()
        isPlanOpen = true
        if let resolvedParent {
            return "Added \(kind.rawValue) \"\(title)\" under \(resolvedParent.kind.rawValue) \"\(resolvedParent.title)\"."
        }
        return "Added \(kind.rawValue) \"\(title)\" to the plan."
    }

    private static func matchPlanParent(_ nodes: [ProjectPlanNode], query: String) -> ProjectPlanNode? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if needle.isEmpty {
            return nodes.count == 1 ? nodes[0] : nil
        }
        if let exact = nodes.first(where: { $0.title.lowercased() == needle }) {
            return exact
        }
        let partial = nodes.filter { $0.title.lowercased().contains(needle) || needle.contains($0.title.lowercased()) }
        if partial.count == 1 { return partial[0] }
        return nil
    }

    private static func placePlanNode(canvas: ProjectPlanCanvas, parent: ProjectPlanNode?) -> (x: Double, y: Double) {
        if let parent {
            let siblings = canvas.wires.filter { $0.from == parent.id }.count
            return (parent.x + 280, parent.y + Double(siblings) * 140)
        }
        let goals = canvas.nodes.filter { $0.kind == .goal }
        return (80, 80 + Double(goals.count) * 160)
    }

    func startVoiceAgent() {
        guard !isVoiceConnecting else { return }
        if voiceAgentStarted, voiceAgent.isReady { return }
        voiceError = nil
        isVoiceConnecting = true
        voiceAgentStarted = true
        UiSounds.playLooping(.voiceAssistantWaiting)
        isUserSpeaking = false
        isAgentSpeaking = false
        agentAudioLevel = 0
        Task { await syncVoiceProjectActions() }
        voiceAgent.start(workspace: self)
    }

    func stopVoiceAgent() {
        UiSounds.stopLooping(.voiceAssistantWaiting)
        voiceAgent.stop()
        voiceAgentStarted = false
        isVoiceConnecting = false
        isVoiceReconnecting = false
        isUserSpeaking = false
        isAgentSpeaking = false
        agentAudioLevel = 0
        _ = PreviewComputerUseRunner.shared.stop(workspace: self)
        clearComputerUse()
        Task { await syncVoiceProjectActions() }
    }

    func noteVoiceReady() {
        let wasReconnecting = isVoiceReconnecting
        isVoiceConnecting = false
        isVoiceReconnecting = false
        voiceAgentStarted = true
        UiSounds.stopLooping(.voiceAssistantWaiting)
        if !wasReconnecting { UiSounds.play(.voiceAssistantStart) }
    }

    func noteVoiceReconnecting() {
        UiSounds.stopLooping(.voiceAssistantWaiting)
        isVoiceConnecting = true
        isVoiceReconnecting = true
        isUserSpeaking = false
        isAgentSpeaking = false
        agentAudioLevel = 0
    }

    func noteVoiceFailed(_ message: String) {
        UiSounds.stopLooping(.voiceAssistantWaiting)
        voiceError = message
        voiceAgent.stop()
        voiceAgentStarted = false
        isVoiceConnecting = false
        isVoiceReconnecting = false
        isUserSpeaking = false
        isAgentSpeaking = false
        agentAudioLevel = 0
        Task { await syncVoiceProjectActions() }
    }

    /// Both voice transports report the RMS of audio being played, not transcript arrival.
    func updateAgentAudioLevel(_ rms: Double) {
        guard voiceAgentStarted, !isAgentMuted, rms.isFinite else {
            agentAudioLevel = 0
            isAgentSpeaking = false
            return
        }
        let level = min(1, max(0, rms / 0.09))
        // Hysteresis avoids flickering at the noise floor between syllables.
        isAgentSpeaking = level > (isAgentSpeaking ? 0.05 : 0.08)
        agentAudioLevel = level
    }

    func appendVoiceTranscript(role: String, text: String, remember: Bool = true) {
        if remember { projectMemory.recordTranscript(role: role, delta: text, route: currentPreviewPageURL()) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let last = voiceTranscript.last, last.role == role {
            voiceTranscript[voiceTranscript.count - 1].text += trimmed
        } else {
            voiceTranscript.append(VoiceTranscriptTurn(role: role, text: trimmed))
        }
        if voiceTranscript.count > 80 {
            voiceTranscript.removeFirst(voiceTranscript.count - 80)
        }
    }

    func updatePlanNode(_ node: ProjectPlanNode) {
        guard let index = planCanvas.nodes.firstIndex(where: { $0.id == node.id }) else { return }
        planCanvas.nodes[index] = node
        savePlanCanvas()
    }

    func deletePlanNode(_ nodeId: String) {
        guard !planImplementation.isImplementing else { return }
        planCanvas.nodes.removeAll { $0.id == nodeId }
        planCanvas.wires.removeAll { $0.from == nodeId || $0.to == nodeId }
        planImplementation.statuses.removeValue(forKey: nodeId)
        savePlanCanvas()
        persistPlanRunStatuses()
    }

    func connectPlanNodes(from: String, to: String) {
        guard from != to,
              planCanvas.nodes.contains(where: { $0.id == from }),
              planCanvas.nodes.contains(where: { $0.id == to }),
              !planCanvas.wires.contains(where: { $0.from == from && $0.to == to })
        else { return }
        planCanvas.wires.append(
            ProjectPlanWire(id: "w-\(UUID().uuidString.lowercased())", from: from, to: to)
        )
        savePlanCanvas()
    }

    func deletePlanWire(_ wireId: String) {
        guard !planImplementation.isImplementing else { return }
        planCanvas.wires.removeAll { $0.id == wireId }
        savePlanCanvas()
    }

    func generateProjectPlan() async {
        let idea = planDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idea.isEmpty else {
            planGenerationError = "Describe your application idea before generating a plan."
            return
        }
        guard !isGeneratingPlan, !planImplementation.isImplementing else { return }
        guard !voiceAgentStarted else {
            planGenerationError = "Stop the voice session before generating a plan with the coding agent."
            return
        }
        guard let root = projectPlanRootURL(), let payload = codingProjectPayload() else {
            planGenerationError = "This project does not have a folder path configured."
            return
        }

        isGeneratingPlan = true
        isFinalizingPlanGeneration = false
        planGenerationError = nil
        planGenerationSummary = nil
        planGenerationSteps = []
        planGenerationPhase = "starting"
        planGenerationRunId = nil
        planGenerationAgentStarted = false
        isProgressPanelVisible = true
        cleanupPlanArtifacts(at: root)

        let configured = await CodingAgentClient.shared.configure(
            project: payload,
            credentials: codingCredentials()
        )
        guard configured.ok else {
            failPlanGeneration(configured.error ?? "Could not start the coding agent.")
            return
        }

        let prompt = ProjectPlanPrompts.generation(idea: idea, rootPath: root.path)
        let result = await CodingAgentClient.shared.run(
            projectId: projectId,
            task: prompt,
            contextItems: codingMemoryContext(for: nil),
            previewUrl: nil
        )
        guard result.ok else {
            failPlanGeneration(result.error ?? "Plan generation failed to start.")
            return
        }
        planGenerationRunId = result.runId
        planGenerationAgentStarted = result.runId != nil
        if let runId = result.runId {
            registerCodingRunStarted(runId: runId, task: prompt)
        }

        planGenerationTimeoutTask?.cancel()
        planGenerationTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.isGeneratingPlan else { return }
                self.failPlanGeneration("Plan generation timed out before the plan file was ready.")
            }
        }
    }

    func runPlanItem(_ nodeId: String) async {
        await beginPlanImplementation(rootId: nodeId)
    }

    func implementAllPlanItems() async {
        await beginPlanImplementation(rootId: nil)
    }

    func stopPlanImplementation() async {
        guard planImplementation.isImplementing, !planImplementation.isStopping else { return }
        planImplementationCancelled = true
        planImplementation.isStopping = true
        let result = await CodingAgentClient.shared.stop(
            projectId: projectId,
            runId: planImplementationRunId,
            reason: "Stopped from project plan"
        )
        for (id, status) in Array(planImplementation.statuses) where status == .queued || status == .running {
            planImplementation.statuses[id] = .idle
        }
        planImplementationQueue = []
        planImplementationRunId = nil
        planImplementationAgentStarted = false
        planImplementation.isImplementing = false
        planImplementation.isStopping = false
        planImplementation.activeNodeId = nil
        planImplementation.error = result.ok ? nil : result.error
        persistPlanRunStatuses()
    }

    func registerCodingRunStarted(runId: String, task: String) {
        knownWorkingRunIds.insert(runId)
        dismissedCodingRunIds.remove(runId)
        isProgressPanelVisible = true
        if codingRuns.contains(where: { $0.runId == runId && !$0.items.isEmpty }) {
            selectedCodingRunId = runId
            syncCodingTaskCount()
            return
        }

        let startedAt = Date().timeIntervalSince1970 * 1000
        let placeholder = CodingAgentRunState(
            runId: runId,
            task: task,
            status: "working",
            startedAt: startedAt,
            items: [
                CodingAgentStep(id: "start", label: "Starting a task", status: "in_progress"),
            ],
            lastCommand: task,
            summary: nil,
            summaryStatus: "idle"
        )

        var runs = codingRuns.filter { $0.runId != runId }
        runs.append(placeholder)
        codingRuns = pruneRuns(runs)
        selectedCodingRunId = runId
        syncCodingTaskCount()
    }

    func stopSelectedCodingRun() async {
        let runId = selectedCodingRun?.status == "working" ? selectedCodingRun?.runId : nil
        _ = await requestCodingStop(runId: runId, all: false, reason: "Stopped from UI")
    }

    func stopMobileCodingRun(_ runId: String) async -> CodingAgentCommandResult {
        guard codingRuns.contains(where: { $0.runId == runId && $0.status == "working" }) else {
            return CodingAgentCommandResult(ok: false, error: "That coding task is no longer running.")
        }
        return await requestCodingStop(runId: runId, all: false, reason: "Stopped from iPhone")
    }

    func stopVoiceCodingWork() async -> String {
        guard codingRuns.contains(where: { $0.status == "working" }) else {
            return "No coding task is running."
        }
        let result = await requestCodingStop(runId: nil, all: true, reason: "Stopped from voice")
        if !result.ok {
            return result.error ?? "Could not stop the coding task."
        }
        return result.message ?? "Coding task stopped."
    }

    private func requestCodingStop(runId: String?, all: Bool, reason: String) async -> CodingAgentCommandResult {
        guard !isStoppingCoding else {
            return CodingAgentCommandResult(ok: true, message: "Coding task is already stopping.")
        }
        isStoppingCoding = true
        defer { isStoppingCoding = false }
        for run in codingRuns where run.status == "working" && (all || runId == nil || run.runId == runId) {
            previewTesting?.finish(runId: run.runId)
        }
        let result = await CodingAgentClient.shared.stop(
            projectId: projectId,
            runId: runId,
            all: all,
            reason: reason
        )
        if result.ok {
            codingAgentError = nil
        } else {
            codingAgentError = result.error ?? "Could not stop the coding task."
        }
        return result
    }

    func resetCodingAgent() async {
        guard !isResettingCodingAgent, codingTaskCount == 0 else { return }
        isResettingCodingAgent = true
        codingAgentError = nil
        defer { isResettingCodingAgent = false }
        _ = await CodingAgentClient.shared.configure(
            project: codingProjectPayload() ?? [:],
            credentials: codingCredentials()
        )
        let result = await CodingAgentClient.shared.reset(projectId: projectId)
        if !result.ok {
            codingAgentError = result.error ?? "Could not reset the coding agent."
        } else {
            clearCodingContextUsage()
        }
    }

    private func clearCodingContextUsage() {
        contextUsage = .empty
        for index in codingRuns.indices {
            codingRuns[index].contextUsage = .empty
        }
    }

    func selectCodingRun(_ runId: String) {
        selectedCodingRunId = runId
        if let usage = selectedCodingRun?.contextUsage, usage.hasData {
            contextUsage = usage
        }
    }

    func refreshCheckpoints() async {
        guard let project = codingProjectPayload() else { return }
        let result = await CodingAgentClient.shared.checkpoints(project: project)
        guard result.ok else {
            checkpointError = result.error ?? "Could not load agent changes."
            return
        }
        codingCheckpoints = result.checkpoints
        pendingCheckpointCount = result.pendingCount
        checkpointError = nil
    }

    func decideCheckpoints(
        decision: String,
        checkpointId: String? = nil,
        path: String? = nil,
        workTree: String? = nil
    ) async -> Bool {
        guard !isCheckpointBusy else { return false }
        isCheckpointBusy = true
        defer { isCheckpointBusy = false }
        let result = await CodingAgentClient.shared.checkpointDecide(
            projectId: projectId,
            decision: decision,
            checkpointId: checkpointId,
            path: path,
            workTree: workTree
        )
        guard result.ok else {
            checkpointError = result.error ?? "Could not update the file change."
            return false
        }
        codingCheckpoints = result.checkpoints
        pendingCheckpointCount = result.pendingCount
        checkpointError = nil
        let target = [workTree, path].compactMap { $0 }.joined(separator: "/")
        projectMemory.record(.checkpoint, "\(decision): \(target.isEmpty ? "checkpoint changes" : target)", route: currentPreviewPageURL())
        return true
    }

    func readWorkspaceFile(at path: String) async -> Result<ProjectFileContents, ProjectFileExplorerError> {
        guard let project else {
            return .failure(ProjectFileExplorerError(message: "Project is not ready."))
        }
        let roots = ProjectFileExplorerService.roots(for: project)
        return await Task.detached(priority: .userInitiated) {
            do {
                return .success(try ProjectFileExplorerService.readFile(filePath: path, roots: roots))
            } catch let error as ProjectFileExplorerError {
                return .failure(error)
            } catch {
                return .failure(ProjectFileExplorerError(message: error.localizedDescription))
            }
        }.value
    }

    func writeWorkspaceFile(at path: String, content: String) async -> Result<Void, ProjectFileExplorerError> {
        guard let project else {
            return .failure(ProjectFileExplorerError(message: "Project is not ready."))
        }
        let roots = ProjectFileExplorerService.roots(for: project)
        let route = currentPreviewPageURL()
        let result: Result<Void, ProjectFileExplorerError> = await Task.detached(priority: .userInitiated) {
            do {
                _ = try ProjectFileExplorerService.writeFile(filePath: path, roots: roots, content: content)
                return .success(())
            } catch let error as ProjectFileExplorerError {
                return .failure(error)
            } catch {
                return .failure(ProjectFileExplorerError(message: error.localizedDescription))
            }
        }.value
        if case .success = result { projectMemory.record(.edit, path, route: route) }
        return result
    }

    func loadCheckpointDiff(checkpointId: String, path: String, workTree: String) async -> CodingCheckpointDiff? {
        let result = await CodingAgentClient.shared.checkpointDiff(
            projectId: projectId,
            checkpointId: checkpointId,
            path: path,
            workTree: workTree
        )
        guard result.ok, let diff = result.diff else {
            checkpointError = result.error ?? "Could not load file changes."
            return nil
        }
        checkpointError = nil
        return diff
    }

    func reloadProjectNotes() {
        guard let databaseURL else { return }
        projectNotes = (try? ProjectNoteStore.fetch(databaseURL: databaseURL, projectId: projectId)) ?? projectNotes
    }

    var selectedProjectSkills: [ProjectSkill] {
        let byId = Dictionary(uniqueKeysWithValues: projectSkills.map { ($0.id, $0) })
        return selectedCodingSkillIds.compactMap { byId[$0] }
    }

    func reloadProjectSkills() {
        guard let databaseURL else { return }
        if let skills = try? ProjectSkillStore.fetch(databaseURL: databaseURL, projectId: projectId) {
            projectSkills = skills
            let valid = Set(skills.map(\.id))
            selectedCodingSkillIds.removeAll { !valid.contains($0) }
        }
    }

    func createProjectSkill(name: String, description: String, content: String) -> String? {
        let storedName = ProjectSkillMatching.storedName(name)
        let storedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !storedName.isEmpty, !storedContent.isEmpty else {
            skillsError = "Name and instructions are required."
            return skillsError
        }
        guard let databaseURL else {
            skillsError = "Database is not ready."
            return skillsError
        }
        isSavingProjectSkill = true
        defer { isSavingProjectSkill = false }
        do {
            let id = try ProjectSkillStore.create(
                databaseURL: databaseURL,
                projectId: projectId,
                name: storedName,
                description: description,
                content: storedContent
            )
            reloadProjectSkills()
            if !selectedCodingSkillIds.contains(id) {
                selectedCodingSkillIds.append(id)
            }
            skillsError = nil
            return nil
        } catch {
            skillsError = error.localizedDescription
            return skillsError
        }
    }

    func updateProjectSkill(id: Int, name: String, description: String, content: String) -> String? {
        guard let databaseURL else {
            skillsError = "Database is not ready."
            return skillsError
        }
        isSavingProjectSkill = true
        defer { isSavingProjectSkill = false }
        do {
            try ProjectSkillStore.update(
                databaseURL: databaseURL,
                projectId: projectId,
                id: id,
                name: name,
                description: description,
                content: content
            )
            reloadProjectSkills()
            skillsError = nil
            return nil
        } catch {
            skillsError = error.localizedDescription
            return skillsError
        }
    }

    func deleteProjectSkill(id: Int) -> String? {
        guard let databaseURL else {
            skillsError = "Database is not ready."
            return skillsError
        }
        isSavingProjectSkill = true
        defer { isSavingProjectSkill = false }
        do {
            try ProjectSkillStore.delete(databaseURL: databaseURL, projectId: projectId, id: id)
            selectedCodingSkillIds.removeAll { $0 == id }
            reloadProjectSkills()
            skillsError = nil
            return nil
        } catch {
            skillsError = error.localizedDescription
            return skillsError
        }
    }

    func toggleProjectSkillSelected(_ skillId: Int) {
        if selectedCodingSkillIds.contains(skillId) {
            selectedCodingSkillIds.removeAll { $0 == skillId }
        } else {
            selectedCodingSkillIds.append(skillId)
        }
    }

    func deselectProjectSkill(_ skillId: Int) {
        selectedCodingSkillIds.removeAll { $0 == skillId }
    }

    func selectProjectSkills(names: [String], mode rawMode: String) -> String {
        reloadProjectSkills()
        let mode = ["add", "replace", "remove", "clear"].contains(rawMode) ? rawMode : "add"
        if mode == "clear" {
            selectedCodingSkillIds = []
            return "Cleared selected skills for the next coding task."
        }

        let result = ProjectSkillMatching.match(projectSkills, names: names)
        let matchedIds = result.matched.map(\.id)
        switch mode {
        case "replace":
            selectedCodingSkillIds = matchedIds
        case "remove":
            selectedCodingSkillIds.removeAll { matchedIds.contains($0) }
        default:
            for id in matchedIds where !selectedCodingSkillIds.contains(id) {
                selectedCodingSkillIds.append(id)
            }
        }

        let selectedNames = selectedProjectSkills.map(\.name)
        if selectedNames.isEmpty, !result.missing.isEmpty {
            return "Could not find \(result.missing.joined(separator: ", "))."
        }
        if !result.missing.isEmpty {
            return "Selected \(selectedNames.joined(separator: ", ")). Could not find \(result.missing.joined(separator: ", "))."
        }
        if mode == "remove" {
            let removed = result.matched.map(\.name)
            return removed.isEmpty
                ? "No matching skills to remove."
                : "Removed \(removed.joined(separator: ", ")) from the next coding task."
        }
        return selectedNames.isEmpty
            ? "No skills selected."
            : "Selected \(selectedNames.joined(separator: ", ")) for the next coding task."
    }

    func taskWithSelectedSkills(_ task: String) -> String {
        let selected = selectedProjectSkills
        guard !selected.isEmpty else { return task }
        let blocks = selected.map { skill in
            let description = skill.description.trimmingCharacters(in: .whitespacesAndNewlines)
            let descriptionLine = description.isEmpty ? "" : "\n\(description)"
            return "## Skill: \(skill.name)\(descriptionLine)\n\(skill.content)"
        }
        return task
            + "\n\nThe user selected the following skills for this coding task. Follow these instructions closely:\n\n"
            + blocks.joined(separator: "\n\n")
    }

    func createProjectNote(title: String, content: String) -> String? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedContent.isEmpty else {
            return "Title and content are required."
        }
        guard let databaseURL else { return "Database is not ready." }
        do {
            try ProjectNoteStore.create(
                databaseURL: databaseURL,
                projectId: projectId,
                title: trimmedTitle,
                content: trimmedContent
            )
            projectMemory.record(.note, "Note added: \(trimmedTitle)\n\(trimmedContent)", route: currentPreviewPageURL())
            reloadProjectNotes()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func updateProjectNote(id: Int, title: String, content: String) -> String? {
        guard let databaseURL else { return "Database is not ready." }
        do {
            try ProjectNoteStore.update(
                databaseURL: databaseURL,
                projectId: projectId,
                id: id,
                title: title,
                content: content
            )
            projectMemory.record(.note, "Note updated: \(title)\n\(content)", route: currentPreviewPageURL())
            reloadProjectNotes()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deleteProjectNote(id: Int) -> String? {
        guard let databaseURL else { return "Database is not ready." }
        do {
            try ProjectNoteStore.delete(databaseURL: databaseURL, projectId: projectId, id: id)
            reloadProjectNotes()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func saveCodingTaskNote(title: String, content: String) -> String? {
        guard let databaseURL else { return "Database is not ready." }
        do {
            try ProjectNoteStore.create(
                databaseURL: databaseURL,
                projectId: projectId,
                title: title,
                content: content
            )
            projectMemory.record(.note, "Task note: \(title)\n\(content)", route: currentPreviewPageURL())
            reloadProjectNotes()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func dismissCodingRun(_ runId: String) {
        let target = codingRuns.first { $0.runId == runId }
        dismissedCodingRunIds.insert(runId)
        codingRuns.removeAll { $0.runId == runId }
        if selectedCodingRunId == runId {
            selectedCodingRunId = codingRuns.last(where: { $0.status == "working" })?.runId ?? codingRuns.last?.runId
        }
        syncCodingTaskCount()
        releaseFinishedCaptureFiles()
        if target?.status == "working" {
            Task {
                _ = await CodingAgentClient.shared.stop(
                    projectId: projectId,
                    runId: runId,
                    reason: "Removed from agent panel"
                )
            }
        }
    }

    private func presentAgentContext() {
        if !voiceAgentStarted {
            isCodingChatVisible = true
        }
        isProgressPanelVisible = true
    }

    func removeAgentContext(_ id: String) {
        guard let item = agentContextItems.first(where: { $0.id == id }) else { return }
        agentContextItems.removeAll { $0.id == id }
        if item.ownsFile {
            WorkspacePreviewCapture.deleteFile(item.path)
        }
    }

    func toggleCaptureMode() {
        if isVisualCaptureActive { return }
        if isCaptureMode {
            cancelCaptureMode()
            return
        }
        guard activeTab?.hasLoadedOnce == true,
              currentPreviewPageURL() != nil
        else {
            codingAgentError = "Open a preview page before capturing it."
            isProgressPanelVisible = true
            return
        }

        codingAgentError = nil
        isCaptureMode = true
        let tabId = activeTabId
        webHost.beginCrop(tabId: tabId) { [weak self] rect, size in
            Task { @MainActor in
                guard let self, self.isCaptureMode, self.activeTabId == tabId else { return }
                await self.capturePreview(rect: rect, viewSize: size)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.cancelCaptureMode()
            }
        }
    }

    func cancelCaptureMode() {
        isCaptureMode = false
        webHost.endCrop()
    }

    func capturePreview(rect: CGRect, viewSize: CGSize) async {
        guard !isVisualCaptureActive, viewSize.width > 0, viewSize.height > 0 else { return }
        let tabId = activeTabId
        let pageURL = currentPreviewPageURL(for: tabId)
        let crop = CGRect(
            x: rect.minX / viewSize.width,
            y: rect.minY / viewSize.height,
            width: rect.width / viewSize.width,
            height: rect.height / viewSize.height
        )
        var handoff = WorkspaceVisualHandoffState(
            phase: .framing, current: 1, total: 1,
            tabLabel: activeTab?.displayLabel ?? "Preview", crop: crop, sourceTabID: tabId
        )
        isCapturingPreview = true
        isVisualCaptureActive = true
        visualHandoff = handoff
        cancelCaptureMode()
        defer {
            visualHandoff = nil
            isVisualCaptureActive = false
            isCapturingPreview = false
        }

        do {
            let image = try await webHost.captureRegion(tabId: tabId, rect: rect, viewSize: viewSize)
            let encoded = await Task.detached(priority: .userInitiated) {
                let jpeg = WorkspacePreviewCapture.jpegData(from: image)
                let thumb = WorkspacePreviewCapture.thumbnailJPEG(from: image)
                let flight = WorkspacePreviewCapture.thumbnailJPEG(from: image, maxPixelWidth: 960)
                return (jpeg, thumb, flight)
            }.value
            guard let jpeg = encoded.0 else {
                throw WorkspacePreviewCaptureError.encodeFailed
            }
            let fileURL = try WorkspacePreviewCapture.writeJPEG(jpeg, projectId: projectId)
            if activeTabId == tabId, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                isProgressPanelVisible = true
                handoff.phase = .attaching
                handoff.thumbnailJPEG = encoded.2 ?? jpeg
                visualHandoff = handoff
                try? await Task.sleep(for: VisualMotion.cropFlightDuration)
            }
            agentContextItems.append(
                WorkspaceAgentContextItem(
                    path: fileURL.path,
                    name: "Preview capture",
                    isDirectory: false,
                    kind: "image",
                    pageURL: pageURL,
                    ownsFile: true,
                    thumbnailJPEG: encoded.1,
                    sourceJPEG: jpeg
                )
            )
            presentAgentContext()
        } catch {
            codingAgentError = error.localizedDescription
            isProgressPanelVisible = true
        }
    }

    func saveCaptureMarkup(id: String, markup: WorkspaceCaptureMarkup) -> Bool {
        guard let index = agentContextItems.firstIndex(where: { $0.id == id }) else { return false }
        var item = agentContextItems[index]
        guard item.kind == "image", !item.path.isEmpty else { return false }
        if item.sourceJPEG == nil {
            item.sourceJPEG = try? Data(contentsOf: URL(fileURLWithPath: item.path))
        }
        guard let source = item.sourceJPEG, let base = NSImage(data: source) else {
            codingAgentError = "Could not open the preview capture."
            isProgressPanelVisible = true
            return false
        }

        let stored = markup.isEmpty ? nil : markup
        let output: Data
        let preview: NSImage
        if let stored {
            guard let flat = WorkspacePreviewCapture.flattenedJPEG(base: base, markup: stored),
                  let image = NSImage(data: flat)
            else {
                codingAgentError = "Could not save the marked-up capture."
                isProgressPanelVisible = true
                return false
            }
            output = flat
            preview = image
        } else {
            output = source
            preview = base
        }

        do {
            try output.write(to: URL(fileURLWithPath: item.path), options: .atomic)
        } catch {
            codingAgentError = "Could not save the marked-up capture."
            isProgressPanelVisible = true
            return false
        }

        item.captureMarkup = stored
        item.thumbnailJPEG = WorkspacePreviewCapture.thumbnailJPEG(from: preview)
        agentContextItems[index] = item
        return true
    }

    func addAgentContextText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let label = trimmed.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "Note"
        agentContextItems.append(
            WorkspaceAgentContextItem(
                path: "",
                name: label.count > 42 ? String(label.prefix(41)) + "…" : label,
                isDirectory: false,
                text: trimmed
            )
        )
        presentAgentContext()
    }

    func pickAgentContextFiles() {
        let panel = NSOpenPanel()
        panel.title = "Add to coding agent"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            addAgentContext(
                WorkspaceFileEntry(
                    name: url.lastPathComponent,
                    path: url.path,
                    isDirectory: isDirectory.boolValue
                )
            )
        }
    }

    func enqueuePreviewDownloadDestination(filename: String, complete: @escaping (URL?) -> Void) {
        pendingDownloadDestinations.append((filename: filename, delivery: .webKit(complete: complete)))
        presentNextPreviewDownloadPromptIfNeeded()
    }

    func enqueuePreviewDownloadFromScript(filename: String, data: Data) {
        pendingDownloadDestinations.append((filename: filename, delivery: .fileData(data)))
        presentNextPreviewDownloadPromptIfNeeded()
    }

    func savePreviewDownload(toProjectFolder path: String, filename: String) {
        guard let prompt = previewDownloadPrompt else { return }
        guard let resolved = WorkspacePreviewDownloadDestination.sanitizedFilename(
            filename,
            fallback: prompt.suggestedFilename
        ) else { return }
        let destination = WorkspacePreviewDownloadDestination.uniqueFileURL(
            inDirectory: path,
            filename: resolved
        )
        finishPreviewDownloadPrompt(with: destination)
    }

    func savePreviewDownloadToOtherLocation(filename: String) {
        guard let prompt = previewDownloadPrompt else { return }
        guard let resolved = WorkspacePreviewDownloadDestination.sanitizedFilename(
            filename,
            fallback: prompt.suggestedFilename
        ) else { return }
        let destination = WorkspacePreviewDownloadDestination.pickOtherLocation(
            suggestedFilename: resolved
        )
        finishPreviewDownloadPrompt(with: destination)
    }

    func sendPreviewDownloadToCodingAgent(filename: String) {
        guard let prompt = previewDownloadPrompt else { return }
        guard let resolved = WorkspacePreviewDownloadDestination.sanitizedFilename(
            filename,
            fallback: prompt.suggestedFilename
        ) else { return }
        let destination: URL
        do {
            let directory = try WorkspacePreviewCapture.attachmentDirectory(projectId: projectId)
            destination = WorkspacePreviewDownloadDestination.uniqueFileURL(
                inDirectory: directory.path,
                filename: resolved,
                reservedPaths: codingAgentDownloadPaths
            )
        } catch {
            codingAgentError = "Could not attach the download: \(error.localizedDescription)"
            isProgressPanelVisible = true
            return
        }
        codingAgentDownloadPaths.insert(destination.path)
        if !finishPreviewDownloadPrompt(with: destination) {
            codingAgentDownloadPaths.remove(destination.path)
        }
    }

    func cancelPreviewDownloadPrompt() {
        finishPreviewDownloadPrompt(with: nil)
    }

    private func presentNextPreviewDownloadPromptIfNeeded() {
        guard previewDownloadPrompt == nil, !pendingDownloadDestinations.isEmpty else { return }
        let next = pendingDownloadDestinations[0]
        previewDownloadPrompt = WorkspacePreviewDownloadPrompt(suggestedFilename: next.filename)
    }

    @discardableResult
    private func finishPreviewDownloadPrompt(with destination: URL?) -> Bool {
        guard !pendingDownloadDestinations.isEmpty else {
            previewDownloadPrompt = nil
            return false
        }
        let pending = pendingDownloadDestinations.removeFirst()
        previewDownloadPrompt = nil
        switch pending.delivery {
        case .webKit(let complete):
            complete(destination)
        case .fileData(let data):
            if let destination {
                do {
                    try data.write(to: destination, options: .atomic)
                    if codingAgentDownloadPaths.remove(destination.path) != nil {
                        attachPreviewDownloadToCodingAgent(at: destination)
                    }
                } catch {
                    let forAgent = codingAgentDownloadPaths.remove(destination.path) != nil
                    if forAgent {
                        codingAgentError = "Could not attach the download: \(error.localizedDescription)"
                        isProgressPanelVisible = true
                    } else {
                        self.error = "Could not save download: \(error.localizedDescription)"
                    }
                }
            }
        }
        presentNextPreviewDownloadPromptIfNeeded()
        return true
    }

    private func handlePreviewDownloadFinished(at url: URL) {
        guard codingAgentDownloadPaths.remove(url.path) != nil else { return }
        attachPreviewDownloadToCodingAgent(at: url)
    }

    private func handlePreviewDownloadFailed(at url: URL, message: String) {
        guard codingAgentDownloadPaths.remove(url.path) != nil else { return }
        WorkspacePreviewCapture.deleteFile(url.path)
        codingAgentError = "Could not attach the download: \(message)"
        isProgressPanelVisible = true
    }

    private func attachPreviewDownloadToCodingAgent(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.size] as? NSNumber)?.intValue ?? 0 > 0
        else {
            WorkspacePreviewCapture.deleteFile(url.path)
            codingAgentError = "The download did not finish, so it was not attached."
            isProgressPanelVisible = true
            return
        }

        let pageURL = currentPreviewPageURL()
        if WorkspacePreviewCapture.isRasterImageFile(url) {
            let projectId = self.projectId
            Task {
                let compressed = await Task.detached(priority: .userInitiated) {
                    WorkspacePreviewCapture.compressedAttachment(fromFile: url, projectId: projectId)
                }.value
                let jpegURL = compressed ?? url
                if compressed != nil, compressed?.path != url.path {
                    WorkspacePreviewCapture.deleteFile(url.path)
                }
                agentContextItems.append(
                    WorkspaceAgentContextItem(
                        path: jpegURL.path,
                        name: (compressed == nil ? url : jpegURL).lastPathComponent,
                        isDirectory: false,
                        kind: "image",
                        pageURL: pageURL,
                        ownsFile: true,
                        thumbnailJPEG: WorkspacePreviewCapture.thumbnailJPEG(fromFile: jpegURL),
                        sourceJPEG: imageSourceForAttachment(at: jpegURL)
                    )
                )
                presentAgentContext()
            }
            return
        } else {
            agentContextItems.append(
                WorkspaceAgentContextItem(
                    path: url.path,
                    name: url.lastPathComponent,
                    isDirectory: false,
                    ownsFile: true
                )
            )
        }
        presentAgentContext()
    }

    private func imageSourceForAttachment(at url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url),
              data.count <= 8 * 1024 * 1024,
              NSImage(data: data) != nil
        else { return nil }
        return data
    }

    func goBack() {
        guard let tab = activeTab, tab.canGoBack else { return }
        webHost.goBack(tab.id)
    }

    func goForward() {
        guard let tab = activeTab, tab.canGoForward else { return }
        webHost.goForward(tab.id)
    }

    func reloadActiveTab() {
        guard let tab = activeTab else { return }
        if webHost.existingWebView(for: tab.id) != nil {
            webHost.reload(tab.id)
            return
        }
        ensureLoaded(tab.id)
    }

    func openActiveTabExternally() {
        guard let urlString = currentPreviewPageURL(),
              let url = URL(string: urlString)
        else { return }
        NSWorkspace.shared.open(url)
    }

    func submitAddress(_ raw: String) {
        guard let normalized = PreviewAddress.normalize(raw) else { return }
        if activeTab == nil {
            addTab()
        }
        guard let tab = activeTab else { return }
        PreviewAddressHistoryStore.record(url: normalized, title: nil, countVisit: true)
        rememberedPages[tab.id] = (normalized, rememberedPages[tab.id]?.title ?? "")
        addressHistoryRevision &+= 1
        if let current = tab.url ?? webHost.currentURL(for: tab.id), PreviewAddress.matches(current, normalized) {
            webHost.reload(tab.id)
            return
        }
        navigate(tabId: tab.id, urlString: normalized)
    }

    func forgetVisitedAddress(_ url: String) {
        PreviewAddressHistoryStore.forget(url: url)
        addressHistoryRevision &+= 1
    }

    func addTab() {
        let tab = WorkspacePreviewTab(
            id: "tab-\(UUID().uuidString.lowercased())",
            label: "New tab",
            url: nil,
            isPrimary: false,
            isBookmarked: false
        )
        previewTabs.append(tab)
        activeTabId = tab.id
        persistPreviewSession()
    }

    func reorderTabs(fromId: String, toId: String, placeAfter: Bool) {
        guard fromId != toId,
              let fromIndex = previewTabs.firstIndex(where: { $0.id == fromId })
        else { return }

        var next = previewTabs
        let moved = next.remove(at: fromIndex)
        guard let targetIndex = next.firstIndex(where: { $0.id == toId }) else { return }
        next.insert(moved, at: placeAfter ? targetIndex + 1 : targetIndex)
        guard next.map(\.id) != previewTabs.map(\.id) else { return }
        previewTabs = next
        persistPreviewSession()
    }

    func closeTab(_ id: String) {
        guard let index = previewTabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = previewTabs[index]
        guard !tab.isBookmarked else { return }
        previewTabs.remove(at: index)
        webHost.remove(id)
        previewLoadedTabs.remove(id)
        if activeTabId == id {
            if previewTabs.isEmpty {
                activeTabId = ""
            } else {
                let fallback = previewTabs[min(index, previewTabs.count - 1)]
                activeTabId = fallback.id
            }
        }
        syncNetworkEntries()
        persistPreviewSession()
        syncPreviewWatches()
    }

    func toggleBookmark() {
        guard let databaseURL, let tab = activeTab, !tab.isPrimary else { return }
        let pageURL = tab.url ?? webHost.currentURL(for: tab.id)
        guard let pageURL else { return }

        if tab.isBookmarked, let bookmarkId = tab.bookmarkId {
            do {
                try PreviewBookmarkStore.delete(databaseURL: databaseURL, id: bookmarkId)
            } catch {
                self.error = error.localizedDescription
                return
            }
            let newId = "tab-\(UUID().uuidString.lowercased())"
            webHost.rekey(from: tab.id, to: newId)
            updateTab(tab.id) {
                $0.id = newId
                $0.isBookmarked = false
                $0.bookmarkId = nil
                $0.url = pageURL
                $0.label = PreviewAddress.tabLabel(for: pageURL)
            }
            if activeTabId == tab.id { activeTabId = newId }
            syncNetworkEntries()
            persistPreviewSession()
            return
        }

        do {
            let bookmark = try PreviewBookmarkStore.create(
                databaseURL: databaseURL,
                projectId: projectId,
                url: pageURL,
                label: bookmarkLabel(for: tab, url: pageURL)
            )
            let newId = "bookmark-\(bookmark.id)"
            webHost.rekey(from: tab.id, to: newId)
            updateTab(tab.id) {
                $0.id = newId
                $0.isBookmarked = true
                $0.bookmarkId = bookmark.id
                $0.url = bookmark.url
                $0.label = bookmark.label
            }
            if activeTabId == tab.id { activeTabId = newId }
            syncNetworkEntries()
            persistPreviewSession()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func addAgentContext(_ entry: WorkspaceFileEntry) {
        if agentContextItems.contains(where: { $0.path == entry.path }) {
            presentAgentContext()
            return
        }
        if !entry.isDirectory, WorkspacePreviewCapture.isRasterImageFile(URL(fileURLWithPath: entry.path)) {
            let projectId = self.projectId
            Task {
                let compressed = await Task.detached(priority: .userInitiated) {
                    WorkspacePreviewCapture.compressedAttachment(
                        fromFile: URL(fileURLWithPath: entry.path),
                        projectId: projectId
                    )
                }.value
                let jpegURL = compressed ?? URL(fileURLWithPath: entry.path)
                let item = WorkspaceAgentContextItem(
                    path: jpegURL.path,
                    name: entry.name,
                    isDirectory: false,
                    kind: "image",
                    ownsFile: compressed != nil,
                    thumbnailJPEG: WorkspacePreviewCapture.thumbnailJPEG(fromFile: jpegURL),
                    sourceJPEG: imageSourceForAttachment(at: jpegURL)
                )
                if !agentContextItems.contains(where: { $0.path == item.path }) {
                    agentContextItems.append(item)
                }
                presentAgentContext()
            }
            return
        }
        agentContextItems.append(
            WorkspaceAgentContextItem(
                path: entry.path,
                name: entry.name,
                isDirectory: entry.isDirectory
            )
        )
        presentAgentContext()
    }

    /// Keep the workspace open until its close actions have finished successfully.
    func prepareEndSession() async -> Bool {
        isEndingSession = true
        endSessionError = nil
        endingSessionMessage = "Running close actions..."
        if let projectPayload = projectActionsPayload() {
            guard let databaseURL else {
                return failEndSession("The project database is not ready. Please try again.")
            }
            let configured = await ProjectActionsClient.shared.configure(databasePath: databaseURL.path)
            guard configured.ok else {
                return failEndSession(configured.error ?? "Could not connect to project actions.")
            }
            let closed = await ProjectActionsClient.shared.runClose(project: projectPayload, projectId: projectId)
            guard closed.ok else {
                return failEndSession(closed.error ?? "A close action could not finish. Check its logs and try again.")
            }
        }
        endingSessionMessage = "Stopping project actions..."
        let stopped = await ProjectActionsClient.shared.stopAll(projectId: projectId)
        guard stopped.ok else {
            return failEndSession(stopped.error ?? "Could not stop the remaining project actions.")
        }
        endingSessionMessage = "Closing session..."
        stopPreviewWatches()
        persistPreviewSession()
        webHost.releaseRunningContent()
        stopVoiceAgent()
        await closeCodingAgent()
        return true
    }

    private func failEndSession(_ message: String) -> Bool {
        endSessionError = message
        isEndingSession = false
        return false
    }

    private func closeCodingAgent() async {
        previewTesting?.stop()
        removeCodingInteractions { _ in true }
        if codingRuns.contains(where: { $0.status == "working" }) {
            _ = await requestCodingStop(runId: nil, all: true, reason: "Session ended")
        }
        await CodingAgentClient.shared.release(projectId: projectId)
        codingAgentPrepared = false
    }

    func endSessionSpaceId() -> Int? {
        cancelCaptureMode()
        for item in agentContextItems where item.ownsFile {
            WorkspacePreviewCapture.deleteFile(item.path)
        }
        for paths in captureFilesByRun.values {
            paths.forEach { WorkspacePreviewCapture.deleteFile($0) }
        }
        captureFilesByRun.removeAll()
        voiceEditorContextsByRun.removeAll()
        return project?.spaceId
    }

    func reloadProjectActions() async {
        guard let projectPayload = projectActionsPayload() else { return }
        let result = await ProjectActionsClient.shared.list(project: projectPayload, projectId: projectId)
        if result.ok {
            projectActions = result.actions
            projectActionsError = nil
            syncPreviewWatches()
        } else {
            projectActionsError = result.error
        }
    }

    func saveProjectAction(
        id: Int?,
        name: String,
        command: String,
        previewUrl: String,
        workingDirectory: String,
        runOnStartup: Bool,
        runOnClose: Bool,
        isLongRunning: Bool
    ) async -> Bool {
        guard let projectPayload = projectActionsPayload() else {
            projectActionsError = "Project is not loaded yet."
            return false
        }
        guard let databaseURL else {
            projectActionsError = "Database is not ready."
            return false
        }

        let configured = await ProjectActionsClient.shared.configure(databasePath: databaseURL.path)
        guard configured.ok else {
            projectActionsError = configured.error ?? "Could not connect to the project actions host."
            return false
        }

        isSavingProjectAction = true
        defer { isSavingProjectAction = false }

        var payload: [String: Any] = [
            "projectId": projectId,
            "name": name,
            "command": command,
            "previewUrl": previewUrl,
            "workingDirectory": workingDirectory,
            "runOnStartup": runOnStartup,
            "runOnClose": runOnClose,
            "isLongRunning": isLongRunning,
        ]

        let result: ProjectActionsCommandResult
        if let id {
            payload["id"] = id
            result = await ProjectActionsClient.shared.update(project: projectPayload, payload: payload)
        } else {
            result = await ProjectActionsClient.shared.create(project: projectPayload, payload: payload)
        }

        if result.ok {
            await reloadProjectActions()
            projectActionsError = nil
            return true
        }
        projectActionsError = result.error
        return false
    }

    func deleteProjectAction(_ action: ProjectAction) async {
        let result = await ProjectActionsClient.shared.delete(projectId: projectId, actionId: action.id)
        if result.ok {
            await reloadProjectActions()
        } else {
            projectActionsError = result.error
        }
    }

    func runProjectAction(_ action: ProjectAction) async {
        guard let projectPayload = projectActionsPayload() else { return }
        let result = await ProjectActionsClient.shared.run(project: projectPayload, actionId: action.id)
        if result.ok {
            openActionPreviewTab(action, tabOnly: true)
            await reloadProjectActions()
        } else {
            projectActionsError = result.error
            if let error = result.error {
                appendProjectActionError(action.id, error)
            }
            // Match the Rust desktop panel: a failed run opens its output.
            projectActionLogsActionId = action.id
        }
    }

    /// Open the live preview of a saved action, if it has an address yet.
    func openProjectActionPreview(_ action: ProjectAction) {
        guard let url = action.effectivePreviewURL else { return }
        openActionPreviewTab(action, url: url)
    }

    func stopProjectAction(_ action: ProjectAction) async {
        let result = await ProjectActionsClient.shared.stop(projectId: projectId, actionId: action.id)
        if result.ok {
            await reloadProjectActions()
        } else {
            projectActionsError = result.error
        }
    }

    func fetchProjectActionLogs(_ action: ProjectAction) async -> String {
        let result = await ProjectActionsClient.shared.getLogs(projectId: action.projectId, actionId: action.id)
        guard result.ok else {
            appendProjectActionError(action.id, "Could not load action logs: \(result.error ?? "The actions host did not return logs.")")
            return projectActionLogs[action.id] ?? ""
        }
        let remote = result.logs ?? ""
        let local = projectActionLogs[action.id] ?? ""
        let text = ProjectActionLogText.tail(Self.mergedActionLogs(local: local, remote: remote), maximumBytes: 512 * 1024)
        projectActionLogs[action.id] = text
        return text
    }

    /// Keeps a startup failure such as "port already in use" when the host log is empty,
    /// keeps whichever copy already contains the other, and splices the streamed tail
    /// back on when a snapshot overlaps the live output that arrived while it was in flight.
    nonisolated static func mergedActionLogs(local: String, remote: String) -> String {
        let remoteTrimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let localTrimmed = local.trimmingCharacters(in: .whitespacesAndNewlines)
        if remoteTrimmed.isEmpty || local.contains(remoteTrimmed) { return local }
        if localTrimmed.isEmpty || remote.contains(localTrimmed) { return remote }

        if let first = local.split(separator: "\n", omittingEmptySubsequences: false)
            .first(where: { !$0.isEmpty }),
           let range = remote.range(of: String(first), options: .backwards) {
            let overlap = String(remote[range.lowerBound...])
            if local.hasPrefix(overlap) {
                return remote + String(local.dropFirst(overlap.count))
            }
        }

        var merged = remote
        for line in local.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("[error]"), !merged.contains(trimmed) else { continue }
            if !merged.hasSuffix("\n") { merged.append("\n") }
            merged.append(trimmed)
            merged.append("\n")
        }
        return merged
    }

    func syncVoiceProjectActions() async {
        await ProjectActionsClient.shared.setVoiceSessionActive(voiceAgentStarted)
    }

    private func bootstrapProjectActions() async {
        guard let databaseURL else { return }
        let configured = await ProjectActionsClient.shared.configure(databasePath: databaseURL.path)
        guard configured.ok else {
            projectActionsError = configured.error
            return
        }
        await reloadProjectActions()
        await runStartupProjectActions()
    }

    private func runStartupProjectActions() async {
        guard let projectPayload = projectActionsPayload() else { return }
        let result = await ProjectActionsClient.shared.runStartup(project: projectPayload, projectId: projectId)
        await reloadProjectActions()
        guard !result.ok || !result.hookFailures.isEmpty else { return }
        // The host reports each open hook separately, so one bad folder or
        // command no longer hides the rest. Surface it next to its logs.
        for failure in result.hookFailures {
            guard let actionId = failure.actionId else { continue }
            appendProjectActionError(actionId, failure.message)
        }
        projectActionsError = result.error
    }

    private func projectActionsPayload() -> [String: Any]? {
        guard let project else { return nil }
        let isWorkspace = project.isWorkspace
        var folders = [project.path]
        if let members = project.workspace?.projects, !members.isEmpty {
            folders = members.map(\.path)
        }
        return [
            "path": project.path,
            "isWorkspace": isWorkspace,
            "workspaceFolders": folders,
        ]
    }

    private func appendProjectActionLog(_ actionId: Int, _ chunk: String) {
        guard !chunk.isEmpty else { return }
        let current = projectActionLogs[actionId] ?? ""
        projectActionLogs[actionId] = ProjectActionLogText.tail(current + chunk, maximumBytes: 512 * 1024)
    }

    private func appendProjectActionError(_ actionId: Int, _ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let current = projectActionLogs[actionId] ?? ""
        if current.contains(trimmed) { return }
        appendProjectActionLog(actionId, "\n[error] \(trimmed)\n")
    }

    private func applyProjectActionStatus(_ payload: [String: Any]) {
        guard let actionId = payload["actionId"] as? Int ?? (payload["actionId"] as? NSNumber)?.intValue else {
            return
        }
        let status = payload["status"] as? String ?? ""

        if status == "running" { projectActionLogs[actionId] = "" }
        if status == "output", let chunk = payload["output"] as? String {
            appendProjectActionLog(actionId, chunk)
        }
        if status == "error", let message = payload["error"] as? String {
            appendProjectActionError(actionId, message)
            let action = projectActions.first { $0.id == actionId }
            let command = action?.command ?? "Project action \(actionId)"
            let exit = optionalInt(payload["exitCode"]).map { "Exit code \($0)\n" } ?? ""
            projectMemory.record(.failure, "\(command)\n\(exit)\(message)",
                                 route: action?.effectivePreviewURL ?? currentPreviewPageURL())
        }

        if let index = projectActions.firstIndex(where: { $0.id == actionId }) {
            switch status {
            case "running":
                if isEndingSession, projectActions[index].runOnClose {
                    endingSessionMessage = "Running \(projectActions[index].name)..."
                }
                let started = projectActions[index].status != "running"
                projectActions[index].status = "running"
                if let preview = payload["previewUrl"] as? String, !preview.isEmpty {
                    projectActions[index].livePreviewUrl = preview
                }
                if started {
                    let action = projectActions[index]
                    projectMemory.record(.action, "Started \(action.name): \(action.command)",
                                         route: action.effectivePreviewURL ?? currentPreviewPageURL())
                    if let preview = action.effectivePreviewURL {
                        forgetPreviewLoads(matching: preview)
                    } else {
                        previewRestartedActions.insert(actionId)
                    }
                }
                syncPreviewWatches()
            case "preview-ready":
                projectActions[index].previewReady = true
                if let preview = payload["previewUrl"] as? String, !preview.isEmpty {
                    projectActions[index].livePreviewUrl = preview
                    if previewRestartedActions.remove(actionId) != nil {
                        forgetPreviewLoads(matching: preview)
                    }
                    if let action = projectActions.first(where: { $0.id == actionId }) {
                        openActionPreviewTab(action, url: preview)
                    }
                }
                syncPreviewWatches()
                narrateProjectAction(projectActions[index], success: true, detail: "The preview is ready.")
            case "stopped":
                projectActions[index].status = "idle"
                projectActions[index].previewReady = false
                previewRestartedActions.remove(actionId)
                syncPreviewWatches()
                narrateProjectAction(projectActions[index], success: true, detail: "It stopped.")
            case "error":
                projectActions[index].status = "idle"
                projectActions[index].previewReady = false
                previewRestartedActions.remove(actionId)
                syncPreviewWatches()
                narrateProjectAction(projectActions[index], success: false, detail: "It failed.")
            default:
                break
            }
        } else if status == "preview-ready" || status == "running" {
            Task { await reloadProjectActions() }
        }
    }

    private func openActionPreviewTab(_ action: ProjectAction, url: String? = nil, tabOnly: Bool = false) {
        let actionTabId = "action-\(action.id)"
        let requested = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let previewURL = (requested?.isEmpty == false) ? requested : nil
        let shouldLoad = !tabOnly && previewURL != nil
        let serverURL = previewURL ?? (tabOnly ? nonempty(action.effectivePreviewURL) : nil)

        if let serverURL, let existing = previewTab(matchingServer: serverURL) {
            if let previewURL {
                recordActionPreviewURL(action.id, raw: previewURL)
            }
            selectPreviewTab(existing.id, reload: shouldLoad)
            discardEmptyActionTab(actionTabId, keeping: existing.id)
            return
        }

        if previewTabs.contains(where: { $0.id == actionTabId }) {
            if shouldLoad, let previewURL {
                recordActionPreviewURL(action.id, raw: previewURL)
                focusPreviewTab(actionTabId, url: previewURL)
            } else {
                activeTabId = actionTabId
                syncNetworkEntries()
                ensureLoaded(actionTabId)
                persistPreviewSession()
            }
            return
        }

        if shouldLoad, let previewURL, let normalized = normalizedPreviewURL(previewURL) {
            let tab = WorkspacePreviewTab(
                id: "tab-\(UUID().uuidString.lowercased())",
                label: action.name,
                url: normalized,
                isPrimary: false,
                isBookmarked: false
            )
            previewTabs.append(tab)
            recordActionPreviewURL(action.id, raw: previewURL)
            focusPreviewTab(tab.id, url: normalized)
            return
        }

        let tab = WorkspacePreviewTab(
            id: actionTabId,
            label: action.name,
            url: nil,
            isPrimary: false,
            isBookmarked: false
        )
        previewTabs.append(tab)
        activeTabId = actionTabId
        syncNetworkEntries()
        persistPreviewSession()
    }

    private func queuedContextPayload() -> [[String: String]] {
        agentContextItems.compactMap { item in
            if let text = item.text, !text.isEmpty {
                return ["kind": "text", "label": item.name, "text": text]
            }
            let trimmedPath = item.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPath.isEmpty else { return nil }
            if item.kind == "image" {
                var payload = [
                    "kind": "image",
                    "label": item.name,
                    "path": trimmedPath,
                ]
                if let pageURL = item.pageURL, !pageURL.isEmpty {
                    payload["url"] = pageURL
                }
                let written = item.captureMarkup?.labels
                    .map(\.text)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty } ?? []
                if !written.isEmpty {
                    payload["notes"] = written.joined(separator: "\n")
                }
                return payload
            }
            return [
                "kind": item.isDirectory ? "folder" : "file",
                "label": item.name,
                "path": trimmedPath,
            ]
        }
    }

    private func releaseFinishedCaptureFiles() {
        let finished = captureFilesByRun.keys.filter { runId in
            if knownWorkingRunIds.contains(runId) { return false }
            guard let run = codingRuns.first(where: { $0.runId == runId }) else { return true }
            return run.status != "working"
        }
        for runId in finished {
            if let context = voiceEditorContextsByRun.removeValue(forKey: runId) {
                Task { await fileExplorer.reconcileVoiceEdit(context) }
            }
            guard let paths = captureFilesByRun.removeValue(forKey: runId) else { continue }
            paths.forEach { WorkspacePreviewCapture.deleteFile($0) }
        }
    }

    /// Prepare the selected coding engine as soon as the project opens.
    private func prepareCodingAgent() async {
        await previewTesting?.start()
        guard let payload = codingProjectPayload() else { return }
        let credentials = codingCredentials()
        let apiKey = credentials["apiKey"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard credentials["runtime"] == "codex" || !apiKey.isEmpty else { return }
        let prepared = await CodingAgentClient.shared.prepare(project: payload, credentials: credentials)
        codingAgentPrepared = prepared.ok
    }

    private func codingCredentials() -> [String: String] {
        guard let databaseURL else { return [:] }
        return (try? AiSettingsStore.codingCredentials(databaseURL: databaseURL)) ?? [:]
    }

    private func codingProjectPayload() -> [String: Any]? {
        guard let project else { return nil }
        let folders: [[String: String]]
        if let workspace = project.workspace, workspace.isWorkspace, !workspace.projects.isEmpty {
            folders = workspace.projects.map { ["name": $0.name, "path": $0.path] }
        } else if !project.path.isEmpty {
            folders = [["name": ProjectDisplayLogic.displayName(for: project), "path": project.path]]
        } else {
            folders = []
        }
        guard let primary = folders.first?["path"], !primary.isEmpty else { return nil }
        let isWorkspace = project.workspace?.isWorkspace ?? false
        return [
            "projectId": project.id,
            "projectName": isWorkspace ? (project.workspace?.name ?? project.name) : ProjectDisplayLogic.displayName(for: project),
            "projectPath": project.path,
            "primaryProjectPath": primary,
            "isWorkspace": isWorkspace,
            "workspaceName": project.workspace?.name ?? "",
            "workspaceFolders": folders,
            "previewTools": previewTesting?.configuration ?? [:],
        ]
    }

    private func savePlanCanvas() {
        ProjectPlanStore.saveCanvas(planCanvas, projectId: projectId)
    }

    private func persistPlanRunStatuses() {
        ProjectPlanStore.saveRunStatuses(planImplementation.statuses, projectId: projectId)
    }

    private func projectPlanRootURL() -> URL? {
        guard let project else { return nil }
        if let first = project.workspace?.projects.first, !first.path.isEmpty {
            return URL(fileURLWithPath: first.path, isDirectory: true)
        }
        guard !project.path.isEmpty else { return nil }
        return URL(fileURLWithPath: project.path, isDirectory: true)
    }

    private func cleanupPlanArtifacts(at root: URL) {
        let directory = root
            .appendingPathComponent(".webuildfy", isDirectory: true)
            .appendingPathComponent("plan", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    private func failPlanGeneration(_ message: String) {
        planGenerationTimeoutTask?.cancel()
        planGenerationTimeoutTask = nil
        isGeneratingPlan = false
        isFinalizingPlanGeneration = false
        planGenerationRunId = nil
        planGenerationAgentStarted = false
        planGenerationPhase = "idle"
        planGenerationError = message
    }

    private func finishPlanGeneration() async {
        guard isGeneratingPlan, let root = projectPlanRootURL() else { return }
        planGenerationPhase = "loading-plan"
        let graphURL = root
            .appendingPathComponent(".webuildfy", isDirectory: true)
            .appendingPathComponent("plan", isDirectory: true)
            .appendingPathComponent("plan-graph.json")

        var generated: ProjectPlanCanvas?
        for _ in 0..<12 {
            if let data = try? Data(contentsOf: graphURL),
               let text = String(data: data, encoding: .utf8),
               let parsed = ProjectPlanGraph.parse(text),
               !parsed.nodes.isEmpty {
                generated = parsed
                break
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if generated == nil, let summary = planGenerationSummary {
            generated = ProjectPlanGraph.parse(summary)
        }
        guard let generated, !generated.nodes.isEmpty else {
            failPlanGeneration(
                "Could not load the generated plan at \(graphURL.path). Ask the coding agent to write valid JSON there and try again."
            )
            return
        }

        planCanvas = generated
        savePlanCanvas()
        planImplementation = ProjectPlanImplementationState()
        ProjectPlanStore.clearRunStatuses(projectId: projectId)
        cleanupPlanArtifacts(at: root)
        planGenerationTimeoutTask?.cancel()
        planGenerationTimeoutTask = nil
        isGeneratingPlan = false
        isFinalizingPlanGeneration = false
        planGenerationRunId = nil
        planGenerationAgentStarted = false
        planGenerationPhase = "idle"
        planGenerationError = nil
        isPlanDraftOpen = false
    }

    private func beginPlanImplementation(rootId: String?) async {
        guard !planImplementation.isImplementing else { return }
        guard !isGeneratingPlan else {
            planImplementation.error = "Wait for plan generation to finish before implementing items."
            return
        }
        guard !voiceAgentStarted else {
            planImplementation.error = "Stop the voice session before implementing plan items."
            return
        }
        let items = ProjectPlanLogic.workItems(canvas: planCanvas, rootId: rootId)
        guard !items.isEmpty else {
            planImplementation.error = "Add goals, pages, and tasks before implementing the plan."
            return
        }
        let pending = items.filter { planImplementation.statuses[$0.id] != .done }
        let queue = (pending.isEmpty ? items : pending).map(\.id)
        for id in queue {
            planImplementation.statuses[id] = .queued
        }
        planImplementationQueue = queue
        planImplementationIndex = 0
        planImplementationCancelled = false
        planImplementationRunId = nil
        planImplementationAgentStarted = false
        planImplementationSummaryStatus = "idle"
        planImplementation.isImplementing = true
        planImplementation.isStopping = false
        planImplementation.activeNodeId = queue.first
        planImplementation.current = 0
        planImplementation.total = queue.count
        planImplementation.error = nil
        persistPlanRunStatuses()
        await startNextPlanItem()
    }

    private func startNextPlanItem() async {
        guard planImplementation.isImplementing, !planImplementationCancelled else { return }
        if planImplementationIndex >= planImplementationQueue.count {
            planImplementation.isImplementing = false
            planImplementation.activeNodeId = nil
            planImplementation.current = planImplementationQueue.count
            planImplementationRunId = nil
            planImplementationAgentStarted = false
            planImplementationQueue = []
            persistPlanRunStatuses()
            return
        }
        if planImplementationIndex > 0 {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard planImplementation.isImplementing, !planImplementationCancelled else { return }
        }
        let nodeId = planImplementationQueue[planImplementationIndex]
        guard let node = planCanvas.nodes.first(where: { $0.id == nodeId }) else {
            planImplementationIndex += 1
            await startNextPlanItem()
            return
        }
        guard let payload = codingProjectPayload() else {
            failPlanImplementation(nodeId: nodeId, message: "Project folder path is not configured.")
            return
        }

        planImplementation.statuses[nodeId] = .running
        planImplementation.activeNodeId = nodeId
        planImplementation.current = planImplementationIndex + 1
        planImplementationRunId = nil
        planImplementationAgentStarted = false
        planImplementationSummaryStatus = "idle"
        persistPlanRunStatuses()
        isProgressPanelVisible = true

        let configured = await CodingAgentClient.shared.configure(
            project: payload,
            credentials: codingCredentials()
        )
        guard configured.ok else {
            failPlanImplementation(nodeId: nodeId, message: configured.error ?? "Could not start the coding agent.")
            return
        }
        let prompt = ProjectPlanPrompts.implementation(
            node: node,
            path: ProjectPlanLogic.path(to: nodeId, canvas: planCanvas),
            current: planImplementationIndex + 1,
            total: planImplementationQueue.count
        )
        let previewURL = currentPreviewPageURL()
        let result = await CodingAgentClient.shared.run(
            projectId: projectId,
            task: prompt,
            contextItems: codingMemoryContext(for: previewURL),
            previewUrl: previewURL
        )
        guard result.ok else {
            failPlanImplementation(
                nodeId: nodeId,
                message: result.error ?? "The coding agent could not start this plan item."
            )
            return
        }
        planImplementationRunId = result.runId
        planImplementationAgentStarted = result.runId != nil
        if let runId = result.runId {
            registerCodingRunStarted(runId: runId, task: prompt)
        }
    }

    private func failPlanImplementation(nodeId: String, message: String) {
        planImplementation.statuses[nodeId] = .error
        for id in planImplementationQueue.dropFirst(planImplementationIndex + 1)
        where planImplementation.statuses[id] == .queued {
            planImplementation.statuses[id] = .idle
        }
        planImplementation.isImplementing = false
        planImplementation.isStopping = false
        planImplementation.activeNodeId = nil
        planImplementation.error = message
        planImplementationRunId = nil
        planImplementationAgentStarted = false
        planImplementationQueue = []
        persistPlanRunStatuses()
    }

    private func completeCurrentPlanItem() {
        guard planImplementation.isImplementing,
              planImplementationIndex < planImplementationQueue.count
        else { return }
        let nodeId = planImplementationQueue[planImplementationIndex]
        let failed = planImplementationSummaryStatus == "error"
        planImplementation.statuses[nodeId] = failed ? .error : .done
        planImplementationRunId = nil
        planImplementationAgentStarted = false
        planImplementation.activeNodeId = nil
        planImplementationIndex += 1
        persistPlanRunStatuses()
        if failed {
            failPlanImplementation(
                nodeId: nodeId,
                message: "The coding agent reported an error while implementing this item."
            )
            return
        }
        Task { [weak self] in
            await self?.startNextPlanItem()
        }
    }

    private func handlePlanAgentEvent(_ event: [String: Any]) {
        let runId = event["runId"] as? String
        let status = event["status"] as? String ?? "idle"
        let summaryStatus = event["lastCommandSummaryStatus"] as? String
        let summary = event["lastCommandSummary"] as? String

        if isGeneratingPlan {
            if let expected = planGenerationRunId, let runId, expected != runId { return }
            if let steps = parseSteps(event["items"] as? [[String: Any]]) {
                planGenerationSteps = steps
            }
            if let summary, !summary.isEmpty { planGenerationSummary = summary }
            if status == "working" {
                planGenerationAgentStarted = true
                if planGenerationRunId == nil { planGenerationRunId = runId }
                planGenerationPhase = summaryStatus == "streaming" ? "summarizing" : "working"
                return
            }
            if status == "idle", planGenerationAgentStarted || planGenerationRunId != nil, !isFinalizingPlanGeneration {
                isFinalizingPlanGeneration = true
                Task { [weak self] in await self?.finishPlanGeneration() }
            }
            return
        }

        guard planImplementation.isImplementing, !planImplementationCancelled else { return }
        if let expected = planImplementationRunId, let runId, expected != runId { return }
        if let summaryStatus { planImplementationSummaryStatus = summaryStatus }
        if status == "working" {
            planImplementationAgentStarted = true
            if planImplementationRunId == nil { planImplementationRunId = runId }
            return
        }
        if status == "idle", planImplementationAgentStarted || planImplementationRunId != nil {
            completeCurrentPlanItem()
        }
    }

    private var respondingToCodingInteractions: Set<CodingAgentInteraction.Key> = []

    func decideCodingApproval(revision: UUID, approved: Bool) async -> Bool {
        guard let request = codingInteractions.first(where: { $0.isApproval && $0.summaryRevision == revision }) else {
            return false
        }
        return await respondToCodingInteraction(request, approved: approved, answers: [])
    }

    @discardableResult
    func respondToCodingInteraction(_ request: CodingAgentInteraction, approved: Bool, answers: [[String: Any]]) async -> Bool {
        guard let current = codingInteractions.first(where: { $0.key == request.key }),
              current.summaryRevision == request.summaryRevision,
              !approved || current.canApprove,
              respondingToCodingInteractions.insert(request.key).inserted else { return false }
        defer { respondingToCodingInteractions.remove(request.key) }
        if let continuation = previewApprovals.removeValue(forKey: request.key) {
            removeCodingInteractions { $0.key == request.key }
            continuation.resume(returning: approved)
            return true
        }
        guard let project else { return false }
        let result = await CodingAgentClient.shared.respondToInteraction(projectId: project.id, requestId: request.id, response: ["approved": approved, "answers": answers])
        if result.ok { removeCodingInteractions { $0.key == request.key && $0.summaryRevision == request.summaryRevision } }
        else { codingAgentError = result.error ?? "Could not send your answer." }
        return result.ok
    }

    func receiveCodingInteraction(_ request: CodingAgentInteraction) {
        if let existing = codingInteractions.first(where: { $0.key == request.key }),
           existing.approvalContext == request.approvalContext, existing.title == request.title,
           existing.details == request.details { return }
        removeCodingInteractions { $0.key == request.key }
        codingInteractions.append(request)
        isProgressPanelVisible = true
        if request.isApproval { startCodingApprovalSummary(request) }
    }

    func retryCodingApprovalSummary(_ request: CodingAgentInteraction) {
        guard let index = codingInteractions.firstIndex(where: { $0.key == request.key }),
              codingInteractions[index].approvalSummary == .unavailable else { return }
        codingInteractions[index].approvalSummary = .loading
        codingInteractions[index].summaryRevision = UUID()
        startCodingApprovalSummary(codingInteractions[index])
    }

    private func startCodingApprovalSummary(_ request: CodingAgentInteraction) {
        approvalSummaryTasks[request.key]?.cancel()
        approvalSummaryTasks[request.key] = Task { [weak self, generate = approvalSummaryGenerator, databaseURL] in
            let result: CodingAgentInteraction.ApprovalSummary
            do {
                result = .ready(try await generate(databaseURL, request))
            } catch {
                result = .unavailable
            }
            guard !Task.isCancelled, let self,
                  let index = self.codingInteractions.firstIndex(where: {
                      $0.key == request.key && $0.summaryRevision == request.summaryRevision
                  }) else { return }
            self.codingInteractions[index].approvalSummary = result
            self.approvalSummaryTasks[request.key] = nil
        }
    }

    private func removeCodingInteractions(where predicate: (CodingAgentInteraction) -> Bool) {
        let matching = codingInteractions.filter(predicate)
        let revisions = Set(matching.map(\.summaryRevision))
        for request in matching {
            previewApprovals.removeValue(forKey: request.key)?.resume(returning: false)
            approvalSummaryTasks.removeValue(forKey: request.key)?.cancel()
        }
        codingInteractions.removeAll { revisions.contains($0.summaryRevision) }
    }

    func requestPreviewApproval(runId: String, details: [String: Any]) async -> Bool {
        let raw: [String: Any] = ["id": "preview-\(UUID().uuidString)", "kind": "tool", "payload": details]
        guard let request = CodingAgentInteraction.parse(raw, runId: runId),
              codingRuns.contains(where: { $0.runId == runId && $0.status == "working" }), !isEndingSession else { return false }
        if codingCredentials()["fullAccess"] == "true" { return true }
        return await withCheckedContinuation { continuation in
            previewApprovals[request.key] = continuation
            receiveCodingInteraction(request)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(150))
                self?.removeCodingInteractions { $0.key == request.key }
            }
        }
    }

    func resolvePreviewApprovals(runId: String) {
        removeCodingInteractions { $0.runId == runId && previewApprovals[$0.key] != nil }
    }

    private func applyCodingAgentEvent(_ payload: [String: Any]) {
        let type = payload["type"] as? String ?? ""
        if type == "webuildfy-memory" {
            applyProjectMemoryEvent(payload)
            return
        }
        if type == "webuildfy-interaction-resolved" {
            if let id = payload["requestId"] as? String {
                let runId = payload["runId"] as? String
                removeCodingInteractions { $0.id == id && (runId == nil || $0.runId == runId) }
            }
            return
        }
        if type == "webuildfy-interaction" {
            if let raw = payload["request"] as? [String: Any], let request = CodingAgentInteraction.parse(raw, runId: payload["runId"] as? String ?? "") {
                receiveCodingInteraction(request)
            }
            return
        }
        if type == "webuildfy-bridge-setup" {
            let phase = payload["phase"] as? String ?? ""
            if phase == "ready" || phase == "done" || phase == "failed" {
                codingBridgeSetup = nil
                return
            }
            isProgressPanelVisible = true
            codingBridgeSetup = CodingBridgeSetupState(
                phase: phase,
                received: int64Value(payload["received"]),
                total: optionalInt64(payload["total"]),
                percent: optionalInt(payload["percent"]),
                version: (payload["version"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "1.0.37"
            )
            return
        }
        if type == "webuildfy-coding-runs" || type == "webuildfy-coding-agent-info" {
            if let runs = payload["runs"] as? [[String: Any]] {
                mergeRunSummaries(runs)
            }
            if type == "webuildfy-coding-agent-info" {
                codingRuntime = CursorRuntime.normalized(payload["runtime"] as? String)
                applyContextUsage(payload["contextUsage"] as? [String: Any])
            }
            return
        }
        if type == "webuildfy-agent-checkpoints" {
            let listed = CodingAgentClient.parseCheckpointList(payload)
            codingCheckpoints = listed.checkpoints
            pendingCheckpointCount = listed.pendingCount
            return
        }
        if type == "webuildfy-ui" {
            handlePlanAgentEvent(payload)
            applyProgress(payload)
        }
    }

    private func applyContextUsage(_ raw: [String: Any]?) {
        guard let parsed = parseContextUsage(raw) else { return }
        if let selected = selectedCodingRun, selected.contextUsage.hasData {
            contextUsage = selected.contextUsage
        } else {
            contextUsage = parsed
        }
    }

    private func parseContextUsage(_ raw: Any?) -> CodingAgentContextUsage? {
        guard let raw = raw as? [String: Any] else { return nil }
        return CodingAgentContextUsage(
            inputTokens: intValue(raw["inputTokens"]),
            contextWindow: max(intValue(raw["contextWindow"]), 1),
            percent: intValue(raw["percent"]),
            hasData: boolValue(raw["hasData"])
        )
    }

    private func mergeRunSummaries(_ summaries: [[String: Any]]) {
        let previousIds = Set(codingRuns.map(\.runId))
        var byId = Dictionary(uniqueKeysWithValues: codingRuns.map { ($0.runId, $0) })
        var newWorkingRunId: String?
        for summary in summaries {
            guard let runId = summary["runId"] as? String else { continue }
            let status = summary["status"] as? String ?? "idle"
            if dismissedCodingRunIds.contains(runId), status != "working" {
                byId.removeValue(forKey: runId)
                knownWorkingRunIds.remove(runId)
                continue
            }
            if status == "working" {
                dismissedCodingRunIds.remove(runId)
                knownWorkingRunIds.insert(runId)
                if !previousIds.contains(runId) {
                    newWorkingRunId = runId
                }
            } else {
                knownWorkingRunIds.remove(runId)
            }
            let task = summary["task"] as? String ?? ""
            let startedAt = doubleValue(summary["startedAt"])
            if var existing = byId[runId] {
                existing.task = task.isEmpty ? existing.task : task
                existing.status = status
                if startedAt > 0 { existing.startedAt = startedAt }
                if existing.lastCommand == nil || existing.lastCommand?.isEmpty == true {
                    existing.lastCommand = task
                }
                if let usage = parseContextUsage(summary["contextUsage"]) {
                    existing.contextUsage = usage
                }
                byId[runId] = existing
            } else {
                byId[runId] = CodingAgentRunState(
                    runId: runId,
                    task: task.isEmpty ? "Coding task" : task,
                    status: status,
                    startedAt: startedAt > 0 ? startedAt : Date().timeIntervalSince1970 * 1000,
                    items: [],
                    lastCommand: task,
                    summary: nil,
                    summaryStatus: "idle",
                    contextUsage: parseContextUsage(summary["contextUsage"]) ?? .empty
                )
            }
        }
        codingRuns = pruneRuns(Array(byId.values))
        selectedCodingRunId = pickSelectedRunId(
            incoming: newWorkingRunId,
            preferIncoming: newWorkingRunId != nil
        )
        syncCodingTaskCount()
        if let selected = selectedCodingRun, selected.contextUsage.hasData {
            contextUsage = selected.contextUsage
        }
        releaseFinishedCaptureFiles()
    }

    func clearProjectMemory() throws {
        try projectMemory.clear()
        clearedMemoryRuns.formUnion(memoryRunRoutes.keys)
        clearedMemoryRuns.formUnion(codingRuns.map(\.runId))
        memoryRunRoutes.removeAll()
    }

    func projectMemoryContext() -> String {
        projectMemory.context(for: currentPreviewPageURL())
    }

    private func codingMemoryContext(for previewURL: String?) -> [[String: String]] {
        projectMemory.flushTranscript()
        let memory = projectMemory.context(for: previewURL)
        guard !memory.isEmpty else { return [] }
        return [["kind": "project_memory", "text": memory]]
    }

    private func applyProjectMemoryEvent(_ event: [String: Any]) {
        guard let runId = event["runId"] as? String, !clearedMemoryRuns.contains(runId),
              let id = event["id"] as? String, let detail = event["detail"] as? String else { return }
        let kind: ProjectMemoryKind
        switch event["kind"] as? String {
        case "task":
            kind = .task
            memoryRunRoutes[runId] = ProjectMemoryText.route(event["route"] as? String)
        case "edit": kind = .edit
        case "failure": kind = .failure
        case "command": kind = .command
        case "progress": kind = .progress
        default: return
        }
        projectMemory.record(kind, detail, route: memoryRunRoutes[runId], runId: runId,
                             key: "\(runId):\(kind.rawValue):\(id)")
    }

    private func applyProgress(_ event: [String: Any]) {
        let runId = (event["runId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "legacy-\(projectId)"
        let status = event["status"] as? String ?? "idle"
        if !clearedMemoryRuns.contains(runId) {
            let summaryStatus = event["lastCommandSummaryStatus"] as? String ?? ""
            if status == "idle", ["done", "stopped", "error"].contains(summaryStatus) {
                let summary = event["lastCommandSummary"] as? String ?? ""
                projectMemory.record(summaryStatus == "error" ? .failure : .outcome,
                    "\(summaryStatus.capitalized): \(summary)", route: memoryRunRoutes[runId], runId: runId,
                    key: "\(runId):outcome")
            }
        }
        if dismissedCodingRunIds.contains(runId), status != "working" {
            codingRuns.removeAll { $0.runId == runId }
            knownWorkingRunIds.remove(runId)
            syncCodingTaskCount()
            releaseFinishedCaptureFiles()
            return
        }
        if status == "working" {
            dismissedCodingRunIds.remove(runId)
        }

        let isNewWorking = status == "working" && !knownWorkingRunIds.contains(runId)
        if status == "working" {
            knownWorkingRunIds.insert(runId)
        } else {
            knownWorkingRunIds.remove(runId)
            previewTesting?.finish(runId: runId)
            removeCodingInteractions { $0.runId == runId }
        }

        let existing = codingRuns.first { $0.runId == runId }
        let command = event["lastCommand"] as? String
        let items = parseSteps(event["items"] as? [[String: Any]]) ?? existing?.items ?? []
        let summary = event["lastCommandSummary"] as? String ?? existing?.summary
        let summaryStatus = event["lastCommandSummaryStatus"] as? String ?? existing?.summaryStatus ?? "idle"
        let next = CodingAgentRunState(
            runId: runId,
            task: command?.isEmpty == false ? command! : (existing?.task ?? "Coding task"),
            status: status,
            startedAt: existing?.startedAt ?? Date().timeIntervalSince1970 * 1000,
            items: items,
            lastCommand: command ?? existing?.lastCommand,
            summary: summary,
            summaryStatus: summaryStatus,
            contextUsage: parseContextUsage(event["contextUsage"]) ?? existing?.contextUsage ?? .empty
        )
        var runs = codingRuns.filter { $0.runId != runId }
        runs.append(next)
        codingRuns = pruneRuns(runs)
        previewRefreshedCodingRunIds.formIntersection(Set(codingRuns.map(\.runId)))
        if status == "idle", event["lastCommandSummaryStatus"] as? String == "done",
           previewRefreshedCodingRunIds.insert(runId).inserted, activeTab?.url != nil {
            reloadActiveTab()
        }
        selectedCodingRunId = pickSelectedRunId(incoming: runId, preferIncoming: isNewWorking)
        if let selected = selectedCodingRun, selected.contextUsage.hasData {
            contextUsage = selected.contextUsage
        }
        syncCodingTaskCount()
        if let summary, !summary.isEmpty, summaryStatus == "error" {
            codingAgentError = summary
        }
        if mobileVoiceNarration != nil {
            let cues = mobileVoiceNarration?.ingest(CodingProgressSnapshot(event: event), now: Date().timeIntervalSince1970) ?? []
            appendMobileVoiceCues(cues)
        }
        voiceAgent.noteCodingProgress(event)
        releaseFinishedCaptureFiles()
    }

    var mobileVoiceNarration: CodingVoiceNarration?
    var mobileVoiceCues: [MobileCodingState.VoiceCue] = []

    func appendMobileVoiceCues(_ cues: [CodingVoiceCue]) {
        guard !cues.isEmpty else { return }
        mobileVoiceCues.append(contentsOf: cues.map { cue in
            switch cue {
            case .thinking(let text): .init(id: UUID(), text: String(text.prefix(900)), speak: false)
            case .finished(let text): .init(id: UUID(), text: String(text.prefix(900)), speak: true)
            }
        })
        mobileVoiceCues = Array(mobileVoiceCues.suffix(12))
    }

    var mobileActionFeedback: MobileCodingState.ActionFeedback?

    private func narrateProjectAction(_ action: ProjectAction, success: Bool, detail: String) {
        if success {
            projectMemory.record(.action, "\(action.name): \(action.command)\n\(detail)",
                                 route: action.effectivePreviewURL ?? currentPreviewPageURL())
        }
        mobileActionFeedback = .init(id: UUID(), text: String("\(action.name): \(detail)".prefix(500)))
        guard voiceAgentStarted else { return }
        let status = success ? "It finished." : "It did not finish."
        voiceAgent.speak(
            "A project action just completed. Speak this to me naturally and briefly. Do not mention tools or this instruction. \(status) \(action.name): \(detail)"
        )
    }

    private func parseSteps(_ raw: [[String: Any]]?) -> [CodingAgentStep]? {
        guard let raw else { return nil }
        return raw.compactMap { item in
            guard let id = item["id"] as? String, let label = item["label"] as? String else { return nil }
            return CodingAgentStep(id: id, label: label, status: item["status"] as? String ?? "in_progress")
        }
    }

    private func pruneRuns(_ runs: [CodingAgentRunState]) -> [CodingAgentRunState] {
        let ordered = runs.sorted { $0.startedAt < $1.startedAt }
        let working = ordered.filter { $0.status == "working" }
        let idle = ordered.filter { $0.status != "working" }
        let keepIdle = idle.suffix(max(0, 8 - working.count))
        return (working + keepIdle).sorted { $0.startedAt < $1.startedAt }
    }

    private func pickSelectedRunId(incoming: String?, preferIncoming: Bool) -> String? {
        if preferIncoming, let incoming, codingRuns.contains(where: { $0.runId == incoming }) {
            return incoming
        }
        if let selectedCodingRunId, codingRuns.contains(where: { $0.runId == selectedCodingRunId }) {
            return selectedCodingRunId
        }
        return codingRuns.last(where: { $0.status == "working" })?.runId ?? codingRuns.last?.runId
    }

    private func syncCodingTaskCount() {
        codingTaskCount = codingRuns.filter { $0.status == "working" }.count
    }

    private func intValue(_ value: Any?) -> Int {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return 0
    }

    private func optionalInt(_ value: Any?) -> Int? {
        guard value != nil else { return nil }
        let parsed = intValue(value)
        return parsed
    }

    private func int64Value(_ value: Any?) -> Int64 {
        if let number = value as? Int64 { return number }
        if let number = value as? NSNumber { return number.int64Value }
        return 0
    }

    private func optionalInt64(_ value: Any?) -> Int64? {
        guard let value else { return nil }
        if value is NSNull { return nil }
        return int64Value(value)
    }

    private func doubleValue(_ value: Any?) -> Double {
        if let number = value as? Double { return number }
        if let number = value as? NSNumber { return number.doubleValue }
        return 0
    }

    private func boolValue(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    @discardableResult
    private func restorePreviewSession() -> Bool {
        guard let stored = PreviewSessionStore.load(projectId: projectId), !stored.tabs.isEmpty else {
            return false
        }

        previewTabs = stored.tabs.map { storedTab in
            WorkspacePreviewTab(
                id: storedTab.id,
                label: storedTab.label,
                url: storedTab.url,
                isPrimary: storedTab.isPrimary,
                isBookmarked: storedTab.isBookmarked,
                bookmarkId: storedTab.bookmarkId,
                hasLoadedOnce: storedTab.url != nil
            )
        }
        activeTabId = stored.activeTabId
        previewDevicesByTab = stored.previewDevicesByTab
        previewHeightsByTab = stored.previewHeightsByTab.mapValues { CGFloat($0) }
        sanitizePreviewDeviceSelections()

        if let primaryIndex = previewTabs.firstIndex(where: \.isPrimary) {
            updateTab(previewTabs[primaryIndex].id) { $0.label = displayProjectName }
        }
        return true
    }

    private func loadPreviewTabsAfterRestore() {
        for tab in previewTabs where tab.url != nil {
            ensureLoaded(tab.id)
        }
        syncNetworkEntries()
    }

    private static func isBlankPreviewURL(_ url: String) -> Bool {
        let value = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.isEmpty || value == "about:blank" || value.hasPrefix("about:")
    }

    private func syncPreviewTabURLsFromWebHost() {
        guard !webHost.isReleasingContent else { return }
        for tab in previewTabs {
            guard let liveURL = webHost.currentURL(for: tab.id), !Self.isBlankPreviewURL(liveURL) else { continue }
            updateTab(tab.id) { tab in
                tab.url = liveURL
                if !tab.isPrimary && !tab.isBookmarked {
                    tab.label = PreviewAddress.tabLabel(for: liveURL)
                }
            }
        }
    }

    func persistPreviewSessionOnExit() {
        persistPreviewSession()
    }

    private func persistPreviewSession() {
        syncPreviewTabURLsFromWebHost()
        let tabs = previewTabs.map { tab in
            StoredPreviewTab(
                id: tab.id,
                label: tab.label,
                url: tab.url,
                isPrimary: tab.isPrimary,
                isBookmarked: tab.isBookmarked,
                bookmarkId: tab.bookmarkId
            )
        }
        guard !tabs.isEmpty else {
            PreviewSessionStore.clear(projectId: projectId)
            return
        }
        let session = StoredPreviewSession(
            activeTabId: activeTabId,
            tabs: tabs,
            previewDevicesByTab: previewDevicesByTab,
            previewHeightsByTab: previewHeightsByTab.mapValues { Double($0) }
        )
        PreviewSessionStore.save(session, projectId: projectId)
    }

    private func loadBookmarks() throws {
        guard let databaseURL else { return }
        let bookmarks = try PreviewBookmarkStore.fetch(databaseURL: databaseURL, projectId: projectId)
        for bookmark in bookmarks {
            let id = "bookmark-\(bookmark.id)"
            guard !previewTabs.contains(where: { $0.id == id || $0.bookmarkId == bookmark.id }) else { continue }
            previewTabs.append(
                WorkspacePreviewTab(
                    id: id,
                    label: bookmark.label,
                    url: bookmark.url,
                    isPrimary: false,
                    isBookmarked: true,
                    bookmarkId: bookmark.id
                )
            )
        }
    }

    private func openURLInNewTab(_ url: URL) {
        guard let normalized = PreviewAddress.normalize(url.absoluteString) else { return }
        if let existing = previewTab(matchingURL: normalized) {
            focusPreviewTab(existing.id, url: normalized)
            return
        }
        let tab = WorkspacePreviewTab(
            id: "tab-\(UUID().uuidString.lowercased())",
            label: PreviewAddress.tabLabel(for: normalized),
            url: normalized,
            isPrimary: false,
            isBookmarked: false
        )
        previewTabs.append(tab)
        focusPreviewTab(tab.id, url: normalized)
        persistPreviewSession()
    }

    private func normalizedPreviewURL(_ raw: String) -> String? {
        PreviewAddress.normalize(raw) ?? (URL(string: raw) != nil ? raw : nil)
    }

    private func previewTab(matchingURL raw: String) -> WorkspacePreviewTab? {
        guard let normalized = normalizedPreviewURL(raw) else { return nil }
        return previewTabs.first { tab in
            if let current = tab.url, PreviewAddress.samePage(current, normalized) { return true }
            if let live = webHost.currentURL(for: tab.id), PreviewAddress.samePage(live, normalized) { return true }
            return false
        }
    }

    private func previewTab(matchingServer raw: String) -> WorkspacePreviewTab? {
        guard let normalized = normalizedPreviewURL(raw) else { return nil }
        let matches = previewTabs.filter { tab in
            if let current = tab.url, PreviewAddress.sameServer(current, normalized) { return true }
            if let live = webHost.currentURL(for: tab.id), PreviewAddress.sameServer(live, normalized) { return true }
            return false
        }
        if let active = matches.first(where: { $0.id == activeTabId }) { return active }
        return matches.first
    }

    private func nonempty(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func selectPreviewTab(_ tabId: String, reload: Bool) {
        activeTabId = tabId
        syncNetworkEntries()
        if reload, webHost.existingWebView(for: tabId) != nil {
            webHost.reload(tabId)
        } else {
            ensureLoaded(tabId)
        }
        webHost.notifyViewportResize(tabId: tabId)
        persistPreviewSession()
    }

    private func discardEmptyActionTab(_ actionTabId: String, keeping tabId: String) {
        guard actionTabId != tabId,
              let tab = previewTabs.first(where: { $0.id == actionTabId }),
              tab.url == nil,
              webHost.currentURL(for: actionTabId) == nil
        else { return }
        closeTab(actionTabId)
    }

    private func recordActionPreviewURL(_ actionId: Int, raw: String) {
        actionPreviewLoadedURL[actionId] = normalizedPreviewURL(raw) ?? raw
    }

    private func focusPreviewTab(_ tabId: String, url raw: String?) {
        activeTabId = tabId
        syncNetworkEntries()

        guard let raw,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let normalized = normalizedPreviewURL(raw)
        else {
            ensureLoaded(tabId)
            webHost.notifyViewportResize(tabId: tabId)
            return
        }

        let currentURL = previewTabs.first(where: { $0.id == tabId })?.url ?? webHost.currentURL(for: tabId)
        if let currentURL, PreviewAddress.samePage(currentURL, normalized) {
            updateTab(tabId) { $0.url = normalized }
            if webHost.existingWebView(for: tabId) != nil {
                webHost.reload(tabId)
            } else if let url = URL(string: normalized) {
                webHost.load(url, in: tabId)
            }
        } else {
            navigate(tabId: tabId, urlString: normalized)
        }
        webHost.notifyViewportResize(tabId: tabId)
        persistPreviewSession()
    }

    private func bookmarkLabel(for tab: WorkspacePreviewTab, url: String) -> String {
        let title = tab.pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? PreviewAddress.tabLabel(for: url) : title
    }

    private func navigate(tabId: String, urlString: String) {
        updateTab(tabId) { tab in
            tab.url = urlString
            tab.isLoading = true
            tab.pageTitle = nil
            tab.faviconData = nil
            if !tab.isPrimary && !tab.isBookmarked {
                tab.label = PreviewAddress.tabLabel(for: urlString)
            }
        }
        if let bookmarkId = previewTabs.first(where: { $0.id == tabId })?.bookmarkId, let databaseURL {
            try? PreviewBookmarkStore.update(databaseURL: databaseURL, id: bookmarkId, url: urlString, label: nil)
        }
        if let url = URL(string: urlString) {
            webHost.load(url, in: tabId)
        }
        persistPreviewSession()
    }

    private func ensureLoaded(_ id: String) {
        guard let tab = previewTabs.first(where: { $0.id == id }),
              let urlString = tab.url,
              let url = URL(string: urlString)
        else { return }
        if webHost.currentURL(for: id) == nil {
            webHost.load(url, in: id)
        }
    }

    private func notePreviewDocumentFinished(_ tabId: String, succeeded: Bool) {
        guard !webHost.isReleasingContent, previewTabs.contains(where: { $0.id == tabId }) else { return }
        if succeeded {
            previewLoadedTabs.insert(tabId)
            if let server = previewServerIdentity(for: tabId) {
                previewProbeAttempt[server] = 0
            }
        } else {
            previewLoadedTabs.remove(tabId)
            if let server = previewServerIdentity(for: tabId), runningPreviewServers().contains(server) {
                previewProbeAttempt[server] = max(previewProbeAttempt[server] ?? 0, 1)
                if previewWatchTasks[server] == nil {
                    syncPreviewWatches()
                }
                return
            }
        }
        syncPreviewWatches()
    }

    private func forgetPreviewLoads(matching raw: String) {
        guard let server = PreviewServerIdentity(urlString: raw) else { return }
        previewProbeAttempt[server] = 0
        stopPreviewWatch(server)
        for tab in previewTabs where PreviewServerIdentity(urlString: tab.url ?? "") == server {
            previewLoadedTabs.remove(tab.id)
        }
    }

    private func runningPreviewServers() -> Set<PreviewServerIdentity> {
        var servers = Set<PreviewServerIdentity>()
        for action in projectActions where action.isRunning || action.previewReady {
            guard let raw = action.effectivePreviewURL, let server = PreviewServerIdentity(urlString: raw) else { continue }
            servers.insert(server)
        }
        return servers
    }

    private func previewServerIdentity(for tabId: String) -> PreviewServerIdentity? {
        guard let url = previewTabs.first(where: { $0.id == tabId })?.url else { return nil }
        return PreviewServerIdentity(urlString: url)
    }

    /// Tabs on this server that are on screen and have not loaded since the server started.
    private func tabsWaiting(on server: PreviewServerIdentity) -> [String] {
        previewTabs.compactMap { tab in
            guard !previewLoadedTabs.contains(tab.id),
                  tab.id == activeTabId || webHost.existingWebView(for: tab.id) != nil,
                  PreviewServerIdentity(urlString: tab.url ?? "") == server
            else { return nil }
            return tab.id
        }
    }

    private func syncPreviewWatches() {
        guard !webHost.isReleasingContent else {
            stopPreviewWatches()
            return
        }
        let servers = runningPreviewServers()
        let needed = Set(servers.filter { !tabsWaiting(on: $0).isEmpty })
        for server in previewWatchTasks.keys where !needed.contains(server) {
            previewWatchTasks.removeValue(forKey: server)?.cancel()
            if !servers.contains(server) {
                previewProbeAttempt[server] = nil
            }
        }
        for server in needed {
            startPreviewWatch(server)
        }
    }

    private func startPreviewWatch(_ server: PreviewServerIdentity) {
        guard previewWatchTasks[server] == nil else { return }
        previewWatchTasks[server] = Task { [weak self] in
            var attempt = self?.previewProbeAttempt[server] ?? 0
            while !Task.isCancelled {
                if attempt > 0 {
                    try? await Task.sleep(for: PreviewReachability.retryDelay(afterAttempt: attempt - 1))
                }
                guard let self, !Task.isCancelled else { return }
                guard self.runningPreviewServers().contains(server) else {
                    self.stopPreviewWatch(server)
                    return
                }
                if self.tabsWaiting(on: server).isEmpty {
                    self.stopPreviewWatch(server)
                    self.previewProbeAttempt[server] = nil
                    return
                }

                let open = await PreviewPortProbe.isOpen(server)
                guard !Task.isCancelled else { return }

                if open {
                    // Tabs may have loaded, closed, or navigated elsewhere during the probe.
                    for tabId in self.tabsWaiting(on: server) where !self.webHost.isLoading(tabId) {
                        self.refreshPreviewTab(tabId)
                    }
                }

                attempt = min(attempt + 1, 5)
                self.previewProbeAttempt[server] = attempt
            }
        }
    }

    private func refreshPreviewTab(_ tabId: String) {
        guard let urlString = previewTabs.first(where: { $0.id == tabId })?.url,
              let url = URL(string: urlString)
        else { return }
        // Reload can do nothing after a failed first load. Load the tab's intended
        // address explicitly, bypassing URL deduplication for the failed document.
        webHost.load(url, in: tabId, force: true)
    }

    private func stopPreviewWatch(_ server: PreviewServerIdentity) {
        previewWatchTasks.removeValue(forKey: server)?.cancel()
    }

    private func stopPreviewWatches() {
        for task in previewWatchTasks.values {
            task.cancel()
        }
        previewWatchTasks.removeAll()
        previewRestartedActions.removeAll()
    }

    private func applyWebState(_ tabId: String) {
        guard !webHost.isReleasingContent else { return }
        let liveURL = webHost.currentURL(for: tabId)
        if let liveURL, Self.isBlankPreviewURL(liveURL) { return }
        updateTab(tabId) { tab in
            tab.canGoBack = webHost.canGoBack(tabId)
            tab.canGoForward = webHost.canGoForward(tabId)
            tab.isLoading = webHost.isLoading(tabId)
            if !tab.isLoading {
                tab.hasLoadedOnce = true
            }
            if let liveURL {
                let previousURL = tab.url
                tab.url = liveURL
                if !tab.isPrimary && !tab.isBookmarked {
                    tab.label = PreviewAddress.tabLabel(for: liveURL)
                }
                if tab.isLoading, previousURL != liveURL {
                    tab.pageTitle = nil
                    if webHost.faviconData(for: tabId) == nil {
                        tab.faviconData = nil
                    }
                }
                if !tab.isLoading {
                    tab.pageTitle = webHost.pageTitle(for: tabId)
                    tab.faviconData = webHost.faviconData(for: tabId)
                }
            }
        }
        if !webHost.isLoading(tabId) {
            rememberVisitedPage(tabId)
        }
        if let liveURL, let bookmarkId = previewTabs.first(where: { $0.id == tabId })?.bookmarkId, let databaseURL {
            try? PreviewBookmarkStore.update(databaseURL: databaseURL, id: bookmarkId, url: liveURL, label: nil)
        }
        if tabId == activeTabId {
            syncNetworkEntries()
        }
    }

    private func rememberVisitedPage(_ tabId: String) {
        guard let url = webHost.currentURL(for: tabId) else { return }
        let title = webHost.pageTitle(for: tabId) ?? ""
        let previous = rememberedPages[tabId]
        if let previous, PreviewAddress.samePage(previous.url, url), previous.title == title { return }
        let countVisit = previous.map { !PreviewAddress.samePage($0.url, url) } ?? true
        rememberedPages[tabId] = (url, title)
        let route = ProjectMemoryText.route(url)
        if !route.isEmpty, route != ProjectMemoryText.route(previous?.url) {
            projectMemory.record(.preview, title.isEmpty ? route : title, route: route)
        }
        PreviewAddressHistoryStore.record(url: url, title: title.isEmpty ? nil : title, countVisit: countVisit)
        addressHistoryRevision &+= 1
    }

    private func syncNetworkEntries() {
        networkEntries = webHost.entries(for: activeTabId)
    }

    private func updateTab(_ id: String, _ change: (inout WorkspacePreviewTab) -> Void) {
        guard let index = previewTabs.firstIndex(where: { $0.id == id }) else { return }
        change(&previewTabs[index])
    }
}
