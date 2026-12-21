import Foundation

struct CodingCheckpointFile: Identifiable, Equatable, Hashable, Sendable {
    var workTree: String
    var folderName: String
    var path: String
    var oldPath: String?
    var absolutePath: String
    var status: String

    var id: String { "\(workTree)::\(path)" }
}

struct CodingCheckpoint: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var task: String
    var createdAt: Double
    var files: [CodingCheckpointFile]
}

struct CodingCheckpointDiff: Equatable, Sendable {
    var path: String
    var absolutePath: String
    var folderName: String
    var status: String
    var diff: String
    var isBinary: Bool
}

struct CodingAgentCommandResult: Sendable {
    var ok: Bool
    var error: String?
    var message: String?
    var runId: String?
    var checkpoints: [CodingCheckpoint] = []
    var pendingCount: Int = 0
    var diff: CodingCheckpointDiff?
    var runtimeInfo: CodingRuntimeInfo? = nil
    var outcome: String? = nil
    var codexAccount: CodexAccountSnapshot? = nil
    var codexLogin: CodexLogin? = nil
    var models: [CodingModelOption] = []
}

struct CodingAgentStep: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var status: String
}

struct CodingAgentRunState: Identifiable, Equatable, Sendable {
    var runId: String
    var task: String
    var status: String
    var startedAt: Double
    var items: [CodingAgentStep]
    var lastCommand: String?
    var summary: String?
    var summaryStatus: String
    var contextUsage: CodingAgentContextUsage = .empty

    var id: String { runId }
}

struct CodingAgentContextUsage: Equatable, Sendable {
    var inputTokens: Int
    var contextWindow: Int
    var percent: Int
    var hasData: Bool

    static let empty = CodingAgentContextUsage(inputTokens: 0, contextWindow: 200_000, percent: 0, hasData: false)
}

/// Pipe reads can split a UTF-8 scalar or contain several JSON lines.
struct CodingAgentLineBuffer {
    private var bytes = Data()

    mutating func append(_ data: Data) -> [String] {
        bytes.append(data)
        var lines: [String] = []
        while let newline = bytes.firstIndex(of: 0x0A) {
            lines.append(String(decoding: bytes[..<newline], as: UTF8.self))
            bytes.removeSubrange(...newline)
        }
        return lines
    }
}

struct CodingRuntimeInfo: Equatable, Sendable {
    var hostVersion: String
    var rustVersion: String
    var rustSchemaVersion: String
    var bridgeVersion: String
    var runningEngine: String?
    var runningVersion: String?
    var protocolVersion: String?

    init(_ data: [String: Any]) {
        hostVersion = data["hostVersion"] as? String ?? "Unknown"
        rustVersion = data["rustVersion"] as? String ?? "Unknown"
        rustSchemaVersion = data["rustSchemaVersion"] as? String ?? "Unknown"
        bridgeVersion = data["bridgeVersion"] as? String ?? "Unknown"
        let running = data["running"] as? [String: Any]
        runningEngine = running?["engine"] as? String
        runningVersion = running?["version"] as? String
        protocolVersion = running?["protocol"] as? String
    }

    func label(for runtime: CursorRuntime) -> String {
        if runtime == .codex {
            return runningEngine == "codex" ? "\(runningVersion ?? "Codex") · App Server v2" : "Codex · Not running"
        }
        let configured = runtime == .bridge
            ? "Configured bridge release: \(bridgeVersion)"
            : "Rust SDK: \(rustVersion) · Cursor schema: \(rustSchemaVersion)"
        guard runningEngine == runtime.rawValue else {
            return "\(configured) · Not running"
        }
        let protocolLabel = protocolVersion.map { " · \($0)" } ?? ""
        return "\(configured) · Running: \(runningVersion ?? "Unknown")\(protocolLabel)"
    }
}

struct CodingBridgeSetupState: Equatable, Sendable {
    var phase: String
    var received: Int64
    var total: Int64?
    var percent: Int?
    var version: String

