import Foundation
import Observation

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case voice
    case commitMessages
    case previewAutomation
    case codingAgent
    case previewWelcome
    case previewSizes
    case projectsData

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .voice: "Voice AI"
        case .commitMessages: "Commit, Summary & Memory"
        case .previewAutomation: "Preview Automation"
        case .codingAgent: "Coding Agent"
        case .previewWelcome: "Preview Welcome"
        case .previewSizes: "Preview Sizes"
        case .projectsData: "Projects"
        }
    }

    var description: String {
        switch self {
        case .general:
            "Choose how you and your assistant are identified, and how interface sounds behave."
        case .voice:
            "Configure the voice model, credentials, and the personality prompt the agent speaks with."
        case .commitMessages:
            "Configure the model for commits, summaries, approvals, and automatic project memory. Project activity is sent to this provider to learn where you left off."
        case .previewAutomation:
            "Configure the model that interacts with your live project preview."
        case .codingAgent:
            "Connect the coding assistant to Cursor or OpenAI Codex."
        case .previewWelcome:
            "Choose the photo shown when a project preview has no page open."
        case .previewSizes:
            "Manage the device widths available in project previews."
        case .projectsData:
            "Back up or move your projects, spaces, and WeBuildfy metadata between machines."
        }
    }

    var systemImage: String {
        switch self {
        case .general: "person.crop.circle"
        case .voice: "waveform"
        case .commitMessages: "text.bubble"
        case .previewAutomation: "cpu"
        case .codingAgent: "chevron.left.forwardslash.chevron.right"
        case .previewWelcome: "photo"
        case .previewSizes: "iphone.and.arrow.forward"
        case .projectsData: "folder.badge.gearshape"
        }
    }

    var categoryLabel: String? {
        switch self {
        case .general: "Personal"
        case .voice, .commitMessages, .previewAutomation, .codingAgent: "AI & Models"
        case .previewWelcome, .previewSizes, .projectsData: "Workspace"
        }
    }
}

@MainActor
@Observable
final class SettingsViewModel {
    var activeSection: SettingsSection = .general
    var isLoading = true
    var isSaving = false
    var isSavingPreviewDevice = false
    var error: String?
    var savedMessage: String?
    var previewDeviceError: String?

    var developerName = ""
    var voiceAgentName = AiSettingsDefaults.voiceAgentName
    var voiceAgentPersonality = VoiceAgentPersonality.defaultPrompt(developerName: "")
    var credentials: [String: [String: String]] = [:]
    var backendKeyConfigured = false
    var codexCustomKeyConfigured = false
    var chatGPTVoiceConfigured = false
    var chatGPTVoiceEmail = ""

    var previewDevices: [CustomPreviewDevice] = []
    var newPreviewLabel = ""
    var newPreviewWidth = "1024"
    var previewWelcomeImagePath: String?
    var previewWelcomeError: String?
    var isSavingPreviewWelcome = false

    var includeSpaceImagesExport = true
    var includeWebuildfyDataExport = true
    var isExportingProjects = false
    var isPreparingProjectsImport = false
    var projectsTransferMessage: String?
    var projectsTransferError: String?
    var pendingProjectImport: (importId: String, summary: ProjectImportSummary)?

    var uiSoundsMuted = UiSoundsPreferences.isMuted
    var uiSoundsVolume = UiSoundsPreferences.volume

    private var databaseURL: URL?

    func setDatabaseURL(_ url: URL?) {
        databaseURL = url
    }

    var activeDatabaseURL: URL? { databaseURL }

