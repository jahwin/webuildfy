import AppKit
import SwiftUI

struct MobileCatalogSettings: View {
    @Environment(AppState.self) private var appState
    @AppStorage("mobileCatalogAddress") private var address = "ws://127.0.0.1:3000"
    @AppStorage("mobileCatalogSharingEnabled") private var sharingEnabled = false
    @AppStorage("mobileCatalogKeepAwake") private var keepAwake = false
    @State private var copied = false
    @State private var storageError: String?
    @State private var iceJSON = "[]"
    @State private var iceStatus: String?
    @State private var showICE = false
    @State private var iceLoaded = false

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
            Toggle("Keep Mac awake for remote access", isOn: $keepAwake)
            Text("While catalog sharing is on, your Mac stays available to your iPhone even when locked. The display can still turn off.")
                .foregroundStyle(.secondary)
            Divider().padding(.vertical, 4)
            SettingsSubsectionHeader(title: "Preview STUN and TURN")
            Text("Enter a JSON list of ICE servers. Save [] to use a direct connection. Changes apply the next time a preview opens.")
                .foregroundStyle(.secondary)
            if showICE {
                TextEditor(text: $iceJSON)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 100, maxHeight: 180)
                    .accessibilityLabel("ICE server JSON")
            }
            HStack {
                Button(showICE ? "Hide Configuration" : "Edit Configuration") { showICE.toggle() }
                Button("Save Preview Servers", action: saveICE)
                    .disabled(!showICE || !iceLoaded)
            }
            if let iceStatus { Text(iceStatus).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.top, 16)
        .onChange(of: token) { _, _ in copied = false }
        .task(id: databaseURL) {
            guard let databaseURL else { return }
            loadICE(databaseURL)
            guard token.isEmpty else { return }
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

    private func loadICE(_ databaseURL: URL) {
        iceLoaded = false
        do {
            if let saved = try MobilePreviewICEServer.savedJSON(databaseURL: databaseURL) {
                iceJSON = saved
            } else {
                let servers = MobilePreviewICEServer.configuredServers(databaseURL: databaseURL)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                iceJSON = String(decoding: try encoder.encode(servers), as: UTF8.self)
                if !servers.isEmpty {
                    try SettingsKeyValueStore.writeValue(
                        databaseURL: databaseURL, key: MobilePreviewICEServer.settingsKey, value: iceJSON
                    )
                }
            }
            iceLoaded = true
            iceStatus = nil
        } catch {
            iceStatus = "Couldn’t load or import the preview servers."
        }
    }

    private func saveICE() {
        guard let databaseURL else { return }
        guard MobilePreviewICEServer.parseList(iceJSON) != nil else {
            iceStatus = "Enter up to eight valid STUN or TURN servers. TURN requires a username and credential."
            return
        }
        do {
            try SettingsKeyValueStore.writeValue(
                databaseURL: databaseURL, key: MobilePreviewICEServer.settingsKey, value: iceJSON
            )
            iceStatus = "Saved. Reopen the preview on iPhone to use the new servers."
        } catch {
            iceStatus = "Couldn’t save the preview servers."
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
