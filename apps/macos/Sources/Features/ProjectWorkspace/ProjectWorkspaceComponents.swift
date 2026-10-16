import AppKit
import SwiftUI

enum WorkspaceFooterToolTone {
    case device, actions, notes, progress, chat, plan, git, terminal, files, capture

    var accent: Color {
        switch self {
        case .device: Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
        case .actions: Color(red: 250 / 255, green: 204 / 255, blue: 21 / 255)
        case .notes: Color(red: 244 / 255, green: 114 / 255, blue: 182 / 255)
        case .progress: StarterTheme.purpleSoft
        case .chat: Color(red: 129 / 255, green: 140 / 255, blue: 248 / 255)
        case .plan: Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
        case .git: Color(red: 251 / 255, green: 146 / 255, blue: 60 / 255)
        case .terminal: Color(red: 163 / 255, green: 230 / 255, blue: 53 / 255)
        case .files: Color(red: 96 / 255, green: 165 / 255, blue: 250 / 255)
        case .capture: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)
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
    var badgeForeground = Color(red: 253 / 255, green: 186 / 255, blue: 116 / 255)
    var badgeBackground = Color(red: 251 / 255, green: 146 / 255, blue: 60 / 255).opacity(0.22)
    let action: () -> Void

    var body: some View {
        Button(action: action) {}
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
        HStack(spacing: 6.4) {
            WorkspaceChromeSymbol(systemImage: systemImage, size: 14, weight: .medium)
                .foregroundStyle(tone.accent.opacity(isActive || isHovering ? 1 : 0.85))
                .scaleEffect(iconScale)

            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.11)
                .lineLimit(1)

            if let badge, badge > 0 {
                Text("\(badge)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(badgeForeground)
                    .frame(minWidth: 16, minHeight: 16)
                    .padding(.horizontal, 4)
                    .background {
                        Capsule().fill(badgeBackground)
                    }
            }

            if showsChevron {
                WorkspaceChromeSymbol(systemImage: "chevron.down", size: 12, weight: .medium)
                    .opacity(0.7)
                    .rotationEffect(.degrees(chevronOpen ? 180 : 0))
            }
        }
        .foregroundStyle(labelColor)
        .padding(.horizontal, 11.2)
        .padding(.vertical, 9)
        .background { buttonFill }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        }
        .shadow(color: hoverShadow, radius: isHovering && !isActive && !isPressed ? 6 : 0, y: isHovering && !isActive && !isPressed ? 4 : 0)
        .shadow(color: activeGlow, radius: isActive ? 7 : 0, y: 0)
        .offset(y: lift)
        .animation(motion, value: isHovering)
        .animation(motion, value: isPressed)
        .animation(.easeInOut(duration: 0.15), value: chevronOpen)
        .onHover { isHovering = $0 }
    }

    private var motion: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    private var iconScale: CGFloat {
        guard !reduceMotion, isHovering, !isPressed else { return 1 }
        return 1.08
    }

    private var lift: CGFloat {
        guard !reduceMotion else { return 0 }
        if isPressed { return 0 }
        return isHovering && !isActive ? -1 : 0
    }

    private var labelColor: Color {
        if isActive || isHovering || emphasized { return .white }
        return Color.white.opacity(0.78)
    }

    private var borderColor: Color {
        if isActive { return tone.accent.opacity(0.55) }
        if isHovering || emphasized { return tone.accent.opacity(isHovering ? 0.4 : 0.45) }
        return Color.white.opacity(0.09)
    }

    private var hoverShadow: Color {
        isHovering && !isActive ? tone.accent.opacity(0.55) : .clear
    }

    private var activeGlow: Color {
        isActive ? tone.accent.opacity(0.5) : .clear
    }

