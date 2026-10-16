import Foundation

enum DatabaseBootstrapError: LocalizedError {
    case bootstrap(String)

    var errorDescription: String? {
        switch self {
        case .bootstrap(let message):
            message
        }
    }
}

enum DatabaseBootstrap {
    @MainActor
    static func run(into appState: AppState) {
        let databaseURL = DatabasePaths.defaultDatabaseURL

        do {
            try FileManager.default.createDirectory(
                at: databaseURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try SQLiteDatabaseBootstrap.bootstrap(at: databaseURL)
            appState.databaseStatus = .ready(path: databaseURL.path(percentEncoded: false))
        } catch {
            appState.databaseStatus = .failed(error.localizedDescription)
        }
    }
}
