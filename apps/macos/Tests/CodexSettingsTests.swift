import XCTest
@testable import WebuildfyMac

final class CodexSettingsTests: XCTestCase {
    func testCodexChoiceAndSettingsPersistWithoutChangingCursorCredentials() throws {
        let coding = ["cursorRuntime": "codex", "cursorApiKey": "cursor-key", "cursorAgentModel": "composer-2.5",
            "codexModel": "test-model", "codexSandbox": "read-only", "codexTimeoutSeconds": "900"]
        let record = AiSettingsRecord(voiceProvider: "openai", voiceRealtimeProvider: nil,
            developerName: "", voiceAgentName: "Ivy", credentials: ["coding": coding])
        let decoded = try JSONDecoder().decode(AiSettingsRecord.self, from: JSONEncoder().encode(record))
        let migrated = AiSettingsSchema.migrateCredentials(decoded.credentials)["coding"]!
        XCTAssertEqual(migrated, coding)
        XCTAssertEqual(CursorRuntime.normalized(migrated["cursorRuntime"]), .codex)
        let request = AiSettingsSchema.codingCredentials(migrated)
        XCTAssertEqual(request["runtime"], "codex")
        XCTAssertEqual(request["apiKey"], "")
        XCTAssertEqual(request["codexModel"], "test-model")
        XCTAssertEqual(request["codexSandbox"], "read-only")
        XCTAssertEqual(request["codexTimeoutSeconds"], "900")
    }

    func testExistingCursorSettingsStillProduceTheSameRuntimeOptions() {
        let request = AiSettingsSchema.codingCredentials(["cursorApiKey": "key", "cursorInteractionPolicy": "ask"])
        XCTAssertEqual(request["runtime"], "rust")
        XCTAssertEqual(request["apiKey"], "key")
        XCTAssertEqual(request["interactionPolicy"], "ask")
        XCTAssertEqual(request["outsideCommands"], "rm, mkdir")
        let bridge = AiSettingsSchema.codingCredentials(["cursorRuntime": "bridge", "cursorInteractionPolicy": "ask"])
        XCTAssertEqual(bridge["interactionPolicy"], "approve")
        XCTAssertEqual(bridge["outsideCommands"], "")
    }

    func testVoiceSignInUsesTheChatGPTAccountWithoutCustomProviderCredentials() {
        let request = AiSettingsSchema.voiceCodexCredentials([
            "cursorRuntime": "codex", "codexProvider": "custom",
            "codexCustomBaseUrl": "https://provider.example.test", "codexCustomApiKey": "provider-key",
            "codexExecutable": "/test/codex",
        ])
        XCTAssertEqual(request["runtime"], "codex")
        XCTAssertEqual(request["codexProvider"], "chatgpt")
        XCTAssertEqual(request["codexCustomApiKey"], "")
        XCTAssertEqual(request["codexCustomBaseUrl"], "")
        XCTAssertEqual(request["codexExecutable"], "/test/codex")
    }

    func testChatGPTAccountLimitsUseRemainingPercentageAndUnknownStaysUnknown() throws {
        let snapshot = try XCTUnwrap(CodexAccountSnapshot([
            "account": ["authenticated": true, "authMode": "chatgpt", "email": "tester@example.test", "planType": "plus"],
            "rateLimits": ["rateLimitsByLimitId": ["codex": ["primary": ["usedPercent": 20]]]],
        ]))
        XCTAssertTrue(snapshot.authenticated)
        XCTAssertEqual(snapshot.plan, "plus")
        XCTAssertEqual(snapshot.limits, ["codex · Primary: 80% remaining"])
        let unknown = try XCTUnwrap(CodexAccountSnapshot(["account": ["authenticated": false]]))
        XCTAssertNil(unknown.plan)
        XCTAssertTrue(unknown.limits.isEmpty)
    }

    func testDeviceLoginKeepsOnlyTheManagedLoginLinkAndCode() throws {
        let login = try XCTUnwrap(CodexLogin(["loginId": "login", "verificationUrl": "https://auth.openai.com/codex/device", "userCode": "ABCD-1234"]))
        XCTAssertEqual(login.id, "login")
        XCTAssertEqual(login.userCode, "ABCD-1234")
        XCTAssertEqual(login.url, "https://auth.openai.com/codex/device")
    }
}
