import Foundation

enum UiSoundsPreferences {
    private static let mutedKey = "webuildfy:ui-sounds-muted"
    private static let volumeKey = "webuildfy:ui-sounds-volume"
    private static let legacyMutedKey = "webuildfy.uiSoundsMuted"
    private static let legacyVolumeKey = "webuildfy.uiSoundsVolume"

    static var isMuted: Bool {
        get {
            if UserDefaults.standard.object(forKey: mutedKey) != nil {
                return UserDefaults.standard.string(forKey: mutedKey) == "1"
            }
            return UserDefaults.standard.bool(forKey: legacyMutedKey)
        }
        set {
            UserDefaults.standard.set(newValue ? "1" : "0", forKey: mutedKey)
            UserDefaults.standard.set(newValue, forKey: legacyMutedKey)
        }
    }

    static var volume: Double {
        get {
            if let raw = UserDefaults.standard.string(forKey: volumeKey), let value = Double(raw) {
                return min(1, max(0, value))
            }
            if let stored = UserDefaults.standard.object(forKey: legacyVolumeKey) as? Double {
                return min(1, max(0, stored))
            }
            return 1
        }
        set {
            let clamped = min(1, max(0, newValue))
            UserDefaults.standard.set(String(clamped), forKey: volumeKey)
            UserDefaults.standard.set(clamped, forKey: legacyVolumeKey)
        }
    }
}
