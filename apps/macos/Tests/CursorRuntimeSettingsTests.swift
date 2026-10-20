import XCTest
@testable import WebuildfyMac

final class CursorRuntimeSettingsTests: XCTestCase {
    func testLegacySettingsKeepRustAndBridgeChoiceSurvivesMigration() throws {
        XCTAssertEqual(CursorRuntime.normalized(nil), .rust)
        XCTAssertEqual(CursorRuntime.normalized("bridge"), .bridge)
        let record = AiSettingsRecord(voiceProvider: "openai", voiceRealtimeProvider: nil,
            developerName: "", voiceAgentName: "Ivy", credentials: ["coding": ["cursorRuntime": "bridge", "cursorOutsideCommands": "rm, mkdir"]])
        let decoded = try JSONDecoder().decode(AiSettingsRecord.self, from: JSONEncoder().encode(record))
        let migrated = AiSettingsSchema.migrateCredentials(decoded.credentials)
        XCTAssertEqual(migrated["coding"]?["cursorRuntime"], "bridge")
        XCTAssertEqual(migrated["coding"]?["cursorOutsideCommands"], "rm, mkdir")
        XCTAssertEqual(AiSettingsSchema.normalizedCursorInteractionPolicy("ask"), .ask)
    }
}
