import Foundation
import Observation

@Observable
@MainActor
final class AppState {
    static let mobilePairingTokenKey = "mobile_catalog_pairing_token"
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

    var databaseStatus: DatabaseStatus
    var route: Route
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
    }

    func navigate(to route: Route) {
        self.route = route
    }

    func notifySpacesDidChange() {
        spacesDataVersion += 1
    }

    func notifyProjectsDidChange() {
        projectsDataVersion += 1
    }
}
