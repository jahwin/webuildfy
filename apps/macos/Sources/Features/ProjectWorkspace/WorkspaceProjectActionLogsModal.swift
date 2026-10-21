import AppKit
import SwiftUI

struct WorkspaceProjectActionLogsModal: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel

    @State private var sendError: String?
    @State private var isSending = false

    private var action: ProjectAction? {
        guard let id = viewModel.projectActionLogsActionId else { return nil }
        return viewModel.projectActions.first { $0.id == id }
    }

    private var logs: String {
        guard let id = viewModel.projectActionLogsActionId else { return "" }
        return viewModel.projectActionLogs[id] ?? ""
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture { close() }

            if let action {
                panel(action)
                    .onTapGesture {}
            }
        }
        .task(id: viewModel.projectActionLogsActionId) {
            sendError = nil
            guard let action else { return }
            _ = await viewModel.fetchProjectActionLogs(action)
        }
    }

    private func panel(_ action: ProjectAction) -> some View {
        VStack(spacing: 0) {
            header(action)
            logBody
            if !logs.isEmpty {
                footer(action)
            }
        }
        .frame(width: 680, height: 480)
        .background(Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255).opacity(0.98))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.55), radius: 32, y: 16)
    }

    private func header(_ action: ProjectAction) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(action.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                Text(action.command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if action.isRunning, action.isLongRunning {
                Button {
                    Task { await viewModel.stopProjectAction(action) }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.18))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Text(action.isRunning ? "Running" : "Idle")
                .font(.system(size: 9, weight: .bold))
                .textCase(.uppercase)
                .foregroundStyle(action.isRunning ? Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255) : Color.white.opacity(0.55))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    action.isRunning
                        ? Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.18)
                        : Color.white.opacity(0.08)
                )
                .clipShape(Capsule())

            iconButton(systemImage: "doc.on.doc", help: "Copy logs", disabled: logs.isEmpty) {
                copyLogs()
            }
            iconButton(systemImage: "xmark", help: "Close") {
                close()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var logBody: some View {
        ProjectActionLogView(text: logs)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.95))
    }

    private func footer(_ action: ProjectAction) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send these logs to the coding agent with a fix request.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.58))
                if let sendError, !sendError.isEmpty {
                    Text(sendError)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                }
            }
            Spacer(minLength: 8)
            Button {
                Task { await sendToAgent(action) }
            } label: {
                HStack(spacing: 6) {
                    if isSending || viewModel.isSendingCodingPrompt {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "cpu")
                    }
                    Text(isSending || viewModel.isSendingCodingPrompt ? "Sending..." : "Send to coding agent")
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.28))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .disabled(isSending || viewModel.isSendingCodingPrompt)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func iconButton(systemImage: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.white.opacity(disabled ? 0.35 : 0.82))
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .disabled(disabled)
        .help(help)
    }

    private func close() {
        viewModel.projectActionLogsActionId = nil
        sendError = nil
    }

    private func copyLogs() {
        guard let action else { return }
        Task { @MainActor in
            let text = await viewModel.fetchProjectActionLogs(action)
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private func sendToAgent(_ action: ProjectAction) async {
        sendError = nil
        isSending = true
        defer { isSending = false }
        let latest = await viewModel.fetchProjectActionLogs(action)
        let prompt = Self.fixPrompt(action: action, logs: latest)
        guard !prompt.isEmpty else { return }
        let sent = await viewModel.sendCodingPrompt(prompt)
        if sent {
            close()
        } else {
            sendError = viewModel.codingAgentError ?? "Could not send logs to the coding agent. Try again."
        }
    }

    private static func fixPrompt(action: ProjectAction, logs: String) -> String {
        let trimmed = logs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let excerpt = trimmed.count > 12_000 ? String(trimmed.suffix(12_000)) : trimmed
        return """
        The project action "\(action.name)" failed or produced errors when running `\(action.command)`.

        Please investigate the codebase and fix the issue so this command runs successfully.

        Action output:
        ```
        \(excerpt)
        ```
        """
    }
}

/// Keep log retention and display bounded by bytes, without splitting UTF-8.
enum ProjectActionLogText {
    static func tail(_ text: String, maximumBytes: Int) -> String {
        guard text.utf8.count > maximumBytes else { return text }
        var bytes = text.utf8.suffix(maximumBytes)
        while let first = bytes.first, first & 0xC0 == 0x80 { bytes = bytes.dropFirst() }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func displayed(_ text: String) -> String {
        guard !text.isEmpty else { return "No output yet. Run this action to see logs here." }
        let tail = tail(text, maximumBytes: 64 * 1024)
        return tail.utf8.count < text.utf8.count
            ? "[Showing latest 64 KB. Copy logs for all retained output.]\n" + tail
            : tail
    }
}

/// Native text storage appends small updates without SwiftUI laying out the whole
/// retained log or animating a giant Text view for every output event.
struct ProjectActionLogView: NSViewRepresentable {
    let text: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.textColor = NSColor(srgbRed: 226 / 255, green: 232 / 255, blue: 240 / 255, alpha: 0.88)
        view.textContainerInset = NSSize(width: 14, height: 14)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        view.layoutManager?.allowsNonContiguousLayout = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let displayed = ProjectActionLogText.displayed(text)
        let previous = context.coordinator.displayed
        guard displayed != previous else { return }
        if !previous.isEmpty, displayed.hasPrefix(previous) {
            let remainder = String(decoding: displayed.utf8.dropFirst(previous.utf8.count), as: UTF8.self)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: view.font ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: view.textColor ?? NSColor.textColor,
            ]
            view.textStorage?.append(NSAttributedString(string: remainder, attributes: attributes))
        } else {
            view.string = displayed
        }
        context.coordinator.displayed = displayed
        // Resolve the bounded document before scrolling. With deferred text
        // layout, scrollToEndOfDocument can otherwise stop at an old height.
        if let container = view.textContainer {
            view.layoutManager?.ensureLayout(for: container)
        }
        view.scrollRangeToVisible(NSRange(location: view.string.utf16.count, length: 0))
    }

    final class Coordinator {
        var displayed = ""
    }
}
