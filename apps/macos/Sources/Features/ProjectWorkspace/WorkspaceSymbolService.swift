import Foundation

struct WorkspaceSourcePosition: Equatable, Sendable {
    var line: Int
    var character: Int

    static func at(_ offset: Int, in text: String) -> Self {
        let units = Array(text.utf16)
        let end = min(max(0, offset), units.count)
        var line = 0, start = 0, index = 0
        while index < end {
            if units[index] == 13 {
                if index + 1 < end, units[index + 1] == 10 { index += 1 }
                line += 1; start = index + 1
            } else if units[index] == 10 {
                line += 1; start = index + 1
            }
            index += 1
        }
        return Self(line: line, character: end - start)
    }

    func offset(in text: String) -> Int {
        let units = Array(text.utf16)
        var current = 0, index = 0
        while index < units.count, current < max(0, line) {
            if units[index] == 13 {
                if index + 1 < units.count, units[index + 1] == 10 { index += 1 }
                current += 1
            } else if units[index] == 10 { current += 1 }
            index += 1
        }
        let start = index
        while index < units.count, units[index] != 10, units[index] != 13 { index += 1 }
        return min(start + max(0, character), index)
    }

    var json: [String: Int] { ["line": line, "character": character] }
}

/// Build once per immutable buffer, then translate all UTF-16 coordinates without rescanning it.
struct WorkspaceSourceMap: Equatable, Sendable {
    private var starts = [0]
    private var ends: [Int] = []
    let length: Int

    init(_ text: String) {
        let units = Array(text.utf16)
        length = units.count
        var index = 0
        while index < units.count {
            if units[index] == 13 || units[index] == 10 {
                ends.append(index)
                if units[index] == 13, index + 1 < units.count, units[index + 1] == 10 { index += 1 }
                starts.append(index + 1)
            }
            index += 1
        }
        ends.append(length)
    }

    func position(at offset: Int) -> WorkspaceSourcePosition {
        let offset = min(max(0, offset), length)
        var lower = 0, upper = starts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if starts[middle] <= offset { lower = middle + 1 } else { upper = middle }
        }
        // Match the existing coordinate convention for the interior of a CRLF pair.
        if lower < starts.count, offset > ends[lower - 1] { return .init(line: lower, character: 0) }
        let line = max(0, lower - 1)
        return .init(line: line, character: offset - starts[line])
    }

    func offset(at position: WorkspaceSourcePosition) -> Int {
        let line = max(0, position.line)
        guard line < starts.count else { return length }
        return starts[line] + min(max(0, position.character), ends[line] - starts[line])
    }
}

struct WorkspaceSymbolLocation: Equatable, Sendable {
    var path: String
    var start: WorkspaceSourcePosition
    var end: WorkspaceSourcePosition
    var label: String { "\(URL(fileURLWithPath: path).lastPathComponent):\(start.line + 1):\(start.character + 1)" }
}

enum WorkspaceSymbolQuery { case definition, references }

struct WorkspaceSymbolError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Both LSP and tsserver frame their output by UTF-8 byte count, not character count.
struct WorkspaceServerFramer {
    private var buffer = Data()

    mutating func append(_ bytes: Data) throws -> [[String: Any]] {
        buffer.append(bytes)
        buffer = Data(buffer.drop(while: { $0 == 10 || $0 == 13 }))
        var messages: [[String: Any]] = []
        while let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let header = String(decoding: buffer[..<boundary.lowerBound], as: UTF8.self)
            guard let lengthLine = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                  let length = Int(lengthLine.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)),
                  length >= 0, length <= 32 * 1024 * 1024 else {
                throw WorkspaceSymbolError(message: "Invalid language service response.")
            }
            let end = boundary.upperBound + length
            guard buffer.count >= end else { break }
            let body = buffer.subdata(in: boundary.upperBound..<end)
            buffer = Data(buffer.dropFirst(end))
            // tsserver includes a trailing newline; tolerate it before the next header.
            buffer = Data(buffer.drop(while: { $0 == 10 || $0 == 13 }))
            if let message = try JSONSerialization.jsonObject(with: body) as? [String: Any] { messages.append(message) }
        }
        guard buffer.count <= 32 * 1024 * 1024 else { throw WorkspaceSymbolError(message: "Language service response is too large.") }
        return messages
    }
}

@MainActor
final class WorkspaceSymbolService {
    private var sessions: [String: Task<WorkspaceLanguageConnection, Error>] = [:]
    private var generation = UUID()

    func locations(path: String, root: String, documents: [String: String], offset: Int,
                   query: WorkspaceSymbolQuery) async throws -> [WorkspaceSymbolLocation] {
        let connection = try await connection(path: path, root: root, documents: documents)
        return try await connection.locations(path: path, position: .at(offset, in: documents[path] ?? ""), query: query)
    }