    private var buttonFill: some View {
        let top = isActive ? 0.28 : (isHovering ? 0.16 : 0.06)
        let bottom = isActive ? 0.14 : (isHovering ? 0.06 : 0.02)
        return RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.white.opacity(isHovering || isActive ? 0.04 : 0.03))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [tone.accent.opacity(top), tone.accent.opacity(bottom)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
            .overlay(alignment: .top) {
                if isActive {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                        .mask(alignment: .top) { Rectangle().frame(height: 1) }
                }
            }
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
    static let chrome = Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255)
    static let preview = Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)
    static let hairline = Color.white.opacity(0.08)
    static let tabHeight: CGFloat = 36
    static let chromeIconSize: CGFloat = 13
    static let controlSize: CGFloat = 22
    static let joinRadius: CGFloat = 7
    static let bottomPad: CGFloat = 4
}

struct ProjectWorkspaceBrowserChrome: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    @FocusState private var urlFieldFocused: Bool
    @State private var isURLFocused = false
    @State private var urlDraft = ""
    @State private var addressHighlightIndex = -1
    @State private var draggingTabId: String?
    @State private var dropHint: WorkspaceTabDropHint?
    @State private var tabFrames: [String: CGRect] = [:]

    var body: some View {
        chromeRow
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .bottom) {
                WorkspaceBrowserChromeMetrics.hairline.frame(height: 1)
            }
            .background(WorkspaceBrowserChromeMetrics.chrome)
    }

    private var chromeRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HStack(spacing: 3) {
                chromeNavButton(systemImage: "arrow.left", disabled: viewModel.activeTab?.canGoBack != true) {
                    viewModel.goBack()
                }
                chromeNavButton(systemImage: "arrow.right", disabled: viewModel.activeTab?.canGoForward != true) {
                    viewModel.goForward()
                }
                chromeNavButton(systemImage: "arrow.clockwise", disabled: viewModel.activeTab?.url == nil) {
                    viewModel.reloadActiveTab()
                }
                chromeNavButton(systemImage: "arrow.up.right.square", disabled: viewModel.activeTab?.url == nil) {
                    viewModel.openActiveTabExternally()
                }
            }
            .padding(.bottom, WorkspaceBrowserChromeMetrics.bottomPad + 5.5)

            tabStrip
                .frame(maxWidth: .infinity, alignment: .leading)

            urlField
                .frame(maxWidth: .infinity)
                .padding(.bottom, WorkspaceBrowserChromeMetrics.bottomPad + 2)

            HStack(spacing: 0) {
                chromeIconButton(
                    systemImage: "network",
                    isActive: viewModel.isNetworkPresented,
                    activeColor: Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255),
                    badge: viewModel.networkEntries.count
                ) {
                    viewModel.presentNetwork()
                }
                chromeIconButton(
                    systemImage: viewModel.activeTab?.isBookmarked == true ? "star.fill" : "star",
                    isActive: viewModel.activeTab?.isBookmarked == true,
                    isEnabled: viewModel.activeTab?.isPrimary != true && viewModel.activeTab?.url != nil,
                    activeColor: Color(red: 217 / 255, green: 119 / 255, blue: 6 / 255)
                ) {
                    viewModel.toggleBookmark()
                }
                chromeIconButton(
                    systemImage: "gearshape",
                    isActive: viewModel.isSettingsPresented,
                    activeColor: Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255)
                ) {
                    viewModel.isSettingsPresented = true
                }
            }
            .padding(.bottom, WorkspaceBrowserChromeMetrics.bottomPad + 5.5)
        }
        .padding(.top, 4)
        .padding(.leading, WindowChromeMetrics.projectWorkspaceChromeLeadingInset)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .bottom)
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(viewModel.previewTabs) { tab in
                    WorkspaceBrowserTab(
                        tab: tab,
                        isActive: tab.id == viewModel.activeTabId,
                        canClose: !tab.isBookmarked && viewModel.previewTabs.count > 1,
                        canDrag: viewModel.previewTabs.count > 1,
                        isDragging: draggingTabId == tab.id,
                        dropEdge: dropEdge(for: tab.id),
                        onSelect: { viewModel.selectTab(tab.id) },
                        onClose: { viewModel.closeTab(tab.id) },
                        onDragChanged: { point in
                            if draggingTabId != tab.id {
                                startTabDrag(tab.id)
                            }
                            updateTabDrag(at: point)
                        },
                        onDragEnded: { endTabDrag() }
                    )
                }

                Button {
                    viewModel.addTab()
                } label: {
                    WorkspaceChromeSymbol(systemImage: "plus", size: 14, weight: .semibold)
                        .foregroundStyle(Color.white.opacity(0.82))
                        .frame(width: WorkspaceBrowserChromeMetrics.tabHeight, height: WorkspaceBrowserChromeMetrics.tabHeight)
                        .background {
                            UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                                .fill(Color.white.opacity(0.06))
                        }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, WorkspaceBrowserChromeMetrics.joinRadius)
            .onPreferenceChange(WorkspaceTabFrameKey.self) { tabFrames = $0 }
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(draggingTabId != nil)
        .frame(height: WorkspaceBrowserChromeMetrics.tabHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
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
            abs(lhs.value.midX - location.x) < abs(rhs.value.midX - location.x)
        }), target.key != draggingTabId else {
            dropHint = nil
            return
        }
        let placeAfter = location.x > target.value.midX
        dropHint = WorkspaceTabDropHint(tabId: target.key, placeAfter: placeAfter)
    }

    private func endTabDrag() {
        if let fromId = draggingTabId, let hint = dropHint {
            withAnimation(.easeOut(duration: 0.16)) {
                viewModel.reorderTabs(fromId: fromId, toId: hint.tabId, placeAfter: hint.placeAfter)
            }
        }
        draggingTabId = nil
        dropHint = nil
        NSCursor.arrow.set()
    }

    private var addressSuggestions: [PreviewAddressSuggestion] {
        _ = viewModel.addressHistoryRevision
        guard isURLFocused else { return [] }
        return PreviewAddressSuggestions.make(
            query: urlDraft,
            history: PreviewAddressHistoryStore.entries()
        )
    }

    private var urlField: some View {
        let pageURL = viewModel.activeTab?.url ?? ""
        let secure = PreviewAddress.isSecure(isURLFocused ? urlDraft : pageURL)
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
                    get: { isURLFocused ? urlDraft : PreviewAddress.display(pageURL) },
                    set: { next in
                        urlDraft = next
                        addressHighlightIndex = next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? -1 : 0
                    }
                )
            )
                .textFieldStyle(.plain)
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
                    isURLFocused = focused
                    if focused {
                        urlDraft = pageURL
                        addressHighlightIndex = -1
                    }
                }
                .onChange(of: viewModel.activeTabId) { _, _ in
                    closeAddressField()
                }
        }
        .frame(height: 32)
        .frame(minWidth: 128)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isURLFocused
                                ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.8)
                                : Color.white.opacity(0.12),
                            lineWidth: 1
                        )
                }
        }
        .background {
            WorkspaceAddressSuggestionWindow(
                isActive: isURLFocused,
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
        isURLFocused = false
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

    private func chromeNavButton(systemImage: String, disabled: Bool, action: @escaping () -> Void = {}) -> some View {
        Button(action: action) {
            WorkspaceChromeSymbol(
                systemImage: systemImage,
                size: WorkspaceBrowserChromeMetrics.chromeIconSize
            )
                .frame(
                    width: WorkspaceBrowserChromeMetrics.controlSize,
                    height: WorkspaceBrowserChromeMetrics.controlSize
                )
                .foregroundStyle(Color.white.opacity(disabled ? 0.46 : 0.74))
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(disabled ? 0.03 : 0.001))
                }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func chromeIconButton(
        systemImage: String,
        isActive: Bool,
        isEnabled: Bool = true,
        activeColor: Color,
        badge: Int = 0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                WorkspaceChromeSymbol(
                    systemImage: systemImage,
                    size: WorkspaceBrowserChromeMetrics.chromeIconSize
                )
                    .frame(
                        width: WorkspaceBrowserChromeMetrics.controlSize,
                        height: WorkspaceBrowserChromeMetrics.controlSize
                    )
                    .foregroundStyle(
                        isActive
                            ? activeColor
                            : Color.white.opacity(isEnabled ? 0.74 : 0.46)
                    )
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isActive
                                    ? Color.white.opacity(0.08)
                                    : Color.white.opacity(isEnabled ? 0.04 : 0.03)
                            )
                    }
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 12, minHeight: 12)
                        .background(Capsule().fill(Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255)))
                        .offset(x: 4, y: -2)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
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
        HStack(spacing: 6) {
                tabLabel
                if canClose {
                    Button(action: onClose) {
                        WorkspaceChromeSymbol(systemImage: "xmark", size: 9, weight: .bold)
                            .foregroundStyle(Color.white.opacity(isActive ? 0.78 : 0.55))
                            .frame(width: 18, height: 18)
                            .background {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.white.opacity(isActive ? 0.1 : 0.08))
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(labelColor)
            .padding(.leading, 9)
            .padding(.trailing, 5)
            .frame(minWidth: 96, maxWidth: 192)
            .frame(height: WorkspaceBrowserChromeMetrics.tabHeight, alignment: .leading)
            .background {
                WorkspaceBrowserTabShape()
                    .fill(fillColor)
            }
            .overlay {
                WorkspaceBrowserTabShape()
                    .stroke(borderColor, lineWidth: 1)
                    .mask(alignment: .top) {
                        Rectangle().padding(.bottom, 1)
                    }
            }
            .background(alignment: .bottomLeading) {
                if isActive {
                    TabPreviewJoin(leading: true)
                        .offset(x: -WorkspaceBrowserChromeMetrics.joinRadius)
                }
            }
            .background(alignment: .bottomTrailing) {
                if isActive {
                    TabPreviewJoin(leading: false)
                        .offset(x: WorkspaceBrowserChromeMetrics.joinRadius)
                }
            }
            .overlay(alignment: dropEdge == .after ? .trailing : .leading) {
                if dropEdge != .none {
                    Rectangle()
                        .fill(Color(red: 245 / 255, green: 245 / 255, blue: 245 / 255))
                        .frame(width: 2)
                        .padding(.vertical, 5)
                        .allowsHitTesting(false)
                }
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: WorkspaceTabFrameKey.self,
                        value: [tab.id: proxy.frame(in: .global)]
                    )
                }
            }
            .opacity(isDragging ? 0.45 : 1)
            .zIndex(isDragging ? 2 : (isActive ? 1 : 0))
            .contentShape(WorkspaceBrowserTabShape())
            .modifier(
                WorkspaceTabReorderDragGesture(
                    enabled: canDrag,
                    onChanged: onDragChanged,
                    onEnded: onDragEnded
                )
            )
            .onHover { hovering in
                isHovering = hovering
                guard canDrag, !isDragging else { return }
                if hovering {
                    NSCursor.openHand.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
    }

    private var tabLabel: some View {
        HStack(spacing: 6) {
            if let image = tabFavicon {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 14, height: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            if tab.isBookmarked {
                WorkspaceChromeSymbol(systemImage: "star.fill", size: 10)
                    .foregroundStyle(Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255))
            }
            Text(tab.displayLabel)
                .font(.system(size: 13, weight: tab.isPrimary ? .semibold : .medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .help(tab.displayLabel)
    }

    private var tabFavicon: NSImage? {
        guard let data = tab.faviconData, let image = NSImage(data: data) else { return nil }
        image.isTemplate = false
        return image
    }

    private var fillColor: Color {
        if isActive { return WorkspaceBrowserChromeMetrics.preview }
        if isHovering { return Color.white.opacity(0.08) }
        return Color.white.opacity(0.04)
    }

    private var borderColor: Color {
        Color.white.opacity(isActive || isHovering ? 0.12 : 0.08)
    }

    private var labelColor: Color {
        if isActive { return Color(red: 245 / 255, green: 245 / 255, blue: 245 / 255) }
        if tab.isPrimary { return Color.white.opacity(isHovering ? 0.88 : 0.72) }
        return Color.white.opacity(isHovering ? 0.88 : 0.58)
    }
}

private struct WorkspaceBrowserTabShape: Shape {
    func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(
            topLeadingRadius: WorkspaceBrowserChromeMetrics.joinRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: WorkspaceBrowserChromeMetrics.joinRadius,
            style: .continuous
        )
        .path(in: rect)
    }
}

/// Inverse corner that lets the preview color run into the active tab, matching Electron's tab `::before` / `::after`.
private struct TabPreviewJoin: View {
    var leading: Bool

    var body: some View {
        TabPreviewJoinShape(leading: leading)
            .fill(WorkspaceBrowserChromeMetrics.preview)
            .frame(
                width: WorkspaceBrowserChromeMetrics.joinRadius,
                height: WorkspaceBrowserChromeMetrics.joinRadius
            )
            .allowsHitTesting(false)
    }
}

private struct TabPreviewJoinShape: Shape {
    var leading: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if leading {
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY),
                control: CGPoint(x: rect.maxX, y: rect.maxY)
            )
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX, y: rect.minY),
                control: CGPoint(x: rect.minX, y: rect.maxY)
            )
        }
        path.closeSubpath()
        return path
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

        if let maxWidth = previewMaxWidth {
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
            if isConstrained {
                constrainedPreviewBackground
            } else {
                Color.white
            }
            if activeTab?.url == nil {
                ProjectWorkspacePreviewFallback(
                    projectName: viewModel.displayProjectName,
                    hasURL: false
                )
            } else {
                WorkspacePreviewWebStack(
                    tabs: viewModel.previewTabs,
                    activeTabId: viewModel.activeTabId,
                    previewMaxWidth: previewMaxWidth,
                    webHost: viewModel.webHost
                )
                if let computerUse = viewModel.previewComputerUse {
                    WorkspaceComputerUseOverlay(state: computerUse)
                }
                if activeTab?.hasLoadedOnce != true {
                    ProjectWorkspacePreviewFallback(
                        projectName: viewModel.displayProjectName,
                        hasURL: true
                    )
                    .allowsHitTesting(false)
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
    let webHost: WorkspacePreviewWebHost

    var body: some View {
        if let tab = tabs.first(where: { $0.id == activeTabId && $0.url != nil }) {
            WorkspaceWebView(webView: webHost.webView(for: tab.id))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: previewMaxWidth) { _, _ in
                    webHost.notifyViewportResize(tabId: tab.id)
                }
        }
    }
}

struct ProjectWorkspacePreviewFallback: View {
    let projectName: String
    let hasURL: Bool

    var body: some View {
        VStack(spacing: 10) {
            Text(hasURL ? "Loading preview…" : "Preview not started")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255))
            Text(fallbackMessage)
                .font(.system(size: 14))
                .foregroundStyle(Color(red: 82 / 255, green: 82 / 255, blue: 91 / 255))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(32)
    }

    private var fallbackMessage: String {
        if hasURL {
            return "Waiting for the dev server for \(projectName). The preview will appear once it is ready."
        }
        return "Run a project action for \(projectName) or enter a URL above to preview your app."
    }
}

