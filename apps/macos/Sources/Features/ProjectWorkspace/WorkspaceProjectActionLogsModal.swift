import AppKit
import SwiftUI

struct WorkspaceProjectActionLogsModal: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel

    @State private var sendError: String?
    @State private var isSending = false
    @State private var followsOutput = true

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
            followsOutput = true
            guard let action else { return }
            _ = await viewModel.fetchProjectActionLogs(action)
        }
    }

    private func panel(_ action: ProjectAction) -> some View {
        VStack(spacing: 0) {
            header(action)
            logBody
            toolbar(action)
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
        ProjectActionLogView(text: logs, followsOutput: followsOutput)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.95))
    }

    /// Mirrors the Rust action panel: follow the live tail, jump to the preview,
    /// or start/stop the action without leaving its output.
    private func toolbar(_ action: ProjectAction) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle(isOn: $followsOutput) {
                Text("Follow output")
                    .font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .foregroundStyle(Color.white.opacity(0.72))

            Spacer(minLength: 8)

            if action.effectivePreviewURL != nil {
                Button {
                    viewModel.openProjectActionPreview(action)
                    close()
                } label: {
                    Label("Open preview", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .foregroundStyle(Color.white.opacity(0.82))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Button {
                Task {
                    if action.isRunning {
                        await viewModel.stopProjectAction(action)
                    } else {
                        await viewModel.runProjectAction(action)
                    }
                }
            } label: {
                Label(
                    action.isRunning ? "Stop" : "Run",
                    systemImage: action.isRunning ? "stop.fill" : "play.fill"
                )
                .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(WorkspaceButtonStyle())
            .foregroundStyle(
                action.isRunning
                    ? Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)
                    : Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255)
            )
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                action.isRunning
                    ? Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.18)
                    : Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.18)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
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
            .buttonStyle(WorkspaceButtonStyle())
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
        .buttonStyle(WorkspaceButtonStyle())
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
    /// Pin the viewport to the newest output unless the reader turned following off.
    var followsOutput: Bool = true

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
        let followChanged = followsOutput != context.coordinator.follows
        context.coordinator.follows = followsOutput
        var changed = false
        if displayed != previous {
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
            changed = true
        }
        // Resolve the bounded document before scrolling. With deferred text
        // layout, scrollToEndOfDocument can otherwise stop at an old height.
        if let container = view.textContainer {
            view.layoutManager?.ensureLayout(for: container)
        }
        // Either new output or turning Follow back on should jump to the tail;
        // leave the reader's scroll position alone otherwise.
        if followsOutput, changed || followChanged {
            view.scrollRangeToVisible(NSRange(location: view.string.utf16.count, length: 0))
        }
    }

    final class Coordinator {
        var displayed = ""
        var follows = true
    }
}
