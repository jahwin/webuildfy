import Foundation

enum ProjectTerminalEnvironment {
    static func shell() -> String {
        let value = ProcessInfo.processInfo.environment["SHELL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "/bin/zsh" : value
    }

    static func directoryError(at path: String) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return "Working directory does not exist."
        }
        guard isDirectory.boolValue else {
            return "Working directory is not a folder."
        }
        return nil
    }

    static func environment(for directory: String) -> [String] {
        var values = ProcessInfo.processInfo.environment.filter { key, _ in
            !isParentAppEnvironment(key)
        }
        values["PATH"] = mergedPath(
            preferred: preferredExecutableDirectories(),
            login: splitPath(loginShellPath()),
            current: splitPath(values["PATH"] ?? "")
        )
        values["PWD"] = directory
        values["FORCE_COLOR"] = "1"
        values["NODE_OPTIONS"] = "--dns-result-order=ipv4first"
        values["TERM"] = "xterm-256color"
        values["COLORTERM"] = "truecolor"
        if values["LANG"]?.isEmpty != false {
            values["LANG"] = "en_US.UTF-8"
        }
        return values.map { "\($0.key)=\($0.value)" }
    }

    static func mergedPath(preferred: [String], login: [String], current: [String]) -> String {
        var seen = Set<String>()
        var ordered: [String] = []
        for directory in preferred + login + current {
            let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            ordered.append(trimmed)
        }
        return ordered.joined(separator: ":")
    }

    private static let loginPathLock = NSLock()
    private static var cachedLoginPath: String?

    private static func isParentAppEnvironment(_ key: String) -> Bool {
        switch key {
        case "NODE_OPTIONS", "NODE_PATH", "NODE_ENV", "PWD", "OLDPWD", "INIT_CWD", "PNPM_SCRIPT_SRC_DIR":
            return true
        default:
            return key.hasPrefix("npm_config_")
                || key.hasPrefix("NPM_CONFIG_")
                || key.hasPrefix("npm_package_")
                || key.hasPrefix("npm_lifecycle_")
        }
    }

    private static func splitPath(_ path: String) -> [String] {
        path.split(separator: ":").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func preferredExecutableDirectories() -> [String] {
        var directories: [String] = []
        let fileManager = FileManager.default
        if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
            let nvmRoot = URL(fileURLWithPath: home).appendingPathComponent(".nvm/versions/node")
            if let entries = try? fileManager.contentsOfDirectory(at: nvmRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
                let versions = entries
                    .filter { url in
                        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    }
                    .map(\.lastPathComponent)
                    .filter { $0.hasPrefix("v") }
                    .sorted { nodeVersionIsNewer($0, than: $1) }
                for version in versions {
                    let bin = nvmRoot.appendingPathComponent(version).appendingPathComponent("bin")
                    if fileManager.isExecutableFile(atPath: bin.appendingPathComponent("node").path) {
                        directories.append(bin.path)
                    }
                }
            }
            for relative in [
                ".nvm/current/bin",
                ".volta/bin",
                ".asdf/shims",
                ".local/share/fnm",
                ".fnm",
                ".local/share/pnpm",
                ".bun/bin",
                ".cargo/bin",
            ] {
                let path = URL(fileURLWithPath: home).appendingPathComponent(relative).path
                if fileManager.fileExists(atPath: path) {
                    directories.append(path)
                }
            }
        }
        for path in ["/opt/homebrew/bin", "/usr/local/bin"] where fileManager.fileExists(atPath: path) {
            directories.append(path)
        }
        return directories
    }

    private static func nodeVersion(_ name: String) -> [Int] {
        name.drop { $0 == "v" }.split(separator: ".").map { Int($0) ?? 0 }
    }

    private static func nodeVersionIsNewer(_ lhs: String, than rhs: String) -> Bool {
        let left = nodeVersion(lhs)
        let right = nodeVersion(rhs)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let leftPart = index < left.count ? left[index] : 0
            let rightPart = index < right.count ? right[index] : 0
            if leftPart != rightPart {
                return leftPart > rightPart
            }
        }
        return false
    }

    private static func loginShellPath() -> String {
        loginPathLock.lock()
        if let cachedLoginPath {
            loginPathLock.unlock()
            return cachedLoginPath
        }
        loginPathLock.unlock()

        let value = readLoginShellPath()
        loginPathLock.lock()
        if cachedLoginPath == nil {
            cachedLoginPath = value
        }
        let resolved = cachedLoginPath ?? value
        loginPathLock.unlock()
        return resolved
    }

    private static func readLoginShellPath() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell())
        process.arguments = ["-lc", "printf %s \"$PATH\""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }

        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            return ""
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
