import AppKit
import OSLog
import WebKit

/// Encodes snapshots of the active preview tab as a video-only WebRTC track.
@MainActor
final class MobilePreviewEncoder {
    private static let log = Logger(subsystem: "com.webuildfy.macos", category: "RemotePreview")
    let webView: WKWebView
    private var sentFrame = false

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.loadHTMLString(Self.page, baseURL: URL(string: "http://localhost"))
    }

    func answer(offer: String, ice: MobilePreviewICEServer?) async throws -> String {
        for _ in 0..<50 {
            try Task.checkCancellation()
            if (try? await webView.evaluateJavaScript("typeof answerPreview === 'function'")) as? Bool == true {
                let result = try await webView.callAsyncJavaScript(
                    "return await answerPreview(offer, ice);",
                    arguments: ["offer": offer, "ice": ice.map { [$0.webKitArguments] } ?? []],
                    in: nil, contentWorld: .page
                )
                if let sdp = result as? String {
                    let offered = offer.components(separatedBy: "a=candidate:").count - 1
                    let answered = sdp.components(separatedBy: "a=candidate:").count - 1
                    Self.log.notice("Preview ICE candidates: phone \(offered), Mac \(answered)")
                    return sdp
                }
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.cannotDecodeContentData)
    }

    func draw(snapshot: NSImage) async throws {
        guard let cgImage = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let jpeg = NSBitmapImageRep(cgImage: cgImage).representation(
                using: .jpeg, properties: [.compressionFactor: 0.72]
              ) else { return }
        _ = try await webView.callAsyncJavaScript(
            "await drawPreview(jpeg);",
            arguments: ["jpeg": jpeg.base64EncodedString()], in: nil, contentWorld: .page
        )
        if !sentFrame {
            sentFrame = true
            Self.log.notice("Captured first Mac preview frame")
        }
    }

    func stop() {
        webView.evaluateJavaScript("stopPreview()")
    }

    private static let page = """
    <!doctype html><meta charset="utf-8"><canvas width="960" height="540"></canvas>
    <script>
    const canvas = document.querySelector('canvas');
    const context = canvas.getContext('2d', { alpha: false });
    let peer, stream;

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

    async function answerPreview(offer, iceServers) {
      peer = new RTCPeerConnection({ iceServers });
      stream = canvas.captureStream(8);
      await peer.setRemoteDescription({ type: 'offer', sdp: offer });
      peer.addTrack(stream.getVideoTracks()[0], stream);
      await peer.setLocalDescription(await peer.createAnswer());
      await gatherIce(peer);
      return peer.localDescription.sdp;
    }

    async function drawPreview(jpeg) {
      const image = new Image();
      await new Promise((resolve, reject) => {
        image.onload = resolve;
        image.onerror = reject;
        image.src = 'data:image/jpeg;base64,' + jpeg;
      });
      const scale = Math.min(canvas.width / image.width, canvas.height / image.height);
      const width = image.width * scale;
      const height = image.height * scale;
      context.fillStyle = 'black';
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.drawImage(image, (canvas.width - width) / 2, (canvas.height - height) / 2, width, height);
    }

    function stopPreview() {
      peer?.close();
      stream?.getTracks().forEach(track => track.stop());
    }
    </script>
    """
}
