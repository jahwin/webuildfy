import AVFoundation
import Foundation

private final class RealtimeCodexSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
final class RealtimeVoiceTransport: NSObject, VoiceTransport {
    private let workspace: ProjectWorkspaceViewModel
    private let settings: VoiceRuntimeSettings
    private let project: Project
    private let personality: String
    private let resumeContext: String
    private var awareness: String
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private let audio = RealtimeAudioBridge()
    private let heartbeat = VoiceSocketHeartbeat()
    private var receiveTask: Task<Void, Never>?
    private var pendingCalls: [String: (name: String, arguments: String, editorTarget: WorkspaceVoiceEditorTarget)] = [:]
    private var toolInFlight = false
    private var responseDone = false
    private var shouldRespondAfterTools = false
    private var stopped = false
    var onFailure: ((Error) -> Void)?
    private(set) var connectionError: Error?

    init(
        workspace: ProjectWorkspaceViewModel,
        project: Project,
        settings: VoiceRuntimeSettings,
        personality: String,
        awareness: String,
        resumeContext: String
    ) {
        self.workspace = workspace
        self.project = project
        self.settings = settings
        self.personality = personality
        self.awareness = awareness
        self.resumeContext = resumeContext
    }

    func stop() {
        stopped = true
        receiveTask?.cancel()
        heartbeat.stop()
        pendingCalls.removeAll()
        audio.stop()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
    }

    func setMicMuted(_ muted: Bool) {
        audio.microphoneMuted = muted
        if muted { workspace.voiceAgent.noteUserSpeechChanged(false) }
    }

    func setAgentMuted(_ muted: Bool) {
        audio.agentMuted = muted
    }

