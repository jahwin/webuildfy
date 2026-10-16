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

        var displayOpenai = openai
        displayOpenai[AiSettingsCredentialKeys.backendApiKey] = ""
        credentials[AiSettingsCredentialKeys.voice] = displayOpenai

        var display = stored
        display.credentials = credentials
        display.developerName = display.developerName.trimmingCharacters(in: .whitespacesAndNewlines)
        display.voiceAgentName = normalizedVoiceAgentName(display.voiceAgentName)

        return AiSettingsDisplayData(settings: display, backendKeyConfigured: hasBackendKey)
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
                let nextBackend = (bucket[AiSettingsCredentialKeys.backendApiKey] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if nextBackend.isEmpty {
                    bucket[AiSettingsCredentialKeys.backendApiKey] =
                        existing.credentials[AiSettingsCredentialKeys.voice]?[AiSettingsCredentialKeys.backendApiKey]
                }
            }

            mergedCredentials[bucketKey] = bucket
        }

        var record = payload
        record.voiceProvider = "openai"
        record.voiceRealtimeProvider = nil
        record.developerName = payload.developerName.trimmingCharacters(in: .whitespacesAndNewlines)
        record.voiceAgentName = normalizedVoiceAgentName(payload.voiceAgentName)
        record.credentials = mergedCredentials

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        guard let json = String(data: data, encoding: .utf8) else {
            throw SettingsKeyValueStore.StoreError.queryFailed("Failed to encode AI settings.")
        }
        try SettingsKeyValueStore.writeValue(databaseURL: databaseURL, key: storageKey, value: json)
        return try loadForDisplay(databaseURL: databaseURL)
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
