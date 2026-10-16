import AppKit
import SwiftUI

struct WorkspaceFileEditorKeyMonitor: NSViewRepresentable {
    var onSave: () -> Void
    var onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSave: onSave, onClose: onClose)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.start()
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onSave = onSave
        context.coordinator.onClose = onClose
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onSave: () -> Void
        var onClose: () -> Void
        var monitor: Any?

        init(onSave: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.onSave = onSave
            self.onClose = onClose
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let characters = event.charactersIgnoringModifiers?.lowercased()
                if event.modifierFlags.contains(.command), characters == "s" {
                    let save = self.onSave
                    DispatchQueue.main.async(execute: save)
                    return nil
                }
                if event.keyCode == 53 {
                    let close = self.onClose
                    DispatchQueue.main.async(execute: close)
                    return nil
                }
                return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }
}
