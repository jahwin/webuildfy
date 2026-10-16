import SwiftUI

struct SpacesFlowPlaceholderView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        StarterFlowPlaceholderView(
            title: "Manage spaces",
            message: "Spaces management will match the Electron `/spaces` screen."
        ) {
            appState.navigate(to: .starter)
        }
    }
}

private struct StarterFlowPlaceholderView: View {
    let title: String
    let message: String
    let onBack: () -> Void

    var body: some View {
        ZStack {
            StarterPageBackground()
            VStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(StarterTheme.foreground)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(StarterTheme.mutedText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button("Back to starter", action: onBack)
                    .buttonStyle(.borderedProminent)
                    .tint(StarterTheme.violet)
                    .padding(.top, 8)
            }
            .padding(32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
