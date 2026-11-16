import AppKit
import SwiftUI

struct WorkspaceProjectPlanOverlay: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel

    @State private var viewport = CGSize(width: 56, height: 48)
    @State private var scale = 0.92
    @State private var panOrigin: CGSize?
    @State private var zoomOrigin: Double?
    @State private var zoomAnchor: CGPoint?
    @State private var mousePosition = PlanCanvasMousePosition()
    @State private var selectedNodeId: String?
    @State private var selectedWireId: String?
    @State private var connectingFromId: String?

    @State private var canvasSize = CGSize(width: 1100, height: 700)
    @State private var draggedNode: ProjectPlanNode?
    @State private var connectionPointer: CGPoint?
    @State private var connectionTargetId: String?

    private let nodeSize = ProjectPlanCanvasGeometry.nodeSize
    private var geometry: ProjectPlanCanvasGeometry {
        ProjectPlanCanvasGeometry(viewport: viewport, scale: scale)
    }
    private var isBusy: Bool {
        viewModel.planImplementation.isImplementing || viewModel.isGeneratingPlan
    }

    var body: some View {
        GeometryReader { geometry in
            let inset: CGFloat = 20
            let panelWidth = min(1472, max(820, geometry.size.width - inset * 2))
            let panelHeight = min(896, max(560, geometry.size.height - inset * 2))

            ZStack {
                planScrim
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .onTapGesture { viewModel.isPlanOpen = false }

                planPanel
                    .frame(width: panelWidth, height: panelHeight)

                if viewModel.isPlanDraftOpen {
                    WorkspaceProjectPlanDraftOverlay(viewModel: viewModel, bounds: geometry.size)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        .zIndex(2)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255))
        .animation(.easeOut(duration: 0.16), value: viewModel.isPlanDraftOpen)
        .onChange(of: viewModel.isGeneratingPlan) { wasGenerating, isGenerating in
            if wasGenerating, !isGenerating, viewModel.planGenerationError == nil {
                fitPlan()
            }
        }
    }

    private var planScrim: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(0.62)
        }
        .contentShape(Rectangle())
    }

    private var planPanel: some View {
        VStack(spacing: 0) {
            header
            toolbar
            planCanvas
        }
        .background(Color(red: 11 / 255, green: 11 / 255, blue: 13 / 255))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.62), radius: 40, y: 22)
    }

    private var header: some View {
        HStack(spacing: 8) {
            WorkspaceChromeSymbol(
                systemImage: "point.3.connected.trianglepath.dotted",
                size: 14,
                weight: .semibold
            )
            .foregroundStyle(planCyan)

            Text("Plan")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
            Text("· \(viewModel.displayProjectName)")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.45))
                .lineLimit(1)

            Spacer()

            planIconButton("arrow.down.right.and.arrow.up.left") { fitPlan() }
                .help("Fit plan")
            planIconButton("xmark") { viewModel.isPlanOpen = false }
                .help("Close")
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 7) {
            Label("Add", systemImage: "plus")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.42))
                .textCase(.uppercase)

            ForEach(ProjectPlanNodeKind.allCases, id: \.self) { kind in
                Button {
                    let centerX = (canvasSize.width / 2 - viewport.width) / scale
                    let centerY = (canvasSize.height / 2 - viewport.height) / scale
                    var origin = CGPoint(x: centerX - nodeSize.width / 2, y: centerY - nodeSize.height / 2)
                    // Leave each new header exposed instead of stacking items at exactly the same point.
                    while viewModel.planCanvas.nodes.contains(where: {
                        abs($0.x - origin.x) < 32 && abs($0.y - origin.y) < 40
                    }) {
                        origin.x += 32
                        origin.y += 40
                    }
                    selectedNodeId = viewModel.addPlanNode(
                        kind: kind,
                        x: origin.x,
                        y: origin.y
                    )
                    selectedWireId = nil
                } label: {
                    Label(kind.label, systemImage: icon(for: kind))
                }
                .buttonStyle(PlanCapsuleButtonStyle(tint: color(for: kind)))
                .disabled(isBusy)
            }

            if selectedNodeId != nil || selectedWireId != nil {
                Button {
                    deleteSelection()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(PlanCapsuleButtonStyle(tint: Color.red.opacity(0.9)))
                .disabled(isBusy)
            }

            Spacer(minLength: 8)

            Button {
                if viewModel.planImplementation.isImplementing {
                    Task { await viewModel.stopPlanImplementation() }
                } else {
                    Task { await viewModel.implementAllPlanItems() }
                }
            } label: {
                if viewModel.planImplementation.isStopping {
                    Label("Stopping…", systemImage: "progress.indicator")
                } else if viewModel.planImplementation.isImplementing {
                    Label(
                        "Stop · \(viewModel.planImplementation.current)/\(viewModel.planImplementation.total)",
                        systemImage: "stop.fill"
                    )
                } else {
                    Label("Implement all", systemImage: "play.fill")
                }
            }
            .buttonStyle(
                PlanCapsuleButtonStyle(
                    tint: viewModel.planImplementation.isImplementing
                        ? Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
                        : Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)
                )
            )
            .disabled(
                viewModel.planCanvas.nodes.isEmpty
                    || viewModel.isGeneratingPlan
                    || viewModel.planImplementation.isStopping
            )

            Button {
                viewModel.isPlanDraftOpen = true
            } label: {
                Label("New plan", systemImage: "doc.badge.plus")
            }
            .buttonStyle(PlanCapsuleButtonStyle(tint: planCyan))
            .disabled(viewModel.isGeneratingPlan || viewModel.planImplementation.isImplementing)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
        .background(Color(red: 12 / 255, green: 12 / 255, blue: 14 / 255))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    private var planCanvas: some View {
        GeometryReader { proxy in
            ZStack {
                PlanDotBackground()
                    .contentShape(Rectangle())
                    .gesture(panGesture)
                    .onTapGesture {
                        selectedNodeId = nil
                        selectedWireId = nil
                        cancelConnection()
                    }

                if viewModel.planCanvas.nodes.isEmpty, !viewModel.isGeneratingPlan {
                    VStack(spacing: 8) {
                        Text("No plan items yet")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.82))
                        Text("Click New plan to describe your application. The coding agent will create Goals, Pages, and Tasks.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.46))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                }

                wireLayer
                nodeLayer

                if viewModel.isGeneratingPlan {
                    generationOverlay
                }

                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let error = viewModel.planImplementation.error {
                                Text(error)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(red: 254 / 255, green: 202 / 255, blue: 202 / 255))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(Color(red: 127 / 255, green: 29 / 255, blue: 29 / 255).opacity(0.75))
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            Text(planHint)
                                .font(.system(size: 10))
                                .foregroundStyle(Color.white.opacity(0.48))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Capsule())
                        }
                        Spacer()
                        zoomControls
                    }
                    .padding(12)
                }
            }
            .coordinateSpace(name: "planCanvas")
            .simultaneousGesture(zoomGesture)
            .transaction { $0.animation = nil }
            .clipped()
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    mousePosition.location = location
                    if connectingFromId != nil { updateConnectionPointer(location) }
                case .ended:
                    mousePosition.location = nil
                }
            }
            .onExitCommand { cancelConnection() }
            .onChange(of: proxy.size) { _, size in canvasSize = size }
            .onChange(of: isBusy) { _, busy in
                if busy { cancelConnection() }
            }
            .onAppear {
                canvasSize = proxy.size
                if !viewModel.planCanvas.nodes.isEmpty {
                    fitPlan(in: proxy.size)
                }
            }
        }
        .background(
            RadialGradient(
                colors: [planCyan.opacity(0.06), Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255)],
                center: UnitPoint(x: 0.18, y: 0.12),
                startRadius: 0,
                endRadius: 720
            )
        )
    }

    private var wireLayer: some View {
        ZStack {
            ForEach(viewModel.planCanvas.wires) { wire in
                if let from = viewModel.planCanvas.nodes.first(where: { $0.id == wire.from }),
                   let to = viewModel.planCanvas.nodes.first(where: { $0.id == wire.to }) {
                    let path = wirePath(
                        start: geometry.output(of: displayedNode(from)),
                        end: geometry.input(of: displayedNode(to))
                    )
                    path.stroke(
                        selectedWireId == wire.id ? planCyan : Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255).opacity(0.55),
                        style: StrokeStyle(lineWidth: selectedWireId == wire.id ? 2.5 : 2)
                    )
                    .allowsHitTesting(false)
                    path.stroke(Color.clear, style: StrokeStyle(lineWidth: 16))
                        .contentShape(path.strokedPath(StrokeStyle(lineWidth: 16)))
                        .onTapGesture {
                            selectedWireId = wire.id
                            selectedNodeId = nil
                            cancelConnection()
                        }
                }
            }
            if let source = viewModel.planCanvas.nodes.first(where: { $0.id == connectingFromId }),
               let pointer = connectionPointer {
                let target = viewModel.planCanvas.nodes.first { $0.id == connectionTargetId }
                wirePath(
                    start: geometry.output(of: displayedNode(source)),
                    end: target.map { geometry.input(of: displayedNode($0)) } ?? pointer
                )
                .stroke(planCyan, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .allowsHitTesting(false)
            }
        }
    }

    private var nodeLayer: some View {
        ZStack {
            ForEach(viewModel.planCanvas.nodes) { node in
                PlanNodeCard(
                    node: node,
                    status: ProjectPlanLogic.derivedStatus(
                        nodeId: node.id,
                        canvas: viewModel.planCanvas,
                        statuses: viewModel.planImplementation.statuses
                    ),
                    isSelected: selectedNodeId == node.id,
                    isConnecting: connectingFromId == node.id,
                    isConnectionTarget: connectionTargetId == node.id,
                    hasIncoming: viewModel.planCanvas.wires.contains { $0.to == node.id },
                    hasOutgoing: viewModel.planCanvas.wires.contains { $0.from == node.id },
                    isBusy: isBusy,
                    onSelect: {
                        if let source = connectingFromId, source != node.id {
                            finishConnection(to: node.id)
                        } else {
                            selectedNodeId = node.id
                            selectedWireId = nil
                        }
                    },
                    onMove: { translation, finished in
                        if draggedNode == nil { cancelConnection() }
                        let position = geometry.movedOrigin(of: node, translation: translation)
                        var updated = node
                        updated.x = position.x
                        updated.y = position.y
                        if finished {
                            viewModel.updatePlanNode(updated)
                            draggedNode = nil
                        } else {
                            draggedNode = updated
                        }
                        selectedNodeId = node.id
                        selectedWireId = nil
                    },
                    onUpdate: { title, subtitle in
                        var updated = node
                        updated.title = title
                        updated.subtitle = subtitle
                        viewModel.updatePlanNode(updated)
                    },
                    onInput: { finishConnection(to: node.id) },
                    onOutputDrag: { point in
                        guard !isBusy else { return }
                        connectingFromId = node.id
                        selectedNodeId = node.id
                        selectedWireId = nil
                        updateConnectionPointer(point)
                    },
                    onOutputEnd: { point, didDrag in
                        updateConnectionPointer(point)
                        if didDrag {
                            if let target = connectionTargetId { finishConnection(to: target) }
                            else { cancelConnection() }
                        }
                    },
                    onRun: { Task { await viewModel.runPlanItem(node.id) } },
                    onDelete: {
                        viewModel.deletePlanNode(node.id)
                        selectedNodeId = nil
                        cancelConnection()
                    }
                )
                .scaleEffect(scale)
                .position(geometry.center(of: displayedNode(node)))
                .zIndex(draggedNode?.id == node.id || selectedNodeId == node.id ? 1 : 0)
            }
        }
    }

    private func displayedNode(_ node: ProjectPlanNode) -> ProjectPlanNode {
        if let draggedNode, draggedNode.id == node.id { return draggedNode }
        return node
    }

    private func updateConnectionPointer(_ point: CGPoint) {
        connectionPointer = point
        connectionTargetId = geometry.connectionTarget(
            at: point, excluding: connectingFromId, nodes: viewModel.planCanvas.nodes
        )
    }

    private func finishConnection(to target: String) {
        guard !isBusy, let source = connectingFromId, source != target else { return }
        viewModel.connectPlanNodes(from: source, to: target)
        cancelConnection()
    }

    private func cancelConnection() {
        connectingFromId = nil
        connectionPointer = nil
        connectionTargetId = nil
    }

    private var generationOverlay: some View {
        ZStack {
            Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.82)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(planCyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(generationTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("The coding agent is creating Goals, Pages, and Tasks.")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                }
                ForEach(viewModel.planGenerationSteps.suffix(5)) { step in
                    HStack(spacing: 8) {
                        Image(systemName: step.status == "done" ? "checkmark.circle.fill" : "circle.dotted")
                            .foregroundStyle(step.status == "done" ? Color.green : planCyan)
                        Text(step.label)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.74))
                            .lineLimit(1)
                    }
                }
                if let error = viewModel.planGenerationError {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.red.opacity(0.9))
                }
            }
            .padding(20)
            .frame(width: 460, alignment: .leading)
            .background(Color(red: 17 / 255, green: 17 / 255, blue: 20 / 255))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(planCyan.opacity(0.22), lineWidth: 1)
            }
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            planIconButton("minus") { zoom(to: scale - 0.1, around: currentZoomAnchor) }
            Text("\(Int(scale * 100))%")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.55))
                .frame(width: 42)
            planIconButton("plus") { zoom(to: scale + 0.1, around: currentZoomAnchor) }
        }
        .padding(4)
        .background(Color.black.opacity(0.55))
        .clipShape(Capsule())
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("planCanvas"))
            .onChanged { value in
                if panOrigin == nil { panOrigin = viewport }
                guard let origin = panOrigin else { return }
                viewport = CGSize(
                    width: origin.width + value.translation.width,
                    height: origin.height + value.translation.height
                )
            }
            .onEnded { _ in panOrigin = nil }
    }

    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { amount in
                guard !viewModel.isPlanDraftOpen, !viewModel.isGeneratingPlan else { return }
                if zoomOrigin == nil {
                    zoomOrigin = scale
                    zoomAnchor = currentZoomAnchor
                }
                zoom(to: (zoomOrigin ?? scale) * amount, around: zoomAnchor ?? currentZoomAnchor)
            }
            .onEnded { _ in
                zoomOrigin = nil
                zoomAnchor = nil
            }
    }

    private var currentZoomAnchor: CGPoint {
        mousePosition.location ?? CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
    }

    private func zoom(to requestedScale: Double, around anchor: CGPoint) {
        let next = geometry.zoomed(to: requestedScale, around: anchor)
        viewport = next.viewport
        scale = next.scale
    }

    private func wirePath(start: CGPoint, end: CGPoint) -> Path {
        let dx = max(abs(end.x - start.x) * 0.48, 64 * scale)
        var path = Path()
        path.move(to: start)
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x + dx, y: start.y),
            control2: CGPoint(x: end.x - dx, y: end.y)
        )
        return path
    }

    private func fitPlan(in requestedSize: CGSize? = nil) {
        let size = requestedSize ?? canvasSize
        guard !viewModel.planCanvas.nodes.isEmpty else {
            viewport = CGSize(width: 56, height: 48)
            scale = 0.92
            return
        }
        let minX = viewModel.planCanvas.nodes.map(\.x).min() ?? 0
        let minY = viewModel.planCanvas.nodes.map(\.y).min() ?? 0
        let maxX = (viewModel.planCanvas.nodes.map(\.x).max() ?? 0) + nodeSize.width
        let maxY = (viewModel.planCanvas.nodes.map(\.y).max() ?? 0) + nodeSize.height
        let contentWidth = max(maxX - minX, 1)
        let contentHeight = max(maxY - minY, 1)
        let widthScale = (size.width - 100) / contentWidth
        let heightScale = (size.height - 100) / contentHeight
        let nextScale = min(1.15, max(0.45, min(widthScale, heightScale)))
        scale = nextScale
        let offsetX = (size.width - contentWidth * nextScale) / 2 - minX * nextScale
        let offsetY = (size.height - contentHeight * nextScale) / 2 - minY * nextScale
        viewport = CGSize(width: offsetX, height: offsetY)
    }

    private func deleteSelection() {
        cancelConnection()
        if let selectedNodeId {
            viewModel.deletePlanNode(selectedNodeId)
            self.selectedNodeId = nil
        } else if let selectedWireId {
            viewModel.deletePlanWire(selectedWireId)
            self.selectedWireId = nil
        }
    }

    private var planHint: String {
        if viewModel.planImplementation.isImplementing {
            return "Implementing \(viewModel.planImplementation.current) of \(viewModel.planImplementation.total)."
        }
        if connectingFromId != nil {
            return "Drop on another item or click its input dot · Esc to cancel"
        }
        return "Play implements an item · Drag headers to move · Drag from a right dot to another item"
    }

    private var generationTitle: String {
        switch viewModel.planGenerationPhase {
        case "working": "Building your plan"
        case "summarizing": "Finishing the plan"
        case "loading-plan": "Loading the plan"
        default: "Starting the coding agent"
        }
    }

    private func icon(for kind: ProjectPlanNodeKind) -> String {
        switch kind {
        case .goal: "target"
        case .page: "rectangle.on.rectangle"
        case .task: "checkmark.square"
        }
    }

    private func color(for kind: ProjectPlanNodeKind) -> Color {
        switch kind {
        case .goal: Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255)
        case .page: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)
        case .task: Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
        }
    }

    private var planCyan: Color {
        Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
    }

    private func planIconButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.82))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
        }
        .buttonStyle(WorkspaceButtonStyle())
    }
}

