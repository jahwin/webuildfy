import XCTest
@testable import WebuildfyMac

final class CursorRuntimeSettingsTests: XCTestCase {
    func testRuntimeVersionLabelsDistinguishConfiguredAndRunning() {
        var info = CodingRuntimeInfo(["hostVersion": "0.1.0", "rustVersion": "0.1.0",
            "rustSchemaVersion": "1.0.38", "bridgeVersion": "1.0.39"])
        XCTAssertTrue(info.label(for: .bridge).contains("Not running"))
        info = CodingRuntimeInfo(["bridgeVersion": "1.0.39",
            "running": ["engine": "bridge", "version": "1.0.40", "protocol": "sdk.v1"]])
        XCTAssertTrue(info.label(for: .bridge).contains("Running: 1.0.40 · sdk.v1"))
        XCTAssertTrue(info.label(for: .rust).contains("Not running"))
    }

    func testProgressLinesSurviveSplitUTF8AndMultipleFrames() {
        var buffer = CodingAgentLineBuffer()
        let line = "{\"label\":\"Checking…\"}"
        let bytes = Array((line + "\n{\"kind\":\"event\"}\n").utf8)
        let split = bytes.firstIndex(of: 0xE2)! + 1
        XCTAssertTrue(buffer.append(Data(bytes[..<split])).isEmpty)
        XCTAssertEqual(buffer.append(Data(bytes[split...])), [line, "{\"kind\":\"event\"}"])
    }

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
