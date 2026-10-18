import Foundation

struct StoredPreviewTab: Codable, Equatable {
    var id: String
    var label: String
    var url: String?
    var isPrimary: Bool
    var isBookmarked: Bool
    var bookmarkId: Int?
}

struct StoredPreviewSession: Codable, Equatable {
    static let currentFormatVersion = 1

    var formatVersion: Int
    var activeTabId: String
    var tabs: [StoredPreviewTab]
    var previewDevicesByTab: [String: String]
    var previewHeightsByTab: [String: Double]

    init(
        activeTabId: String,
        tabs: [StoredPreviewTab],
        previewDevicesByTab: [String: String] = [:],
        previewHeightsByTab: [String: Double] = [:]
    ) {
        formatVersion = Self.currentFormatVersion
        self.activeTabId = activeTabId
        self.tabs = tabs
        self.previewDevicesByTab = previewDevicesByTab
        self.previewHeightsByTab = previewHeightsByTab
    }
}

enum PreviewSessionStore {
    private static let storagePrefix = "webuildfy.preview-session."

    static func load(projectId: Int) -> StoredPreviewSession? {
        guard let data = UserDefaults.standard.data(forKey: storageKey(projectId: projectId)) else {
            return nil
        }
        guard let session = try? JSONDecoder().decode(StoredPreviewSession.self, from: data) else {
            return nil
        }
        return normalize(session, projectId: projectId)
    }

    static func save(_ session: StoredPreviewSession, projectId: Int) {
        let normalized = normalize(session, projectId: projectId)
        guard let data = try? JSONEncoder().encode(normalized) else { return }
        UserDefaults.standard.set(data, forKey: storageKey(projectId: projectId))
    }

    static func clear(projectId: Int) {
        UserDefaults.standard.removeObject(forKey: storageKey(projectId: projectId))
    }

    static func importFromExport(_ export: [String: JSONValue]?, projectId: Int) {
        guard let export else { return }
        guard let data = try? JSONEncoder().encode(export),
              let session = try? JSONDecoder().decode(StoredPreviewSession.self, from: data)
        else { return }
        save(session, projectId: projectId)
    }

    static func exportDictionary(projectId: Int) -> [String: JSONValue]? {
        guard let session = load(projectId: projectId),
              let data = try? JSONEncoder().encode(session),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return jsonValueObject(from: object)
    }

    private static func storageKey(projectId: Int) -> String {
        storagePrefix + String(projectId)
    }

    private static func normalize(_ session: StoredPreviewSession, projectId: Int) -> StoredPreviewSession {
        var tabs = session.tabs.filter { !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !tabs.contains(where: \.isPrimary) {
            let primaryId = "primary-\(projectId)"
            tabs.insert(
                StoredPreviewTab(
                    id: primaryId,
                    label: "Project",
                    url: nil,
                    isPrimary: true,
                    isBookmarked: false,
                    bookmarkId: nil
                ),
                at: 0
            )
        }
        let activeTabId = tabs.contains(where: { $0.id == session.activeTabId })
            ? session.activeTabId
            : (tabs.first(where: \.isPrimary)?.id ?? tabs[0].id)
        return StoredPreviewSession(
            activeTabId: activeTabId,
            tabs: tabs,
            previewDevicesByTab: session.previewDevicesByTab,
            previewHeightsByTab: session.previewHeightsByTab
        )
    }

    private static func jsonValueObject(from object: [String: Any]) -> [String: JSONValue] {
        object.mapValues { jsonValue(from: $0) }
    }

    private static func jsonValue(from any: Any) -> JSONValue {
        switch any {
        case let value as String:
            return .string(value)
        case let value as Bool:
            return .bool(value)
        case let value as Int:
            return .number(Double(value))
        case let value as Double:
            return .number(value)
        case let value as [String: Any]:
            return .object(jsonValueObject(from: value))
        case let value as [Any]:
            return .array(value.map { jsonValue(from: $0) })
        case _ as NSNull:
            return .null
        default:
            return .string(String(describing: any))
        }
    }
}
