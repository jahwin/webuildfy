import SwiftUI

struct StarterPageView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isRevealed = false
    @State private var spaces: [Space] = []
    @State private var isLoading = true
    @State private var error: String?

    var body: some View {
        GeometryReader { proxy in
            let motion = reduceMotion ? Animation.linear(duration: 0.01) : nil
            ZStack {
                StarterPageBackground()

                mainContent
                    .opacity(isRevealed ? 1 : 0)
                    .animation(motion ?? StarterTheme.contentFade, value: isRevealed)
                    .allowsHitTesting(isRevealed)

                AppIconView(
                    size: isRevealed ? StarterTheme.brandLogoRevealedSize : StarterTheme.brandLogoIntroSize,
                    cornerRadius: isRevealed ? 16 : 24
                )
                .position(
                    x: proxy.size.width / 2,
                    y: logoCenterY(in: proxy.size.height)
                )
                .animation(motion ?? StarterTheme.logoMove, value: isRevealed)

                brandCopy
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, StarterTheme.brandTopInset + StarterTheme.brandLogoRevealedSize + StarterTheme.brandGap)
                    .opacity(isRevealed ? 1 : 0)
                    .animation(motion ?? StarterTheme.textFade, value: isRevealed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            await revealIfNeeded()
        }
        .task(id: appState.databaseStatus) {
            await loadSpaces()
        }
        .task(id: appState.spacesDataVersion) {
            await loadSpaces()
        }
        .task(id: appState.projectsDataVersion) {
            await loadSpaces()
        }
    }

    /// Centers the large intro logo, then eases that center up to the header. Text is not in this motion.
    private func logoCenterY(in height: CGFloat) -> CGFloat {
        if isRevealed {
            return StarterTheme.brandTopInset + StarterTheme.brandLogoRevealedSize / 2
        }
        return height / 2
    }

    private var brandCopy: some View {
        VStack(spacing: 2) {
            Text("WeBuildfy")
                .font(.system(size: 16, weight: .heavy))
                .kerning(1.28)
                .textCase(.uppercase)
                .foregroundStyle(StarterTheme.foreground)

            Text("Choose where you want to build")
                .font(.system(size: 11))
                .foregroundStyle(StarterTheme.mutedText)
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error {
                    Text(error)
                        .font(.system(size: 13))
                        .foregroundStyle(StarterTheme.errorText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(StarterTheme.errorBackground)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(StarterTheme.errorBorder, lineWidth: 1)
                                }
                        )
                }

                if isLoading {
                    StarterLoadingIndicator()
                        .frame(maxWidth: .infinity)
                } else if !spaces.isEmpty {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 248), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(spaces) { space in
                            StarterSpaceCard(space: space) { spaceId in
                                appState.navigate(to: .projects(spaceId: spaceId))
                            }
                        }
                    }
                    .padding(.bottom, 32)
                } else {
                    emptyState
                }
            }
            .padding(.top, 200)
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 1088)
            .frame(maxWidth: .infinity)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            Image(systemName: "square.3.layers.3d")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(StarterTheme.purpleSoft)
                .frame(width: 48, height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(StarterTheme.violet.opacity(0.1))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.22), lineWidth: 1)
                        }
                )

            Text("Create your first space")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(StarterTheme.foreground)
                .padding(.top, 14)

            Text("Spaces keep related projects together and make your workspace easier to navigate.")
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 416)
                .padding(.top, 7)
                .padding(.bottom, 16)

            Button {
                appState.navigate(to: .spaces)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Manage spaces")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    StarterTheme.violet.opacity(0.92),
                                    StarterTheme.indigo.opacity(0.88),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.35), lineWidth: 1)
                        }
                )
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 256)
        .padding(32)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(StarterTheme.violet.opacity(0.035))
                )
        )
    }

    @MainActor
    private func revealIfNeeded() async {
        guard !isRevealed else { return }
        if reduceMotion {
            isRevealed = true
            return
        }
        try? await Task.sleep(for: .milliseconds(850))
        isRevealed = true
    }

    @MainActor
    private func loadSpaces() async {
        switch appState.databaseStatus {
        case .bootstrapping:
            isLoading = true
            error = nil
        case .failed(let message):
            isLoading = false
            error = message
            spaces = []
        case .ready(let path):
            isLoading = true
            error = nil

            do {
                let databaseURL = URL(fileURLWithPath: path)
                spaces = try SpaceStore.fetchAll(databaseURL: databaseURL)
            } catch {
                self.error = error.localizedDescription
                spaces = []
            }

            isLoading = false
        }
    }
}

#Preview {
    StarterPageView()
        .environment(AppState(databaseStatus: .ready(path: "/tmp/preview.db")))
}
