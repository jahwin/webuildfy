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
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSendingCodingPrompt)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 8 / 255, green: 8 / 255, blue: 8 / 255).opacity(0.96))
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
                    .buttonStyle(.plain)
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
    @State private var pasteDraft = ""
    @State private var isPasting = false
    @State private var origin = CGPoint(x: 14, y: 12)
    @State private var dragOrigin: CGPoint?
    @State private var panelSize = CGSize(width: 320, height: 280)
    @State private var isDragging = false
    @State private var didPlace = false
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
        .sheet(isPresented: Binding(
            get: { viewModel.isLastCommandOpen },
            set: { viewModel.isLastCommandOpen = $0 }
        )) {
            if let run = selectedRun {
                CodingLastCommandSheet(
                    task: displayTask(run.lastCommand ?? run.task),
                    summary: run.summary,
                    summaryStatus: run.summaryStatus,
                    isWorking: isWorking,
                    isSending: viewModel.isSendingCodingPrompt,
                    onResend: { task in
                        Task {
                            let sent = await viewModel.sendCodingPrompt(task)
                            if sent { viewModel.isLastCommandOpen = false }
                        }
                    },
                    onSaveNote: { title, content in
                        viewModel.saveCodingTaskNote(title: title, content: content)
                    }
                )
            }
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
                    help: "Stop coding agent",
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
            if let error = viewModel.codingAgentError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(StarterTheme.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }
            steps
            pendingSection
            if viewModel.codingTaskCount > 0 || !viewModel.codingRuns.isEmpty {
                taskSwitcher
            }
        }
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
        let usage = viewModel.contextUsage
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
                CodingHugScroll(maxHeight: min(220, max(80, bounds.height * 0.4))) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { item in
                            stepCard(item)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private func stepCard(_ item: CodingAgentStep) -> some View {
        let inProgress = item.status != "completed" && item.status != "error"
        let isError = item.status == "error"
        return HStack(alignment: .top, spacing: 8) {
            stepIndicator(item.status)
                .padding(.top, 1)
            Text(item.label)
                .font(.system(size: 11))
                .foregroundStyle(isError ? Color(red: 254 / 255, green: 202 / 255, blue: 202 / 255) : (inProgress ? Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255) : Color.white.opacity(0.88)))
                .lineLimit(isError ? 4 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            inProgress ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.08) : Color.white.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isError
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
                    Button("Add") {
                        viewModel.addAgentContextText(pasteDraft)
                        pasteDraft = ""
                        isPasting = false
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(StarterTheme.violet)
                    .controlSize(.small)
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
                            .buttonStyle(.plain)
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
                            .buttonStyle(.plain)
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
                        .buttonStyle(.plain)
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
                    HStack(spacing: 2) {
                        Button {
                            viewModel.selectCodingRun(run.runId)
                        } label: {
                            HStack(spacing: 5) {
                                if working {
                                    ProgressView().controlSize(.mini)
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
                        .buttonStyle(.plain)
                        Button {
                            viewModel.dismissCodingRun(run.runId)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.45))
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(.plain)
                        .help(working ? "Stop and remove this task" : "Remove this task")
                    }
                    .foregroundStyle(selected ? Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) : Color.white.opacity(0.72))
                    .padding(.leading, 4)
                    .padding(.trailing, 3)
                    .padding(.vertical, 3)
                    .background(
                        selected ? Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255).opacity(0.22) : Color.white.opacity(0.04),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            working
                                ? Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255).opacity(selected ? 0.55 : 0.35)
                                : (selected ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.45) : Color.white.opacity(0.08)),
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
                .frame(width: 24, height: 24)
                .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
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
            .padding(.vertical, 6)
            .background(
                isActive ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.22) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isActive ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.45) : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func stepIndicator(_ status: String) -> some View {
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
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: CodingContentHeightKey.self, value: proxy.size.height)
                    }
                }
        }
        .frame(height: contentHeight > 0 ? min(maxHeight, contentHeight) : nil)
        .onPreferenceChange(CodingContentHeightKey.self) { height in
            if abs(height - contentHeight) > 0.5 {
                contentHeight = height
            }
        }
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

private struct CodingLastCommandSheet: View {
    let task: String
    let summary: String?
    let summaryStatus: String
    let isWorking: Bool
    let isSending: Bool
    let onResend: (String) -> Void
    let onSaveNote: (String, String) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var noteSaved = false
    @State private var noteError: String?

    private var displaySummary: String {
        summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var hasSummary: Bool {
        summaryStatus != "idle" || !displaySummary.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "scroll")
                Text("Last coding task")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    copyTask()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .help("Copy task and summary")
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help("Close")
            }
            .padding(16)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("YOUR TASK")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(task)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if hasSummary {
                        Text("WHAT HAPPENED")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(displaySummary.isEmpty ? "Waiting for summary..." : displaySummary)
                            .font(.system(size: 13))
                            .foregroundStyle(summaryStatus == "error" ? StarterTheme.errorText : .primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 16)
            }

            if let noteError, !noteError.isEmpty {
                Text(noteError)
                    .font(.system(size: 12))
                    .foregroundStyle(StarterTheme.errorText)
                    .padding(.horizontal, 16)
            }

            HStack {
                Button {
                    saveNote()
                } label: {
                    Label(noteSaved ? "Saved to notes" : "Save to notes", systemImage: noteSaved ? "checkmark" : "note.text")
                }
                .disabled(noteSaved || task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                if isWorking {
                    Text("Wait for the current task to finish before resending.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        onResend(task)
                    } label: {
                        Label(isSending ? "Resending..." : "Resend task", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(isSending || task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderedProminent)
                    .tint(StarterTheme.violet)
                }
            }
            .padding(16)
        }
        .frame(minWidth: 420, minHeight: 320)
    }

    private func copyTask() {
        let text = displaySummary.isEmpty ? task : "\(task)\n\n---\n\n\(displaySummary)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func saveNote() {
        let title = task.split(separator: "\n", maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Coding task"
        let content = displaySummary.isEmpty ? task : "Task:\n\(task)\n\nResponse:\n\(displaySummary)"
        if let error = onSaveNote(title.isEmpty ? "Coding task" : title, content) {
            noteError = error
            noteSaved = false
        } else {
            noteError = nil
            noteSaved = true
        }
    }
}
