import SwiftUI

struct SpacesPageView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel = SpacesViewModel()
    @State private var selectedSpaceId: Int?
    @State private var isCreateDialogOpen = false
    @State private var deleteTargetId: Int?

    private var selectedSpace: Space? {
        guard let selectedSpaceId else { return nil }
        return viewModel.spaces.first { $0.id == selectedSpaceId }
    }

    private var deleteTargetSpace: Space? {
        guard let deleteTargetId else { return nil }
        return viewModel.spaces.first { $0.id == deleteTargetId }
    }

    private var showEmptyState: Bool {
        !viewModel.isLoading && viewModel.spaces.isEmpty
    }

    var body: some View {
        ZStack {
            HStack(alignment: .top, spacing: 0) {
                AppSidebarView(activeItem: .spaces) { item in
                    switch item {
                    case .projects:
                        appState.navigate(to: .starter)
                    case .spaces:
                        break
                    case .settings:
                        appState.navigate(to: .settings)
                    }
                } footer: {
                    SpacesSidebarCreateButton(isCreating: viewModel.isCreating) {
                        isCreateDialogOpen = true
                    }
                }

                VStack(spacing: 0) {
                    AppPageShellHeader(title: "Spaces") {
                        if !showEmptyState {
                            HStack(spacing: 8) {
                                Text("\(viewModel.spaces.count) \(viewModel.spaces.count == 1 ? "space" : "spaces")")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.white.opacity(0.45))

                                AppPageIconButton(
                                    systemImage: "plus",
                                    isLoading: viewModel.isCreating,
                                    isDisabled: viewModel.isCreating
                                ) {
                                    isCreateDialogOpen = true
                                }
                            }
                        }
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let error = viewModel.error {
                                ProjectsErrorBannerView(message: error)
                            }

                            if viewModel.isLoading {
                                ProjectsLoadingStateView()
                            } else if showEmptyState {
                                SpacesEmptyStateView(isCreating: viewModel.isCreating) {
                                    isCreateDialogOpen = true
                                }
                            } else {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 224), spacing: 14)],
                                    spacing: 14
                                ) {
                                    ForEach(viewModel.spaces) { space in
                                        SpacesManageCard(
                                            space: space,
                                            isSelected: selectedSpaceId == space.id
                                        ) {
                                            selectedSpaceId = space.id
                                        }
                                    }
                                }
                            }
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                ZStack {
                    RadialGradient(
                        colors: [StarterTheme.violet.opacity(0.08), .clear],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: 420
                    )
                    StarterTheme.background
                }
            }

            CreateSpaceDialogView(
                isPresented: isCreateDialogOpen,
                isSubmitting: viewModel.isCreating,
                onClose: { isCreateDialogOpen = false },
                onSubmit: { name, imagePath in
                    if let created = await viewModel.createSpace(name: name, imagePath: imagePath) {
                        isCreateDialogOpen = false
                        selectedSpaceId = created.id
                        appState.notifySpacesDidChange()
                    }
                },
                onSelectImage: { SpaceImagePicker.pickImagePath() }
            )

            if let selectedSpace {
                SpaceDetailPanelView(
                    space: selectedSpace,
                    displayProjects: viewModel.displayProjects,
                    isUpdating: viewModel.isUpdating,
                    isAssigning: viewModel.isAssigning,
                    onClose: { selectedSpaceId = nil },
                    onUpdateName: { name in
                        _ = await viewModel.updateSpace(spaceId: selectedSpace.id, name: name)
                        appState.notifySpacesDidChange()
                    },
                    onChooseImage: {
                        guard let path = SpaceImagePicker.pickImagePath() else { return }
                        _ = await viewModel.updateSpace(spaceId: selectedSpace.id, imagePath: path)
                        appState.notifySpacesDidChange()
                    },
                    onRemoveImage: {
                        _ = await viewModel.updateSpace(spaceId: selectedSpace.id, removeImage: true)
                        appState.notifySpacesDidChange()
                    },
                    onDelete: {
                        deleteTargetId = selectedSpace.id
                    },
                    onAssign: { projectId in
                        _ = await viewModel.assignProject(projectId: projectId, spaceId: selectedSpace.id)
                        appState.notifySpacesDidChange()
                    },
                    onRemove: { projectId in
                        _ = await viewModel.assignProject(projectId: projectId, spaceId: nil)
                        appState.notifySpacesDidChange()
                    }
                )
            }

            DeleteSpaceDialogView(
                space: deleteTargetSpace,
                isDeleting: viewModel.isDeleting,
                onCancel: { deleteTargetId = nil },
                onConfirm: {
                    guard let deleteTargetId else { return }
                    Task {
                        if await viewModel.deleteSpace(spaceId: deleteTargetId) {
                            self.deleteTargetId = nil
                            if selectedSpaceId == deleteTargetId {
                                selectedSpaceId = nil
                            }
                            appState.notifySpacesDidChange()
                        }
                    }
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .uiModalSounds(isPresented: isCreateDialogOpen)
        .uiModalSounds(isPresented: deleteTargetId != nil)
        .task(id: appState.databaseStatus) {
            await syncDatabaseAndRefresh()
        }
        .task(id: appState.spacesDataVersion) {
            await refreshIfReady()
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
        }
    }

    @MainActor
    private func refreshIfReady() async {
        if case .ready(let path) = appState.databaseStatus {
            viewModel.setDatabaseURL(URL(fileURLWithPath: path))
            await viewModel.refresh()
        }
    }
}

#Preview {
    SpacesPageView()
        .environment(AppState(databaseStatus: .ready(path: "/tmp/preview.db")))
}
