import AppKit
import SwiftUI

struct WorkspaceCodingChatBar: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            WorkspaceAgentOrb(viewModel: viewModel)
                .frame(width: 28, height: 28)

            HStack(spacing: 8) {
                if !viewModel.agentContextItems.isEmpty {
                    HStack(spacing: 6) {
                        captureThumbnails
                        HStack(spacing: 3) {
                            Image(systemName: "paperclip")
                                .font(.system(size: 11, weight: .bold))
                            Text("\(viewModel.agentContextItems.count)")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(StarterTheme.purpleSoft)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(StarterTheme.violet.opacity(0.18), in: Capsule())
                    }
                }

                TextField("Send a coding task anytime...", text: $draft, axis: .vertical)
                    .onChange(of: draft) { _, value in
                        viewModel.codingChatDraft = value
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1...4)
                    .focused($isFocused)
                    .onSubmit {
                        send()
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isFocused ? StarterTheme.purpleSoft.opacity(0.45) : Color.white.opacity(0.12),
                        lineWidth: 1
                    )
            }

            if viewModel.selectedCodingRun?.status == "working" && viewModel.codingRuntime != .bridge {
                Button("Steer") {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        if await viewModel.steerCodingRun(text) { draft = ""; viewModel.codingChatDraft = "" }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .foregroundStyle(StarterTheme.purpleSoft)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSendingCodingPrompt || !viewModel.agentContextItems.isEmpty)
                .help("Apply a text instruction to the selected running task. Attachments can be sent with a new task.")
            }

            Button(action: send) {
                HStack(spacing: 6) {
                    if viewModel.isSendingCodingPrompt || viewModel.codingBridgeSetup != nil {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text("Send")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    LinearGradient(
                        colors: [StarterTheme.violet, StarterTheme.indigo],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: Capsule()
                )
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSendingCodingPrompt)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 8 / 255, green: 8 / 255, blue: 8 / 255).opacity(0.96))
        .onDisappear {
            viewModel.codingChatDraft = ""
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var captureThumbnails: some View {
        let captures = Array(viewModel.agentContextItems.filter { $0.kind == "image" }.prefix(4))
        if !captures.isEmpty {
            HStack(spacing: 4) {
                ForEach(captures) { item in
                    Button {
                        viewModel.captureEditorItemId = item.id
                    } label: {
                        captureThumbnail(item)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help("View, draw, or add text")
                }
            }
        }
    }

    @ViewBuilder
    private func captureThumbnail(_ item: WorkspaceAgentContextItem) -> some View {
        if let data = item.thumbnailJPEG, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 42, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                }
        }
    }

    private func send() {
        let task = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }
        draft = ""
        viewModel.codingChatDraft = ""
        Task {
            _ = await viewModel.sendCodingPrompt(task)
        }
    }
}

