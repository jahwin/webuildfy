import Foundation

enum CursorRuntime: String, CaseIterable, Identifiable, Hashable {
    case rust
    case bridge
    case codex

    var id: String { rawValue }
    var label: String {
        switch self {
        case .rust: "Rust SDK"
        case .bridge: "Official Cursor bridge"
        case .codex: "OpenAI Codex"
        }
    }

    /// Keep existing installations on their current engine until explicitly changed.
    static func normalized(_ raw: String?) -> CursorRuntime {
        CursorRuntime(rawValue: raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? .rust
    }
}

enum CursorInteractionPolicy: String, CaseIterable, Identifiable, Hashable {
    case approve
    case deny
    case ask

    var id: String { rawValue }

    var label: String {
        switch self {
        case .approve: "Auto-approve prompts"
        case .deny: "Auto-deny prompts"
        case .ask: "Ask before actions"
        }
    }
}

enum CursorWebFetchPolicy: String, CaseIterable, Identifiable, Hashable {
    case allow
    case deny

    var id: String { rawValue }

    var label: String {
        switch self {
        case .allow: "Allow web fetch"
        case .deny: "Block web fetch"
        }
    }
}

enum VoiceApiMode: String, CaseIterable, Identifiable, Hashable {
    case gptLive = "gpt-live"
    case realtime = "realtime"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gptLive: "GPT-Live (gpt-live-1)"
        case .realtime: "OpenAI Realtime"
        }
    }
}

struct AiSettingsRecord: Codable, Equatable {
    var voiceProvider: String
    var voiceRealtimeProvider: String?
    var developerName: String
    var voiceAgentName: String
    /// Spoken personality. Empty means the built-in voice-agent prompt.
    var voiceAgentPersonality: String
    var credentials: [String: [String: String]]

    static let empty = AiSettingsRecord(
        voiceProvider: "openai",
        voiceRealtimeProvider: nil,
        developerName: "",
        voiceAgentName: AiSettingsDefaults.voiceAgentName,
        voiceAgentPersonality: "",
        credentials: [:]
    )

    enum CodingKeys: String, CodingKey {
        case voiceProvider
        case voiceRealtimeProvider
        case developerName
        case voiceAgentName
        case voiceAgentPersonality
        case credentials
    }

    init(
        voiceProvider: String,
        voiceRealtimeProvider: String?,
        developerName: String,
        voiceAgentName: String,
        voiceAgentPersonality: String = "",
        credentials: [String: [String: String]]
    ) {
        self.voiceProvider = voiceProvider
        self.voiceRealtimeProvider = voiceRealtimeProvider
        self.developerName = developerName
        self.voiceAgentName = voiceAgentName
        self.voiceAgentPersonality = voiceAgentPersonality
        self.credentials = credentials
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        voiceProvider = try container.decodeIfPresent(String.self, forKey: .voiceProvider) ?? "openai"
        voiceRealtimeProvider = try container.decodeIfPresent(String.self, forKey: .voiceRealtimeProvider)
        developerName = try container.decodeIfPresent(String.self, forKey: .developerName) ?? ""
        voiceAgentName = try container.decodeIfPresent(String.self, forKey: .voiceAgentName) ?? AiSettingsDefaults.voiceAgentName
        voiceAgentPersonality = try container.decodeIfPresent(String.self, forKey: .voiceAgentPersonality) ?? ""
        credentials = try container.decodeIfPresent([String: [String: String]].self, forKey: .credentials) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(voiceProvider, forKey: .voiceProvider)
        try container.encodeIfPresent(voiceRealtimeProvider, forKey: .voiceRealtimeProvider)
        try container.encode(developerName, forKey: .developerName)
        try container.encode(voiceAgentName, forKey: .voiceAgentName)
        try container.encode(voiceAgentPersonality, forKey: .voiceAgentPersonality)
        try container.encode(credentials, forKey: .credentials)
    }
}

struct AiSettingsDisplayData: Equatable {
    var settings: AiSettingsRecord
    var backendKeyConfigured: Bool
    var codexCustomKeyConfigured: Bool
    var chatGPTVoiceConfigured: Bool
    var chatGPTVoiceEmail: String
}

enum AiSettingsDefaults {
    static let voiceAgentName = "Ivy"
    static let liveModel = "gpt-live-1"
    static let liveBackendModel = "deepseek-chat"
    static let liveBackendBaseURL = "https://api.deepseek.com"
    static let realtimeModel = "gpt-realtime"
    static let realtimeVoice = "marin"
    static let defaultVoiceApiMode: VoiceApiMode = .realtime
}