// Tracking the pointer must not redraw every card on each mouse movement.
private final class PlanCanvasMousePosition {
    var location: CGPoint?
}

private struct PlanNodeCard: View {
    let node: ProjectPlanNode
    let status: ProjectPlanRunStatus
    let isSelected: Bool
    let isConnecting: Bool
    let isConnectionTarget: Bool
    let hasIncoming: Bool
    let hasOutgoing: Bool
    let isBusy: Bool
    let onSelect: () -> Void
    let onMove: (CGSize, Bool) -> Void
    let onUpdate: (String, String) -> Void
    let onInput: () -> Void
    let onOutputDrag: (CGPoint) -> Void
    let onOutputEnd: (CGPoint, Bool) -> Void
    let onRun: () -> Void
    let onDelete: () -> Void


    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(node.kind.label, systemImage: kindIcon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(kindColor)
                    .textCase(.uppercase)
                if status == .queued || status == .running {
                    Text(status == .queued ? "Queued" : "Running")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                Spacer()
                Button(action: onRun) {
                    Image(systemName: runIcon)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(runColor)
                        .frame(width: 23, height: 23)
                        .background(runColor.opacity(0.14))
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(runColor.opacity(0.45), lineWidth: 1) }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(isBusy)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("planCanvas"))
                    .onChanged { value in
                        onMove(value.translation, false)
                    }
                    .onEnded { value in
                        onMove(value.translation, true)
                    }
            )

