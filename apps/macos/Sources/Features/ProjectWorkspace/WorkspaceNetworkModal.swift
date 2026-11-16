import AppKit
import SwiftUI

struct WorkspaceNetworkModal: View {
    let tabId: String
    let tabLabel: String
    let projectName: String
    let entries: [WorkspaceNetworkEntry]
    var isSendingToCodingAgent = false
    var isCodingBusy = false
    let onClose: () -> Void
    let onClear: () -> Void
    let onFetchResponseBody: (String) async -> WorkspaceNetworkResponseBody?
    let onSendToCodingAgent: (String) async -> Bool

    @State private var selectedEntryId: String?
    @State private var searchQuery = ""
    @State private var isLoadingBody = false
    @State private var isSending = false
    @State private var bodyError: String?
    @State private var sendError: String?
    @State private var hoveredEntryId: String?
    @FocusState private var searchFocused: Bool

    private var filteredEntries: [WorkspaceNetworkEntry] {
        entries.filter { WorkspaceNetworkFormatting.matches($0, query: searchQuery) }
    }

    private var selectedEntry: WorkspaceNetworkEntry? {
        guard let selectedEntryId else { return nil }
        return entries.first { $0.id == selectedEntryId }
    }

    var body: some View {
        ZStack {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(0.62)
            }
            .ignoresSafeArea()
            .onTapGesture(perform: onClose)

            panel
                .frame(minWidth: 760, idealWidth: 1152, maxWidth: 1152, minHeight: 520, idealHeight: 704, maxHeight: 704)
                .padding(20)
        }
        .background(WorkspaceEscapeMonitor(onEscape: handleEscape))
        .onExitCommand(perform: handleEscape)
        .onChange(of: tabId) { _, _ in
            resetForTabChange()
        }
        .onChange(of: selectedEntryId) { _, _ in
            sendError = nil
        }
        .task(id: selectedEntryId) {
            await loadSelectedBody()
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            if selectedEntry != nil {
                detail
                footer
            } else {
                if !entries.isEmpty {
                    searchBar
                }
                listBody
            }
        }
        .background {
            LinearGradient(
                colors: [
                    Color(red: 24 / 255, green: 24 / 255, blue: 28 / 255),
                    Color(red: 12 / 255, green: 12 / 255, blue: 14 / 255),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.65), radius: 40, y: 24)
        .foregroundStyle(Color.white.opacity(0.92))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 10) {
                if selectedEntry != nil {
                    iconButton(systemImage: "arrow.left", help: "Back to request list") {
                        selectedEntryId = nil
                    }
                } else {
                    Image(systemName: "network")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255))
                        .frame(width: 32, height: 32)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(0.14))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(0.22), lineWidth: 1)
                        }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedEntry == nil ? "Network" : "Request details")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.96))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.52))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if selectedEntry == nil {
                    iconButton(
                        systemImage: "trash",
                        help: "Clear network log",
                        isEnabled: !entries.isEmpty,
                        action: onClear
                    )
                }
                iconButton(systemImage: "xmark", help: "Close network panel", action: onClose)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.025))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var subtitle: String {
        if let selectedEntry {
            return selectedEntry.url
        }
        let noun = entries.count == 1 ? "request" : "requests"
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(tabLabel) · \(filteredEntries.count) of \(entries.count) \(noun)"
        }
        return "\(tabLabel) · \(entries.count) \(noun)"
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.45))
            TextField(
                "",
                text: $searchQuery,
                prompt: Text("Filter by URL, method, status, type…")
                    .foregroundStyle(Color.white.opacity(0.34))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Color.white.opacity(0.94))
            .focused($searchFocused)
            .autocorrectionDisabled()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.28))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        searchFocused
                            ? Color(red: 96 / 255, green: 165 / 255, blue: 250 / 255).opacity(0.55)
                            : Color.white.opacity(0.1),
                        lineWidth: 1
                    )
            }
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help("Clear search filter")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.18))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var listBody: some View {
        if entries.isEmpty {
            emptyState(
                systemImage: "network",
                title: "No network activity captured for this tab yet.",
                message: "Browse the preview and requests will appear here automatically."
            )
        } else if filteredEntries.isEmpty {
            emptyState(
                systemImage: "magnifyingglass",
                title: "No requests match your filter.",
                message: "Try a different URL, method, status, or type keyword."
            )
        } else {
            VStack(spacing: 0) {
                tableHeader
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
                            requestRow(entry, isEven: index.isMultiple(of: 2))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.15))
        }
    }

    private var tableHeader: some View {
        HStack(spacing: 0) {
            headerCell("Method", width: 76, alignment: .leading)
            headerCell("Status", width: 68, alignment: .leading)
            headerCell("Type", width: 88, alignment: .leading)
            headerCell("Name", width: nil, alignment: .leading)
            headerCell("Time", width: 76, alignment: .trailing)
            headerCell("Size", width: 68, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Color(red: 16 / 255, green: 16 / 255, blue: 20 / 255).opacity(0.98))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func headerCell(_ title: String, width: CGFloat?, alignment: Alignment) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(Color.white.opacity(0.48))
            .frame(width: width, alignment: alignment)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
    }

    private func requestRow(_ entry: WorkspaceNetworkEntry, isEven: Bool) -> some View {
        Button {
            selectedEntryId = entry.id
        } label: {
            HStack(spacing: 0) {
                methodBadge(entry.method)
                    .frame(width: 76, alignment: .leading)
                statusBadge(entry.status)
                    .frame(width: 68, alignment: .leading)
                typeBadge(entry.resourceType)
                    .frame(width: 88, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(WorkspaceNetworkFormatting.displayName(entry.url))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(red: 241 / 255, green: 245 / 255, blue: 249 / 255))
                        .lineLimit(1)
                    Text(WorkspaceNetworkFormatting.pathname(entry.url))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.38))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
                Text(WorkspaceNetworkFormatting.duration(entry.durationMs))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(hoveredEntryId == entry.id ? 0.82 : 0.58))
                    .frame(width: 76, alignment: .trailing)
                Text(WorkspaceNetworkFormatting.size(entry.size))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(hoveredEntryId == entry.id ? 0.82 : 0.58))
                    .frame(width: 68, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .background(rowBackground(isEven: isEven, isHovered: hoveredEntryId == entry.id))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .help(entry.url)
        .onHover { hovering in
            hoveredEntryId = hovering ? entry.id : (hoveredEntryId == entry.id ? nil : hoveredEntryId)
        }
    }

    private func rowBackground(isEven: Bool, isHovered: Bool) -> Color {
        if isHovered { return Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(0.1) }
        if isEven { return Color.white.opacity(0.015) }
        return .clear
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if let selectedEntry {
                summary(selectedEntry)
                HStack(alignment: .top, spacing: 14) {
                    detailPanel(title: "Request") {
                        block(title: "Headers", text: WorkspaceNetworkFormatting.headers(selectedEntry.requestHeaders))
                        block(
                            title: "Body",
                            text: WorkspaceNetworkFormatting.body(selectedEntry.requestBody, mimeType: selectedEntry.mimeType)
                        )
                    }
                    detailPanel(title: "Response") {
                        block(title: "Headers", text: WorkspaceNetworkFormatting.headers(selectedEntry.responseHeaders))
                        responseBodyBlock(selectedEntry)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summary(_ entry: WorkspaceNetworkEntry) -> some View {
        HStack(spacing: 12) {
            summaryCell(label: "Method", value: entry.method, tone: .info)
            summaryCell(
                label: "Status",
                value: statusSummary(entry),
                tone: WorkspaceNetworkFormatting.statusTone(entry.status)
            )
            summaryCell(label: "Type", value: entry.resourceType ?? "other", tone: .info)
            summaryCell(label: "Duration", value: WorkspaceNetworkFormatting.duration(entry.durationMs), tone: .info)
            summaryCell(label: "Size", value: WorkspaceNetworkFormatting.size(entry.size), tone: .info)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.02))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func statusSummary(_ entry: WorkspaceNetworkEntry) -> String {
        guard let status = entry.status else { return "Pending" }
        if let statusText = entry.statusText, !statusText.isEmpty {
            return "\(status) \(statusText)"
        }
        return "\(status)"
    }

    private func summaryCell(label: String, value: String, tone: WorkspaceNetworkStatusTone) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(Color.white.opacity(0.42))
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tone.color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.22))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        }
    }

    private func detailPanel<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.2))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private func block(title: String, text: String, isError: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(Color.white.opacity(0.42))
            ScrollView {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(isError ? WorkspaceNetworkStatusTone.error.color : Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255).opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.92))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func responseBodyBlock(_ entry: WorkspaceNetworkEntry) -> some View {
        if let error = entry.error, !error.isEmpty {
            block(title: "Body", text: error, isError: true)
        } else if isLoadingBody {
            VStack(alignment: .leading, spacing: 6) {
                Text("Body")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.white.opacity(0.42))
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading response body…")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.58))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.92))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let bodyError {
            block(title: "Body", text: bodyError, isError: true)
        } else {
            let text = WorkspaceNetworkFormatting.body(entry.responseBody, mimeType: entry.mimeType)
            let suffix = entry.responseBodyTruncated ? "\n\n[Response body truncated]" : ""
            block(title: "Body", text: text + suffix)
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send this request and response to the coding agent with a fix prompt.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                if let sendError {
                    Text(sendError)
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceNetworkStatusTone.error.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await sendToAgent() }
            } label: {
                HStack(spacing: 7) {
                    if isSending || isSendingToCodingAgent {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "cpu")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text(isSending || isSendingToCodingAgent ? "Sending..." : "Send to coding agent")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(StarterTheme.violet.opacity(0.32))
                }
                .opacity(sendEnabled ? 1 : 0.5)
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(!sendEnabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.025))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var sendEnabled: Bool {
        !isSending && !isSendingToCodingAgent && !isCodingBusy && !isLoadingBody
    }

    private func emptyState(systemImage: String, title: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.45))
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.88))
                .padding(.top, 8)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.48))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 352)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(Color.black.opacity(0.15))
    }

    private func iconButton(
        systemImage: String,
        help: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: systemImage == "trash" ? 12 : 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .foregroundStyle(Color.white.opacity(isEnabled ? 0.78 : 0.35))
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(!isEnabled)
        .help(help)
    }

    private func methodBadge(_ method: String) -> some View {
        let style = WorkspaceNetworkFormatting.methodStyle(method)
        return Text(method)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(style.foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(style.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func statusBadge(_ status: Int?) -> some View {
        let tone = WorkspaceNetworkFormatting.statusTone(status)
        return Text(status.map(String.init) ?? "…")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(tone.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tone.background, in: Capsule())
    }

    private func typeBadge(_ resourceType: String?) -> some View {
        let style = WorkspaceNetworkFormatting.typeStyle(resourceType)
        return Text(WorkspaceNetworkFormatting.resourceTypeLabel(resourceType))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(style.foreground)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(style.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func handleEscape() {
        if selectedEntry != nil {
            selectedEntryId = nil
            return
        }
        onClose()
    }

    private func resetForTabChange() {
        searchQuery = ""
        selectedEntryId = nil
        bodyError = nil
        sendError = nil
        isLoadingBody = false
    }

    private func loadSelectedBody() async {
        bodyError = nil
        guard let selectedEntryId,
              let entry = entries.first(where: { $0.id == selectedEntryId })
        else {
            isLoadingBody = false
            return
        }
        if entry.responseBody != nil || (entry.error != nil && !(entry.error ?? "").isEmpty) {
            isLoadingBody = false
            return
        }
        isLoadingBody = true
        let result = await onFetchResponseBody(selectedEntryId)
        if Task.isCancelled { return }
        isLoadingBody = false
        if result == nil {
            bodyError = "Could not load response body."
        }
    }

    private func sendToAgent() async {
        guard var entry = selectedEntry else { return }
        sendError = nil
        isSending = true
        if entry.responseBody == nil && (entry.error == nil || entry.error?.isEmpty == true) {
            if let fetched = await onFetchResponseBody(entry.id) {
                entry.responseBody = fetched.body
                entry.responseBodyTruncated = fetched.truncated
            }
        }
        let prompt = WorkspaceNetworkFormatting.fixPrompt(entry: entry, projectName: projectName)
        let sent = await onSendToCodingAgent(prompt)
        isSending = false
        if sent {
            onClose()
            return
        }
        sendError = "Could not send this request to the coding agent. Try again."
    }
}

private enum WorkspaceNetworkStatusTone {
    case success, redirect, error, pending, info

    var color: Color {
        switch self {
        case .success: Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255)
        case .redirect: Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255)
        case .error: Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)
        case .pending, .info: Color.white.opacity(0.72)
        }
    }

    var background: Color {
        switch self {
        case .success: Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.18)
        case .redirect: Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(0.18)
        case .error: Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.18)
        case .pending, .info: Color.white.opacity(0.08)
        }
    }
}

