import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsPageView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let spaceId: Int

    @State private var viewModel: ProjectsViewModel
    @State private var selectedProjectId: Int?
    @State private var deleteTargetId: Int?
    @State private var searchQuery = ""
    @State private var filterKey = ProjectsPagePreferences.filterKey
    @State private var sortKey = ProjectsPagePreferences.sortKey
    @State private var viewMode = ProjectsPagePreferences.viewMode
    @State private var focusedIndex = 0
    @State private var isFilterPanelOpen = false
    @State private var isDragging = false
    @State private var projectGridRevealed = false

    init(spaceId: Int) {
        self.spaceId = spaceId
        _viewModel = State(initialValue: ProjectsViewModel(spaceId: spaceId))
    }

    private var filteredProjects: [Project] {
        let filtered = ProjectFiltering.filter(
            viewModel.displayProjects,
            query: searchQuery,
            filter: filterKey
        )
        return ProjectFiltering.sort(filtered, sortKey: sortKey)
    }

    private var selectedProject: Project? {
        viewModel.project(forSelectionId: selectedProjectId)
    }

    private var deleteTargetProject: Project? {
        viewModel.project(forSelectionId: deleteTargetId)
    }

    private var pageIsLoading: Bool {
        (viewModel.isLoading || viewModel.isSpaceLoading) && viewModel.displayProjects.isEmpty
    }
    private var pageError: String? { viewModel.spaceError ?? viewModel.error }
    private var showEmptyState: Bool { !pageIsLoading && viewModel.displayProjects.isEmpty }
    private var showNoResults: Bool { !pageIsLoading && !viewModel.displayProjects.isEmpty && filteredProjects.isEmpty }

    private var filtersAreActive: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || filterKey != .all
            || sortKey != .lastOpened
            || viewMode != .grid
    }

    var body: some View {
        ZStack {
            HStack(alignment: .top, spacing: 0) {
                AppSidebarView(activeItem: .projects) { item in
                    switch item {
                    case .projects: break
                    case .spaces: appState.navigate(to: .spaces)
                    case .settings:
                        appState.navigate(to: .settings)
                    }
                } footer: {
                    ProjectsSidebarAddButton(isAdding: viewModel.isAdding) {
                        Task { await handleAddProject(openAfterCreate: true) }
                    }
                }

                VStack(spacing: 0) {
                    projectsHeader

                    ZStack(alignment: .topLeading) {
                        ScrollView {
                            contentArea
                                .padding(24)
                        }
                        .onDrop(of: [.fileURL], isTargeted: $isDragging) { providers in
                            handleDrop(providers: providers)
                        }

                        if isDragging {
                            dropOverlay
                        }
                    }

                    ProjectsMainFooterView(
                        continueProject: ProjectFiltering.mostRecentlyOpened(in: viewModel.spaceProjects),
                        onContinue: {
                            if let project = ProjectFiltering.mostRecentlyOpened(in: viewModel.spaceProjects) {
                                Task { await openProject(project.id) }
                            }
                        }
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                ZStack {
                    StarterTheme.background
                    RadialGradient(
                        colors: [StarterTheme.violet.opacity(0.08), .clear],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: 420
                    )
                }
            }

            ProjectsFilterPanelView(
                isOpen: isFilterPanelOpen,
                searchQuery: $searchQuery,
                filterKey: $filterKey,
                sortKey: $sortKey,
                viewMode: $viewMode,
                resultCount: filteredProjects.count,
                onClose: { isFilterPanelOpen = false }
            )

            if let selectedProject {
                ProjectDetailPanelView(
                    project: selectedProject,
                    isUpdating: viewModel.isUpdatingProject,
                    isAddingToWorkspace: viewModel.isAddingToWorkspace,
                    isRenamingWorkspace: viewModel.isRenamingWorkspace,
                    isUpdatingDownloadFolder: viewModel.isUpdatingDownloadFolder,
                    isRemovingFromWorkspace: viewModel.isRemovingFromWorkspace,
                    onClose: { selectedProjectId = nil },
                    onOpen: {
                        Task { await openProject(ProjectDisplayLogic.primaryProjectId(for: selectedProject)) }
                    },
                    onDelete: { deleteTargetId = selectedProject.id },
                    onReveal: { viewModel.revealProject(selectedProject) },
                    onRenameProject: { name in
                        _ = await viewModel.renameProject(id: selectedProject.id, displayName: name)
                        appState.notifyProjectsDidChange()
                    },
                    onRenameWorkspace: { name in
                        guard let workspaceId = selectedProject.workspaceId else { return }
                        _ = await viewModel.renameWorkspace(workspaceId: workspaceId, name: name)
                        appState.notifyProjectsDidChange()
                    },
                    onAddFolderToWorkspace: {
                        Task {
                            if let primaryId = await viewModel.addFolderToWorkspace(projectId: selectedProject.id) {
                                selectedProjectId = primaryId
                                appState.notifyProjectsDidChange()
                                appState.notifySpacesDidChange()
                            }
                        }
                    },
                    onRemoveWorkspaceMember: { memberId in
                        guard let workspaceId = selectedProject.workspaceId else { return }
                        Task {
                            if await viewModel.removeFolderFromWorkspace(workspaceId: workspaceId, memberProjectId: memberId) {
                                appState.notifyProjectsDidChange()
                                appState.notifySpacesDidChange()
                            }
                        }
                    },
                    onAddDownloadFolder: {
                        Task {
                            if await viewModel.addDownloadFolder(projectId: selectedProject.id) {
                                appState.notifyProjectsDidChange()
                            }
                        }
                    },
                    onRemoveDownloadFolder: { folderPath in
                        Task {
                            if await viewModel.removeDownloadFolder(projectId: selectedProject.id, folderPath: folderPath) {
                                appState.notifyProjectsDidChange()
                            }
                        }
                    }
                )
            }

            DeleteProjectDialogView(
                project: deleteTargetProject,
                isDeleting: viewModel.isDeleting,
                onCancel: { deleteTargetId = nil },
                onConfirm: {
                    guard let deleteTargetId else { return }
                    Task {
                        if await viewModel.deleteProject(id: deleteTargetId) {
                            self.deleteTargetId = nil
                            if selectedProjectId == deleteTargetId {
                                selectedProjectId = nil
                            }
                            appState.notifyProjectsDidChange()
                            appState.notifySpacesDidChange()
                        }
                    }
                }
            )
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: selectedProjectId)
        .uiModalSounds(isPresented: deleteTargetId != nil)
        .onChange(of: viewMode) { _, newValue in ProjectsPagePreferences.viewMode = newValue }
        .onChange(of: sortKey) { _, newValue in ProjectsPagePreferences.sortKey = newValue }
        .onChange(of: filterKey) { _, newValue in ProjectsPagePreferences.filterKey = newValue }
        .onChange(of: filteredProjects.count) { _, count in
            if focusedIndex >= count {
                focusedIndex = max(0, count - 1)
            }
        }
        .task(id: appState.databaseStatus) {
            await syncDatabaseAndRefresh()
        }
        .task(id: appState.projectsDataVersion) {
            await refreshIfReady()
        }
        .task(id: filteredProjects.map(\.id)) {
            await viewModel.loadSummaries(for: filteredProjects.map(\.id))
        }
        .onChange(of: viewModel.displayProjects.map(\.id)) { _, _ in
            playProjectGridReveal()
        }
        .onChange(of: pageIsLoading) { wasLoading, isLoadingNow in
            if wasLoading && !isLoadingNow {
                playProjectGridReveal()
            }
        }
    }

    private var projectsHeader: some View {
        HStack(spacing: 12) {
            Button {
                appState.navigate(to: .starter)
            } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
            }
            .buttonStyle(.plain)

            spaceTitleIcon

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.space?.name ?? "Loading space...")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text("Projects")
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(0.6)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.white.opacity(0.38))
            }

            Spacer(minLength: 0)

            if !showEmptyState {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(Color.white.opacity(0.4))
                        TextField("Search projects...", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                        if !searchQuery.isEmpty {
                            Button { searchQuery = "" } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: 320, minHeight: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.04))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    )

                    AppPageIconButton(systemImage: "slider.horizontal.3") {
                        isFilterPanelOpen = true
                    }
                    .overlay(alignment: .topTrailing) {
                        if filtersAreActive {
                            Circle()
                                .fill(StarterTheme.purpleSoft)
                                .frame(width: 7, height: 7)
                                .offset(x: -4, y: 4)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 52)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var spaceTitleIcon: some View {
        Group {
            if let imagePath = viewModel.space?.imagePath,
               FileManager.default.fileExists(atPath: imagePath),
               let nsImage = NSImage(contentsOfFile: imagePath) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "square.3.layers.3d")
                    .foregroundStyle(StarterTheme.purpleSoft)
            }
        }
        .frame(width: 32, height: 32)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        )
    }

    @ViewBuilder
    private var contentArea: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let pageError {
                ProjectsErrorBannerView(message: pageError)
            }

            if pageIsLoading {
                ProjectsLoadingStateView()
            } else if showEmptyState {
                ProjectsEmptyStateView(isAdding: viewModel.isAdding) {
                    Task { await handleAddProject(openAfterCreate: false) }
                }
            } else if showNoResults {
                VStack(spacing: 8) {
                    Text("No matches")
                        .font(.system(size: 18, weight: .semibold))
                    Text("Try a different search term or filter.")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, minHeight: 256)
            } else {
                LazyVGrid(
                    columns: viewMode == .grid
                        ? [GridItem(.adaptive(minimum: 280, maximum: 380), spacing: 18)]
                        : [GridItem(.flexible())],
                    alignment: .leading,
                    spacing: 18
                ) {
                    ForEach(Array(filteredProjects.enumerated()), id: \.element.id) { index, project in
                        ProjectsPageProjectCard(
                            project: project,
                            summary: viewModel.summaries[project.id],
                            isSelected: selectedProjectId == project.id,
                            isFocused: index == focusedIndex,
                            viewMode: viewMode,
                            onSelect: {
                                selectedProjectId = project.id
                                focusedIndex = index
                            },
                            onOpen: { Task { await openProject(project.id) } },
                            onTogglePin: {
                                Task {
                                    await viewModel.togglePin(id: project.id, isPinned: !project.isPinned)
                                    appState.notifyProjectsDidChange()
                                }
                            },
                            onDropFolder: { path in
                                Task {
                                    if let primaryId = await viewModel.addFolderToWorkspace(
                                        projectId: project.id,
                                        folder: (name: URL(fileURLWithPath: path).lastPathComponent, path: path)
                                    ) {
                                        selectedProjectId = primaryId
                                        appState.notifyProjectsDidChange()
                                        appState.notifySpacesDidChange()
                                    }
                                }
                            }
                        )
                        .projectsCardReveal(
                            index: index,
                            isRevealed: projectGridRevealed,
                            reduceMotion: reduceMotion
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dropOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(StarterTheme.purpleSoft.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.82)))
            VStack(spacing: 6) {
                Text("Drop a folder to add it as a project")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255))
                Text("Or drop onto a card to add it to that workspace")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .padding(24)
        .allowsHitTesting(false)
    }

    @MainActor
    private func playProjectGridReveal() {
        projectGridRevealed = false
        guard !viewModel.displayProjects.isEmpty else { return }
        if reduceMotion {
            projectGridRevealed = true
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(20))
            projectGridRevealed = true
        }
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
            if viewModel.space == nil, viewModel.spaceError != nil {
                appState.navigate(to: .starter)
            }
        }
    }

    @MainActor
    private func refreshIfReady() async {
        if case .ready(let path) = appState.databaseStatus {
            viewModel.setDatabaseURL(URL(fileURLWithPath: path))
            await viewModel.refresh()
        }
    }

    @MainActor
    private func handleAddProject(openAfterCreate: Bool) async {
        if let project = await viewModel.addProject() {
            appState.notifyProjectsDidChange()
            appState.notifySpacesDidChange()
            if openAfterCreate {
                await openProject(project.id)
            }
        }
    }

    @MainActor
    private func openProject(_ projectId: Int) async {
        await viewModel.openProject(id: projectId)
        appState.notifyProjectsDidChange()
        appState.navigate(to: .projectTalk(projectId: projectId))
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  url.hasDirectoryPath
            else { return }

            Task { @MainActor in
                if let project = await viewModel.addProject(from: url.path) {
                    appState.notifyProjectsDidChange()
                    appState.notifySpacesDidChange()
                    await openProject(project.id)
                }
            }
        }
        return true
    }
}
