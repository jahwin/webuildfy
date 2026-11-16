import IOKit.pwr_mgt
import SwiftUI

struct ContentRoot: View {
    @State private var appState = AppState()
    @AppStorage("mobileCatalogAddress") private var mobileCatalogAddress = "ws://127.0.0.1:3000"
    @AppStorage("mobileCatalogSharingEnabled") private var mobileCatalogSharingEnabled = false

    @AppStorage("mobileCatalogKeepAwake") private var mobileCatalogKeepAwake = false
    @State private var idleSleepAssertion: IOPMAssertionID?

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
        .onChange(of: shouldKeepMacAwake, initial: true) { _, enabled in
            updateIdleSleepAssertion(enabled: enabled)
        }
        .onDisappear { updateIdleSleepAssertion(enabled: false) }
        .onChange(of: appState.route) { previous, current in
            guard let request = appState.mobilePreview.request,
                  previous == .projectTalk(projectId: request.projectId),
                  current != previous else { return }
            Task { await appState.mobilePreview.end(id: request.id, detail: "The project closed on the Mac.") }
        }
        .task {
            DatabaseBootstrap.run(into: appState)
            guard mobileCatalogSharingEnabled, case .ready(let path) = appState.databaseStatus else { return }
            do {
                if let token = try SettingsKeyValueStore.readValue(
                    databaseURL: URL(fileURLWithPath: path), key: AppState.mobilePairingTokenKey
                ), let connection = MobileCatalogConnection(address: mobileCatalogAddress, token: token) {
                    appState.mobileCatalogPairingToken = token
                    appState.mobileCatalogStatus = "Connecting…"
                    appState.mobileCatalogConnection = connection
                } else {
                    appState.mobileCatalogStatus = "Check your server URL and saved pairing token to resume sharing."
                }
            } catch {
                appState.mobileCatalogStatus = "Couldn’t load the saved pairing token."
            }
        }
    }

    private var shouldKeepMacAwake: Bool {
        mobileCatalogKeepAwake && appState.mobileCatalogConnection != nil
    }

    private func updateIdleSleepAssertion(enabled: Bool) {
        if enabled {
            guard idleSleepAssertion == nil else { return }
            var assertionID: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Webuildfy iPhone remote access" as CFString,
                &assertionID
            )
            if result == kIOReturnSuccess {
                idleSleepAssertion = assertionID
            }
        } else if let assertionID = idleSleepAssertion {
            IOPMAssertionRelease(assertionID)
            idleSleepAssertion = nil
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
                ProjectsPageView(spaceId: spaceId).id(spaceId)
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
