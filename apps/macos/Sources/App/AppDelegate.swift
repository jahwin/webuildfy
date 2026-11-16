import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isFinishingQuit = false
    private var didReplyToQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()

        DispatchQueue.main.async {
            for window in NSApp.windows {
                MacWindowConfigurator.Coordinator.shared.register(window: window)
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        false
    }

    /// Closing the whole app must not orphan project dev servers. Stop every
    /// action the host served (the same cleanup the Rust desktop app does when
    /// it quits), bounded so a wedged host cannot hang termination.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isFinishingQuit else { return .terminateLater }
        guard ProjectActionsClient.shared.hostIsRunning else { return .terminateNow }
        isFinishingQuit = true
        Task { @MainActor in
            await ProjectActionsClient.shared.shutdown()
            self.replyToQuit(sender)
        }
        // Safety net: the host exits with the app, and shutdown already bounded
        // each stop request. Never leave Cmd+Q spinning forever.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            self.replyToQuit(sender)
        }
        return .terminateLater
    }

    private func replyToQuit(_ sender: NSApplication) {
        guard !didReplyToQuit else { return }
        didReplyToQuit = true
        sender.reply(toApplicationShouldTerminate: true)
    }
}
