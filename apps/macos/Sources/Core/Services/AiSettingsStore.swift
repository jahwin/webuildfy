import Foundation

enum AiSettingsStore {
    private static let storageKey = "ai_settings"

    static func loadForDisplay(databaseURL: URL) throws -> AiSettingsDisplayData {
        let stored = try loadRaw(databaseURL: databaseURL)
        var credentials = AiSettingsSchema.migrateCredentials(stored.credentials)
        let openai = credentials[AiSettingsCredentialKeys.voice] ?? [:]
        let hasBackendKey = !(openai[AiSettingsCredentialKeys.backendApiKey] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        let chatGPTToken = (openai[AiSettingsCredentialKeys.chatGPTAccessToken] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let chatGPTEmail = (openai[AiSettingsCredentialKeys.chatGPTEmail] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var displayOpenai = openai
        displayOpenai[AiSettingsCredentialKeys.backendApiKey] = ""
        displayOpenai[AiSettingsCredentialKeys.chatGPTAccessToken] = ""
        credentials[AiSettingsCredentialKeys.voice] = displayOpenai

        var coding = credentials[AiSettingsCredentialKeys.coding] ?? [:]
        let hasCodexCustomKey = !(coding.removeValue(forKey: AiSettingsCredentialKeys.codexCustomApiKey) ?? "").isEmpty
        credentials[AiSettingsCredentialKeys.coding] = coding

        var display = stored
        display.credentials = credentials
        display.developerName = display.developerName.trimmingCharacters(in: .whitespacesAndNewlines)
        display.voiceAgentName = normalizedVoiceAgentName(display.voiceAgentName)

        return AiSettingsDisplayData(
            settings: display,
            backendKeyConfigured: hasBackendKey,
            codexCustomKeyConfigured: hasCodexCustomKey,
            chatGPTVoiceConfigured: !chatGPTToken.isEmpty,
            chatGPTVoiceEmail: chatGPTEmail
        )
    }

    static func save(databaseURL: URL, payload: AiSettingsRecord) throws -> AiSettingsDisplayData {
        let existing = try loadRaw(databaseURL: databaseURL)
        var mergedCredentials = AiSettingsSchema.migrateCredentials(existing.credentials)

        for bucketKey in [
            AiSettingsCredentialKeys.voice,
            AiSettingsCredentialKeys.openAiText,
            AiSettingsCredentialKeys.previewComputerUse,
            AiSettingsCredentialKeys.coding,
        ] {
            let incoming = payload.credentials[bucketKey] ?? [:]
            var bucket = mergedCredentials[bucketKey] ?? [:]
            for (fieldKey, value) in incoming {
                bucket[fieldKey] = value
            }

            if bucketKey == AiSettingsCredentialKeys.voice {
                let existingVoice = existing.credentials[AiSettingsCredentialKeys.voice] ?? [:]
                let nextBackend = (bucket[AiSettingsCredentialKeys.backendApiKey] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if nextBackend.isEmpty {
                    bucket[AiSettingsCredentialKeys.backendApiKey] =
                        existingVoice[AiSettingsCredentialKeys.backendApiKey]
                }
                let nextChatGPTToken = (bucket[AiSettingsCredentialKeys.chatGPTAccessToken] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if nextChatGPTToken.isEmpty {
                    bucket[AiSettingsCredentialKeys.chatGPTAccessToken] =
                        existingVoice[AiSettingsCredentialKeys.chatGPTAccessToken]
                }
                let nextChatGPTEmail = (bucket[AiSettingsCredentialKeys.chatGPTEmail] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if nextChatGPTEmail.isEmpty {
                    bucket[AiSettingsCredentialKeys.chatGPTEmail] =
                        existingVoice[AiSettingsCredentialKeys.chatGPTEmail]
                }
            }
            if bucketKey == AiSettingsCredentialKeys.coding {
                try updateCodexProvider(&bucket, incoming: incoming, existing: existing.credentials[bucketKey] ?? [:])
            }

            mergedCredentials[bucketKey] = bucket
        }

        var record = payload
        record.voiceProvider = "openai"
        record.voiceRealtimeProvider = nil
        record.developerName = payload.developerName.trimmingCharacters(in: .whitespacesAndNewlines)
        record.voiceAgentName = normalizedVoiceAgentName(payload.voiceAgentName)
        record.credentials = mergedCredentials

        try writeRecord(databaseURL: databaseURL, record: record)
        return try loadForDisplay(databaseURL: databaseURL)
    }

    static func loadRawVoiceValue(databaseURL: URL, field: String) throws -> String {
        let voice = try loadRaw(databaseURL: databaseURL).credentials[AiSettingsCredentialKeys.voice] ?? [:]
        return (voice[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func saveChatGPTVoiceSession(databaseURL: URL, session: ChatGPTVoiceSession) throws {
        var record = try loadRaw(databaseURL: databaseURL)
        var voice = record.credentials[AiSettingsCredentialKeys.voice] ?? [:]
        voice[AiSettingsCredentialKeys.voiceAuthentication] = "chatgpt"
        voice[AiSettingsCredentialKeys.chatGPTAccessToken] = session.accessToken
        if let email = session.email, !email.isEmpty {
            voice[AiSettingsCredentialKeys.chatGPTEmail] = email
        }
        record.credentials[AiSettingsCredentialKeys.voice] = voice
        try writeRecord(databaseURL: databaseURL, record: record)
    }

    static func clearChatGPTVoiceSession(databaseURL: URL) throws {
        var record = try loadRaw(databaseURL: databaseURL)
        var voice = record.credentials[AiSettingsCredentialKeys.voice] ?? [:]
        voice[AiSettingsCredentialKeys.chatGPTAccessToken] = ""
        voice[AiSettingsCredentialKeys.chatGPTEmail] = ""
        record.credentials[AiSettingsCredentialKeys.voice] = voice
        try writeRecord(databaseURL: databaseURL, record: record)
    }

    private static func writeRecord(databaseURL: URL, record: AiSettingsRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        guard let json = String(data: data, encoding: .utf8) else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Failed to encode AI settings.")
        }
        try SettingsKeyValueStore.writeValue(databaseURL: databaseURL, key: storageKey, value: json)
    }

    static func codingCredentials(databaseURL: URL) throws -> [String: String] {
        let record = try loadRaw(databaseURL: databaseURL)
        return AiSettingsSchema.codingCredentials(
            record.credentials[AiSettingsCredentialKeys.coding] ?? [:],
            text: record.credentials[AiSettingsCredentialKeys.openAiText] ?? [:]
        )
    }

    private static func updateCodexProvider(
        _ coding: inout [String: String], incoming: [String: String], existing: [String: String]
    ) throws {
        let urlKey = AiSettingsCredentialKeys.codexCustomBaseUrl
        let apiKey = AiSettingsCredentialKeys.codexCustomApiKey
        let modelKey = AiSettingsCredentialKeys.codexCustomModel
        let baseURL = (coding[urlKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let savedURL = (existing[urlKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let newKey = (incoming[apiKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = newKey.isEmpty && savedURL == baseURL ? (existing[apiKey] ?? "") : newKey
        let model = (coding[modelKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if CursorRuntime.normalized(coding[AiSettingsCredentialKeys.cursorRuntime]) == .codex,
           coding[AiSettingsCredentialKeys.codexProvider] == "custom" {
            guard let url = URLComponents(string: baseURL),
                  let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
            else {
                throw SettingsKeyValueStore.StoreError.queryFailed("Enter a valid HTTP or HTTPS base URL for the custom Codex provider.")
            }
            guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw SettingsKeyValueStore.StoreError.queryFailed("Enter an API key for this Codex provider URL.")
            }
            guard !model.isEmpty else {
                throw SettingsKeyValueStore.StoreError.queryFailed("Enter the model ID for the custom Codex provider.")
            }
        }
        coding[urlKey] = baseURL.isEmpty ? nil : baseURL
        coding[apiKey] = key.isEmpty ? nil : key
        coding[modelKey] = model.isEmpty ? nil : model
    }

    private static func loadRaw(databaseURL: URL) throws -> AiSettingsRecord {
        guard let json = try SettingsKeyValueStore.readValue(databaseURL: databaseURL, key: storageKey),
              !json.isEmpty
        else {
            return .empty
        }

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(AiSettingsRecord.self, from: Data(json.utf8))
        var record = decoded
        record.credentials = AiSettingsSchema.migrateCredentials(decoded.credentials)
        record.voiceProvider = "openai"
        return record
    }

    private static func normalizedVoiceAgentName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AiSettingsDefaults.voiceAgentName : trimmed
    }
}
