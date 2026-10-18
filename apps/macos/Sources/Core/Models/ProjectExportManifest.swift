import Foundation

enum ProjectExportFormat {
    static let version = 1
    static let manifestFilename = "manifest.json"
    static let fileExtension = "webuildfy-export.zip"
}

struct ProjectExportManifest: Codable {
    struct Space: Codable {
        let exportKey: String
        let name: String
        let imageFile: String?
        let createdAt: String?
        let updatedAt: String?
    }

    struct Folder: Codable {
        let name: String
        let path: String
    }

    struct Action: Codable {
        let name: String
        let command: String
        let previewUrl: String?
        let workingDirectory: String?
        let runOnStartup: Bool?
        let runOnClose: Bool?
        let isLongRunning: Bool?
        let sortOrder: Int?
    }

    struct Note: Codable {
        let title: String
        let content: String
    }

    struct Skill: Codable {
        let name: String
        let description: String?
        let content: String
    }

    struct Bookmark: Codable {
        let url: String
        let label: String
        let sortOrder: Int?
    }

    struct Project: Codable {
        let exportKey: String
        let name: String
        let displayName: String?
        let workspaceName: String?
        let isPinned: Bool?
        let projectType: String?
        let createdAt: String?
        let lastOpenedAt: String?
        let lastActivityAt: String?
        let downloadFolderPaths: [String]?
        let spaceExportKey: String?
        let folders: [Folder]
        let actions: [Action]?
        let notes: [Note]?
        let skills: [Skill]?
        let previewBookmarks: [Bookmark]?
        let previewSession: [String: JSONValue]?
        let hasWebuildfyData: Bool?
    }

    let formatVersion: Int
    let exportedAt: String?
    let app: String?
    let spaces: [Space]?
    let projects: [Project]
}

/// Lightweight JSON helper for preview session blobs shared with Electron.
enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}
