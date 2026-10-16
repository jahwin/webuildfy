import SwiftUI

enum Theme {
    static let accent = Color.accentColor

    static let heroGradient = LinearGradient(
        colors: [
            Color(nsColor: .controlBackgroundColor),
            Color(nsColor: .windowBackgroundColor),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct PrimaryLabel: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            .multilineTextAlignment(.center)
    }
}

struct SubtitleLabel: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }
}
