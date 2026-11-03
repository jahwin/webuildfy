import SwiftUI
import UIKit

@main
struct WebuildfyRemoteApp: App {
    @UIApplicationDelegateAdaptor(RemoteAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            LaunchView()
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
final class RemoteAppDelegate: NSObject, UIApplicationDelegate {
    private static var orientation: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientation
    }

    static func rotate(to orientation: UIInterfaceOrientationMask) {
        Self.orientation = orientation
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.keyWindow != nil }) else { return }

        var controller = scene.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
    }
}

private struct LaunchView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var brandVisible = false
    @State private var launchFinished = false

    var body: some View {
        ZStack {
            RemoteTheme.background.ignoresSafeArea()

            if launchFinished {
                CatalogHome()
                    .transition(.opacity)
            } else {
                VStack(spacing: 14) {
                    Image("BrandMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 104, height: 104)
                        .scaleEffect(brandVisible || reduceMotion ? 1 : 0.88)
                        .accessibilityHidden(true)
                    Text("Webuildfy")
                        .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                .foregroundStyle(RemoteTheme.foreground)
                .opacity(brandVisible || reduceMotion ? 1 : 0)
                .offset(y: brandVisible || reduceMotion ? 0 : 12)
                .padding(24)
                .transition(.opacity)
            }
        }
        .task {
            guard !launchFinished else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.65)) {
                brandVisible = true
            }
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 650 : 1250))
            } catch {
                return
            }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                launchFinished = true
            }
        }
    }
}

// Colors from the macOS StarterTheme.
enum RemoteTheme {
    static let background = Color(white: 5 / 255)
    static let panel = Color(white: 10 / 255)
    static let foreground = Color(white: 245 / 255)
    static let muted = Color.white.opacity(0.52)
    static let border = Color.white.opacity(0.08)
    static let violet = Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255)
    static let purpleSoft = Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255)
}

extension View {
    func workspaceRibbon(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(RemoteTheme.panel, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }

    func remotePanel(radius: CGFloat = 14) -> some View {
        background(RemoteTheme.panel, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(RemoteTheme.border)
                    .allowsHitTesting(false)
            }
    }
}
