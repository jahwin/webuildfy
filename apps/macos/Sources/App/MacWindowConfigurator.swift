import AppKit
import SwiftUI

/// Keeps the main window zoomed to the visible screen at all times.
struct MacWindowConfigurator: NSViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator.shared
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView)
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        static let shared = Coordinator()

        private var observedWindows = NSHashTable<NSWindow>.weakObjects()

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

        private func maximize(window: NSWindow) {
            let frame = WindowMetrics.maximizedFrame(for: window.screen)
            let size = lockedSize(for: window)
            window.minSize = size
            window.maxSize = size
            window.setFrame(frame, display: true)
        }

        private func lockedSize(for window: NSWindow) -> NSSize {
            let frame = WindowMetrics.maximizedFrame(for: window.screen)
            return NSSize(width: frame.width, height: frame.height)
        }
    }
}
