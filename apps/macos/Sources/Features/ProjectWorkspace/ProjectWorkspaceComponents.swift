import AppKit
import SwiftUI

enum WorkspaceFooterToolTone {
    case device, actions, notes, progress, chat, plan, git, terminal, files, capture

    var panelAccent: Color? {
        switch self {
        case .progress: Color(red: 94 / 255, green: 234 / 255, blue: 212 / 255)
        case .chat: StarterTheme.purpleSoft
        default: nil
        }
    }
}

struct WorkspaceFooterToolButton: View {
    let title: String
    let systemImage: String
    let tone: WorkspaceFooterToolTone
    var isActive = false
    var emphasized = false
    var showsChevron = false
    var chevronOpen = false
    var badge: Int?
    var badgeForeground = StarterTheme.purpleSoft
    var badgeBackground = StarterTheme.violet.opacity(0.18)
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title) }
            .buttonStyle(
                WorkspaceFooterToolButtonStyle(
                    title: title,
                    systemImage: systemImage,
                    tone: tone,
                    isActive: isActive,
                    emphasized: emphasized,
                    showsChevron: showsChevron,
                    chevronOpen: chevronOpen,
                    badge: badge,
                    badgeForeground: badgeForeground,
                    badgeBackground: badgeBackground
                )
            )
    }
}

private struct WorkspaceFooterToolButtonStyle: ButtonStyle {
    let title: String
    let systemImage: String
    let tone: WorkspaceFooterToolTone
    let isActive: Bool
    let emphasized: Bool
    let showsChevron: Bool
    let chevronOpen: Bool
    let badge: Int?
    let badgeForeground: Color
    let badgeBackground: Color

    func makeBody(configuration: Configuration) -> some View {
        WorkspaceFooterToolButtonBody(
            title: title,
            systemImage: systemImage,
            tone: tone,
            isActive: isActive,
            emphasized: emphasized,
            showsChevron: showsChevron,
            chevronOpen: chevronOpen,
            badge: badge,
            badgeForeground: badgeForeground,
            badgeBackground: badgeBackground,
            isPressed: configuration.isPressed
        )
    }
}

private struct WorkspaceFooterToolButtonBody: View {
    let title: String
    let systemImage: String
    let tone: WorkspaceFooterToolTone
    let isActive: Bool
    let emphasized: Bool
    let showsChevron: Bool
    let chevronOpen: Bool
    let badge: Int?
    let badgeForeground: Color
    let badgeBackground: Color
    let isPressed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let panelAccent = tone.panelAccent
        let cornerRadius: CGFloat = 9
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        HStack(spacing: 7) {
            if tone == .progress, let panelAccent {
                WorkspaceChromeSymbol(systemImage: systemImage, size: 12, weight: .semibold)
                    .foregroundStyle(panelAccent)
                    .frame(width: 21, height: 21)
                    .background(panelAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            } else {
                WorkspaceChromeSymbol(systemImage: systemImage, size: 13)
                    .foregroundStyle(panelAccent ?? (isActive || emphasized ? StarterTheme.purpleSoft : Color.white.opacity(0.65)))
            }
            Text(title)
                .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 120)
            if let badge, badge > 0 {
                Text(badge > 999 ? "999+" : "\(badge)")
                    .font(.system(size: 9, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(panelAccent ?? badgeForeground)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 17, minHeight: 17)
                    .background(Capsule().fill(panelAccent?.opacity(0.16) ?? badgeBackground))
            }
            if showsChevron {
                WorkspaceChromeSymbol(systemImage: "chevron.down", size: 8)
                    .foregroundStyle(StarterTheme.mutedText)
                    .rotationEffect(.degrees(chevronOpen ? 180 : 0))
            }
        }
        .foregroundStyle(isActive ? StarterTheme.foreground : Color.white.opacity(isHovering || panelAccent != nil ? 0.9 : 0.65))
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background {
            if let panelAccent {
                shape.fill(panelAccent.opacity(isActive ? 0.19 : isHovering ? 0.14 : 0.07))
            } else {
                shape.fill(isActive ? StarterTheme.violet.opacity(0.18) : Color.white.opacity(isHovering ? 0.06 : 0.025))
            }
        }
        .overlay {
            if let panelAccent {
                shape.strokeBorder(panelAccent.opacity(isActive ? 0.62 : isHovering ? 0.42 : 0.24), lineWidth: 1)
            } else {
                shape.strokeBorder(isActive ? StarterTheme.purpleSoft.opacity(0.28) : Color.white.opacity(isHovering ? 0.1 : 0.04), lineWidth: 1)
            }
        }
        .opacity(isPressed ? 0.65 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isActive)
        .onHover { isHovering = $0 }
        .workspaceButtonFeedback(cornerRadius: cornerRadius)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct WorkspaceChromeButtonStyle: ButtonStyle {
    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        WorkspaceChromeButtonBody(label: configuration.label, isActive: isActive, isPressed: configuration.isPressed)
    }
}

private struct WorkspaceChromeButtonBody: View {
    let label: ButtonStyleConfiguration.Label
    let isActive: Bool
    let isPressed: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        label
            .foregroundStyle(isActive ? StarterTheme.purpleSoft : StarterTheme.foreground.opacity(0.7))
            .frame(width: WindowChromeMetrics.browserToolbarButtonSize, height: WindowChromeMetrics.browserToolbarButtonSize)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? StarterTheme.violet.opacity(0.18) : .clear)
            }
            .opacity(!isEnabled ? 0.3 : (isPressed ? 0.6 : 1))
            .workspaceButtonFeedback(isPressed: isPressed, cornerRadius: 8)
    }
}

