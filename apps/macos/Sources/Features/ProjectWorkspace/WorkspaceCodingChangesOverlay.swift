import AppKit
import SwiftUI

struct CodingChangesOverlay: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    var bounds: CGSize

    @State private var expandedId: String?
    @State private var selected: SelectedChange?
    @State private var diff: CodingCheckpointDiff?
    @State private var isDiffLoading = false
    @State private var diffError: String?
    @State private var isLoading = false
    @State private var declineCheckpoint: CodingCheckpoint?
    @State private var confirmDeclineAll = false

    private var newest: [CodingCheckpoint] {
        viewModel.codingCheckpoints.sorted { $0.createdAt > $1.createdAt }
    }

    private var controlsDisabled: Bool {
        viewModel.isCheckpointBusy || viewModel.codingTaskCount > 0 || viewModel.isSendingCodingPrompt
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.68)
                .ignoresSafeArea()
                .onTapGesture { viewModel.isCheckpointReviewOpen = false }

            historyPanel
                .frame(
                    width: min(672, max(320, bounds.width - 48)),
                    height: min(832, max(360, bounds.height - 48))
                )

            if let selected {
                CodingCheckpointFileOverlay(
                    viewModel: viewModel,
                    file: selected.file,
                    diff: diff,
                    isLoading: isDiffLoading,
                    isBusy: controlsDisabled,
                    error: diffError,
                    bounds: bounds,
                    onClose: closeFile,
                    onAccept: { accept(selected) },
                    onDecline: { decline(selected) }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if expandedId == nil {
                expandedId = newest.first?.id
            }
            Task { await load() }
        }
        .onChange(of: viewModel.codingCheckpoints) { _, _ in
            if let expandedId, newest.contains(where: { $0.id == expandedId }) {
                self.expandedId = expandedId
            } else {
                expandedId = newest.first?.id
            }
            if let selected, !contains(selected) {
                closeFile()
            }
        }
        .onExitCommand {
            if selected == nil {
                viewModel.isCheckpointReviewOpen = false
            }
        }
        .confirmationDialog(
            "Decline this task?",
            isPresented: Binding(
                get: { declineCheckpoint != nil },
                set: { if !$0 { declineCheckpoint = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Decline", role: .destructive) {
                let checkpoint = declineCheckpoint
                declineCheckpoint = nil
                guard let checkpoint else { return }
                Task {
                    let ok = await viewModel.decideCheckpoints(decision: "declined", checkpointId: checkpoint.id)
                    if ok, selected?.checkpoint.id == checkpoint.id {
                        closeFile()
                    }
                }
            }
            Button("Cancel", role: .cancel) { declineCheckpoint = nil }
        } message: {
            let count = declineCheckpoint?.files.count ?? 0
            Text("Decline all \(count) file\(count == 1 ? "" : "s") from this task? Files will be restored to how they were before it ran.")
        }
        .confirmationDialog(
            "Decline all changes?",
            isPresented: $confirmDeclineAll,
            titleVisibility: .visible
        ) {
            Button("Decline all", role: .destructive) {
                Task {
                    let ok = await viewModel.decideCheckpoints(decision: "declined")
                    if ok { closeFile() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = viewModel.pendingCheckpointCount
            Text("Decline all \(count) pending AI file change\(count == 1 ? "" : "s")? This restores those files and cannot be undone from this list.")
        }
    }

    private var historyPanel: some View {
        VStack(spacing: 0) {
            header
            bodyContent
            if let error = viewModel.checkpointError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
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
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.08), radius: 0, y: 0)
        .shadow(color: Color.black.opacity(0.58), radius: 32, y: 24)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255))
                    .frame(width: 32, height: 32)
                    .background(Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.18), lineWidth: 1)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Agent changes")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.94))
                    Text("Review edits from each coding task. Accept keeps them; decline restores the previous version.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button {
                viewModel.isCheckpointReviewOpen = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help("Close")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.025))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        ScrollView {
            if isLoading && newest.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading agent changes...")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.62))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else if newest.isEmpty {
                Text("No pending AI file changes. After the coding agent edits files, they show up here for review.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 32)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(newest.enumerated()), id: \.element.id) { index, checkpoint in
                        checkpointSection(checkpoint, isLatest: index == 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.92))
        .padding(12)
    }

    private func checkpointSection(_ checkpoint: CodingCheckpoint, isLatest: Bool) -> some View {
        let isExpanded = expandedId == checkpoint.id
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    expandedId = isExpanded ? nil : checkpoint.id
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Image(systemName: "text.quote")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255))
                            .frame(width: 24, height: 24)
                            .background(Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(checkpoint.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(checkpoint.files.count) file\(checkpoint.files.count == 1 ? "" : "s")")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.52))
                                if checkpoint.createdAt > 0 {
                                    Text("· \(formatTime(checkpoint.createdAt))")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color.white.opacity(0.42))
                                }
                                if isLatest {
                                    Text("LATEST")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.24), in: Capsule())
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
                decisionButton(title: "Decline", systemImage: "arrow.uturn.backward", accept: false, compact: true, disabled: controlsDisabled) {
                    declineCheckpoint = checkpoint
                }
                decisionButton(title: "Accept", systemImage: "checkmark", accept: true, compact: true, disabled: controlsDisabled) {
                    Task { await viewModel.decideCheckpoints(decision: "accepted", checkpointId: checkpoint.id) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .overlay(alignment: .bottom) {
                if isExpanded {
                    Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
                }
            }

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(checkpoint.files) { file in
                        fileRow(checkpoint: checkpoint, file: file)
                    }
                }
            }
        }
        .background(Color.white.opacity(isExpanded ? 0.035 : 0.02))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isLatest ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.22) : Color.white.opacity(0.06), lineWidth: 1)
        }
    }

    private func fileRow(checkpoint: CodingCheckpoint, file: CodingCheckpointFile) -> some View {
        HStack(spacing: 6) {
            Button {
                open(checkpoint, file)
            } label: {
                HStack(spacing: 8) {
                    Text(statusLetter(file.status))
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundStyle(statusColor(file.status))
                        .frame(width: 18, height: 18)
                        .background(statusColor(file.status).opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Image(systemName: "doc.text")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255).opacity(0.72))
                    Text(displayPath(file))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(controlsDisabled)
            .help("View diff and edit file")

            iconDecisionButton(systemImage: "arrow.uturn.backward", accept: false, help: "Decline file") {
                decline(SelectedChange(checkpoint: checkpoint, file: file))
            }
            iconDecisionButton(systemImage: "checkmark", accept: true, help: "Accept file") {
                accept(SelectedChange(checkpoint: checkpoint, file: file))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if viewModel.codingTaskCount > 0 || viewModel.isSendingCodingPrompt {
                Text("Wait for the coding agent to finish before reviewing changes.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.48))
            } else {
                HStack(spacing: 6) {
                    Text("Pending review")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.48))
                    Text("\(viewModel.pendingCheckpointCount)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.86))
                }
            }
            Spacer(minLength: 8)
            decisionButton(
                title: "Decline all",
                systemImage: viewModel.isCheckpointBusy ? "hourglass" : "arrow.uturn.backward",
                accept: false,
                compact: false,
                disabled: controlsDisabled || viewModel.pendingCheckpointCount == 0
            ) {
                confirmDeclineAll = true
            }
            decisionButton(
                title: "Accept all",
                systemImage: viewModel.isCheckpointBusy ? "hourglass" : "checkmark",
                accept: true,
                compact: false,
                disabled: controlsDisabled || viewModel.pendingCheckpointCount == 0
            ) {
                Task {
                    let ok = await viewModel.decideCheckpoints(decision: "accepted")
                    if ok { closeFile() }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func decisionButton(
        title: String,
        systemImage: String,
        accept: Bool,
        compact: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: compact ? 9 : 11, weight: .bold))
                Text(title)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
            }
            .foregroundStyle((accept ? acceptText : declineText).opacity(disabled ? 0.45 : 1))
            .padding(.horizontal, compact ? 8 : 12)
            .padding(.vertical, compact ? 4 : 7)
            .background((accept ? acceptFill : declineFill).opacity(disabled ? 0.45 : 1), in: RoundedRectangle(cornerRadius: compact ? 6 : 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: compact ? 6 : 9, style: .continuous)
                    .stroke((accept ? acceptStroke : declineStroke).opacity(disabled ? 0.4 : 1), lineWidth: 1)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(disabled)
    }

    private func iconDecisionButton(systemImage: String, accept: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle((accept ? acceptText : declineText).opacity(controlsDisabled ? 0.45 : 1))
                .frame(width: 24, height: 24)
                .background((accept ? acceptFill : declineFill).opacity(controlsDisabled ? 0.45 : 1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(controlsDisabled)
        .help(help)
    }

    private var acceptText: Color { Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255) }
    private var declineText: Color { Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255) }
    private var acceptFill: Color { Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.14) }
    private var declineFill: Color { Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.12) }
    private var acceptStroke: Color { Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.18) }
    private var declineStroke: Color { Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.16) }

    private func load() async {
        let showSpinner = viewModel.codingCheckpoints.isEmpty
        if showSpinner { isLoading = true }
        await viewModel.refreshCheckpoints()
        isLoading = false
        if expandedId == nil {
            expandedId = newest.first?.id
        }
    }

    private func open(_ checkpoint: CodingCheckpoint, _ file: CodingCheckpointFile) {
        selected = SelectedChange(checkpoint: checkpoint, file: file)
        diff = nil
        diffError = nil
        isDiffLoading = true
        Task {
            let loaded = await viewModel.loadCheckpointDiff(
                checkpointId: checkpoint.id,
                path: file.path,
                workTree: file.workTree
            )
            guard selected?.checkpoint.id == checkpoint.id, selected?.file.path == file.path else { return }
            diff = loaded
            if loaded == nil {
                diffError = viewModel.checkpointError ?? "Could not load file changes."
            }
            isDiffLoading = false
        }
    }

    private func closeFile() {
        selected = nil
        diff = nil
        diffError = nil
        isDiffLoading = false
    }

    private func accept(_ change: SelectedChange) {
        Task {
            let ok = await viewModel.decideCheckpoints(
                decision: "accepted",
                checkpointId: change.checkpoint.id,
                path: change.file.path,
                workTree: change.file.workTree
            )
            if ok, selected?.checkpoint.id == change.checkpoint.id, selected?.file.path == change.file.path {
                closeFile()
            }
        }
    }

    private func decline(_ change: SelectedChange) {
        Task {
            let ok = await viewModel.decideCheckpoints(
                decision: "declined",
                checkpointId: change.checkpoint.id,
                path: change.file.path,
                workTree: change.file.workTree
            )
            if ok, selected?.checkpoint.id == change.checkpoint.id, selected?.file.path == change.file.path {
                closeFile()
            }
        }
    }

    private func contains(_ change: SelectedChange) -> Bool {
        newest.contains { checkpoint in
            checkpoint.id == change.checkpoint.id && checkpoint.files.contains { $0.path == change.file.path && $0.workTree == change.file.workTree }
        }
    }

    private func displayPath(_ file: CodingCheckpointFile) -> String {
        if file.folderName.isEmpty { return file.path }
        return "\(file.folderName)/\(file.path)"
    }

    private func formatTime(_ timestamp: Double) -> String {
        Date(timeIntervalSince1970: timestamp / 1000).formatted(date: .omitted, time: .shortened)
    }

    private func statusLetter(_ status: String) -> String {
        switch status {
        case "added": "A"
        case "deleted": "D"
        case "renamed": "R"
        case "copied": "C"
        default: "M"
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "added":
            Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255)
        case "deleted":
            Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)
        default:
            Color(red: 253 / 255, green: 230 / 255, blue: 138 / 255)
        }
    }
}

