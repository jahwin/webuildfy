import Foundation
import Observation

@MainActor
@Observable
final class ProjectsViewModel {
    var space: Space?
    var projects: [Project] = []
    var summaries: [Int: ProjectSummary] = [:]
    var spaceError: String?
    var error: String?
    var isSpaceLoading = true
    var isLoading = true
    var isAdding = false
    var isUpdatingProject = false
    var isAddingToWorkspace = false
    var isRenamingWorkspace = false
    var isUpdatingDownloadFolder = false
    var isRemovingFromWorkspace = false
    var isDeleting = false

    private var databaseURL: URL?
    private let spaceId: Int
    private var iconSyncToken = 0

    init(spaceId: Int) {
        self.spaceId = spaceId
    }

    func setDatabaseURL(_ url: URL?) {
        databaseURL = url
    }

    func refresh() async {
        guard let databaseURL else {
            isLoading = false
            isSpaceLoading = false
            error = "Database is not ready."
            return
        }

        let showBlockingLoader = projects.isEmpty
        if showBlockingLoader {
            isLoading = true
            isSpaceLoading = true
        }
        error = nil
        spaceError = nil

        let url = databaseURL
        let targetSpaceId = spaceId

        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                RefreshPayload(
                    space: try SpaceStore.fetchById(databaseURL: url, id: targetSpaceId),
                    projects: try ProjectStore.fetchAll(databaseURL: url, backfillTypes: true)
                )
            }.value

