import Foundation
import XCTest
@testable import WebuildfyMac

final class VoiceSessionRecoveryTests: XCTestCase {
    func testRealtimeContextRestoresTurnOrderAndUsesFinalTranscriptOnce() throws {
        var context = VoiceConversationContext()
        context.record(role: "user", text: "", itemID: "input")
        context.record(role: "assistant", text: "I will check ", itemID: "output")
        context.record(role: "user", text: "Use ", itemID: "input")
        context.record(role: "user", text: "Use the dashboard route.", itemID: "input", complete: true)
        context.record(role: "assistant", text: "the dashboard.", itemID: "output")
        context.record(role: "user", text: "", itemID: "untranscribed")
        context.finishConnection()

        XCTAssertEqual(try transcript(from: context), [
            ["role": "user", "text": "Use the dashboard route."],
            ["role": "assistant", "text": "I will check the dashboard."],
        ])
    }

    func testLiveContextKeepsPartialSpeechAndStartsANewTurnAfterReconnect() throws {
        var context = VoiceConversationContext()
        context.record(role: "user", text: "Please use ")
        context.record(role: "user", text: "the selected file")
        context.finishConnection()
        context.record(role: "user", text: "Add a test too.")
        context.finishConnection()

        XCTAssertEqual(try transcript(from: context).compactMap { $0["text"] }, [
            "Please use the selected file", "Add a test too.",
        ])
    }

    func testContextKeepsRecentSpeechWithinItsSizeLimit() throws {
        var context = VoiceConversationContext()
        for index in 0..<60 {
            context.record(role: "user", text: "Turn \(index) " + String(repeating: "x", count: 1_000), complete: true)
        }
        let text = try transcript(from: context).compactMap { $0["text"] }
        XCTAssertLessThanOrEqual(text.reduce(0) { $0 + $1.count }, 12_000)
        XCTAssertTrue(try XCTUnwrap(text.last).hasPrefix("Turn 59 "))
        XCTAssertFalse(text.contains { $0.hasPrefix("Turn 0 ") })
    }

    func testRetryPolicyBacksOffAndDistinguishesSetupErrors() {
        XCTAssertEqual((1...7).map(VoiceConnectionError.retryDelay), [1, 2, 4, 8, 15, 15, 15].map { .seconds($0) })
        XCTAssertTrue(VoiceConnectionError.isRetryable(URLError(.notConnectedToInternet)))
        XCTAssertTrue(VoiceConnectionError.isRetryable(URLError(.networkConnectionLost)))
        XCTAssertTrue(VoiceConnectionError.http(503, message: "Unavailable").retryable)
        XCTAssertFalse(VoiceConnectionError.http(401, message: "Unauthorized").retryable)
        XCTAssertFalse(VoiceConnectionError.isRetryable(CancellationError()))
    }

    private func transcript(from context: VoiceConversationContext) throws -> [[String: String]] {
        let json = try XCTUnwrap(context.reconnectInstructions.components(separatedBy: "Recent transcript: ").last)
        return try JSONDecoder().decode([[String: String]].self, from: Data(json.utf8))
    }
}