private struct WorkspaceToolbarDivider: View {
    var body: some View {
        Rectangle().fill(StarterTheme.cardBorder).frame(width: 1, height: 20).padding(.horizontal, 4)
            .accessibilityHidden(true)
    }
}

struct WorkspaceChromeSymbol: View {
    let systemImage: String
    var size: CGFloat = 16
    var weight: Font.Weight = .medium

    var body: some View {
        Image(systemName: systemImage)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size, weight: weight))
            .accessibilityHidden(true)
    }
}

private enum WorkspaceBrowserChromeMetrics {
    static let chrome = StarterTheme.background
    static let preview = Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)
    static let hairline = Color.white.opacity(0.08)
}

struct ProjectWorkspaceBrowserChrome: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    @Binding var isSidebarExpanded: Bool
    @FocusState private var urlFieldFocused: Bool
    @State private var urlDraft = ""
    @State private var addressHighlightIndex = -1

    var body: some View {
        chromeRow
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .bottom) {
                WorkspaceBrowserChromeMetrics.hairline.frame(height: 1)
            }
            .background(WorkspaceBrowserChromeMetrics.chrome)
            .onChange(of: viewModel.previewViewportRevision) { _, _ in
                closeAddressField()
            }
    }

    private var chromeRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                chromeIconButton(
                    systemImage: "sidebar.left",
                    isActive: isSidebarExpanded,
                    title: isSidebarExpanded ? "Collapse tabs sidebar" : "Expand tabs sidebar"
                ) { isSidebarExpanded.toggle() }
                WorkspaceToolbarDivider()
                chromeNavButton(systemImage: "arrow.left", title: "Back", disabled: viewModel.activeTab?.canGoBack != true) { viewModel.goBack() }
                chromeNavButton(systemImage: "arrow.right", title: "Forward", disabled: viewModel.activeTab?.canGoForward != true) { viewModel.goForward() }
                chromeNavButton(systemImage: "arrow.clockwise", title: "Reload preview", disabled: viewModel.activeTab?.url == nil) { viewModel.reloadActiveTab() }
            }
            urlField.frame(maxWidth: .infinity)
            HStack(spacing: 4) {
                chromeIconButton(
                    systemImage: viewModel.activeTab?.isBookmarked == true ? "star.fill" : "star",
                    isActive: viewModel.activeTab?.isBookmarked == true,
                    isEnabled: viewModel.activeTab?.isPrimary != true && viewModel.activeTab?.url != nil,
                    title: viewModel.activeTab?.isBookmarked == true ? "Remove bookmark" : "Bookmark tab"
                ) { viewModel.toggleBookmark() }
                chromeIconButton(
                    systemImage: "brain",
                    isActive: viewModel.isProjectMemoryOpen,
                    title: "Project memory"
                ) { viewModel.isProjectMemoryOpen.toggle() }
                chromeNavButton(systemImage: "arrow.up.right.square", title: "Open in browser", disabled: viewModel.activeTab?.url == nil) { viewModel.openActiveTabExternally() }
                WorkspaceToolbarDivider()
                chromeIconButton(systemImage: "network", isActive: viewModel.isNetworkPresented, title: "Network requests", badge: viewModel.networkEntries.count) {
                    viewModel.presentNetwork()
                }
            }
        }
        .padding(.leading, WindowChromeMetrics.projectWorkspaceChromeLeadingInset)
        .padding(.trailing, 14)
        .padding(.top, WindowChromeMetrics.browserToolbarTopPadding)
        .padding(.bottom, 9)
        .background(StarterTheme.cardBackground)
    }

    private var addressSuggestions: [PreviewAddressSuggestion] {
        _ = viewModel.addressHistoryRevision
        guard urlFieldFocused else { return [] }
        return PreviewAddressSuggestions.make(
            query: urlDraft,
            history: PreviewAddressHistoryStore.entries()
        )
    }

    private var urlField: some View {
        let pageURL = viewModel.currentPreviewPageURL() ?? viewModel.activeTab?.url ?? ""
        let secure = PreviewAddress.isSecure(urlFieldFocused ? urlDraft : pageURL)
        return HStack(spacing: 0) {
            Group {
                if viewModel.activeTab?.isLoading == true {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    WorkspaceChromeSymbol(systemImage: secure ? "lock" : "globe", size: 12)
                }
            }
            .foregroundStyle(viewModel.activeTab?.isLoading == true ? StarterTheme.purpleSoft : Color.white.opacity(0.42))
            .padding(.leading, 10)

            TextField(
                ProjectWorkspaceViewModel.defaultPreviewURL,
                text: Binding(
                    get: { urlFieldFocused ? urlDraft : PreviewAddress.display(pageURL) },
                    set: { next in
                        urlDraft = next
                        addressHighlightIndex = next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? -1 : 0
                    }
                )
            )
                .textFieldStyle(.plain)
                .accessibilityLabel("Preview address")
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(.leading, 8)
                .padding(.trailing, 12)
                .focused($urlFieldFocused)
                .onSubmit {
                    let items = addressSuggestions
                    if items.indices.contains(addressHighlightIndex) {
                        acceptAddressSuggestion(items[addressHighlightIndex])
                    } else if PreviewAddress.normalize(urlDraft) != nil {
                        viewModel.submitAddress(urlDraft)
                        closeAddressField()
                    }
                }
                .onChange(of: urlFieldFocused) { _, focused in
                    if focused {
                        urlDraft = pageURL
                        addressHighlightIndex = -1
                    }
                }
                .onChange(of: viewModel.activeTabId) { _, _ in
                    closeAddressField()
                }
        }
        .frame(height: 34)
        .frame(minWidth: 128)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(StarterTheme.background)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            urlFieldFocused
                                ? StarterTheme.purpleSoft.opacity(0.55)
                                : Color.white.opacity(0.12),
                            lineWidth: 1
                        )
                }
        }
        .background {
            WorkspaceAddressSuggestionWindow(
                isActive: urlFieldFocused,
                suggestions: addressSuggestions,
                highlightedIndex: addressHighlightIndex,
                onHighlight: { addressHighlightIndex = $0 },
                onSelect: acceptAddressSuggestion,
                onRemove: { viewModel.forgetVisitedAddress($0.url) },
                onMove: moveAddressHighlight,
                onEscape: closeAddressField
            )
        }
    }

    private func acceptAddressSuggestion(_ suggestion: PreviewAddressSuggestion) {
        urlDraft = suggestion.url
        viewModel.submitAddress(suggestion.url)
        closeAddressField()
    }

    private func closeAddressField() {
        urlFieldFocused = false
        addressHighlightIndex = -1
    }

    private func moveAddressHighlight(_ delta: Int) {
        let count = addressSuggestions.count
        guard count > 0 else { return }
        if addressHighlightIndex < 0 {
            addressHighlightIndex = delta > 0 ? 0 : count - 1
        } else {
            addressHighlightIndex = (addressHighlightIndex + delta + count) % count
        }
    }

    private func chromeNavButton(systemImage: String, title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            WorkspaceChromeSymbol(systemImage: systemImage, size: 13)
        }
        .buttonStyle(WorkspaceChromeButtonStyle())
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
    }

    private func chromeIconButton(
        systemImage: String,
        isActive: Bool,
        isEnabled: Bool = true,
        title: String,
        badge: Int = 0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            WorkspaceChromeSymbol(systemImage: systemImage, size: 13)
        }
        .buttonStyle(WorkspaceChromeButtonStyle(isActive: isActive))
        .overlay(alignment: .topTrailing) {
            if badge > 0 {
                Circle().fill(StarterTheme.purpleSoft).frame(width: 5, height: 5).padding(3)
                    .allowsHitTesting(false)
            }
        }
        .disabled(!isEnabled)
        .help(badge > 0 ? "\(title) (\(badge))" : title)
        .accessibilityLabel(title)
        .accessibilityValue(badge > 0 ? "\(badge)" : "")
    }

}