    func speak(_ text: String) {
        sendJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": text]],
            ],
        ])
        sendJSON(["type": "response.create"])
    }

    func updateAwareness(_ awareness: String, promptSpeech: Bool) {
        self.awareness = awareness
        sendJSON(sessionUpdate())
        _ = promptSpeech
    }

    func open() async throws {
        let codexAccessToken = settings.usesChatGPT ? settings.apiKey : nil
        var components = URLComponents(string: "wss://api.openai.com/v1/realtime")!
        components.queryItems = [URLQueryItem(name: "model", value: settings.realtimeModel)]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(codexAccessToken ?? settings.apiKey)", forHTTPHeaderField: "Authorization")
        let session: URLSession
        if codexAccessToken != nil {
            session = URLSession(configuration: .ephemeral, delegate: RealtimeCodexSessionDelegate(), delegateQueue: nil)
        } else {
            session = URLSession(configuration: .default)
        }
        self.session = session
        let socket = session.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
        try await configureSession(on: socket)
        try Task.checkCancellation()
        audio.microphoneMuted = true
        audio.agentMuted = true
        audio.onPlaybackLevel = { [weak self] level in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.workspace.updateAgentAudioLevel(level)
            }
        }
        try audio.start { [weak self] chunk in
            Task { @MainActor in
                self?.sendAudio(chunk)
            }
        }
        receiveTask = Task { [weak self] in
            await self?.receiveLoop()
        }
        heartbeat.start(socket)
    }

    private func configureSession(on socket: URLSessionWebSocketTask) async throws {
        var timedOut = false
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            timedOut = true
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { timeout.cancel() }
        do {
            try await waitFor("session.created", on: socket)
            let update = try JSONSerialization.data(withJSONObject: sessionUpdate())
            try await socket.send(.string(String(decoding: update, as: UTF8.self)))
            try await waitFor("session.updated", on: socket)
        } catch {
            if timedOut {
                throw VoiceConnectionError(message: "The Realtime voice connection timed out.", retryable: true)
            }
            throw VoiceConnectionError.socket(error, on: socket, connected: false)
        }
    }

    private func waitFor(_ type: String, on socket: URLSessionWebSocketTask) async throws {
        while !stopped {
            let event = Self.decode(try await socket.receive())
            switch event["type"] as? String {
            case type: return
            case "error": throw Self.providerError(event["error"] as? [String: Any])
            default: continue
            }
        }
        throw CancellationError()
    }

    private func sessionUpdate() -> [String: Any] {
        let instructions = VoiceAgentInstructions.realtime(
            project: project,
            developerName: settings.developerName,
            voiceAgentName: settings.voiceAgentName,
            personality: personality,
            awareness: awareness
        )
        return [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "instructions": instructions + resumeContext,
                "tools": VoiceAgentToolCatalog.definitions.map { $0.realtimePayload() },
                "tool_choice": "auto",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24000],
                        "transcription": ["model": "gpt-4o-transcribe"],
                        "turn_detection": [
                            "type": "semantic_vad",
                            "eagerness": "medium",
                            "create_response": true,
                            "interrupt_response": true,
                        ],
                    ],
                    "output": [
                        "format": ["type": "audio/pcm", "rate": 24000],
                        "voice": settings.voice,
                    ],
                ],
            ],
        ]
    }

    private func sendAudio(_ chunk: Data) {
        guard !audio.microphoneMuted else { return }
        sendJSON([
            "type": "input_audio_buffer.append",
            "audio": chunk.base64EncodedString(),
        ])
    }

    private func sendJSON(_ object: [String: Any]) {
        guard !stopped, let socket, let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return }
        socket.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.fail(VoiceConnectionError.socket(error, on: socket, connected: true))
            }
        }
    }

    private func receiveLoop() async {
        guard let socket else { return }
        while !stopped, !Task.isCancelled {
            do {
                let event = Self.decode(try await socket.receive())
                guard !stopped else { return }
                handle(event)
            } catch {
                fail(VoiceConnectionError.socket(error, on: socket, connected: true))
                return
            }
        }
    }

    private func fail(_ error: Error) {
        guard !stopped else { return }
        connectionError = error
        stop()
        onFailure?(error)
    }

    private static func decode(_ message: URLSessionWebSocketTask.Message) -> [String: Any] {
        switch message {
        case .string(let text): return parse(text)
        case .data(let data): return parse(String(decoding: data, as: UTF8.self))
        @unknown default: return [:]
        }
    }

    private static func providerError(_ error: [String: Any]?) -> VoiceConnectionError {
        let code = error?["code"] as? String
        let type = error?["type"] as? String
        let retryable = ["session_expired", "server_error", "rate_limit_exceeded"].contains(code ?? "")
            || type == "server_error"
        let message = error?["message"] as? String ?? "Voice session error."
        return VoiceConnectionError(message: message, retryable: retryable)
    }

    private func handle(_ event: [String: Any]) {
        let type = event["type"] as? String ?? ""
        switch type {
        case "input_audio_buffer.speech_started":
            workspace.voiceAgent.noteUserSpeechChanged(!audio.microphoneMuted)
            audio.stopPlayback()
            workspace.updateAgentAudioLevel(0)
        case "input_audio_buffer.speech_stopped":
            workspace.voiceAgent.noteUserSpeechChanged(false)
        case "input_audio_buffer.committed":
            if let itemID = event["item_id"] as? String {
                workspace.voiceAgent.recordConversation(role: "user", text: "", itemID: itemID)
            }
        case "response.output_audio.delta", "response.audio.delta":
            if let audio64 = event["delta"] as? String, let data = Data(base64Encoded: audio64) {
                audio.play(data)
            }
        // Audio generation can finish before queued playback. The output meter
        // keeps the orb active until the sound actually finishes.
        case "conversation.item.input_audio_transcription.delta":
            if let delta = event["delta"] as? String, let itemID = event["item_id"] as? String {
                workspace.voiceAgent.recordConversation(role: "user", text: delta, itemID: itemID)
            }
        case "conversation.item.input_audio_transcription.completed":
            if let transcript = event["transcript"] as? String {
                workspace.voiceAgent.recordConversation(role: "user", text: transcript, itemID: event["item_id"] as? String, complete: true)
                workspace.appendVoiceTranscript(role: "user", text: transcript)
            }
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            if let delta = event["delta"] as? String {
                workspace.voiceAgent.recordConversation(role: "assistant", text: delta, itemID: event["item_id"] as? String)
                workspace.appendVoiceTranscript(role: "assistant", text: delta)
            }
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            if let transcript = event["transcript"] as? String, let itemID = event["item_id"] as? String {
                workspace.voiceAgent.recordConversation(role: "assistant", text: transcript, itemID: itemID, complete: true)
            }
        case "response.function_call_arguments.done":
            let callID = (event["call_id"] as? String) ?? UUID().uuidString
            let name = event["name"] as? String ?? ""
            let arguments = event["arguments"] as? String ?? "{}"
            queueTool(callID: callID, name: name, arguments: arguments)
        case "response.output_item.done":
            if let item = event["item"] as? [String: Any], (item["type"] as? String) == "function_call" {
                let callID = (item["call_id"] as? String) ?? UUID().uuidString
                let name = item["name"] as? String ?? ""
                let arguments = item["arguments"] as? String ?? "{}"
                queueTool(callID: callID, name: name, arguments: arguments)
            }
        case "response.done":
            responseDone = true
            continueAfterTools()
        case "error":
            let error = event["error"] as? [String: Any]
            if error?["code"] as? String == "conversation_already_has_active_response" { return }
            fail(Self.providerError(error))
        default:
            break
        }
    }

    private func queueTool(callID: String, name: String, arguments: String) {
        guard pendingCalls[callID] == nil, !name.isEmpty else { return }
        // A long preview or capture tool holds the normal queue. Stop has to
        // run beside it so the user can interrupt coding or computer use.
        if name == "stopPreviewTask" || name == "stopCodingTask" {
            Task { await runStopTool(callID: callID, name: name, arguments: arguments) }
            return
        }
        pendingCalls[callID] = (name, arguments, workspace.voiceEditorTurn ?? workspace.captureVoiceEditorTarget())
        shouldRespondAfterTools = true
        Task { await runTools() }
    }

    private func runStopTool(callID: String, name: String, arguments: String) async {
        guard !stopped else { return }
        let output = await workspace.executeVoiceTool(name: name, arguments: Self.parse(arguments))
        sendJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callID,
                "output": String(output.prefix(16_000)),
            ],
        ])
        sendJSON(["type": "response.create"])
    }

    private func runTools() async {
        guard !toolInFlight else { return }
        toolInFlight = true
        defer {
            toolInFlight = false
            continueAfterTools()
        }
        while !stopped, let (callID, call) = pendingCalls.first {
            pendingCalls.removeValue(forKey: callID)
            let args = Self.parse(call.arguments)
            let output = await workspace.executeVoiceTool(name: call.name, arguments: args, editorTarget: call.editorTarget)
            sendJSON([
                "type": "conversation.item.create",
                "item": [
                    "type": "function_call_output",
                    "call_id": callID,
                    "output": String(output.prefix(16_000)),
                ],
            ])
        }
    }

    private func continueAfterTools() {
        guard responseDone, pendingCalls.isEmpty, !toolInFlight, shouldRespondAfterTools else { return }
        shouldRespondAfterTools = false
        responseDone = false
        sendJSON(["type": "response.create"])
    }

    private static func parse(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }
}

