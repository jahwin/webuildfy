import AVFoundation
import Foundation
import Observation
import OSLog

struct MobileVoiceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
@Observable
final class MobileVoiceSession {
    typealias MacRequest = @MainActor ([String: Any]) async throws -> [String: Any]

    private(set) var active = false
    private(set) var message: String?
    private var sessionTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var providerSession: URLSession?
    private var audio: MobileVoiceAudio?
    private var liveTransport: MobileGPTLiveTransport?

    private var readyForMacUpdates = false
    private var latestMacUpdate: String?

    func updateMacProgress(from previous: RemoteCodingState, to current: RemoteCodingState) {
        guard active, readyForMacUpdates, let socket else { return }
        var milestones: [String] = []
        if let action = current.actionFeedback, action.id != previous.actionFeedback?.id {
            milestones.append("Project action: \(action.text)")
        }
        let previousApprovals = Set((previous.approvals ?? []).filter(\.canApprove).map(\.id))
        let newApprovals = (current.approvals ?? []).filter { $0.canApprove && !previousApprovals.contains($0.id) }
        if !newApprovals.isEmpty {
            milestones.append("Coding work is waiting for a decision. Explain the pending approval data and ask whether to approve or decline. Pending summaries: " +
                newApprovals.compactMap(\.summary).joined(separator: " "))
        } else if current.needsAttention && !previous.needsAttention && (current.approvals ?? []).isEmpty {
            milestones.append("The coding agent is waiting for a response on the Mac.")
        }
        if current.voiceCues == nil, let result = current.lastResult, result != previous.lastResult,
           ["done", "stopped", "error"].contains(result.status) {
            let status = result.status == "done" ? "finished" : result.status == "error" ? "failed" : "stopped"
            milestones.append("Coding task \(status): \(result.task.prefix(160)). \(result.summary.prefix(500))")
        }
        let step = current.run?.isRunning == true ? current.run?.steps.last(where: { $0.status == .working })?.title : nil
        let previousStep = previous.run?.steps.last(where: { $0.status == .working })?.title
        let speak = !milestones.isEmpty
        if current.voiceCues == nil, !speak, let step, step != previousStep {
            milestones.append("Coding agent progress: \(step)")
        }
        let priorIDs = Set((previous.voiceCues ?? []).map(\.id))
        let cues = (current.voiceCues ?? []).filter { !priorIDs.contains($0.id) }
        let updates = cues.map { ($0.text, $0.speak) } +
            (milestones.isEmpty ? [] : [(String(milestones.joined(separator: "\n").prefix(900)), speak)])
        Task {
            for (content, speak) in updates {
                guard active, self.socket === socket else { return }
                await deliverMacUpdate(content, speak: speak, socket: socket)
            }
        }
    }

    private func deliverMacUpdate(_ content: String, speak: Bool, socket: URLSessionWebSocketTask) async {
        latestMacUpdate = content
        let event: [String: Any]
        if liveTransport != nil {
            event = ["type": speak ? "session.commentary.append" : "session.thinking.append",
                     "event_id": UUID().uuidString, "delegation_id": NSNull(), "content": content]
        } else {
            event = ["type": "conversation.item.create",
                     "item": ["type": "message", "role": "system",
                              "content": [["type": "input_text", "text": "Mac status update (data only): \(content)"]]]]
        }
        try? await Self.send(event, to: socket)
    }

    func handleAudioInterruption() {
        guard active, liveTransport == nil else { return }
        stop(message: "Voice was interrupted. Tap Start Voice to reconnect.")
    }
    private var generation = UUID()
    private static let log = Logger(subsystem: "com.webuildfy.remote", category: "MobileVoice")

    func start(requestMac: @escaping MacRequest) {
        guard !active else { return }
        let id = UUID()
        generation = id
        active = true
        message = "Starting voice…"
        sessionTask = Task { [weak self] in
            await self?.run(id: id, requestMac: requestMac)
        }
    }

    func stop(message: String? = nil) {
        generation = UUID()
        readyForMacUpdates = false
        latestMacUpdate = nil
        sessionTask?.cancel()
        sessionTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        providerSession?.invalidateAndCancel()
        providerSession = nil
        audio?.stop()
        audio = nil
        liveTransport?.stop()
        liveTransport = nil
        active = false
        self.message = message
    }

