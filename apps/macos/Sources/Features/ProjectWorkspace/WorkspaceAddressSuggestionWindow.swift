import AppKit
import SwiftUI

struct WorkspaceAddressSuggestionWindow: NSViewRepresentable {
    var isActive: Bool
    var suggestions: [PreviewAddressSuggestion]
    var highlightedIndex: Int
    var onHighlight: (Int) -> Void
    var onSelect: (PreviewAddressSuggestion) -> Void
    var onRemove: (PreviewAddressSuggestion) -> Void
    var onMove: (Int) -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        view.onLayout = { [weak coordinator = context.coordinator] in
            coordinator?.sync()
        }
        context.coordinator.startKeys()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.anchor = nsView
        coordinator.isActive = isActive
        coordinator.suggestions = suggestions
        coordinator.highlightedIndex = highlightedIndex
        coordinator.onHighlight = onHighlight
        coordinator.onSelect = onSelect
        coordinator.onRemove = onRemove
        coordinator.onMove = onMove
        coordinator.onEscape = onEscape
        coordinator.sync()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        weak var anchor: NSView?
        var isActive = false
        var suggestions: [PreviewAddressSuggestion] = []
        var highlightedIndex = -1
        var onHighlight: ((Int) -> Void)?
        var onSelect: ((PreviewAddressSuggestion) -> Void)?
        var onRemove: ((PreviewAddressSuggestion) -> Void)?
        var onMove: ((Int) -> Void)?
        var onEscape: (() -> Void)?

        private var panel: SuggestionPanel?
        private var hosting: NSHostingView<AddressSuggestionMenu>?
        private let menuModel = AddressSuggestionMenuModel()
        private var monitor: Any?
        private var lastFrame: NSRect = .zero

        func startKeys() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isActive, !self.suggestions.isEmpty else { return event }
                guard event.window === self.anchor?.window else { return event }
                switch event.keyCode {
                case 126:
                    self.onMove?(-1)
                    return nil
                case 125:
                    self.onMove?(1)
                    return nil
                case 53:
                    self.onEscape?()
                    return nil
                default:
                    return event
                }
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
            panel?.orderOut(nil)
            panel = nil
            hosting = nil
            lastFrame = .zero
        }

        func sync() {
            guard isActive, !suggestions.isEmpty, let anchor, anchor.window != nil else {
                panel?.orderOut(nil)
                lastFrame = .zero
                return
            }

            let sections = groupedSections()
            let width = max(anchor.bounds.width, 320)
            let height = min(PreviewAddressSuggestions.menuHeight(for: sections), 360)
            menuModel.sections = sections
            menuModel.width = width
            menuModel.height = height
            menuModel.highlightedID = suggestions.indices.contains(highlightedIndex) ? suggestions[highlightedIndex].id : nil
            menuModel.onHighlight = { [weak self] id in
                guard let self, let index = self.suggestions.firstIndex(where: { $0.id == id }) else { return }
                self.onHighlight?(index)
            }
            menuModel.onSelect = { [weak self] id in
                guard let self, let item = self.suggestions.first(where: { $0.id == id }) else { return }
                self.onSelect?(item)
            }
            menuModel.onRemove = { [weak self] id in
                guard let self, let item = self.suggestions.first(where: { $0.id == id }) else { return }
                self.onRemove?(item)
            }
            let hosting = hostingView()
            let panel = suggestionPanel(hosting: hosting)
            let anchorRect = anchor.convert(anchor.bounds, to: nil)
            guard let window = anchor.window else { return }
            let screenRect = window.convertToScreen(anchorRect)
            let frame = NSRect(
                x: screenRect.minX,
                y: screenRect.minY - height - 6,
                width: width,
                height: height
            )
            if frame != lastFrame {
                panel.setFrame(frame, display: true)
                lastFrame = frame
            }
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }

        private func groupedSections() -> [PreviewAddressSuggestionSection] {
            var sections: [PreviewAddressSuggestionSection] = []
            for item in suggestions {
                if let index = sections.firstIndex(where: { $0.id == item.sectionID }) {
                    sections[index].items.append(item)
                } else {
                    sections.append(
                        PreviewAddressSuggestionSection(id: item.sectionID, title: item.sectionTitle, items: [item])
                    )
                }
            }
            return sections
        }

        private func hostingView() -> NSHostingView<AddressSuggestionMenu> {
            if let hosting { return hosting }
            let view = NSHostingView(rootView: AddressSuggestionMenu(model: menuModel))
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.clear.cgColor
            hosting = view
            return view
        }

        private func suggestionPanel(hosting: NSHostingView<AddressSuggestionMenu>) -> SuggestionPanel {
            if let panel {
                panel.contentView = hosting
                return panel
            }
            let panel = SuggestionPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .popUpMenu
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = hosting
            self.panel = panel
            return panel
        }
    }
}

