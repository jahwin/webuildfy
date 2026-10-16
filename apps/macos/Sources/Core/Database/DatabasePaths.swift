import Foundation

enum DatabasePaths {
    static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(AppConfiguration.bundleIdentifier, isDirectory: true)
    }

    static var defaultDatabaseURL: URL {
        applicationSupportDirectory.appendingPathComponent(AppConfiguration.databaseFileName)
    }
}