            if let loadedSpace = payload.space {
                space = loadedSpace
            } else {
                spaceError = "Space not found."
                space = nil
            }
            isSpaceLoading = false
            projects = payload.projects
        } catch {
            self.error = error.localizedDescription
            projects = []
            summaries = [:]
            isSpaceLoading = false
        }

        isLoading = false
        syncProjectIconsInBackground()
    }

    func syncProjectIconsInBackground() {
        guard let databaseURL else { return }

        iconSyncToken += 1
        let token = iconSyncToken

        let states = displayProjects.map {
            ProjectIconService.ProjectIconState(
                projectId: $0.id,
                folderPath: $0.path,
                iconPath: $0.iconPath,
                iconSourcePath: $0.iconSourcePath,
                iconSourceMtime: $0.iconSourceMtime,
                iconDeepScanRootMtime: $0.iconDeepScanRootMtime
            )
        }
        guard !states.isEmpty else { return }

        let url = databaseURL

        Task.detached(priority: .utility) {
            if let quickUpdates = try? ProjectIconService.syncQuick(databaseURL: url, projects: states),
               !quickUpdates.isEmpty {
                await MainActor.run { [weak self] in
                    guard let self, token == self.iconSyncToken else { return }
                    self.applyIconUpdates(quickUpdates)
                }
            }

            let latestStates = await MainActor.run { [weak self] () -> [ProjectIconService.ProjectIconState] in
                guard let self, token == self.iconSyncToken else { return [] }
                return self.displayProjects.map {
                    ProjectIconService.ProjectIconState(
                        projectId: $0.id,
                        folderPath: $0.path,
                        iconPath: $0.iconPath,
                        iconSourcePath: $0.iconSourcePath,
                        iconSourceMtime: $0.iconSourceMtime,
                        iconDeepScanRootMtime: $0.iconDeepScanRootMtime
                    )
                }
            }
            guard !latestStates.isEmpty else { return }

            guard let deepUpdates = try? ProjectIconService.syncDeepScan(databaseURL: url, projects: latestStates),
                  !deepUpdates.isEmpty
            else { return }

            await MainActor.run { [weak self] in
                guard let self, token == self.iconSyncToken else { return }
                self.applyIconUpdates(deepUpdates)
            }
        }
    }

    private func applyIconUpdates(_ updates: [ProjectIconService.IconUpdate]) {
        let byId = Dictionary(uniqueKeysWithValues: updates.map { ($0.projectId, $0) })
        projects = projects.map { project in
            guard let update = byId[project.id] else { return project }
            return project.applyingIconUpdate(update)
        }
    }

    func loadSummaries(for projectIds: [Int]) async {
        guard let databaseURL, !projectIds.isEmpty else {
            if projectIds.isEmpty {
                summaries = [:]
            }
            return
        }

        let url = databaseURL
        let ids = projectIds

        do {
            let loaded = try await Task.detached(priority: .utility) {
                try ProjectSummaryService.fetchSummaries(databaseURL: url, projectIds: ids)
            }.value
            var map = summaries
            for summary in loaded {
                map[summary.projectId] = summary
            }
            summaries = map
        } catch {
            // Keep existing summary chips; git/note stats are optional polish.
        }
    }

    private struct RefreshPayload: Sendable {
        var space: Space?
        var projects: [Project]
    }

    var spaceProjects: [Project] {
        projects.filter { $0.spaceId == spaceId }
    }

    var displayProjects: [Project] {
        ProjectDisplayLogic.displayProjects(spaceProjects)
    }

    func project(forSelectionId id: Int?) -> Project? {
        guard let id else { return nil }
        guard let project = ProjectDisplayLogic.findProject(by: id, in: projects) else { return nil }
        let primaryId = ProjectDisplayLogic.primaryProjectId(for: project)
        return ProjectDisplayLogic.findProject(by: primaryId, in: projects) ?? project
    }

    func addProject() async -> Project? {
        guard let databaseURL else { return nil }
        guard let folder = FolderPicker.pickFolder() else { return nil }

        isAdding = true
        error = nil
        defer { isAdding = false }

        do {
            let project = try ProjectStore.create(
                databaseURL: databaseURL,
                name: folder.name,
                path: folder.path,
                spaceId: spaceId
            )
            await refresh()
            return project
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func addProject(from path: String) async -> Project? {
        guard let databaseURL else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent

        isAdding = true
        error = nil
        defer { isAdding = false }

        do {
            let project = try ProjectStore.create(
                databaseURL: databaseURL,
                name: name,
                path: path,
                spaceId: spaceId
            )
            await refresh()
            return project
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func deleteProject(id: Int) async -> Bool {
        guard let databaseURL else { return false }
        isDeleting = true
        error = nil
        defer { isDeleting = false }

        do {
            try ProjectStore.delete(databaseURL: databaseURL, projectId: id)
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func renameProject(id: Int, displayName: String) async -> Bool {
        guard let databaseURL else { return false }
        isUpdatingProject = true
        error = nil
        defer { isUpdatingProject = false }

        do {
            _ = try ProjectStore.updateDisplayName(databaseURL: databaseURL, projectId: id, displayName: displayName)
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func renameWorkspace(workspaceId: Int, name: String) async -> Bool {
        guard let databaseURL else { return false }
        isRenamingWorkspace = true
        error = nil
        defer { isRenamingWorkspace = false }

        do {
            _ = try ProjectStore.updateWorkspaceName(databaseURL: databaseURL, workspaceId: workspaceId, name: name)
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func togglePin(id: Int, isPinned: Bool) async {
        guard let databaseURL else { return }
        do {
            try ProjectStore.updatePinned(databaseURL: databaseURL, projectId: id, isPinned: isPinned)
            await refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func openProject(id: Int) async {
        guard let databaseURL else { return }
        try? ProjectStore.touchLastOpened(databaseURL: databaseURL, projectId: id)
        await refresh()
    }

    func addFolderToWorkspace(projectId: Int, folder: (name: String, path: String)? = nil) async -> Int? {
        guard let databaseURL else { return nil }

        var selected = folder
        if selected == nil {
            guard let picked = FolderPicker.pickFolder() else { return nil }
            selected = picked
        }
        guard let selected else { return nil }

        isAddingToWorkspace = true
        error = nil
        defer { isAddingToWorkspace = false }

        do {
            let updated = try ProjectStore.addFolderToWorkspace(
                databaseURL: databaseURL,
                projectId: projectId,
                folderName: selected.name,
                folderPath: selected.path
            )
            await refresh()
            return ProjectDisplayLogic.primaryProjectId(for: updated)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func removeFolderFromWorkspace(workspaceId: Int, memberProjectId: Int) async -> Bool {
        guard let databaseURL else { return false }
        isRemovingFromWorkspace = true
        error = nil
        defer { isRemovingFromWorkspace = false }

        do {
            _ = try ProjectStore.removeFolderFromWorkspace(
                databaseURL: databaseURL,
                workspaceId: workspaceId,
                memberProjectId: memberProjectId
            )
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func addDownloadFolder(projectId: Int) async -> Bool {
        guard let databaseURL else { return false }
        guard let folder = FolderPicker.pickFolder() else { return false }

        isUpdatingDownloadFolder = true
        error = nil
        defer { isUpdatingDownloadFolder = false }

        do {
            _ = try ProjectStore.addDownloadFolder(
                databaseURL: databaseURL,
                projectId: projectId,
                folderPath: folder.path
            )
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func removeDownloadFolder(projectId: Int, folderPath: String) async -> Bool {
        guard let databaseURL else { return false }
        isUpdatingDownloadFolder = true
        error = nil
        defer { isUpdatingDownloadFolder = false }

        do {
            _ = try ProjectStore.removeDownloadFolder(
                databaseURL: databaseURL,
                projectId: projectId,
                folderPath: folderPath
            )
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func revealProject(_ project: Project) {
        ProjectStore.revealInFinder(path: project.path)
    }
}