private final class RealtimeAudioBridge {
    var microphoneMuted = false
    var agentMuted = false {
        didSet { player.volume = agentMuted ? 0 : 1 }
    }

    var onPlaybackLevel: ((Double) -> Void)?
    private var playbackMeterInstalled = false
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    /// 24 kHz PCM from the Realtime API. Playback is converted before it reaches the mixer.
    private let sourceFormat = AgentVoiceResampler.sourceFormat
    private var renderFormat: AVAudioFormat?
    private var playbackConverter: AVAudioConverter?
    private var started = false

    func start(_ onChunk: @escaping (Data) -> Void) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw VoiceAgentError("No microphone is available.")
        }
        guard let micConverter = AVAudioConverter(from: inputFormat, to: sourceFormat) else {
            throw VoiceAgentError("Could not prepare microphone audio.")
        }
        let outputFormat = AgentVoiceResampler.outputFormat(matching: engine.outputNode.outputFormat(forBus: 0))
        guard let playbackConverter = AgentVoiceResampler.makeConverter(to: outputFormat) else {
            throw VoiceAgentError("Could not prepare voice playback.")
        }
        renderFormat = outputFormat
        self.playbackConverter = playbackConverter
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        input.installTap(onBus: 0, bufferSize: 2_048, format: inputFormat) { [weak self] buffer, _ in
            guard let self, !self.microphoneMuted else { return }
            guard let converted = self.convertMicrophone(buffer, converter: micConverter, capacity: 4_096) else { return }
            let frames = Int(converted.frameLength)
            guard frames > 0, let channel = converted.int16ChannelData?[0] else { return }
            let data = Data(bytes: channel, count: frames * MemoryLayout<Int16>.size)
            onChunk(data)
        }
        player.installTap(onBus: 0, bufferSize: 2_048, format: outputFormat) { [weak self] buffer, _ in
            self?.onPlaybackLevel?(AgentVoiceResampler.rms(buffer))
        }
        playbackMeterInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            if playbackMeterInstalled {
                player.removeTap(onBus: 0)
                playbackMeterInstalled = false
            }
            throw error
        }
        player.play()
        started = true
    }

    func play(_ data: Data) {
        guard started, !agentMuted, !data.isEmpty,
              let playbackConverter, let renderFormat
        else { return }
        guard let buffer = AgentVoiceResampler.renderPCM16(
            data,
            converter: playbackConverter,
            outputFormat: renderFormat
        ) else { return }
        player.scheduleBuffer(buffer)
    }

    func stopPlayback() {
        player.stop()
        if started { player.play() }
    }

    func stop() {
        guard started else { return }
        engine.inputNode.removeTap(onBus: 0)
        if playbackMeterInstalled {
            player.removeTap(onBus: 0)
            playbackMeterInstalled = false
        }
        player.stop()
        engine.stop()
        started = false
    }

    private func convertMicrophone(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, capacity: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard let output = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if error != nil || output.frameLength == 0 { return nil }
        return output
    }
}

