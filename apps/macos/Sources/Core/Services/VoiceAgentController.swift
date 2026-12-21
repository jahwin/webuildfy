import AVFoundation
import Foundation
import Network

@MainActor
final class VoiceAgentController {
    private(set) var isReady = false
    private var generation = 0
    private weak var workspace: ProjectWorkspaceViewModel?
    private var transport: (any VoiceTransport)?
    private var connectionTask: Task<Void, Never>?
    private var retryDelayTask: Task<Void, Never>?
    private var networkMonitor: NWPathMonitor?
    private var conversation = VoiceConversationContext()
    private var backendEditingSettings: VoiceRuntimeSettings?
    private var awarenessTask: Task<Void, Never>?
    private var lastAwareness = ""
    private var codingNarration = CodingVoiceNarration()
    private var approvalNarration = CodingApprovalNarration()
    private var heldFinishCues: [CodingVoiceCue] = []
    private var askedAboutTerminal = false

    func start(workspace: ProjectWorkspaceViewModel) {
        stop()
        let token = generation
        self.workspace = workspace
        workspace.voiceEditorTurn = nil
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.retryDelayTask?.cancel()
            }
        }
        monitor.start(queue: DispatchQueue(label: "Voice network changes"))
        networkMonitor = monitor
        connectionTask = Task { [weak self] in
            await self?.connect(token: token, reconnecting: false)
        }
    }

    private func connect(token: Int, reconnecting: Bool) async {
        var retrying = reconnecting
        var failures = 0
        while token == generation, !Task.isCancelled, workspace != nil {
            do {
                try await connectOnce(token: token)
                return
            } catch {
                guard token == generation, !Task.isCancelled, let workspace else { return }
                closeTransport()
                guard VoiceConnectionError.isRetryable(error) else {
                    workspace.noteVoiceFailed(error.localizedDescription)
                    return
                }
                if !retrying {
                    workspace.noteVoiceReconnecting()
                    retrying = true
                }
                failures += 1
            }
            let delay = VoiceConnectionError.retryDelay(afterFailures: failures)
            let waiting = Task { () -> Void in
                try? await Task.sleep(for: delay)
            }
            retryDelayTask = waiting
            await waiting.value
            guard token == generation else { return }
            retryDelayTask = nil
        }
    }

    private func connectOnce(token: Int) async throws {
        guard let workspace, let project = workspace.project else {
            throw VoiceAgentError("Open a project before starting the voice agent.")
        }
        let settings: VoiceRuntimeSettings
        if let backendEditingSettings {
            settings = backendEditingSettings
        } else {
            try await Self.ensureMicrophone()
            try Task.checkCancellation()
            settings = try await Self.resolvedSettings(databaseURL: workspace.workspaceDatabaseURL)
            try Task.checkCancellation()
            backendEditingSettings = settings
        }
        let personality = VoiceAgentPersonality.resolve(
            saved: settings.personality,
            developerName: settings.developerName
        )
        let awareness = workspace.voiceAwarenessText()
        lastAwareness = awareness
        let resumeContext = conversation.reconnectInstructions
        let connection: any VoiceTransport
        if settings.mode == .gptLive {
            connection = try GptLiveVoiceTransport(
                workspace: workspace,
                project: project,
                settings: settings,
                personality: personality,
                awareness: awareness,
                resumeContext: resumeContext
            )
        } else {
            connection = RealtimeVoiceTransport(
                workspace: workspace,
                project: project,
                settings: settings,
                personality: personality,
                awareness: awareness,
                resumeContext: resumeContext
            )
        }
        transport = connection
        connection.onFailure = { [weak self] error in self?.connectionLost(error, token: token) }
        do {
            try await connection.open()
        } catch {
            throw connection.connectionError ?? error
        }
        try Task.checkCancellation()
        if let error = connection.connectionError { throw error }
        guard token == generation else { return }
        connection.setMicMuted(workspace.isMuted)
        connection.setAgentMuted(workspace.isAgentMuted)
        isReady = true
        workspace.noteVoiceReady()
        beginAwarenessLoop()
    }

    private func connectionLost(_ error: Error, token: Int) {
        guard token == generation, isReady, let workspace else { return }
        closeTransport()
        guard VoiceConnectionError.isRetryable(error) else {
            workspace.noteVoiceFailed(error.localizedDescription)
            return
        }
        workspace.noteVoiceReconnecting()
        connectionTask = Task { [weak self] in
            await self?.connect(token: token, reconnecting: true)
        }
    }

    func recordConversation(role: String, text: String, itemID: String? = nil, complete: Bool = false) {
        conversation.record(role: role, text: text, itemID: itemID, complete: complete)
    }

    private func closeTransport() {
        isReady = false
        awarenessTask?.cancel()
        awarenessTask = nil
        transport?.onFailure = nil
        transport?.stop()
        transport = nil
        conversation.finishConnection()
        workspace?.projectMemory.flushTranscript()
        workspace?.voiceEditorTurn = nil
        lastAwareness = ""
    }

    func stop() {
        generation += 1
        connectionTask?.cancel()
        connectionTask = nil
        retryDelayTask?.cancel()
        retryDelayTask = nil
        networkMonitor?.cancel()
        networkMonitor = nil
        closeTransport()
        conversation = VoiceConversationContext()
        workspace = nil
        backendEditingSettings = nil
        codingNarration.reset()
        approvalNarration = CodingApprovalNarration()
        heldFinishCues = []
        askedAboutTerminal = false
    }

    func setMicMuted(_ muted: Bool) {
        guard isReady else { return }
        transport?.setMicMuted(muted)
    }

    func setAgentMuted(_ muted: Bool) {
        guard isReady else { return }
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
                settings = try await Self.resolvedSettings(databaseURL: workspace.workspaceDatabaseURL)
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
        guard backendEditingSettings != nil else { return }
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
        let speaking = !isReady || workspace?.isUserSpeaking == true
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

    static func loadSettings(databaseURL: URL?, allowCodexSignIn: Bool = false) throws -> VoiceRuntimeSettings {
        guard let databaseURL else {
            throw VoiceAgentError("Settings are not ready yet.")
        }
        let display = try AiSettingsStore.loadForDisplay(databaseURL: databaseURL)
        let voice = display.settings.credentials[AiSettingsCredentialKeys.voice] ?? [:]
        let platformKey = voice[AiSettingsCredentialKeys.voiceApiKey]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mode = AiSettingsSchema.normalizeVoiceApiMode(
            storedValue: voice["openaiVoiceApi"],
            liveModel: voice["openaiLiveModel"],
            realtimeModel: voice["openaiRealtimeModel"]
        )
        let usesChatGPT = voice[AiSettingsCredentialKeys.voiceAuthentication] == "chatgpt"
        let chatGPTToken = (try? AiSettingsStore.loadRawVoiceValue(
            databaseURL: databaseURL,
            field: AiSettingsCredentialKeys.chatGPTAccessToken
        )) ?? ""
        let apiKey = usesChatGPT ? chatGPTToken : platformKey
        if apiKey.isEmpty && !usesChatGPT {
            throw VoiceAgentError("Add an OpenAI Platform API key in Settings → Voice AI to start the voice agent.")
        }
        _ = allowCodexSignIn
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
            backendAPIKey: backendKey,
            usesChatGPT: usesChatGPT,
            realtimeUsesChatGPT: usesChatGPT && mode == .realtime
        )
    }

    static func resolvedSettings(databaseURL: URL?) async throws -> VoiceRuntimeSettings {
        var settings = try loadSettings(databaseURL: databaseURL)
        guard settings.usesChatGPT else { return settings }
        settings.apiKey = try await refreshedChatGPTAccessToken(
            databaseURL: databaseURL,
            storedToken: settings.apiKey
        )
        return settings
    }

    private static func refreshedChatGPTAccessToken(databaseURL: URL?, storedToken: String) async throws -> String {
        if let session = await ChatGPTVoiceAuth.refreshSessionFromCookies() {
            if let databaseURL {
                try? AiSettingsStore.saveChatGPTVoiceSession(databaseURL: databaseURL, session: session)
            }
            return session.accessToken
        }
        if ChatGPTVoiceAuth.isUsableAccessToken(storedToken) {
            return storedToken
        }
        throw VoiceAgentError("Sign in with ChatGPT in Settings → Voice AI, then try voice again.")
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
    var usesChatGPT = false
    var realtimeUsesChatGPT = false
}

struct VoiceAgentError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
protocol VoiceTransport: AnyObject {
    var onFailure: ((Error) -> Void)? { get set }
    var connectionError: Error? { get }
    func open() async throws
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
