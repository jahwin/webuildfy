import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsCardRevealModifier: ViewModifier {
    let index: Int
    let isRevealed: Bool
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isRevealed ? 1 : 0)
            .offset(y: isRevealed ? 0 : 18)
            .scaleEffect(isRevealed ? 1 : 0.97)
            .animation(reduceMotion ? nil : StarterTheme.projectsCardReveal(index: index), value: isRevealed)
    }
}

extension View {
    func projectsCardReveal(index: Int, isRevealed: Bool, reduceMotion: Bool) -> some View {
        modifier(ProjectsCardRevealModifier(index: index, isRevealed: isRevealed, reduceMotion: reduceMotion))
    }
}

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

struct ProjectEmblem: View {
    let project: Project
    var size: CGFloat = 46

    private var cornerRadius: CGFloat { size * 0.28 }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(LinearGradient(colors: [accent.opacity(0.25), accent.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(accent.opacity(0.25), lineWidth: 1)
                }
            emblemContent
            if project.isWorkspace {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(4)
                    .background(Circle().fill(StarterTheme.cardBackground))
                    .offset(x: 4, y: 4)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var emblemContent: some View {
        if let imagePath = project.emblemImagePath,
           let nsImage = NSImage(contentsOfFile: imagePath) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            Text(String(ProjectDisplayLogic.displayName(for: project).prefix(1)).uppercased())
                .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                .foregroundStyle(accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var accent: Color { StarterTheme.purpleSoft }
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var isDropTarget = false

    private var accent: Color { StarterTheme.purpleSoft }
    private var displayName: String { ProjectDisplayLogic.displayName(for: project) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onSelect) {
                Group {
                    if viewMode == .grid { gridContent }
                    else { listContent }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded { onOpen() })
            .accessibilityLabel("\(displayName), \(project.isWorkspace ? "workspace" : "project")")
            .accessibilityHint("Show project details")

            Button(action: onTogglePin) {
                Image(systemName: project.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(project.isPinned ? accent : Color.white.opacity(isHovering ? 0.75 : 0.35))
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(project.isPinned ? 0.08 : 0.03)))
            }
            .buttonStyle(.plain)
            .help(project.isPinned ? "Unpin project" : "Pin project")
            .accessibilityLabel(project.isPinned ? "Unpin \(displayName)" : "Pin \(displayName)")
            .padding(16)
        }
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(StarterTheme.cardBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.white.opacity(isHovering ? 0.025 : 0))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [accent.opacity(isSelected ? 0.12 : 0.045), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isDropTarget || isSelected ? accent.opacity(0.65) : Color.white.opacity(isHovering ? 0.18 : 0.09), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 18).fill(StarterTheme.cardBackground.opacity(0.96))
                    .overlay {
                        Label("Add to workspace", systemImage: "folder.badge.plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(isHovering ? 0.24 : 0), radius: 16, y: 6)
        .offset(y: isHovering && !reduceMotion ? -2 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovering)
        .onHover { isHovering = $0 }
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            guard let onDropFolder, let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.hasDirectoryPath else { return }
                Task { @MainActor in onDropFolder(url.path) }
            }
            return true
        }
    }

    private var gridContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ProjectEmblem(project: project)
                VStack(alignment: .leading, spacing: 4) {
                    Text(project.projectType ?? "Local project")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.70))
                    Text(project.isWorkspace ? "Workspace · \(project.workspace?.projectCount ?? 0) folders" : "Project")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.42))
                }
                .lineLimit(1)
                .padding(.trailing, 26)
            }
            .padding(.bottom, 20)

            Text(displayName)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
                .lineLimit(1)
                .help(displayName)
            Text(project.path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.40))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.top, 6)
                .help(project.path)

            projectStats
                .padding(.top, 18)
                .padding(.bottom, 16)
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
            HStack(spacing: 8) {
                Image(systemName: project.pathExists ? "clock" : "exclamationmark.circle")
                    .font(.system(size: 10))
                Text(project.pathExists ? activityLabel : "Folder unavailable")
                    .font(.system(size: 10))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovering ? accent : Color.white.opacity(0.35))
            }
            .foregroundStyle(project.pathExists ? Color.white.opacity(0.47) : StarterTheme.errorText)
            .padding(.top, 13)
        }
    }

    private var listContent: some View {
        HStack(spacing: 16) {
            ProjectEmblem(project: project)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(displayName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white.opacity(0.94))
                    Text(project.projectType ?? (project.isWorkspace ? "Workspace" : "Project"))
                        .font(.system(size: 10)).foregroundStyle(accent)
                }
                .lineLimit(1)
                Text(project.path).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.45)).lineLimit(1).truncationMode(.middle)
                projectStats
            }
            Spacer(minLength: 8)
            Text(project.pathExists ? activityLabel : "Folder unavailable")
                .font(.system(size: 11))
                .foregroundStyle(project.pathExists ? Color.white.opacity(0.45) : StarterTheme.errorText)
                .lineLimit(1)
                .frame(maxWidth: 190, alignment: .trailing)
                .padding(.trailing, 36)
        }
    }

    private var projectStats: some View {
        HStack(spacing: 12) {
            if let git = summary?.git, git.isRepo {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(git.branch ?? "detached").lineLimit(1).truncationMode(.middle)
                    if git.hasChanges {
                        Text("\(git.changeCount)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(StarterTheme.purpleSoft)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(StarterTheme.violet.opacity(0.18)))
                    }
                }
                .layoutPriority(-1)
                .help("Branch: \(git.branch ?? "detached") · \(git.changeCount) changes")
            } else {
                Label(project.isWorkspace ? "Workspace" : "Local folder", systemImage: "folder")
                    .lineLimit(1).layoutPriority(-1)
            }
            Spacer(minLength: 0)
            if let summary, summary.noteCount > 0 {
                Label("\(summary.noteCount)", systemImage: "note.text")
                    .help("\(summary.noteCount) notes")
                    .accessibilityLabel("\(summary.noteCount) notes")
            }
            if let summary, summary.actionCount > 0 {
                Label("\(summary.actionCount)", systemImage: "bolt")
                    .help("\(summary.actionCount) actions")
                    .accessibilityLabel("\(summary.actionCount) actions")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Color.white.opacity(0.60))
        .frame(height: 20)
    }

    private var activityLabel: String {
        if let lastOpened = project.lastOpenedAt, !lastOpened.isEmpty {
            return "Opened \(ProjectDateFormatting.format(lastOpened))"
        }
        return "Added \(ProjectDateFormatting.format(project.createdAt))"
    }
}