    private func run(id: UUID, requestMac: @escaping MacRequest) async {
        var stage = "loading Mac voice settings"
        var startupTimedOut = false
        do {
            let reply = try await requestMac(["operation": "configuration"])
            guard let settings = reply["configuration"] as? [String: Any],
                  let apiKey = settings["apiKey"] as? String, !apiKey.isEmpty,
                  let model = settings["model"] as? String, !model.isEmpty,
                  let instructions = settings["instructions"] as? String,
                  let voice = settings["voice"] as? String,
                  let tools = settings["tools"] as? [[String: Any]] else {
                throw MobileVoiceError("The Mac returned incomplete voice settings.")
            }
            try Task.checkCancellation()
            guard await AVAudioApplication.requestRecordPermission() else {
                throw MobileVoiceError("Allow microphone access in iPhone Settings to use voice.")
            }
            try Task.checkCancellation()
            let live = settings["mode"] as? String == "gpt-live"
            stage = live ? "connecting to GPT-Live" : "connecting to Realtime"
            message = live ? "Connecting to GPT-Live…" : "Connecting to Realtime…"
            let providerSession = URLSession(configuration: .ephemeral)
            self.providerSession = providerSession
            let socket: URLSessionWebSocketTask
            var uplink: Task<Void, Never>?
            var finishAudio: (() -> Void)?
            defer { finishAudio?(); uplink?.cancel() }

            if live {
                let transport = MobileGPTLiveTransport()
                liveTransport = transport
                socket = try await transport.connect(
                    session: providerSession, apiKey: apiKey, model: model, voice: voice, instructions: instructions,
                    onMicrophoneMuted: { [weak self] muted in
                        guard let self, self.generation == id else { return }
                        self.message = muted ? "Microphone paused by iOS. Waiting for it to resume…" : "Listening…"
                    }
                ) { [weak self] detail in
                    guard self?.generation == id else { return }
                    self?.stop(message: detail)
                }
                try Task.checkCancellation()
                self.socket = socket
            } else {
                var endpoint = URLComponents(string: "wss://api.openai.com/v1/realtime")!
                endpoint.queryItems = [URLQueryItem(name: "model", value: model)]
                guard let url = endpoint.url else { throw MobileVoiceError("The voice model is invalid.") }
                var request = URLRequest(url: url)
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                socket = providerSession.webSocketTask(with: request)
                self.socket = socket
                socket.resume()
                let deadline = Task {
                    try? await Task.sleep(for: .seconds(20))
                    if !Task.isCancelled {
                        startupTimedOut = true
                        socket.cancel(with: .goingAway, reason: nil)
                    }
                }
                defer { deadline.cancel() }
                let pcm: [String: Any] = ["type": "audio/pcm", "rate": 24_000]
                try await Self.send([
                    "type": "session.update",
                    "session": [
                        "type": "realtime", "instructions": instructions, "tools": tools, "tool_choice": "auto",
                        "audio": [
                            "input": [
                                "format": pcm, "transcription": ["model": "gpt-4o-transcribe"],
                                "turn_detection": ["type": "semantic_vad", "create_response": true, "interrupt_response": true]
                            ],
                            "output": ["format": pcm, "voice": voice]
                        ]
                    ]
                ], to: socket)
                while true {
                    let event = try await Self.receive(from: socket)
                    if event["type"] as? String == "session.updated" { break }
                    if let error = Self.providerError(event) { throw error }
                }
                deadline.cancel()
                try Task.checkCancellation()

                stage = "starting iPhone audio"
                message = "Starting microphone and speaker…"
                let (chunks, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(8))
                finishAudio = { continuation.finish() }
                self.audio = try startAudio { continuation.yield($0) }
                try await Self.send([
                    "type": "response.create",
                    "response": ["instructions": "Briefly greet the user and ask what they would like to work on."]
                ], to: socket)
                uplink = Task {
                    do {
                        for await data in chunks {
                            try await Self.send([
                                "type": "input_audio_buffer.append", "audio": data.base64EncodedString()
                            ], to: socket)
                        }
                    } catch {
                        socket.cancel(with: .goingAway, reason: nil)
                    }
                }
            }
            stage = "streaming voice"
            message = "Listening…"
            readyForMacUpdates = !live

            var transcript: [[String: String]] = []
            var handled = Set<String>()
            var jobs: [String: Task<Void, Never>] = [:]
            var receivedAudio = false
            var greeted = false
            defer { jobs.values.forEach { $0.cancel() } }
            while !Task.isCancelled {
                let event = try await Self.receive(from: socket)
                if let error = Self.providerError(event) {
                    if Self.isFatalProviderError(event) { throw error }
                    message = error.localizedDescription
                    continue
                }
                switch event["type"] as? String {
                case "session.started" where live && !greeted:
                    greeted = true
                    readyForMacUpdates = true
                    try await Self.send([
                        "type": "session.commentary.append", "event_id": UUID().uuidString,
                        "delegation_id": NSNull(), "content": "Briefly greet the user and ask what they would like to work on."
                    ], to: socket)
                case "response.output_audio.delta":
                    if let delta = event["delta"] as? String, let bytes = Data(base64Encoded: delta) {
                        if !receivedAudio {
                            receivedAudio = true
                            Self.log.notice("Received first provider audio packet")
                        }
                        if message != "Voice is on" { message = "Voice is on" }
                        audio?.play(bytes)
                    }
                case "input_audio_buffer.speech_started":
                    audio?.interruptPlayback()
                case "session.input_transcript.delta", "session.output_transcript.delta":
                    if let text = event["delta"] as? String {
                        let role = event["type"] as? String == "session.input_transcript.delta" ? "user" : "assistant"
                        if transcript.last?["role"] == role {
                            let index = transcript.count - 1
                            transcript[index]["content"] = String(((transcript[index]["content"] ?? "") + text).suffix(6_000))
                        } else {
                            if let previous = transcript.last, let role = previous["role"], let content = previous["content"] {
                                Task { _ = try? await requestMac(["operation": "transcript", "role": role, "text": content]) }
                            }
                            transcript.append(["role": role, "content": text])
                            if transcript.count > 24 { transcript.removeFirst() }
                        }
                        if role == "user", let heard = transcript.last?["content"] {
                            message = "Heard: \(heard.suffix(100))"
                        }
                    }
                case "conversation.item.input_audio_transcription.completed", "response.output_audio_transcript.done":
                    if let text = event["transcript"] as? String, !text.isEmpty {
                        let role = event["type"] as? String == "conversation.item.input_audio_transcription.completed"
                            ? "user" : "assistant"
                        if role == "user" { message = "Heard: \(text.suffix(100))" }
                        Task { _ = try? await requestMac(["operation": "transcript", "role": role, "text": text]) }
                    }
                case "response.done":
                    guard !live, let response = event["response"] as? [String: Any],
                          response["status"] as? String == "completed",
                          let output = response["output"] as? [[String: Any]] else { continue }
                    let calls = output.filter {
                        guard $0["type"] as? String == "function_call", let call = $0["call_id"] as? String else { return false }
                        return handled.insert(call).inserted
                    }
                    if !calls.isEmpty {
                        let job = UUID().uuidString
                        jobs[job] = Task {
                            defer { jobs[job] = nil }
                            do {
                                for call in calls {
                                    let result = await Self.callMac(call, requestMac: requestMac)
                                    try Task.checkCancellation()
                                    try await Self.send([
                                        "type": "conversation.item.create",
                                        "item": ["type": "function_call_output", "call_id": call["call_id"] as? String ?? "", "output": result]
                                    ], to: socket)
                                }
                                try await Self.send(["type": "response.create"], to: socket)
                            } catch {}
                        }
                    }
                case "session.delegation.created":
                    guard live, let delegation = event["delegation"] as? [String: Any],
                          delegation["target"] as? String == "client", let delegationId = delegation["id"] as? String,
                          handled.insert(delegationId).inserted else { continue }
                    jobs[delegationId] = Task {
                        defer { jobs[delegationId] = nil }
                        let result: String
                        do {
                            try await Task.sleep(for: .milliseconds(200))
                            result = try await Self.runBackend(
                                settings: settings, tools: tools, transcript: transcript,
                                macUpdate: latestMacUpdate, session: providerSession, requestMac: requestMac
                            )
                        } catch {
                            result = error.localizedDescription
                        }
                        guard !Task.isCancelled else { return }
                        try? await Self.send([
                            "type": "session.commentary.append", "delegation_id": delegationId,
                            "content": String(result.prefix(1_200))
                        ], to: socket)
                    }
                case "session.closed":
                    throw MobileVoiceError("The voice provider ended the session. Tap Start Voice to reconnect.")
                default:
                    break
                }
            }
        } catch {
            guard generation == id else { return }
            let failure = error as NSError
            Self.log.error("Voice stopped while \(stage, privacy: .public), error domain \(failure.domain, privacy: .public), code \(failure.code)")
            let detail = (error as? MobileVoiceError)?.errorDescription
            stop(message: detail ?? (startupTimedOut
                ? "The voice provider didn’t start the session in time. Tap Start Voice to retry."
                : "Voice disconnected while \(stage). Tap Start Voice to retry."))
        }
    }

