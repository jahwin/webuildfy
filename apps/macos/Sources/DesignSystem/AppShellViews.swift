import AppKit
import SwiftUI

enum AppNavItem: String, CaseIterable, Identifiable {
    case projects
    case spaces
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .projects: "Projects"
        case .spaces: "Spaces"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .projects: "folder"
        case .spaces: "square.3.layers.3d"
        case .settings: "gearshape"
        }
    }
}

struct AppSidebarView<Footer: View>: View {
    @Environment(AppState.self) private var appState
    let activeItem: AppNavItem
    @ViewBuilder var footer: () -> Footer

    private var activeSpaceID: Int? {
        guard case .projects(let spaceId) = appState.route else { return nil }
        return spaceId
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            ZStack {
                LinearGradient(
                    colors: [StarterTheme.violet.opacity(0.06), .clear],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.22)
                )
                Color(red: 7 / 255, green: 7 / 255, blue: 7 / 255)
            }

            VStack(spacing: 0) {
                AppSidebarBrandView()
                    .padding(.top, WindowChromeMetrics.sidebarBrandTopInset)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)

                ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: 4) {
                            ForEach(AppNavItem.allCases) { item in
                                AppSidebarNavLink(
                                    label: item.label,
                                    isActive: activeItem == item
                                ) {
                                    Image(systemName: item.systemImage)
                                        .font(.system(size: 13, weight: .medium))
                                        .frame(width: 16)
                                } action: {
                                    switch item {
                                    case .projects: appState.returnToProjects()
                                    case .spaces: appState.navigate(to: .spaces)
                                    case .settings: appState.navigate(to: .settings)
                                    }
                                }
                            }
                        }

                        if !appState.recentSpaces.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Divider().padding(.bottom, 8)

                                Text("Recent spaces")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.55))
                                    .padding(.horizontal, 12)
                                    .accessibilityAddTraits(.isHeader)

                                ForEach(appState.recentSpaces) { space in
                                    AppSidebarNavLink(
                                        label: space.name,
                                        subtitle: space.projectCount == 1 ? "1 project" : "\(space.projectCount) projects",
                                        isActive: activeSpaceID == space.id
                                    ) {
                                        recentSpaceIcon(for: space)
                                    } action: {
                                        appState.navigate(to: .projects(spaceId: space.id))
                                    }
                                    .help(space.name)
                                }
                            }
                            .padding(.top, 12)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }

                footer()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)
        }
        .frame(width: 264)
        .frame(maxHeight: .infinity)
    }

    private func recentSpaceIcon(for space: Space) -> some View {
        Group {
            if let path = space.imagePath, let image = NSImage(contentsOfFile: path), image.isValid {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: AppNavItem.spaces.systemImage)
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .frame(width: 24, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct AppSidebarBrandView: View {
    var body: some View {
        VStack(spacing: 12) {
            AppIconView(size: 64, cornerRadius: 16)

            VStack(spacing: 3) {
                Text("WeBuildfy")
                    .font(.system(size: 16, weight: .bold))
                    .kerning(0.96)
                    .textCase(.uppercase)
                    .foregroundStyle(StarterTheme.foreground)

                Text("Your project workspace")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct AppSidebarNavLink<Icon: View>: View {
    let label: String
    var subtitle: String? = nil
    let isActive: Bool
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon()
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                }

                Spacer(minLength: 0)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .padding(.vertical, subtitle == nil ? 10 : 6)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(backgroundColor)
                    .overlay {
                        if isActive {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.22), lineWidth: 1)
                        }
                    }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .onHover { isHovering = $0 }
    }

    private var foregroundColor: Color {
        if isActive { return Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) }
        if isHovering { return StarterTheme.foreground }
        return Color.white.opacity(0.62)
    }

    private var backgroundColor: Color {
        if isActive { return StarterTheme.violet.opacity(isHovering ? 0.28 : 0.18) }
        if isHovering { return Color.white.opacity(0.05) }
        return .clear
    }
}

struct AppPageShellHeader<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: () -> Actions

    init(title: String, @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.title = title
        self.actions = actions
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))

            Spacer(minLength: 0)

            actions()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .center)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
        }
    }
}

struct AppPageIconButton: View {
    let systemImage: String
    var isLoading = false
    var isDisabled = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.white.opacity(0.72))
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            .frame(width: 36, height: 36)
            .foregroundStyle(isHovering ? Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) : Color.white.opacity(0.72))
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHovering ? StarterTheme.violet.opacity(0.12) : Color.white.opacity(0.04))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isHovering ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.42) : Color.white.opacity(0.1),
                                lineWidth: 1
                            )
                    }
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isLoading)
        .opacity(isDisabled ? 0.65 : 1)
        .onHover { isHovering = $0 }
    }
}

struct ProjectsErrorBannerView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 14))
            .foregroundStyle(StarterTheme.errorText)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(StarterTheme.errorBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(StarterTheme.errorBorder, lineWidth: 1)
                    }
            )
    }
}

struct ProjectsLoadingStateView: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Loading projects...")
                .font(.system(size: 14))
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, minHeight: 160)
    }
}

struct SpacesSidebarCreateButton: View {
    var isCreating: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isCreating {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text("Create Space")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [StarterTheme.violet.opacity(0.92), StarterTheme.indigo.opacity(0.88)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(isHovering ? 0.55 : 0.35), lineWidth: 1)
                    }
            }
            .shadow(color: StarterTheme.violet.opacity(isHovering ? 0.55 : 0.35), radius: 12, y: 6)
            .offset(y: isHovering ? -1 : 0)
        }
        .buttonStyle(.plain)
        .disabled(isCreating)
        .opacity(isCreating ? 0.7 : 1)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovering)
    }
}
