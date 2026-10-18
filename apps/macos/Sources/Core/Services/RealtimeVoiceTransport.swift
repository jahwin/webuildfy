import AVFoundation
import Foundation

@MainActor
final class RealtimeVoiceTransport: NSObject, VoiceTransport {
    private let workspace: ProjectWorkspaceViewModel
    private let settings: VoiceRuntimeSettings
    private let project: Project
    private let personality: String
    private var awareness: String
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private let audio = RealtimeAudioBridge()
    private var receiveTask: Task<Void, Never>?
    private var pendingCalls: [String: (name: String, arguments: String, editorTarget: WorkspaceVoiceEditorTarget)] = [:]
    private var toolInFlight = false
    private var responseDone = false
    private var shouldRespondAfterTools = false
    private var stopped = false

    static func connect(
        workspace: ProjectWorkspaceViewModel,
        project: Project,
        settings: VoiceRuntimeSettings,
        personality: String,
        awareness: String
    ) async throws -> RealtimeVoiceTransport {
        let transport = RealtimeVoiceTransport(
            workspace: workspace,
            project: project,
            settings: settings,
            personality: personality,
            awareness: awareness
        )
        try await transport.open()
        return transport
    }

    private init(
        workspace: ProjectWorkspaceViewModel,
        project: Project,
        settings: VoiceRuntimeSettings,
        personality: String,
        awareness: String
    ) {
        self.workspace = workspace
        self.project = project
        self.settings = settings
        self.personality = personality
        self.awareness = awareness
    }

    func stop() {
        stopped = true
        receiveTask?.cancel()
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
        sendSessionUpdate()
        _ = promptSpeech
    }

    private func open() async throws {
        var components = URLComponents(string: "wss://api.openai.com/v1/realtime")!
        components.queryItems = [URLQueryItem(name: "model", value: settings.realtimeModel)]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .default)
        self.session = session
        let socket = session.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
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
        sendSessionUpdate()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop()
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        if stopped { throw VoiceAgentError("Voice session closed.") }
    }

    private func sendSessionUpdate() {
        let instructions = VoiceAgentInstructions.realtime(
            project: project,
            developerName: settings.developerName,
            voiceAgentName: settings.voiceAgentName,
            personality: personality,
            awareness: awareness
        )
        sendJSON([
            "type": "session.update",
            "session": [
                "type": "realtime",
                "instructions": instructions,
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
        ])
    }

    private func sendAudio(_ chunk: Data) {
        guard !audio.microphoneMuted else { return }
        sendJSON([
            "type": "input_audio_buffer.append",
            "audio": chunk.base64EncodedString(),
        ])
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return }
        socket.send(.string(text)) { _ in }
    }

    private func receiveLoop() async {
        guard let socket else { return }
        while !stopped, !Task.isCancelled {
            do {
                let message = try await socket.receive()
                let text: String
                switch message {
                case .string(let value):
                    text = value
                case .data(let data):
                    text = String(data: data, encoding: .utf8) ?? ""
                @unknown default:
                    text = ""
                }
                if let data = text.data(using: .utf8),
                   let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    handle(event)
                }
            } catch {
                if !stopped {
                    workspace.noteVoiceFailed(error.localizedDescription)
                }
                return
            }
        }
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
        case "response.output_audio.delta", "response.audio.delta":
            if let audio64 = event["delta"] as? String, let data = Data(base64Encoded: audio64) {
                audio.play(data)
            }
        // Audio generation can finish before queued playback. The output meter
        // keeps the orb active until the sound actually finishes.
        case "conversation.item.input_audio_transcription.completed":
            if let transcript = event["transcript"] as? String {
                workspace.appendVoiceTranscript(role: "user", text: transcript)
            }
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            if let delta = event["delta"] as? String {
                workspace.appendVoiceTranscript(role: "assistant", text: delta)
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
            let message = ((event["error"] as? [String: Any])?["message"] as? String) ?? "Voice session error."
            workspace.noteVoiceFailed(message)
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
        while let (callID, call) = pendingCalls.first {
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