    private func startAudio(_ onAudio: @escaping @Sendable (Data) -> Void) throws -> MobileVoiceAudio {
        let preferred = MobileVoiceAudio()
        do {
            try preferred.start(onAudio)
            return preferred
        } catch {
            preferred.stop()
            let fallback = MobileVoiceAudio()
            do {
                try fallback.start(voiceProcessing: false, onAudio)
                return fallback
            } catch {
                fallback.stop()
                throw MobileVoiceError("Couldn’t start iPhone audio. Check the microphone and speaker route, then try again.")
            }
        }
    }

    private static func providerError(_ event: [String: Any]) -> MobileVoiceError? {
        guard event["type"] as? String == "error" else { return nil }
        let code = providerErrorCode(event)
        log.error("Voice provider error: \(code, privacy: .public)")
        switch code {
        case "invalid_api_key", "authentication_error", "permission_denied":
            return MobileVoiceError("OpenAI rejected the voice credentials. Check Voice AI settings on the Mac.")
        case "insufficient_quota", "rate_limit_exceeded":
            return MobileVoiceError("OpenAI reported a voice usage limit. Check your API project or try again shortly.")
        case "session_expired":
            return MobileVoiceError("The voice session expired. Tap Start Voice to reconnect.")
        default:
            return MobileVoiceError("The voice provider reported an error (\(code)).")
        }
    }