    var label: String {
        switch phase {
        case "downloading":
            if let total, total > 0, let percent {
                return "Downloading Cursor bridge \(version) · \(percent)%"
            }
            if received > 0 {
                return "Downloading Cursor bridge \(version) · \(formatBytes(received))"
            }
            return "Downloading Cursor bridge \(version)…"
        case "unpacking", "extracting":
            return "Installing Cursor bridge \(version)…"
        default:
            return "Preparing coding agent…"
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576
        if mb >= 1 { return String(format: "%.1f MB", mb) }
        let kb = Double(bytes) / 1024
        return String(format: "%.0f KB", kb)
    }
}

enum CodingAgentLaunchError: LocalizedError {
    case agentMissing
    case timedOut
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .agentMissing:
            "The coding agent is missing from this app. Rebuild with apps/macos/scripts/build-app.sh."
        case .timedOut:
            "The coding agent took too long to start."
        case .failed(let message):
            message
        }
    }
}

/// Talks to the Rust host, which selects the Rust SDK or official Cursor bridge.
@MainActor
final class CodingAgentClient {
    static let shared = CodingAgentClient()

    private struct EventObserver {
        weak var owner: AnyObject?
        let receive: (Int, [String: Any]) -> Void
    }

    private var eventObservers: [ObjectIdentifier: EventObserver] = [:]

    /// SwiftUI can construct and discard workspace state while redrawing. A
    /// single callback would let one of those throwaway workspaces take over
    /// delivery and freeze the live coding panel, so keep one subscription per
    /// surviving owner instead.
    func observeEvents(owner: AnyObject, receive: @escaping (Int, [String: Any]) -> Void) {
        eventObservers = eventObservers.filter { $0.value.owner != nil }
        eventObservers[ObjectIdentifier(owner)] = EventObserver(owner: owner, receive: receive)
    }

    func publishEvent(projectId: Int, payload: [String: Any]) {
        eventObservers = eventObservers.filter { $0.value.owner != nil }
        // Copy before callbacks, which may themselves register a workspace.
        let receivers = eventObservers.values.map(\.receive)
        for receive in receivers { receive(projectId, payload) }
    }

    var onCodexAccountEvent: (([String: Any]) -> Void)?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = CodingAgentLineBuffer()
    private var pending: [String: CheckedContinuation<CodingAgentCommandResult, Never>] = [:]
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var startTask: Task<Void, Error>?
    private var isReady = false
    private var timeoutTask: Task<Void, Never>?

    private init() {}

    func configure(project: [String: Any], credentials: [String: String]) async -> CodingAgentCommandResult {
        await send([
            "cmd": "configure",
            "project": project,
            "credentials": credentials,
        ])
    }

    /// Launch the agent process and open the Cursor session before a task exists.
    func prepare(project: [String: Any], credentials: [String: String]) async -> CodingAgentCommandResult {
        await send([
            "cmd": "prepare",
            "project": project,
            "credentials": credentials,
        ])
    }

    func run(
        projectId: Int,
        task: String,
        contextItems: [[String: String]],
        previewUrl: String?
    ) async -> CodingAgentCommandResult {
        var payload: [String: Any] = [
            "cmd": "run",
            "projectId": projectId,
            "task": task,
            "contextItems": contextItems,
        ]
        if let previewUrl, !previewUrl.isEmpty {
            payload["previewUrl"] = previewUrl
        }
        return await send(payload)
    }

    func stop(projectId: Int, runId: String?, all: Bool = false, reason: String) async -> CodingAgentCommandResult {
        var payload: [String: Any] = [
            "cmd": "stop",
            "projectId": projectId,
            "reason": reason,
            "all": all,
        ]
        if let runId {
            payload["runId"] = runId
        }
        return await send(payload)
    }

    func respondToInteraction(projectId: Int, requestId: String, response: [String: Any]) async -> CodingAgentCommandResult {
        await send(["cmd": "interactionRespond", "projectId": projectId, "requestId": requestId, "response": response])
    }

    func steer(projectId: Int, runId: String, text: String) async -> CodingAgentCommandResult {
        await send(["cmd": "steer", "projectId": projectId, "runId": runId, "text": text])
    }

    func reset(projectId: Int) async -> CodingAgentCommandResult {
        await send(["cmd": "reset", "projectId": projectId])
    }

    func runtimeInfo() async -> CodingAgentCommandResult {
        await send(["cmd": "runtimeInfo"])
    }

    func codexAccountCommand(_ command: String, credentials: [String: String], deviceCode: Bool = false, loginId: String? = nil) async -> CodingAgentCommandResult {
        var payload: [String: Any] = ["cmd": command, "credentials": credentials, "deviceCode": deviceCode]
        if let loginId { payload["loginId"] = loginId }
        return await send(payload)
    }

