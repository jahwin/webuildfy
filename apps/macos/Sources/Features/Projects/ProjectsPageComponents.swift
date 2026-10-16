import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsSidebarAddButton: View {
    var isAdding: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isAdding {
                    ProgressView().controlSize(.small).tint(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
                } else {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text("Add Project")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [StarterTheme.violet.opacity(0.92), StarterTheme.indigo.opacity(0.88)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(isHovering ? 0.55 : 0.35), lineWidth: 1)
                    }
            }
            .offset(y: isHovering ? -1 : 0)
        }
        .buttonStyle(.plain)
        .disabled(isAdding)
        .onHover { isHovering = $0 }
    }
}

struct ProjectsEmptyStateView: View {
    var isAdding: Bool
    let onAdd: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "folder")
                .font(.system(size: 44))
                .foregroundStyle(StarterTheme.purpleSoft.opacity(0.75))
                .padding(.bottom, 14)
            Text("No projects yet")
                .font(.system(size: 18, weight: .semibold))
            Text("Add a project by selecting a folder, or drag one onto this page.")
                .font(.system(size: 14))
                .foregroundStyle(Color.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(.top, 8)
                .padding(.bottom, 20)
            Button(action: onAdd) {
                HStack(spacing: 8) {
                    if isAdding { ProgressView().controlSize(.small) }
                    else { Image(systemName: "folder.badge.plus") }
                    Text("Add Project")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(StarterTheme.violet))
            }
            .buttonStyle(.plain)
            .disabled(isAdding)
        }
        .frame(maxWidth: .infinity, minHeight: 288)
    }
}

struct ProjectsPageProjectCard: View {
    let project: Project
    let summary: ProjectSummary?
    let isSelected: Bool
    let isFocused: Bool
    let viewMode: ProjectsViewMode
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    var onDropFolder: ((String) -> Void)?

    @State private var isHovering = false
    @State private var isDropTarget = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 6) {
                        if project.isPinned {
                            badge("Pinned", color: StarterTheme.purpleSoft)
                        }
                        if project.isWorkspace {
                            badge("Workspace", color: Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255))
                        }
                        if let projectType = project.projectType {
                            badge(projectType, color: Color(hex: ProjectTypeColors.color(for: projectType)))
                        }
                        if !project.pathExists {
                            badge("Missing", color: Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                        }
                    }
                    Spacer(minLength: 0)
                    Button(action: onTogglePin) {
                        Image(systemName: project.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 12))
                            .foregroundStyle(project.isPinned ? StarterTheme.purpleSoft : Color.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
                .frame(height: 28)
                .padding(.bottom, 12)

                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 22))
                        .foregroundStyle(StarterTheme.purpleSoft)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 10).fill(StarterTheme.violet.opacity(0.12)))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(ProjectDisplayLogic.displayName(for: project))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(viewMode == .list ? 1 : 2)
                        Text(metaLine)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.48))
                        if viewMode == .list {
                            Text(project.path)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.35))
                                .lineLimit(1)
                        }

                        if let summary {
                            HStack(spacing: 10) {
                                if let git = summary.git, git.isRepo {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.triangle.branch")
                                            .font(.system(size: 10))
                                        Text(git.branch ?? "detached")
                                        if git.hasChanges {
                                            Text("\(git.changeCount)")
                                                .padding(.horizontal, 5)
                                                .background(Capsule().fill(Color.orange.opacity(0.25)))
                                        }
                                    }
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.white.opacity(0.5))
                                }
                                if summary.noteCount > 0 {
                                    HStack(spacing: 4) {
                                        Image(systemName: "note.text")
                                        Text("\(summary.noteCount) \(summary.noteCount == 1 ? "note" : "notes")")
                                    }
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.white.opacity(0.5))
                                }
                                if summary.actionCount > 0 {
                                    HStack(spacing: 4) {
                                        Image(systemName: "bolt.fill")
                                        Text("\(summary.actionCount)")
                                    }
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.white.opacity(0.5))
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: viewMode == .list ? 96 : 184, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                StarterTheme.violet.opacity(isSelected ? 0.18 : 0.08),
                                Color.white.opacity(0.04),
                            ],
                            startPoint: .topTrailing,
                            endPoint: .bottomLeading
                        )
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isSelected ? 2 : 1)
            }
            .shadow(color: isFocused ? StarterTheme.violet.opacity(0.12) : .clear, radius: 0)
            .offset(y: isHovering ? -1 : 0)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { onOpen() })
        .onHover { isHovering = $0 }
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            guard let onDropFolder else { return false }
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.hasDirectoryPath
                else { return }
                Task { @MainActor in onDropFolder(url.path) }
            }
            return true
        }
    }

    private var metaLine: String {
        if project.isWorkspace {
            let count = project.workspace?.projectCount ?? 0
            return count == 1 ? "1 folder" : "\(count) folders"
        }
        if let lastOpened = project.lastOpenedAt, !lastOpened.isEmpty {
            return "Opened \(ProjectDateFormatting.formatOptional(lastOpened))"
        }
        return "Added \(ProjectDateFormatting.format(project.createdAt))"
    }

    private var borderColor: Color {
        if !project.pathExists { return Color.red.opacity(0.28) }
        if isSelected { return Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.65) }
        if isHovering { return Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.4) }
        return Color.white.opacity(0.08)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
    }
}

