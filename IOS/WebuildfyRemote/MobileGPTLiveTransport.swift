import AVFoundation
import WebKit

/// Matches the Mac GPT-Live transport: WebRTC carries audio and the sideband carries tool events.
@MainActor
final class MobileGPTLiveTransport: NSObject, WKUIDelegate, WKScriptMessageHandler {
    private static let origin = URL(string: "https://webuildfy.local")!
    private var webView: WKWebView?
    private var onMicrophoneMuted: ((Bool) -> Void)?
    private var onFailure: ((String) -> Void)?

    func connect(
        session: URLSession, apiKey: String, model: String, voice: String, instructions: String,
        onMicrophoneMuted: @escaping (Bool) -> Void,
        onFailure: @escaping (String) -> Void
    ) async throws -> URLSessionWebSocketTask {
        self.onFailure = onFailure
        // WebKit owns the audio session for this WebRTC call.
        self.onMicrophoneMuted = onMicrophoneMuted

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(self, name: "voiceTransport")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        self.webView = webView
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).compactMap(\.keyWindow).first else {
            throw MobileVoiceError("Open the iPhone workspace before starting voice.")
        }
        window.insertSubview(webView, at: 0)
        webView.loadHTMLString(Self.page, baseURL: Self.origin)

        let offer = try await makeOffer(webView)
        try Task.checkCancellation()
        let created = try await createSession(
            session, apiKey: apiKey, model: model, voice: voice, instructions: instructions, offer: offer
        )
        try Task.checkCancellation()
        _ = try await webView.callAsyncJavaScript(
            "await acceptVoiceAnswer(answer);",
            arguments: ["answer": Self.normalizedSDP(created.answer)], in: nil, contentWorld: .page
        )
        try Task.checkCancellation()

