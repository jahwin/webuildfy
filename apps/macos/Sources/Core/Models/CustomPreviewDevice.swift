import Foundation

struct CustomPreviewDevice: Codable, Identifiable, Equatable {
    let id: String
    var label: String
    var width: Int
}

struct AppPreviewSettingsPayload: Equatable {
    var previewDevices: [CustomPreviewDevice]
}

enum PreviewDeviceLimits {
    static let minWidth = 240
    static let maxWidth = 3840
    static let maxCustomDevices = 20
}

struct BuiltInPreviewDeviceOption: Identifiable {
    let id: String
    let label: String
    let width: Int?

    static let all: [BuiltInPreviewDeviceOption] = [
        BuiltInPreviewDeviceOption(id: "desktop", label: "Desktop", width: nil),
        BuiltInPreviewDeviceOption(id: "tablet", label: "Tablet", width: 768),
        BuiltInPreviewDeviceOption(id: "mobile", label: "Mobile", width: 375),
    ]
}

struct WorkspacePreviewDeviceOption: Identifiable, Equatable {
    let id: String
    let label: String
    let width: Int?
    let systemImage: String
    let isCustom: Bool
}

enum WorkspacePreviewDeviceCatalog {
    static let desktopID = "desktop"

    static func builtInOptions() -> [WorkspacePreviewDeviceOption] {
        BuiltInPreviewDeviceOption.all.map { option in
            WorkspacePreviewDeviceOption(
                id: option.id,
                label: option.label,
                width: option.width,
                systemImage: systemImage(forBuiltInID: option.id),
                isCustom: false
            )
        }
    }

    static func options(customDevices: [CustomPreviewDevice]) -> [WorkspacePreviewDeviceOption] {
        let custom = customDevices.map { device in
            WorkspacePreviewDeviceOption(
                id: device.id,
                label: device.label,
                width: device.width,
                systemImage: "rectangle.portrait",
                isCustom: true
            )
        }
        return builtInOptions() + custom
    }

    static func normalize(_ value: String, customDevices: [CustomPreviewDevice]) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if BuiltInPreviewDeviceOption.all.contains(where: { $0.id == trimmed }) {
            return trimmed
        }
        if customDevices.contains(where: { $0.id == trimmed }) {
            return trimmed
        }
        return desktopID
    }

    static func maxPreviewWidth(for value: String, customDevices: [CustomPreviewDevice]) -> CGFloat? {
        guard let width = previewWidthPixels(for: value, customDevices: customDevices) else { return nil }
        return CGFloat(width)
    }

    static func previewWidthPixels(for value: String, customDevices: [CustomPreviewDevice]) -> Int? {
        if let builtIn = BuiltInPreviewDeviceOption.all.first(where: { $0.id == value }) {
            return builtIn.width
        }
        return customDevices.first(where: { $0.id == value })?.width
    }

    static func label(for value: String, customDevices: [CustomPreviewDevice]) -> String {
        options(customDevices: customDevices).first(where: { $0.id == value })?.label ?? "Desktop"
    }

    static func systemImage(for value: String, customDevices: [CustomPreviewDevice]) -> String {
        if let option = options(customDevices: customDevices).first(where: { $0.id == value }) {
            return option.systemImage
        }
        return "display"
    }

    private static func systemImage(forBuiltInID id: String) -> String {
        switch id {
        case "tablet": "ipad"
        case "mobile": "iphone"
        default: "display"
        }
    }
}
