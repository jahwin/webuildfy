import Foundation

enum SpaceImageStorage {
    private static let allowedExtensions: Set<String> = [".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg"]

    static func spacesRoot(
        applicationSupport: URL = DatabasePaths.applicationSupportDirectory
    ) -> URL {
        applicationSupport.appendingPathComponent("spaces", isDirectory: true)
    }

    static func spaceDirectory(spaceId: Int) -> URL {
        spacesRoot().appendingPathComponent(String(spaceId), isDirectory: true)
    }

    static func copyCover(spaceId: Int, sourcePath: String) throws -> String? {
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            return nil
        }

        let ext = sourceURL.pathExtension.lowercased()
        let normalizedExt = ext.isEmpty ? ".png" : ".\(ext)"
        let resolvedExt = allowedExtensions.contains(normalizedExt) ? normalizedExt : ".png"

        let destinationDir = spaceDirectory(spaceId: spaceId)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let destinationURL = destinationDir.appendingPathComponent("cover\(resolvedExt)")
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        return destinationURL.path
    }

    static func removeCoverDirectory(spaceId: Int) {
        let directory = spaceDirectory(spaceId: spaceId)
        try? FileManager.default.removeItem(at: directory)
    }
}
