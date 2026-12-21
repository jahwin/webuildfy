import CryptoKit
import Foundation

enum MobileVoiceBridge {
    @MainActor
    static func handle(
        box: String,
        key: Data,
        session: String,
        command: String,
        workspace: ProjectWorkspaceViewModel
    ) async -> String? {
        guard let encrypted = Data(base64Encoded: box),
              let sealed = try? AES.GCM.SealedBox(combined: encrypted),
              let data = try? AES.GCM.open(sealed, using: SymmetricKey(data: key),
                                          authenticating: context(session, command, "request")),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        let response: [String: Any]
        do {
            switch request["operation"] as? String {
            case "configuration":
                response = ["ok": true, "configuration": try await configuration(for: workspace)]
            case "tool":
                guard let name = request["name"] as? String, VoiceAgentToolCatalog.names.contains(name),
                      let args = request["arguments"] as? [String: Any] else {
                    throw VoiceAgentError("The requested workspace tool is unavailable.")
                }
                let target = workspace.captureVoiceEditorTarget()
                let output = await workspace.executeVoiceTool(
                    name: name, arguments: args, editorTarget: target, isRemote: true
                )
                response = ["ok": true, "output": String(decoding: output.utf8.prefix(32_000), as: UTF8.self)]
            case "transcript":
                guard let role = request["role"] as? String, ["user", "assistant"].contains(role),
                      let text = request["text"] as? String else {
                    throw VoiceAgentError("The transcript event is invalid.")
                }
                workspace.appendVoiceTranscript(role: role, text: String(decoding: text.utf8.prefix(4_000), as: UTF8.self))
                response = ["ok": true]
            default:
                throw VoiceAgentError("The requested voice operation is unavailable.")
            }
        } catch {
            response = ["ok": false, "error": error.localizedDescription]
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: response),
              payload.count <= 89_000,
              let encryptedReply = try? AES.GCM.seal(payload, using: SymmetricKey(data: key),
                                                     authenticating: context(session, command, "reply"))
        else { return nil }
        return encryptedReply.combined?.base64EncodedString()
    }

    @MainActor
    private static func configuration(for workspace: ProjectWorkspaceViewModel) async throws -> [String: Any] {
        guard let project = workspace.project else { throw VoiceAgentError("Open a project on the Mac first.") }
        let settings = try await VoiceAgentController.resolvedSettings(databaseURL: workspace.workspaceDatabaseURL)
        let personality = VoiceAgentPersonality.resolve(saved: settings.personality, developerName: settings.developerName)
        let awareness = String(decoding: workspace.voiceAwarenessText(includeProjectMemory: false).utf8.prefix(6_000), as: UTF8.self)
        let memory = String(decoding: workspace.projectMemoryContext().utf8.prefix(8_000), as: UTF8.self)
        let context = [awareness, memory].filter { !$0.isEmpty }.joined(separator: "\n\n")
        var config: [String: Any] = [
            "mode": settings.mode.rawValue,
            "apiKey": settings.apiKey,
            "voice": settings.voice,
            "model": settings.mode == .gptLive ? settings.liveModel : settings.realtimeModel,
        ]
        if settings.mode == .gptLive {
            guard !settings.backendAPIKey.isEmpty else {
                throw VoiceAgentError("Configure the GPT-Live backend API key in Mac Settings.")
            }
            config["instructions"] = VoiceAgentInstructions.gptLiveConversation(
                project: project, developerName: settings.developerName, voiceAgentName: settings.voiceAgentName,
                personality: personality, awareness: memory
            )
            config["backendInstructions"] = VoiceAgentInstructions.gptLiveBackend(
                project: project, voiceAgentName: settings.voiceAgentName, awareness: context
            )
            config["tools"] = VoiceAgentToolCatalog.definitions.map { $0.chatPayload() }
            config["backendBaseURL"] = settings.backendBaseURL
            config["backendModel"] = settings.backendModel
            config["backendAPIKey"] = settings.backendAPIKey
        } else {
            config["instructions"] = VoiceAgentInstructions.realtime(
                project: project, developerName: settings.developerName, voiceAgentName: settings.voiceAgentName,
                personality: personality, awareness: context
            )
            config["tools"] = VoiceAgentToolCatalog.definitions.map { $0.realtimePayload() }
        }
        return config
    }

    private static func context(_ session: String, _ command: String, _ direction: String) -> Data {
        Data("webuildfy.voice.v1:\(session):\(command):\(direction)".utf8)
    }
}