    func info(projectId: Int) async -> CodingAgentCommandResult {
        await send(["cmd": "info", "projectId": projectId])
    }

    func checkpoints(project: [String: Any]) async -> CodingAgentCommandResult {
        var payload: [String: Any] = ["cmd": "checkpoints", "project": project]
        if let projectId = project["projectId"] as? Int {
            payload["projectId"] = projectId
        }
        return await send(payload)
    }

    func checkpointDiff(projectId: Int, checkpointId: String, path: String, workTree: String) async -> CodingAgentCommandResult {
        await send([
            "cmd": "checkpointDiff",
            "projectId": projectId,
            "checkpointId": checkpointId,
            "path": path,
            "workTree": workTree,
        ])
    }

    func checkpointDecide(
        projectId: Int,
        decision: String,
        checkpointId: String? = nil,
        path: String? = nil,
        workTree: String? = nil
    ) async -> CodingAgentCommandResult {
        var payload: [String: Any] = [
            "cmd": "checkpointDecide",
            "projectId": projectId,
            "decision": decision,
        ]
        if let checkpointId, !checkpointId.isEmpty { payload["checkpointId"] = checkpointId }
        if let path, !path.isEmpty { payload["path"] = path }
        if let workTree, !workTree.isEmpty { payload["workTree"] = workTree }
        return await send(payload)
    }

    func release(projectId: Int) async {
        _ = await send(["cmd": "release", "projectId": projectId])
    }

