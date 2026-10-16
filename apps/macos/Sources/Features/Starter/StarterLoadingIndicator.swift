import SwiftUI

struct StarterLoadingIndicator: View {
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255))
                    .frame(width: 6.4, height: 6.4)
                    .offset(y: pulsing ? -2.4 : 2.4)
                    .opacity(pulsing ? 1 : 0.25)
                    .animation(
                        .easeInOut(duration: 0.9)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.15),
                        value: pulsing
                    )
            }
        }
        .frame(minHeight: 192)
        .accessibilityLabel("Loading spaces")
        .onAppear {
            pulsing = true
        }
    }
}