struct ProjectWorkspaceTabSidebar: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    let isExpanded: Bool
    @State private var draggingTabId: String?
    @State private var dropHint: WorkspaceTabDropHint?
    @State private var tabFrames: [String: CGRect] = [:]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if isExpanded {
                HStack(spacing: 10) {
                    if let project = viewModel.project {
                        ProjectEmblem(project: project, size: 34)
                    } else {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(StarterTheme.purpleSoft)
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: 10).fill(StarterTheme.violet.opacity(0.12)))
                    }
                    Text(viewModel.displayProjectName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(StarterTheme.foreground)
                        .lineLimit(1)
                        .help(viewModel.displayProjectName)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 18)
                .padding(.bottom, 20)
            }

            HStack {
                if isExpanded {
                    Text("Tabs")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(StarterTheme.mutedText)
                    Text("\(viewModel.previewTabs.count)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(StarterTheme.purpleSoft)
                    Spacer()
                }
                Button { viewModel.addTab() } label: {
                    WorkspaceChromeSymbol(systemImage: "plus", size: 13)
                }
                .buttonStyle(WorkspaceChromeButtonStyle())
                .help("New tab")
                .accessibilityLabel("New tab")
            }
            .padding(.horizontal, isExpanded ? 16 : 10)
            .padding(.top, isExpanded ? 0 : 12)
            .padding(.bottom, 8)

            ScrollViewReader { scroll in
                ScrollView(.vertical) {
                    VStack(spacing: 5) {
                        ForEach(viewModel.previewTabs) { tab in
                            WorkspaceBrowserTab(
                                tab: tab,
                                isExpanded: isExpanded,
                                isActive: tab.id == viewModel.activeTabId,
                                canClose: !tab.isBookmarked,
                                canDrag: viewModel.previewTabs.count > 1,
                                isDragging: draggingTabId == tab.id,
                                dropEdge: dropEdge(for: tab.id),
                                onSelect: { viewModel.selectTab(tab.id) },
                                onClose: { viewModel.closeTab(tab.id) },
                                onDragChanged: { point in
                                    if draggingTabId != tab.id { startTabDrag(tab.id) }
                                    updateTabDrag(at: point)
                                },
                                onDragEnded: { endTabDrag() }
                            )
                            .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .onPreferenceChange(WorkspaceTabFrameKey.self) { tabFrames = $0 }
                }
                .scrollIndicators(.hidden)
                .onChange(of: viewModel.activeTabId) { _, id in
                    guard draggingTabId == nil else { return }
                    scroll.scrollTo(id)
                }
                .onAppear { scroll.scrollTo(viewModel.activeTabId) }
            }

            Button { viewModel.isSettingsPresented = true } label: {
                HStack(spacing: 10) {
                    WorkspaceChromeSymbol(systemImage: "gearshape", size: 15)
                        .frame(width: 24)
                    if isExpanded {
                        Text("Workspace settings").font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 0)
                    }
                }
                .foregroundStyle(viewModel.isSettingsPresented ? StarterTheme.purpleSoft : Color.white.opacity(0.6))
                .padding(.horizontal, isExpanded ? 10 : 8)
                .frame(height: 40)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.035)))
                .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help("Workspace settings")
            .accessibilityLabel("Workspace settings")
            .padding(8)
            .padding(.top, 8)
            .overlay(alignment: .top) { Rectangle().fill(StarterTheme.cardBorder).frame(height: 1) }
        }
        .frame(maxHeight: .infinity)
        .background(StarterTheme.cardBackground)
        .overlay(alignment: .trailing) { Rectangle().fill(StarterTheme.cardBorder).frame(width: 1) }
        .onChange(of: isExpanded) { _, _ in cancelTabDrag() }
        .onDisappear { cancelTabDrag() }
    }

    private func cancelTabDrag() {
        if draggingTabId != nil { NSCursor.arrow.set() }
        draggingTabId = nil
        dropHint = nil
    }

    private func dropEdge(for tabId: String) -> WorkspaceTabDropEdge {
        guard draggingTabId != nil,
              dropHint?.tabId == tabId,
              draggingTabId != tabId
        else { return .none }
        return dropHint?.placeAfter == true ? .after : .before
    }

    private func startTabDrag(_ tabId: String) {
        draggingTabId = tabId
        viewModel.selectTab(tabId)
        NSCursor.closedHand.set()
    }

    private func updateTabDrag(at location: CGPoint) {
        guard draggingTabId != nil else { return }
        NSCursor.closedHand.set()
        guard let target = tabFrames.min(by: { lhs, rhs in
            abs(lhs.value.midY - location.y) < abs(rhs.value.midY - location.y)
        }), target.key != draggingTabId else {
            dropHint = nil
            return
        }
        let placeAfter = location.y > target.value.midY
        dropHint = WorkspaceTabDropHint(tabId: target.key, placeAfter: placeAfter)
    }

    private func endTabDrag() {
        if let fromId = draggingTabId, let hint = dropHint {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                viewModel.reorderTabs(fromId: fromId, toId: hint.tabId, placeAfter: hint.placeAfter)
            }
        }
        draggingTabId = nil
        dropHint = nil
        NSCursor.arrow.set()
    }

}