struct ProjectsFilterPanelView: View {
    let isOpen: Bool
    @Binding var searchQuery: String
    @Binding var filterKey: ProjectsFilterKey
    @Binding var sortKey: ProjectsSortKey
    @Binding var viewMode: ProjectsViewMode
    let resultCount: Int
    let onClose: () -> Void

    var body: some View {
        if isOpen {
            ZStack(alignment: .trailing) {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)

                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Filter projects")
                                .font(.system(size: 16, weight: .semibold))
                            Text("\(resultCount) \(resultCount == 1 ? "result" : "results")")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(20)
                    .overlay(alignment: .bottom) { Divider().opacity(0.15) }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            filterSection("Filter", options: ProjectsFilterKey.allCases.map(\.rawValue), selection: filterKey.rawValue) { raw in
                                if let value = ProjectsFilterKey(rawValue: raw) { filterKey = value }
                            }
                            filterSection("Sort", options: ProjectsSortKey.allCases.map(\.rawValue), selection: sortKey.rawValue) { raw in
                                if let value = ProjectsSortKey(rawValue: raw) { sortKey = value }
                            }
                            filterSection("View", options: ProjectsViewMode.allCases.map(\.rawValue), selection: viewMode.rawValue) { raw in
                                if let value = ProjectsViewMode(rawValue: raw) { viewMode = value }
                            }
                        }
                        .padding(20)
                    }
                }
                .frame(width: 320)
                .background(Color(red: 12 / 255, green: 12 / 255, blue: 12 / 255))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                }
            }
        }
    }

    private func filterSection(
        _ title: String,
        options: [String],
        selection: String,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.42))
            FlowLayout(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    Button {
                        onSelect(option)
                    } label: {
                        Text(label(for: option))
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(selection == option ? StarterTheme.violet.opacity(0.22) : Color.white.opacity(0.05))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func label(for raw: String) -> String {
        switch raw {
        case "lastOpened": "Last opened"
        case "grid": "Grid"
        case "list": "List"
        default: raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .unspecified)
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var frames: [CGRect] = []

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }

        return (CGSize(width: maxWidth, height: y + rowHeight), frames)
    }
}

struct ProjectDetailPanelView: View {
    let project: Project
    var isUpdating: Bool
    var isAddingToWorkspace: Bool
    var isRenamingWorkspace: Bool
    var isUpdatingDownloadFolder: Bool
    var isRemovingFromWorkspace: Bool
    let onClose: () -> Void
    let onOpen: () -> Void
    let onDelete: () -> Void
    let onReveal: () -> Void
    let onRenameProject: (String) async -> Void
    let onRenameWorkspace: (String) async -> Void
    let onAddFolderToWorkspace: () -> Void
    let onRemoveWorkspaceMember: (Int) -> Void
    let onAddDownloadFolder: () -> Void
    let onRemoveDownloadFolder: (String) -> Void

