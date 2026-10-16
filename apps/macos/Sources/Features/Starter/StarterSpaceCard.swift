import AppKit
import SwiftUI

struct StarterSpaceCard: View {
    let space: Space
    let onOpen: (Int) -> Void

    @State private var isHovering = false

    var body: some View {
        Button {
            onOpen(space.id)
        } label: {
            VStack(spacing: 0) {
                spaceImage
                    .frame(maxWidth: .infinity)
                    .aspectRatio(16 / 8, contentMode: .fit)
                    .background(
                        ZStack {
                            RadialGradient(
                                colors: [StarterTheme.violet.opacity(0.15), .clear],
                                center: .top,
                                startRadius: 0,
                                endRadius: 180
                            )
                            Color.white.opacity(0.02)
                        }
                    )
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(Color.white.opacity(0.06))
                            .frame(height: 1)
                    }

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(space.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                            Text(projectCountLabel)
                                .font(.system(size: 11.5))
                        }
                        .foregroundStyle(StarterTheme.subtleText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "arrow.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isHovering ? StarterTheme.purpleSoft : Color.white.opacity(0.48))
                        .frame(width: 32, height: 32)
                        .background(
                            Circle()
                                .fill(isHovering ? StarterTheme.violet.opacity(0.16) : Color.white.opacity(0.035))
                        )
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    isHovering ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.38) : StarterTheme.cardBorder,
                                    lineWidth: 1
                                )
                        }
                        .offset(x: isHovering ? 2 : 0)
                }
                .padding(.horizontal, 15)
                .padding(.top, 14)
                .padding(.bottom, 16)
            }
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(StarterTheme.cardBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: isHovering
                                        ? [StarterTheme.violet.opacity(0.12), Color.white.opacity(0.02)]
                                        : [Color.white.opacity(0.045), Color.white.opacity(0.015)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isHovering ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.42) : StarterTheme.cardBorder,
                        lineWidth: 1
                    )
            }
            .shadow(color: .black.opacity(isHovering ? 0.3 : 0.18), radius: isHovering ? 22 : 12, y: isHovering ? 18 : 12)
            .offset(y: isHovering ? -3 : 0)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.2), value: isHovering)
    }

    @ViewBuilder
    private var spaceImage: some View {
        if let imagePath = space.imagePath,
           FileManager.default.fileExists(atPath: imagePath),
           let nsImage = NSImage(contentsOfFile: imagePath) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .padding(8)
        } else {
            Image(systemName: "square.3.layers.3d")
                .font(.system(size: 36))
                .foregroundStyle(StarterTheme.purpleSoft.opacity(0.65))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var projectCountLabel: String {
        space.projectCount == 1 ? "1 project" : "\(space.projectCount) projects"
    }
}
