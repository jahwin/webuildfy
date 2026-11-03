import CryptoKit
import SwiftUI
import WebKit

struct RemotePreviewConnection: Equatable {
    let endpoint: URL
    let roomKey: String
    let voiceKey: Data?
}

struct RemoteCodingState: Decodable {
    struct ActionFeedback: Decodable {
        let id: UUID
        let text: String
    }

    struct VoiceCue: Decodable {
        let id: UUID
        let text: String
        let speak: Bool
    }

    struct Approval: Decodable, Identifiable, Equatable {
        let id: UUID
        let summary: String?
        let canApprove: Bool
        let summaryUnavailable: Bool
    }

    let approvals: [Approval]?
    let voiceCues: [VoiceCue]?
    let actionFeedback: ActionFeedback?
    let canSend: Bool
    let canStop: Bool
    let run: AgentRun?
    let lastResult: CodingResult?
    let needsAttention: Bool
}

@MainActor
@Observable
final class RemotePreviewPlayer {
    private(set) var status = "Opening project on the Mac…"
    private(set) var isLive = false
    private(set) var canRetry = false
    private(set) var codingState: RemoteCodingState?
    private(set) var codingConnected = false
    private(set) var commandPending = false
    private(set) var commandError: String?
    private var pendingCommandId: String?
    private var commandReply: Signal?
    private var sessionId: String?
    private var activeSocket: URLSessionWebSocketTask?
    private var peerConnected = false
    private var workspaceOpened = false
    let voice = MobileVoiceSession()
    private var voiceRequests: Set<String> = []
    private var voiceReplies: [String: String] = [:]