    func refresh() async {
        guard let databaseURL else {
            isLoading = false
            error = "Database is not ready."
            return
        }

        isLoading = true
        error = nil

        do {
            let display = try AiSettingsStore.loadForDisplay(databaseURL: databaseURL)
            developerName = display.settings.developerName
            voiceAgentName = display.settings.voiceAgentName
            voiceAgentPersonality = Self.displayedPersonality(display.settings)
            credentials = display.settings.credentials
            backendKeyConfigured = display.backendKeyConfigured
            codexCustomKeyConfigured = display.codexCustomKeyConfigured
            chatGPTVoiceConfigured = display.chatGPTVoiceConfigured
            chatGPTVoiceEmail = display.chatGPTVoiceEmail
            previewDevices = try PreviewDevicesStore.load(databaseURL: databaseURL)
            previewWelcomeImagePath = try PreviewWelcomeBackgroundStore.load(databaseURL: databaseURL)
            uiSoundsMuted = UiSoundsPreferences.isMuted
            uiSoundsVolume = UiSoundsPreferences.volume
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    var voiceApiMode: VoiceApiMode {
        let openai = credentials[AiSettingsCredentialKeys.voice] ?? [:]
        return AiSettingsSchema.normalizeVoiceApiMode(
            storedValue: openai["openaiVoiceApi"],
            liveModel: openai["openaiLiveModel"],
            realtimeModel: openai["openaiRealtimeModel"]
        )
    }

    func credentialBucket(_ key: String) -> [String: String] {
        credentials[key] ?? [:]
    }

    func updateCredential(bucket: String, field: String, value: String) {
        var bucketValues = credentials[bucket] ?? [:]
        bucketValues[field] = value
        credentials[bucket] = bucketValues
        savedMessage = nil
    }

    func resetVoiceAgentPersonality() {
        voiceAgentPersonality = VoiceAgentPersonality.defaultPrompt(developerName: developerName)
        savedMessage = nil
    }

    private static func displayedPersonality(_ settings: AiSettingsRecord) -> String {
        let saved = settings.voiceAgentPersonality.trimmingCharacters(in: .whitespacesAndNewlines)
        if saved.isEmpty {
            return VoiceAgentPersonality.defaultPrompt(developerName: settings.developerName)
        }
        return settings.voiceAgentPersonality
    }

    func setVoiceApiMode(_ mode: VoiceApiMode) {
        updateCredential(bucket: AiSettingsCredentialKeys.voice, field: "openaiVoiceApi", value: mode.rawValue)
    }

    func applyChatGPTVoiceSession(_ session: ChatGPTVoiceSession) async {
        guard let databaseURL else {
            error = "Database is not ready."
            return
        }
        do {
            try AiSettingsStore.saveChatGPTVoiceSession(databaseURL: databaseURL, session: session)
            updateCredential(
                bucket: AiSettingsCredentialKeys.voice,
                field: AiSettingsCredentialKeys.voiceAuthentication,
                value: "chatgpt"
            )
            if let email = session.email {
                updateCredential(
                    bucket: AiSettingsCredentialKeys.voice,
                    field: AiSettingsCredentialKeys.chatGPTEmail,
                    value: email
                )
            }
            chatGPTVoiceConfigured = true
            chatGPTVoiceEmail = session.email ?? chatGPTVoiceEmail
            savedMessage = "ChatGPT sign-in saved for Realtime and GPT-Live."
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func signOutChatGPTVoice() async {
        guard let databaseURL else {
            error = "Database is not ready."
            return
        }
        do {
            try AiSettingsStore.clearChatGPTVoiceSession(databaseURL: databaseURL)
            await ChatGPTVoiceAuth.clearWebsiteData()
            updateCredential(
                bucket: AiSettingsCredentialKeys.voice,
                field: AiSettingsCredentialKeys.chatGPTEmail,
                value: ""
            )
            chatGPTVoiceConfigured = false
            chatGPTVoiceEmail = ""
            savedMessage = "ChatGPT sign-in removed."
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func setUiSoundsMuted(_ muted: Bool) {
        uiSoundsMuted = muted
        UiSoundsPreferences.isMuted = muted
        UiSounds.applyPreferences()
        savedMessage = nil
    }

    func setUiSoundsVolume(_ volume: Double) {
        uiSoundsVolume = volume
        UiSoundsPreferences.volume = volume
        UiSounds.applyPreferences()
        savedMessage = nil
    }

    func saveAiSettings() async -> Bool {
        guard let databaseURL else {
            error = "Database is not ready."
            return false
        }

        isSaving = true
        error = nil
        savedMessage = nil

        let payload = AiSettingsRecord(
            voiceProvider: "openai",
            voiceRealtimeProvider: nil,
            developerName: developerName,
            voiceAgentName: voiceAgentName,
            voiceAgentPersonality: voiceAgentPersonality,
            credentials: credentials
        )

        do {
            let display = try AiSettingsStore.save(databaseURL: databaseURL, payload: payload)
            developerName = display.settings.developerName
            voiceAgentName = display.settings.voiceAgentName
            voiceAgentPersonality = Self.displayedPersonality(display.settings)
            credentials = display.settings.credentials
            backendKeyConfigured = display.backendKeyConfigured
            codexCustomKeyConfigured = display.codexCustomKeyConfigured
            chatGPTVoiceConfigured = display.chatGPTVoiceConfigured
            chatGPTVoiceEmail = display.chatGPTVoiceEmail
            savedMessage = "Settings saved."
            isSaving = false
            return true
        } catch {
            self.error = error.localizedDescription
            isSaving = false
            return false
        }
    }

    func addPreviewDevice() async -> Bool {
        guard let databaseURL else {
            previewDeviceError = "Database is not ready."
            return false
        }

        guard let width = Int(newPreviewWidth.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            previewDeviceError = "Enter a valid width in pixels."
            return false
        }

        isSavingPreviewDevice = true
        previewDeviceError = nil

        do {
            previewDevices = try PreviewDevicesStore.add(
                databaseURL: databaseURL,
                label: newPreviewLabel,
                width: width
            )
            newPreviewLabel = ""
            newPreviewWidth = "1024"
            isSavingPreviewDevice = false
            return true
        } catch {
            previewDeviceError = error.localizedDescription
            isSavingPreviewDevice = false
            return false
        }
    }

    func choosePreviewWelcomeImage() async {
        guard let databaseURL else {
            previewWelcomeError = "Database is not ready."
            return
        }
        guard let sourcePath = PreviewWelcomeImagePicker.pickImagePath() else { return }

        isSavingPreviewWelcome = true
        previewWelcomeError = nil
        savedMessage = nil

        do {
            previewWelcomeImagePath = try PreviewWelcomeBackgroundStore.saveImage(
                databaseURL: databaseURL,
                sourcePath: sourcePath
            )
            savedMessage = "Preview background updated."
        } catch {
            previewWelcomeError = error.localizedDescription
        }
        isSavingPreviewWelcome = false
    }

    func removePreviewWelcomeImage() async {
        guard let databaseURL else {
            previewWelcomeError = "Database is not ready."
            return
        }

        isSavingPreviewWelcome = true
        previewWelcomeError = nil
        savedMessage = nil

        do {
            try PreviewWelcomeBackgroundStore.clear(databaseURL: databaseURL)
            previewWelcomeImagePath = nil
            savedMessage = "Preview background removed."
        } catch {
            previewWelcomeError = error.localizedDescription
        }
        isSavingPreviewWelcome = false
    }

    func exportProjects() async {
        guard let databaseURL else {
            projectsTransferError = "Database is not ready."
            return
        }
        guard let destination = ProjectExportImportService.pickExportDestination() else { return }

        isExportingProjects = true
        projectsTransferError = nil
        projectsTransferMessage = nil

        do {
            let counts = try ProjectExportImportService.exportAllProjects(
                databaseURL: databaseURL,
                destinationURL: destination,
                includeSpaceImages: includeSpaceImagesExport,
                includeWebuildfyData: includeWebuildfyDataExport
            )
            projectsTransferMessage =
                "Exported \(counts.projectCount) project\(counts.projectCount == 1 ? "" : "s") to \(destination.path)."
        } catch {
            projectsTransferError = error.localizedDescription
        }
        isExportingProjects = false
    }

    func beginProjectsImport() async {
        guard databaseURL != nil else {
            projectsTransferError = "Database is not ready."
            return
        }
        guard let archive = ProjectExportImportService.pickImportArchive() else { return }

        isPreparingProjectsImport = true
        projectsTransferError = nil
        projectsTransferMessage = nil

        do {
            let prepared = try ProjectExportImportService.prepareImport(from: archive)
            pendingProjectImport = (prepared.importId, prepared.summary)
        } catch {
            projectsTransferError = error.localizedDescription
        }
        isPreparingProjectsImport = false
    }

    func cancelProjectsImport() {
        if let pendingProjectImport {
            ProjectExportImportService.cancelImport(importId: pendingProjectImport.importId)
        }
        pendingProjectImport = nil
    }

    func completeProjectsImport(_ result: ProjectImportApplyResult) {
        pendingProjectImport = nil
        var parts: [String] = []
        if !result.imported.isEmpty {
            parts.append("Imported \(result.imported.count) project\(result.imported.count == 1 ? "" : "s").")
        }
        if !result.skipped.isEmpty {
            parts.append("Skipped \(result.skipped.count).")
        }
        if !result.errors.isEmpty {
            parts.append("\(result.errors.count) failed.")
        }
        projectsTransferMessage = parts.isEmpty ? "Import finished." : parts.joined(separator: " ")
    }

    func removePreviewDevice(id: String) async {
        guard let databaseURL else {
            previewDeviceError = "Database is not ready."
            return
        }

        previewDeviceError = nil
        do {
            previewDevices = try PreviewDevicesStore.remove(databaseURL: databaseURL, deviceId: id)
        } catch {
            previewDeviceError = error.localizedDescription
        }
    }
}
