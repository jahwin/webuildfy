import Foundation
import Observation

@MainActor
@Observable
final class MobilePreviewConnection {
    struct Request: Equatable {
        let id: String
        let projectId: Int
        let ice: [MobilePreviewICEServer]
        var offer: String?
    }

    private(set) var request: Request?
    private var socket: URLSessionWebSocketTask?
    private weak var codingWorkspace: ProjectWorkspaceViewModel?
    private var codingWorkspaceSession: String?
    private var handledCommands: Set<String> = []

    func listen(connection: MobileCatalogConnection, databaseURL: URL, appState: AppState) async {
        let endpoint = connection.endpoint.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("preview/mac")
        while !Task.isCancelled {
            var urlRequest = URLRequest(url: endpoint)
            urlRequest.setValue("Bearer \(connection.roomKey)", forHTTPHeaderField: "Authorization")
            let socket = URLSession.shared.webSocketTask(with: urlRequest)
            socket.maximumMessageSize = 128 * 1024
            self.socket = socket
            socket.resume()

            do {
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        guard case .string(let text) = try await socket.receive() else { break }
                        let signal = try JSONDecoder().decode(Signal.self, from: Data(text.utf8))
                        try Task.checkCancellation()
                        switch signal.type {
                        case "open":
                            guard let projectId = signal.projectId.flatMap(Int.init),
                                  let project = try? ProjectStore.fetchById(databaseURL: databaseURL, id: projectId),
                                  project.spaceId != nil, project.pathExists else {
                                try await send(Signal(type: "ended", id: signal.id, detail: "This project is unavailable on the Mac."))
                                continue
                            }
                            let ice = MobilePreviewICEServer.configuredServers(databaseURL: databaseURL)
                            try await send(Signal(type: "ready", id: signal.id, ice: ice.first, iceServers: ice))
                            try Task.checkCancellation()
                            handledCommands.removeAll()
                            request = Request(id: signal.id, projectId: projectId, ice: ice)
                            if case .projectTalk = appState.route {
                                // The existing workspace handles a project switch and its close actions.
                            } else {
                                openProject(projectId, databaseURL: databaseURL, appState: appState)
                            }
                        case "offer":
                            if request?.id == signal.id, let sdp = signal.sdp {
                                request?.offer = sdp
                            }
                        case "ended":
                            if request?.id == signal.id { request = nil }
                        case "coding-send", "coding-stop", "coding-approval", "project-close", "voice-request":
                            guard request?.id == signal.id, let commandId = signal.commandId,
                                  handledCommands.count < 512, handledCommands.insert(commandId).inserted else { continue }
                            Task {
                                if signal.type == "voice-request" {
                                    await handleVoiceRequest(signal, commandId: commandId, key: connection.voiceKey)
                                } else {
                                    await handleCodingCommand(signal, commandId: commandId, appState: appState)
                                }
                            }
                        default:
                            break
                        }
                    }
                } onCancel: {
                    socket.cancel(with: .goingAway, reason: nil)
                }
            } catch {
                // Reconnect while catalog sharing is enabled.
            }

