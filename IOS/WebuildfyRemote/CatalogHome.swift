import CryptoKit
import SwiftUI

struct CatalogHome: View {
    private static let disconnected = "Tap Mac Connection to enter your server URL and pairing token."

    @AppStorage("catalogServerAddress") private var address = CatalogHome.defaultAddress
    @Environment(\.scenePhase) private var scenePhase
    @State private var restored = false
    @State private var settingsError: String?
    @State private var token = ""
    @State private var connection: Connection?
    @State private var spaces: [RemoteSpace] = []
    @State private var status = CatalogHome.disconnected
    @State private var showsConnection = false

    var body: some View {
        RemoteView(spaces: spaces, emptyMessage: status, previewConnection: connection?.preview) {
            showsConnection = true
        }
        .sheet(isPresented: $showsConnection) {
            NavigationStack {
                Form {
                    if connection == nil {
                        TextField("Server URL", text: $address)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        SecureField("Pairing token", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Connect", action: saveConnection)
                        .disabled(draftConnection == nil)
                        Text("Enter the same pairing token as on your Mac.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(Self.addressHelp)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        LabeledContent("Server", value: connection?.address ?? "")
                        Button("Forget Connection", role: .destructive, action: forgetConnection)
                    }
                    if let settingsError {
                        Text(settingsError).foregroundStyle(.red)
                    }
                    Text(status).foregroundStyle(.secondary)
                }
                .navigationTitle("Mac Connection")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsConnection = false }
                    }
                }
            }
        }
        .task {
            restoreConnection()
        }
        .task(id: scenePhase == .active ? connection : nil) {
            guard scenePhase == .active, let connection else { return }
            await receive(connection)
        }
    }

    private static var defaultAddress: String {
#if targetEnvironment(simulator)
        "ws://127.0.0.1:3000"
#else
        ""
#endif
    }

    private static var addressHelp: String {
#if targetEnvironment(simulator)
        "Use ws://127.0.0.1:3000 when the relay is running on this Mac."
#else
        "Enter the reachable wss:// address of your relay. A localhost address points to this iPhone."
#endif
    }

    private func restoreConnection() {
        guard !restored else { return }
        restored = true
        do {
            guard let data = try CatalogKeychain.load() else { return }
            connection = try JSONDecoder().decode(Connection.self, from: data)
        } catch {
            status = "Couldn’t restore the saved connection. Open Mac Connection to set it up again."
        }
    }

    private func saveConnection() {
        guard let draftConnection else { return }
        do {
            try CatalogKeychain.save(JSONEncoder().encode(draftConnection))
            settingsError = nil
            connection = draftConnection
            token = ""
            showsConnection = false
        } catch {
            settingsError = "Couldn’t save the connection to this iPhone. Try again."
        }
    }

    private func forgetConnection() {
        do {
            try CatalogKeychain.remove()
            settingsError = nil
            connection = nil
            spaces = []
            status = Self.disconnected
        } catch {
            settingsError = "Couldn’t remove the saved connection. Try again."
        }
    }

    private var draftConnection: Connection? {
        Connection(address: address, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func receive(_ connection: Connection) async {
        while !Task.isCancelled {
            status = "Connecting to the server…"
            var request = URLRequest(url: connection.endpoint, timeoutInterval: 15)
            request.setValue("Bearer \(connection.roomKey)", forHTTPHeaderField: "Authorization")
            let socket = URLSession.shared.webSocketTask(with: request)
            socket.maximumMessageSize = 1024 * 1024
            socket.resume()

            do {
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        guard case .string(let payload) = try await socket.receive() else {
                            throw URLError(.cannotParseResponse)
                        }
                        let message = try JSONDecoder().decode(Message.self, from: Data(payload.utf8))
                        try Task.checkCancellation()
                        switch message.type {
                        case .waiting:
                            spaces = []
                            status = "Relay connected. On your Mac, click Share Catalog and check that both devices use the same pairing token."
                        case .catalog:
                            guard let catalog = message.spaces else { throw URLError(.cannotParseResponse) }
                            spaces = catalog
                            status = catalog.isEmpty ? "Your Mac has no spaces yet." : "Connected to your Mac"
                        }
                    }
                } onCancel: {
                    socket.cancel(with: .goingAway, reason: nil)
                }
            } catch {
                if !Task.isCancelled {
                    spaces = []
                    status = "Can’t reach the catalog relay at \(connection.address). Check that it’s running and reachable from this device. Retrying…"
                }
            }
            socket.cancel(with: .goingAway, reason: nil)
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private struct Message: Decodable {
        enum Kind: String, Decodable { case waiting, catalog }

        let type: Kind
        let spaces: [RemoteSpace]?
    }

    private struct Connection: Codable, Equatable {
        let address: String
        let endpoint: URL
        let roomKey: String
        var voiceKey: Data? = nil

        var preview: RemotePreviewConnection {
            RemotePreviewConnection(
                endpoint: endpoint.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("preview/iphone"),
                roomKey: roomKey,
                voiceKey: voiceKey
            )
        }

        init?(address: String, token: String) {
            guard let endpoint = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let host = endpoint.host,
                  endpoint.scheme == "wss" || (endpoint.scheme == "ws" && ["127.0.0.1", "localhost"].contains(host)),
                  endpoint.user == nil, endpoint.password == nil,
                  endpoint.query == nil, endpoint.fragment == nil,
                  endpoint.path.isEmpty || endpoint.path == "/",
                  token.count >= 32 else { return nil }
#if !targetEnvironment(simulator)
            guard endpoint.scheme == "wss", !["127.0.0.1", "localhost", "::1"].contains(host) else { return nil }
#endif
            self.address = endpoint.absoluteString
            self.endpoint = endpoint.appendingPathComponent("catalog/iphone")
            // Both clients derive the same room key without sending the pairing token.
            roomKey = SHA256.hash(data: Data("webuildfy.catalog.v1:\(token)".utf8))
                .map { String(format: "%02x", $0) }.joined()
            voiceKey = Data(SHA256.hash(data: Data("webuildfy.voice.v1:\(token)".utf8)))
        }
    }
}
