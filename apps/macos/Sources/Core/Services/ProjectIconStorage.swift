import Foundation

enum ProjectIconStorage {
    private static let allowedExtensions: Set<String> = [".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".ico"]

    static func projectsRoot(
        applicationSupport: URL = DatabasePaths.applicationSupportDirectory
    ) -> URL {
        applicationSupport.appendingPathComponent("project-icons", isDirectory: true)
    }

    static func projectDirectory(projectId: Int) -> URL {
        projectsRoot().appendingPathComponent(String(projectId), isDirectory: true)
    }

    static func copyIcon(projectId: Int, sourcePath: String) throws -> String? {
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            return nil
        }

        let ext = sourceURL.pathExtension.lowercased()
        let normalizedExt = ext.isEmpty ? ".png" : ".\(ext)"
        let resolvedExt = allowedExtensions.contains(normalizedExt) ? normalizedExt : ".png"

        let destinationDir = projectDirectory(projectId: projectId)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let destinationURL = destinationDir.appendingPathComponent("icon\(resolvedExt)")
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        return destinationURL.path
    }

    static func removeProjectDirectory(projectId: Int) {
        let directory = projectDirectory(projectId: projectId)
        try? FileManager.default.removeItem(at: directory)
    }
}
