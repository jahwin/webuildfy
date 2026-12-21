import Foundation
import WebKit

@MainActor
final class GptLiveVoiceTransport: NSObject, VoiceTransport, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    private let workspace: ProjectWorkspaceViewModel
    private let project: Project
    private let settings: VoiceRuntimeSettings
    private let personality: String
    private let resumeContext: String
    private var awareness: String
    private var webView: WKWebView?
    private var sideband: URLSessionWebSocketTask?
    private var sidebandSession: URLSession?
    private var sidebandTask: Task<Void, Never>?
    private let heartbeat = VoiceSocketHeartbeat()
    private var dataChannelReady = false
    private var sidebandReady = false
    private var offerContinuation: CheckedContinuation<String, Error>?
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var stopped = false
    private var inputRevision = 0
    private var transcript: [(role: String, text: String)] = []
    private var stopCheckTask: Task<Void, Never>?
    private var handledStopRevision = -1
    private var lastStopReply: (text: String, at: Date)?
    private let playback = AgentVoiceOutput()
    var onFailure: ((Error) -> Void)?
    private(set) var connectionError: Error?

    init(
        workspace: ProjectWorkspaceViewModel,
        project: Project,
        settings: VoiceRuntimeSettings,
        personality: String,
        awareness: String,
        resumeContext: String
    ) throws {
        let key = settings.backendAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            throw VoiceAgentError("Backend API key is not configured. Add it in Voice AI Settings.")
        }
        self.workspace = workspace
        self.project = project
        self.settings = settings
        self.personality = personality
        self.awareness = awareness
        self.resumeContext = resumeContext
    }

    func stop() {
        stopped = true
        playback.stop()
        stopCheckTask?.cancel()
        stopCheckTask = nil
        let error = connectionError ?? CancellationError()
        finishOffer(.failure(error))
        finishReady(.failure(error))
        sidebandTask?.cancel()
        heartbeat.stop()
        sideband?.cancel(with: .normalClosure, reason: nil)
        sideband = nil
        sidebandSession?.invalidateAndCancel()
        sidebandSession = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "gptLive")
        webView?.evaluateJavaScript("window.__stop && window.__stop()", completionHandler: nil)
        webView?.removeFromSuperview()
        webView = nil
    }

    func setMicMuted(_ muted: Bool) {
        webView?.evaluateJavaScript("window.__setMicMuted(\(muted ? "true" : "false"))", completionHandler: nil)
        if muted { workspace.voiceAgent.noteUserSpeechChanged(false) }
    }

    func setAgentMuted(_ muted: Bool) {
        playback.muted = muted
        webView?.evaluateJavaScript("window.__setAgentMuted(\(muted ? "true" : "false"))", completionHandler: nil)
    }

    func speak(_ text: String) {
        sendSideband([
            "type": "session.commentary.append",
            "event_id": "speak_\(UUID().uuidString)",
            "content": text,
        ])
    }

    func updateAwareness(_ awareness: String, promptSpeech: Bool) {
        self.awareness = awareness
        let trimmed = awareness.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lead = promptSpeech
            ? "Workspace awareness update. These facts are current. A separate note tells you to speak once."
            : "Workspace awareness update. Do not speak about this unless the user asks."
        sendSideband([
            "type": "session.thinking.append",
            "event_id": "aware_\(UUID().uuidString)",
            "delegation_id": NSNull(),
            "content": String("\(lead)\n\(trimmed)".prefix(3500)),
        ])
    }

    func noteThinking(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sendSideband([
            "type": "session.thinking.append",
            "event_id": "think_\(UUID().uuidString)",
            "delegation_id": NSNull(),
            "content": String(trimmed.prefix(1500)),
        ])
    }

    func announceCodingFinished(_ spoken: String) {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sendSideband([
            "type": "session.commentary.append",
            "event_id": "done_\(UUID().uuidString)",
            "delegation_id": NSNull(),
            "content": String(trimmed.prefix(1500)),
        ])
    }

    private func finishOffer(_ result: Result<String, Error>) {
        guard let continuation = offerContinuation else { return }
        offerContinuation = nil
        continuation.resume(with: result)
    }

    private func finishReady(_ result: Result<Void, Error>) {
        guard let continuation = readyContinuation else { return }
        readyContinuation = nil
        continuation.resume(with: result)
    }

    private func checkReadiness() {
        if dataChannelReady, sidebandReady { finishReady(.success(())) }
    }

    private func fail(_ error: Error) {
        guard !stopped else { return }
        connectionError = error
        stop()
        onFailure?(error)
    }

    func open() async throws {
        playback.muted = true
        try playback.start()
        let webView = makeWebView()
        self.webView = webView
        if let content = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView {
            webView.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
            content.addSubview(webView)
        }
        let offerTimeout = Task {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            finishOffer(.failure(VoiceAgentError("The microphone did not connect. Allow microphone access and try again.")))
        }
        defer { offerTimeout.cancel() }
        let offer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            offerContinuation = continuation
            webView.loadHTMLString(Self.page, baseURL: URL(string: "https://webuildfy.local"))
        }
        offerTimeout.cancel()
        let created = try await createSession(sdp: offer)
        if let connectionError { throw connectionError }
        try Task.checkCancellation()
        connectSideband(sessionID: created.sessionID)
        let readyTimeout = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            fail(VoiceConnectionError(message: "The GPT-Live voice connection timed out.", retryable: true))
        }
        defer { readyTimeout.cancel() }
        _ = try await webView.callAsyncJavaScript(
            "await window.__setAnswer(sdp)", arguments: ["sdp": created.sdp], in: nil, contentWorld: .page
        )
        if let connectionError { throw connectionError }
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            readyContinuation = continuation
            checkReadiness()
        }
        _ = try await webView.evaluateJavaScript("window.__send(JSON.stringify({type:'session.input_audio.unmute'}))")
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let content = WKUserContentController()
        content.add(self, name: "gptLive")
        configuration.userContentController = content
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        return webView
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !stopped, let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "offer":
            if let sdp = body["sdp"] as? String {
                finishOffer(.success(Self.finalizeSDP(sdp)))
            }
        case "error":
            let text = body["message"] as? String ?? "GPT-Live connection failed."
            fail(VoiceAgentError(text))
        case "ready":
            dataChannelReady = true
            checkReadiness()
        case "disconnect":
            fail(VoiceConnectionError(message: "The GPT-Live audio connection was lost.", retryable: true))
        case "data":
            if let raw = body["data"] as? String,
               let data = raw.data(using: .utf8),
               let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                handleDataChannel(event)
            }
        case "agentLevel":
            workspace.updateAgentAudioLevel(body["level"] as? Double ?? 0)
        case "mic":
            workspace.voiceAgent.noteUserSpeechChanged((body["speaking"] as? Bool ?? false) && !workspace.isMuted)
        case "playback":
            if let encoded = body["pcm"] as? String, let data = Data(base64Encoded: encoded) {
                playback.playPCM16(data)
            }
        default:
            break
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail(VoiceConnectionError(message: "The GPT-Live audio process closed.", retryable: true))
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.grant)
    }

    private func handleDataChannel(_ event: [String: Any]) {
        let type = event["type"] as? String ?? ""
        if type == "session.started" {
            dataChannelReady = true
            checkReadiness()
        }
        if type == "session.closed" {
            fail(VoiceConnectionError(message: "The voice session closed.", retryable: true))
        }
    }

    private func createSession(sdp: String) async throws -> (sessionID: String, sdp: String) {
        let instructions = VoiceAgentInstructions.gptLiveConversation(
            project: project,
            developerName: settings.developerName,
            voiceAgentName: settings.voiceAgentName,
            personality: personality,
            awareness: awareness
        )
        let payload: [String: Any] = [
            "session": [
                "model": settings.liveModel,
                "instructions": instructions + resumeContext,
                "audio": ["output": ["voice": settings.voice]],
                "delegation": ["type": "client"],
            ],
            "transport": ["type": "webrtc", "sdp": sdp],
        ]
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/live/sessions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? "Could not create the GPT-Live session."
            throw VoiceConnectionError.http(status, message: message)
        }
        let session = json["session"] as? [String: Any]
        let sessionID = (session?["id"] as? String) ?? (json["id"] as? String) ?? ""
        let answer = ((json["transport"] as? [String: Any])?["sdp"] as? String) ?? (json["sdp"] as? String) ?? ""
        guard !sessionID.isEmpty, !answer.isEmpty else {
            throw VoiceAgentError("OpenAI did not return a complete GPT-Live session.")
        }
        return (sessionID, Self.finalizeSDP(answer))
    }

    private func connectSideband(sessionID: String) {
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions/\(sessionID)/attach")!)
        request.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .default)
        sidebandSession = session
        let socket = session.webSocketTask(with: request)
        sideband = socket
        socket.resume()
        sidebandTask = Task { [weak self] in
            await self?.readSideband()
        }
        socket.sendPing { [weak self] error in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                if let error {
                    self.fail(VoiceConnectionError.socket(error, on: socket, connected: true))
                    return
                }
                self.sidebandReady = true
                self.heartbeat.start(socket)
                self.checkReadiness()
            }
        }
    }

    private func readSideband() async {
        guard let sideband else { return }
        while !stopped {
            do {
                let message = try await sideband.receive()
                let text: String
                switch message {
                case .string(let value): text = value
                case .data(let data): text = String(data: data, encoding: .utf8) ?? ""
                @unknown default: text = ""
                }
                guard !stopped, let data = text.data(using: .utf8),
                      let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { continue }
                handleSideband(event)
            } catch {
                fail(VoiceConnectionError.socket(error, on: sideband, connected: true))
                return
            }
        }
    }

    private func handleSideband(_ event: [String: Any]) {
        let type = event["type"] as? String ?? ""
        if type == "session.closed" {
            fail(VoiceConnectionError(message: "The voice session closed.", retryable: true))
            return
        }
        if type == "session.input_transcript.delta" {
            appendTranscript(role: "user", event: event)
            return
        }
        if type == "session.output_transcript.delta" {
            appendTranscript(role: "assistant", event: event)
            return
        }
        if type == "session.delegation.created" {
            let delegation = event["delegation"] as? [String: Any]
            let delegationID = delegation?["id"] as? String ?? ""
            guard !delegationID.isEmpty, (delegation?["target"] as? String) == "client" else { return }
            let snapshot = transcript
            let revision = inputRevision
            let editorTarget = workspace.voiceEditorTurn ?? workspace.captureVoiceEditorTarget()
            Task {
                await self.runDelegation(id: delegationID, transcript: snapshot, revision: revision, editorTarget: editorTarget)
            }
        }
    }

    private func appendTranscript(role: String, event: [String: Any]) {
        let delta = event["delta"] as? String ?? ""
        guard !delta.isEmpty else { return }
        if role == "user" { inputRevision += 1 }
        transcript.append((role, delta))
        if transcript.count > 400 { transcript.removeFirst(transcript.count - 400) }
        workspace.voiceAgent.recordConversation(role: role, text: delta, itemID: event["item_id"] as? String)
        workspace.appendVoiceTranscript(role: role, text: delta)
        if role == "user" { scheduleStopCheck() }
    }

    /// The live model sometimes answers "stopped" without delegating, and a
    /// delegation is dropped when more speech arrives. A spoken stop is acted
    /// on directly once the user pauses.
    private func scheduleStopCheck() {
        stopCheckTask?.cancel()
        let revision = inputRevision
        stopCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, !self.stopped, self.inputRevision == revision,
                  self.handledStopRevision != revision,
                  self.workspace.codingRuns.contains(where: { $0.status == "working" })
            else { return }
            guard let reply = await self.stopCodingIfAsked(revision: revision) else { return }
            self.sendSideband([
                "type": "session.commentary.append",
                "event_id": "stop_\(UUID().uuidString)",
                "delegation_id": NSNull(),
                "content": "The user asked to stop the coding agent and it is done. Confirm it briefly: \(reply)",
            ])
        }
    }

    private func stopCodingIfAsked(revision: Int) async -> String? {
        let utterance = latestUserUtterance()
        let previewRunning = workspace.previewComputerUse?.phase == .running
        guard VoiceStopIntent.asksToStopCoding(utterance, previewIsRunning: previewRunning) else { return nil }
        guard workspace.codingRuns.contains(where: { $0.status == "working" }) else {
            if let last = lastStopReply, Date().timeIntervalSince(last.at) < 10 { return last.text }
            return nil
        }
        handledStopRevision = revision
        let reply = await workspace.executeVoiceTool(name: "stopCodingTask", arguments: [:])
        lastStopReply = (reply, Date())
        return reply
    }

    private func latestUserUtterance() -> String {
        var parts: [String] = []
        for entry in transcript.reversed() {
            if entry.role != "user" { break }
            parts.append(entry.text)
        }
        return parts.reversed().joined()
    }

    private func runDelegation(id: String, transcript snapshot: [(role: String, text: String)], revision: Int, editorTarget: WorkspaceVoiceEditorTarget) async {
        guard !stopped else { return }
        if let reply = await stopCodingIfAsked(revision: inputRevision) {
            sendSideband([
                "type": "session.commentary.append",
                "event_id": "result_\(UUID().uuidString)",
                "delegation_id": id,
                "content": reply,
            ])
            return
        }
        sendSideband([
            "type": "session.thinking.append",
            "event_id": "think_\(UUID().uuidString)",
            "delegation_id": id,
            "content": "The backend is checking the request. No action has been completed yet.",
        ])
        do {
            try await Task.sleep(nanoseconds: 200_000_000)
            if inputRevision != revision {
                throw VoiceAgentError("The user added newer information, so the older backend result was discarded. Use the latest request instead.")
            }
            let result = try await completeBackend(transcript: snapshot, revision: revision, editorTarget: editorTarget)
            sendSideband([
                "type": "session.commentary.append",
                "event_id": "result_\(UUID().uuidString)",
                "delegation_id": id,
                "content": String(result.prefix(1_500)),
            ])
        } catch {
            sendSideband([
                "type": "session.commentary.append",
                "event_id": "error_\(UUID().uuidString)",
                "delegation_id": id,
                "content": error.localizedDescription,
            ])
        }
    }

    private func completeBackend(transcript snapshot: [(role: String, text: String)], revision: Int, editorTarget: WorkspaceVoiceEditorTarget) async throws -> String {
        let instructions = VoiceAgentInstructions.gptLiveBackend(
            project: project,
            voiceAgentName: settings.voiceAgentName,
            awareness: workspace.voiceAwarenessText(editorTarget: editorTarget)
        )
        let ctx = VoiceAgentInstructions.context(for: project)
        var messages: [[String: Any]] = [
            ["role": "system", "content": instructions + resumeContext],
            ["role": "user", "content": """
            {"project":"\(ctx.projectName)","path":"\(ctx.primaryPath)","transcript":\(Self.transcriptJSON(snapshot)),"instruction":"Handle the latest delegated request. Use tools for verified project actions. Return a concise factual summary for speech."}
            """],
        ]
        for _ in 0..<8 {
            guard !stopped else { throw CancellationError() }
            if inputRevision != revision {
                throw VoiceAgentError("The user added newer information, so the older backend result was discarded. Use the latest request instead.")
            }
            let response = try await chat(messages: messages)
            guard let message = ((response["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) else {
                throw VoiceAgentError("The backend model returned no message.")
            }
            messages.append(message)
            let calls = message["tool_calls"] as? [[String: Any]] ?? []
            if calls.isEmpty {
                let text = (message["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if text.isEmpty { throw VoiceAgentError("The backend model returned an empty result.") }
                return text
            }
            for call in calls {
                guard !stopped else { throw CancellationError() }
                let callID = call["id"] as? String ?? UUID().uuidString
                let function = call["function"] as? [String: Any] ?? [:]
                let name = function["name"] as? String ?? ""
                guard VoiceAgentToolCatalog.names.contains(name) else {
                    throw VoiceAgentError("The backend model requested an unavailable tool.")
                }
                let args = Self.parseArguments(function["arguments"])
                let output = await workspace.executeVoiceTool(name: name, arguments: args, editorTarget: editorTarget)
                messages.append([
                    "role": "tool",
                    "tool_call_id": callID,
                    "content": String(output.prefix(16_000)),
                ])
            }
        }
        throw VoiceAgentError("The backend model exceeded the tool-call limit.")
    }

    private func chat(messages: [[String: Any]]) async throws -> [String: Any] {
        var base = settings.backendBaseURL
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/chat/completions") else {
            throw VoiceAgentError("Backend base URL is invalid.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(settings.backendAPIKey)", forHTTPHeaderField: "Authorization")
        let payload: [String: Any] = [
            "model": settings.backendModel,
            "messages": messages,
            "tools": VoiceAgentToolCatalog.definitions.map { $0.chatPayload() },
            "tool_choice": "auto",
            "max_tokens": 1000,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? "Backend request failed."
            throw VoiceAgentError(message)
        }
        return json
    }

    private func sendSideband(_ object: [String: Any]) {
        guard !stopped, let sideband, let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return }
        sideband.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.fail(VoiceConnectionError.socket(error, on: sideband, connected: true))
            }
        }
    }

    private static func transcriptJSON(_ turns: [(role: String, text: String)]) -> String {
        var merged: [(String, String)] = []
        for turn in turns {
            if let last = merged.last, last.0 == turn.role {
                merged[merged.count - 1].1 += turn.text
            } else {
                merged.append(turn)
            }
        }
        let payload = merged.map { ["role": $0.0, "content": $0.1.trimmingCharacters(in: .whitespacesAndNewlines)] }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8)
        else { return "[]" }
        return text
    }

    private static func parseArguments(_ raw: Any?) -> [String: Any] {
        guard let text = raw as? String, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }

    private static func finalizeSDP(_ sdp: String) -> String {
        let lines = sdp
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var trimmed = lines
        while trimmed.last?.isEmpty == true { trimmed.removeLast() }
        return trimmed.joined(separator: "\r\n") + "\r\n"
    }

    private static let page = """
    <!doctype html>
    <html><body>
    <audio id="remote" autoplay></audio>
    <script>
    const post = (payload) => window.webkit.messageHandlers.gptLive.postMessage(payload);
    let pc, localStream, channel, context, playbackContext, remoteSource, remoteAnalyser, captureNode;
    let agentMuted = true, stopped = false, disconnectTimer;
    const meterTimers = [];
    window.__stop = () => {
      stopped = true;
      clearTimeout(disconnectTimer);
      meterTimers.forEach(clearInterval);
      captureNode && captureNode.disconnect();
      remoteSource && remoteSource.disconnect();
      localStream && localStream.getTracks().forEach((track) => track.stop());
      pc && pc.close();
      context && context.close();
      playbackContext && playbackContext.close();
    };
    const rms = (analyser, samples) => {
      analyser.getByteTimeDomainData(samples);
      let sum = 0;
      for (const value of samples) { const n = (value - 128) / 128; sum += n * n; }
      return Math.sqrt(sum / samples.length);
    };
    window.__setMicMuted = (muted) => { localStream && localStream.getAudioTracks().forEach((track) => { track.enabled = !muted; }); };
    window.__setAgentMuted = (muted) => { agentMuted = !!muted; };
    const pcm16Base64 = (samples) => {
      const pcm = new Int16Array(samples.length);
      for (let i = 0; i < samples.length; i++) {
        const sample = Math.max(-1, Math.min(1, samples[i]));
        pcm[i] = sample < 0 ? sample * 0x8000 : sample * 0x7fff;
      }
      const bytes = new Uint8Array(pcm.buffer);
      let binary = '';
      for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
      return btoa(binary);
    };
    window.__send = (text) => { if (channel && channel.readyState === 'open') channel.send(text); };
    window.__setAnswer = async (sdp) => {
      await pc.setRemoteDescription({ type: 'answer', sdp });
    };
    async function start() {
      try {
        localStream = await navigator.mediaDevices.getUserMedia({ audio: true });
        if (stopped) {
          localStream.getTracks().forEach((track) => track.stop());
          return;
        }
        localStream.getAudioTracks().forEach((track) => { track.enabled = false; });
        context = new AudioContext();
        playbackContext = new AudioContext({ sampleRate: 24000 });
        await context.resume();
        await playbackContext.resume();
        if (stopped) return;
        pc = new RTCPeerConnection();
        const disconnected = () => { if (!stopped) post({ type: 'disconnect' }); };
        const checkConnection = () => {
          clearTimeout(disconnectTimer);
          const states = [pc.connectionState, pc.iceConnectionState];
          if (states.includes('failed') || states.includes('closed')) disconnected();
          else if (states.includes('disconnected')) disconnectTimer = setTimeout(disconnected, 4000);
        };
        pc.onconnectionstatechange = checkConnection;
        pc.oniceconnectionstatechange = checkConnection;
        localStream.getAudioTracks().forEach((track) => pc.addTrack(track, localStream));
        pc.ontrack = (event) => {
          const stream = event.streams[0] || new MediaStream([event.track]);
          captureNode && captureNode.disconnect();
          remoteSource && remoteSource.disconnect();
          remoteSource = playbackContext.createMediaStreamSource(stream);
          remoteAnalyser = playbackContext.createAnalyser();
          remoteAnalyser.fftSize = 512;
          remoteSource.connect(remoteAnalyser);
          captureNode = playbackContext.createScriptProcessor(2048, 1, 1);
          captureNode.onaudioprocess = (audioEvent) => {
            const samples = audioEvent.inputBuffer.getChannelData(0);
            post({ type: 'playback', pcm: pcm16Base64(samples) });
          };
          const silent = playbackContext.createGain();
          silent.gain.value = 0;
          remoteSource.connect(captureNode);
          captureNode.connect(silent);
          silent.connect(playbackContext.destination);
        };
        channel = pc.createDataChannel('oai-events');
        channel.onopen = () => { if (!stopped) post({ type: 'ready' }); };
        channel.onclose = disconnected;
        channel.onerror = disconnected;
        channel.onmessage = (event) => post({ type: 'data', data: String(event.data) });
        const offer = await pc.createOffer({ offerToReceiveAudio: true });
        await pc.setLocalDescription(offer);
        await new Promise((resolve) => {
          const finish = () => resolve();
          const timer = setTimeout(finish, 2500);
          pc.addEventListener('icegatheringstatechange', () => {
            if (pc.iceGatheringState === 'complete') { clearTimeout(timer); finish(); }
          });
        });
        if (stopped) return;
        post({ type: 'offer', sdp: pc.localDescription.sdp });
        const source = context.createMediaStreamSource(localStream);
        const analyser = context.createAnalyser();
        analyser.fftSize = 512;
        source.connect(analyser);
        const samples = new Uint8Array(analyser.fftSize);
        meterTimers.push(setInterval(() => {
          post({ type: 'mic', speaking: rms(analyser, samples) > 0.04 });
        }, 120));
        const remoteSamples = new Uint8Array(512);
        meterTimers.push(setInterval(() => {
          const level = remoteAnalyser && !agentMuted ? rms(remoteAnalyser, remoteSamples) : 0;
          post({ type: 'agentLevel', level });
        }, 50));
      } catch (error) {
        if (!stopped) post({ type: 'error', message: error && error.message ? error.message : 'Microphone failed.' });
      }
    }
    start();
    </script>
    </body></html>
    """
}
