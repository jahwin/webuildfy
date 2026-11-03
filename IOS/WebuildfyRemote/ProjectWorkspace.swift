import AVFoundation
import SwiftUI

struct ProjectWorkspace: View {
    let project: RemoteProject
    var previewConnection: RemotePreviewConnection? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var player = RemotePreviewPlayer()
    @State private var previewRetry = 0

    private struct PreviewTask: Equatable {
        let connection: RemotePreviewConnection
        let projectId: String
        let retry: Int
    }

    private var previewTask: PreviewTask? {
        guard scenePhase != .background, let previewConnection else { return nil }
        return PreviewTask(connection: previewConnection, projectId: project.id, retry: previewRetry)
    }

    @State private var showsApprovals = false
    @State private var draft = ""
    @State private var confirmsClose = false
    @State private var showsFullscreenPreview = false

    private var prompt: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        !prompt.isEmpty && prompt.utf8.count <= 16 * 1024 && player.codingConnected &&
            player.codingState?.canSend == true && !player.commandPending
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 8) {
                let width = max(0, geometry.size.width - 24)
                preview
                    .frame(height: min(width * 9 / 16 + 45, geometry.size.height * 0.48))
                if player.codingConnected, let approvals = player.codingState?.approvals, !approvals.isEmpty {
                    Button {
                        showsApprovals = true
                    } label: {
                        Label("Review coding approvals (\(approvals.count))", systemImage: "exclamationmark.shield")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                }
                AgentProgress(
                    run: player.codingState?.run ?? project.sampleAgentRun,
                    lastResult: player.codingState?.lastResult ?? project.lastCodingResult,
                    canStop: player.codingConnected && player.codingState?.canStop == true && !player.commandPending,
                    emptyMessage: player.codingConnected ? "No coding task yet." : "Waiting for coding agent updates from the Mac.",
                    needsAttention: player.codingState?.needsAttention == true,
                    onStop: previewConnection == nil ? nil : {
                        guard let run = player.codingState?.run else { return }
                        Task { await player.stopTask(run.id) }
                    }
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(RemoteTheme.background)
        .workspaceRibbon(project.name)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    confirmsClose = true
                } label: {
                    Label("Close Project", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .accessibilityLabel("Close Project")
                .disabled(!player.codingConnected || player.commandPending)
            }
        }
        .sheet(isPresented: $showsApprovals) {
            NavigationStack {
                List {
                    let approvals = player.codingConnected ? (player.codingState?.approvals ?? []) : []
                    if approvals.isEmpty {
                        Text(player.codingConnected ? "No pending approvals." : "Waiting for the Mac to reconnect.")
                    }
                    ForEach(approvals) { approval in
                        Section("Coding request") {
                            Text(approval.summary ?? (approval.summaryUnavailable
                                 ? "The Mac couldn’t explain this request. You can decline it or retry the explanation on the Mac."
                                 : "The Mac is preparing an explanation."))
                            HStack {
                                Button("Decline", role: .destructive) {
                                    Task { await player.decideApproval(approval, decision: "decline") }
                                }
                                Spacer()
                                Button("Approve") {
                                    Task { await player.decideApproval(approval, decision: "approve") }
                                }
                                .disabled(!approval.canApprove)
                            }
                            .buttonStyle(.bordered)
                            .disabled(player.commandPending)
                        }
                    }
                    if let error = player.commandError {
                        Text(error).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("Coding Approvals")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showsApprovals = false } }
            }
        }
        .confirmationDialog("Close project on the Mac?", isPresented: $confirmsClose, titleVisibility: .visible) {
            Button("Close Project", role: .destructive) {
                Task {
                    player.voice.stop()
                    if await player.closeProject() { dismiss() }
                }
            }
        } message: {
            Text("The Mac will end the workspace session, including any running coding tasks.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue,
               player.voice.active {
                player.voice.handleAudioInterruption()
            }
        }
        .task(id: previewTask) {
            guard let previewTask else { return }
            await player.watch(projectId: previewTask.projectId, connection: previewTask.connection)
        }
        .fullScreenCover(isPresented: $showsFullscreenPreview, onDismiss: {
            RemoteAppDelegate.rotate(to: .portrait)
        }) {
            previewSurface
                .ignoresSafeArea()
                .overlay(alignment: .topTrailing) {
                    Button {
                        showsFullscreenPreview = false
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Exit full screen")
                    .padding(12)
                }
                .persistentSystemOverlays(.hidden)
                .onAppear { RemoteAppDelegate.rotate(to: .landscape) }
        }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Preview", systemImage: "rectangle.on.rectangle")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(player.isLive ? "Live" : previewConnection == nil ? "Offline" : "Remote")
                    .font(.caption)
                    .foregroundStyle(player.isLive ? .green : RemoteTheme.muted)
                Button {
                    showsFullscreenPreview = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RemoteTheme.purpleSoft)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Watch in full screen")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)

            Divider().overlay(RemoteTheme.border)

            Group {
                if showsFullscreenPreview { Color.black }
                else { previewSurface }
            }
            .frame(maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .remotePanel()
    }

    private var previewSurface: some View {
        Color.black.overlay {
            if previewConnection != nil {
                RemotePreviewSurface(player: player)
            }
            if !player.isLive {
                VStack(spacing: 8) {
                    Image(systemName: "display")
                        .font(.title2)
                        .accessibilityHidden(true)
                    Text(previewConnection == nil ? "Waiting for the Mac" : player.status)
                        .font(.subheadline)
                    if player.canRetry {
                        Button("Retry Preview") { previewRetry += 1 }
                            .buttonStyle(.bordered)
                    }
                }
                .foregroundStyle(RemoteTheme.muted)
                .multilineTextAlignment(.center)
                .padding()
                .background(.black, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Message the coding agent", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .frame(minHeight: 44)
                .padding(.horizontal, 12)

            if let message = composerMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(RemoteTheme.muted)
                    .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                Button {
                    player.toggleVoice(key: previewConnection?.voiceKey)
                } label: {
                    Label(player.voice.active ? "End Voice" : "Start Voice",
                          systemImage: player.voice.active ? "waveform.slash" : "waveform")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RemoteTheme.purpleSoft)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(!player.codingConnected && !player.voice.active)

                Spacer(minLength: 0)

                Button {
                    let submitted = prompt
                    Task {
                        if await player.submitTask(submitted), prompt == submitted {
                            draft = ""
                        }
                    }
                } label: {
                    Label("Send", systemImage: "arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RemoteTheme.foreground)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            canSend ? RemoteTheme.violet : Color.white.opacity(0.09),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
            .padding([.horizontal, .bottom], 6)
        }
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(RemoteTheme.border)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RemoteTheme.panel)
        .overlay(alignment: .top) { Divider() }
    }

    private var composerMessage: String? {
        if prompt.utf8.count > 16 * 1024 { return "This task is too long. Shorten it before sending." }
        if let error = player.commandError { return error }
        if let message = player.voice.message { return message }
        if player.commandPending { return "Waiting for the Mac to confirm…" }
        if !player.codingConnected { return "Connect to your Mac to send a task." }
        if player.codingState?.run?.isRunning == true { return "A coding task is running on the Mac." }
        return nil
    }
}

#Preview("Project workspace") {
    NavigationStack {
        ProjectWorkspace(project: RemoteProject(id: "webuildfy", name: "Webuildfy"))
    }
    .preferredColorScheme(.dark)
}