            if isSelected {
                TextField(
                    "Title",
                    text: Binding(
                        get: { node.title },
                        set: { onUpdate($0, node.subtitle) }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
                TextField(
                    "Add details…",
                    text: Binding(
                        get: { node.subtitle },
                        set: { onUpdate(node.title, $0) }
                    ),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.66))
                .lineLimit(2)
            } else {
                Text(node.title.isEmpty ? "Untitled" : node.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
                Text(node.subtitle.isEmpty ? "Add details…" : node.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 228, height: 112, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [kindColor.opacity(0.15), Color(red: 16 / 255, green: 16 / 255, blue: 18 / 255).opacity(0.98)],
                        startPoint: .top,
                        endPoint: UnitPoint(x: 0.5, y: 0.5)
                    )
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 1.6 : 1)
        }
        .shadow(color: status == .running ? planCyan.opacity(0.28) : Color.black.opacity(0.32), radius: 14, y: 8)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: onSelect)
        // Keep the entire connection target inside the card's layout bounds.
        .padding(.horizontal, 14)
        .overlay(alignment: .leading) {
            Button(action: onInput) {
                port(filled: hasIncoming || isConnectionTarget)
            }
            .buttonStyle(WorkspaceButtonStyle(minimumSize: 28, cornerRadius: 14))
            .disabled(isBusy)
            .help("Connect from another item's right dot")
            .accessibilityLabel("Input for \(node.title)")
        }
        .overlay(alignment: .trailing) {
            port(filled: hasOutgoing || isConnecting)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("planCanvas"))
                        .onChanged { value in onOutputDrag(value.location) }
                        .onEnded { value in
                            let didDrag = hypot(value.translation.width, value.translation.height) > 3
                            onOutputEnd(value.location, didDrag)
                        },
                    including: isBusy ? .none : .all
                )
                .help("Drag to another item, or click then choose an input")
                .accessibilityLabel("Output for \(node.title)")
                .accessibilityAddTraits(.isButton)
        }
        .contextMenu {
            Button("Implement", action: onRun).disabled(isBusy)
            Divider()
            Button("Delete", role: .destructive, action: onDelete).disabled(isBusy)
        }
    }

    private func port(filled: Bool) -> some View {
        Circle()
            .fill(filled ? kindColor.opacity(0.72) : Color(red: 11 / 255, green: 11 / 255, blue: 13 / 255))
            .frame(width: 12, height: 12)
            .overlay { Circle().strokeBorder(kindColor.opacity(0.9), lineWidth: 2) }
            .shadow(color: filled ? kindColor.opacity(0.55) : .clear, radius: 5)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }

    private var kindIcon: String {
        switch node.kind {
        case .goal: "target"
        case .page: "rectangle.on.rectangle"
        case .task: "checkmark.square"
        }
    }

    private var kindColor: Color {
        switch node.kind {
        case .goal: Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255)
        case .page: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)
        case .task: Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
        }
    }

    private var planCyan: Color {
        Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
    }

    private var borderColor: Color {
        switch status {
        case .running: planCyan.opacity(0.88)
        case .queued: Color.yellow.opacity(0.48)
        case .done: Color.green.opacity(0.48)
        case .error: Color.red.opacity(0.58)
        case .idle: kindColor.opacity(isSelected || isConnecting || isConnectionTarget ? 0.88 : 0.36)
        }
    }

    private var runIcon: String {
        switch status {
        case .running: "progress.indicator"
        case .done: "checkmark"
        case .error: "exclamationmark"
        default: "play.fill"
        }
    }

    private var runColor: Color {
        switch status {
        case .running: planCyan
        case .done: .green
        case .error: .red
        default: kindColor
        }
    }
}