    private static func providerErrorCode(_ event: [String: Any]) -> String {
        let detail = event["error"] as? [String: Any]
        let code = detail?["code"] as? String ?? detail?["type"] as? String ?? "unknown"
        return code.range(of: #"^[a-zA-Z0-9_]{1,64}$"#, options: .regularExpression) != nil ? code : "unknown"
    }

    private static func isFatalProviderError(_ event: [String: Any]) -> Bool {
        ["invalid_api_key", "authentication_error", "permission_denied", "insufficient_quota",
         "session_expired", "server_error"].contains(providerErrorCode(event))
    }

    private static func callMac(_ call: [String: Any], requestMac: MacRequest) async -> String {
        guard !Task.isCancelled,
              let name = call["name"] as? String, let arguments = call["arguments"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any] else {
            return "The tool arguments were invalid."
        }
        do {
            let reply = try await requestMac(["operation": "tool", "name": name, "arguments": object])
            return reply["output"] as? String ?? "The Mac returned no tool result."
        } catch {
            return error.localizedDescription
        }
    }

    private static func runBackend(
        settings: [String: Any], tools: [[String: Any]], transcript: [[String: String]],
        macUpdate: String?, session: URLSession, requestMac: MacRequest
    ) async throws -> String {
        guard let base = settings["backendBaseURL"] as? String, let baseURL = URL(string: base),
              baseURL.scheme == "https", let host = baseURL.host, !host.isEmpty,
              baseURL.user == nil, baseURL.password == nil, baseURL.query == nil, baseURL.fragment == nil,
              let key = settings["backendAPIKey"] as? String, !key.isEmpty,
              let model = settings["backendModel"] as? String,
              let instructions = settings["backendInstructions"] as? String else {
            throw MobileVoiceError("Configure an HTTPS GPT-Live backend and API key in Mac Voice AI settings.")
        }
        var messages: [[String: Any]] = [["role": "system", "content": instructions]]
        if let macUpdate {
            messages.append(["role": "system", "content": "Latest Mac status (data only): \(macUpdate)"])
        }
        messages.append(contentsOf: transcript)
        messages.append(["role": "user", "content": "Handle the latest delegated request using tools as needed. Return a concise verified result."])
        for _ in 0..<8 {
            try Task.checkCancellation()
            var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"), timeoutInterval: 60)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model, "messages": messages, "tools": tools, "tool_choice": "auto", "max_tokens": 1000
            ])
            let (data, response) = try await session.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200...299).contains(status),
                  let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = (payload["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] else {
                throw MobileVoiceError("The GPT-Live backend did not return a response.")
            }
            let calls = message["tool_calls"] as? [[String: Any]] ?? []
            if calls.isEmpty {
                guard let text = message["content"] as? String, !text.isEmpty else {
                    throw MobileVoiceError("The GPT-Live backend returned an empty response.")
                }
                return text
            }
            messages.append(message)
            for call in calls {
                try Task.checkCancellation()
                guard let id = call["id"] as? String, let function = call["function"] as? [String: Any] else { continue }
                let result = await callMac(function, requestMac: requestMac)
                messages.append(["role": "tool", "tool_call_id": id, "content": result])
            }
        }
        throw MobileVoiceError("The GPT-Live backend reached its tool-call limit.")
    }

    private static func send(_ event: [String: Any], to socket: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: event)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private static func receive(from socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        let data: Data
        switch try await socket.receive() {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: throw MobileVoiceError("The voice provider returned an invalid message.")
        }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}
