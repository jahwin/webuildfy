import AppKit
import SwiftUI

@main
struct WebuildfyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentRoot()
        }
        .defaultSize(
            width: AppConfiguration.defaultWindowSize.width,
            height: AppConfiguration.defaultWindowSize.height
        )
        .windowStyle(.hiddenTitleBar)
    }
}
