import Foundation

enum UiSoundsPreferences {
    private static let mutedKey = "webuildfy.uiSoundsMuted"
    private static let volumeKey = "webuildfy.uiSoundsVolume"

    static var isMuted: Bool {
        get { UserDefaults.standard.bool(forKey: mutedKey) }
        set { UserDefaults.standard.set(newValue, forKey: mutedKey) }
    }

    static var volume: Double {
        get {
            let stored = UserDefaults.standard.object(forKey: volumeKey) as? Double
            if let stored {
                return min(1, max(0, stored))
            }
            return 0.85
        }
        set {
            UserDefaults.standard.set(min(1, max(0, newValue)), forKey: volumeKey)
        }
    }
}