    func scopes(path: String, root: String, text: String) async throws -> [WorkspaceCodeScope] {
        let connection = try await connection(path: path, root: root, documents: [path: text])
        return try await connection.scopes(path: path, text: text)
    }

    private func connection(path: String, root: String, documents: [String: String]) async throws -> WorkspaceLanguageConnection {
        let sessionGeneration = generation
        let language = try WorkspaceLanguageConnection.language(for: path)
        let key = root + "|" + language.id
        let task: Task<WorkspaceLanguageConnection, Error>
        if let existing = sessions[key] { task = existing }
        else {
            task = Task {
                let launch = try await Task.detached {
                    try WorkspaceLanguageConnection.discover(language: language, root: root, path: path)
                }.value
                try Task.checkCancellation()
                let connection = try WorkspaceLanguageConnection(launch: launch, root: root)
                do { try await connection.initialize(); return connection }
                catch { connection.stop(); throw error }
            }
            sessions[key] = task
        }
        let connection: WorkspaceLanguageConnection
        do { connection = try await task.value }
        catch {
            if generation == sessionGeneration { sessions[key] = nil }
            throw error
        }
        guard generation == sessionGeneration else { throw CancellationError() }
        guard connection.isRunning else { sessions[key] = nil; throw WorkspaceSymbolError(message: "Language service stopped. Try again to restart it.") }
        try Task.checkCancellation()
        for (file, text) in documents where (try? WorkspaceLanguageConnection.language(for: file).id) == language.id {
            try connection.synchronize(path: file, text: text)
        }
        return connection
    }

    func stop() {
        generation = UUID()
        let old = sessions.values
        sessions.removeAll()
        for task in old {
            task.cancel()
            Task { if let connection = try? await task.value { connection.stop() } }
        }
    }
}

@MainActor
final class WorkspaceLanguageConnection {
    struct Language: Sendable {
        var id: String
        var executable: String
        var arguments: [String]
        var installation: String
    }
    struct Launch: Sendable {
        var language: Language
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var typescript: Bool
    }

