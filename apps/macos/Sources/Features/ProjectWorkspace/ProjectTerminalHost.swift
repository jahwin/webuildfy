import AppKit
import SwiftTerm
import SwiftUI

struct ProjectTerminalHost: NSViewRepresentable {
    let launch: ProjectTerminalLaunch

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> TerminalContainerView {
        let terminal = LocalProcessTerminalView(frame: .zero)
        terminal.font = NSFont(name: "Menlo", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        terminal.nativeBackgroundColor = TerminalHostChrome.background
        terminal.nativeForegroundColor = TerminalHostChrome.foreground
        terminal.caretColor = TerminalHostChrome.caret
        terminal.caretTextColor = TerminalHostChrome.background
        terminal.selectedTextBackgroundColor = TerminalHostChrome.selection
        terminal.optionAsMetaKey = false
        terminal.focusRingType = .none
        terminal.layer?.backgroundColor = TerminalHostChrome.background.cgColor
        terminal.terminal.changeHistorySize(5000)
        terminal.processDelegate = context.coordinator
        context.coordinator.terminal = terminal
        ProjectTerminalBridge.shared.attach(terminal)
        let container = TerminalContainerView(terminal: terminal)
        let launch = launch
        container.onReadyForProcess = { [weak coordinator = context.coordinator] ready in
            guard let coordinator, !coordinator.started else { return }
            coordinator.started = true
            ready.startProcess(
                executable: launch.shell,
                args: ["-l"],
                environment: launch.environment,
                execName: nil,
                currentDirectory: launch.cwd
            )
            ready.window?.makeFirstResponder(ready)
        }
        return container
    }

    func updateNSView(_ nsView: TerminalContainerView, context: Context) {
        nsView.startProcessIfReady()
    }

    static func dismantleNSView(_ nsView: TerminalContainerView, coordinator: Coordinator) {
        if let terminal = coordinator.terminal {
            ProjectTerminalBridge.shared.detach(terminal)
        }
        coordinator.ignoreExit = true
        coordinator.terminal = nil
        nsView.terminal.terminate()
    }

    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        weak var terminal: LocalProcessTerminalView?
        var started = false
        var ignoreExit = false
        private var announcedExit = false

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            let exited = source
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.ignoreExit, !self.announcedExit else { return }
                self.announcedExit = true
                exited.feed(text: "\r\n\u{001B}[38;5;245m[Process exited]\u{001B}[0m")
            }
        }
    }
}

final class TerminalContainerView: NSView {
    let terminal: LocalProcessTerminalView
    var onReadyForProcess: ((LocalProcessTerminalView) -> Void)?

    init(terminal: LocalProcessTerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = TerminalHostChrome.background.cgColor
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        terminal.frame = bounds
        startProcessIfReady()
    }

    func startProcessIfReady() {
        guard bounds.width > 40, bounds.height > 40 else { return }
        onReadyForProcess?(terminal)
    }
}

private enum TerminalHostChrome {
    static let background = NSColor(srgbRed: 10 / 255, green: 10 / 255, blue: 10 / 255, alpha: 1)
    static let foreground = NSColor(srgbRed: 244 / 255, green: 244 / 255, blue: 245 / 255, alpha: 1)
    static let caret = NSColor(srgbRed: 167 / 255, green: 139 / 255, blue: 250 / 255, alpha: 1)
    static let selection = NSColor(srgbRed: 167 / 255, green: 139 / 255, blue: 250 / 255, alpha: 0.28)
}