private struct WorkspaceProjectPlanDraftOverlay: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    var bounds: CGSize

    var body: some View {
        let inset: CGFloat = 20
        let panelWidth = min(896, max(640, bounds.width - inset * 2))
        let panelHeight = min(640, max(480, bounds.height - inset * 2))

        ZStack {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(0.72)
            }
            .frame(width: bounds.width, height: bounds.height)
            .contentShape(Rectangle())
            .onTapGesture {
                if !viewModel.isGeneratingPlan { viewModel.isPlanDraftOpen = false }
            }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.badge.plus")
                        .foregroundStyle(planCyan)
                    Text("New plan")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                    Text("· \(viewModel.displayProjectName)")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.45))
                    Spacer()
                    Button {
                        viewModel.savePlanDraft("")
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(PlanDraftIconButtonStyle())
                    .disabled(viewModel.planDraft.isEmpty || viewModel.isGeneratingPlan)
                    Button {
                        viewModel.isPlanDraftOpen = false
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(PlanDraftIconButtonStyle())
                    .disabled(viewModel.isGeneratingPlan)
                }
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255))

                VStack(alignment: .leading, spacing: 12) {
                    if viewModel.isGeneratingPlan {
                        Spacer()
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small).tint(planCyan)
                                Text("Generating plan…")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            ForEach(viewModel.planGenerationSteps.suffix(7)) { step in
                                Label(
                                    step.label,
                                    systemImage: step.status == "done" ? "checkmark.circle.fill" : "circle.dotted"
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.68))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Spacer()
                    } else {
                        Text("Describe the application you want to build. The coding agent will turn it into Goals, Pages, and Tasks.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.52))
                            .fixedSize(horizontal: false, vertical: true)
                        TextEditor(
                            text: Binding(
                                get: { viewModel.planDraft },
                                set: { viewModel.savePlanDraft($0) }
                            )
                        )
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Color.white.opacity(0.03))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                        }
                    }
                    if let error = viewModel.planGenerationError {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 254 / 255, green: 202 / 255, blue: 202 / 255))
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack {
                    Text(viewModel.isGeneratingPlan ? "Watch the coding agent work in real time" : wordCount)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.42))
                    Spacer()
                    Button("Close") { viewModel.isPlanDraftOpen = false }
                        .buttonStyle(PlanDraftSecondaryButtonStyle())
                        .disabled(viewModel.isGeneratingPlan)
                    Button {
                        Task { await viewModel.generateProjectPlan() }
                    } label: {
                        HStack(spacing: 6) {
                            if viewModel.isGeneratingPlan {
                                ProgressView().controlSize(.mini).tint(.white)
                            }
                            Text(viewModel.isGeneratingPlan ? "Generating plan…" : "Generate plan")
                        }
                    }
                    .buttonStyle(PlanDraftPrimaryButtonStyle())
                    .disabled(
                        viewModel.planDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || viewModel.isGeneratingPlan
                    )
                }
                .padding(.horizontal, 16)
                .frame(height: 58)
                .background(Color(red: 12 / 255, green: 12 / 255, blue: 14 / 255))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                }
            }
            .frame(width: panelWidth, height: panelHeight)
            .background(Color(red: 11 / 255, green: 11 / 255, blue: 13 / 255))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.62), radius: 40, y: 22)
        }
        .frame(width: bounds.width, height: bounds.height)
    }

    private var wordCount: String {
        let count = viewModel.planDraft.split(whereSeparator: \.isWhitespace).count
        return count == 0 ? "Write your application idea here" : "\(count) words · Saved"
    }

    private var planCyan: Color {
        Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
    }
}

