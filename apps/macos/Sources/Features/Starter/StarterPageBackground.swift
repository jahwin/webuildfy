import SwiftUI

struct StarterPageBackground: View {
    var body: some View {
        ZStack {
            StarterTheme.background

            RadialGradient(
                colors: [StarterTheme.violet.opacity(0.16), .clear],
                center: UnitPoint(x: 0.5, y: 0.18),
                startRadius: 0,
                endRadius: 480
            )

            RadialGradient(
                colors: [StarterTheme.indigo.opacity(0.08), .clear],
                center: UnitPoint(x: 0.12, y: 0.85),
                startRadius: 0,
                endRadius: 448
            )

            StarterGridOverlay()
        }
        .ignoresSafeArea()
    }
}

private struct StarterGridOverlay: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 40
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += spacing
            }
            var y: CGFloat = 0
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }
            context.stroke(path, with: .color(Color.white.opacity(0.018)), lineWidth: 1)
        }
        .mask {
            LinearGradient(
                colors: [.clear, .black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
    }
}
