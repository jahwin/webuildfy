import AppKit
import Foundation
import UniformTypeIdentifiers

enum PreviewWelcomeBackgroundStore {
    private static let storageKey = "preview_welcome_background"

    static func load(databaseURL: URL) throws -> String? {
        guard let stored = try SettingsKeyValueStore.readValue(databaseURL: databaseURL, key: storageKey) else {
            return nil
        }
        let path = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return path
    }

    static func saveImage(databaseURL: URL, sourcePath: String) throws -> String {
        let storedPath = try PreviewWelcomeImageStorage.copyBackground(sourcePath: sourcePath)
        try SettingsKeyValueStore.writeValue(databaseURL: databaseURL, key: storageKey, value: storedPath)
        return storedPath
    }

    static func clear(databaseURL: URL) throws {
        PreviewWelcomeImageStorage.removeBackground()
        try SettingsKeyValueStore.writeValue(databaseURL: databaseURL, key: storageKey, value: "")
    }
}

enum PreviewWelcomeImageStorage {
    private static let allowedExtensions: Set<String> = [
        ".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".tif", ".tiff",
    ]

    static func copyBackground(sourcePath: String) throws -> String {
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw PreviewWelcomeBackgroundError.validation("That image could not be found.")
        }

        let ext = sourceURL.pathExtension.lowercased()
        let normalizedExt = ext.isEmpty ? "" : ".\(ext)"
        guard allowedExtensions.contains(normalizedExt) else {
            throw PreviewWelcomeBackgroundError.validation("Choose a PNG, JPEG, GIF, WebP, HEIC, or TIFF image.")
        }

        let destinationDir = directory()
        if FileManager.default.fileExists(atPath: destinationDir.path) {
            try FileManager.default.removeItem(at: destinationDir)
        }
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let destinationURL = destinationDir.appendingPathComponent("background\(normalizedExt)")
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        return destinationURL.path
    }

    static func removeBackground() {
        try? FileManager.default.removeItem(at: directory())
    }

    private static func directory(
        applicationSupport: URL = DatabasePaths.applicationSupportDirectory
    ) -> URL {
        applicationSupport.appendingPathComponent("preview-welcome", isDirectory: true)
    }
}

enum PreviewWelcomeImagePicker {
    @MainActor
    static func pickImagePath() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose preview welcome background"
        panel.message = "This photo fills the preview when no page is open."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP, .heic, .tiff]

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }
        return url.path
    }
}

enum PreviewWelcomeBackgroundError: LocalizedError {
    case validation(String)

    var errorDescription: String? {
        switch self {
        case .validation(let message): message
        }
    }
}
