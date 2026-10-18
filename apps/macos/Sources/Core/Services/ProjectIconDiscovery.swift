import Foundation

enum ProjectIconDiscovery {
    private static let allowedExtensions: Set<String> = ["ico", "png", "webp", "jpg", "jpeg", "svg"]

    private static let skippedDirectoryNames: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", "dist", "build", "target", ".next", "out",
        "coverage", "vendor", "Pods", "DerivedData", ".turbo", ".cache", "__pycache__",
        ".venv", "venv", "Carthage", ".gradle", ".idea", ".vscode", "tmp", "temp",
    ]

    /// Fixed candidates only — no directory walks (keeps project list snappy).
    private static let relativeCandidates = [
        "favicon.ico",
        "public/favicon.ico",
        "static/favicon.ico",
        "assets/favicon.ico",
        "app/favicon.ico",
        "src/app/favicon.ico",
        "src/favicon.ico",
        "resources/favicon.ico",
        "logo.png",
        "logo.webp",
        "logo.jpg",
        "logo.jpeg",
        "logo.ico",
        "logo.svg",
        "public/logo.png",
        "public/logo.webp",
        "public/logo.svg",
        "assets/logo.png",
        "src/assets/logo.png",
        "resources/logo.png",
        "icon.png",
        "app-icon.png",
        "apple-touch-icon.png",
        "public/apple-touch-icon.png",
    ]

    static func discoverSourcePath(in projectRoot: String) -> String? {
        let root = projectRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return nil }

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root) else { return nil }

        for relative in relativeCandidates {
            let full = (root as NSString).appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: full, isDirectory: &isDirectory), !isDirectory.boolValue {
                return full
            }
        }
        return nil
    }

    /// Bounded background scan for logos/icons in non-standard locations.
    static func discoverSourcePathDeepScan(in projectRoot: String) -> String? {
        let root = projectRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return nil }

        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root) else { return nil }

        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return nil }

        let rootDepth = rootURL.pathComponents.count
        let maxDepth = 6
        let maxExamined = 800

        var examined = 0
        var bestPath: String?
        var bestScore = 0

        for case let url as URL in enumerator {
            if examined >= maxExamined { break }

            let depth = url.pathComponents.count - rootDepth
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }

            let name = url.lastPathComponent
            if url.hasDirectoryPath {
                if skippedDirectoryNames.contains(name.lowercased()) {
                    enumerator.skipDescendants()
                }
                continue
            }

            examined += 1

            let ext = url.pathExtension.lowercased()
            guard allowedExtensions.contains(ext) else { continue }

            let score = scoreForFilename(name)
            guard score > 0 else { continue }

            if score > bestScore {
                bestScore = score
                bestPath = url.path
                if score >= 1_000 { break }
            }
        }

        return bestPath
    }

    static func modificationTime(for path: String) -> Double? {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
              let date = values.contentModificationDate
        else { return nil }
        return date.timeIntervalSince1970
    }

    private static func scoreForFilename(_ filename: String) -> Int {
        let lower = filename.lowercased()
        let base = (lower as NSString).deletingPathExtension

        if lower == "favicon.ico" { return 1_000 }
        if base == "favicon" || lower.hasPrefix("favicon.") { return 950 }
        if lower.contains("apple-touch-icon") { return 900 }
        if lower == "logo.png" || lower == "logo.svg" || lower == "logo.webp" { return 880 }
        if base == "logo" || lower.hasPrefix("logo.") || lower.contains("logo") { return 820 }
        if lower == "app-icon.png" || lower == "icon.png" { return 760 }
        if base == "icon" || lower.hasPrefix("icon.") { return 700 }
        if lower.contains("brand") { return 650 }
        if lower.contains("avatar") { return 500 }
        return 0
    }
}
