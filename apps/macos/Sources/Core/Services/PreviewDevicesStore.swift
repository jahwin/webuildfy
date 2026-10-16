import Foundation

enum PreviewDevicesStore {
    private static let storageKey = "preview_devices"

    static func load(databaseURL: URL) throws -> [CustomPreviewDevice] {
        guard let json = try SettingsKeyValueStore.readValue(databaseURL: databaseURL, key: storageKey),
              !json.isEmpty
        else {
            return []
        }

        let decoder = JSONDecoder()
        let devices = try decoder.decode([CustomPreviewDevice].self, from: Data(json.utf8))
        return devices.compactMap(normalize(device:))
    }

    static func add(databaseURL: URL, label: String, width: Int) throws -> [CustomPreviewDevice] {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty else {
            throw PreviewDevicesStoreError.validation("Enter a device name.")
        }

        let device = try makeDevice(label: trimmedLabel, width: width)
        var existing = try load(databaseURL: databaseURL)
        if existing.count >= PreviewDeviceLimits.maxCustomDevices {
            throw PreviewDevicesStoreError.validation(
                "You can save up to \(PreviewDeviceLimits.maxCustomDevices) custom preview devices."
            )
        }
        existing.append(device)
        try persist(databaseURL: databaseURL, devices: existing)
        return existing
    }

    static func remove(databaseURL: URL, deviceId: String) throws -> [CustomPreviewDevice] {
        let id = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw PreviewDevicesStoreError.validation("Preview device id is required.")
        }
        let existing = try load(databaseURL: databaseURL)
        let next = existing.filter { $0.id != id }
        try persist(databaseURL: databaseURL, devices: next)
        return next
    }

    private static func persist(databaseURL: URL, devices: [CustomPreviewDevice]) throws {
        let normalized = devices.compactMap(normalize(device:))
        let data = try JSONEncoder().encode(normalized)
        guard let json = String(data: data, encoding: .utf8) else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Failed to encode preview devices.")
        }
        try SettingsKeyValueStore.writeValue(databaseURL: databaseURL, key: storageKey, value: json)
    }

    private static func makeDevice(label: String, width: Int) throws -> CustomPreviewDevice {
        guard let device = normalize(device: CustomPreviewDevice(id: createId(), label: label, width: width)) else {
            throw PreviewDevicesStoreError.validation(
                "Width must be between \(PreviewDeviceLimits.minWidth)px and \(PreviewDeviceLimits.maxWidth)px."
            )
        }
        return device
    }

    private static func normalize(device: CustomPreviewDevice) -> CustomPreviewDevice? {
        let label = device.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = device.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !id.isEmpty else { return nil }
        guard device.width >= PreviewDeviceLimits.minWidth, device.width <= PreviewDeviceLimits.maxWidth else {
            return nil
        }
        return CustomPreviewDevice(id: id, label: label, width: device.width)
    }

    private static func createId() -> String {
        "custom-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(6).lowercased())"
    }
}

enum PreviewDevicesStoreError: LocalizedError {
    case validation(String)

    var errorDescription: String? {
        switch self {
        case .validation(let message): message
        }
    }
}