struct WorkspaceCodingAgentPanel: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    var bounds: CGSize
    private let compactButtonStyle = WorkspaceButtonStyle(minimumSize: 28, cornerRadius: 4)
    @State private var pasteDraft = ""
    @State private var isPasting = false
    @State private var origin = CGPoint(x: 14, y: 12)
    @State private var dragOrigin: CGPoint?
    @State private var panelSize = CGSize(width: 320, height: 280)
    @State private var isDragging = false
    @State private var didPlace = false
    @State private var stepStatuses: [String: String] = [:]
    @State private var hasObservedSteps = false
    @State private var suppressRunChangeSound = false
    @FocusState private var isPanelFocused: Bool

    private var panelWidth: CGFloat {
        min(320, max(220, bounds.width - 28))
    }

    private var selectedRun: CodingAgentRunState? {
        viewModel.selectedCodingRun
    }

    private var isWorking: Bool {
        selectedRun?.status == "working"
    }

    private var title: String {
        if viewModel.codingBridgeSetup != nil {
            return "Setting up…"
        }
        let working = viewModel.codingTaskCount
        if working > 1 {
            return "Coding · \(working) tasks"
        }
        if working > 0 || isWorking {
            if let task = selectedRun?.task {
                return Self.runTitle(displayTask(task))
            }
            return "Coding..."
        }
        return "Coding Agent"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            content
        }
        .frame(width: panelWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.94))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
        .overlay {
            if viewModel.visualHandoff?.phase == .attaching {
                CodingAgentReceiveGlow()
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: CodingPanelSizeKey.self, value: proxy.size)
            }
        }
        .onPreferenceChange(CodingPanelSizeKey.self) { size in
            guard size.width > 1, size.height > 1 else { return }
            panelSize = size
            if !isDragging {
                origin = clamped(origin)
            }
        }
        .focusable()
        .focused($isPanelFocused)
        .focusEffectDisabled()
        .onPasteCommand(of: [.plainText]) { providers in
            guard let provider = providers.first else { return }
            _ = provider.loadObject(ofClass: String.self) { object, _ in
                guard let text = object else { return }
                Task { @MainActor in
                    viewModel.addAgentContextText(text)
                }
            }
        }
        .offset(x: origin.x, y: origin.y)
        .onAppear {
            if !didPlace {
                didPlace = true
                origin = clamped(defaultOrigin)
            }
            Task { await viewModel.refreshCheckpoints() }
        }
        .onChange(of: bounds) { _, _ in
            if !isDragging {
                origin = clamped(origin)
            }
        }
        .onChange(of: stepTrackingToken) { _, _ in
            handleStepSoundChanges()
        }
    }

    private var stepTrackingToken: String {
        let runId = viewModel.selectedCodingRunId ?? ""
        let signature = (selectedRun?.items ?? []).map { "\($0.id):\($0.status)" }.joined(separator: "|")
        return "\(runId)|\(signature)"
    }

    private func handleStepSoundChanges() {
        let items = selectedRun?.items ?? []
        if suppressRunChangeSound {
            suppressRunChangeSound = false
            hasObservedSteps = true
            stepStatuses = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.status) })
            return
        }

        if !hasObservedSteps {
            hasObservedSteps = true
            stepStatuses = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.status) })
            return
        }

        var started = false
        var completed = false
        for item in items {
            let before = stepStatuses[item.id]
            if before == item.status { continue }
            if item.status == "in_progress" {
                started = true
            }
            if item.status == "completed", before == "in_progress" {
                completed = true
            }
            stepStatuses[item.id] = item.status
        }

        if started {
            UiSounds.play(.codingAgentProgressStarted)
        }
        if completed {
            UiSounds.play(.codingAgentProgressDone)
        }
    }

    private var defaultOrigin: CGPoint {
        CGPoint(x: max(0, bounds.width - panelWidth - 14), y: 12)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        let width = bounds.width > 1 ? bounds.width : panelWidth + 28
        let height = bounds.height > 1 ? bounds.height : panelSize.height + 24
        let maxX = max(0, width - panelSize.width)
        let maxY = max(0, height - panelSize.height)
        return CGPoint(
            x: min(max(0, point.x), maxX),
            y: min(max(0, point.y), maxY)
        )
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if dragOrigin == nil {
                    dragOrigin = origin
                    isDragging = true
                }
                let base = dragOrigin ?? origin
                origin = clamped(
                    CGPoint(x: base.x + value.translation.width, y: base.y + value.translation.height)
                )
            }
            .onEnded { _ in
                dragOrigin = nil
                isDragging = false
                NSCursor.openHand.set()
            }
    }

    private var hasLastCommand: Bool {
        let command = selectedRun?.lastCommand ?? selectedRun?.task ?? ""
        return !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedRun != nil
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .topTrailing) {
                ribbonButton(
                    systemImage: "clock.arrow.circlepath",
                    help: "Review coding agent file changes",
                    foreground: Color(red: 167 / 255, green: 243 / 255, blue: 208 / 255),
                    background: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255).opacity(0.16)
                ) {
                    viewModel.isCheckpointReviewOpen = true
                }
                if viewModel.pendingCheckpointCount > 0 {
                    Text(viewModel.pendingCheckpointCount > 99 ? "99+" : "\(viewModel.pendingCheckpointCount)")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(red: 4 / 255, green: 47 / 255, blue: 46 / 255))
                        .padding(.horizontal, 3)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255), in: Capsule())
                        .offset(x: 5, y: -5)
                        .allowsHitTesting(false)
                }
            }
            if hasLastCommand {
                ribbonButton(
                    systemImage: "doc.text",
                    help: "View last coding task",
                    foreground: Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255),
                    background: Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.18)
                ) {
                    viewModel.isLastCommandOpen = true
                }
            }
            ribbonButton(
                systemImage: "arrow.clockwise",
                help: "Start a fresh coding agent conversation",
                foreground: Color(red: 191 / 255, green: 219 / 255, blue: 254 / 255),
                background: Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(0.16),
                disabled: viewModel.codingTaskCount > 0 || viewModel.isResettingCodingAgent
            ) {
                Task { await viewModel.resetCodingAgent() }
            }
            if isWorking {
                ribbonButton(
                    systemImage: "stop.fill",
                    help: "Stop this task",
                    foreground: Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255),
                    background: Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.15),
                    disabled: viewModel.isStoppingCoding
                ) {
                    Task { await viewModel.stopSelectedCodingRun() }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color.white.opacity(0.04))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .onHover { hovering in
            if isDragging {
                NSCursor.closedHand.set()
            } else if hovering {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .accessibilityLabel("Drag coding agent panel")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let setup = viewModel.codingBridgeSetup {
                bridgeSetupBar(setup)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            contextBar
            if viewModel.visualHandoff?.phase == .attaching {
                visualReceiveBar
            }
            if let error = viewModel.codingAgentError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(StarterTheme.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }
            ForEach(viewModel.codingInteractions, id: \.key) { request in
                CodingAgentInteractionCard(request: request, retrySummary: {
                    viewModel.retryCodingApprovalSummary(request)
                }) { approved, answers in
                    await viewModel.respondToCodingInteraction(request, approved: approved, answers: answers)
                }
                .id(request.summaryRevision)
                .padding(10)
            }
            steps
            pendingSection
            if viewModel.codingTaskCount > 0 || !viewModel.codingRuns.isEmpty {
                taskSwitcher
            }
        }
    }

    private var visualReceiveBar: some View {
        let count = viewModel.visualHandoff?.total ?? 1
        return HStack(spacing: 6) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(VisualMotion.cyan)
                .shadow(color: VisualMotion.cyan.opacity(0.55), radius: 3)
            Text("Receiving \(count) preview\(count == 1 ? "" : "s")")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 207 / 255, green: 250 / 255, blue: 254 / 255))
                .lineLimit(1)
            Spacer(minLength: 4)
            CodingAgentReceiveDots()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 14 / 255, green: 116 / 255, blue: 144 / 255).opacity(0.2),
                    Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.14),
                ],
                startPoint: .leading,
                endPoint: .trailing
            ),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(VisualMotion.cyan.opacity(0.22), lineWidth: 1)
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Receiving \(count) preview\(count == 1 ? "" : "s")")
        .anchorPreference(key: WorkspaceVisualHandoffAnchors.self, value: .bounds) { .init(panel: $0) }
    }

    private func bridgeSetupBar(_ setup: CodingBridgeSetupState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(setup.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            if let total = setup.total, total > 0, let percent = setup.percent {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [StarterTheme.violet, StarterTheme.indigo],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: proxy.size.width * CGFloat(percent) / 100)
                    }
                }
                .frame(height: 6)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private var contextBar: some View {
        let usage: CodingAgentContextUsage = {
            if let selected = viewModel.selectedCodingRun, selected.contextUsage.hasData {
                return selected.contextUsage
            }
            return viewModel.contextUsage
        }()
        let percent = usage.hasData ? usage.percent : 0
        let fill: [Color] = percent >= 85
            ? [Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255), Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255)]
            : (percent >= 65
                ? [Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255), Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255)]
                : [Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255), Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255)])
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Context")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.62))
                Spacer()
                Text(usage.hasData
                    ? "\(Self.formatTokenCount(usage.inputTokens)) / \(Self.formatTokenCount(usage.contextWindow))"
                    : "—")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .monospacedDigit()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(LinearGradient(colors: fill, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, proxy.size.width * CGFloat(percent) / 100))
                }
            }
            .frame(height: 5)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 7)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Estimated context usage")
    }

    @ViewBuilder
    private var steps: some View {
        let items = selectedRun?.items ?? []
        if viewModel.codingBridgeSetup != nil {
            EmptyView()
        } else if items.isEmpty {
            Text(emptyMessage)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("RECENT STEPS")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.4)
                        .foregroundStyle(Color.white.opacity(0.42))
                    Spacer()
                    Text("\(items.count)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.06), in: Capsule())
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                CodingHugScroll(
                    maxHeight: min(220, max(80, bounds.height * 0.4)),
                    scrollTargetID: activeProgressStepID(in: items),
                    scrollToken: stepTrackingToken,
                    shouldAutoScroll: true,
                    onAutoScroll: { UiSounds.play(.codingAgentAutoScroll) }
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { item in
                            stepCard(item)
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    /// Step to keep visible while a run is working (matches voice-agent “current step” logic).
    private func activeProgressStepID(in items: [CodingAgentStep]) -> String? {
        if let active = items.last(where: { $0.status == "in_progress" }) {
            return active.id
        }
        if let done = items.last(where: { $0.id == "done" }) {
            return done.id
        }
        if let running = items.last(where: { $0.status != "completed" && $0.status != "error" }) {
            return running.id
        }
        return items.last?.id
    }

    private static func isRunStopped(_ run: CodingAgentRunState) -> Bool {
        run.summaryStatus == "stopped"
            || run.items.contains { isStoppedStep($0) }
    }

    private static func isStoppedStep(_ item: CodingAgentStep) -> Bool {
        item.id == "done" && item.label == "Stopped"
    }

    private func stepCard(_ item: CodingAgentStep) -> some View {
        let inProgress = item.status != "completed" && item.status != "error"
        let isError = item.status == "error"
        let isStopped = Self.isStoppedStep(item)
        return HStack(alignment: .top, spacing: 8) {
            stepIndicator(status: item.status, stopped: isStopped)
                .padding(.top, 1)
            Text(item.label)
                .font(.system(size: 11))
                .foregroundStyle(
                    isError
                        ? Color(red: 254 / 255, green: 202 / 255, blue: 202 / 255)
                        : (isStopped
                            ? Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)
                            : (inProgress ? Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255) : Color.white.opacity(0.88)))
                )
                .lineLimit(isError ? 4 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            inProgress
                ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.08)
                : (isStopped ? Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.12) : Color.white.opacity(0.03)),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isError || isStopped
                        ? Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255).opacity(0.35)
                        : (inProgress ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.22) : Color.white.opacity(0.05)),
                    lineWidth: 1
                )
        }
    }

    private var emptyMessage: String {
        if isWorking {
            return "Waiting for the first coding update..."
        }
        if !viewModel.agentContextItems.isEmpty {
            return "Add files, paste notes, or select skills for the next coding task."
        }
        return "Ask the AI to build or change something in your project."
    }

    private var pendingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Queued for next task")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.72))
                Spacer()
                if queuedCount > 0 {
                    Text("\(queuedCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(red: 167 / 255, green: 243 / 255, blue: 208 / 255))
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255).opacity(0.18), in: Capsule())
                }
            }

            HStack(spacing: 6) {
                queueButton("Add files", systemImage: "folder") {
                    viewModel.pickAgentContextFiles()
                }
                queueButton("Paste text", systemImage: "doc.text") {
                    let pasted = NSPasteboard.general.string(forType: .string)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if pasted.isEmpty {
                        isPasting = true
                        isPanelFocused = true
                    } else {
                        viewModel.addAgentContextText(pasted)
                    }
                }
                queueButton(
                    "Skills",
                    systemImage: "sparkles",
                    isActive: !viewModel.selectedProjectSkills.isEmpty,
                    badge: viewModel.selectedProjectSkills.count
                ) {
                    viewModel.isSkillsOpen = true
                    viewModel.reloadProjectSkills()
                }
            }

            if isPasting {
                HStack(spacing: 6) {
                    TextField("Paste a note for the next task", text: $pasteDraft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .lineLimit(2...4)
                    Button {
                        viewModel.addAgentContextText(pasteDraft)
                        pasteDraft = ""
                        isPasting = false
                    } label: {
                        Text("Add")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(StarterTheme.violet.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(compactButtonStyle)
                    .disabled(pasteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !viewModel.selectedProjectSkills.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 88), spacing: 4, alignment: .leading)],
                    alignment: .leading,
                    spacing: 4
                ) {
                    ForEach(viewModel.selectedProjectSkills) { skill in
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 8, weight: .semibold))
                            Text(skill.name)
                                .font(.system(size: 9, weight: .semibold))
                                .lineLimit(1)
                            Button {
                                viewModel.deselectProjectSkill(skill.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 7, weight: .bold))
                                    .frame(width: 12, height: 12)
                            }
                            .buttonStyle(compactButtonStyle)
                            .help("Remove \(skill.name) from next task")
                        }
                        .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                        .padding(.leading, 6)
                        .padding(.trailing, 3)
                        .padding(.vertical, 2)
                        .background(
                            Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.16),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.28), lineWidth: 1)
                        }
                    }
                }
            }

            if viewModel.agentContextItems.isEmpty && viewModel.selectedProjectSkills.isEmpty {
                Text("Files, notes, and selected skills attach on the next coding task. Click the panel, then Ctrl+V to paste text.")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            } else if !viewModel.agentContextItems.isEmpty {
                ForEach(viewModel.agentContextItems) { item in
                    HStack(spacing: 6) {
                        if item.kind == "image" {
                            Button {
                                viewModel.captureEditorItemId = item.id
                            } label: {
                                contextItemLabel(item)
                            }
                            .buttonStyle(compactButtonStyle)
                            .help("View, draw, or add text")
                        } else {
                            contextItemLabel(item)
                        }
                        Spacer(minLength: 0)
                        Button {
                            viewModel.removeAgentContext(item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.45))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(compactButtonStyle)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.08))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var taskSwitcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(viewModel.codingRuns.enumerated()), id: \.element.id) { index, run in
                    let selected = run.runId == viewModel.selectedCodingRunId
                    let working = run.status == "working"
                    let stopped = Self.isRunStopped(run)
                    HStack(spacing: 2) {
                        Button {
                            viewModel.selectCodingRun(run.runId)
                        } label: {
                            HStack(spacing: 5) {
                                if working {
                                    ProgressView().controlSize(.mini)
                                } else if stopped {
                                    Image(systemName: "stop.fill")
                                        .font(.system(size: 7, weight: .bold))
                                        .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                                        .frame(width: 14, height: 14)
                                        .background(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.22), in: Circle())
                                } else {
                                    Text("\(index + 1)")
                                        .font(.system(size: 8, weight: .bold))
                                        .frame(width: 14, height: 14)
                                        .background(Color.white.opacity(0.1), in: Circle())
                                }
                                Text(Self.runTitle(run.task))
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(compactButtonStyle)
                        Button {
                            viewModel.dismissCodingRun(run.runId)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.45))
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(compactButtonStyle)
                        .help(working ? "Stop and remove this task" : "Remove this task")
                    }
                    .foregroundStyle(selected ? Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) : Color.white.opacity(0.72))
                    .padding(.leading, 4)
                    .padding(.trailing, 3)
                    .padding(.vertical, 3)
                    .background(
                        selected ? Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255).opacity(0.22) : Color.white.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(
                            working
                                ? Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255).opacity(selected ? 0.55 : 0.35)
                                : (stopped
                                    ? Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255).opacity(selected ? 0.62 : 0.42)
                                    : (selected ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.45) : Color.white.opacity(0.08))),
                            lineWidth: 1
                        )
                    }
                }
            }
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.22))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func ribbonButton(
        systemImage: String,
        help: String,
        foreground: Color,
        background: Color,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(foreground.opacity(disabled ? 0.45 : 1))
                .frame(width: 22, height: 22)
                .background(background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(compactButtonStyle)
        .disabled(disabled)
        .help(help)
    }

    private var queuedCount: Int {
        viewModel.agentContextItems.count + viewModel.selectedProjectSkills.count
    }

    private func queueButton(
        _ title: String,
        systemImage: String,
        isActive: Bool = false,
        badge: Int = 0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255))
                        .padding(.horizontal, 3)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.3), in: Capsule())
                }
            }
            .foregroundStyle(isActive ? Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) : Color.white.opacity(0.88))
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(
                isActive ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.22) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isActive ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.45) : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(compactButtonStyle)
    }

    @ViewBuilder
    private func stepIndicator(status: String, stopped: Bool = false) -> some View {
        if stopped {
            Image(systemName: "stop.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255))
        } else {
            switch status {
            case "completed":
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255))
            case "error":
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255))
            default:
                ProgressView().controlSize(.mini)
                    .tint(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255))
            }
        }
    }

    private func contextItemLabel(_ item: WorkspaceAgentContextItem) -> some View {
        HStack(spacing: 6) {
            contextIconView(item)
            Text(item.name)
                .font(.system(size: 10))
                .lineLimit(1)
                .foregroundStyle(Color.white.opacity(0.86))
        }
    }

    @ViewBuilder
    private func contextIconView(_ item: WorkspaceAgentContextItem) -> some View {
        if let data = item.thumbnailJPEG, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 36, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            Image(systemName: contextIcon(item))
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.55))
        }
    }

    private func contextIcon(_ item: WorkspaceAgentContextItem) -> String {
        if item.kind == "image" { return "crop" }
        if item.text != nil { return "doc.text" }
        if item.isDirectory { return "folder" }
        let ext = (item.path as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp"].contains(ext) {
            return "crop"
        }
        return "doc"
    }

    private func displayTask(_ task: String) -> String {
        let marker = "[WeBuildfy workspace roots]"
        guard let markerRange = task.range(of: marker) else { return task }
        let tail = task[markerRange.lowerBound...]
        guard let split = tail.range(of: "\n\n") else { return task }
        let trimmed = task[split.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? task : trimmed
    }

    private static func formatTokenCount(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000)
        }
        if value >= 1_000 {
            return "\(Int((Double(value) / 1_000).rounded()))k"
        }
        return String(value)
    }

    private static func runTitle(_ task: String) -> String {
        let cleaned = task.split(separator: "\n", maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let display = (cleaned?.isEmpty == false ? cleaned! : "Coding task")
        if display.count <= 22 { return display }
        return String(display.prefix(21)) + "…"
    }
}

