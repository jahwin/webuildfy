import SwiftUI

/// Shared by the footer and composer so both show the same voice activity.
struct WorkspaceAgentOrb: View {
    var viewModel: ProjectWorkspaceViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ready: Bool { viewModel.voiceAgentStarted && !viewModel.isVoiceConnecting }
    private var speaking: Bool { ready && viewModel.isAgentSpeaking && !viewModel.isAgentMuted }
    private var status: String {
        if viewModel.isVoiceReconnecting { return "Voice agent is reconnecting" }
        if viewModel.isVoiceConnecting { return "Voice agent is connecting" }
        if !ready { return "Voice agent is off" }
        return speaking ? "Voice agent is speaking" : "Voice agent is ready"
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !viewModel.voiceAgentStarted)) { timeline in
            let time = reduceMotion || !viewModel.voiceAgentStarted ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let level = speaking ? viewModel.agentAudioLevel : 0
            Canvas { context, size in
                WorkspaceOrbDrawing.draw(
                    in: &context, size: size, time: time,
                    ready: ready, speaking: speaking, level: level
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status)
        .help(status)
    }
}

private enum WorkspaceOrbDrawing {
    private struct Node {
        var x: Double
        var y: Double
        var z: Double
    }

    // Same 72-point Fibonacci sphere and three nearest connections as Electron.
    private static let nodes: [Node] = (0..<72).map { index in
        let theta = 2 * Double.pi * Double(index) / ((1 + sqrt(5)) / 2)
        let y = 1 - 2 * Double(index) / 71
        let radius = sqrt(max(0, 1 - y * y))
        return Node(x: radius * cos(theta), y: y, z: radius * sin(theta))
    }
    private static let edges: [(Int, Int)] = {
        var result: [(Int, Int)] = []
        var seen = Set<Int>()
        for i in nodes.indices {
            let neighbors = nodes.indices.filter { $0 != i }.map { j in
                let a = nodes[i], b = nodes[j]
                let distance = pow(a.x - b.x, 2) + pow(a.y - b.y, 2) + pow(a.z - b.z, 2)
                return (index: j, distance: distance)
            }.filter { $0.distance <= 0.72 * 0.72 }.sorted { $0.distance < $1.distance }.prefix(3)
            for neighbor in neighbors {
                let a = min(i, neighbor.index), b = max(i, neighbor.index)
                if seen.insert(a * 72 + b).inserted { result.append((a, b)) }
            }
        }
        return result
    }()

