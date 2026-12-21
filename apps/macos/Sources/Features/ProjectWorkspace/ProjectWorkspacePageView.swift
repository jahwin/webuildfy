import AppKit
import SwiftUI
import WebKit

struct ProjectWorkspacePageView: View {
    @Environment(AppState.self) private var appState
    let projectId: Int

    @State private var viewModel: ProjectWorkspaceViewModel
    @AppStorage("workspace.tabsSidebarExpanded") private var isTabSidebarExpanded = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var mobileEncoder: MobilePreviewEncoder?
    @State private var previewSize = CGSize(width: 1280, height: 800)

    init(projectId: Int) {
        self.projectId = projectId
        _viewModel = State(initialValue: ProjectWorkspaceViewModel(projectId: projectId))
    }

    var body: some View {
        Group {
            if viewModel.isLoading {
                loadingState
            } else if viewModel.project == nil {
                errorState
            } else {
                workspaceContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255))
        .extendUnderWindowTitleBar()
        .task(id: appState.databaseStatus) {
            await syncDatabaseAndRefresh()
        }
        .task(id: appState.mobilePreview.request?.id) {
            await switchToRequestedMobileProject()
        }
        .task(id: appState.mobilePreview.request) {
            await streamPreviewToMobile()
        }
        .task(id: appState.mobilePreview.request?.id) {
            guard let request = appState.mobilePreview.request, request.projectId == projectId else { return }
            await appState.mobilePreview.shareCodingState(viewModel, id: request.id)
        }
        .overlay(alignment: .bottomTrailing) {
            if let mobileEncoder {
                MobilePreviewEncoderHost(webView: mobileEncoder.webView)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onDisappear {
            if viewModel.voiceAgentStarted { viewModel.stopVoiceAgent() }
            viewModel.persistPreviewSessionOnExit()
        }
        .alert("Voice agent", isPresented: Binding(
            get: { viewModel.voiceError != nil },
            set: { if !$0 { viewModel.voiceError = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.voiceError = nil }
        } message: {
            Text(viewModel.voiceError ?? "")
        }
        .alert("Could not end session", isPresented: Binding(
            get: { viewModel.endSessionError != nil },
            set: { if !$0 { viewModel.endSessionError = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.endSessionError = nil }
        } message: {
            Text(viewModel.endSessionError ?? "")
        }
        .overlay {
            if viewModel.isEndingSession {
                endingSessionOverlay
            }
        }
    }

    @MainActor
    private func switchToRequestedMobileProject() async {
        guard let request = appState.mobilePreview.request,
              request.projectId != projectId else { return }
        guard !viewModel.isLoading, !viewModel.isEndingSession,
              let databaseURL = viewModel.workspaceDatabaseURL else {
            await appState.mobilePreview.end(id: request.id, detail: "The Mac workspace is busy. Try again shortly.")
            return
        }
        guard !viewModel.voiceAgentStarted, !viewModel.isVoiceConnecting,
              !viewModel.codingRuns.contains(where: { $0.status == "working" }) else {
            await appState.mobilePreview.end(id: request.id, detail: "Finish the active agent session on the Mac before switching projects.")
            return
        }
        guard await viewModel.prepareEndSession() else {
            await appState.mobilePreview.end(id: request.id, detail: "The Mac could not close the current project.")
            return
        }
        if appState.mobilePreview.request?.id == request.id {
            appState.mobilePreview.openProject(request.projectId, databaseURL: databaseURL, appState: appState)
        } else if let spaceId = viewModel.endSessionSpaceId() {
            appState.navigate(to: .projects(spaceId: spaceId))
        } else {
            appState.navigate(to: .starter)
        }
    }

    @MainActor
    private func streamPreviewToMobile() async {
        guard let request = appState.mobilePreview.request, request.projectId == projectId,
              let offer = request.offer else { return }
        let encoder = MobilePreviewEncoder()
        mobileEncoder = encoder
        defer {
            encoder.stop()
            if mobileEncoder === encoder { mobileEncoder = nil }
        }

        do {
            let answer = try await encoder.answer(offer: offer, ice: request.ice)
            try Task.checkCancellation()
            try await appState.mobilePreview.answer(id: request.id, sdp: answer)
            var waitingForPage = false
            var hasFrame = false
            while !Task.isCancelled {
                var captured = false
                if let tab = viewModel.activeTab, tab.url != nil,
                   let webView = viewModel.webHost.existingWebView(for: tab.id),
                   webView.window != nil, webView.bounds.width > 1, webView.bounds.height > 1 {
                    let config = WKSnapshotConfiguration()
                    config.snapshotWidth = 640
                    config.afterScreenUpdates = false
                    if let snapshot = try? await webView.takeSnapshot(configuration: config),
                       viewModel.activeTabId == tab.id {
                        try Task.checkCancellation()
                        try await encoder.draw(snapshot: snapshot)
                        if !hasFrame {
                            try await appState.mobilePreview.frameAvailable(id: request.id)
                        }
                        hasFrame = true
                        captured = true
                        waitingForPage = false
                    }
                }
                if !captured, !waitingForPage {
                    waitingForPage = true
                    hasFrame = false
                    try await appState.mobilePreview.status(id: request.id, detail: "Open a page in the Mac preview to start the video.")
                }
                try await Task.sleep(for: .milliseconds(125))
            }
        } catch {
            if !Task.isCancelled {
                await appState.mobilePreview.videoError(id: request.id)
            }
        }
    }

    private var workspaceContent: some View {
        VStack(spacing: 0) {
            ProjectWorkspaceBrowserChrome(viewModel: viewModel, isSidebarExpanded: $isTabSidebarExpanded)
                .zIndex(1)

            HStack(spacing: 0) {
                ProjectWorkspaceTabSidebar(viewModel: viewModel, isExpanded: isTabSidebarExpanded)
                    .frame(width: isTabSidebarExpanded ? 232 : 56)
                VStack(spacing: 0) {
                    workspacePreview

                    if viewModel.isCodingChatVisible {
                        WorkspaceCodingChatBar(viewModel: viewModel)
                    }

                    if viewModel.isTranscriptOpen {
                        VoiceTranscriptBar(turns: viewModel.voiceTranscript) {
                            viewModel.isTranscriptOpen = false
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isTabSidebarExpanded)
            ProjectWorkspaceBottomBar(viewModel: viewModel) {
                endSession()
            }
        }
        .allowsHitTesting(!isFileEditorPresented)
        .accessibilityHidden(isFileEditorPresented)
        .overlayPreferenceValue(WorkspacePreviewBoundsKey.self) { anchor in
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    if isFileEditorPresented {
                        WorkspaceFileEditorBackdrop()
                            .overlay { Color.black.opacity(0.25) }
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }

                    if let anchor, viewModel.isFilesOpen, let project = viewModel.project {
                        WorkspaceFileExplorerPanel(
                            model: viewModel.fileExplorer,
                            project: project,
                            isHiddenForCapture: hidesFilePanelForCapture,
                            compactBounds: proxy[anchor],
                            workspaceSize: proxy.size,
                            onClose: { viewModel.isFilesOpen = false },
                            onAddContext: { viewModel.addAgentContext($0) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(reduceMotion || hidesFilePanelForCapture ? nil : .easeInOut(duration: 0.24), value: isFileEditorPresented)
            }
        }
        .background {
            if isFileEditorPresented {
                HiddenWindowTrafficLights()
            }
            WorkspaceModalSoundBridge(viewModel: viewModel, isFileEditorExpanded: isFileEditorExpanded)
        }
        .overlay {
            if viewModel.projectActionLogsActionId != nil {
                WorkspaceProjectActionLogsModal(viewModel: viewModel)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.projectActionLogsActionId)
        .overlay {
            if viewModel.isSettingsPresented {
                WorkspaceSettingsOverlay {
                    viewModel.isSettingsPresented = false
                }
            }
        }
        .onChange(of: viewModel.isSettingsPresented) { _, isPresented in
            if !isPresented {
                viewModel.reloadPreviewWelcomeBackground()
                viewModel.projectMemory.resumeLearning()
            }
        }
        .overlay {
            if viewModel.isProjectMemoryOpen {
                WorkspaceProjectMemoryModal(viewModel: viewModel)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.isProjectMemoryOpen)
        .overlay {
            if viewModel.isGitOpen, let project = viewModel.project {
                WorkspaceGitManagementModal(
                    project: project,
                    databaseURL: viewModel.workspaceDatabaseURL,
                    onClose: {
                        viewModel.isGitOpen = false
                        Task { await viewModel.refreshGitBadge() }
                    },
                    onProjectBadge: { branch, count in
                        viewModel.applyGitBadge(branch: branch, changeCount: count)
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.isGitOpen)
        .overlay {
            if viewModel.isTerminalOpen, let project = viewModel.project {
                WorkspaceProjectTerminalModal(project: project) {
                    viewModel.isTerminalOpen = false
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.isTerminalOpen)
        .overlay {
            if viewModel.isNetworkPresented {
                WorkspaceNetworkModal(
                    tabId: viewModel.activeTabId,
                    tabLabel: viewModel.activeTab?.label ?? "Preview tab",
                    projectName: viewModel.displayProjectName,
                    entries: viewModel.networkEntries,
                    onClose: { viewModel.isNetworkPresented = false },
                    onClear: { viewModel.clearNetworkLog() },
                    onFetchResponseBody: { requestId in
                        await viewModel.fetchNetworkResponseBody(requestId)
                    },
                    onSendToCodingAgent: { prompt in
                        await viewModel.sendNetworkRequestToCodingAgent(prompt)
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.isNetworkPresented)
        .overlay {
            if viewModel.isPlanOpen {
                WorkspaceProjectPlanOverlay(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.isPlanOpen)
        .overlay {
            if viewModel.isFilesOpen, viewModel.fileExplorer.presentsModal {
                WorkspaceFileExplorerModals(model: viewModel.fileExplorer)
            }
        }
        .overlay {
            if let captureID = viewModel.captureEditorItemId,
               viewModel.agentContextItems.contains(where: { $0.id == captureID && $0.kind == "image" }) {
                WorkspaceCaptureEditor(itemID: captureID, viewModel: viewModel) {
                    viewModel.captureEditorItemId = nil
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.captureEditorItemId)
        .overlay {
            if viewModel.isCheckpointReviewOpen {
                GeometryReader { proxy in
                    CodingChangesOverlay(viewModel: viewModel, bounds: proxy.size)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.isCheckpointReviewOpen)
        .overlay {
            if viewModel.isLastCommandOpen {
                CodingLastCommandOverlay(viewModel: viewModel)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.isLastCommandOpen)
        .overlay {
            if let prompt = viewModel.previewDownloadPrompt {
                WorkspacePreviewDownloadOverlay(
                    prompt: prompt,
                    downloadFolderPaths: viewModel.project?.downloadFolderPaths ?? [],
                    onSaveToFolder: { path, filename in
                        viewModel.savePreviewDownload(toProjectFolder: path, filename: filename)
                    },
                    onChooseOtherLocation: { filename in
                        viewModel.savePreviewDownloadToOtherLocation(filename: filename)
                    },
                    onSendToCodingAgent: { filename in
                        viewModel.sendPreviewDownloadToCodingAgent(filename: filename)
                    },
                    onCancel: {
                        viewModel.cancelPreviewDownloadPrompt()
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.previewDownloadPrompt?.id)
    }

    private var hidesFilePanelForCapture: Bool {
        viewModel.isCaptureMode || viewModel.hidesFloatingPanelsForVisualCapture
    }

    private var isFileEditorExpanded: Bool {
        viewModel.isFilesOpen && viewModel.fileExplorer.openFile != nil
    }

    private var isFileEditorPresented: Bool {
        isFileEditorExpanded && !hidesFilePanelForCapture
    }

    private var hidesCodingPanelForCapture: Bool {
        viewModel.isCaptureMode || (viewModel.hidesFloatingPanelsForVisualCapture && viewModel.visualHandoff?.phase != .attaching)
    }

    private var workspacePreview: some View {
        ProjectWorkspacePreviewArea(viewModel: viewModel)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: WorkspacePreviewSizeKey.self, value: proxy.size)
            }
        }
        .onPreferenceChange(WorkspacePreviewSizeKey.self) { size in
            if size.width > 1, size.height > 1 {
                previewSize = size
            }
        }
        .anchorPreference(key: WorkspacePreviewBoundsKey.self, value: .bounds) { $0 }
        .overlay {
            GeometryReader { proxy in
                ZStack {
                    if viewModel.isProgressPanelVisible {
                        WorkspaceCodingAgentPanel(viewModel: viewModel, bounds: proxy.size)
                            .opacity(hidesCodingPanelForCapture ? 0 : 1)
                            .allowsHitTesting(!hidesCodingPanelForCapture)
                            .accessibilityHidden(hidesCodingPanelForCapture)
                            .animation(nil, value: hidesCodingPanelForCapture)
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if viewModel.isSkillsOpen {
                WorkspaceCodingSkillsPanel(
                    viewModel: viewModel,
                    bounds: previewSize,
                    offsetLeft: viewModel.isFilesOpen ? 304 : 0,
                    isHiddenForCapture: viewModel.isCaptureMode || viewModel.hidesFloatingPanelsForVisualCapture
                )
            }
        }
        .overlay(alignment: .topLeading) {
            if viewModel.isNotesMenuOpen {
                WorkspaceProjectNotesPanel(
                    viewModel: viewModel,
                    previewSize: previewSize,
                    isHiddenForCapture: viewModel.isCaptureMode || viewModel.hidesFloatingPanelsForVisualCapture
                )
            }
        }
        .overlayPreferenceValue(WorkspaceVisualHandoffAnchors.self) { anchors in
            GeometryReader { proxy in
                if let handoff = viewModel.visualHandoff,
                   handoff.sourceTabID == nil || handoff.sourceTabID == viewModel.activeTabId {
                    WorkspaceVisualHandoffOverlay(
                        state: handoff,
                        targetFrame: anchors.panel.map { proxy[$0] } ?? .zero,
                        previewFrame: anchors.preview.map { proxy[$0] } ?? CGRect(origin: .zero, size: proxy.size)
                    )
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var loadingState: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Loading project...")
                .font(.system(size: 14))
                .foregroundStyle(Color.white.opacity(0.72))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var endingSessionOverlay: some View {
        ZStack {
            Color.black.opacity(0.45)
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.white)
                Text(viewModel.endingSessionMessage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.82))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var errorState: some View {
        VStack(spacing: 12) {
            Text(viewModel.error ?? "Project not found.")
                .font(.system(size: 14))
                .foregroundStyle(Color.white.opacity(0.72))
            Button("Back to projects") {
                endSession()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .workspaceButtonFeedback()
            .tint(StarterTheme.violet)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @MainActor
    private func syncDatabaseAndRefresh() async {
        switch appState.databaseStatus {
        case .bootstrapping:
            viewModel.isLoading = true
        case .failed(let message):
            viewModel.error = message
            viewModel.isLoading = false
            viewModel.setDatabaseURL(nil)
        case .ready(let path):
            viewModel.setDatabaseURL(URL(fileURLWithPath: path))
            await viewModel.refresh()
            appState.notifyProjectsDidChange()
        }
    }

    @MainActor
    private func endSession() {
        guard !viewModel.isEndingSession else { return }
        viewModel.isEndingSession = true
        Task {
            guard await viewModel.prepareEndSession() else { return }
            if let spaceId = viewModel.endSessionSpaceId() {
                appState.navigate(to: .projects(spaceId: spaceId))
            } else {
                appState.navigate(to: .starter)
            }
        }
    }
}

private struct WorkspacePreviewBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct WorkspaceFileEditorBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Watches modal flags on a stable ancestor so open/close sounds fire reliably (SwiftUI overlay `onAppear` often does not).
private struct WorkspaceModalSoundBridge: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    let isFileEditorExpanded: Bool

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .uiModalSounds(isPresented: viewModel.isSettingsPresented)
            .uiModalSounds(isPresented: viewModel.isProjectMemoryOpen)
            .uiModalSounds(isPresented: viewModel.isGitOpen)
            .uiModalSounds(isPresented: viewModel.isTerminalOpen)
            .uiModalSounds(isPresented: viewModel.isNetworkPresented)
            .uiModalSounds(isPresented: viewModel.isPlanOpen)
            .uiModalSounds(isPresented: viewModel.isCheckpointReviewOpen)
            .uiModalSounds(isPresented: viewModel.isLastCommandOpen)
            .uiModalSounds(isPresented: isFileEditorExpanded)
            .uiModalSounds(isPresented: viewModel.fileExplorer.presentsModal)
            .onChange(of: viewModel.projectActionLogsActionId) { was, now in
                UiSounds.handleModalPresentation(wasOpen: was != nil, isOpen: now != nil)
            }
            .onChange(of: viewModel.captureEditorItemId) { was, now in
                UiSounds.handleModalPresentation(wasOpen: was != nil, isOpen: now != nil)
            }
    }
}

private struct VoiceTranscriptBar: View {
    var turns: [VoiceTranscriptTurn]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Transcript")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help("Close transcript")
            }
            if turns.isEmpty {
                Text("The voice transcript will show up here.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.45))
            } else {
                ForEach(turns.suffix(6)) { turn in
                    Text("\(turn.role == "user" ? "You" : "Agent"): \(turn.text)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .lineLimit(2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 12 / 255, green: 12 / 255, blue: 12 / 255))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }
}

private struct WorkspaceSettingsOverlay: View {
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            SettingsPageView(showsAppSidebar: false, onClose: onClose)
                .frame(minWidth: 860, maxWidth: 1080, minHeight: 560, maxHeight: 760)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                }
        }
    }
}


private struct MobilePreviewEncoderHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
