import Foundation

enum ProjectExportArchive {
    static func createZip(from sourceDirectory: URL, destinationZip: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-a", "-cf", destinationZip.path, "-C", sourceDirectory.path, "."]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ProjectExportImportError.archiveFailed("Could not create export archive.")
        }
    }

    static func extractZip(_ zipURL: URL, to destinationDirectory: URL) throws {
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xf", zipURL.path, "-C", destinationDirectory.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ProjectExportImportError.archiveFailed("Could not read export archive.")
        }
    }

    static func readManifest(from stagingDirectory: URL) throws -> ProjectExportManifest {
        let manifestURL = stagingDirectory.appendingPathComponent(ProjectExportFormat.manifestFilename)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw ProjectExportImportError.invalidArchive("Missing manifest.json.")
        }
        let data = try Data(contentsOf: manifestURL)
        return try JSONDecoder().decode(ProjectExportManifest.self, from: data)
    }

    static func copyWebuildfyFolder(from projectRoot: URL, to destination: URL) throws -> Bool {
        let source = projectRoot.appendingPathComponent(".webuildfy", isDirectory: true)
        guard FileManager.default.fileExists(atPath: source.path) else { return false }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return true
    }

    static func restoreWebuildfyFolder(from stagingProjectDirectory: URL, to projectRoot: URL) throws {
        let source = stagingProjectDirectory.appendingPathComponent("webuildfy", isDirectory: true)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let destination = projectRoot.appendingPathComponent(".webuildfy", isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }
}

enum ProjectExportImportError: LocalizedError {
    case invalidArchive(String)
    case archiveFailed(String)
    case validation(String)
    case expiredImport

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let message): message
        case .archiveFailed(let message): message
        case .validation(let message): message
        case .expiredImport: "Import session expired. Choose the file again."
        }
    }
}