private enum DiscardTarget {
    case close
    case diff
}

private struct SelectedChange: Equatable {
    var checkpoint: CodingCheckpoint
    var file: CodingCheckpointFile
}

private struct CodingCheckpointFileOverlay: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    var file: CodingCheckpointFile
    var diff: CodingCheckpointDiff?
    var isLoading: Bool
    var isBusy: Bool
    var error: String?
    var bounds: CGSize
    var onClose: () -> Void
    var onAccept: () -> Void
    var onDecline: () -> Void

    @State private var mode = "diff"
    @State private var editorText = ""
    @State private var savedText = ""
    @State private var editorIsDirty = false
    @State private var editorGeneration = 0
    @State private var editorReveal: WorkspaceEditorReveal?
    @State private var textSource = WorkspaceEditorTextSource()
    @State private var isEditorLoading = false
    @State private var isSaving = false
    @State private var editorError: String?
    @State private var pendingDiscard: DiscardTarget?

    private var canEdit: Bool {
        file.status != "deleted" && diff?.isBinary != true && !file.absolutePath.isEmpty
    }

    private var isDirty: Bool { editorIsDirty }

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .onTapGesture { requestClose() }
            VStack(spacing: 0) {
                header
                content
                footer
            }
            .frame(
                width: min(896, max(360, bounds.width - 48)),
                height: min(640, max(320, bounds.height - 48))
            )
            .background(Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255).opacity(0.98))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(0.55), radius: 32, y: 24)
        }
        .onExitCommand { requestClose() }
        .background {
            WorkspaceFileEditorKeyMonitor(
                onSave: {
                    guard mode == "edit", !isEditorLoading, !isSaving, isDirty else { return }
                    Task { await save() }
                },
                onClose: { requestClose() }
            )
        }
        .alert("You have unsaved changes. Close without saving?", isPresented: Binding(
            get: { pendingDiscard != nil },
            set: { if !$0 { pendingDiscard = nil } }
        )) {
            Button("Discard", role: .destructive) {
                let target = pendingDiscard
                pendingDiscard = nil
                if target == .close {
                    onClose()
                } else {
                    editorText = savedText
                    editorIsDirty = false
                    editorGeneration += 1
                    mode = "diff"
                }
            }
            Button("Keep editing", role: .cancel) { pendingDiscard = nil }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.path)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if canEdit {
                headerButton(
                    title: mode == "edit" ? "View diff" : "Edit file",
                    systemImage: "pencil",
                    tint: editTint,
                    disabled: isBusy || isSaving,
                    action: toggleMode
                )
            }
            if mode == "edit" {
                Button {
                    Task { await save() }
                } label: {
                    HStack(spacing: 4) {
                        if isSaving {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text("Save")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.22))
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(isEditorLoading || isSaving || !isDirty)
                .opacity(isEditorLoading || isSaving || !isDirty ? 0.45 : 1)
            }
            Button(action: requestClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .frame(width: 26, height: 26)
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
    }

    @ViewBuilder
    private var content: some View {
        if mode == "edit" {
            editor
        } else if isLoading {
            statusRow("Loading diff...", spinning: true)
        } else if let error, !error.isEmpty {
            Text(error)
                .font(.system(size: 12))
                .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(14)
        } else if diff?.isBinary == true {
            Text("Binary file changed. Accept or decline the update.")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.48))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(14)
        } else if diffLines.isEmpty {
            Text("No diff available for this file.")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.48))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(14)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diffLines.enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(diffForeground(line))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 1)
                            .background(diffBackground(line))
                    }
                }
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.95))
        }
    }

    private var editor: some View {
        ZStack {
            Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)
            if isEditorLoading {
                statusRow("Loading file...", spinning: true)
            } else if let editorError, editorText.isEmpty {
                Text(editorError)
                    .font(.system(size: 12))
                    .foregroundStyle(StarterTheme.errorText)
                    .multilineTextAlignment(.center)
                    .padding(16)
            } else {
                WorkspaceCodeEditor(
                    text: Binding(
                        get: { editorText },
                        set: { value in
                            guard textSource.appliedGeneration == editorGeneration else { return }
                            editorText = value
                            let dirty = value.utf16.count != savedText.utf16.count || value != savedText
                            if editorIsDirty != dirty { editorIsDirty = dirty }
                        }
                    ),
                    fileName: editorFileName,
                    filePath: file.absolutePath,
                    contentGeneration: editorGeneration,
                    textSource: textSource,
                    onTyping: { if !editorIsDirty { editorIsDirty = true } },
                    reveal: editorReveal
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var editorFileName: String {
        let name = URL(fileURLWithPath: file.absolutePath).lastPathComponent
        if !name.isEmpty { return name }
        return file.path.split(separator: "/").last.map(String.init) ?? file.path
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(editFooterStatus)
                .font(.system(size: mode == "edit" ? 10 : 11))
                .foregroundStyle(editFooterColor)
                .lineLimit(2)
            if mode == "edit" {
                Spacer(minLength: 8)
                Text("Cmd/Ctrl+S to save")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
            Spacer(minLength: 8)
            footerAction(title: "Decline", systemImage: "arrow.uturn.backward", accept: false)
            footerAction(title: "Accept", systemImage: "checkmark", accept: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func footerAction(title: String, systemImage: String, accept: Bool) -> some View {
        Button {
            if accept { onAccept() } else { onDecline() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(accept ? Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255) : Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                (accept ? Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255) : Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)).opacity(0.16),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(isBusy || isSaving)
    }

    private func headerButton(
        title: String,
        systemImage: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(tint.opacity(disabled ? 0.45 : 1))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(tint.opacity(disabled ? 0.08 : 0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(disabled)
    }

    private var editTint: Color { Color(red: 191 / 255, green: 219 / 255, blue: 254 / 255) }

    private var editFooterStatus: String {
        if mode == "edit" {
            if let editorError, !editorText.isEmpty {
                return editorError
            }
            return isDirty ? "Unsaved changes" : "All changes saved"
        }
        return "Accept keeps the AI edit. Decline restores the file from before this task."
    }

    private var editFooterColor: Color {
        if mode == "edit" {
            if editorError != nil, !editorText.isEmpty {
                return StarterTheme.errorText
            }
            if isDirty {
                return Color(red: 252 / 255, green: 211 / 255, blue: 77 / 255)
            }
            return Color.white.opacity(0.45)
        }
        return Color.white.opacity(0.48)
    }

    private var subtitle: String {
        var parts: [String] = []
        if !file.folderName.isEmpty { parts.append(file.folderName) }
        parts.append(statusLabel(file.status))
        if let oldPath = file.oldPath, !oldPath.isEmpty {
            parts.append("from \(oldPath)")
        }
        return parts.joined(separator: " · ")
    }

    private var diffLines: [String] {
        guard let text = diff?.diff.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n")
    }

    private func statusRow(_ title: String, spinning: Bool) -> some View {
        HStack(spacing: 8) {
            if spinning { ProgressView().controlSize(.small) }
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.62))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
    }

    private func toggleMode() {
        if mode == "edit" {
            if isDirty {
                pendingDiscard = .diff
                return
            }
            mode = "diff"
            return
        }
        mode = "edit"
        loadEditor()
    }

    private func requestClose() {
        if isSaving { return }
        if mode == "edit" && isDirty {
            pendingDiscard = .close
            return
        }
        onClose()
    }

    private func loadEditor() {
        isEditorLoading = true
        editorError = nil
        editorText = ""
        savedText = ""
        let path = file.absolutePath
        Task {
            let result = await viewModel.readWorkspaceFile(at: path)
            switch result {
            case .success(let contents):
                editorText = contents.content
                savedText = contents.content
                editorIsDirty = false
                editorGeneration += 1
                editorError = nil
            case .failure(let failure):
                editorError = failure.message
                editorText = ""
                savedText = ""
                editorIsDirty = false
                editorGeneration += 1
            }
            isEditorLoading = false
        }
    }

    private func save() async {
        if textSource.appliedGeneration == editorGeneration, let live = textSource.liveText() {
            editorText = live
        }
        guard mode == "edit", isDirty, !isSaving else { return }
        let beforeFormat = editorText
        let caret = textSource.textView?.selectedRange().location ?? (beforeFormat as NSString).length
        let scroll = textSource.textView?.enclosingScrollView?.contentView.bounds.origin ?? .zero
        let formatted = WorkspaceCodeFormatter.format(beforeFormat, fileName: editorFileName, caret: caret)
        if formatted.text != beforeFormat {
            editorText = formatted.text
            editorGeneration += 1
            editorReveal = WorkspaceEditorReveal(
                path: file.absolutePath,
                position: WorkspaceEditorPosition(selection: NSRange(location: formatted.caret, length: 0), scrollOrigin: scroll),
                restoreScroll: true
            )
        }
        isSaving = true
        editorError = nil
        let path = file.absolutePath
        let text = formatted.text
        let result = await viewModel.writeWorkspaceFile(at: path, content: text)
        isSaving = false
        switch result {
        case .success:
            let live = textSource.appliedGeneration == editorGeneration ? textSource.liveText() : nil
            if let live, live != text, live != beforeFormat {
                editorText = live
                savedText = text
                editorIsDirty = true
            } else {
                savedText = text
                editorIsDirty = false
            }
            editorError = nil
        case .failure(let failure):
            editorError = failure.message
        }
    }

    private func statusLabel(_ status: String) -> String {
        switch status {
        case "added": "New file"
        case "deleted": "Deleted"
        case "renamed": "Renamed"
        case "copied": "Copied"
        default: "Modified"
        }
    }

    private func diffForeground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") {
            return Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255)
        }
        if line.hasPrefix("-") && !line.hasPrefix("---") {
            return Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)
        }
        if line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("+++") || line.hasPrefix("---") {
            return Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255).opacity(0.72)
        }
        return Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255).opacity(0.78)
    }

    private func diffBackground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") {
            return Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.12)
        }
        if line.hasPrefix("-") && !line.hasPrefix("---") {
            return Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.12)
        }
        if line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("+++") || line.hasPrefix("---") {
            return Color.white.opacity(0.02)
        }
        return Color.clear
    }
}
