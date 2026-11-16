import AppKit
import SwiftUI

/// Keeps the main window zoomed to the visible screen at all times.
struct MacWindowConfigurator: NSViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator.shared
    }

    func makeNSView(context: Context) -> NSView {
        let view = TrafficLightAligningView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView)
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        static let shared = Coordinator()

        private var observedWindows = NSHashTable<NSWindow>.weakObjects()
        private var isAligningTrafficLights = false

        private override init() {
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(screenParametersDidChange),
                name: NSApplication.didChangeScreenParametersNotification,
                object: nil
            )
        }

        func attach(to view: NSView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, let window = view.window else { return }
                self.register(window: window)
            }
        }

        func register(window: NSWindow) {
            if !observedWindows.contains(window) {
                observedWindows.add(window)
                window.delegate = self
            }
            applyHiddenTitleBarChrome(to: window)
            maximize(window: window)
            alignTrafficLights(in: window)
        }

        /// Matches Electron `titleBarStyle: 'hiddenInset'` — content under the title bar, standard traffic lights.
        private func applyHiddenTitleBarChrome(to window: NSWindow) {
            window.title = AppConfiguration.displayName
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isOpaque = true
            window.backgroundColor = NSColor(
                red: 5 / 255,
                green: 5 / 255,
                blue: 5 / 255,
                alpha: 1
            )
            window.toolbar = nil
            window.isMovableByWindowBackground = false
            if #available(macOS 11.0, *) {
                window.titlebarSeparatorStyle = .none
            }
        }

        @objc private func screenParametersDidChange() {
            for window in observedWindows.allObjects {
                maximize(window: window)
            }
        }

        func windowDidChangeScreen(_ notification: Notification) {
            guard let window = notification.object as? NSWindow else { return }
            maximize(window: window)
        }

        func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
            lockedSize(for: sender)
        }

        func windowDidUpdate(_ notification: Notification) {
            guard let window = notification.object as? NSWindow else { return }
            alignTrafficLights(in: window)
        }

        private func maximize(window: NSWindow) {
            let frame = WindowMetrics.maximizedFrame(for: window.screen)
            let size = lockedSize(for: window)
            window.minSize = size
            window.maxSize = size
            window.setFrame(frame, display: true)
            alignTrafficLights(in: window)
        }

        /// The system parks the close, minimize, and zoom buttons in the short title bar.
        /// The browser toolbar controls are taller, so those buttons get moved down onto the same center line.
        fileprivate func alignTrafficLights(in window: NSWindow) {
            guard !isAligningTrafficLights,
                  !window.styleMask.contains(.fullScreen),
                  let contentView = window.contentView else { return }

            isAligningTrafficLights = true
            defer { isAligningTrafficLights = false }

            let centerFromTop = WindowChromeMetrics.browserToolbarButtonCenterFromTop
            let contentPoint = NSPoint(
                x: 0,
                y: contentView.isFlipped ? centerFromTop : contentView.bounds.height - centerFromTop
            )

            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(kind),
                      !button.isHidden,
                      let container = button.superview else { continue }
                let center = container.convert(contentPoint, from: contentView)
                let originY = center.y - button.frame.height / 2
                guard abs(button.frame.origin.y - originY) > 0.5 else { continue }
                button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: originY))
            }
        }

        private func lockedSize(for window: NSWindow) -> NSSize {
            let frame = WindowMetrics.maximizedFrame(for: window.screen)
            return NSSize(width: frame.width, height: frame.height)
        }
    }
}

/// Re-applies traffic-light alignment after AppKit lays the title bar out again.
private final class TrafficLightAligningView: NSView {
    override func layout() {
        super.layout()
        guard let window else { return }
        MacWindowConfigurator.Coordinator.shared.alignTrafficLights(in: window)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        MacWindowConfigurator.Coordinator.shared.alignTrafficLights(in: window)
    }
}

/// Hides the host window's traffic lights for the lifetime of an expanded editor.
struct HiddenWindowTrafficLights: NSViewRepresentable {
    func makeNSView(context: Context) -> VisibilityView { VisibilityView() }

    func updateNSView(_ nsView: VisibilityView, context: Context) {}

    static func dismantleNSView(_ nsView: VisibilityView, coordinator: ()) {
        nsView.restore()
    }

    final class VisibilityView: NSView {
        private var originals: [NSButton: Bool] = [:]

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { restore() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hideButtons()
        }

        override func layout() {
            super.layout()
            hideButtons()
        }

        private func hideButtons() {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window?.standardWindowButton(kind) else { continue }
                if originals[button] == nil { originals[button] = button.isHidden }
                if !button.isHidden { button.isHidden = true }
            }
        }

        func restore() {
            for (button, wasHidden) in originals {
                button.isHidden = wasHidden
            }
            originals.removeAll()
        }
    }
}