        let endpoint = URL(string: "wss://api.openai.com/v1/live/sessions")!
            .appendingPathComponent(created.id).appendingPathComponent("attach")
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let sideband = session.webSocketTask(with: request)
        sideband.resume()
        return sideband
    }

    func stop() {
        onFailure = nil
        onMicrophoneMuted = nil
        if let webView {
            webView.setMicrophoneCaptureState(.none, completionHandler: nil)
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "voiceTransport")
            self.webView = nil
            Task {
                _ = try? await webView.callAsyncJavaScript(
                    "if (typeof stopVoice === 'function') await stopVoice();",
                    arguments: [:], in: nil, contentWorld: .page
                )
                webView.loadHTMLString("", baseURL: nil)
                webView.removeFromSuperview()
            }
        }

    }

    private func makeOffer(_ webView: WKWebView) async throws -> String {
        for _ in 0..<50 {
            try Task.checkCancellation()
            if (try? await webView.evaluateJavaScript("typeof makeVoiceOffer === 'function'")) as? Bool == true {
                guard let offer = try await webView.callAsyncJavaScript(
                    "return await makeVoiceOffer();", arguments: [:], in: nil, contentWorld: .page
                ) as? String else { break }
                return Self.normalizedSDP(offer)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw MobileVoiceError("The iPhone couldn’t prepare GPT-Live microphone audio.")
    }

    private func createSession(
        _ session: URLSession, apiKey: String, model: String, voice: String, instructions: String, offer: String
    ) async throws -> (id: String, answer: String) {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/live/sessions")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "session": [
                "model": model, "instructions": instructions, "delegation": ["type": "client"],
                "audio": ["output": ["voice": voice]]
            ],
            "transport": ["type": "webrtc", "sdp": offer]
        ])
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 {
            throw MobileVoiceError("OpenAI is limiting new GPT-Live sessions. Wait a moment and retry, or check your API project’s usage limits.")
        }
        guard (200...299).contains(status) else {
            throw MobileVoiceError("OpenAI couldn’t start GPT-Live (HTTP \(status)). Check Voice AI settings on the Mac.")
        }
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (payload["session"] as? [String: Any])?["id"] as? String, !id.isEmpty,
              let answer = (payload["transport"] as? [String: Any])?["sdp"] as? String, !answer.isEmpty else {
            throw MobileVoiceError("OpenAI returned an incomplete GPT-Live connection.")
        }
        return (id, answer)
    }

    private static func normalizedSDP(_ value: String) -> String {
        let lines = value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\r\n").trimmingCharacters(in: .newlines) + "\r\n"
    }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let permitted = self.webView === webView && frame.isMainFrame && type == .microphone &&
            origin.protocol == "https" && origin.host == Self.origin.host &&
            AVAudioApplication.shared.recordPermission == .granted
        decisionHandler(permitted ? .grant : .deny)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === webView, message.name == "voiceTransport",
              let event = message.body as? String else { return }
        switch event {
        case "mic-muted": onMicrophoneMuted?(true)
        case "mic-unmuted": onMicrophoneMuted?(false)
        case "failed": onFailure?("GPT-Live audio disconnected. Tap Start Voice to reconnect.")
        case "closed": onFailure?("The voice provider ended GPT-Live. Tap Start Voice to reconnect.")
        case "playback": onFailure?("iPhone couldn’t play GPT-Live audio. Check the speaker route and try again.")
        default: break
        }
    }

    private static let page = """
    <!doctype html><meta charset="utf-8"><audio autoplay playsinline></audio>
    <script>
    let peer, channel, mic, stopped = false, disconnectTimer;
    const output = document.querySelector('audio');
    function fail(reason) { if (!stopped) webkit.messageHandlers.voiceTransport.postMessage(reason); }
    function timeout(ms, message) {
      return new Promise((_, reject) => setTimeout(() => reject(new Error(message)), ms));
    }

    async function makeVoiceOffer() {
      const capture = navigator.mediaDevices.getUserMedia({audio: {echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1}});
      capture.then(stream => { if (stopped) stream.getTracks().forEach(track => track.stop()); }, () => {});
      mic = await Promise.race([capture, timeout(10000, 'Microphone did not start')]);
      if (stopped) throw new Error('Voice was stopped');
      peer = new RTCPeerConnection();
      mic.getAudioTracks().forEach(track => {
        peer.addTrack(track, mic);
        track.addEventListener('mute', () => fail('mic-muted'));
        track.addEventListener('unmute', () => fail('mic-unmuted'));
      });
      channel = peer.createDataChannel('oai-events');
      channel.addEventListener('message', event => {
        if (JSON.parse(event.data).type === 'session.closed') fail('closed');
      });
      peer.ontrack = event => {
        output.srcObject = event.streams[0] || new MediaStream([event.track]);
        output.play().catch(() => fail('playback'));
      };
      peer.onconnectionstatechange = () => {
        clearTimeout(disconnectTimer);
        if (peer.connectionState === 'failed') fail('failed');
        if (peer.connectionState === 'disconnected') {
          disconnectTimer = setTimeout(() => fail('failed'), 8000);
        }
      };
      await peer.setLocalDescription(await peer.createOffer());
      await new Promise(resolve => {
        if (peer.iceGatheringState === 'complete') { resolve(); return; }
        const finish = () => {
          clearTimeout(timer);
          peer.removeEventListener('icegatheringstatechange', changed);
          resolve();
        };
        const changed = () => { if (peer.iceGatheringState === 'complete') finish(); };
        const timer = setTimeout(finish, 2500);
        peer.addEventListener('icegatheringstatechange', changed);
      });
      return peer.localDescription.sdp;
    }

    async function acceptVoiceAnswer(sdp) {
      const ready = new Promise(resolve => {
        const started = event => {
          if (JSON.parse(event.data).type !== 'session.started') return;
          channel.removeEventListener('message', started);
          resolve();
        };
        channel.addEventListener('message', started);
      });
      await Promise.all([
        peer.setRemoteDescription({type: 'answer', sdp}),
        Promise.race([ready, timeout(12000, 'GPT-Live audio did not connect')])
      ]);
      channel.send(JSON.stringify({type: 'session.input_audio.unmute'}));
    }

    async function stopVoice() {
      stopped = true;
      clearTimeout(disconnectTimer);
      output.pause();
      mic?.getTracks().forEach(track => track.stop());
      if (channel?.readyState === 'open') {
        const closed = new Promise(resolve => {
          channel.addEventListener('message', event => {
            if (JSON.parse(event.data).type === 'session.closed') resolve();
          });
        });
        try {
          channel.send(JSON.stringify({type: 'session.close'}));
          await Promise.race([closed, new Promise(resolve => setTimeout(resolve, 1500))]);
        } catch {}
      }
      channel?.close();
      peer?.close();
      output.srcObject = null;
    }
    </script>
    """
}