private enum WorkspaceTabDropEdge {
    case none, before, after
}

private struct WorkspaceTabDropHint: Equatable {
    var tabId: String
    var placeAfter: Bool
}

private struct WorkspaceTabFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct WorkspaceTabReorderDragGesture: ViewModifier {
    let enabled: Bool
    let onChanged: (CGPoint) -> Void
    let onEnded: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .onChanged { onChanged($0.location) }
                    .onEnded { _ in onEnded() }
            )
        } else {
            content
        }
    }
}

private struct WorkspaceBrowserTab: View {
    let tab: WorkspacePreviewTab
    let isExpanded: Bool
    let isActive: Bool
    let canClose: Bool
    let canDrag: Bool
    let isDragging: Bool
    let dropEdge: WorkspaceTabDropEdge
    let onSelect: () -> Void
    let onClose: () -> Void
    let onDragChanged: (CGPoint) -> Void
    let onDragEnded: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    tabIcon
                        .frame(width: 24, height: 24)
                    if isExpanded {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tab.displayLabel)
                                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(labelColor)
                                .lineLimit(1)
                            Text(tabSubtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(StarterTheme.mutedText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        if tab.isBookmarked {
                            WorkspaceChromeSymbol(systemImage: "star.fill", size: 9)
                                .foregroundStyle(StarterTheme.purpleSoft)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isExpanded ? .leading : .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButtonStyle())
            .accessibilityLabel(tab.displayLabel)
            .accessibilityAddTraits(isActive ? .isSelected : [])

            if isExpanded && canClose {
                Button(action: onClose) {
                    WorkspaceChromeSymbol(systemImage: "xmark", size: 9)
                        .foregroundStyle(Color.white.opacity(isHovering ? 0.8 : 0.35))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help("Close tab")
                .accessibilityLabel("Close \(tab.displayLabel)")
            }
        }
        .padding(.leading, isExpanded ? 10 : 0)
        .padding(.trailing, isExpanded ? 6 : 0)
        .frame(height: isExpanded ? 54 : 40)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(fillColor))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(borderColor, lineWidth: 1))
        .overlay(alignment: .leading) {
            if isActive {
                Capsule().fill(StarterTheme.purpleSoft).frame(width: 2, height: 16)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: dropEdge == .after ? .bottom : .top) {
            if dropEdge != .none {
                Capsule().fill(StarterTheme.purpleSoft).frame(height: 2).padding(.horizontal, 6)
                    .allowsHitTesting(false)
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: WorkspaceTabFrameKey.self, value: [tab.id: proxy.frame(in: .global)])
            }
        }
        .opacity(isDragging ? 0.45 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .modifier(WorkspaceTabReorderDragGesture(enabled: canDrag, onChanged: onDragChanged, onEnded: onDragEnded))
        .contextMenu {
            if canClose { Button("Close tab", action: onClose) }
        }
        .help(tab.displayLabel + (tab.url.map { "\n" + $0 } ?? ""))
        .onHover { isHovering = $0 }
    }