    nonisolated static func language(for path: String) throws -> Language {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts":
            return Language(id: "typescript", executable: "typescript-language-server", arguments: ["--stdio"], installation: "Install TypeScript in this project (npm install --save-dev typescript), or install typescript-language-server and typescript on PATH.")
        case "py", "pyi": return Language(id: "python", executable: "pyright-langserver", arguments: ["--stdio"], installation: "Install pyright and make pyright-langserver available on PATH.")
        case "rs": return Language(id: "rust", executable: "rust-analyzer", arguments: [], installation: "Install rust-analyzer and make it available on PATH.")
        case "go": return Language(id: "go", executable: "gopls", arguments: [], installation: "Install gopls and make it available on PATH.")
        case "swift": return Language(id: "swift", executable: "sourcekit-lsp", arguments: [], installation: "Install the Swift toolchain with sourcekit-lsp.")
        case "c", "h", "cc", "cpp", "hpp", "m", "mm": return Language(id: "cpp", executable: "clangd", arguments: [], installation: "Install clangd and make it available on PATH.")
        default: throw WorkspaceSymbolError(message: "Symbol navigation is not configured for this file type.")
        }
    }

    nonisolated static func discover(language: Language, root: String, path: String) throws -> Launch {
        var environment: [String: String] = [:]
        for entry in ProjectTerminalEnvironment.environment(for: root) {
            if let split = entry.firstIndex(of: "=") { environment[String(entry[..<split])] = String(entry[entry.index(after: split)...]) }
        }
        environment["NO_COLOR"] = "1"
        environment["FORCE_COLOR"] = nil
        var directories: [String] = [root + "/.venv/bin"]
        var folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        while true {
            directories.append(folder.appendingPathComponent("node_modules/.bin").path)
            if folder.path == "/" { break }
            folder.deleteLastPathComponent()
        }
        directories += (environment["PATH"] ?? "").components(separatedBy: ":")
        directories += ["/usr/bin", "/opt/homebrew/bin", NSHomeDirectory() + "/go/bin", root + "/.venv/bin"]
        func executable(_ name: String) -> String? {
            directories.map { ($0 as NSString).appendingPathComponent(name) }.first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        if language.id == "typescript", let server = executable("tsserver"), executable("node") != nil {
            return Launch(language: language, executable: server, arguments: ["--disableAutomaticTypingAcquisition"], environment: environment, typescript: true)
        }
        guard let server = executable(language.executable) else { throw WorkspaceSymbolError(message: language.installation) }
        return Launch(language: language, executable: server, arguments: language.arguments, environment: environment, typescript: false)
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let launch: Launch
    private let root: String
    private var framer = WorkspaceServerFramer()
    private var sequence = 0
    private var pending: [Int: CheckedContinuation<Any, Error>] = [:]
    private var deadlines: [Int: Task<Void, Never>] = [:]
    private var documents: [String: (text: String, version: Int)] = [:]
    private var incrementalSync = false
    private let writer = DispatchQueue(label: "webuildfy.language-service.input")
    var isRunning: Bool { process.isRunning }

    init(launch: Launch, root: String) throws {
        self.launch = launch; self.root = root
        process.executableURL = URL(fileURLWithPath: launch.executable)
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { @MainActor [weak self] in
                guard let self else { return }
                if data.isEmpty {
                    self.output.fileHandleForReading.readabilityHandler = nil
                    self.failAll("Language service closed its output.")
                    return
                }
                do { for message in try self.framer.append(data) { self.receive(message) } }
                catch { self.stop() }
            }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.failAll("Language service stopped. Try again to restart it.") }
        }
        try process.run()
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    func initialize() async throws {
        guard !launch.typescript else { return }
        let response = try await request("initialize", [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "rootUri": URL(fileURLWithPath: root).absoluteString,
            "workspaceFolders": [["uri": URL(fileURLWithPath: root).absoluteString, "name": URL(fileURLWithPath: root).lastPathComponent]],
            "capabilities": ["general": ["positionEncodings": ["utf-16"]], "textDocument": ["definition": ["linkSupport": true], "documentSymbol": ["hierarchicalDocumentSymbolSupport": true]]],
        ]) as? [String: Any]
        let capabilities = response?["capabilities"] as? [String: Any] ?? [:]
        if let encoding = capabilities["positionEncoding"] as? String, encoding != "utf-16" {
            throw WorkspaceSymbolError(message: "This language service requires an unsupported position encoding.")
        }
        let sync = capabilities["textDocumentSync"]
        incrementalSync = (sync as? Int ?? (sync as? [String: Any])?["change"] as? Int) == 2
        try notify("initialized", [:])
    }

    func synchronize(path: String, text: String) throws {
        let previous = documents[path]
        guard previous?.text != text else { return }
        let version = (previous?.version ?? 0) + 1
        if launch.typescript {
            if let previous {
                let end = WorkspaceSourcePosition.at(previous.text.utf16.count, in: previous.text)
                try notify("updateOpen", ["changedFiles": [["fileName": path, "textChanges": [["start": ["line": 1, "offset": 1], "end": ["line": end.line + 1, "offset": end.character + 1], "newText": text]]]]])
            } else {
                try notify("open", ["file": path, "fileContent": text, "projectRootPath": root])
            }
        } else {
            let uri = URL(fileURLWithPath: path).absoluteString
            if let previous {
                var change: [String: Any] = ["text": text]
                if incrementalSync {
                    change["range"] = ["start": ["line": 0, "character": 0], "end": WorkspaceSourcePosition.at(previous.text.utf16.count, in: previous.text).json]
                }
                try notify("textDocument/didChange", ["textDocument": ["uri": uri, "version": version], "contentChanges": [change]])
            } else {
                var id = launch.language.id
                let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
                if id == "typescript" { id = ["js", "jsx", "mjs", "cjs"].contains(ext) ? "javascript" : "typescript"; if ["tsx", "jsx"].contains(ext) { id += "react" } }
                if id == "cpp", ["c", "h"].contains(ext) { id = "c" }
                if ext == "m" { id = "objective-c" }; if ext == "mm" { id = "objective-cpp" }
                try notify("textDocument/didOpen", ["textDocument": ["uri": uri, "languageId": id, "version": version, "text": text]])
            }
        }
        documents[path] = (text, version)
    }

    func locations(path: String, position: WorkspaceSourcePosition, query: WorkspaceSymbolQuery) async throws -> [WorkspaceSymbolLocation] {
        let result: Any
        if launch.typescript {
            result = try await request(query == .definition ? "definition" : "references", ["file": path, "line": position.line + 1, "offset": position.character + 1])
        } else {
            var params: [String: Any] = ["textDocument": ["uri": URL(fileURLWithPath: path).absoluteString], "position": position.json]
            if query == .references { params["context"] = ["includeDeclaration": false] }
            result = try await request(query == .definition ? "textDocument/definition" : "textDocument/references", params)
        }
        return Self.parseLocations(result, typescript: launch.typescript)
    }

    func scopes(path: String, text: String) async throws -> [WorkspaceCodeScope] {
        let result = try await request(launch.typescript ? "navtree" : "textDocument/documentSymbol",
                                      launch.typescript ? ["file": path] : ["textDocument": ["uri": URL(fileURLWithPath: path).absoluteString]])
        return WorkspaceCodeScope.parse(result, typescript: launch.typescript, text: text)
    }

    nonisolated static func parseLocations(_ result: Any, typescript: Bool) -> [WorkspaceSymbolLocation] {
        let values: [[String: Any]]
        if let array = result as? [[String: Any]] { values = array }
        else if let object = result as? [String: Any] { values = object["refs"] as? [[String: Any]] ?? [object] }
        else { values = [] }
        var locations: [WorkspaceSymbolLocation] = []
        for value in values {
            let path: String
            let start: [String: Int], end: [String: Int]
            if typescript {
                guard value["isDefinition"] as? Bool != true, let file = value["file"] as? String,
                      let s = value["start"] as? [String: Int], let e = value["end"] as? [String: Int] else { continue }
                path = file; start = s; end = e
            } else {
                guard let uri = (value["targetUri"] ?? value["uri"]) as? String, let url = URL(string: uri), url.isFileURL,
                      let range = (value["targetSelectionRange"] ?? value["range"]) as? [String: Any],
                      let s = range["start"] as? [String: Int], let e = range["end"] as? [String: Int] else { continue }
                path = url.path; start = s; end = e
            }
            let base = typescript ? 1 : 0, column = typescript ? "offset" : "character"
            guard let sl = start["line"], let sc = start[column], let el = end["line"], let ec = end[column],
                  sl >= base, sc >= base, el >= sl, ec >= base else { continue }
            let location = WorkspaceSymbolLocation(path: path, start: .init(line: sl - base, character: sc - base), end: .init(line: el - base, character: ec - base))
            if !locations.contains(location) { locations.append(location) }
        }
        return locations
    }

    private func request(_ method: String, _ params: [String: Any]) async throws -> Any {
        try Task.checkCancellation()
        sequence += 1
        let id = sequence
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                pending[id] = continuation
                deadlines[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                    self?.deadlines[id] = nil
                    self?.pending.removeValue(forKey: id)?.resume(throwing: WorkspaceSymbolError(message: "Language service timed out. It may still be indexing; try again."))
                }
                do { try send(method, params, id: id) }
                catch { finish(id, result: .failure(error)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.pending[id] != nil else { return }
                if !self.launch.typescript { try? self.notify("$/cancelRequest", ["id": id]) }
                self.finish(id, result: .failure(CancellationError()))
            }
        }
    }

    private func notify(_ method: String, _ params: [String: Any]) throws { try send(method, params, id: nil) }

    private func send(_ method: String, _ params: [String: Any], id: Int?) throws {
        var message: [String: Any]
        if launch.typescript {
            if id == nil { sequence += 1 }
            message = ["seq": id ?? sequence, "type": "request", "command": method, "arguments": params]
        } else {
            message = ["jsonrpc": "2.0", "method": method, "params": params]
            if let id { message["id"] = id }
        }
        try write(message)
    }

    private func write(_ message: [String: Any]) throws {
        guard isRunning else { throw WorkspaceSymbolError(message: "Language service is not running.") }
        let body = try JSONSerialization.data(withJSONObject: message)
        let bytes = launch.typescript ? body + Data([10]) : Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
        let handle = input.fileHandleForWriting
        writer.async { [weak self] in
            do { try handle.write(contentsOf: bytes) }
            catch { Task { @MainActor [weak self] in self?.failAll("Unable to communicate with the language service.") } }
        }
    }

    private func receive(_ message: [String: Any]) {
        if !launch.typescript, let method = message["method"] as? String, let id = message["id"] {
            // Read-only client: never apply server-initiated workspace edits or execute commands.
            var response: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": NSNull()]
            if method == "workspace/configuration" {
                let items = (message["params"] as? [String: Any])?["items"] as? [Any] ?? []
                response["result"] = items.map { _ in [String: String]() }
            } else if method == "workspace/workspaceFolders" {
                response["result"] = [["uri": URL(fileURLWithPath: root).absoluteString, "name": URL(fileURLWithPath: root).lastPathComponent]]
            } else if !["client/registerCapability", "window/workDoneProgress/create"].contains(method) {
                response["result"] = nil
                response["error"] = ["code": -32601, "message": "Unsupported client request"]
            }
            try? write(response)
            return
        }
        guard let id = message[launch.typescript ? "request_seq" : "id"] as? Int else { return }
        if let error = message["error"] as? [String: Any] {
            finish(id, result: .failure(WorkspaceSymbolError(message: error["message"] as? String ?? "Symbol lookup failed.")))
        } else if launch.typescript, message["success"] as? Bool == false {
            finish(id, result: .failure(WorkspaceSymbolError(message: message["message"] as? String ?? "No symbol found.")))
        } else { finish(id, result: .success(message[launch.typescript ? "body" : "result"] ?? NSNull())) }
    }

    private func finish(_ id: Int, result: Result<Any, Error>) {
        deadlines.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    private func failAll(_ message: String) {
        for id in Array(pending.keys) { finish(id, result: .failure(WorkspaceSymbolError(message: message))) }
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        failAll("Symbol navigation session closed.")
        if process.isRunning { process.terminate() }
    }
}
