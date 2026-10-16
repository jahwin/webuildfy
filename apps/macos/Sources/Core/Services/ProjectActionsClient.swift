import Foundation

/// JSON sidecar matching Electron's project action controller + process manager.
@MainActor
final class ProjectActionsClient {
    static let shared = ProjectActionsClient()

    var onStatusEvent: ((Int, [String: Any]) -> Void)?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = ""
    private var pending: [String: CheckedContinuation<ProjectActionsCommandResult, Never>] = [:]
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var startTask: Task<Void, Error>?
    private var isReady = false
    private var configuredPath: String?

    private init() {}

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
            do {
                try write(message)
            } catch {
                pending.removeValue(forKey: id)
                continuation.resume(
                    returning: ProjectActionsCommandResult(ok: false, error: error.localizedDescription)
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

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                self?.consume(text)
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
    }

    private func write(_ message: [String: Any]) throws {
        guard let stdinHandle else {
            throw ProjectActionsLaunchError.failed("Project actions host is not running.")
        }
        guard JSONSerialization.isValidJSONObject(message),
              var data = try? JSONSerialization.data(withJSONObject: message)
        else {
            throw ProjectActionsLaunchError.failed("Could not encode project actions command.")
        }
        data.append(0x0A)
        try stdinHandle.write(contentsOf: data)
    }

    private func consume(_ text: String) {
        stdoutBuffer.append(text)
        while let newline = stdoutBuffer.firstIndex(of: "\n") {
            let line = String(stdoutBuffer[..<newline]).trimmingCharacters(in: .whitespacesAndNewlines)
            stdoutBuffer.removeSubrange(...newline)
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
                onStatusEvent?(projectId, payload)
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