    @ViewBuilder private var tabIcon: some View {
        if let image = tabFavicon {
            Image(nsImage: image).resizable().scaledToFit().frame(width: 18, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            Text(String(tab.displayLabel.prefix(1)).uppercased())
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(isActive ? StarterTheme.purpleSoft : Color.white.opacity(0.65))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7).fill(isActive ? StarterTheme.violet.opacity(0.18) : Color.white.opacity(0.04)))
        }
    }

    private var tabSubtitle: String {
        if tab.isPrimary { return "Project preview" }
        if let url = tab.url, let host = URL(string: url)?.host { return host }
        return "New tab"
    }

    private var tabFavicon: NSImage? {
        guard let data = tab.faviconData, let image = NSImage(data: data) else { return nil }
        image.isTemplate = false
        return image
    }

    private var fillColor: Color {
        if isActive { return StarterTheme.violet.opacity(0.16) }
        if isHovering { return Color.white.opacity(0.08) }
        return Color.white.opacity(0.04)
    }

    private var borderColor: Color {
        isActive ? StarterTheme.purpleSoft.opacity(0.28) : Color.white.opacity(isHovering ? 0.12 : 0.04)
    }

    private var labelColor: Color {
        if isActive { return Color(red: 245 / 255, green: 245 / 255, blue: 245 / 255) }
        if tab.isPrimary { return Color.white.opacity(isHovering ? 0.88 : 0.72) }
        return Color.white.opacity(isHovering ? 0.88 : 0.58)
    }
}