    @State private var name: String

    init(
        project: Project,
        isUpdating: Bool,
        isAddingToWorkspace: Bool,
        isRenamingWorkspace: Bool,
        isUpdatingDownloadFolder: Bool,
        isRemovingFromWorkspace: Bool,
        onClose: @escaping () -> Void,
        onOpen: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onReveal: @escaping () -> Void,
        onRenameProject: @escaping (String) async -> Void,
        onRenameWorkspace: @escaping (String) async -> Void,
        onAddFolderToWorkspace: @escaping () -> Void,
        onRemoveWorkspaceMember: @escaping (Int) -> Void,
        onAddDownloadFolder: @escaping () -> Void,
        onRemoveDownloadFolder: @escaping (String) -> Void
    ) {
        self.project = project
        self.isUpdating = isUpdating
        self.isAddingToWorkspace = isAddingToWorkspace
        self.isRenamingWorkspace = isRenamingWorkspace
        self.isUpdatingDownloadFolder = isUpdatingDownloadFolder
        self.isRemovingFromWorkspace = isRemovingFromWorkspace
        self.onClose = onClose
        self.onOpen = onOpen
        self.onDelete = onDelete
        self.onReveal = onReveal
        self.onRenameProject = onRenameProject
        self.onRenameWorkspace = onRenameWorkspace
        self.onAddFolderToWorkspace = onAddFolderToWorkspace
        self.onRemoveWorkspaceMember = onRemoveWorkspaceMember
        self.onAddDownloadFolder = onAddDownloadFolder
        self.onRemoveDownloadFolder = onRemoveDownloadFolder
        _name = State(initialValue: ProjectDisplayLogic.displayName(for: project))
    }

