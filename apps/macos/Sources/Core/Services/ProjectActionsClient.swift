import Foundation

/// JSON sidecar matching Electron's project action controller + process manager.
@MainActor
final class ProjectActionsClient {
    static let shared = ProjectActionsClient()

    private struct StatusObserver {
        weak var owner: AnyObject?
        let receive: (Int, [String: Any]) -> Void
    }

    private var statusObservers: [ObjectIdentifier: StatusObserver] = [:]

    /// Workspace State initial values can be constructed and discarded during a
    /// SwiftUI redraw. Each surviving workspace must retain its own subscription.
    func observeStatusEvents(owner: AnyObject, receive: @escaping (Int, [String: Any]) -> Void) {
        statusObservers = statusObservers.filter { $0.value.owner != nil }
        statusObservers[ObjectIdentifier(owner)] = StatusObserver(owner: owner, receive: receive)
    }

    func publishStatusEvent(projectId: Int, payload: [String: Any]) {
        statusObservers = statusObservers.filter { $0.value.owner != nil }
        // Copy before callbacks, which may themselves register a workspace.
        let receivers = statusObservers.values.map(\.receive)
        for receive in receivers { receive(projectId, payload) }
    }

    private var process: Process?
    private var stdinHandle: FileHandle?
    private let transport = ProjectActionsTransport()
    private var pending: [String: CheckedContinuation<ProjectActionsCommandResult, Never>] = [:]
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var startTask: Task<Void, Error>?
    private var isReady = false
    private var configuredPath: String?
    /// Projects served by the running host. Mirrors the Rust desktop client so a
    /// whole-app quit can stop every dev server this session started.
    private var activeProjects: Set<Int> = []
    private var isShuttingDown = false

    private init() {}

    var hostIsRunning: Bool { process?.isRunning == true }

    func configure(databasePath: String) async -> ProjectActionsCommandResult {
        configuredPath = databasePath
        return await send([
            "cmd": "configure",
            "databasePath": databasePath,
        ])
    }

