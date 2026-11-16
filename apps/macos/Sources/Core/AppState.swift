import Foundation
import Observation

@Observable
@MainActor
final class AppState {
    static let mobilePairingTokenKey = "mobile_catalog_pairing_token"
    private static let recentSpacesKey = "recent_space_ids"
    private static let recentSpacesLimit = 5

    enum DatabaseStatus: Equatable {
        case bootstrapping
        case ready(path: String)
        case failed(String)
    }

    enum Route: Equatable {
        case starter
        case projects(spaceId: Int)
        case spaces
        case settings
        case projectTalk(projectId: Int)
    }

    var databaseStatus: DatabaseStatus {
        didSet {
            if databaseStatus != oldValue { restoreRecentSpaces() }
        }
    }
    var route: Route
    private(set) var recentSpaces: [Space] = []
    let mobilePreview = MobilePreviewConnection()
    var mobileCatalogConnection: MobileCatalogConnection?
    var mobileCatalogPairingToken = ""
    var mobileCatalogStatus = "Not connected"
    /// Bumped when spaces or project assignments change so other screens can reload.
    var spacesDataVersion = 0
    var projectsDataVersion = 0

    init(databaseStatus: DatabaseStatus = .bootstrapping, route: Route = .starter) {
        self.databaseStatus = databaseStatus
        self.route = route
        restoreRecentSpaces()
    }

    func navigate(to route: Route) {
        if case .projects(let spaceId) = route {
            rememberSpace(spaceId)
        }
        self.route = route
    }

    func returnToProjects() {
        if case .projects = route { return }
        navigate(to: recentSpaces.first.map { .projects(spaceId: $0.id) } ?? .starter)
    }

    func notifySpacesDidChange() {
        spacesDataVersion += 1
        refreshRecentSpaces(ids: recentSpaces.map(\.id))
    }

    func notifyProjectsDidChange() {
        projectsDataVersion += 1
    }

    private var databaseURL: URL? {
        guard case .ready(let path) = databaseStatus else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func restoreRecentSpaces() {
        recentSpaces = []
        guard let databaseURL,
              let stored = try? SettingsKeyValueStore.readValue(databaseURL: databaseURL, key: Self.recentSpacesKey)
        else { return }

        refreshRecentSpaces(ids: stored.split(separator: ",").compactMap { Int($0) })
    }

    private func refreshRecentSpaces(ids: [Int]) {
        guard !ids.isEmpty, let databaseURL,
              let spaces = try? SpaceStore.fetchAll(databaseURL: databaseURL)
        else { return }

        let spacesByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        recentSpaces = ids.compactMap { spacesByID[$0] }
    }

    private func rememberSpace(_ spaceId: Int) {
        guard recentSpaces.first?.id != spaceId, let databaseURL else { return }
        guard let space = recentSpaces.first(where: { $0.id == spaceId })
            ?? (try? SpaceStore.fetchById(databaseURL: databaseURL, id: spaceId))
        else { return }

        recentSpaces.removeAll { $0.id == spaceId }
        recentSpaces.insert(space, at: 0)
        recentSpaces = Array(recentSpaces.prefix(Self.recentSpacesLimit))
        let stored = recentSpaces.map { String($0.id) }.joined(separator: ",")
        try? SettingsKeyValueStore.writeValue(databaseURL: databaseURL, key: Self.recentSpacesKey, value: stored)
    }
}
