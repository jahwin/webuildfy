import AppKit
import SwiftUI

struct WorkspaceCaptureEditor: View {
    let itemID: String
    @Bindable var viewModel: ProjectWorkspaceViewModel
    let onClose: () -> Void

    @State private var tool: Tool = .draw
    @State private var colorHex = WorkspaceMarkupInk.palette[0]
    @State private var strokes: [WorkspaceCaptureStroke] = []
    @State private var labels: [WorkspaceCaptureLabel] = []
    @State private var liveStroke: WorkspaceCaptureStroke?
    @State private var history: [WorkspaceCaptureMarkup] = []
    @State private var draftLabelID: String?
    @State private var draftText = ""
    @State private var movingLabelID: String?
    @State private var movingOrigin: WorkspaceCapturePoint?
    @State private var baseImage: NSImage?
    @State private var saveFailed = false
    @FocusState private var draftFocused: Bool

    private enum Tool {
        case draw
        case text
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
                .frame(minWidth: 720, maxWidth: 1080, minHeight: 520, maxHeight: 760)
                .padding(24)
        }
        .background(CaptureEditorKeyMonitor(onEscape: onClose, onUndo: undo, handlesUndo: draftLabelID == nil))
        .onAppear(perform: load)
        .onChange(of: draftText) { _, newValue in
            guard let draftLabelID, let index = labels.firstIndex(where: { $0.id == draftLabelID }) else { return }
            labels[index].text = newValue
        }
        .onChange(of: draftFocused) { _, focused in
            if !focused { commitDraft() }
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            toolbar
            canvas
            footer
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
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Preview capture")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                if let page = pageLabel {
                    Text(page)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: Circle())
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help("Close without saving")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            toolButton("Draw", systemImage: "pencil.tip", selected: tool == .draw) {
                commitDraft()
                tool = .draw
            }
            toolButton("Text", systemImage: "textformat", selected: tool == .text) {
                tool = .text
            }

            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 18)

            ForEach(WorkspaceMarkupInk.palette, id: \.self) { hex in
                Button {
                    selectColor(hex)
                } label: {
                    Circle()
                        .fill(Color(nsColor: WorkspaceMarkupInk.nsColor(hex)))
                        .frame(width: 16, height: 16)
                        .overlay {
                            Circle().strokeBorder(Color.white.opacity(colorHex == hex ? 0.95 : 0.25), lineWidth: colorHex == hex ? 2 : 1)
                        }
                        .padding(3)
                        .background(colorHex == hex ? Color.white.opacity(0.08) : Color.clear, in: Circle())
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help("Ink color")
            }

            Spacer(minLength: 8)

            toolButton("Undo", systemImage: "arrow.uturn.backward", selected: false) {
                undo()
            }
            .disabled(history.isEmpty)
            .opacity(history.isEmpty ? 0.4 : 1)

            toolButton("Clear", systemImage: "trash", selected: false) {
                clearMarkup()
            }
            .disabled(strokes.isEmpty && labels.isEmpty)
            .opacity(strokes.isEmpty && labels.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.22))
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let frame = imageFrame(in: proxy.size)
            ZStack {
                Color.black.opacity(0.45)
                if let baseImage {
                    Image(nsImage: baseImage)
                        .resizable()
                        .frame(width: frame.width, height: frame.height)
                        .contentShape(Rectangle())
                        .gesture(imageGesture(frame: frame))
                        .position(x: frame.midX, y: frame.midY)
                } else {
                    Text("Could not open this capture.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.7))
                }

                ForEach(strokes) { stroke in
                    strokeMark(stroke, frame: frame)
                        .allowsHitTesting(false)
                }
                if let liveStroke {
                    strokeMark(liveStroke, frame: frame)
                        .allowsHitTesting(false)
                }
                ForEach(labels) { label in
                    labelMark(label, frame: frame)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .padding(16)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(tool == .draw ? "Drag on the image to draw." : "Click the image to add text. Drag a note to move it.")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.55))
            Spacer()
            if saveFailed {
                Text("Could not save.")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(StarterTheme.errorText)
            }
            Button(action: saveAndClose) {
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        LinearGradient(
                            colors: [StarterTheme.violet, StarterTheme.indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: Capsule()
                    )
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help("Save the drawing and text onto the image the coding agent sees")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.28))
    }

    private var pageLabel: String? {
        guard let item = viewModel.agentContextItems.first(where: { $0.id == itemID }),
              let pageURL = item.pageURL,
              !pageURL.isEmpty
        else { return nil }
        return PreviewAddress.display(pageURL)
    }

    private func toolButton(_ title: String, systemImage: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(selected ? Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) : Color.white.opacity(0.86))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                selected ? StarterTheme.violet.opacity(0.28) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? StarterTheme.purpleSoft.opacity(0.5) : Color.white.opacity(0.1), lineWidth: 1)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
    }

    private func imageFrame(in size: CGSize) -> CGRect {
        guard let baseImage, baseImage.size.width > 1, baseImage.size.height > 1 else {
            return CGRect(origin: .zero, size: size)
        }
        let scale = min(size.width / baseImage.size.width, size.height / baseImage.size.height)
        let fitted = CGSize(width: baseImage.size.width * scale, height: baseImage.size.height * scale)
        return CGRect(
            x: (size.width - fitted.width) / 2,
            y: (size.height - fitted.height) / 2,
            width: fitted.width,
            height: fitted.height
        )
    }

    @ViewBuilder
    private func strokeMark(_ stroke: WorkspaceCaptureStroke, frame: CGRect) -> some View {
        let width = max(2, frame.width * 0.005)
        let ink = Color(nsColor: WorkspaceMarkupInk.nsColor(stroke.colorHex))
        if stroke.points.count < 2, let point = stroke.points.first {
            Circle()
                .fill(ink)
                .frame(width: width, height: width)
                .position(x: frame.minX + point.x * frame.width, y: frame.minY + point.y * frame.height)
        } else {
            CaptureStrokeShape(points: stroke.points)
                .stroke(ink, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
        }
    }

    private func labelMark(_ label: WorkspaceCaptureLabel, frame: CGRect) -> some View {
        let fontSize = frame.width * 0.032
        let ink = Color(nsColor: WorkspaceMarkupInk.nsColor(label.colorHex))
        let dark = WorkspaceMarkupInk.isDark(label.colorHex)
        let editing = draftLabelID == label.id
        let raw = editing ? draftText : label.text
        let shown = raw.isEmpty ? "Note" : raw
        let width = noteWidth(shown, fontSize: fontSize)
        return Text(shown)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(ink)
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
            .opacity(editing ? 0 : 1)
            .overlay {
                if editing {
                    TextField("Note", text: $draftText)
                        .textFieldStyle(.plain)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .focused($draftFocused)
                        .focusEffectDisabled()
                        .onSubmit(commitDraft)
                }
            }
            .fixedSize()
        .padding(.horizontal, frame.width * 0.012)
        .padding(.vertical, frame.width * 0.006)
        .background(
            dark ? Color.white.opacity(0.92) : Color.black.opacity(0.72),
            in: RoundedRectangle(cornerRadius: frame.width * 0.008, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: frame.width * 0.008, style: .continuous)
                .strokeBorder(ink.opacity(0.9), lineWidth: max(1, frame.width * 0.002))
        }
        .overlay(alignment: .topTrailing) {
            if tool == .text, !editing {
                Button {
                    deleteLabel(label.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: max(8, fontSize * 0.45), weight: .bold))
                        .foregroundStyle(ink)
                        .padding(3)
                        .background(dark ? Color.white.opacity(0.92) : Color.black.opacity(0.72), in: Circle())
                }
                .buttonStyle(WorkspaceButtonStyle())
                .offset(x: 4, y: -4)
            }
        }
        .fixedSize()
        .position(x: frame.minX + label.x * frame.width, y: frame.minY + label.y * frame.height)
        .highPriorityGesture(labelGesture(label, frame: frame), including: editing ? .none : .all)
    }

    private func noteWidth(_ text: String, fontSize: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let sample = text.isEmpty ? "Note" : text
        return ceil((sample as NSString).size(withAttributes: [.font: font]).width) + 2
    }

    private func imageGesture(frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard tool == .draw, frame.width > 1, frame.height > 1 else { return }
                let point = normalized(value.location, frame: frame)
                if liveStroke == nil {
                    liveStroke = WorkspaceCaptureStroke(points: [normalized(value.startLocation, frame: frame)], colorHex: colorHex)
                }
                liveStroke?.points.append(point)
            }
            .onEnded { value in
                if tool == .draw {
                    finishStroke()
                } else if hypot(value.translation.width, value.translation.height) < 6 {
                    placeLabel(at: normalized(value.location, frame: frame))
                }
            }
    }

    private func labelGesture(_ label: WorkspaceCaptureLabel, frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard tool == .text, draftLabelID != label.id else { return }
                if movingLabelID != label.id {
                    pushHistory()
                    movingLabelID = label.id
                    movingOrigin = WorkspaceCapturePoint(x: label.x, y: label.y)
                }
                guard let origin = movingOrigin, let index = labels.firstIndex(where: { $0.id == label.id }) else { return }
                labels[index].x = min(max(origin.x + (value.translation.width / frame.width), 0.02), 0.98)
                labels[index].y = min(max(origin.y + (value.translation.height / frame.height), 0.02), 0.98)
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height) > 6
                if !moved, tool == .text {
                    if movingLabelID == label.id, history.last != nil {
                        history.removeLast()
                    }
                    beginEdit(label)
                }
                movingLabelID = nil
                movingOrigin = nil
            }
    }

    private func finishStroke() {
        guard let stroke = liveStroke, !stroke.points.isEmpty else {
            liveStroke = nil
            return
        }
        liveStroke = nil
        pushHistory()
        strokes.append(stroke)
    }

    private func placeLabel(at point: WorkspaceCapturePoint) {
        commitDraft()
        pushHistory()
        let label = WorkspaceCaptureLabel(text: "", x: point.x, y: point.y, colorHex: colorHex)
        labels.append(label)
        draftLabelID = label.id
        draftText = ""
        draftFocused = true
    }

    private func beginEdit(_ label: WorkspaceCaptureLabel) {
        if draftLabelID == label.id { return }
        commitDraft()
        pushHistory()
        draftLabelID = label.id
        draftText = label.text
        draftFocused = true
    }

    private func commitDraft() {
        guard let draftLabelID else { return }
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            labels.removeAll { $0.id == draftLabelID }
        } else if let index = labels.firstIndex(where: { $0.id == draftLabelID }) {
            labels[index].text = text
        }
        self.draftLabelID = nil
        draftText = ""
    }

    private func deleteLabel(_ id: String) {
        pushHistory()
        labels.removeAll { $0.id == id }
        if draftLabelID == id {
            draftLabelID = nil
            draftText = ""
        }
    }

    private func selectColor(_ hex: String) {
        colorHex = hex
        guard let draftLabelID, let index = labels.firstIndex(where: { $0.id == draftLabelID }) else { return }
        labels[index].colorHex = hex
    }

    private func clearMarkup() {
        commitDraft()
        guard !strokes.isEmpty || !labels.isEmpty else { return }
        pushHistory()
        strokes = []
        labels = []
    }

    private func undo() {
        draftLabelID = nil
        draftText = ""
        guard let previous = history.popLast() else { return }
        strokes = previous.strokes
        labels = previous.labels
    }

    private func pushHistory() {
        history.append(WorkspaceCaptureMarkup(strokes: strokes, labels: labels))
        if history.count > 40 {
            history.removeFirst()
        }
    }

    private func saveAndClose() {
        commitDraft()
        let markup = WorkspaceCaptureMarkup(
            strokes: strokes,
            labels: labels.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        )
        saveFailed = !viewModel.saveCaptureMarkup(id: itemID, markup: markup)
        if !saveFailed {
            onClose()
        }
    }

    private func load() {
        guard let item = viewModel.agentContextItems.first(where: { $0.id == itemID }) else {
            onClose()
            return
        }
        let data = item.sourceJPEG ?? (try? Data(contentsOf: URL(fileURLWithPath: item.path)))
        if let data {
            baseImage = NSImage(data: data)
        }
        strokes = item.captureMarkup?.strokes ?? []
        labels = item.captureMarkup?.labels ?? []
    }

    private func normalized(_ point: CGPoint, frame: CGRect) -> WorkspaceCapturePoint {
        WorkspaceCapturePoint(
            x: min(max(point.x / max(frame.width, 1), 0), 1),
            y: min(max(point.y / max(frame.height, 1), 0), 1)
        )
    }
}

private struct CaptureStrokeShape: Shape {
    var points: [WorkspaceCapturePoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x * rect.width, y: first.y * rect.height))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: point.x * rect.width, y: point.y * rect.height))
        }
        return path
    }
}

private struct CaptureEditorKeyMonitor: NSViewRepresentable {
    var onEscape: () -> Void
    var onUndo: () -> Void
    var handlesUndo: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.onEscape = onEscape
        context.coordinator.onUndo = onUndo
        context.coordinator.handlesUndo = handlesUndo
        context.coordinator.start()
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onEscape = onEscape
        context.coordinator.onUndo = onUndo
        context.coordinator.handlesUndo = handlesUndo
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onEscape: () -> Void = {}
        var onUndo: () -> Void = {}
        var handlesUndo = true
        private var monitor: Any?

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 {
                    self.onEscape()
                    return nil
                }
                let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if self.handlesUndo, event.modifierFlags.contains(.command), characters == "z" {
                    self.onUndo()
                    return nil
                }
                return event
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
