import Foundation
import Observation

@MainActor
@Observable
final class SpacesViewModel {
    var spaces: [Space] = []
    var projects: [Project] = []
    var error: String?
    var isLoading = true
    var isCreating = false
    var isUpdating = false
    var isDeleting = false
    var isAssigning = false

    private var databaseURL: URL?

    func setDatabaseURL(_ url: URL?) {
        databaseURL = url
    }

    func refresh() async {
        guard let databaseURL else {
            isLoading = false
            error = "Database is not ready."
            spaces = []
            projects = []
            return
        }

        isLoading = true
        error = nil

        do {
            spaces = try SpaceStore.fetchAll(databaseURL: databaseURL)
            projects = try ProjectStore.fetchAll(databaseURL: databaseURL)
        } catch {
            self.error = error.localizedDescription
            spaces = []
            projects = []
        }

        isLoading = false
    }

    func createSpace(name: String, imagePath: String?) async -> Space? {
        guard let databaseURL else { return nil }

        isCreating = true
        error = nil
        defer { isCreating = false }

        do {
            let space = try SpaceStore.create(databaseURL: databaseURL, name: name, imagePath: imagePath)
            await refresh()
            return space
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func updateSpace(
        spaceId: Int,
        name: String? = nil,
        imagePath: String? = nil,
        removeImage: Bool = false
    ) async -> Space? {
        guard let databaseURL else { return nil }

        isUpdating = true
        error = nil
        defer { isUpdating = false }

        do {
            let space = try SpaceStore.update(
                databaseURL: databaseURL,
                spaceId: spaceId,
                name: name,
                imagePath: imagePath,
                removeImage: removeImage
            )
            await refresh()
            return space
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func deleteSpace(spaceId: Int) async -> Bool {
        guard let databaseURL else { return false }

        isDeleting = true
        error = nil
        defer { isDeleting = false }

        do {
            try SpaceStore.delete(databaseURL: databaseURL, spaceId: spaceId)
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func assignProject(projectId: Int, spaceId: Int?) async -> Bool {
        guard let databaseURL else { return false }

        isAssigning = true
        error = nil
        defer { isAssigning = false }

        do {
            try SpaceStore.assignProject(databaseURL: databaseURL, projectId: projectId, spaceId: spaceId)
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    var displayProjects: [Project] {
        ProjectDisplayLogic.displayProjects(projects)
    }
}