enum AiSettingsCredentialKeys {
    static let voice = "openai"
    static let openAiText = "openaiText"
    static let previewComputerUse = "previewComputerUse"
    static let coding = "coding"
    static let voiceApiKey = "openaiApiKey"
    static let voiceAuthentication = "openaiVoiceAuthentication"
    static let chatGPTAccessToken = "openaiChatGPTAccessToken"
    static let chatGPTEmail = "openaiChatGPTEmail"
    static let backendApiKey = "openaiLiveBackendApiKey"
    static let cursorRuntime = "cursorRuntime"
    static let cursorInteractionPolicy = "cursorInteractionPolicy"
    static let cursorWebFetch = "cursorWebFetch"
    static let cursorOutsideCommands = "cursorOutsideCommands"
    static let codexExecutable = "codexExecutable"
    static let codexModel = "codexModel"
    static let codexProvider = "codexProvider"
    static let codexCustomBaseUrl = "codexCustomBaseUrl"
    static let codexCustomApiKey = "codexCustomApiKey"
    static let codexCustomModel = "codexCustomModel"
    static let codexEffort = "codexEffort"
    static let codingFullAccess = "codingFullAccess"
    static let codexSandbox = "codexSandbox"
    static let codexTimeoutSeconds = "codexTimeoutSeconds"
}

struct AiCredentialField: Identifiable {
    let id: String
    let key: String
    let label: String
    let placeholder: String?
    let isSecure: Bool
    let help: String?
}

enum AiSettingsSchema {
    private static let voiceShared: [AiCredentialField] = [
        AiCredentialField(id: AiSettingsCredentialKeys.voiceApiKey, key: AiSettingsCredentialKeys.voiceApiKey, label: "OpenAI API Key", placeholder: nil, isSecure: true, help: nil),
        AiCredentialField(
            id: "openaiRealtimeVoice",
            key: "openaiRealtimeVoice",
            label: "Voice",
            placeholder: AiSettingsDefaults.realtimeVoice,
            isSecure: false,
            help: "Output voice for GPT-Live and Realtime sessions (e.g. marin, gleam, quartz)."
        ),
    ]

    private static let gptLiveFields: [AiCredentialField] = [
        AiCredentialField(
            id: "openaiLiveModel",
            key: "openaiLiveModel",
            label: "GPT-Live Model",
            placeholder: AiSettingsDefaults.liveModel,
            isSecure: false,
            help: nil
        ),
        AiCredentialField(
            id: "openaiLiveBackendBaseUrl",
            key: "openaiLiveBackendBaseUrl",
            label: "Backend Base URL",
            placeholder: AiSettingsDefaults.liveBackendBaseURL,
            isSecure: false,
            help: "OpenAI-compatible backend endpoint. For DeepSeek, use https://api.deepseek.com."
        ),
        AiCredentialField(
            id: "openaiLiveBackendApiKey",
            key: "openaiLiveBackendApiKey",
            label: "Backend API Key",
            placeholder: nil,
            isSecure: true,
            help: "Stored locally and never shown again after save. Leave blank to keep the existing key."
        ),
        AiCredentialField(
            id: "openaiLiveBackendModel",
            key: "openaiLiveBackendModel",
            label: "Backend Model",
            placeholder: AiSettingsDefaults.liveBackendModel,
            isSecure: false,
            help: "OpenAI-compatible model used for delegated reasoning and coding tools."
        ),
    ]

    private static let realtimeOnly: [AiCredentialField] = [
        AiCredentialField(
            id: "openaiRealtimeModel",
            key: "openaiRealtimeModel",
            label: "Realtime Model",
            placeholder: AiSettingsDefaults.realtimeModel,
            isSecure: false,
            help: nil
        ),
    ]

    static let openAiTextFields: [AiCredentialField] = [
        AiCredentialField(id: "openaiTextBaseUrl", key: "openaiTextBaseUrl", label: "Base URL", placeholder: "https://api.openai.com/v1", isSecure: false, help: nil),
        AiCredentialField(id: "openaiTextApiKey", key: "openaiTextApiKey", label: "API Key", placeholder: nil, isSecure: true, help: nil),
        AiCredentialField(
            id: "openaiTextModel",
            key: "openaiTextModel",
            label: "Model",
            placeholder: "gpt-4.1-mini",
            isSecure: false,
            help: "Used for commit messages, task summaries, approval explanations, and project memory."
        ),
    ]