private struct CodingContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CodingHugScroll<Content: View>: View {
    var maxHeight: CGFloat
    var scrollTargetID: String?
    var scrollToken: String = ""
    var shouldAutoScroll = false
    var onAutoScroll: (() -> Void)?
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0
    @State private var lastScrolledTargetID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
                    .background {
                        GeometryReader { reader in
                            Color.clear.preference(key: CodingContentHeightKey.self, value: reader.size.height)
                        }
                    }
            }
            .onAppear {
                scrollToActiveTarget(using: proxy, playFeedback: false)
            }
            .onChange(of: scrollTargetID) { _, _ in
                scrollToActiveTarget(using: proxy, playFeedback: true)
            }
            .onChange(of: scrollToken) { _, _ in
                scrollToActiveTarget(using: proxy, playFeedback: false)
            }
            .onChange(of: contentHeight) { _, _ in
                scrollToActiveTarget(using: proxy, playFeedback: false)
            }
        }
        .frame(height: contentHeight > 0 ? min(maxHeight, contentHeight) : nil)
        .onPreferenceChange(CodingContentHeightKey.self) { height in
            if abs(height - contentHeight) > 0.5 {
                contentHeight = height
            }
        }
    }

    private func scrollToActiveTarget(using proxy: ScrollViewProxy, playFeedback: Bool) {
        guard shouldAutoScroll, let id = scrollTargetID, !id.isEmpty else { return }

        let targetChanged = id != lastScrolledTargetID
        if playFeedback, targetChanged {
            onAutoScroll?()
        }
        lastScrolledTargetID = id

        let scroll = {
            proxy.scrollTo(id, anchor: .center)
        }
        if reduceMotion {
            scroll()
        } else {
            withAnimation(.smooth(duration: 0.42)) {
                scroll()
            }
        }
    }
}

