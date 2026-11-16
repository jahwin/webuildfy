import AppKit
import SwiftUI

struct WorkspaceProjectTerminalModal: View {
    let project: Project
    let onClose: () -> Void

    @State private var activeFolderProjectId: Int
    @State private var sessionID = UUID()
    @State private var launch: ProjectTerminalLaunch?
    @State private var isConnecting = true
    @State private var error: String?

    init(project: Project, onClose: @escaping () -> Void) {
        self.project = project
        self.onClose = onClose
        let folders = project.workspace?.projects ?? []
        let initialID = folders.first(where: { $0.id == project.id })?.id ?? folders.first?.id ?? project.id
        _activeFolderProjectId = State(initialValue: initialID)
    }

    var body: some View {
        ZStack {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(0.62)
            }
            .ignoresSafeArea()

            GeometryReader { proxy in
                let width = min(896, max(320, proxy.size.width - 48))
                let height = min(544, max(280, proxy.size.height - 48))
                ZStack {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onClose)
                    panel
                        .frame(width: width, height: height)
                }
            }
        }
        .background(TerminalKeyMonitor(onEscape: onClose))
        .onAppear(perform: registerTerminalRestart)
        .onDisappear {
            ProjectTerminalBridge.shared.restart = nil
        }
        .task(id: sessionID) {
            await openSession()
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            bodyContent
        }
        .background(TerminalChrome.background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.55), radius: 32, y: 24)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TerminalChrome.violet.opacity(0.9))

            HStack(spacing: 6) {
                Text("Terminal")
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
                TerminalFolderMenu(
                    folders: workspaceFolders,
                    activeFolderId: activeFolderProjectId,
                    disabled: isConnecting,
                    onSelect: changeFolder
                )
            } else {
                Text(activeFolder.name)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .overlay {
                        Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                    }
                    .frame(maxWidth: 192)
                    .help(activeFolder.path)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if isConnecting {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("Connecting")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(Color.white.opacity(0.55))
                }

                iconButton(systemImage: "arrow.clockwise", help: "Restart terminal", isEnabled: !isConnecting) {
                    restart()
                }
                iconButton(systemImage: "xmark", help: "Close", isEnabled: true, action: onClose)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(TerminalChrome.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var bodyContent: some View {
        ZStack(alignment: .bottom) {
            TerminalChrome.background
            if let launch {
                ProjectTerminalHost(launch: launch)
                    .padding(8)
            }
            if let error, !error.isEmpty {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(TerminalChrome.errorText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(TerminalChrome.errorFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(TerminalChrome.errorBorder, lineWidth: 1)
                    }
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private func changeFolder(_ folderID: Int) {
        guard folderID != activeFolderProjectId else { return }
        activeFolderProjectId = folderID
        restart()
    }

    private func restart() {
        launch = nil
        error = nil
        isConnecting = true
        sessionID = UUID()
    }

    @MainActor
    private func registerTerminalRestart() {
        ProjectTerminalBridge.shared.restart = {
            sessionID = UUID()
        }
    }

    private func openSession() async {
        let requestedID = sessionID
        let folder = activeFolder
        isConnecting = true
        error = nil
        launch = nil

        let prepared = await Task.detached {
            ProjectTerminalLaunch.prepare(cwd: folder.path)
        }.value

        guard requestedID == sessionID else { return }
        if let message = prepared.error {
            error = message
            isConnecting = false
            return
        }
        launch = prepared.launch
        isConnecting = false
    }

    private func iconButton(
        systemImage: String,
        help: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(Color.white.opacity(0.82))
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .help(help)
    }
}

struct ProjectTerminalLaunch: Equatable, Sendable {
    let shell: String
    let cwd: String
    let environment: [String]

    static func prepare(cwd: String) -> (launch: ProjectTerminalLaunch?, error: String?) {
        if let message = ProjectTerminalEnvironment.directoryError(at: cwd) {
            return (nil, message)
        }
        let shell = ProjectTerminalEnvironment.shell()
        guard FileManager.default.isExecutableFile(atPath: shell) else {
            return (nil, "Could not open terminal.")
        }
        return (
            ProjectTerminalLaunch(
                shell: shell,
                cwd: cwd,
                environment: ProjectTerminalEnvironment.environment(for: cwd)
            ),
            nil
        )
    }
}

private enum TerminalChrome {
    static let violet = Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255)
    static let background = Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)
    static let header = Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255)
    static let errorText = Color(red: 254 / 255, green: 202 / 255, blue: 202 / 255)
    static let errorFill = Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.14)
    static let errorBorder = Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255).opacity(0.35)
    static let menu = Color(red: 12 / 255, green: 12 / 255, blue: 14 / 255)
}

private struct TerminalFolderMenu: View {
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
                Capsule().strokeBorder(open ? TerminalChrome.violet.opacity(0.35) : Color.white.opacity(0.12), lineWidth: 1)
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
                                    .foregroundStyle(TerminalChrome.violet)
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
            .background(TerminalChrome.menu)
            .presentationBackground(TerminalChrome.menu)
            .preferredColorScheme(.dark)
        }
    }
}

private struct TerminalKeyMonitor: NSViewRepresentable {
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.onEscape = onEscape
        context.coordinator.start()
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onEscape = onEscape
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onEscape: () -> Void = {}
        private var monitor: Any?

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 {
                    self.onEscape()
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