    static func draw(in context: inout GraphicsContext, size: CGSize, time: Double, ready: Bool, speaking: Bool, level: Double) {
        let diameter = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let theme = speaking ? Color(red: 190 / 255, green: 115 / 255, blue: 1)
            : ready ? Color(red: 98 / 255, green: 217 / 255, blue: 1)
            : Color(red: 150 / 255, green: 130 / 255, blue: 1)
        let highlight = speaking ? Color(red: 245 / 255, green: 225 / 255, blue: 1)
            : Color(red: 215 / 255, green: 248 / 255, blue: 1)
        let breath = ready && !speaking ? 1.005 + 0.02 * sin(time * 2 * .pi / 3.6) : 1 + level * 0.055
        let radius = diameter * 0.48 * breath
        let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))

        if speaking {
            // Counter-rotating arcs and three staggered outward ripples.
            for index in 0..<3 {
                let phase = (time / 2.1 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                let rippleRadius = diameter * (0.1 + phase * (0.52 + level * 0.15))
                let ring = Path(ellipseIn: CGRect(x: center.x - rippleRadius, y: center.y - rippleRadius, width: rippleRadius * 2, height: rippleRadius * 2))
                context.stroke(ring, with: .color(theme.opacity((0.32 + level * 0.48) * (1 - phase))), lineWidth: 1)
            }
            for index in 0..<2 {
                let angle = time * 2 * .pi / (index == 0 ? 2.8 : -4.2)
                let orbitRadius = diameter * (index == 0 ? 0.54 : 0.63)
                for offset in [0.0, Double.pi] {
                    var arc = Path()
                    arc.addArc(center: center, radius: orbitRadius, startAngle: .radians(angle + offset), endAngle: .radians(angle + offset + 0.8), clockwise: false)
                    context.stroke(arc, with: .color(highlight.opacity(0.35 + level * 0.5)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
                }
            }
        }

        context.fill(circle, with: .radialGradient(Gradient(colors: [Color(red: 18 / 255, green: 25 / 255, blue: 48 / 255), Color(red: 4 / 255, green: 8 / 255, blue: 18 / 255)]), center: center, startRadius: 0, endRadius: radius))
        context.stroke(circle, with: .color(theme.opacity(speaking ? 0.48 : 0.34)), lineWidth: 1)
        context.clip(to: circle)
        context.fill(circle, with: .conicGradient(Gradient(colors: [.clear, .clear, theme.opacity(0.28), highlight.opacity(0.45), .clear]), center: center, angle: .radians(time * 2 * .pi / (speaking ? 2.4 : 6))))
        context.fill(circle, with: .radialGradient(Gradient(colors: [highlight.opacity(0.5 + level * 0.3), theme.opacity(0.14), .clear]), center: center, startRadius: 0, endRadius: diameter * 0.3))

        let sphereRadius = diameter * 0.34
        let rotation = time * 0.4
        let tilt = 0.35 + sin(time * 0.18) * (0.1 + level * 0.12)
        let pulse = 1 + level * 0.12 * sin(time * 6.5 + sin(time * 0.7))
        let projected = nodes.enumerated().map { index, node -> (point: CGPoint, depth: Double) in
            let x = node.x * cos(rotation) + node.z * sin(rotation)
            let z = -node.x * sin(rotation) + node.z * cos(rotation)
            let y = node.y * cos(tilt) - z * sin(tilt)
            let depth = (node.y * sin(tilt) + z * cos(tilt) + 1) / 2
            let perspective = 0.72 + depth * 0.42
            let vibrationX = sin(time * 24 + Double(index) * 1.7) * level * 1.35
            let vibrationY = cos(time * 28 + Double(index) * 2.1) * level * 1.35
            return (CGPoint(x: center.x + x * sphereRadius * perspective * pulse + vibrationX,
                            y: center.y + y * sphereRadius * perspective * pulse + vibrationY), depth)
        }
        let energy = (ready ? 1.0 : 0.35) * (0.55 + level * 0.45)
        for (a, b) in edges {
            var edge = Path()
            edge.move(to: projected[a].point)
            edge.addLine(to: projected[b].point)
            let depth = (projected[a].depth + projected[b].depth) / 2
            context.stroke(edge, with: .color(theme.opacity(energy * (0.08 + depth * 0.22))), lineWidth: 0.45 + depth * 0.55 + level * 0.35)
        }
        for (index, point) in projected.enumerated() {
            let radius = (0.55 + point.depth * 1.15 + level * 0.45) * diameter / 28
            let dot = Path(ellipseIn: CGRect(x: point.point.x - radius, y: point.point.y - radius, width: radius * 2, height: radius * 2))
            let twinkle = 0.85 + 0.15 * sin(time * (speaking ? 6 : 0.55) + Double(index) * 0.8)
            let color = index % 10 == 0 ? Color.orange : highlight
            context.fill(dot, with: .color(color.opacity(energy * (0.35 + point.depth * 0.65) * twinkle)))
        }
    }
}

/// Inward white rings belong only to the microphone, never the speaker.
struct WorkspaceMicWaves: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                for index in 0..<3 {
                    let phase = (time / 1.45 + Double(index) * 0.48 / 1.45).truncatingRemainder(dividingBy: 1)
                    let eased = 1 - pow(1 - phase, 3)
                    let scale = reduceMotion ? 1.35 : 2.05 - 1.77 * eased
                    let opacity = reduceMotion ? 0.35 : phase < 0.16 ? phase / 0.16 * 0.72 : (1 - phase) / 0.84 * 0.72
                    let radius = 10 * scale
                    let ring = Path(ellipseIn: CGRect(x: size.width / 2 - radius, y: size.height / 2 - radius, width: radius * 2, height: radius * 2))
                    context.stroke(ring, with: .color(.white.opacity(opacity)), lineWidth: 1.5)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
