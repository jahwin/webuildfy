import AppKit
import SwiftUI

enum WorkspaceVisualHandoffPhase: Equatable {
    case framing
    case captured
    case attaching
}

struct WorkspaceVisualHandoffState: Equatable {
    var phase: WorkspaceVisualHandoffPhase
    var current: Int
    var total: Int
    var tabLabel: String
    var thumbnailJPEG: Data? = nil
    var crop: CGRect? = nil
    var sourceTabID: String? = nil
}

struct WorkspaceVisualHandoffAnchors: PreferenceKey {
    struct Value {
        var preview: Anchor<CGRect>?
        var panel: Anchor<CGRect>?
    }

    static let defaultValue = Value()

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.preview = next.preview ?? value.preview
        value.panel = next.panel ?? value.panel
    }
}

/// Same preview handoff as the Electron app: scan, flash, then fly the shot into the coding agent.
struct WorkspaceVisualHandoffOverlay: View {
    var state: WorkspaceVisualHandoffState
    /// Panel bounds in this overlay's own top-left coordinate space.
    var targetFrame: CGRect
    var previewFrame: CGRect

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let crop = state.crop {
                    let selection = CGRect(
                        x: previewFrame.minX + crop.minX * previewFrame.width,
                        y: previewFrame.minY + crop.minY * previewFrame.height,
                        width: crop.width * previewFrame.width,
                        height: crop.height * previewFrame.height
                    )
                    VisualCropHandoff(state: state, selection: selection, targetFrame: targetFrame, size: proxy.size)
                } else {
                    switch state.phase {
                    case .framing, .captured:
                        VisualFramingLayer(state: state, size: proxy.size)
                    case .attaching:
                        VisualAttachingLayer(state: state, size: proxy.size, targetFrame: targetFrame)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

private struct VisualCropHandoff: View {
    let state: WorkspaceVisualHandoffState
    let selection: CGRect
    let targetFrame: CGRect
    let size: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if state.phase == .attaching, !reduceMotion,
           let jpeg = state.thumbnailJPEG, let image = NSImage(data: jpeg) {
            VisualCropFlight(image: image, selection: selection, targetFrame: targetFrame, size: size)
        } else if state.phase == .framing {
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(VisualMotion.violetSoft, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .frame(width: selection.width, height: selection.height)
                .position(x: selection.midX, y: selection.midY)
        }
    }
}

private struct VisualCropFlight: View {
    let image: NSImage
    let selection: CGRect
    let targetFrame: CGRect
    let size: CGSize

    @State private var started = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let seconds = max(0, timeline.date.timeIntervalSince(started))
            let lift = VisualMotion.ease(seconds / 0.13, 0.2, 0.8, 0.2, 1)
            let flight = VisualMotion.ease((seconds - 0.13) / 0.48, 0.35, 0, 0.35, 1)
            let landing = min(1, max(0, (seconds - 0.57) / 0.16))
            let target = targetFrame.isEmpty ? VisualMotion.flightTarget(in: size, panel: .zero)
                : CGPoint(x: targetFrame.midX, y: targetFrame.midY)
            let destinationScale = min(1, 42 / max(1, selection.width, selection.height))
            let scale = 1 + 0.035 * lift + (destinationScale - 1.035) * flight
            let arc = min(52, size.height * 0.08) * sin(.pi * flight)
            let cardX = selection.midX + (target.x - selection.midX) * flight
            let cardY = selection.midY + (target.y - selection.midY) * flight - 8 * lift * (1 - flight) - arc

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(.black.opacity(0.26 * lift * (1 - flight)))
                    .frame(width: selection.width, height: selection.height)
                    .position(x: selection.midX, y: selection.midY)

                Image(nsImage: image)
                    .resizable()
                    .frame(width: selection.width, height: selection.height)
                    .clipShape(RoundedRectangle(cornerRadius: 2 + 4 * lift))
                    .overlay {
                        RoundedRectangle(cornerRadius: 2 + 4 * lift)
                            .strokeBorder(VisualMotion.violetSoft.opacity(0.9), lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.55 * lift), radius: 12 * lift, y: 8 * lift)
                    .scaleEffect(scale)
                    .position(x: cardX, y: cardY)
                    .opacity(1 - landing)
            }
            .frame(width: size.width, height: size.height)
        }
        .accessibilityHidden(true)
    }
}

