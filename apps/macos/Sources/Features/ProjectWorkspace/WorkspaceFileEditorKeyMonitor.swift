import AppKit
import SwiftUI

struct WorkspaceFileEditorKeyMonitor: NSViewRepresentable {
    var onSave: () -> Void
    var onClose: () -> Void
    var onBack: (() -> Void)? = nil
    var onForward: (() -> Void)? = nil
    var onFind: (() -> Bool)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onSave: onSave, onClose: onClose, onBack: onBack, onForward: onForward, onFind: onFind)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.view = view
        context.coordinator.start()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onSave = onSave
        context.coordinator.onClose = onClose
        context.coordinator.onBack = onBack
        context.coordinator.onForward = onForward
        context.coordinator.onFind = onFind
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onSave: () -> Void
        var onClose: () -> Void
        var onBack: (() -> Void)? = nil
        var onForward: (() -> Void)? = nil
        var onFind: (() -> Bool)?
        var monitor: Any?
        weak var view: NSView?

        init(onSave: @escaping () -> Void, onClose: @escaping () -> Void, onBack: (() -> Void)?, onForward: (() -> Void)?, onFind: (() -> Bool)?) {
            self.onSave = onSave
            self.onClose = onClose
            self.onBack = onBack
            self.onForward = onForward
            self.onFind = onFind
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.view?.window, event.window === window else { return event }
                let characters = event.charactersIgnoringModifiers?.lowercased()
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                   characters == "f", self.onFind?() == true {
                    return nil
                }
                if event.modifierFlags.contains(.command), characters == "s" {
                    let save = self.onSave
                    DispatchQueue.main.async(execute: save)
                    return nil
                }
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, ["[", "]"].contains(characters ?? "") {
                    let action = characters == "[" ? self.onBack : self.onForward
                    if let action {
                        DispatchQueue.main.async(execute: action)
                        return nil
                    }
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