struct ProjectWorkspacePreviewArea: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOriginHeight: CGFloat?

    private var previewMaxWidth: CGFloat? {
        viewModel.activePreviewMaxWidth
    }

    private var activeTab: WorkspacePreviewTab? {
        viewModel.activeTab
    }

    private var isConstrained: Bool {
        previewMaxWidth != nil
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                WorkspaceBrowserChromeMetrics.preview

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    previewViewport(
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height
                    )
                    Spacer(minLength: 0)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: previewMaxWidth)
    }

    @ViewBuilder
    private func previewViewport(availableWidth: CGFloat, availableHeight: CGFloat) -> some View {
        let content = previewContent

        if let viewport = viewModel.previewTesting?.viewports[viewModel.activeTabId] {
            let scale = min(1, availableWidth / viewport.width, availableHeight / viewport.height)
            content.frame(width: viewport.width * scale, height: viewport.height * scale)
        } else if let maxWidth = previewMaxWidth {
            let width = min(maxWidth, availableWidth)
            let previewHeight = viewModel.resolvedConstrainedPreviewHeight(availableHeight: availableHeight)
            VStack(spacing: 0) {
                content
                    .frame(width: width, height: previewHeight)
                WorkspacePreviewHeightDragBar(
                    height: previewHeight,
                    availableHeight: availableHeight,
                    dragOriginHeight: $dragOriginHeight,
                    onHeightChange: { next in
                        viewModel.setConstrainedPreviewHeight(next, availableHeight: availableHeight)
                        viewModel.notifyActivePreviewViewportResize()
                    },
                    onDragEnd: {}
                )
                .frame(width: width)
            }
            .shadow(color: Color.white.opacity(0.08), radius: 0, x: 0, y: 0)
            .overlay {
                RoundedRectangle(cornerRadius: 0, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var previewContent: some View {
        ZStack {
            if activeTab?.url == nil {
                ProjectWorkspaceWelcomePreview(
                    projectName: viewModel.displayProjectName,
                    imagePath: viewModel.previewWelcomeImagePath
                )
            } else {
                if activeTab?.hasLoadedOnce == true, isConstrained {
                    constrainedPreviewBackground
                } else {
                    Color.white
                }
                WorkspacePreviewWebStack(
                    tabs: viewModel.previewTabs,
                    activeTabId: viewModel.activeTabId,
                    previewMaxWidth: previewMaxWidth,
                    testingViewport: viewModel.previewTesting?.viewports[viewModel.activeTabId],
                    webHost: viewModel.webHost
                )
                .anchorPreference(key: WorkspaceVisualHandoffAnchors.self, value: .bounds) { .init(preview: $0) }
                if let computerUse = viewModel.previewComputerUse {
                    WorkspaceComputerUseOverlay(state: computerUse)
                }
            }
        }
    }

    private var constrainedPreviewBackground: some View {
        ZStack {
            Color.white
            RadialGradient(
                colors: [
                    Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.08),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.5, y: 0),
                startRadius: 0,
                endRadius: 420
            )
        }
    }
}

private struct WorkspacePreviewHeightDragBar: View {
    let height: CGFloat
    let availableHeight: CGFloat
    @Binding var dragOriginHeight: CGFloat?
    let onHeightChange: (CGFloat) -> Void
    let onDragEnd: () -> Void

    @State private var isHovering = false

    private var maxHeight: CGFloat {
        max(
            availableHeight - ProjectWorkspaceViewModel.constrainedPreviewHeightHandle,
            ProjectWorkspaceViewModel.constrainedPreviewMinHeight
        )
    }

    var body: some View {
        ZStack {
            Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)
            Capsule()
                .fill(Color.white.opacity(isHovering ? 0.42 : 0.28))
                .frame(width: 40, height: 4)
        }
        .frame(height: ProjectWorkspaceViewModel.constrainedPreviewHeightHandle)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragOriginHeight == nil {
                        dragOriginHeight = height
                    }
                    guard let origin = dragOriginHeight else { return }
                    let next = min(
                        max(
                            origin + value.translation.height,
                            ProjectWorkspaceViewModel.constrainedPreviewMinHeight
                        ),
                        maxHeight
                    )
                    onHeightChange(next)
                }
                .onEnded { _ in
                    dragOriginHeight = nil
                    onDragEnd()
                }
        )
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.resizeUpDown.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }
}

private struct WorkspacePreviewWebStack: View {
    let tabs: [WorkspacePreviewTab]
    let activeTabId: String
    let previewMaxWidth: CGFloat?
    let testingViewport: CGSize?
    let webHost: WorkspacePreviewWebHost

    var body: some View {
        if let tab = tabs.first(where: { $0.id == activeTabId && $0.url != nil }) {
            WorkspaceWebView(webView: webHost.webView(for: tab.id), testingViewport: testingViewport)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: previewMaxWidth) { _, _ in
                    webHost.notifyViewportResize(tabId: tab.id)
                }
        }
    }
}

private enum WorkspaceFooterMetrics {
    static let verticalPadding: CGFloat = 1.5
    /// Matches the “Hi” ring control and centers the in-call controls inside this slot.
    static let voiceSlotHeight: CGFloat = 52
    static let barHeight: CGFloat = 55
}