private struct ProjectDetailButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Color.white.opacity(0.8))
            .padding(.horizontal, 14)
            .frame(height: prominent ? 44 : 34)
            .background {
                RoundedRectangle(cornerRadius: prominent ? 12 : 9, style: .continuous)
                    .fill(prominent ? StarterTheme.violet : Color.white.opacity(0.055))
                    .overlay {
                        RoundedRectangle(cornerRadius: prominent ? 12 : 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(prominent ? 0.18 : 0.08), lineWidth: 1)
                    }
            }
            .opacity(configuration.isPressed ? 0.7 : 1)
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

    private var accent: Color { StarterTheme.purpleSoft }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool {
        !isUpdating && !isRenamingWorkspace && !trimmedName.isEmpty
            && trimmedName != ProjectDisplayLogic.displayName(for: project)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                Color.black.opacity(0.38)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)
                    .transition(.opacity)

                VStack(spacing: 0) {
                    panelHeader
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            identitySection
                            locationSection
                            workspaceSection
                            downloadsSection
                            HStack(spacing: 16) {
                                metaItem("Created", ProjectDateFormatting.format(project.createdAt))
                                metaItem("Last opened", ProjectDateFormatting.formatOptional(project.lastOpenedAt))
                            }
                            .padding(.top, 2)
                        }
                        .padding(24)
                    }
                    panelFooter
                }
                .frame(width: min(460, max(0, geometry.size.width - 32)))
                .frame(maxHeight: .infinity)
                .background(StarterTheme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.45), radius: 30, x: -8, y: 8)
                .padding(12)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .foregroundStyle(Color.white.opacity(0.9))
        .onExitCommand(perform: onClose)
        .onChange(of: project.id) { _, _ in
            name = ProjectDisplayLogic.displayName(for: project)
        }
    }

    private var panelHeader: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Label(project.isWorkspace ? "Workspace overview" : "Project overview", systemImage: "square.grid.2x2")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("Close details (Esc)")
                .accessibilityLabel("Close project details")
            }
            HStack(alignment: .center, spacing: 16) {
                ProjectEmblem(project: project, size: 58)
                VStack(alignment: .leading, spacing: 7) {
                    Text(ProjectDisplayLogic.displayName(for: project))
                        .font(.system(size: 24, weight: .semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        Text(project.projectType ?? (project.isWorkspace ? "Workspace" : "Local project"))
                            .foregroundStyle(accent)
                        if project.isPinned {
                            Image(systemName: "pin.fill").font(.system(size: 9))
                            Text("Pinned")
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                }
                Spacer(minLength: 0)
            }
            if !project.pathExists {
                Label("This folder could not be found on your Mac.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(StarterTheme.errorText)
            }
        }
        .padding(24)
        .background {
            LinearGradient(colors: [accent.opacity(0.09), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(project.isWorkspace ? "Workspace name" : "Project name", icon: "pencil.line")
            HStack(spacing: 8) {
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.20)))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
                    .onSubmit { saveName() }
                    .accessibilityLabel(project.isWorkspace ? "Workspace name" : "Project name")
                Button(action: saveName) {
                    if isUpdating || isRenamingWorkspace { ProgressView().controlSize(.small).frame(width: 30) }
                    else { Text("Save") }
                }
                .buttonStyle(ProjectDetailButtonStyle())
                .disabled(!canSave)
                .opacity(canSave || isUpdating || isRenamingWorkspace ? 1 : 0.4)
            }
        }
    }

    private var locationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Location", icon: "folder")
            VStack(alignment: .leading, spacing: 14) {
                Text(project.path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(project.pathExists ? Color.white.opacity(0.65) : StarterTheme.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if project.pathExists {
                    Button(action: onReveal) {
                        Label("Show in Finder", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(ProjectDetailButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(sectionBackground)
        }
    }

    private var workspaceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Workspace folders", icon: "square.stack.3d.up")
                Spacer()
                if project.isWorkspace {
                    Text("\(project.workspace?.projectCount ?? 0)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(accent.opacity(0.10)))
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if project.isWorkspace, let members = project.workspace?.projects {
                    ForEach(members) { member in
                        folderRow(name: member.name, path: member.path, isPrimary: member.id == primaryProjectId,
                                  canRemove: members.count > 1, isBusy: isRemovingFromWorkspace) {
                            onRemoveWorkspaceMember(member.id)
                        }
                    }
                } else {
                    Text("Bring related folders together in one workspace.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: onAddFolderToWorkspace) {
                    Label(isAddingToWorkspace ? "Adding folder…" : "Add folder to workspace", systemImage: "plus")
                }
                .buttonStyle(ProjectDetailButtonStyle())
                .disabled(isAddingToWorkspace)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(sectionBackground)
        }
    }

    private var downloadsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Download folders", icon: "arrow.down.to.line")
            VStack(alignment: .leading, spacing: 12) {
                if project.downloadFolderPaths.isEmpty {
                    Text("No download folders added yet.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.48))
                } else {
                    ForEach(project.downloadFolderPaths, id: \.self) { path in
                        folderRow(name: URL(fileURLWithPath: path).lastPathComponent, path: path,
                                  isPrimary: false, canRemove: true, isBusy: isUpdatingDownloadFolder) {
                            onRemoveDownloadFolder(path)
                        }
                    }
                }
                Button(action: onAddDownloadFolder) {
                    Label(isUpdatingDownloadFolder ? "Updating folders…" : "Add download folder", systemImage: "plus")
                }
                .buttonStyle(ProjectDetailButtonStyle())
                .disabled(isUpdatingDownloadFolder)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(sectionBackground)
        }
    }

    private var panelFooter: some View {
        VStack(spacing: 14) {
            Button(action: onOpen) {
                HStack {
                    Image(systemName: "arrow.up.right.square")
                    Text(project.isWorkspace ? "Open workspace" : "Open project")
                    Spacer()
                    Image(systemName: "arrow.right")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ProjectDetailButtonStyle(prominent: true))
            Button(action: onDelete) {
                Label(project.isWorkspace ? "Remove workspace" : "Remove project", systemImage: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(StarterTheme.errorText.opacity(0.8))
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .background(Color.black.opacity(0.12))
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }

    private var sectionBackground: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(Color.white.opacity(0.025))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.065), lineWidth: 1))
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.75))
    }

    private func folderRow(name: String, path: String, isPrimary: Bool, canRemove: Bool, isBusy: Bool, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(accent)
                .frame(width: 28, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if isPrimary {
                        Text("Primary").font(.system(size: 9, weight: .medium)).foregroundStyle(accent)
                    }
                }
                Text(path).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.4)).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if canRemove {
                Button(action: onRemove) {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.4))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .help("Remove \(name)")
                .accessibilityLabel("Remove folder \(name)")
            }
        }
        .help(path)
    }

    private func metaItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.4))
            Text(value).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func saveName() {
        guard canSave else { return }
        Task {
            if project.isWorkspace, project.workspaceId != nil {
                await onRenameWorkspace(trimmedName)
            } else {
                await onRenameProject(trimmedName)
            }
        }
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

    @State private var isContinueHovering = false

    private static let footerBackground = Color(red: 7 / 255, green: 7 / 255, blue: 7 / 255)
    private static let continueText = Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255)

    var body: some View {
        if let continueProject, continueProject.lastOpenedAt != nil {
            HStack(spacing: 16) {
                Spacer(minLength: 0)
                Text("Pick up where you left off")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.42))
                continueButton(for: continueProject)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(minHeight: 60)
            .background {
                LinearGradient(
                    colors: [Self.footerBackground.opacity(0.94), Self.footerBackground],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
            }
        }
    }

    private func continueButton(for project: Project) -> some View {
        Button(action: onContinue) {
            HStack(spacing: 8) {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("Continue \(ProjectDisplayLogic.displayName(for: project))")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Self.continueText)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background {
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                StarterTheme.violet.opacity(isContinueHovering ? 0.38 : 0.28),
                                StarterTheme.indigo.opacity(isContinueHovering ? 0.28 : 0.18),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(
                                Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255)
                                    .opacity(isContinueHovering ? 0.55 : 0.35),
                                lineWidth: 1
                            )
                    }
            }
            .shadow(
                color: isContinueHovering ? StarterTheme.violet.opacity(0.65) : .clear,
                radius: 12,
                y: 4
            )
            .offset(y: isContinueHovering ? -1 : 0)
        }
        .buttonStyle(.plain)
        .onHover { isContinueHovering = $0 }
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
