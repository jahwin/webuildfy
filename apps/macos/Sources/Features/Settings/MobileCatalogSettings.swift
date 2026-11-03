import AppKit
import SwiftUI

struct MobileCatalogSettings: View {
    @Environment(AppState.self) private var appState
    @AppStorage("mobileCatalogAddress") private var address = "ws://127.0.0.1:3000"
    @State private var copied = false

    private var token: String {
        appState.mobileCatalogPairingToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var connection: MobileCatalogConnection? {
        MobileCatalogConnection(address: address, token: token)
    }

    var body: some View {
        @Bindable var appState = appState

        VStack(alignment: .leading, spacing: 12) {
            SettingsSubsectionHeader(title: "iPhone Connection")
            Text("Use the same pairing token on your Mac and iPhone to share your catalog.")
                .foregroundStyle(.secondary)
            Text("While sharing is on, the paired iPhone can open and close projects, control coding tasks, and use your saved Voice AI credentials.")
                .foregroundStyle(.secondary)

            if appState.mobileCatalogConnection == nil {
                TextField("Server URL", text: $address)
                SecureField("Pairing token", text: $appState.mobileCatalogPairingToken)
                HStack {
                    Button("Generate Token", action: generateToken)
                    copyButton
                }
                Button("Share Catalog") {
                    appState.mobileCatalogStatus = "Connecting…"
                    appState.mobileCatalogConnection = connection
                }
                .disabled(connection == nil)
            } else {
                HStack {
                    copyButton
                    Button("Disconnect") {
                        appState.mobileCatalogConnection = nil
                        appState.mobileCatalogStatus = "Not connected"
                    }
                }
            }

            Text(appState.mobileCatalogStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 16)
        .onChange(of: token) { _, _ in copied = false }
    }

    private var copyButton: some View {
        Button {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            copied = pasteboard.setString(token, forType: .string)
        } label: {
            Label(copied ? "Copied" : "Copy Token", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .disabled(token.count < 32)
    }

    private func generateToken() {
        var random = SystemRandomNumberGenerator()
        appState.mobileCatalogPairingToken = (0..<32).map { _ in
            String(format: "%02x", UInt8.random(in: .min ... .max, using: &random))
        }.joined()
    }
}