private struct WorkspaceNetworkPillStyle {
    var foreground: Color
    var background: Color
}

private enum WorkspaceNetworkFormatting {
    static func duration(_ durationMs: Int?) -> String {
        guard let durationMs else { return "—" }
        if durationMs < 1000 { return "\(durationMs) ms" }
        return String(format: "%.2f s", Double(durationMs) / 1000)
    }

    static func size(_ size: Int?) -> String {
        guard let size else { return "—" }
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return String(format: "%.1f KB", Double(size) / 1024) }
        return String(format: "%.1f MB", Double(size) / (1024 * 1024))
    }

    static func resourceTypeLabel(_ resourceType: String?) -> String {
        switch resourceType {
        case "xhr": "fetch"
        case "mainFrame", "subFrame": "document"
        case .none, "": "other"
        default: resourceType ?? "other"
        }
    }

    static func pathname(_ urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        let path = url.path
        if path.isEmpty { return urlString }
        return path
    }

    static func displayName(_ urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        let path = url.path.removingPercentEncoding ?? url.path
        let segments = path.split(separator: "/").map(String.init)
        if let last = segments.last, !last.isEmpty {
            if last.count > 52 {
                return "…\(last.suffix(48))"
            }
            return last
        }
        return url.host ?? urlString
    }

    static func matches(_ entry: WorkspaceNetworkEntry, query: String) -> Bool {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty { return true }
        let haystack = [
            entry.method,
            entry.status.map(String.init),
            entry.statusText,
            entry.resourceType,
            entry.url,
            pathname(entry.url),
            entry.mimeType,
            entry.error,
        ]
        .compactMap { $0 }
        .joined(separator: " ")
        .lowercased()
        return haystack.contains(normalized)
    }

    static func statusTone(_ status: Int?) -> WorkspaceNetworkStatusTone {
        guard let status else { return .pending }
        if (200..<300).contains(status) { return .success }
        if (300..<400).contains(status) { return .redirect }
        if status >= 400 { return .error }
        return .info
    }

    static func methodStyle(_ method: String) -> WorkspaceNetworkPillStyle {
        switch method.uppercased() {
        case "GET":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255),
                background: Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(0.16)
            )
        case "POST":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255),
                background: Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.16)
            )
        case "PUT", "PATCH":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 252 / 255, green: 211 / 255, blue: 77 / 255),
                background: Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255).opacity(0.16)
            )
        case "DELETE":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255),
                background: Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.16)
            )
        default:
            WorkspaceNetworkPillStyle(
                foreground: Color.white.opacity(0.72),
                background: Color.white.opacity(0.08)
            )
        }
    }

    static func typeStyle(_ resourceType: String?) -> WorkspaceNetworkPillStyle {
        switch resourceType {
        case "script":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 253 / 255, green: 230 / 255, blue: 138 / 255),
                background: Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255).opacity(0.12)
            )
        case "stylesheet":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255),
                background: Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255).opacity(0.12)
            )
        case "image":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 249 / 255, green: 168 / 255, blue: 212 / 255),
                background: Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255).opacity(0.12)
            )
        case "font":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 94 / 255, green: 234 / 255, blue: 212 / 255),
                background: Color(red: 20 / 255, green: 184 / 255, blue: 166 / 255).opacity(0.12)
            )
        case "xhr", "fetch":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255),
                background: Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(0.12)
            )
        case "websocket", "webSocket":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 216 / 255, green: 180 / 255, blue: 254 / 255),
                background: Color(red: 168 / 255, green: 85 / 255, blue: 247 / 255).opacity(0.12)
            )
        case "document", "mainFrame", "subFrame":
            WorkspaceNetworkPillStyle(
                foreground: Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255),
                background: Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255).opacity(0.12)
            )
        default:
            WorkspaceNetworkPillStyle(
                foreground: Color.white.opacity(0.72),
                background: Color.white.opacity(0.06)
            )
        }
    }

    static func headers(_ headers: [String: String]) -> String {
        if headers.isEmpty { return "No headers" }
        return headers
            .sorted { $0.key.lowercased() < $1.key.lowercased() }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }

    static func body(_ body: String?, mimeType: String?) -> String {
        guard let body else { return "No body" }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Empty body" }
        let looksJSON = mimeType?.localizedCaseInsensitiveContains("json") == true
            || trimmed.hasPrefix("{")
            || trimmed.hasPrefix("[")
        guard looksJSON, let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]),
              let text = String(data: pretty, encoding: .utf8)
        else { return body }
        return text
    }

    static func fixPrompt(entry: WorkspaceNetworkEntry, projectName: String) -> String {
        let statusLine: String
        if let status = entry.status {
            if let statusText = entry.statusText, !statusText.isEmpty {
                statusLine = "\(status) \(statusText)"
            } else {
                statusLine = "\(status)"
            }
        } else if entry.error != nil {
            statusLine = "Failed"
        } else {
            statusLine = "Unknown"
        }

        var lines = [
            "While previewing \"\(projectName)\", this network request failed or looks incorrect:",
            "",
            "Please investigate the project codebase and fix the underlying issue (API route, fetch call, auth, env config, CORS, etc.).",
            "",
            "Method: \(entry.method)",
            "URL: \(entry.url)",
            "Status: \(statusLine)",
        ]
        if let resourceType = entry.resourceType, !resourceType.isEmpty {
            lines.append("Resource type: \(resourceType)")
        }
        if let mimeType = entry.mimeType, !mimeType.isEmpty {
            lines.append("MIME type: \(mimeType)")
        }
        if let durationMs = entry.durationMs {
            lines.append("Duration: \(durationMs) ms")
        }
        if let error = entry.error, !error.isEmpty {
            lines.append("Error: \(error)")
        }
        lines.append(contentsOf: ["", "Request headers:", "```", promptHeaders(entry.requestHeaders), "```"])
        if let requestBody = entry.requestBody?.trimmingCharacters(in: .whitespacesAndNewlines), !requestBody.isEmpty {
            lines.append(contentsOf: ["", "Request body:", "```", truncate(requestBody), "```"])
        }
        lines.append(contentsOf: ["", "Response headers:", "```", promptHeaders(entry.responseHeaders), "```"])
        if let responseBody = entry.responseBody?.trimmingCharacters(in: .whitespacesAndNewlines), !responseBody.isEmpty {
            lines.append(contentsOf: ["", "Response body:", "```", truncate(responseBody), "```"])
        } else {
            lines.append(contentsOf: ["", "Response body: not captured."])
        }
        return lines.joined(separator: "\n")
    }

    private static func promptHeaders(_ headers: [String: String]) -> String {
        if headers.isEmpty { return "None" }
        return headers
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }

    private static func truncate(_ value: String) -> String {
        if value.count <= 8_000 { return value }
        let end = value.index(value.startIndex, offsetBy: 8_000)
        return "\(value[..<end])\n\n[Truncated]"
    }
}

private struct WorkspaceEscapeMonitor: NSViewRepresentable {
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.onEscape = onEscape
        context.coordinator.start()
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onEscape = onEscape
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onEscape: () -> Void = {}
        private var monitor: Any?

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, let self else { return event }
                self.onEscape()
                return nil
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
