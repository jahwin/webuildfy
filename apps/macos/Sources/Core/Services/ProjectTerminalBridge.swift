import Foundation
import SwiftTerm

/// Shared handle so the voice agent can type into the project terminal without pressing Enter.
@MainActor
final class ProjectTerminalBridge {
    static let shared = ProjectTerminalBridge()

    private weak var terminal: LocalProcessTerminalView?
    var restart: (() -> Void)?
    private var pendingDraft: String?

    func attach(_ terminal: LocalProcessTerminalView) {
        self.terminal = terminal
        if let pendingDraft {
            self.pendingDraft = nil
            terminal.send(txt: pendingDraft)
        }
    }

    func detach(_ terminal: LocalProcessTerminalView) {
        if self.terminal === terminal {
            self.terminal = nil
        }
    }

    func draft(_ command: String) -> String {
        let sanitized = Self.sanitize(command)
        guard !sanitized.isEmpty else {
            return "Say the command to type. I will not run it."
        }
        guard let terminal else {
            pendingDraft = sanitized
            return "Opening the terminal and typing \(sanitized). Press Enter when you want to run it."
        }
        terminal.send(txt: sanitized)
        return "Typed \(sanitized) in the terminal. Press Enter when you want to run it. I did not submit it."
    }

    func clear() -> String {
        pendingDraft = nil
        guard restart != nil else {
            return "The terminal is not open yet."
        }
        restart?()
        return "Cleared the terminal."
    }

    nonisolated static func sanitize(_ command: String) -> String {
        let firstLine = command
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first
            .map(String.init) ?? ""
        let stripped = firstLine.unicodeScalars.filter { scalar in
            let value = scalar.value
            return value >= 32 && value != 127
        }
        return String(String.UnicodeScalarView(stripped))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\\"))
    }
}
