import CryptoKit
import Foundation
import WebKit

enum WorkspacePreviewWebsiteDataStore {
    /// Stable namespace for UUID v5 profile identifiers (RFC 4122).
    private static let profileNamespace = UUID(uuidString: "A7B4C2E1-3F08-5D9A-9E2B-1C4D6F807192")!

    static func profileIdentifier(for projectId: Int) -> UUID {
        uuidV5(namespace: profileNamespace, name: "com.webuildfy.preview-profile.\(projectId)")
    }

    static func dataStore(for projectId: Int) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: profileIdentifier(for: projectId))
    }

    private static func uuidV5(namespace: UUID, name: String) -> UUID {
        var namespaceBytes = namespace.uuid
        var data = Data(bytes: &namespaceBytes, count: 16)
        data.append(contentsOf: name.utf8)

        let digest = Insecure.SHA1.hash(data: data)
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80

        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3],
                bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11],
                bytes[12], bytes[13], bytes[14], bytes[15]
            )
        )
    }
}