struct ProjectWorkspaceBottomBar: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    let onEndSession: () -> Void

    @State private var deviceMenuOpen = false
    @State private var actionsMenuOpen = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    WorkspaceDeviceSizeDropdown(viewModel: viewModel, isOpen: $deviceMenuOpen)

                    WorkspaceProjectActionsDropdown(viewModel: viewModel, isOpen: $actionsMenuOpen)

                    WorkspaceProjectNotesDropdown(viewModel: viewModel, isOpen: Binding(
                        get: { viewModel.isNotesMenuOpen },
                        set: { viewModel.isNotesMenuOpen = $0 }
                    ))

                    WorkspaceFooterToolButton(
                        title: "Progress",
                        systemImage: "rectangle.topthird.inset.filled",
                        tone: .progress,
                        isActive: viewModel.isProgressPanelVisible,
                        badge: viewModel.codingTaskCount > 1 ? viewModel.codingTaskCount : nil
                    ) {
                        viewModel.isProgressPanelVisible.toggle()
                    }

                    WorkspaceFooterToolButton(
                        title: "Chat",
                        systemImage: "message",
                        tone: .chat,
                        isActive: viewModel.isCodingChatVisible
                    ) {
                        viewModel.isCodingChatVisible.toggle()
                    }

                    WorkspaceFooterToolButton(
                        title: "Plan",
                        systemImage: "point.3.connected.trianglepath.dotted",
                        tone: .plan,
                        isActive: viewModel.isPlanOpen
                    ) {
                        viewModel.isPlanOpen.toggle()
                    }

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

            footerActions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
        .background(WorkspaceBrowserChromeMetrics.chrome)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .onChange(of: viewModel.voiceAgentStarted) { _, started in
            Task { await viewModel.syncVoiceProjectActions() }
        }
    }

    @ViewBuilder
    private var footerActions: some View {
        HStack(spacing: 8) {
            if !viewModel.voiceAgentStarted {
                WorkspaceVoiceCircleButton(systemImage: nil, showsSpark: true) {
                    viewModel.startVoiceAgent()
                }
                .disabled(viewModel.isVoiceConnecting)
                .overlay {
                    if viewModel.isVoiceConnecting {
                        ProgressView().controlSize(.small)
                    }
                }
            } else {
                voiceCluster
                WorkspaceVoiceCircleButton(systemImage: "phone.down", showsSpark: false) {
                    viewModel.stopVoiceAgent()
                }
            }

            Button(action: onEndSession) {
                HStack(spacing: 5.6) {
                    WorkspaceChromeSymbol(systemImage: "power", size: 14, weight: .semibold)
                    Text("End Session")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255))
                }
            }
            .buttonStyle(.plain)
        }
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
            .disabled(viewModel.isVoiceConnecting)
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
        .frame(height: 40)
        .background {
            Capsule()
                .fill(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.28), radius: 9, y: 8)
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
            .frame(width: 34.4, height: 34.4)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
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
            ZStack {
                if showsSpark {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(red: 219 / 255, green: 234 / 255, blue: 254 / 255),
                                    Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255),
                                    Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255),
                                ],
                                center: UnitPoint(x: 0.5, y: 0.58),
                                startRadius: 0,
                                endRadius: 14
                            )
                        )
                        .frame(width: 23.2, height: 23.2)
                        .shadow(color: Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255).opacity(0.7), radius: 4)
                        .overlay {
                            WorkspaceChromeSymbol(systemImage: "sparkles", size: 14, weight: .regular)
                                .foregroundStyle(.white)
                        }
                } else if let systemImage {
                    WorkspaceChromeSymbol(systemImage: systemImage, size: 16, weight: .regular)
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 40, height: 40)
            .background {
                Circle()
                    .fill(isHovering ? Color(red: 38 / 255, green: 38 / 255, blue: 40 / 255) : Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255))
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(isHovering ? 0.16 : 0.1), lineWidth: 1)
                    }
                    .shadow(color: Color.black.opacity(0.28), radius: 9, y: 8)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.18), value: isHovering)
    }
}
