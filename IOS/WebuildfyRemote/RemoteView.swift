import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct RemoteSpace: Identifiable, Hashable, Decodable {
    let id: String
    let name: String
    let projects: [RemoteProject]
    var thumbnail: Data? = nil
}

struct RemoteProject: Identifiable, Hashable, Decodable {
    let id: String
    let name: String
    var thumbnail: Data? = nil
    var sampleAgentRun: AgentRun? = nil
    var lastCodingResult: CodingResult? = nil

    private enum CodingKeys: String, CodingKey { case id, name, thumbnail }
}

struct RemoteView: View {
    let spaces: [RemoteSpace]
    var emptyMessage = "No spaces available."
    var previewConnection: RemotePreviewConnection? = nil
    var onConnection: (() -> Void)? = nil

    enum Route: Hashable {
        case space(String)
        case project(spaceID: String, projectID: String)
    }

    var body: some View {
        NavigationStack {
            SpaceList(spaces: spaces, emptyMessage: emptyMessage)
                .toolbar {
                    if let onConnection {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: onConnection) {
                                Label("Mac Connection", systemImage: "desktopcomputer")
                            }
                        }
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .space(let id):
                        if let space = spaces.first(where: { $0.id == id }) {
                            ProjectList(space: space)
                        } else {
                            unavailable
                        }
                    case .project(let spaceID, let projectID):
                        if let project = spaces.first(where: { $0.id == spaceID })?
                            .projects.first(where: { $0.id == projectID }) {
                            ProjectWorkspace(project: project, previewConnection: previewConnection)
                        } else {
                            unavailable
                        }
                    }
                }
        }
        .preferredColorScheme(.dark)
        .tint(RemoteTheme.purpleSoft)
        .foregroundStyle(RemoteTheme.foreground)
    }

    private var unavailable: some View {
        ContentUnavailableView("Catalog item unavailable", systemImage: "folder",
                               description: Text(emptyMessage))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RemoteTheme.background)
    }
}

private struct SpaceList: View {
    let spaces: [RemoteSpace]
    let emptyMessage: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if spaces.isEmpty {
                ContentUnavailableView(
                    "No spaces available",
                    systemImage: "square.3.layers.3d",
                    description: Text(emptyMessage)
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 260 : 150), spacing: 12)], spacing: 12) {
                        ForEach(spaces) { space in
                            NavigationLink(value: RemoteView.Route.space(space.id)) {
                                spaceCard(space)
                            }
                            .buttonStyle(SpaceCardButtonStyle())
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RemoteTheme.background)
        .workspaceRibbon("Spaces")
    }

    private func spaceCard(_ space: RemoteSpace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        Group {
                            if let image = catalogImage(space.thumbnail) {
                                image.resizable().scaledToFit()
                                    .padding(8)
                            } else {
                                ZStack {
                                    RadialGradient(colors: [RemoteTheme.violet.opacity(0.24), .clear],
                                                   center: .top, startRadius: 0, endRadius: 130)
                                    Color.white.opacity(0.035)
                                    Image(systemName: "square.3.layers.3d")
                                        .font(.system(size: 30))
                                        .foregroundStyle(RemoteTheme.purpleSoft.opacity(0.75))
                                }
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
                .accessibilityHidden(true)

            Divider()

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(space.name).font(.headline)
                    Label {
                        Text(space.projects.count == 1 ? "1 project" : "\(space.projects.count) projects")
                    } icon: {
                        Image(systemName: "folder")
                    }
                    .font(.caption)
                    .foregroundStyle(RemoteTheme.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(RemoteTheme.muted)
                    .accessibilityHidden(true)
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .remotePanel()
        .accessibilityElement(children: .combine)
    }
}

private struct SpaceCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(RemoteTheme.purpleSoft.opacity(configuration.isPressed ? 0.35 : 0))
            }
    }
}

private struct ProjectList: View {
    let space: RemoteSpace

    var body: some View {
        Group {
            if space.projects.isEmpty {
                ContentUnavailableView(
                    "No projects in \(space.name)",
                    systemImage: "folder"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        Text(space.name)
                            .font(.subheadline)
                            .foregroundStyle(RemoteTheme.muted)
                            .padding(.bottom, 2)
                        ForEach(space.projects) { project in
                            NavigationLink(value: RemoteView.Route.project(spaceID: space.id, projectID: project.id)) {
                                projectRow(project)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RemoteTheme.background)
        .workspaceRibbon("Projects")
    }

    private func projectRow(_ project: RemoteProject) -> some View {
        HStack(spacing: 12) {
            Group {
                if let image = catalogImage(project.thumbnail) {
                    image.resizable().scaledToFit()
                } else {
                    Text(project.name.prefix(1).uppercased())
                        .font(.headline)
                        .foregroundStyle(RemoteTheme.purpleSoft)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RemoteTheme.violet.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
            Text(project.name).font(.headline)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(RemoteTheme.muted)
                .accessibilityHidden(true)
        }
        .padding(12)
        .remotePanel()
    }
}

private func catalogImage(_ data: Data?) -> Image? {
    guard let data, data.count <= 24 * 1024,
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          let type = CGImageSourceGetType(source) as String?,
          type == UTType.png.identifier || type == UTType.jpeg.identifier else { return nil }

    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 384
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return Image(decorative: image, scale: 1)
}

extension RemoteSpace {
    static let sampleCatalog = [
        RemoteSpace(id: "development", name: "Development", projects: [
            RemoteProject(
                id: "webuildfy",
                name: "Webuildfy",
                sampleAgentRun: .sample,
                lastCodingResult: .sample
            ),
            RemoteProject(id: "api", name: "Platform API"),
            RemoteProject(id: "components", name: "Component Library")
        ]),
        RemoteSpace(id: "design", name: "Design Studio", projects: [
            RemoteProject(id: "design-system", name: "Design System"),
            RemoteProject(id: "website", name: "Marketing Site")
        ]),
        RemoteSpace(id: "personal", name: "Personal", projects: [
            RemoteProject(id: "notes", name: "Field Notes")
        ]),
        RemoteSpace(id: "experiments", name: "Experiments", projects: [
            RemoteProject(id: "voice", name: "Voice Prototype"),
            RemoteProject(id: "preview", name: "Preview Lab")
        ])
    ]
}

#Preview("Browse spaces and projects") {
    RemoteView(spaces: RemoteSpace.sampleCatalog)
}