struct ProjectWorkspaceBottomBar: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    let onEndSession: () -> Void

    @State private var deviceMenuOpen = false
    @State private var actionsMenuOpen = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    WorkspaceDeviceSizeDropdown(viewModel: viewModel, isOpen: $deviceMenuOpen)

                    WorkspaceProjectActionsDropdown(viewModel: viewModel, isOpen: $actionsMenuOpen)

                    WorkspaceToolbarDivider()

                    WorkspaceFooterToolButton(
                        title: "Notes",
                        systemImage: "pencil.and.list.clipboard",
                        tone: .notes,
                        isActive: viewModel.isNotesMenuOpen,
                        badge: viewModel.projectNotes.isEmpty ? nil : viewModel.projectNotes.count,
                        badgeForeground: StarterTheme.purpleSoft,
                        badgeBackground: StarterTheme.violet.opacity(0.18)
                    ) {
                        viewModel.isNotesMenuOpen = true
                    }

                    WorkspaceFooterToolButton(
                        title: "Plan",
                        systemImage: "point.3.connected.trianglepath.dotted",
                        tone: .plan,
                        isActive: viewModel.isPlanOpen
                    ) {
                        viewModel.isPlanOpen.toggle()
                    }

                    WorkspaceToolbarDivider()

                    WorkspaceFooterToolButton(
                        title: viewModel.gitBranch,
                        systemImage: "arrow.triangle.branch",
                        tone: .git,
                        isActive: viewModel.isGitOpen,
                        emphasized: viewModel.gitChangeCount > 0 && !viewModel.isGitOpen,
                        badge: viewModel.gitChangeCount > 0 ? viewModel.gitChangeCount : nil
                    ) {
                        viewModel.isGitOpen.toggle()
                    }

                    WorkspaceFooterToolButton(
                        title: "Terminal",
                        systemImage: "terminal",
                        tone: .terminal,
                        isActive: viewModel.isTerminalOpen
                    ) {
                        viewModel.isTerminalOpen.toggle()
                    }

                    WorkspaceFooterToolButton(
                        title: "Files",
                        systemImage: "folder",
                        tone: .files,
                        isActive: viewModel.isFilesOpen
                    ) {
                        viewModel.isFilesOpen.toggle()
                    }

                    WorkspaceToolbarDivider()

                    WorkspaceFooterToolButton(
                        title: viewModel.isCapturingPreview ? "Capturing" : "Capture",
                        systemImage: "crop",
                        tone: .capture,
                        isActive: viewModel.isCaptureMode || viewModel.isCapturingPreview
                    ) {
                        viewModel.toggleCaptureMode()
                    }
                }
                .padding(.bottom, 1)
            }
            .scrollIndicators(.hidden)

            WorkspaceToolbarDivider()
            footerActions
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, WorkspaceFooterMetrics.verticalPadding)
        .frame(height: WorkspaceFooterMetrics.barHeight)
        .background(StarterTheme.cardBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .onChange(of: viewModel.voiceAgentStarted) { _, started in
            Task { await viewModel.syncVoiceProjectActions() }
        }
    }

    @ViewBuilder
    private var footerActions: some View {
        HStack(alignment: .center, spacing: 8) {
            WorkspaceFooterToolButton(
                title: "Progress",
                systemImage: "chart.bar.xaxis",
                tone: .progress,
                isActive: viewModel.isProgressPanelVisible,
                badge: viewModel.codingTaskCount > 1 ? viewModel.codingTaskCount : nil
            ) {
                viewModel.isProgressPanelVisible.toggle()
            }

            WorkspaceFooterToolButton(
                title: "Chat",
                systemImage: "bubble.left.fill",
                tone: .chat,
                isActive: viewModel.isCodingChatVisible
            ) {
                viewModel.isCodingChatVisible.toggle()
            }

            voiceControlsSlot

            Button(action: onEndSession) {
                HStack(spacing: 6) {
                    if viewModel.isEndingSession {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.white.opacity(0.72))
                    } else {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                    }
                    Text(viewModel.isEndingSession ? "Ending..." : "End session")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.65))
                .padding(.horizontal, 11)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.035)))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(StarterTheme.cardBorder, lineWidth: 1))
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(viewModel.isEndingSession)
            .help(viewModel.isEndingSession ? "Closing project actions" : "End session and return to projects")
        }
        .animation(nil, value: viewModel.voiceAgentStarted)
    }

    @ViewBuilder
    private var voiceControlsSlot: some View {
        HStack(alignment: .center, spacing: 8) {
            if !viewModel.voiceAgentStarted {
                WorkspaceVoiceCircleButton(systemImage: nil, showsSpark: true) {
                    viewModel.startVoiceAgent()
                }
                .disabled(viewModel.isVoiceConnecting)
            } else {
                if viewModel.isVoiceReconnecting {
                    Text("Reconnecting…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                voiceCluster
                WorkspaceVoiceCircleButton(systemImage: "phone.down", showsSpark: false) {
                    viewModel.stopVoiceAgent()
                }
            }
        }
        .frame(height: WorkspaceFooterMetrics.voiceSlotHeight, alignment: .center)
    }

    private var voiceCluster: some View {
        HStack(spacing: 1.6) {
            voiceClusterButton(systemImage: viewModel.isMuted ? "mic.slash" : "mic", showsWaves: !viewModel.isVoiceConnecting && viewModel.isUserSpeaking && !viewModel.isMuted) {
                viewModel.isMuted.toggle()
                viewModel.voiceAgent.setMicMuted(viewModel.isMuted)
                if viewModel.isMuted {
                    viewModel.isUserSpeaking = false
                }
            }
            .help(viewModel.isMuted ? "Unmute microphone" : "Mute microphone")

            Capsule()
                .fill(Color.white.opacity(0.16))
                .frame(width: 1, height: 18.4)

            WorkspaceAgentOrb(viewModel: viewModel)
                .frame(width: 30.4, height: 30.4)
                .padding(.horizontal, 2.4)

            Capsule()
                .fill(Color.white.opacity(0.16))
                .frame(width: 1, height: 18.4)

            voiceClusterButton(systemImage: viewModel.isAgentMuted ? "speaker.slash" : "speaker.wave.2", showsWaves: false) {
                viewModel.isAgentMuted.toggle()
                viewModel.voiceAgent.setAgentMuted(viewModel.isAgentMuted)
                if viewModel.isAgentMuted { viewModel.updateAgentAudioLevel(0) }
            }
            .help(viewModel.isAgentMuted ? "Unmute agent" : "Mute agent")
        }
        .padding(.horizontal, 4.8)
        .frame(height: 38)
        .background {
            Capsule()
                .fill(StarterTheme.violet.opacity(0.12))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))

        }
    }

    private func voiceClusterButton(systemImage: String, showsWaves: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if showsWaves {
                    WorkspaceMicWaves()
                }
                WorkspaceChromeSymbol(systemImage: systemImage, size: 18, weight: .regular)
            }
            .frame(width: 34, height: 34)
        }
        .buttonStyle(WorkspaceButtonStyle(cornerRadius: 17))
        .foregroundStyle(.white)
    }
}