    @ObservationIgnored lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(EventHandler(player: self), name: "preview")
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        return view
    }()

    func watch(projectId: String, connection: RemotePreviewConnection) async {
        let id = UUID().uuidString
        var request = URLRequest(url: connection.endpoint)
        request.setValue("Bearer \(connection.roomKey)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.maximumMessageSize = 128 * 1024
        sessionId = id
        activeSocket = socket
        peerConnected = false
        workspaceOpened = false
        codingConnected = false
        status = "Opening project on the Mac…"
        isLive = false
        canRetry = false
        webView.loadHTMLString(Self.page, baseURL: URL(string: "http://localhost"))
        socket.resume()

        let deadline = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled, sessionId == id, !peerConnected {
                if workspaceOpened { event(id: id, name: "failed") }
                else { socket.cancel(with: .goingAway, reason: nil) }
            }
        }
        defer {
            deadline.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            if sessionId == id {
                sessionId = nil
                activeSocket = nil
                codingConnected = false
                isLive = false
                if voice.active {
                    voice.stop(message: Task.isCancelled ? nil : "Voice ended because the Mac disconnected.")
                }
                webView.evaluateJavaScript("stopPreview()")
            }
        }

        do {
            try await withTaskCancellationHandler {
                try await send(Signal(type: "open", id: id, projectId: projectId), over: socket)
                while !Task.isCancelled {
                    guard case .string(let text) = try await socket.receive() else {
                        throw URLError(.cannotParseResponse)
                    }
                    let message = try JSONDecoder().decode(Signal.self, from: Data(text.utf8))
                    try Task.checkCancellation()
                    guard message.id == id, sessionId == id else { continue }
                    switch message.type {
                    case "ready":
                        workspaceOpened = true
                        do {
                            let offer = try await makeOffer(id: id, ice: message.iceServers ?? message.ice.map { [$0] } ?? [])
                            try Task.checkCancellation()
                            try await send(Signal(type: "offer", id: id, sdp: offer), over: socket)
                        } catch {
                            try Task.checkCancellation()
                            event(id: id, name: "failed")
                        }
                    case "answer":
                        if let sdp = message.sdp {
                            do {
                                _ = try await webView.callAsyncJavaScript(
                                    "await acceptAnswer(sdp);", arguments: ["sdp": sdp],
                                    in: nil, contentWorld: .page
                                )
                                if !isLive { status = "Waiting for video…" }
                            } catch {
                                event(id: id, name: "failed")
                            }
                        }
                    case "status":
                        if !canRetry {
                            status = message.detail ?? "Waiting for the Mac preview…"
                            isLive = false
                        }
                    case "frame":
                        if !isLive, !canRetry {
                            _ = try? await webView.evaluateJavaScript("watchNextFrame(); true")
                        }
                    case "video-error":
                        isLive = false
                        status = message.detail ?? "The Mac couldn’t start the preview stream."
                        canRetry = true
                    case "coding-state":
                        if let coding = message.coding {
                            if let previous = codingState, codingConnected {
                                voice.updateMacProgress(from: previous, to: coding)
                            }
                            codingState = coding
                            codingConnected = true
                        }
                    case "coding-reply":
                        if message.commandId == pendingCommandId { commandReply = message }
                    case "voice-reply":
                        if let command = message.commandId, let box = message.box, voiceRequests.contains(command) {
                            voiceReplies[command] = box
                        }
                    case "ended":
                        status = message.detail ?? "The Mac ended the preview."
                        canRetry = true
                        return
                    default:
                        break
                    }
                }
            } onCancel: {
                socket.cancel(with: .goingAway, reason: nil)
            }
        } catch {
            if !Task.isCancelled, sessionId == id, !canRetry {
                status = "Couldn’t connect to the Mac preview. Check that the Mac is sharing and try again."
                canRetry = true
            }
        }
    }

    func submitTask(_ prompt: String) async -> Bool {
        guard codingState?.canSend == true else { return false }
        return await sendCodingCommand(type: "coding-send", prompt: prompt)
    }

    func stopTask(_ runId: String) async {
        guard codingState?.canStop == true else { return }
        _ = await sendCodingCommand(type: "coding-stop", runId: runId)
    }

    func closeProject() async -> Bool {
        await sendCodingCommand(type: "project-close", timeout: .seconds(90))
    }

    func toggleVoice(key: Data?) {
        if voice.active {
            voice.stop()
            return
        }
        commandError = nil
        guard codingConnected, let id = sessionId else {
            voice.stop(message: "Connect to the Mac before starting voice.")
            return
        }
        guard let key else {
            voice.stop(message: "Voice needs a fresh pairing. In Mac Connection, tap Forget Connection and pair again with the Mac token.")
            return
        }
        voice.start { [weak self] request in
            guard let self else { throw CancellationError() }
            return try await self.voiceRequest(request, key: key, session: id)
        }
    }

    private func voiceRequest(_ request: [String: Any], key: Data, session: String) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard sessionId == session, let socket = activeSocket else {
            throw MobileVoiceError("The Mac disconnected.")
        }
        let command = UUID().uuidString
        let payload = try JSONSerialization.data(withJSONObject: request)
        guard payload.count <= 89_000 else { throw MobileVoiceError("The voice tool arguments are too large.") }
        let secret = SymmetricKey(data: key)
        let aad = "webuildfy.voice.v1:\(session):\(command):"
        let encrypted = try AES.GCM.seal(payload, using: secret, authenticating: Data((aad + "request").utf8))
        guard let box = encrypted.combined?.base64EncodedString() else {
            throw MobileVoiceError("Couldn’t encrypt the voice request.")
        }
        voiceRequests.insert(command)
        defer {
            voiceRequests.remove(command)
            voiceReplies[command] = nil
        }
        try await send(Signal(type: "voice-request", id: session, commandId: command, box: box), over: socket)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(request["operation"] as? String == "tool" ? 120 : 12)
        while clock.now < deadline, sessionId == session {
            try Task.checkCancellation()
            if let reply = voiceReplies[command], let bytes = Data(base64Encoded: reply) {
                let sealed = try AES.GCM.SealedBox(combined: bytes)
                let data = try AES.GCM.open(sealed, using: secret, authenticating: Data((aad + "reply").utf8))
                guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw MobileVoiceError("The Mac returned an invalid voice reply.")
                }
                guard response["ok"] as? Bool == true else {
                    throw MobileVoiceError(response["error"] as? String ?? "The Mac couldn’t perform the voice request.")
                }
                return response
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw MobileVoiceError("The Mac didn’t confirm the voice request. Check its connection and pairing.")
    }

    func decideApproval(_ approval: RemoteCodingState.Approval, decision: String) async {
        _ = await sendCodingCommand(type: "coding-approval", approvalId: approval.id, decision: decision)
    }

    private func sendCodingCommand(
        type: String, prompt: String? = nil, runId: String? = nil,
        approvalId: UUID? = nil, decision: String? = nil, timeout: Duration = .seconds(30)
    ) async -> Bool {
        guard codingConnected, !commandPending, let id = sessionId, let socket = activeSocket else { return false }
        let commandId = UUID().uuidString
        commandPending = true
        commandError = nil
        pendingCommandId = commandId
        commandReply = nil
        defer {
            commandPending = false
            pendingCommandId = nil
            commandReply = nil
        }
        do {
            try await send(Signal(type: type, id: id, commandId: commandId, prompt: prompt, runId: runId,
                                  approvalId: approvalId, decision: decision), over: socket)
            let clock = ContinuousClock()
            let deadline = clock.now + timeout
            while clock.now < deadline {
                if let reply = commandReply {
                    if reply.ok == true { return true }
                    commandError = reply.detail ?? "The Mac couldn’t perform this action."
                    return false
                }
                guard sessionId == id else { break }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            // A lost acknowledgement does not tell us whether the Mac acted.
        }
        commandError = "The Mac didn’t confirm this action. Check progress before trying again."
        return false
    }

    private func makeOffer(id: String, ice: [ICEServer]) async throws -> String {
        for _ in 0..<50 {
            try Task.checkCancellation()
            if (try? await webView.evaluateJavaScript("typeof offerPreview === 'function'")) as? Bool == true {
                let result = try await webView.callAsyncJavaScript(
                    "return await offerPreview(id, ice);",
                    arguments: ["id": id, "ice": ice.map(\.arguments)],
                    in: nil, contentWorld: .page
                )
                if let sdp = result as? String { return sdp }
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.cannotDecodeContentData)
    }

    private func send(_ signal: Signal, over socket: URLSessionWebSocketTask) async throws {
        var message = ["type": signal.type, "id": signal.id]
        message["projectId"] = signal.projectId
        message["sdp"] = signal.sdp
        message["commandId"] = signal.commandId
        message["prompt"] = signal.prompt
        message["runId"] = signal.runId
        message["approvalId"] = signal.approvalId?.uuidString
        message["decision"] = signal.decision
        message["box"] = signal.box
        let data = try JSONEncoder().encode(message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func event(id: String, name: String) {
        guard id == sessionId else { return }
        switch name {
        case "connected":
            peerConnected = true
        case "live":
            peerConnected = true
            isLive = true
            canRetry = false
            status = "Live"
        case "failed":
            isLive = false
            status = "Video couldn’t connect. Try with both devices on the same network."
            canRetry = true
        default:
            break
        }
    }

    private struct Signal: Decodable {
        let type: String
        let id: String
        var projectId: String? = nil
        var sdp: String? = nil
        var detail: String? = nil
        var ice: ICEServer? = nil
        var iceServers: [ICEServer]? = nil
        var commandId: String? = nil
        var prompt: String? = nil
        var runId: String? = nil
        var approvalId: UUID? = nil
        var decision: String? = nil
        var ok: Bool? = nil
        var coding: RemoteCodingState? = nil
        var box: String? = nil
    }

    private struct ICEServer: Codable {
        let urls: String
        let username: String?
        let credential: String?

        var arguments: [String: String] {
            var arguments = ["urls": urls]
            arguments["username"] = username
            arguments["credential"] = credential
            return arguments
        }
    }

    private final class EventHandler: NSObject, WKScriptMessageHandler {
        weak var player: RemotePreviewPlayer?

        init(player: RemotePreviewPlayer) { self.player = player }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: String],
                  let id = body["id"], let event = body["event"] else { return }
            player?.event(id: id, name: event)
        }
    }

    private static let page = """
    <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
    <style>
      html,body { margin:0; width:100%; height:100%; overflow:hidden; background:#000; }
      video { display:block; width:100%; height:100%; object-fit:contain; }
    </style>
    <video autoplay playsinline muted></video>
    <script>
    const video = document.querySelector('video');
    let peer, id;
    function report(event) { webkit.messageHandlers.preview.postMessage({id, event}); }
    function gatherIce(pc) {
      if (pc.iceGatheringState === 'complete') return Promise.resolve();
      return new Promise(resolve => {
        const done = () => {
          clearTimeout(timer);
          pc.removeEventListener('icegatheringstatechange', changed);
          resolve();
        };
        const changed = () => { if (pc.iceGatheringState === 'complete') done(); };
        const timer = setTimeout(done, 3500);
        pc.addEventListener('icegatheringstatechange', changed);
      });
    }
    async function offerPreview(sessionId, iceServers) {
      id = sessionId;
      peer = new RTCPeerConnection({ iceServers });
      peer.addTransceiver('video', {direction:'recvonly'});
      peer.ontrack = event => {
        video.srcObject = event.streams[0] || new MediaStream([event.track]);
        video.play().catch(() => report('failed'));
      };
      peer.onconnectionstatechange = () => {
        if (peer.connectionState === 'connected') report('connected');
        if (peer.connectionState === 'failed') report('failed');
      };
      await peer.setLocalDescription(await peer.createOffer());
      await gatherIce(peer);
      return peer.localDescription.sdp;
    }
    async function acceptAnswer(sdp) {
      await peer.setRemoteDescription({type:'answer', sdp});
    }
    function watchNextFrame() {
      if (typeof video.requestVideoFrameCallback === 'function') {
        video.requestVideoFrameCallback(() => report('live'));
      } else if (video.readyState >= 2) {
        report('live');
      } else {
        video.addEventListener('loadeddata', () => report('live'), {once: true});
      }
    }
    function stopPreview() {
      peer?.close();
      video.srcObject = null;
    }
    </script>
    """
}

struct RemotePreviewSurface: UIViewRepresentable {
    let player: RemotePreviewPlayer

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ host: Host, context: Context) {
        host.attach(player.webView)
    }

    final class Host: UIView {
        func attach(_ view: WKWebView) {
            guard view.superview !== self else { return }
            view.removeFromSuperview()
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
    }
}