/// Plays 24 kHz mono PCM16 through a max-quality sample-rate converter into the output device format.
final class AgentVoiceOutput {
    var muted = false {
        didSet { player.volume = muted ? 0 : 1 }
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var renderFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var started = false

    func start() throws {
        guard !started else { return }
        let outputFormat = AgentVoiceResampler.outputFormat(matching: engine.outputNode.outputFormat(forBus: 0))
        guard let converter = AgentVoiceResampler.makeConverter(to: outputFormat) else {
            throw VoiceAgentError("Could not prepare voice playback.")
        }
        renderFormat = outputFormat
        self.converter = converter
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        engine.prepare()
        try engine.start()
        player.play()
        started = true
    }

    func playPCM16(_ data: Data) {
        guard started, !data.isEmpty, let converter, let renderFormat else { return }
        guard let buffer = AgentVoiceResampler.renderPCM16(data, converter: converter, outputFormat: renderFormat) else { return }
        player.scheduleBuffer(buffer)
    }

    func stop() {
        guard started else { return }
        player.stop()
        engine.stop()
        started = false
        converter = nil
        renderFormat = nil
    }
}

enum AgentVoiceResampler {
    static let sourceFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 24_000,
        channels: 1,
        interleaved: false
    )!

    static func outputFormat(matching hardware: AVAudioFormat) -> AVAudioFormat {
        if hardware.sampleRate >= 8_000, hardware.channelCount > 0 {
            return hardware
        }
        return AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    }

    static func makeConverter(to outputFormat: AVAudioFormat) -> AVAudioConverter? {
        guard let converter = AVAudioConverter(from: sourceFormat, to: outputFormat) else { return nil }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        return converter
    }

    static func renderPCM16(
        _ data: Data,
        converter: AVAudioConverter,
        outputFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(data.count / MemoryLayout<Int16>.size)
        guard frames > 0,
              let source = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frames)
        else { return nil }
        source.frameLength = frames
        let copied = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: Int16.self).baseAddress,
                  let destination = source.int16ChannelData?[0]
            else { return false }
            destination.update(from: base, count: Int(frames))
            return true
        }
        guard copied else { return nil }

        let ratio = outputFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(frames) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: max(capacity, 32)) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return source
        }
        if error != nil || output.frameLength == 0 { return nil }
        return output
    }

    static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum = 0.0
        for index in 0..<count {
            let sample = Double(samples[index])
            sum += sample * sample
        }
        return sqrt(sum / Double(count))
    }
}