private struct CodingAgentReceiveGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 30.0)) { timeline in
            let wave = Self.wave(at: timeline.date, reduceMotion: reduceMotion)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(VisualMotion.cyan.opacity(0.2 + 0.3 * wave), lineWidth: 1)
                .shadow(
                    color: Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255).opacity(0.08 + 0.14 * wave),
                    radius: 14
                )
        }
        .allowsHitTesting(false)
    }

    private static func wave(at date: Date, reduceMotion: Bool) -> Double {
        if reduceMotion { return 1 }
        return 0.5 + 0.5 * sin(date.timeIntervalSinceReferenceDate / 0.9 * .pi)
    }
}

private struct CodingAgentReceiveDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 30.0)) { timeline in
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = Self.wave(at: timeline.date, index: index, reduceMotion: reduceMotion)
                    Circle()
                        .fill(VisualMotion.cyan)
                        .frame(width: 3.2, height: 3.2)
                        .opacity(0.3 + 0.7 * wave)
                        .offset(y: 1 - 2 * wave)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private static func wave(at date: Date, index: Int, reduceMotion: Bool) -> Double {
        if reduceMotion { return 1 }
        let cycle = 1.44
        let raw = date.timeIntervalSinceReferenceDate - Double(index) * 0.12
        let phase = raw.truncatingRemainder(dividingBy: cycle)
        let positive = phase < 0 ? phase + cycle : phase
        let half = positive < 0.72 ? positive / 0.72 : (cycle - positive) / 0.72
        return half * half * (3 - 2 * half)
    }
}

