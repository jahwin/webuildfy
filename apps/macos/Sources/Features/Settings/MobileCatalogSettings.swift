import AppKit
import SwiftUI

struct MobileCatalogSettings: View {
    @Environment(AppState.self) private var appState
    @AppStorage("mobileCatalogAddress") private var address = "ws://127.0.0.1:3000"
    @AppStorage("mobileCatalogSharingEnabled") private var sharingEnabled = false
    @State private var copied = false
    @State private var storageError: String?

    private var databaseURL: URL? {
        guard case .ready(let path) = appState.databaseStatus else { return nil }
        return URL(fileURLWithPath: path)
    }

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
                    guard let connection, saveToken(token) else { return }
                    appState.mobileCatalogStatus = "Connecting…"
                    appState.mobileCatalogConnection = connection
                    sharingEnabled = true
                }
                .disabled(connection == nil)
            } else {
                HStack {
                    copyButton
                    Button("Disconnect") {
                        sharingEnabled = false
                        appState.mobileCatalogConnection = nil
                        appState.mobileCatalogStatus = "Not connected"
                    }
                }
            }

            Text(appState.mobileCatalogStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let storageError {
                Text(storageError).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.top, 16)
        .onChange(of: token) { _, _ in copied = false }
        .task(id: databaseURL) {
            guard let databaseURL, token.isEmpty else { return }
            do {
                appState.mobileCatalogPairingToken = try SettingsKeyValueStore.readValue(
                    databaseURL: databaseURL, key: AppState.mobilePairingTokenKey
                ) ?? ""
                storageError = nil
            } catch {
                storageError = "Couldn’t load the saved pairing token."
            }
        }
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
        let generated = (0..<32).map { _ in
            String(format: "%02x", UInt8.random(in: .min ... .max, using: &random))
        }.joined()
        if saveToken(generated) { appState.mobileCatalogPairingToken = generated }
    }

    private func saveToken(_ value: String) -> Bool {
        guard let databaseURL else {
            storageError = "Wait for the settings database before saving the pairing token."
            return false
        }
        do {
            try SettingsKeyValueStore.writeValue(databaseURL: databaseURL, key: AppState.mobilePairingTokenKey, value: value)
            storageError = nil
            return true
        } catch {
            storageError = "Couldn’t save the pairing token."
            return false
        }
    }
}
