import SwiftUI

struct WorkspaceProjectActionsDropdown: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    @Binding var isOpen: Bool

    @State private var editingAction: ProjectAction?
    @State private var showingCreate = false
    @State private var formName = ""
    @State private var formCommand = ""
    @State private var formPreviewURL = ""
    @State private var formWorkingDirectory = ""
    @State private var formRunOnStartup = false
    @State private var formRunOnClose = false
    @State private var formIsLongRunning = true

    private var runningActionsCount: Int {
        viewModel.projectActions.filter(\.isRunning).count
    }

    private var workspaceFolders: [ProjectWorkspaceMember] {
        viewModel.project?.workspace?.projects ?? []
    }

    private var defaultWorkingDirectory: String {
        guard let project = viewModel.project else { return "" }
        return workspaceFolders.first(where: { $0.path == project.path })?.path
            ?? workspaceFolders.first?.path
            ?? project.path
    }

    private let runningBadgeText = Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255)
    private let runningBadgeBackground = Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.25)

    var body: some View {
        WorkspaceFooterToolButton(
            title: "Actions",
            systemImage: "terminal",
            tone: .actions,
            isActive: isOpen,
            showsChevron: true,
            chevronOpen: isOpen,
            badge: runningActionsCount > 0 ? runningActionsCount : nil,
            badgeForeground: StarterTheme.purpleSoft,
            badgeBackground: StarterTheme.violet.opacity(0.18)
        ) {
            isOpen.toggle()
        }
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            panel
                .padding(6)
                .onAppear {
                    formWorkingDirectory = defaultWorkingDirectory
                    Task { await viewModel.reloadProjectActions() }
                }
                .onDisappear {
                    showingCreate = false
                    editingAction = nil
                }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = viewModel.projectActionsError, !error.isEmpty {
                errorBanner(error)
            }
            if showingCreate || editingAction != nil {
                formSection
            } else {
                actionList
            }
        }
        .padding(14)
        .frame(width: 360)
        .background(Color(red: 18 / 255, green: 18 / 255, blue: 20 / 255).opacity(0.98))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
    }

    private var header: some View {
        HStack {
            Text("Project actions")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            Button {
                Task { await viewModel.reloadProjectActions() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(WorkspaceButtonStyle())
            .foregroundStyle(Color.white.opacity(0.8))
            .help("Reload actions")
            Button {
                resetForm()
                showingCreate = true
                editingAction = nil
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(WorkspaceButtonStyle())
            .foregroundStyle(Color.white.opacity(0.8))
            .help("Add action")
        }
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .padding(.top, 1)
            Text(error)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                viewModel.projectActionsError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help("Dismiss")
        }
        .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
        .padding(8)
        .background(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var actionList: some View {
        Group {
            if viewModel.projectActions.isEmpty {
                Text("Save commands like `pnpm dev` and open the preview when the server is ready.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.55))
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(viewModel.projectActions) { action in
                            actionRow(action)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
    }

    private func actionRow(_ action: ProjectAction) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                openLogs(action)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(action.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                        if action.isRunning {
                            Text("Running")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.2))
                                .clipShape(Capsule())
                        }
                    }
                    Text(action.command)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .lineLimit(2)
                    HStack(spacing: 4) {
                        Image(systemName: "scroll")
                        Text("View logs")
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.42))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help("View logs")

            HStack(spacing: 2) {
                Button {
                    beginEdit(action)
                } label: {
                    Image(systemName: "pencil")
                }
                .disabled(action.isRunning)
                .opacity(action.isRunning ? 0.45 : 1)
                .help("Edit action")
                if action.isRunning {
                    Button {
                        Task { await viewModel.stopProjectAction(action) }
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .help("Stop action")
                } else {
                    Button {
                        Task { await viewModel.runProjectAction(action) }
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .help("Run action")
                }
                if !action.isRunning {
                    Button(role: .destructive) {
                        Task { await viewModel.deleteProjectAction(action) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Delete action")
                }
            }
            .buttonStyle(WorkspaceButtonStyle())
            .foregroundStyle(Color.white.opacity(0.75))
            .font(.system(size: 12))
        }
        .padding(10)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var formSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Action name", text: $formName)
                .onSubmit(submitOnReturn)
            TextField("Command (e.g. pnpm dev)", text: $formCommand)
                .onSubmit(submitOnReturn)
            TextField("Preview URL (optional)", text: $formPreviewURL)
                .onSubmit(submitOnReturn)
            if viewModel.project?.isWorkspace == true {
                Picker("Workspace folder", selection: $formWorkingDirectory) {
                    ForEach(workspaceFolders) { folder in
                        Text(folder.name)
                            .tag(folder.path)
                            .help(folder.path)
                    }
                }
                .pickerStyle(.menu)
            }
            Toggle("Run on project open", isOn: $formRunOnStartup)
                .toggleStyle(.switch)
            Toggle("Run on project close", isOn: $formRunOnClose)
                .toggleStyle(.switch)
            Toggle("Long-running (dev server)", isOn: $formIsLongRunning)
                .toggleStyle(.switch)
            HStack {
                Button("Cancel") {
                    showingCreate = false
                    editingAction = nil
                }
                .workspaceButtonFeedback()
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    Task { await submitForm() }
                } label: {
                    if viewModel.isSavingProjectAction {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Save")
                    }
                }
                .buttonStyle(.borderedProminent)
                .workspaceButtonFeedback()
                .disabled(viewModel.isSavingProjectAction || formName.isEmpty || formCommand.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 12))
    }

    private func beginEdit(_ action: ProjectAction) {
        editingAction = action
        showingCreate = false
        formName = action.name
        formCommand = action.command
        formPreviewURL = action.previewUrl ?? ""
        formWorkingDirectory = workspaceFolders.contains(where: { $0.path == action.workingDirectory })
            ? action.workingDirectory ?? defaultWorkingDirectory
            : defaultWorkingDirectory
        formRunOnStartup = action.runOnStartup
        formRunOnClose = action.runOnClose
        formIsLongRunning = action.isLongRunning
    }

    private func resetForm() {
        formName = ""
        formCommand = ""
        formPreviewURL = ""
        formWorkingDirectory = defaultWorkingDirectory
        formRunOnStartup = false
        formRunOnClose = false
        formIsLongRunning = true
    }

    @MainActor
    private func submitOnReturn() {
        guard !formName.isEmpty, !formCommand.isEmpty,
              !viewModel.isSavingProjectAction else { return }
        Task { await submitForm() }
    }

    private func submitForm() async {
        let saved = await viewModel.saveProjectAction(
            id: editingAction?.id,
            name: formName,
            command: formCommand,
            previewUrl: formPreviewURL,
            workingDirectory: formWorkingDirectory,
            runOnStartup: formRunOnStartup,
            runOnClose: formRunOnClose,
            isLongRunning: formIsLongRunning
        )
        if saved {
            showingCreate = false
            editingAction = nil
        }
    }

    private func openLogs(_ action: ProjectAction) {
        viewModel.projectActionLogsActionId = action.id
        isOpen = false
    }
}
