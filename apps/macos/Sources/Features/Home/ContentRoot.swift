import SwiftUI

struct ContentRoot: View {
    @State private var appState = AppState()

    var body: some View {
        GeometryReader { geometry in
            let topInset = geometry.safeAreaInsets.top

            routeContent
                .frame(
                    width: geometry.size.width,
                    height: geometry.size.height + topInset
                )
                .offset(y: -topInset)
                .background {
                    MacWindowConfigurator()
                }
        }
        .ignoresSafeArea()
        .environment(appState)
        .task {
            DatabaseBootstrap.run(into: appState)
        }
    }

    @ViewBuilder
    private var routeContent: some View {
        Group {
            switch appState.route {
            case .starter:
                StarterPageView()
            case .projects(let spaceId):
                ProjectsPageView(spaceId: spaceId)
            case .spaces:
                SpacesPageView()
            case .settings:
                SettingsPageView()
            case .projectTalk(let projectId):
                ProjectWorkspacePageView(projectId: projectId)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