    func list(project: [String: Any], projectId: Int) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "list",
            "projectId": projectId,
            "project": project,
        ])
    }

    func create(project: [String: Any], payload: [String: Any]) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "create",
            "project": project,
            "payload": payload,
        ])
    }

    func update(project: [String: Any], payload: [String: Any]) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "update",
            "project": project,
            "payload": payload,
        ])
    }

    func delete(projectId: Int, actionId: Int) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "delete",
            "projectId": projectId,
            "actionId": actionId,
        ])
    }

    func run(project: [String: Any], actionId: Int) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "run",
            "actionId": actionId,
            "project": project,
        ])
    }

    func stop(projectId: Int, actionId: Int) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "stop",
            "projectId": projectId,
            "actionId": actionId,
        ])
    }

    func runStartup(project: [String: Any], projectId: Int) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "runStartup",
            "projectId": projectId,
            "project": project,
        ])
    }

    func stopAll(projectId: Int) async -> ProjectActionsCommandResult {
        await send(["cmd": "stopAll", "projectId": projectId])
    }

    func runClose(project: [String: Any], projectId: Int) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "runClose",
            "projectId": projectId,
            "project": project,
        ])
    }

    func getLogs(projectId: Int, actionId: Int) async -> ProjectActionsCommandResult {
        await send([
            "cmd": "getLogs",
            "projectId": projectId,
            "actionId": actionId,
        ])
    }

    func setVoiceSessionActive(_ active: Bool) async {
        _ = await send(["cmd": "setVoiceSessionActive", "active": active])
    }

    private func send(_ payload: [String: Any]) async -> ProjectActionsCommandResult {
        if isShuttingDown {
            return ProjectActionsCommandResult(ok: false, error: "The app is closing.")
        }
        if let projectId = payload["projectId"] as? Int
            ?? (payload["projectId"] as? NSNumber)?.intValue {
            activeProjects.insert(projectId)
        }
        do {
            try await ensureStarted()
        } catch {
            return ProjectActionsCommandResult(ok: false, error: error.localizedDescription)
        }

        let id = UUID().uuidString.lowercased()
        var message = payload
        message["id"] = id

        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            guard let stdinHandle else {
                pending.removeValue(forKey: id)
                continuation.resume(returning: ProjectActionsCommandResult(ok: false, error: "Project actions host is not running."))
                return
            }
            transport.write(message, to: stdinHandle) { [weak self] error in
                Task { @MainActor in
                    guard let error, let waiting = self?.pending.removeValue(forKey: id) else { return }
                    waiting.resume(returning: ProjectActionsCommandResult(ok: false, error: error.localizedDescription))
                }
            }
        }
    }

    /// Send to an already-running host with a deadline. The quit path uses this
    /// so a wedged host cannot hold application termination forever.
    private func sendRaw(
        _ payload: [String: Any],
        timeout: TimeInterval
    ) async -> ProjectActionsCommandResult {
        guard let stdinHandle else {
            return ProjectActionsCommandResult(ok: false, error: "Project actions host is not running.")
        }
        let id = UUID().uuidString.lowercased()
        var message = payload
        message["id"] = id
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            transport.write(message, to: stdinHandle) { [weak self] error in
                Task { @MainActor in
                    guard let error, let waiting = self?.pending.removeValue(forKey: id) else { return }
                    waiting.resume(returning: ProjectActionsCommandResult(ok: false, error: error.localizedDescription))
                }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, timeout) * 1_000_000_000))
                guard let waiting = self?.pending.removeValue(forKey: id) else { return }
                waiting.resume(returning: ProjectActionsCommandResult(
                    ok: false,
                    error: "Project actions did not respond while the app was closing."
                ))
            }
        }
    }

    /// Stop every dev server this session started, then let the host exit.
    /// Called when the whole app quits. Mirrors the Rust desktop client's drop
    /// cleanup, and the host also stops its process groups when stdin closes.
    func shutdown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        defer { isShuttingDown = false }
        guard process?.isRunning == true, stdinHandle != nil else {
            isReady = false
            process = nil
            stdinHandle = nil
            activeProjects.removeAll()
            return
        }

        let deadline = Date().addingTimeInterval(5)
        for projectId in activeProjects {
            let remaining = max(0.2, deadline.timeIntervalSinceNow)
            _ = await sendRaw(
                ["cmd": "stopAll", "projectId": projectId],
                timeout: min(2, remaining)
            )
        }

        // Closing stdin ends the host's request loop after it drains queued work.
        if let stdinHandle {
            try? stdinHandle.close()
        }
        stdinHandle = nil
        let exitDeadline = Date().addingTimeInterval(2)
        while process?.isRunning == true, Date() < exitDeadline {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if process?.isRunning == true {
            process?.terminate()
        }
        process = nil
        isReady = false
        startTask = nil
        activeProjects.removeAll()
        failPending("The app is closing.")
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
        guard let executable = Self.hostExecutable() else {
            throw ProjectActionsLaunchError.hostMissing
        }

        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = executable.deletingLastPathComponent()

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let transport = transport
        transport.reset()
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            transport.consume(data) { objects in
                // The read queue is serial. Preserve its order on the main queue
                // so a delayed "running" event cannot clear output already shown.
                DispatchQueue.main.async {
                    for object in objects {
                        guard let kind = object["kind"] as? String else { continue }
                        self?.handle(kind: kind, object: object)
                    }
                }
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                self?.handleTermination()
            }
        }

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
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let waiting = self.startContinuation else { return }
                self.startContinuation = nil
                waiting.resume(throwing: ProjectActionsLaunchError.timedOut)
            }
        }

        // A restarted host (a crash, or the quit cleanup above) has no database.
        // Configure it here so callers never have to notice the host restarted.
        if let configuredPath {
            let configured = await sendRaw(
                ["cmd": "configure", "databasePath": configuredPath],
                timeout: 10
            )
            guard configured.ok else {
                process.terminate()
                self.process = nil
                stdinHandle = nil
                isReady = false
                throw ProjectActionsLaunchError.failed(
                    configured.error ?? "Could not configure project actions."
                )
            }
        }
    }

    private func handle(kind: String, object: [String: Any]) {
        switch kind {
        case "ready":
            isReady = true
            startContinuation?.resume()
            startContinuation = nil
        case "fatal":
            let message = object["error"] as? String ?? "Project actions host failed."
            failStartup(ProjectActionsLaunchError.failed(message))
            failPending(message)
        case "reply":
            let id = object["id"] as? String
            let ok = object["ok"] as? Bool ?? false
            let error = object["error"] as? String
            if let id, let continuation = pending.removeValue(forKey: id) {
                let data = object["data"] as? [String: Any]
                continuation.resume(returning: Self.parseReply(ok: ok, error: error, data: data))
            }
        case "event":
            let projectId = object["projectId"] as? Int ?? (object["projectId"] as? NSNumber)?.intValue
            if let projectId, let payload = object["payload"] as? [String: Any] {
                publishStatusEvent(projectId: projectId, payload: payload)
            }
        default:
            break
        }
    }

    private func handleTermination() {
        isReady = false
        process = nil
        stdinHandle = nil
        startTask = nil
        failStartup(ProjectActionsLaunchError.failed("Project actions host stopped."))
        failPending("Project actions host stopped.")
    }

    private func failStartup(_ error: Error) {
        startContinuation?.resume(throwing: error)
        startContinuation = nil
    }

    private func failPending(_ message: String) {
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values {
            continuation.resume(returning: ProjectActionsCommandResult(ok: false, error: message))
        }
    }

    static func parseReply(ok: Bool, error: String?, data: [String: Any]?) -> ProjectActionsCommandResult {
        var result = ProjectActionsCommandResult(ok: ok, error: error)
        guard let data else { return result }

        if let rows = data["actions"] as? [[String: Any]] {
            result.actions = rows.compactMap(parseAction)
        }
        if let row = data["action"] as? [String: Any], let action = parseAction(row) {
            result.action = action
        }
        if let output = data["output"] as? String {
            result.logs = output
        }
        if let running = data["isRunning"] as? Bool {
            result.logsRunning = running
        }
        if let count = data["stoppedCount"] as? Int {
            result.stoppedCount = count
        } else if let count = data["stoppedCount"] as? NSNumber {
            result.stoppedCount = count.intValue
        }
        if let rows = data["results"] as? [[String: Any]] {
            let failures = rows.filter { $0["success"] as? Bool == false }
            result.hookFailures = failures.map { failure in
                ProjectActionHookFailure(
                    actionId: failure["actionId"] as? Int ?? (failure["actionId"] as? NSNumber)?.intValue,
                    name: failure["name"] as? String ?? "Project action",
                    message: failure["error"] as? String ?? "Could not finish."
                )
            }
            if !result.hookFailures.isEmpty {
                result.ok = false
                result.error = result.hookFailures
                    .map { "\($0.name): \($0.message)" }
                    .joined(separator: "\n")
            }
        }
        return result
    }

    static func parseAction(_ row: [String: Any]) -> ProjectAction? {
        guard let id = row["id"] as? Int ?? (row["id"] as? NSNumber)?.intValue,
              let projectId = row["projectId"] as? Int ?? (row["projectId"] as? NSNumber)?.intValue,
              let name = row["name"] as? String,
              let command = row["command"] as? String
        else { return nil }

        return ProjectAction(
            id: id,
            projectId: projectId,
            name: name,
            command: command,
            previewUrl: row["previewUrl"] as? String,
            workingDirectory: row["workingDirectory"] as? String,
            runOnStartup: row["runOnStartup"] as? Bool ?? false,
            runOnClose: row["runOnClose"] as? Bool ?? false,
            isLongRunning: row["isLongRunning"] as? Bool ?? true,
            sortOrder: row["sortOrder"] as? Int ?? (row["sortOrder"] as? NSNumber)?.intValue ?? 0,
            createdAt: row["createdAt"] as? String ?? "",
            status: row["status"] as? String ?? "idle",
            livePreviewUrl: row["livePreviewUrl"] as? String,
            previewReady: row["previewReady"] as? Bool ?? false
        )
    }

    static func hostExecutable() -> URL? {
        WebuildfySidecarLocator.url(for: .actions)
    }
}