private struct VisualFramingLayer: View {
    var state: WorkspaceVisualHandoffState
    var size: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 60.0)) { timeline in
            let elapsed = reduceMotion ? 10.0 : timeline.date.timeIntervalSince(started)
            ZStack {
                VisualVignette(elapsed: elapsed)
                VisualCorners()
                if state.phase == .framing {
                    VisualScanline(elapsed: elapsed, size: size)
                }
                if state.phase == .captured {
                    Color.white
                        .opacity(VisualMotion.flashOpacity(elapsed: elapsed))
                        .allowsHitTesting(false)
                }
                VisualStatusPill(
                    icon: state.phase == .captured ? "checkmark" : "camera",
                    title: state.phase == .captured
                        ? "Captured \(state.current) of \(state.total)"
                        : "Scanning \(state.current) of \(state.total)",
                    detail: state.tabLabel,
                    accent: VisualMotion.violetSoft
                )
                .frame(maxWidth: max(0, size.width - 160))
                .position(x: size.width / 2, y: 32)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

private struct VisualAttachingLayer: View {
    var state: WorkspaceVisualHandoffState
    var size: CGSize
    var targetFrame: CGRect

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 60.0)) { timeline in
            let elapsed = reduceMotion ? 10.0 : timeline.date.timeIntervalSince(started)
            let origin = CGPoint(x: size.width / 2, y: size.height * 0.52)
            let target = VisualMotion.flightTarget(in: size, panel: targetFrame)
            let delta = CGPoint(x: target.x - origin.x, y: target.y - origin.y)
            ZStack {
                VisualTransferBeam(elapsed: elapsed, origin: origin, delta: delta)
                VisualTransferCard(
                    elapsed: elapsed,
                    origin: origin,
                    delta: delta,
                    thumbnailJPEG: state.thumbnailJPEG,
                    size: size
                )
                VisualStatusPill(
                    icon: "sparkles",
                    title: "Attaching \(state.total) preview\(state.total == 1 ? "" : "s") to the coding agent",
                    detail: nil,
                    accent: VisualMotion.cyan
                )
                .frame(maxWidth: max(0, size.width - 48))
                .position(x: size.width / 2, y: max(32, size.height - 35))
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

private struct VisualVignette: View {
    var elapsed: TimeInterval

    var body: some View {
        ZStack {
            RadialGradient(
                colors: [
                    Color.clear,
                    Color(red: 6 / 255, green: 8 / 255, blue: 18 / 255).opacity(0.42),
                ],
                center: .center,
                startRadius: 80,
                endRadius: 640
            )
            LinearGradient(
                colors: [
                    Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.08),
                    Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255).opacity(0.06),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .opacity(VisualMotion.vignetteOpacity(elapsed: elapsed))
        .allowsHitTesting(false)
    }
}

private struct VisualCorners: View {
    var body: some View {
        VStack {
            HStack {
                mark(.topLeft)
                Spacer(minLength: 0)
                mark(.topRight)
            }
            Spacer(minLength: 0)
            HStack {
                mark(.bottomLeft)
                Spacer(minLength: 0)
                mark(.bottomRight)
            }
        }
        .padding(20)
        .allowsHitTesting(false)
    }

    private func mark(_ kind: VisualCorner.Kind) -> some View {
        VisualCorner(kind: kind)
            .stroke(
                VisualMotion.violetSoft.opacity(0.95),
                style: StrokeStyle(lineWidth: 2, lineCap: .square, lineJoin: .miter)
            )
            .frame(width: 52, height: 52)
            .shadow(color: VisualMotion.violet.opacity(0.8), radius: 4)
    }
}

private struct VisualCorner: Shape {
    enum Kind {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    var kind: Kind

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch kind {
        case .topLeft:
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        case .topRight:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        case .bottomLeft:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        case .bottomRight:
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        return path
    }
}

private struct VisualScanline: View {
    var elapsed: TimeInterval
    var size: CGSize

    var body: some View {
        let travel = max(0, size.height - 32)
        let y = VisualMotion.ease(min(1, elapsed / 1.1), 0.4, 0, 0.2, 1) * travel
        let width = max(0, size.width - 32)
        Capsule()
            .fill(
                LinearGradient(
                    colors: [
                        Color.clear,
                        VisualMotion.violetSoft,
                        VisualMotion.cyan,
                        VisualMotion.violetSoft,
                        Color.clear,
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: width, height: 3)
            .shadow(color: VisualMotion.cyan.opacity(0.95), radius: 6)
            .shadow(color: VisualMotion.violet.opacity(0.5), radius: 14, y: 8)
            .position(x: size.width / 2, y: max(2, y))
            .allowsHitTesting(false)
    }
}

private struct VisualStatusPill: View {
    var icon: String
    var title: String
    var detail: String?
    var accent: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255))
                .lineLimit(1)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Color(red: 10 / 255, green: 10 / 255, blue: 18 / 255).opacity(0.8), in: Capsule())
        .overlay {
            Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.35), radius: 15, y: 8)
        .shadow(color: VisualMotion.violet.opacity(0.18), radius: 12)
    }
}

private struct VisualTransferBeam: View {
    var elapsed: TimeInterval
    var origin: CGPoint
    var delta: CGPoint

    var body: some View {
        let distance = max(1, hypot(delta.x, delta.y))
        let angle = atan2(delta.y, delta.x)
        ZStack {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [VisualMotion.cyan.opacity(0), VisualMotion.cyan.opacity(0.8)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: distance, height: 2)
                .shadow(color: VisualMotion.cyan.opacity(0.7), radius: 8)
                .offset(x: distance / 2)
        }
        .frame(width: 0, height: 0)
        .rotationEffect(.radians(angle))
        .position(origin)
        .opacity(VisualMotion.beamOpacity(elapsed: elapsed))
        .allowsHitTesting(false)
    }
}

private struct VisualTransferCard: View {
    var elapsed: TimeInterval
    var origin: CGPoint
    var delta: CGPoint
    var thumbnailJPEG: Data?
    var size: CGSize

    var body: some View {
        let progress = min(1, max(0, elapsed / 0.88))
        let eased = VisualMotion.ease(progress, 0.16, 1, 0.3, 1)
        let cardWidth = min(128, max(80, size.width * 0.12))
        let cardHeight = cardWidth * 10 / 16
        cardImage
            .frame(width: cardWidth, height: cardHeight)
            .background(Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(VisualMotion.violetSoft.opacity(0.75), lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(0.5), radius: 16, y: 12)
            .shadow(color: VisualMotion.violet.opacity(0.45), radius: 10)
            .scaleEffect(1.05 + (0.2 - 1.05) * eased)
            .rotationEffect(.degrees(-2 + 10 * eased))
            .position(x: origin.x + delta.x * eased, y: origin.y + delta.y * eased)
            .opacity(VisualMotion.cardOpacity(progress: progress))
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var cardImage: some View {
        if let thumbnailJPEG, let image = NSImage(data: thumbnailJPEG) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)
        }
    }
}

enum VisualMotion {
    static let cropFlightDuration: Duration = .milliseconds(740)
    static let violet = Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255)
    static let violetSoft = Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255)
    static let cyan = Color(red: 103 / 255, green: 232 / 255, blue: 249 / 255)

    static func vignetteOpacity(elapsed: TimeInterval) -> Double {
        let cycle = elapsed.truncatingRemainder(dividingBy: 1.4)
        let half = cycle < 0.7 ? cycle / 0.7 : (1.4 - cycle) / 0.7
        let eased = half * half * (3 - 2 * half)
        return 0.68 + 0.32 * eased
    }

    static func flashOpacity(elapsed: TimeInterval) -> Double {
        let t = min(1, max(0, elapsed / 0.36))
        let remain = 1 - t
        return 0.8 * remain * remain
    }

    static func beamOpacity(elapsed: TimeInterval) -> Double {
        let t = min(1, max(0, elapsed / 0.9))
        if t < 0.15 { return 0 }
        if t < 0.45 {
            return easeOut((t - 0.15) / 0.30)
        }
        return 1 - easeOut((t - 0.45) / 0.55)
    }

    static func cardOpacity(progress: Double) -> Double {
        if progress <= 0.18 {
            return ease(progress / 0.18, 0.16, 1, 0.3, 1)
        }
        if progress <= 0.72 {
            let local = (progress - 0.18) / 0.54
            return 1 + (0.95 - 1) * ease(local, 0.16, 1, 0.3, 1)
        }
        let local = (progress - 0.72) / 0.28
        return 0.95 * (1 - ease(local, 0.16, 1, 0.3, 1))
    }

    static func flightTarget(in size: CGSize, panel: CGRect) -> CGPoint {
        if panel.width > 1, panel.height > 1 {
            return CGPoint(x: panel.midX, y: panel.midY)
        }
        let width = min(320, max(220, size.width - 28))
        return CGPoint(x: size.width - 14 - width / 2, y: 92)
    }

    static func ease(_ t: Double, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Double {
        let clamped = min(1, max(0, t))
        var guess = clamped
        for _ in 0..<8 {
            let x = bezier(guess, x1, x2) - clamped
            let dx = bezierDerivative(guess, x1, x2)
            if abs(dx) < 0.000_001 { break }
            guess = min(1, max(0, guess - x / dx))
        }
        return bezier(guess, y1, y2)
    }

    private static func easeOut(_ t: Double) -> Double {
        let clamped = min(1, max(0, t))
        return 1 - (1 - clamped) * (1 - clamped)
    }

    private static func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let ct = 1 - t
        return 3 * ct * ct * t * a + 3 * ct * t * t * b + t * t * t
    }

    private static func bezierDerivative(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let ct = 1 - t
        return 3 * ct * ct * a + 6 * ct * t * (b - a) + 3 * t * t * (1 - b)
    }
}