private struct CodingPanelSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 1, next.height > 1 {
            value = next
        }
    }
}

struct CodingLastCommandOverlay: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel

    @State private var noteSaved = false
    @State private var noteError: String?
    @State private var didCopy = false

    private var run: CodingAgentRunState? {
        viewModel.selectedCodingRun
    }

    private var task: String {
        guard let run else { return "" }
        return Self.displayTask(run.lastCommand ?? run.task)
    }

    private var displaySummary: String {
        run?.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var summaryStatus: String {
        run?.summaryStatus ?? "idle"
    }

    private var isWorking: Bool {
        run?.status == "working"
    }

    private var hasSummary: Bool {
        summaryStatus != "idle" || !displaySummary.isEmpty
    }

    private var canResend: Bool {
        !isWorking
            && !viewModel.isSendingCodingPrompt
            && !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.68)
                    .ignoresSafeArea()
                    .onTapGesture { close() }

                panel
                    .frame(
                        width: min(560, max(320, proxy.size.width - 48)),
                        height: min(520, max(360, proxy.size.height - 48))
                    )
                    .onTapGesture {}
            }
        }
        .preferredColorScheme(.dark)
        .onExitCommand { close() }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            bodyContent
            footer
        }
        .background(
            LinearGradient(
                colors: [
                    Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255),
                    Color(red: 12 / 255, green: 12 / 255, blue: 14 / 255),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.08), radius: 0)
        .shadow(color: .black.opacity(0.58), radius: 32, y: 24)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                .frame(width: 32, height: 32)
                .background(
                    Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.22), lineWidth: 1)
                }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Last coding task")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                    if let badge = statusBadge {
                        Text(badge.label)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(badge.foreground)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(badge.background, in: Capsule())
                            .fixedSize()
                    }
                }
                Text("The prompt you sent, and what the agent did with it.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            iconButton(
                systemImage: didCopy ? "checkmark" : "doc.on.doc",
                help: didCopy ? "Copied" : "Copy task and summary",
                disabled: task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ) {
                copyTask()
            }
            iconButton(systemImage: "xmark", help: "Close") {
                close()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.025))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var bodyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("No coding task yet. Send one from the chat bar, then open it here.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 24)
                } else {
                    sectionCard(
                        title: "Your task",
                        systemImage: "text.quote",
                        text: task,
                        accent: Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255)
                    )
                    if hasSummary {
                        sectionCard(
                            title: "What happened",
                            systemImage: summaryStatus == "error" ? "exclamationmark.triangle" : "sparkles",
                            text: displaySummary.isEmpty ? "Waiting for summary..." : displaySummary,
                            accent: summaryStatus == "error"
                                ? StarterTheme.errorText
                                : Color(red: 167 / 255, green: 243 / 255, blue: 208 / 255),
                            isError: summaryStatus == "error",
                            rendersMarkdown: true
                        )
                    }
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.92))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let noteError, !noteError.isEmpty {
                Text(noteError)
                    .font(.system(size: 12))
                    .foregroundStyle(StarterTheme.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isWorking {
                Text("Wait for this task to finish before sending it again.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.48))
            }

            HStack(spacing: 8) {
                footerButton(
                    title: noteSaved ? "Saved to notes" : "Save to notes",
                    systemImage: noteSaved ? "checkmark" : "note.text",
                    prominent: false,
                    disabled: noteSaved || task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    saveNote()
                }

                Spacer(minLength: 8)

                footerButton(
                    title: viewModel.isSendingCodingPrompt ? "Resending..." : "Resend task",
                    systemImage: viewModel.isSendingCodingPrompt ? nil : "arrow.counterclockwise",
                    prominent: true,
                    showsProgress: viewModel.isSendingCodingPrompt,
                    disabled: !canResend
                ) {
                    resend()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.025))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var statusBadge: (label: String, foreground: Color, background: Color)? {
        if isWorking {
            return (
                "Working",
                Color(red: 253 / 255, green: 230 / 255, blue: 138 / 255),
                Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255).opacity(0.18)
            )
        }
        switch summaryStatus {
        case "streaming":
            return (
                "Summarizing",
                Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255),
                Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.24)
            )
        case "error":
            return (
                "Failed",
                StarterTheme.errorText,
                Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.16)
            )
        case "stopped":
            return (
                "Stopped",
                Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255),
                Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.2)
            )
        case "done":
            return (
                "Done",
                Color(red: 167 / 255, green: 243 / 255, blue: 208 / 255),
                Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255).opacity(0.16)
            )
        default:
            return nil
        }
    }

    private func sectionCard(
        title: String,
        systemImage: String,
        text: String,
        accent: Color,
        isError: Bool = false,
        rendersMarkdown: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(accent)

            if rendersMarkdown {
                CodingMarkdownText(
                    text: text,
                    color: isError ? StarterTheme.errorText : Color.white.opacity(0.88),
                    headingColor: isError ? StarterTheme.errorText : Color.white.opacity(0.96)
                )
            } else {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(isError ? StarterTheme.errorText : Color.white.opacity(0.88))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(isError ? 0.02 : 0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isError ? StarterTheme.errorBorder : Color.white.opacity(0.06),
                    lineWidth: 1
                )
        }
    }

    private func iconButton(systemImage: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(disabled ? 0.35 : 0.78))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(disabled)
        .help(help)
    }

    private func footerButton(
        title: String,
        systemImage: String?,
        prominent: Bool,
        showsProgress: Bool = false,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if showsProgress {
                    ProgressView()
                        .controlSize(.small)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(prominent ? Color.white : Color.white.opacity(disabled ? 0.4 : 0.86))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if prominent {
                    LinearGradient(
                        colors: [StarterTheme.violet, StarterTheme.indigo],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else {
                    Color.white.opacity(0.06)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(disabled && prominent ? 0.45 : 1)
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(disabled)
    }

    private func close() {
        viewModel.isLastCommandOpen = false
    }

    private func copyTask() {
        let text = displaySummary.isEmpty ? task : "\(task)\n\n---\n\n\(displaySummary)"
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            didCopy = false
        }
    }

    private func saveNote() {
        let title = task.split(separator: "\n", maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Coding task"
        let content = displaySummary.isEmpty ? task : "Task:\n\(task)\n\nResponse:\n\(displaySummary)"
        if let error = viewModel.saveCodingTaskNote(title: title.isEmpty ? "Coding task" : title, content: content) {
            noteError = error
            noteSaved = false
        } else {
            noteError = nil
            noteSaved = true
        }
    }

    private func resend() {
        let prompt = task
        Task {
            let sent = await viewModel.sendCodingPrompt(prompt)
            if sent { viewModel.isLastCommandOpen = false }
        }
    }

    private static func displayTask(_ task: String) -> String {
        let marker = "[WeBuildfy workspace roots]"
        guard let markerRange = task.range(of: marker) else { return task }
        let tail = task[markerRange.lowerBound...]
        guard let split = tail.range(of: "\n\n") else { return task }
        let trimmed = task[split.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? task : trimmed
    }
}