/// Frame raw bytes before decoding: pipe reads can split both JSON and UTF-8.
/// Parsing and pipe writes must never occupy the main actor during a build.
struct ProjectActionsMessageDecoder {
    private var buffer = Data()

    mutating func consume(_ data: Data) -> [[String: Any]] {
        buffer.append(data)
        var objects: [[String: Any]] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[..<newline]
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                objects.append(object)
            }
            buffer.removeSubrange(...newline)
        }
        return objects
    }
}

private final class ProjectActionsTransport: @unchecked Sendable {
    private let readQueue = DispatchQueue(label: "webuildfy.actions.read", qos: .utility)
    private let writeQueue = DispatchQueue(label: "webuildfy.actions.write", qos: .utility)
    private var decoder = ProjectActionsMessageDecoder()

    func reset() {
        readQueue.async { self.decoder = ProjectActionsMessageDecoder() }
    }

    func consume(_ data: Data, completion: @escaping ([[String: Any]]) -> Void) {
        readQueue.async {
            let objects = self.decoder.consume(data)
            if !objects.isEmpty { completion(objects) }
        }
    }

    func write(_ message: [String: Any], to handle: FileHandle, completion: @escaping (Error?) -> Void) {
        writeQueue.async {
            do {
                var data = try JSONSerialization.data(withJSONObject: message)
                data.append(0x0A)
                try handle.write(contentsOf: data)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }
}
