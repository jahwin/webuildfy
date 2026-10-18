import AppKit
import SwiftUI

struct ProjectWorkspaceWelcomePreview: View {
    let projectName: String
    let imagePath: String?

    var body: some View {
        ZStack {
            background
            VStack(spacing: 14) {
                Text("Welcome to \(projectName)")
                    .font(.system(size: 46, weight: .regular, design: .serif))
                    .foregroundStyle(Color(red: 28 / 255, green: 27 / 255, blue: 36 / 255))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .shadow(color: Color.white.opacity(0.65), radius: 16, y: 1)

                Text("A quiet space to begin.")
                    .font(.system(size: 18, weight: .regular, design: .serif))
                    .foregroundStyle(Color(red: 72 / 255, green: 66 / 255, blue: 74 / 255).opacity(0.88))
                    .tracking(0.6)
                    .shadow(color: Color.white.opacity(0.45), radius: 8, y: 1)

                Text("Your workspace is ready whenever you are.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Color(red: 90 / 255, green: 84 / 255, blue: 92 / 255).opacity(0.78))
                    .shadow(color: Color.white.opacity(0.4), radius: 8, y: 1)
            }
            .padding(.horizontal, 48)
            .padding(.bottom, 28)
            .frame(maxWidth: 760)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var background: some View {
        if let imagePath,
           FileManager.default.fileExists(atPath: imagePath),
           let nsImage = NSImage(contentsOfFile: imagePath) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFill()
            RadialGradient(
                colors: [
                    Color.white.opacity(0.42),
                    Color.white.opacity(0.12),
                    Color.clear,
                ],
                center: .center,
                startRadius: 20,
                endRadius: 520
            )
        } else {
            PreviewWelcomeDefaultScene()
        }
    }
}

struct PreviewWelcomeDefaultScene: View {
    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.99, green: 0.94, blue: 0.90), location: 0),
                        .init(color: Color(red: 0.98, green: 0.84, blue: 0.72), location: 0.34),
                        .init(color: Color(red: 0.97, green: 0.66, blue: 0.45), location: 0.56),
                        .init(color: Color(red: 0.76, green: 0.66, blue: 0.78), location: 0.72),
                        .init(color: Color(red: 0.64, green: 0.74, blue: 0.84), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 1, green: 0.93, blue: 0.72),
                                Color(red: 1, green: 0.78, blue: 0.46),
                            ],
                            center: .center,
                            startRadius: 4,
                            endRadius: 70
                        )
                    )
                    .frame(width: sunSize(for: size), height: sunSize(for: size))
                    .shadow(color: Color(red: 1, green: 0.72, blue: 0.38).opacity(0.55), radius: 36)
                    .position(x: size.width * 0.68, y: size.height * 0.58)

                mountain(
                    in: size,
                    color: Color(red: 0.78, green: 0.74, blue: 0.84).opacity(0.72),
                    peaks: [
                        (0.0, 0.62), (0.16, 0.50), (0.34, 0.58), (0.52, 0.46),
                        (0.70, 0.55), (0.86, 0.48), (1.0, 0.58),
                    ]
                )
                mountain(
                    in: size,
                    color: Color(red: 0.58, green: 0.60, blue: 0.74).opacity(0.78),
                    peaks: [
                        (0.0, 0.70), (0.18, 0.58), (0.38, 0.66), (0.58, 0.54),
                        (0.78, 0.64), (1.0, 0.60),
                    ]
                )
                mountain(
                    in: size,
                    color: Color(red: 0.42, green: 0.48, blue: 0.60).opacity(0.55),
                    peaks: [
                        (0.0, 0.78), (0.22, 0.68), (0.48, 0.74), (0.74, 0.66), (1.0, 0.76),
                    ]
                )

                foregroundHill(in: size, anchorX: 0, color: Color(red: 0.16, green: 0.28, blue: 0.24))
                foregroundHill(in: size, anchorX: size.width, color: Color(red: 0.14, green: 0.26, blue: 0.22))
            }
        }
    }

    private func sunSize(for size: CGSize) -> CGFloat {
        min(max(min(size.width, size.height) * 0.11, 64), 120)
    }

    private func mountain(in size: CGSize, color: Color, peaks: [(CGFloat, CGFloat)]) -> some View {
        Path { path in
            guard let first = peaks.first else { return }
            path.move(to: CGPoint(x: 0, y: size.height))
            path.addLine(to: point(first, in: size))
            for peak in peaks.dropFirst() {
                path.addLine(to: point(peak, in: size))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
        }
        .fill(color)
    }

    private func foregroundHill(in size: CGSize, anchorX: CGFloat, color: Color) -> some View {
        Ellipse()
            .fill(color.opacity(0.92))
            .frame(width: size.width * 0.42, height: size.height * 0.28)
            .position(x: anchorX, y: size.height * 0.96)
    }

    private func point(_ peak: (CGFloat, CGFloat), in size: CGSize) -> CGPoint {
        CGPoint(x: size.width * peak.0, y: size.height * peak.1)
    }
}