    static let previewComputerUseFields: [AiCredentialField] = [
        AiCredentialField(
            id: "previewComputerUseBaseUrl",
            key: "previewComputerUseBaseUrl",
            label: "Base URL",
            placeholder: "https://api.openai.com/v1",
            isSecure: false,
            help: "OpenAI-compatible endpoint used only by preview computer use."
        ),
        AiCredentialField(id: "previewComputerUseApiKey", key: "previewComputerUseApiKey", label: "API Key", placeholder: nil, isSecure: true, help: nil),
        AiCredentialField(
            id: "previewComputerUseModel",
            key: "previewComputerUseModel",
            label: "Model",
            placeholder: "gpt-4.1-mini",
            isSecure: false,
            help: "Text model that reads a DOM snapshot and interacts with the live preview."
        ),
    ]

    static let codingAgentFields: [AiCredentialField] = [
        AiCredentialField(id: "cursorApiKey", key: "cursorApiKey", label: "Cursor API Key", placeholder: nil, isSecure: true, help: nil),
        AiCredentialField(id: "cursorAgentModel", key: "cursorAgentModel", label: "Cursor Agent Model", placeholder: "composer-2.5", isSecure: false, help: nil),
        AiCredentialField(id: "cursorAgentModelParameters", key: "cursorAgentModelParameters", label: "Model parameters", placeholder: "[]", isSecure: false, help: "Optional model settings as id/value pairs, for example [{\"id\":\"fast\",\"value\":\"true\"}]."),
    ]

    static let codexFields: [AiCredentialField] = [
        AiCredentialField(id: "codexExecutable", key: "codexExecutable", label: "Codex executable", placeholder: "Automatic (bundled or installed codex)", isSecure: false, help: "Optional absolute path to the official Codex executable. Install Codex if it is not bundled with this app."),
        AiCredentialField(id: "codexModel", key: "codexModel", label: "Codex model", placeholder: "Codex default", isSecure: false, help: "Leave blank to use Codex’s default model. Access depends on your ChatGPT account."),
        AiCredentialField(id: "codexTimeoutSeconds", key: "codexTimeoutSeconds", label: "Task timeout (seconds)", placeholder: "1800", isSecure: false, help: "Between 30 and 86400 seconds. A timed-out task is interrupted."),
    ]

    static let codexCustomFields: [AiCredentialField] = [
        AiCredentialField(id: AiSettingsCredentialKeys.codexCustomBaseUrl, key: AiSettingsCredentialKeys.codexCustomBaseUrl,
            label: "Base URL", placeholder: "https://api.deepseek.com", isSecure: false,
            help: "Use the provider’s base URL for the Responses API."),
        AiCredentialField(id: AiSettingsCredentialKeys.codexCustomApiKey, key: AiSettingsCredentialKeys.codexCustomApiKey,
            label: "API key", placeholder: nil, isSecure: true,
            help: "Leave blank to keep the saved key for this URL."),
        AiCredentialField(id: AiSettingsCredentialKeys.codexCustomModel, key: AiSettingsCredentialKeys.codexCustomModel,
            label: "Model ID", placeholder: "deepseek-flash", isSecure: false,
            help: "Enter the model ID from your provider."),
    ]

