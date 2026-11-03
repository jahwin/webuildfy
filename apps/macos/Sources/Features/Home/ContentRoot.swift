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
        .task(id: mobileCatalogTask) {
            guard let connection = mobileCatalogTask.connection,
                  case .ready(let path) = mobileCatalogTask.database else { return }
            await connection.publish(databaseURL: URL(fileURLWithPath: path)) { status in
                if appState.mobileCatalogConnection == connection {
                    appState.mobileCatalogStatus = status
                }
            }
        }
        .task(id: mobileCatalogTask) {
            guard let connection = mobileCatalogTask.connection,
                  case .ready(let path) = mobileCatalogTask.database else { return }
            await appState.mobilePreview.listen(
                connection: connection,
                databaseURL: URL(fileURLWithPath: path),
                appState: appState
            )
        }
        .onChange(of: appState.route) { previous, current in
            guard let request = appState.mobilePreview.request,
                  previous == .projectTalk(projectId: request.projectId),
                  current != previous else { return }
            Task { await appState.mobilePreview.end(id: request.id, detail: "The project closed on the Mac.") }
        }
        .task {
            DatabaseBootstrap.run(into: appState)
        }
    }

    private struct MobileCatalogTask: Equatable {
        let connection: MobileCatalogConnection?
        let database: AppState.DatabaseStatus
    }

    private var mobileCatalogTask: MobileCatalogTask {
        MobileCatalogTask(connection: appState.mobileCatalogConnection, database: appState.databaseStatus)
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
                ProjectWorkspacePageView(projectId: projectId).id(projectId)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