private final class AnchorView: NSView {
    var onLayout: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onLayout?()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

private final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct SuggestionClickCatcher: NSViewRepresentable {
    var onClick: () -> Void
    var onHover: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.onClick = onClick
        view.onHover = onHover
        return view
    }

    func updateNSView(_ nsView: ClickView, context: Context) {
        nsView.onClick = onClick
        nsView.onHover = onHover
    }

    final class ClickView: NSView {
        var onClick: (() -> Void)?
        var onHover: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(visibleRect, cursor: .pointingHand)
        }

        override func mouseDown(with event: NSEvent) {
            onClick?()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHover?(false)
        }
    }
}

private final class AddressSuggestionMenuModel: ObservableObject {
    @Published var sections: [PreviewAddressSuggestionSection] = []
    @Published var highlightedID: String?
    @Published var width: CGFloat = 320
    @Published var height: CGFloat = 200
    var onHighlight: (String) -> Void = { _ in }
    var onSelect: (String) -> Void = { _ in }
    var onRemove: (String) -> Void = { _ in }
}

private struct AddressSuggestionMenu: View {
    @ObservedObject var model: AddressSuggestionMenuModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.sections) { section in
                            Text(section.title.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(Color.white.opacity(0.4))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: 22)
                                .padding(.horizontal, 8)

                            ForEach(section.items) { item in
                                suggestionRow(item)
                                    .id(item.id)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 6)
                }
                .onChange(of: model.highlightedID) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id, anchor: .center)
                }
            }

            Text("↑↓ to choose   ↩ to open")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.38))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 28)
                .padding(.horizontal, 14)
                .background(Color.white.opacity(0.03))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                }
        }
        .background(Color(red: 16 / 255, green: 16 / 255, blue: 18 / 255).opacity(0.98))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .frame(width: model.width, height: model.height)
    }

    private func suggestionRow(_ item: PreviewAddressSuggestion) -> some View {
        let highlighted = item.id == model.highlightedID
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: iconName(item.kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(iconColor(item.kind))
                    .frame(width: 22, height: 22)
                    .background(iconColor(item.kind).opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.46))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: 40)
            .overlay {
                SuggestionClickCatcher(onClick: { model.onSelect(item.id) }) { hovering in
                    if hovering { model.onHighlight(item.id) }
                }
            }

            if item.kind == .history {
                AddressSuggestionRemoveButton {
                    model.onRemove(item.id)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 40)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.22) : Color.clear)
        }
    }

    private func iconName(_ kind: PreviewAddressSuggestion.Kind) -> String {
        switch kind {
        case .open: "arrow.up.right"
        case .history: "clock"
        case .localhost: "server.rack"
        }
    }

    private func iconColor(_ kind: PreviewAddressSuggestion.Kind) -> Color {
        switch kind {
        case .open: Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255)
        case .history: Color(red: 253 / 255, green: 224 / 255, blue: 71 / 255)
        case .localhost: Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255)
        }
    }
}

private struct AddressSuggestionRemoveButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.white.opacity(isHovering ? 0.95 : 0.65))
            .frame(width: 34, height: 34)
            .background(Color.white.opacity(isHovering ? 0.16 : 0.06), in: RoundedRectangle(cornerRadius: 7))
            .overlay(SuggestionClickCatcher(onClick: action, onHover: { isHovering = $0 }))
            .help("Remove from suggestions")
            .accessibilityLabel("Remove from suggestions")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}
