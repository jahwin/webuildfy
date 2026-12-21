import XCTest
@testable import WebuildfyMac

final class ChatGPTVoiceAuthTests: XCTestCase {
    func testParseSessionReadsAccessTokenAndEmail() throws {
        let json = """
        {"user":{"email":"tester@example.test"},"accessToken":"session-token","expires":"2099-01-01T00:00:00.000Z"}
        """
        let session = try XCTUnwrap(ChatGPTVoiceAuth.parseSessionJSON(json))
        XCTAssertEqual(session.accessToken, "session-token")
        XCTAssertEqual(session.email, "tester@example.test")
    }

    func testParseSessionAcceptsSnakeCaseToken() throws {
        let session = try XCTUnwrap(ChatGPTVoiceAuth.parseSession(["access_token": "abc123"]))
        XCTAssertEqual(session.accessToken, "abc123")
        XCTAssertNil(session.email)
    }

    func testParseSessionIgnoresLoggedOutPayload() {
        XCTAssertNil(ChatGPTVoiceAuth.parseSession(["user": NSNull()]))
        XCTAssertNil(ChatGPTVoiceAuth.parseSessionJSON("{}"))
        XCTAssertNil(ChatGPTVoiceAuth.parseSessionJSON(""))
    }

    func testExpiredJWTIsRejectedAndOpaqueTokensStayUsable() {
        XCTAssertTrue(ChatGPTVoiceAuth.isUsableAccessToken("sk-opaque"))
        XCTAssertFalse(ChatGPTVoiceAuth.isUsableAccessToken(""))
        XCTAssertFalse(ChatGPTVoiceAuth.isUsableAccessToken(jwt(exp: Date().addingTimeInterval(-120).timeIntervalSince1970)))
        XCTAssertTrue(ChatGPTVoiceAuth.isUsableAccessToken(jwt(exp: Date().addingTimeInterval(3_600).timeIntervalSince1970)))
    }

    @MainActor
    func testChatGPTSignInTokenIsUsedForRealtimeAndLive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chatgpt-voice-\(UUID()).db")
        defer { try? FileManager.default.removeItem(at: url) }
        try SQLiteDatabaseBootstrap.bootstrap(at: url)

        _ = try AiSettingsStore.save(
            databaseURL: url,
            payload: AiSettingsRecord(
                voiceProvider: "openai",
                voiceRealtimeProvider: nil,
                developerName: "",
                voiceAgentName: "Ivy",
                credentials: [
                    "openai": [
                        "openaiApiKey": "platform-key",
                        "openaiVoiceApi": "realtime",
                        "openaiVoiceAuthentication": "chatgpt",
                    ],
                ]
            )
        )
        try AiSettingsStore.saveChatGPTVoiceSession(
            databaseURL: url,
            session: ChatGPTVoiceSession(accessToken: "chatgpt-bearer", email: "tester@example.test")
        )

        let display = try AiSettingsStore.loadForDisplay(databaseURL: url)
        XCTAssertTrue(display.chatGPTVoiceConfigured)
        XCTAssertEqual(display.chatGPTVoiceEmail, "tester@example.test")
        XCTAssertEqual(display.settings.credentials["openai"]?["openaiChatGPTAccessToken"], "")

        let realtime = try VoiceAgentController.loadSettings(databaseURL: url)
        XCTAssertEqual(realtime.mode, .realtime)
        XCTAssertTrue(realtime.usesChatGPT)
        XCTAssertEqual(realtime.apiKey, "chatgpt-bearer")

        _ = try AiSettingsStore.save(
            databaseURL: url,
            payload: AiSettingsRecord(
                voiceProvider: "openai",
                voiceRealtimeProvider: nil,
                developerName: display.settings.developerName,
                voiceAgentName: display.settings.voiceAgentName,
                credentials: display.settings.credentials.merging([
                    "openai": display.settings.credentials["openai"]!.merging(["openaiVoiceApi": "gpt-live"]) { _, new in new },
                ]) { _, new in new }
            )
        )

        let live = try VoiceAgentController.loadSettings(databaseURL: url)
        XCTAssertEqual(live.mode, .gptLive)
        XCTAssertTrue(live.usesChatGPT)
        XCTAssertEqual(live.apiKey, "chatgpt-bearer")
        XCTAssertEqual(
            try AiSettingsStore.loadRawVoiceValue(databaseURL: url, field: AiSettingsCredentialKeys.chatGPTAccessToken),
            "chatgpt-bearer"
        )
    }

    private func jwt(exp: TimeInterval) -> String {
        let payload = Data("{\"exp\":\(Int(exp))}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "aaa.\(payload).sig"
    }
}
