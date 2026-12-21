import AppKit
import SwiftUI
import WebKit

@MainActor
@Observable
final class ChatGPTVoiceSignInController: NSObject, WKNavigationDelegate, WKUIDelegate {
    private(set) var status = "Sign in to ChatGPT. The session token is picked up automatically."
    private(set) var isCapturing = false
    private(set) var capturedSession: ChatGPTVoiceSession?
    private(set) var error: String?

    let webView: WKWebView
    private var pollTask: Task<Void, Never>?
    private var popup: ChatGPTVoiceAuthPopup?
    private var finished = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = ChatGPTVoiceAuth.websiteDataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = ChatGPTVoiceAuth.safariUserAgent
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func start() {
        finished = false
        capturedSession = nil
        error = nil
        status = "Sign in to ChatGPT. The session token is picked up automatically."
        webView.load(URLRequest(url: ChatGPTVoiceAuth.loginURL))
        startPolling()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        popup?.close()
        popup = nil
        webView.stopLoading()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await captureIfPossible() }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        configuration.websiteDataStore = ChatGPTVoiceAuth.websiteDataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let popupView = WKWebView(frame: .zero, configuration: configuration)
        popupView.customUserAgent = ChatGPTVoiceAuth.safariUserAgent
        popupView.navigationDelegate = self
        popupView.uiDelegate = self
        let popup = ChatGPTVoiceAuthPopup(webView: popupView, features: windowFeatures)
        popup.onClose = { [weak self] in
            self?.popup = nil
            Task { await self?.captureIfPossible() }
        }
        self.popup?.close()
        self.popup = popup
        popup.show()
        return popupView
    }

    func webViewDidClose(_ webView: WKWebView) {
        if popup?.webView === webView {
            popup?.close()
            popup = nil
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.captureIfPossible()
                try? await Task.sleep(for: .milliseconds(900))
            }
        }
    }

    private func captureIfPossible() async {
        guard !finished else { return }
        isCapturing = true
        defer { isCapturing = false }

        let session = await sessionFromWebView()
        let resolved = if let session { session } else { await ChatGPTVoiceAuth.refreshSessionFromCookies() }
        if let resolved {
            finished = true
            capturedSession = resolved
            status = resolved.email.map { "Signed in as \($0)." } ?? "ChatGPT session captured."
            pollTask?.cancel()
            pollTask = nil
            popup?.close()
            popup = nil
        }
    }

    private func sessionFromWebView() async -> ChatGPTVoiceSession? {
        let target = popup?.webView ?? webView
        guard ChatGPTVoiceAuth.isChatGPTHost(target.url) || ChatGPTVoiceAuth.isChatGPTHost(webView.url) else {
            return nil
        }
        let script = """
        const response = await fetch("https://chatgpt.com/api/auth/session", {
          credentials: "include",
          cache: "no-store",
          headers: { "Accept": "application/json" }
        });
        if (!response.ok) return "";
        return JSON.stringify(await response.json());
        """
        let views = [webView, popup?.webView].compactMap { $0 }
        for view in views where ChatGPTVoiceAuth.isChatGPTHost(view.url) {
            do {
                let result = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
                if let raw = result as? String, let session = ChatGPTVoiceAuth.parseSessionJSON(raw) {
                    return session
                }
            } catch {
                continue
            }
        }
        return nil
    }
}

struct ChatGPTVoiceSignInDialog: View {
    var onCaptured: (ChatGPTVoiceSession) -> Void
    var onCancel: () -> Void
    @State private var controller = ChatGPTVoiceSignInController()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sign in with ChatGPT")
                    .font(.headline)
                Spacer()
                if controller.isCapturing {
                    ProgressView().controlSize(.small)
                }
            }
            Text(controller.status)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ChatGPTVoiceWebView(webView: controller.webView)
                .frame(width: 460, height: 620)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                }
            HStack {
                Spacer()
                Button("Cancel") {
                    controller.stop()
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 492)
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
        .onChange(of: controller.capturedSession) { _, session in
            guard let session else { return }
            controller.stop()
            onCaptured(session)
        }
    }
}

private struct ChatGPTVoiceWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private final class ChatGPTVoiceAuthPopup: NSObject, NSWindowDelegate {
    let webView: WKWebView
    let window: NSWindow
    var onClose: (() -> Void)?
    private var didClose = false

    init(webView: WKWebView, features: WKWindowFeatures) {
        self.webView = webView
        let width = Self.length(features.width, fallback: 480)
        let height = Self.length(features.height, fallback: 640)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ChatGPT sign-in"
        window.contentView = webView
        window.setContentSize(NSSize(width: width, height: height))
        window.minSize = NSSize(width: 420, height: 520)
        window.isReleasedWhenClosed = false
        window.level = .floating
        self.window = window
        super.init()
        window.delegate = self
    }

    func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        guard !didClose else { return }
        didClose = true
        window.delegate = nil
        window.close()
        onClose?()
        onClose = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard !didClose else { return }
        didClose = true
        onClose?()
        onClose = nil
    }

    private static func length(_ value: NSNumber?, fallback: CGFloat) -> CGFloat {
        guard let number = value?.doubleValue, number >= 320 else { return fallback }
        return CGFloat(number)
    }
}