    static func codingCredentials(_ coding: [String: String], text: [String: String] = [:]) -> [String: String] {
        let runtime = CursorRuntime.normalized(coding[AiSettingsCredentialKeys.cursorRuntime])
        let customCodex = runtime == .codex && coding[AiSettingsCredentialKeys.codexProvider] == "custom"
        let fullAccess = coding[AiSettingsCredentialKeys.codingFullAccess] == "true"
        let outside = coding[AiSettingsCredentialKeys.cursorOutsideCommands]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The Cursor SDK uses the default blocklist for a blank value. A comma represents an empty list.
        let outsideCommands = fullAccess ? "," : (outside.isEmpty ? "rm, mkdir" : outside)
        return [
            "runtime": runtime.rawValue,
            "apiKey": runtime == .codex ? "" : (coding["cursorApiKey"] ?? ""),
            "model": coding["cursorAgentModel"] ?? "",
            "modelParameters": coding["cursorAgentModelParameters"] ?? "",
            "fullAccess": fullAccess ? "true" : "false",
            "interactionPolicy": runtime == .rust && !fullAccess ? normalizedCursorInteractionPolicy(coding[AiSettingsCredentialKeys.cursorInteractionPolicy]).rawValue : "approve",
            "webFetch": runtime == .rust && !fullAccess ? normalizedCursorWebFetch(coding[AiSettingsCredentialKeys.cursorWebFetch]).rawValue : "allow",
            "outsideCommands": runtime == .rust ? outsideCommands : "",
            "codexExecutable": coding[AiSettingsCredentialKeys.codexExecutable] ?? "",
            "codexModel": coding[customCodex ? AiSettingsCredentialKeys.codexCustomModel : AiSettingsCredentialKeys.codexModel] ?? "",
            "codexProvider": customCodex ? "custom" : "chatgpt",
            "codexCustomBaseUrl": customCodex ? (coding[AiSettingsCredentialKeys.codexCustomBaseUrl] ?? "") : "",
            "codexCustomApiKey": customCodex ? (coding[AiSettingsCredentialKeys.codexCustomApiKey] ?? "") : "",
            "codexEffort": coding[AiSettingsCredentialKeys.codexEffort] ?? "",
            "codexSandbox": fullAccess ? "danger-full-access" : (coding[AiSettingsCredentialKeys.codexSandbox] ?? "workspace-write"),
            "codexTimeoutSeconds": coding[AiSettingsCredentialKeys.codexTimeoutSeconds] ?? "",
            "textApiKey": text["openaiTextApiKey"] ?? "",
            "textBaseUrl": text["openaiTextBaseUrl"] ?? "",
            "textModel": text["openaiTextModel"] ?? "",
        ]
    }

    static func voiceCodexCredentials(_ coding: [String: String]) -> [String: String] {
        var account = coding
        account[AiSettingsCredentialKeys.cursorRuntime] = "codex"
        account[AiSettingsCredentialKeys.codexProvider] = "chatgpt"
        return codingCredentials(account)
    }

    static func voiceCredentialFields(mode: VoiceApiMode) -> [AiCredentialField] {
        switch mode {
        case .realtime:
            return voiceShared + realtimeOnly
        case .gptLive:
            return voiceShared + gptLiveFields
        }
    }

    static func normalizeVoiceApiMode(
        storedValue: String?,
        liveModel: String?,
        realtimeModel: String?
    ) -> VoiceApiMode {
        let mode = (storedValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mode == VoiceApiMode.realtime.rawValue { return .realtime }
        if mode == VoiceApiMode.gptLive.rawValue { return .gptLive }

        let live = (liveModel ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let realtime = (realtimeModel ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if live.hasPrefix("gpt-live") { return .gptLive }
        if !realtime.isEmpty, !realtime.hasPrefix("gpt-live") { return .realtime }
        return AiSettingsDefaults.defaultVoiceApiMode
    }

    static func normalizedCursorInteractionPolicy(_ raw: String?) -> CursorInteractionPolicy {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "deny", "reject": .deny
        case "ask", "interactive": .ask
        default: .approve
        }
    }

    static func normalizedCursorWebFetch(_ raw: String?) -> CursorWebFetchPolicy {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "deny", "block", "reject": .deny
        default: .allow
        }
    }

    static func migrateCredentials(_ raw: [String: [String: String]]) -> [String: [String: String]] {
        var openai = raw[AiSettingsCredentialKeys.voice] ?? [:]
        var openaiText = raw[AiSettingsCredentialKeys.openAiText] ?? [:]
        let preview = raw[AiSettingsCredentialKeys.previewComputerUse] ?? [:]
        let coding = raw[AiSettingsCredentialKeys.coding] ?? [:]

        for legacyKey in ["livekit", "full_duplex_live", "sesame"] {
            let legacy = raw[legacyKey] ?? [:]
            for (fieldKey, value) in legacy {
                guard openai[fieldKey]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { continue }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    openai[fieldKey] = trimmed
                }
            }
        }

        if openaiText["openaiTextModel"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
           let legacySmall = openai["openaiSmallModel"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !legacySmall.isEmpty
        {
            openaiText["openaiTextModel"] = legacySmall
        }

        return [
            AiSettingsCredentialKeys.voice: openai,
            AiSettingsCredentialKeys.openAiText: openaiText,
            AiSettingsCredentialKeys.previewComputerUse: preview,
            AiSettingsCredentialKeys.coding: coding,
        ]
    }
}