    private var primaryProjectId: Int {
        ProjectDisplayLogic.primaryProjectId(for: project)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture(perform: onClose)

            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(project.isWorkspace ? "Workspace details" : "Project details")
                            .font(.system(size: 11, weight: .semibold))
                            .textCase(.uppercase)
                            .foregroundStyle(Color.white.opacity(0.42))
                        Text(ProjectDisplayLogic.displayName(for: project))
                            .font(.system(size: 20, weight: .bold))
                    }
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                }
                .padding(20)
                .overlay(alignment: .bottom) { Divider().opacity(0.12) }

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(project.isWorkspace ? "WORKSPACE NAME" : "PROJECT NAME")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.42))
                            HStack {
                                TextField(project.isWorkspace ? "Name this workspace" : "Name this project", text: $name)
                                    .textFieldStyle(.plain)
                                    .padding(10)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
                                Button("Save") {
                                    Task {
                                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if project.isWorkspace, project.workspaceId != nil {
                                            await onRenameWorkspace(trimmed)
                                        } else {
                                            await onRenameProject(trimmed)
                                        }
                                    }
                                }
                                .disabled(isUpdating || isRenamingWorkspace || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("FOLDER PATH")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.42))
                            Text(project.path)
                                .font(.system(size: 12))
                                .foregroundStyle(project.pathExists ? Color.white.opacity(0.72) : Color.red.opacity(0.8))
                            if project.pathExists {
                                Button(action: onReveal) {
                                    Label("Show in Finder", systemImage: "arrow.up.forward.square")
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack {
                            metaItem("Created", ProjectDateFormatting.format(project.createdAt))
                            metaItem("Last opened", ProjectDateFormatting.formatOptional(project.lastOpenedAt))
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("DOWNLOAD FOLDERS")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.42))
                            if project.downloadFolderPaths.isEmpty {
                                Text("No folders selected")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.white.opacity(0.45))
                            } else {
                                ForEach(project.downloadFolderPaths, id: \.self) { folderPath in
                                    HStack {
                                        Text(URL(fileURLWithPath: folderPath).lastPathComponent)
                                            .lineLimit(1)
                                        Spacer()
                                        Button {
                                            onRemoveDownloadFolder(folderPath)
                                        } label: {
                                            Image(systemName: "xmark")
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isUpdatingDownloadFolder)
                                    }
                                    .font(.system(size: 12))
                                    .padding(10)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
                                }
                            }
                            Button(action: onAddDownloadFolder) {
                                Label("Add folder", systemImage: "folder.badge.plus")
                            }
                            .buttonStyle(.plain)
                            .disabled(isUpdatingDownloadFolder)
                        }

                        if project.isWorkspace, let members = project.workspace?.projects {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("WORKSPACE FOLDERS")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.42))
                                ForEach(members) { member in
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(member.name)
                                                .font(.system(size: 13, weight: .semibold))
                                            Text(member.path)
                                                .font(.system(size: 11))
                                                .foregroundStyle(Color.white.opacity(0.45))
                                                .lineLimit(2)
                                        }
                                        Spacer()
                                        if members.count > 1 {
                                            Button {
                                                onRemoveWorkspaceMember(member.id)
                                            } label: {
                                                Image(systemName: "xmark")
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(isRemovingFromWorkspace)
                                        }
                                    }
                                    .padding(10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(member.id == primaryProjectId ? StarterTheme.violet.opacity(0.12) : Color.white.opacity(0.04))
                                    )
                                }
                            }
                        }
                    }
                    .padding(20)
                }

                VStack(spacing: 10) {
                    Button(action: onOpen) {
                        Label(project.isWorkspace ? "Open workspace" : "Open project", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 10).fill(StarterTheme.violet))
                    }
                    .buttonStyle(.plain)

                    Button(action: onAddFolderToWorkspace) {
                        Label("Add folder to workspace", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .disabled(isAddingToWorkspace)

                    Button(action: onDelete) {
                        Label(project.isWorkspace ? "Remove workspace" : "Remove project", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .foregroundStyle(Color.red.opacity(0.85))
                            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.red.opacity(0.28)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
            .frame(width: 384)
            .background(Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255))
        }
        .onChange(of: project.id) { _, _ in
            name = ProjectDisplayLogic.displayName(for: project)
        }
    }

    private func metaItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.42))
            Text(value)
                .font(.system(size: 12))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DeleteProjectDialogView: View {
    let project: Project?
    var isDeleting: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        if let project {
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: onCancel)
                VStack(alignment: .leading, spacing: 16) {
                    Label(project.isWorkspace ? "Remove workspace?" : "Remove project?", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.orange)
                    Text(
                        project.isWorkspace
                            ? "\(ProjectDisplayLogic.displayName(for: project)) and its linked folders will be unlinked from WeBuildfy. Your files on disk stay untouched."
                            : "\(ProjectDisplayLogic.displayName(for: project)) will be removed from WeBuildfy. Your files on disk stay untouched."
                    )
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.58))
                    HStack {
                        Spacer()
                        Button("Cancel", action: onCancel)
                        Button(action: onConfirm) {
                            if isDeleting { ProgressView().controlSize(.small) }
                            else { Label("Remove", systemImage: "trash") }
                        }
                        .disabled(isDeleting)
                    }
                }
                .padding(20)
                .frame(width: 400)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)))
            }
        }
    }
}

struct ProjectsMainFooterView: View {
    let continueProject: Project?
    let onContinue: () -> Void

    var body: some View {
        if let continueProject, continueProject.lastOpenedAt != nil {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Pick up where you left off")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.42))
                    Button(action: onContinue) {
                        Label("Continue \(ProjectDisplayLogic.displayName(for: continueProject))", systemImage: "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(StarterTheme.purpleSoft)
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Divider().opacity(0.12) }
        }
    }
}

private extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255
        let g = Double((int >> 8) & 0xFF) / 255
        let b = Double(int & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}
