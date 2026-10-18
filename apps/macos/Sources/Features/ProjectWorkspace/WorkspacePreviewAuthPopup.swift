import AppKit
import WebKit

/// Sign-in window for `window.open` (Google, Figma, and other OAuth popups).
/// Uses the configuration WebKit passes in so `window.opener` still works.
final class WorkspacePreviewAuthPopup: NSObject, NSWindowDelegate {
    let webView: WKWebView
    let window: NSWindow
    var onClose: (() -> Void)?
    private var didClose = false

    init(webView: WKWebView, features: WKWindowFeatures) {
        self.webView = webView
        let width = Self.length(features.width, fallback: 520)
        let height = Self.length(features.height, fallback: 720)
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sign in"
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
