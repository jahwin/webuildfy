import AVFoundation
import Foundation
import SwiftUI

enum UiSound: String, CaseIterable {
    case codingAgentProgressStarted = "coding-agent-each-progres-started"
    case codingAgentProgressDone = "coding-agent-each-progress-when-done"
    case codingAgentAutoScroll = "coding-agent-when-auto-scroll"
    case computerUseClick = "computer-use-click"
    case computerUseTyping = "computer-use-typing"
    case modalOpen = "when-modal-opens"
    case modalClose = "when-modal-closes"
    case voiceAssistantWaiting = "when-waiting-for-voice-assistant-to-start"
    case voiceAssistantStart = "when-voice-assistant-start"

    var resourceName: String { rawValue }
}

@MainActor
enum UiSounds {
    private static let replayGuard: TimeInterval = 0.07
    private static var players: [UiSound: AVAudioPlayer] = [:]
    private static var lastPlayedAt: [UiSound: TimeInterval] = [:]
    private static var loopingSound: UiSound?

    static var effectiveVolume: Float {
        UiSoundsPreferences.isMuted ? 0 : Float(UiSoundsPreferences.volume)
    }

    static func play(_ sound: UiSound) {
        guard !UiSoundsPreferences.isMuted else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let last = lastPlayedAt[sound] ?? 0
        if now - last < replayGuard { return }
        lastPlayedAt[sound] = now

        guard let player = player(for: sound) else { return }
        player.volume = effectiveVolume
        player.numberOfLoops = 0
        player.currentTime = 0
        player.play()
    }

    static func playLooping(_ sound: UiSound) {
        guard !UiSoundsPreferences.isMuted else { return }

        guard let player = player(for: sound) else { return }
        if loopingSound == sound, player.isPlaying { return }

        stopLooping()
        player.numberOfLoops = -1
        player.volume = effectiveVolume
        player.currentTime = 0
        loopingSound = sound
        player.play()
    }

    static func stopLooping(_ sound: UiSound? = nil) {
        if let sound {
            guard loopingSound == sound else { return }
            let player = players[sound]
            player?.stop()
            player?.currentTime = 0
            player?.numberOfLoops = 0
            if loopingSound == sound { loopingSound = nil }
            return
        }

        if let loopingSound, let player = players[loopingSound] {
            player.stop()
            player.currentTime = 0
            player.numberOfLoops = 0
        }
        loopingSound = nil
    }

    static func applyPreferences() {
        let volume = effectiveVolume
        for player in players.values {
            player.volume = volume
        }
        if UiSoundsPreferences.isMuted {
            stopLooping()
            for player in players.values where player.isPlaying {
                player.stop()
                player.currentTime = 0
            }
        }
    }

    /// Mirrors Electron `useModalSounds`: open when `isOpen` turns on, close when it turns off.
    static func handleModalPresentation(wasOpen: Bool, isOpen: Bool) {
        if isOpen, !wasOpen {
            play(.modalOpen)
        } else if !isOpen, wasOpen {
            play(.modalClose)
        }
    }

    private static func player(for sound: UiSound) -> AVAudioPlayer? {
        if let existing = players[sound] {
            return existing
        }

        let url = resourceURL(named: sound.resourceName, extension: "mp3")
        guard let url else { return nil }

        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.prepareToPlay()
        player.volume = effectiveVolume
        players[sound] = player
        return player
    }

    /// SwiftPM flattens `Resources/` into the module bundle root. The packaged app also
    /// copies the same files into `Contents/Resources`.
    private static func resourceURL(named name: String, extension ext: String) -> URL? {
        let bundles = [AppResourceBundle.bundle, Bundle.main]
        let folders: [String?] = [nil, "effects"]
        for bundle in bundles {
            for folder in folders {
                if let url = bundle.url(forResource: name, withExtension: ext, subdirectory: folder) {
                    return url
                }
            }
        }
        return nil
    }
}

extension View {
    /// Attach to a view that stays mounted while a modal flag toggles (not on the overlay content).
    func uiModalSounds(isPresented: Bool) -> some View {
        onChange(of: isPresented) { wasOpen, isOpen in
            UiSounds.handleModalPresentation(wasOpen: wasOpen, isOpen: isOpen)
        }
    }
}