private struct PlanDotBackground: View {
    var body: some View {
        Canvas { context, size in
            let color = Color.white.opacity(0.08)
            for x in stride(from: 0.0, through: size.width, by: 22) {
                for y in stride(from: 0.0, through: size.height, by: 22) {
                    context.fill(
                        Path(ellipseIn: CGRect(x: x, y: y, width: 1.3, height: 1.3)),
                        with: .color(color)
                    )
                }
            }
        }
    }
}

private struct PlanCapsuleButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(configuration.isPressed ? .white : tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(tint.opacity(configuration.isPressed ? 0.25 : 0.12))
            .clipShape(Capsule())
            .overlay { Capsule().strokeBorder(tint.opacity(0.38), lineWidth: 1) }
            .opacity(configuration.isPressed ? 0.82 : 1)
            .workspaceButtonFeedback(isPressed: configuration.isPressed, cornerRadius: 17)
    }
}

private struct PlanDraftIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.82))
            .frame(width: 34, height: 34)
            .background(Color.white.opacity(configuration.isPressed ? 0.1 : 0.04))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
            .workspaceButtonFeedback(isPressed: configuration.isPressed, cornerRadius: 6)
    }
}

private struct PlanDraftSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.82))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 34)
            .background(Color.white.opacity(configuration.isPressed ? 0.1 : 0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
            .workspaceButtonFeedback(isPressed: configuration.isPressed, cornerRadius: 8)
    }
}

private struct PlanDraftPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(red: 236 / 255, green: 254 / 255, blue: 255 / 255))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 34)
            .background(Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255).opacity(configuration.isPressed ? 0.28 : 0.16))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255).opacity(0.4), lineWidth: 1)
            }
            .workspaceButtonFeedback(isPressed: configuration.isPressed, cornerRadius: 8)
    }
}
