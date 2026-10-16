import AVFoundation
import Foundation
import WebKit

@MainActor
final class VoiceAgentController {
    private(set) var isReady = false
    private var generation = 0
    private weak var workspace: ProjectWorkspaceViewModel?
    private var transport: (any VoiceTransport)?
    private var awarenessTask: Task<Void, Never>?
    private var lastAwareness = ""
    private var lastTerminalOpen = false
    private var lastOpenFile: String?

    func start(workspace: ProjectWorkspaceViewModel) async {
        stop()
        let token = generation
        self.workspace = workspace
        do {
            try await Self.ensureMicrophone()
            guard token == generation else { return }
            let settings = try Self.loadSettings(databaseURL: workspace.workspaceDatabaseURL)
            guard let project = workspace.project else {
                throw VoiceAgentError("Open a project before starting the voice agent.")
            }
            let personality = VoiceAgentPersonality.resolve(
                saved: settings.personality,
                developerName: settings.developerName
            )
            let awareness = workspace.voiceAwarenessText()
            lastAwareness = awareness
            lastTerminalOpen = workspace.isTerminalOpen
            lastOpenFile = workspace.fileExplorer.openFile?.path
            if settings.mode == .gptLive {
                transport = try await GptLiveVoiceTransport.connect(
                    workspace: workspace,
                    project: project,
                    settings: settings,
                    personality: personality,
                    awareness: awareness
                )
            } else {
                transport = try await RealtimeVoiceTransport.connect(
                    workspace: workspace,
                    project: project,
                    settings: settings,
                    personality: personality,
                    awareness: awareness
                )
            }
            guard token == generation else {
                transport?.stop()
                transport = nil
                return
            }
            transport?.setMicMuted(workspace.isMuted)
            transport?.setAgentMuted(workspace.isAgentMuted)
            isReady = true
            workspace.noteVoiceReady()
            beginAwarenessLoop()
        } catch {
            guard token == generation else { return }
            workspace.noteVoiceFailed(error.localizedDescription)
        }
    }

    func stop() {
        generation += 1
        isReady = false
        awarenessTask?.cancel()
        awarenessTask = nil
        transport?.stop()
        transport = nil
    }

    func setMicMuted(_ muted: Bool) {
        transport?.setMicMuted(muted)
    }

    func setAgentMuted(_ muted: Bool) {
        transport?.setAgentMuted(muted)
    }

    func speak(_ text: String) {
        guard isReady else { return }
        transport?.speak(text)
    }

    private func beginAwarenessLoop() {
        awarenessTask?.cancel()
        awarenessTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                self?.refreshAwareness()
            }
        }
    }

    private func refreshAwareness() {
        guard isReady, let workspace else { return }
        let awareness = workspace.voiceAwarenessText()
        if awareness != lastAwareness {
            lastAwareness = awareness
            transport?.updateAwareness(awareness)
        }
        if workspace.isTerminalOpen, !lastTerminalOpen {
            speak("The user just opened the terminal. Ask what they would like to run there. One short question. Do not type or run a command until they answer.")
        }
        lastTerminalOpen = workspace.isTerminalOpen
        let openFile = workspace.fileExplorer.openFile
        if let openFile, openFile.path != lastOpenFile {
            let task = workspace.codingRuns.last(where: { $0.status == "working" })?.task
            let taskLine = task.map { "Coding work already underway: \(String($0.prefix(240)))." } ?? "No coding task is running right now."
            speak("The user just opened \(openFile.name) in the files window. \(taskLine) Ask what they want to do with this file, or hit them with one sarcastic line. Do not read the file aloud.")
        }
        lastOpenFile = openFile?.path
    }

    private static func ensureMicrophone() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            if !allowed {
                throw VoiceAgentError("Microphone access is required for the voice agent.")
            }
        default:
            throw VoiceAgentError("Microphone access is blocked. Allow the microphone for Webuildfy in System Settings, then try again.")
        }
    }

    fileprivate static func loadSettings(databaseURL: URL?) throws -> VoiceRuntimeSettings {
        guard let databaseURL else {
            throw VoiceAgentError("Settings are not ready yet.")
        }
        let display = try AiSettingsStore.loadForDisplay(databaseURL: databaseURL)
        let voice = display.settings.credentials[AiSettingsCredentialKeys.voice] ?? [:]
        let apiKey = voice["openaiApiKey"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if apiKey.isEmpty {
            throw VoiceAgentError("OpenAI API key is not configured. Add it in Settings.")
        }
        let mode = AiSettingsSchema.normalizeVoiceApiMode(
            storedValue: voice["openaiVoiceApi"],
            liveModel: voice["openaiLiveModel"],
            realtimeModel: voice["openaiRealtimeModel"]
        )
        let backendKey = (try? AiSettingsStore.loadRawBackendKey(databaseURL: databaseURL)) ?? ""
        return VoiceRuntimeSettings(
            mode: mode,
            apiKey: apiKey,
            developerName: display.settings.developerName,
            voiceAgentName: display.settings.voiceAgentName,
            personality: display.settings.voiceAgentPersonality,
            realtimeModel: nonempty(voice["openaiRealtimeModel"], AiSettingsDefaults.realtimeModel),
            liveModel: nonempty(voice["openaiLiveModel"], AiSettingsDefaults.liveModel),
            voice: nonempty(voice["openaiRealtimeVoice"], AiSettingsDefaults.realtimeVoice),
            backendBaseURL: nonempty(voice["openaiLiveBackendBaseUrl"], AiSettingsDefaults.liveBackendBaseURL),
            backendModel: nonempty(voice["openaiLiveBackendModel"], AiSettingsDefaults.liveBackendModel),
            backendAPIKey: backendKey
        )
    }

    private static func nonempty(_ value: String?, _ fallback: String) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallback : trimmed
    }
}

struct VoiceRuntimeSettings {
    var mode: VoiceApiMode
    var apiKey: String
    var developerName: String
    var voiceAgentName: String
    var personality: String
    var realtimeModel: String
    var liveModel: String
    var voice: String
    var backendBaseURL: String
    var backendModel: String
    var backendAPIKey: String
}

struct VoiceAgentError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
protocol VoiceTransport: AnyObject {
    func stop()
    func setMicMuted(_ muted: Bool)
    func setAgentMuted(_ muted: Bool)
    func speak(_ text: String)
    func updateAwareness(_ awareness: String)
}

extension AiSettingsStore {
    static func loadRawBackendKey(databaseURL: URL) throws -> String {
        guard let json = try SettingsKeyValueStore.readValue(databaseURL: databaseURL, key: "ai_settings"),
              let data = json.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let credentials = object["credentials"] as? [String: Any],
              let voice = credentials[AiSettingsCredentialKeys.voice] as? [String: Any],
              let key = voice[AiSettingsCredentialKeys.backendApiKey] as? String
        else { return "" }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