private struct WorkspaceVoiceCircleButton: View {
    var systemImage: String?
    var showsSpark: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            if showsSpark {
                WorkspaceVoiceHiRing(isHovering: isHovering)
                    .frame(width: 52, height: 52)
            } else {
                hangupLabel
            }
        }
        .buttonStyle(WorkspaceButtonStyle(cornerRadius: showsSpark ? 26 : 9))
        .onHover { isHovering = $0 }
        .help(showsSpark ? "Start voice agent" : "End voice call")
        .accessibilityLabel(showsSpark ? "Start voice agent" : "End voice call")
    }

    private var hangupLabel: some View {
        WorkspaceChromeSymbol(systemImage: systemImage ?? "phone.down", size: 13)
            .foregroundStyle(StarterTheme.purpleSoft)
            .frame(width: 38, height: 38)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(StarterTheme.violet.opacity(isHovering ? 0.24 : 0.15))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(StarterTheme.purpleSoft.opacity(0.25), lineWidth: 1))
            }
    }
}

/// Start-voice control. A glowing blue ring with "Hi" in the center. The light breathes in and out.
private struct WorkspaceVoiceHiRing: View {
    var isHovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    /// One inhale and exhale. Slow on purpose so it never reads as a spinner.
    private static let loopDuration = 3.6

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let cycle = reduceMotion ? 0.35 : timeline.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: Self.loopDuration) / Self.loopDuration
            Canvas { context, size in
                Self.draw(in: &context, size: size, cycle: cycle, hovering: isHovering)
            }
        }
        .overlay {
            if isEnabled {
                Text("Hi")
                    .font(.system(size: 13, weight: .light))
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(isHovering ? 0.94 : 0.8))
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            }
        }
        .scaleEffect(isHovering ? 1.04 : 1)
        .animation(.easeOut(duration: 0.16), value: isHovering)
    }

    private static func draw(in context: inout GraphicsContext, size: CGSize, cycle: Double, hovering: Bool) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let breath = 0.5 - 0.5 * cos(cycle * 2 * .pi)
        let radius = min(size.width, size.height) * (0.285 + 0.018 * breath)
        let strength = (hovering ? 1.1 : 1) * (0.78 + 0.22 * breath)
        let circle = Path(ellipseIn: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ))

        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 3.2 + 2.4 * breath))
            layer.stroke(
                circle,
                with: .color(Color(red: 0.22, green: 0.62, blue: 1).opacity(0.22 + 0.28 * breath)),
                lineWidth: 7
            )
        }

        let shading = GraphicsContext.Shading.conicGradient(
            Gradient(stops: ringStops(breath: breath, strength: strength)),
            center: center,
            angle: .radians(-0.4)
        )
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 1.1 + 0.7 * breath))
            layer.stroke(circle, with: shading, style: StrokeStyle(lineWidth: 2.6 + 0.8 * breath, lineCap: .round))
        }
        context.stroke(circle, with: shading, style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
    }

    /// Full ring, brighter on the left like the still. Nothing travels, so it doesn't look like a loader.
    private static func ringStops(breath: Double, strength: Double) -> [Gradient.Stop] {
        func color(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double) -> Color {
            Color(red: red, green: green, blue: blue).opacity(min(1, alpha * strength))
        }
        let hot = 0.55 + 0.45 * breath
        return [
            .init(color: color(0.06, 0.28, 0.95, 0.62), location: 0.00),
            .init(color: color(0.10, 0.40, 1.00, 0.75), location: 0.18),
            .init(color: color(0.28, 0.70, 1.00, 0.85 + 0.1 * breath), location: 0.36),
            .init(color: color(0.62, 0.90, 1.00, hot), location: 0.48),
            .init(color: color(0.90, 0.98, 1.00, hot), location: 0.54),
            .init(color: color(0.22, 0.64, 1.00, 0.82), location: 0.68),
            .init(color: color(0.08, 0.34, 0.98, 0.7), location: 0.84),
            .init(color: color(0.06, 0.28, 0.95, 0.62), location: 1.00),
        ]
    }
}