    private func send(_ payload: [String: Any]) async -> CodingAgentCommandResult {
        do {
            try await ensureStarted()
        } catch {
            return CodingAgentCommandResult(ok: false, error: error.localizedDescription)
        }

        let id = UUID().uuidString.lowercased()
        var message = payload
        message["id"] = id

        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            do {
                try write(message)
            } catch {
                pending.removeValue(forKey: id)
                continuation.resume(
                    returning: CodingAgentCommandResult(ok: false, error: error.localizedDescription)
                )
            }
        }
    }

    private func ensureStarted() async throws {
        if isReady, process?.isRunning == true {
            return
        }
        if let startTask {
            try await startTask.value
            return
        }

        let task = Task { @MainActor in
            try await self.launch()
        }
        startTask = task
        do {
            try await task.value
        } catch {
            startTask = nil
            throw error
        }
    }

    private func launch() async throws {
        guard let agent = Self.agentExecutable() else {
            throw CodingAgentLaunchError.agentMissing
        }

        let process = Process()
        process.executableURL = agent
        process.currentDirectoryURL = agent.deletingLastPathComponent()
        // GUI launches do not inherit the user's terminal PATH. Reuse the
        // terminal's tool discovery (Homebrew, Cargo and Node managers).
        let entries = await Task.detached {
            ProjectTerminalEnvironment.environment(for: agent.deletingLastPathComponent().path)
        }.value
        process.environment = Dictionary(entries.compactMap { entry in
            guard let separator = entry.firstIndex(of: "=") else { return nil }
            return (String(entry[..<separator]), String(entry[entry.index(after: separator)...]))
        }, uniquingKeysWith: { _, latest in latest })

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.consume(data)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.handleTermination()
            }
        }

        stdoutBuffer = CodingAgentLineBuffer()
        self.process = process
        stdinHandle = stdinPipe.fileHandleForWriting
        isReady = false

        try process.run()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if self.isReady {
                continuation.resume()
                return
            }
            self.startContinuation = continuation
            self.timeoutTask?.cancel()
            self.timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let waiting = self.startContinuation else { return }
                self.startContinuation = nil
                waiting.resume(throwing: CodingAgentLaunchError.timedOut)
            }
        }
    }

    private func write(_ message: [String: Any]) throws {
        guard let stdinHandle else {
            throw CodingAgentLaunchError.failed("Coding agent is not running.")
        }
        guard JSONSerialization.isValidJSONObject(message),
              var data = try? JSONSerialization.data(withJSONObject: message)
        else {
            throw CodingAgentLaunchError.failed("Could not encode the coding agent command.")
        }
        data.append(0x0A)
        try stdinHandle.write(contentsOf: data)
    }

    private func consume(_ bytes: Data) {
        for rawLine in stdoutBuffer.append(bytes) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let kind = object["kind"] as? String
            else {
                continue
            }
            handle(kind: kind, object: object)
        }
    }

    private func handle(kind: String, object: [String: Any]) {
        switch kind {
        case "ready":
            isReady = true
            timeoutTask?.cancel()
            startContinuation?.resume()
            startContinuation = nil
        case "fatal":
            let message = object["error"] as? String ?? "Coding agent failed to start."
            failStartup(CodingAgentLaunchError.failed(message))
            failPending(message)
        case "reply":
            let id = object["id"] as? String
            let ok = object["ok"] as? Bool ?? false
            let error = object["error"] as? String
            if let id, let continuation = pending.removeValue(forKey: id) {
                let data = object["data"] as? [String: Any]
                let listed = Self.parseCheckpointList(data)
                    continuation.resume(
                    returning: CodingAgentCommandResult(
                        ok: ok,
                        error: error,
                        message: (data?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                        runId: (data?["runId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                        checkpoints: listed.checkpoints,
                        pendingCount: listed.pendingCount,
                        diff: Self.parseCheckpointDiff(data),
                        runtimeInfo: data.flatMap { $0["hostVersion"] == nil ? nil : CodingRuntimeInfo($0) },
                        outcome: data?["outcome"] as? String,
                        codexAccount: data.flatMap(CodexAccountSnapshot.init),
                        codexLogin: (data?["login"] as? [String: Any]).flatMap(CodexLogin.init),
                        models: CodingModelOption.parse(data)
                    )
                )
            }
        case "event":
            let projectId = object["projectId"] as? Int ?? (object["projectId"] as? NSNumber)?.intValue
            if let projectId, let payload = object["payload"] as? [String: Any] {
                publishEvent(projectId: projectId, payload: payload)
            }
        case "codexAccountEvent":
            if let payload = object["payload"] as? [String: Any] { onCodexAccountEvent?(payload) }
        default:
            break
        }
    }

    private func handleTermination() {
        isReady = false
        process = nil
        stdinHandle = nil
        startTask = nil
        failStartup(CodingAgentLaunchError.failed("Coding agent stopped."))
        failPending("Coding agent stopped.")
        onCodexAccountEvent?(["method": "transport/disconnected"])
    }

    private func failStartup(_ error: Error) {
        timeoutTask?.cancel()
        startContinuation?.resume(throwing: error)
        startContinuation = nil
    }

    private func failPending(_ message: String) {
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values {
            continuation.resume(returning: CodingAgentCommandResult(ok: false, error: message))
        }
    }

    static func parseCheckpointList(_ data: [String: Any]?) -> (checkpoints: [CodingCheckpoint], pendingCount: Int) {
        let rows = data?["checkpoints"] as? [[String: Any]] ?? []
        let checkpoints = rows.compactMap { row -> CodingCheckpoint? in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let files = (row["files"] as? [[String: Any]] ?? []).compactMap { file -> CodingCheckpointFile? in
                guard let path = file["path"] as? String, !path.isEmpty else { return nil }
                return CodingCheckpointFile(
                    workTree: file["workTree"] as? String ?? "",
                    folderName: file["folderName"] as? String ?? "",
                    path: path,
                    oldPath: file["oldPath"] as? String,
                    absolutePath: file["absolutePath"] as? String ?? "",
                    status: file["status"] as? String ?? "modified"
                )
            }
            return CodingCheckpoint(
                id: id,
                title: (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Coding task",
                task: row["task"] as? String ?? "",
                createdAt: (row["createdAt"] as? NSNumber)?.doubleValue ?? 0,
                files: files
            )
        }
        let pendingCount = (data?["pendingCount"] as? NSNumber)?.intValue ?? checkpoints.reduce(0) { $0 + $1.files.count }
        return (checkpoints, pendingCount)
    }

    private static func parseCheckpointDiff(_ data: [String: Any]?) -> CodingCheckpointDiff? {
        guard let data, data["diff"] != nil || data["isBinary"] != nil else { return nil }
        guard data["path"] is String || data["diff"] is String else { return nil }
        return CodingCheckpointDiff(
            path: data["path"] as? String ?? "",
            absolutePath: data["absolutePath"] as? String ?? "",
            folderName: data["folderName"] as? String ?? "",
            status: data["status"] as? String ?? "modified",
            diff: data["diff"] as? String ?? "",
            isBinary: data["isBinary"] as? Bool ?? false
        )
    }

    private static func agentExecutable() -> URL? {
        WebuildfySidecarLocator.url(for: .agent)
    }
}
