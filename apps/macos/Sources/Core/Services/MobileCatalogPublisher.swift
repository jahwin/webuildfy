import CryptoKit
import Foundation

struct MobileCatalogConnection: Equatable {
    let endpoint: URL
    let roomKey: String
    let voiceKey: Data

    init?(address: String, token: String) {
        guard let endpoint = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = endpoint.host,
              endpoint.scheme == "wss" || (endpoint.scheme == "ws" && ["127.0.0.1", "localhost"].contains(host)),
              endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil,
              endpoint.path.isEmpty || endpoint.path == "/",
              token.count >= 32 else { return nil }
        self.endpoint = endpoint.appendingPathComponent("catalog/mac")
        // Both clients derive the same room key without sending the pairing token.
        roomKey = SHA256.hash(data: Data("webuildfy.catalog.v1:\(token)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        voiceKey = Data(SHA256.hash(data: Data("webuildfy.voice.v1:\(token)".utf8)))
    }

    @MainActor
    func publish(databaseURL: URL, onStatus: @MainActor (String) -> Void) async {
        while !Task.isCancelled {
            onStatus("Connecting…")
            var request = URLRequest(url: endpoint, timeoutInterval: 15)
            request.setValue("Bearer \(roomKey)", forHTTPHeaderField: "Authorization")
            let socket = URLSession.shared.webSocketTask(with: request)
            socket.maximumMessageSize = 1024
            socket.resume()

            do {
                try await withTaskCancellationHandler {
                    var lastSnapshot: Data?
                    var supportsKeepalive = false
                    while !Task.isCancelled {
                        let data = try await Self.snapshot(databaseURL: databaseURL)
                        try Task.checkCancellation()
                        let message = supportsKeepalive && data == lastSnapshot
                            ? "{\"type\":\"catalog-unchanged\"}"
                            : String(decoding: data, as: UTF8.self)
                        try await socket.send(.string(message))
                        guard case .string(let reply) = try await socket.receive(),
                              reply == "{\"type\":\"accepted\"}" || reply == "{\"type\":\"accepted\",\"keepalive\":true}" else {
                            throw URLError(.cannotParseResponse)
                        }
                        supportsKeepalive = reply == "{\"type\":\"accepted\",\"keepalive\":true}"
                        lastSnapshot = data
                        try Task.checkCancellation()
                        onStatus("Sharing spaces and projects")
                        try await Task.sleep(for: .seconds(3))
                    }
                } onCancel: {
                    socket.cancel(with: .goingAway, reason: nil)
                }
            } catch {
                if !Task.isCancelled { onStatus("Connection lost. Retrying…") }
            }

            socket.cancel(with: .goingAway, reason: nil)
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private struct Snapshot: Encodable {
        struct SpaceEntry: Encodable {
            let id: String
            let name: String
            var thumbnail: Data?
            var projects: [ProjectEntry]
        }

        struct ProjectEntry: Encodable {
            let id: String
            let name: String
            var thumbnail: Data?
        }

        let type = "catalog"
        let keepalive = true
        let spaces: [SpaceEntry]
    }

    private static func snapshot(databaseURL: URL) async throws -> Data {
        try await Task.detached(priority: .utility) {
            let spaces = try SpaceStore.fetchAll(databaseURL: databaseURL)
            let projects = try ProjectStore.fetchAll(databaseURL: databaseURL, backfillTypes: false)
            let grouped = Dictionary(grouping: projects.compactMap { project in
                project.spaceId.map { (spaceID: $0, project: project) }
            }, by: \.spaceID)
            // Reserve space for names and JSON overhead under the relay's 1 MiB limit.
            var remainingImageBytes = 600 * 1024
            func thumbnail(at path: String?, isCover: Bool) -> Data? {
                guard remainingImageBytes > 0,
                      let data = MobileCatalogThumbnail.data(at: path, isCover: isCover),
                      data.count <= remainingImageBytes else { return nil }
                remainingImageBytes -= data.count
                return data
            }

            let entries = spaces.map { space in
                let assigned = grouped[space.id, default: []].map(\.project)
                return Snapshot.SpaceEntry(
                    id: String(space.id),
                    name: space.name,
                    thumbnail: thumbnail(at: space.imagePath, isCover: true),
                    projects: ProjectDisplayLogic.displayProjects(assigned).map { project in
                        let name = ProjectDisplayLogic.displayName(for: project)
                        return Snapshot.ProjectEntry(
                            id: String(project.id),
                            name: name == project.path ? URL(fileURLWithPath: project.path).lastPathComponent : name,
                            thumbnail: thumbnail(at: project.emblemImagePath, isCover: false)
                        )
                    }
                )
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(Snapshot(spaces: entries))
            if data.count <= 1024 * 1024 { return data }

            // A catalog with unusually long metadata still syncs without images.
            let textOnly = entries.map { entry in
                var entry = entry
                entry.thumbnail = nil
                entry.projects = entry.projects.map { project in
                    var project = project
                    project.thumbnail = nil
                    return project
                }
                return entry
            }
            return try encoder.encode(Snapshot(spaces: textOnly))
        }.value
    }
}