            socket.cancel(with: .goingAway, reason: nil)
            if self.socket === socket {
                self.socket = nil
                request = nil
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func openProject(_ projectId: Int, databaseURL: URL, appState: AppState) {
        try? ProjectStore.touchLastOpened(databaseURL: databaseURL, projectId: projectId)
        appState.notifyProjectsDidChange()
        appState.navigate(to: .projectTalk(projectId: projectId))
    }

    func answer(id: String, sdp: String) async throws {
        guard request?.id == id else { throw CancellationError() }
        try await send(Signal(type: "answer", id: id, sdp: sdp))
    }

    func status(id: String, detail: String) async throws {
        guard request?.id == id else { throw CancellationError() }
        try await send(Signal(type: "status", id: id, detail: detail))
    }

    func frameAvailable(id: String) async throws {
        guard request?.id == id else { throw CancellationError() }
        try await send(Signal(type: "frame", id: id))
    }

    func videoError(id: String) async {
        guard request?.id == id else { return }
        try? await send(Signal(type: "video-error", id: id, detail: "The Mac couldn’t start the preview stream."))
    }

    func shareCodingState(_ workspace: ProjectWorkspaceViewModel, id: String) async {
        guard request?.id == id else { return }
        codingWorkspace = workspace
        codingWorkspaceSession = id
        workspace.mobileVoiceNarration = CodingVoiceNarration()
        workspace.mobileVoiceCues = []
        for run in workspace.codingRuns where run.status == "working" {
            _ = workspace.mobileVoiceNarration?.ingest(
                CodingProgressSnapshot(runId: run.runId, status: run.status, lastCommand: run.lastCommand),
                now: Date().timeIntervalSince1970
            )
        }
        defer {
            if codingWorkspaceSession == id {
                workspace.mobileVoiceNarration = nil
                workspace.mobileVoiceCues = []
                codingWorkspace = nil
                codingWorkspaceSession = nil
            }
        }

        var previous: MobileCodingState?
        do {
            while request?.id == id, !Task.isCancelled {
                let due = workspace.mobileVoiceNarration?.collectDue(now: Date().timeIntervalSince1970) ?? []
                workspace.appendMobileVoiceCues(due)
                let state = MobileCodingState(workspace: workspace)
                if state != previous {
                    try await send(Signal(type: "coding-state", id: id, coding: state))
                    previous = state
                }
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch {
            // The WebSocket receive loop handles disconnects.
        }
    }

    private func handleVoiceRequest(_ signal: Signal, commandId: String, key: Data) async {
        guard request?.id == signal.id, codingWorkspaceSession == signal.id,
              let workspace = codingWorkspace, !workspace.isEndingSession,
              let box = signal.box,
              let reply = await MobileVoiceBridge.handle(
                box: box, key: key, session: signal.id, command: commandId, workspace: workspace
              ), request?.id == signal.id else { return }
        try? await send(Signal(type: "voice-reply", id: signal.id, commandId: commandId, box: reply))
    }

    private func handleCodingCommand(_ signal: Signal, commandId: String, appState: AppState) async {
        guard request?.id == signal.id else { return }
        var reply = Signal(type: "coding-reply", id: signal.id, commandId: commandId, ok: false)
        if codingWorkspaceSession == signal.id, let workspace = codingWorkspace,
           workspace.project != nil, !workspace.isLoading, !workspace.isEndingSession {
            if signal.type == "project-close" {
                guard let projectId = request?.projectId else { return }
                let closed = await workspace.prepareEndSession()
                reply.ok = closed
                reply.detail = workspace.endSessionError
                if request?.id == signal.id { try? await send(reply) }
                if closed, appState.route == .projectTalk(projectId: projectId) {
                    if let space = workspace.endSessionSpaceId() {
                        appState.navigate(to: .projects(spaceId: space))
                    } else {
                        appState.navigate(to: .starter)
                    }
                }
                return
            }

            switch signal.type {
            case "coding-send":
                if let prompt = signal.prompt, prompt.utf8.count <= 16 * 1024,
                   MobileCodingState.canSend(workspace) {
                    reply.ok = await workspace.sendCodingPrompt(prompt)
                    if reply.ok != true { reply.detail = workspace.codingAgentError ?? "The Mac couldn’t start the task." }
                } else {
                    reply.detail = "The coding agent is busy. Wait for the current task to finish or stop it."
                }
            case "coding-approval":
                if let approvalId = signal.approvalId, let decision = signal.decision,
                   decision == "approve" || decision == "decline" {
                    reply.ok = await workspace.decideCodingApproval(revision: approvalId, approved: decision == "approve")
                }
                if reply.ok != true { reply.detail = "This approval is no longer available or could not be answered." }
            case "coding-stop":
                if let runId = signal.runId {
                    let result = await workspace.stopMobileCodingRun(runId)
                    reply.ok = result.ok
                    reply.detail = result.error
                }
            default:
                break
            }
        } else {
            reply.detail = "The project isn’t ready on the Mac."
        }
        guard request?.id == signal.id else { return }
        reply.detail = reply.detail.map { String($0.prefix(1024)) }
        try? await send(reply)
    }

    func end(id: String, detail: String) async {
        guard request?.id == id else { return }
        request = nil
        try? await send(Signal(type: "ended", id: id, detail: detail))
    }

    private func send(_ signal: Signal) async throws {
        guard let socket else { throw URLError(.notConnectedToInternet) }
        let data = try JSONEncoder().encode(signal)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private struct Signal: Codable {
        let type: String
        let id: String
        var projectId: String? = nil
        var sdp: String? = nil
        var detail: String? = nil
        var ice: MobilePreviewICEServer? = nil
        var iceServers: [MobilePreviewICEServer]? = nil
        var commandId: String? = nil
        var prompt: String? = nil
        var runId: String? = nil
        var approvalId: UUID? = nil
        var decision: String? = nil
        var ok: Bool? = nil
        var coding: MobileCodingState? = nil
        var box: String? = nil
    }
}

struct MobilePreviewICEServer: Codable, Equatable {
    let urls: String
    var username: String?
    var credential: String?

    static let settingsKey = "mobile_preview_ice_servers"

    static func parseList(_ json: String) -> [Self]? {
        guard let servers = try? JSONDecoder().decode([Self].self, from: Data(json.utf8)),
              servers.count <= 8, servers.allSatisfy({ $0.isValid }) else { return nil }
        return servers
    }

    static func savedJSON(databaseURL: URL) throws -> String? {
        try SettingsKeyValueStore.readValue(databaseURL: databaseURL, key: settingsKey)
    }

    static func configuredServers(databaseURL: URL) -> [Self] {
        if let saved = try? savedJSON(databaseURL: databaseURL), let servers = parseList(saved) {
            return servers
        }
        let environment = ProcessInfo.processInfo.environment
        let file = DatabasePaths.applicationSupportDirectory.appendingPathComponent("preview-ice.json")
        if let json = environment["STUDIO_WEBRTC_ICE_SERVERS"] ?? (try? String(contentsOf: file, encoding: .utf8)),
           let servers = parseList(json) {
            return servers
        }
        return fromEnvironment().map { [$0] } ?? []
    }

    private var isValid: Bool {
        guard urls.utf8.count <= 512,
              urls.range(of: #"^(stuns?|turns?):\S+$"#, options: .regularExpression) != nil else { return false }
        if urls.hasPrefix("turn") {
            guard let username, let credential else { return false }
            return (1...256).contains(username.utf8.count) && (1...512).contains(credential.utf8.count)
        }
        return true
    }

    static func fromEnvironment() -> Self? {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["WEBUILDFY_PREVIEW_ICE_URL"],
              url.range(of: #"^(stuns?|turns?):\S+$"#, options: .regularExpression) != nil else { return nil }
        if url.hasPrefix("turn") {
            guard let username = environment["WEBUILDFY_PREVIEW_ICE_USERNAME"], !username.isEmpty,
                  let credential = environment["WEBUILDFY_PREVIEW_ICE_CREDENTIAL"], !credential.isEmpty else { return nil }
            return Self(urls: url, username: username, credential: credential)
        }
        return Self(urls: url)
    }

    var webKitArguments: [String: String] {
        var arguments = ["urls": urls]
        arguments["username"] = username
        arguments["credential"] = credential
        return arguments
    }
}
