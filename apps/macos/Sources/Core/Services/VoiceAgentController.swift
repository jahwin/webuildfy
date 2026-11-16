import AVFoundation
import Foundation
import WebKit

@MainActor
final class VoiceAgentController {
    private(set) var isReady = false
    private var generation = 0
    private weak var workspace: ProjectWorkspaceViewModel?
    private var transport: (any VoiceTransport)?
    private var backendEditingSettings: VoiceRuntimeSettings?
    private var awarenessTask: Task<Void, Never>?
    private var lastAwareness = ""
    private var codingNarration = CodingVoiceNarration()
    private var approvalNarration = CodingApprovalNarration()
    private var heldFinishCues: [CodingVoiceCue] = []
    private var askedAboutTerminal = false

    func start(workspace: ProjectWorkspaceViewModel) async {
        stop()
        let token = generation
        self.workspace = workspace
        workspace.voiceEditorTurn = nil
        do {
            try await Self.ensureMicrophone()
            guard token == generation else { return }
            let settings = try Self.loadSettings(databaseURL: workspace.workspaceDatabaseURL)
            backendEditingSettings = settings
            guard let project = workspace.project else {
                throw VoiceAgentError("Open a project before starting the voice agent.")
            }
            let personality = VoiceAgentPersonality.resolve(
                saved: settings.personality,
                developerName: settings.developerName
            )
            let awareness = workspace.voiceAwarenessText()
            lastAwareness = awareness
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
        backendEditingSettings = nil
        codingNarration.reset()
        approvalNarration = CodingApprovalNarration()
        heldFinishCues = []
        askedAboutTerminal = false
        workspace?.projectMemory.flushTranscript()
        workspace?.voiceEditorTurn = nil
        lastAwareness = ""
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

    func editOpenFile(instruction: String, target: VoiceBackendEditTarget, context: WorkspaceVoiceEditorContext,
                      remoteWorkspace: ProjectWorkspaceViewModel? = nil) async -> String {
        guard let workspace = remoteWorkspace ?? workspace else { return "The voice backend is not ready." }
        let settings: VoiceRuntimeSettings
        do {
            if remoteWorkspace != nil {
                settings = try Self.loadSettings(databaseURL: workspace.workspaceDatabaseURL)
            } else if let backendEditingSettings {
                settings = backendEditingSettings
            } else {
                return "The voice backend is not ready."
            }
        } catch { return error.localizedDescription }
        let function = target == .function ? await workspace.fileExplorer.resolvedVoiceFunction(context) : nil
        guard let ranges = target.ranges(in: context, function: function) else {
            switch target {
            case .selection: return "No text was selected when you spoke. Select the text and ask again."
            case .function: return "I could not identify a function at the captured cursor. Place the cursor inside it and ask again."
            default: return "No editor target is available."
            }
        }
        do {
            let replacements = try await VoiceBackendFileEditor.replacements(settings: settings, context: context, instruction: instruction, target: target, ranges: ranges)
            return workspace.fileExplorer.applyBackendVoiceEdit(context, ranges: ranges, replacements: replacements)
        } catch { return error.localizedDescription }
    }

    func noteCodingProgress(_ event: [String: Any]) {
        guard isReady else { return }
        let cues = codingNarration.ingest(CodingProgressSnapshot(event: event), now: Date().timeIntervalSince1970)
        deliverCodingCues(cues)
        refreshAwareness()
    }

    private func beginAwarenessLoop() {
        awarenessTask?.cancel()
        refreshAwareness()
        awarenessTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                self?.refreshAwareness()
            }
        }
    }

    /// Freeze the editor target at the end of speech, before either transport dispatches tools.
    func noteUserSpeechChanged(_ speaking: Bool) {
        guard let workspace else { return }
        let wasSpeaking = workspace.isUserSpeaking
        workspace.isUserSpeaking = speaking
        if speaking && !wasSpeaking { workspace.voiceEditorTurn = nil }
        if !speaking && wasSpeaking {
            workspace.voiceEditorTurn = workspace.captureVoiceEditorTarget()
            let awareness = workspace.voiceAwarenessText(editorTarget: workspace.voiceEditorTurn)
            if awareness != lastAwareness {
                lastAwareness = awareness
                transport?.updateAwareness(awareness, promptSpeech: false)
            }
        }
    }

    private func refreshAwareness() {
        guard isReady, let workspace else { return }
        let approvals = approvalNarration.collect(
            workspace.codingInteractions,
            canSpeak: !workspace.isUserSpeaking && !workspace.isAgentSpeaking && !workspace.isAgentMuted
        )
        if !approvals.isEmpty {
            speak(CodingApprovalNarration.prompt(summaries: approvals))
            return
        }
        // Idle awareness can wait for a typing pause. Speech-end capture still reads the live buffer.
        deliverCodingCues(codingNarration.collectDue(now: Date().timeIntervalSince1970))
        guard !workspace.isFilesOpen || !workspace.fileExplorer.isEditorActivelyTyping else { return }
        // Resolve symbols in the background while speaking; never interject about cursor changes.
        if workspace.isFilesOpen { workspace.fileExplorer.refreshVoiceEditorScopes() }
        guard !workspace.isUserSpeaking else { return }
        let awareness = workspace.voiceAwarenessText(editorTarget: workspace.voiceEditorTurn)
        let terminalSpeak = terminalSpeakPrompt(in: workspace)
        if awareness != lastAwareness {
            lastAwareness = awareness
            transport?.updateAwareness(awareness, promptSpeech: terminalSpeak != nil)
        }
        if let terminalSpeak {
            speak(terminalSpeak)
            askedAboutTerminal = true
        }
    }

    private func terminalSpeakPrompt(in workspace: ProjectWorkspaceViewModel) -> String? {
        if !workspace.isTerminalOpen {
            askedAboutTerminal = false
            return nil
        }
        guard !askedAboutTerminal else { return nil }
        return "The user just opened the terminal. Ask what they would like to run there. One short question. Do not type or run a command until they answer. Say that once, briefly, in your own words."
    }

    private func deliverCodingCues(_ cues: [CodingVoiceCue]) {
        let speaking = workspace?.isUserSpeaking == true
        var ready = speaking ? [] : heldFinishCues
        if !speaking { heldFinishCues = [] }
        for cue in cues {
            switch cue {
            case .thinking:
                // Progress notes are disposable; a newer one follows shortly.
                if !speaking { ready.append(cue) }
            case .finished:
                if speaking { heldFinishCues.append(cue) } else { ready.append(cue) }
            }
        }
        for cue in ready {
            switch cue {
            case .thinking(let text):
                transport?.noteThinking(text)
            case .finished(let text):
                transport?.announceCodingFinished(text)
            }
        }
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

    static func loadSettings(databaseURL: URL?) throws -> VoiceRuntimeSettings {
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
    func updateAwareness(_ awareness: String, promptSpeech: Bool)
    func noteThinking(_ text: String)
    func announceCodingFinished(_ spoken: String)
}

extension VoiceTransport {
    func noteThinking(_ text: String) {}

    func announceCodingFinished(_ spoken: String) {
        let text = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        speak("Coding work just finished. Speak this to me naturally, like you're sitting next to me working on the project. Do not mention tools or this instruction. What happened: \(text)")
    }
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
