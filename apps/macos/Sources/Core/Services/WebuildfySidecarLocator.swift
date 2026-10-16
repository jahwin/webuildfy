import Foundation

/// Finds Rust helper binaries shipped beside the app or in a dev `target/` tree.
enum WebuildfySidecarLocator {
    enum Tool: String {
        case agent = "webuildfy-agent"
        case actions = "webuildfy-actions"

        var envOverrideKey: String {
            switch self {
            case .agent: "WEBUILDFY_AGENT_BIN"
            case .actions: "WEBUILDFY_ACTIONS_BIN"
            }
        }
    }

    static func url(for tool: Tool) -> URL? {
        let name = tool.rawValue

        if let override = ProcessInfo.processInfo.environment[tool.envOverrideKey],
           !override.isEmpty
        {
            let url = URL(fileURLWithPath: override)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }

        if let bundled = bundledExecutable(named: name) {
            return bundled
        }

        return devTreeExecutable(named: name)
    }

    /// `Contents/MacOS/` in a `.app`, or the same folder as the SwiftPM binary after `build-app.sh`.
    private static func bundledExecutable(named name: String) -> URL? {
        let fm = FileManager.default

        if let exec = Bundle.main.executableURL {
            let sibling = exec.deletingLastPathComponent().appendingPathComponent(name)
            if fm.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }

        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let macOS = bundleURL.appendingPathComponent("Contents/MacOS/\(name)")
            if fm.isExecutableFile(atPath: macOS.path) {
                return macOS
            }
        }

        return nil
    }

    private static func devTreeExecutable(named name: String) -> URL? {
        var starts = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath), Bundle.main.bundleURL]
        if let root = ProcessInfo.processInfo.environment["WEBUILDFY_ROOT"], !root.isEmpty {
            starts.insert(URL(fileURLWithPath: root), at: 0)
        }

        let relativePaths = [
            "target/debug/\(name)",
            "target/release/\(name)",
            "../target/debug/\(name)",
            "../target/release/\(name)",
            "webuildfy-rust/target/debug/\(name)",
            "webuildfy-rust/target/release/\(name)",
        ]

        for start in starts {
            var current = start.standardizedFileURL
            for _ in 0..<8 {
                for relative in relativePaths {
                    let candidate = current.appendingPathComponent(relative)
                    if FileManager.default.isExecutableFile(atPath: candidate.path) {
                        return candidate
                    }
                }
                let parent = current.deletingLastPathComponent()
                if parent.path == current.path { break }
                current = parent
            }
        }
        return nil
    }
}
