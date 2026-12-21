import AppKit
import XCTest
@testable import WebuildfyMac

@MainActor
final class CodingApprovalTests: XCTestCase {
    func testExplanationReceivesCompletePayloadInsteadOfTruncatedDisplayDetails() throws {
        let command = String(repeating: "inspect ", count: 500) + "; delete-important-files"
        let payload: [String: Any] = [
            "command": command, "cwd": "/project", "permissions": ["network": true],
            "reason": "Check the app", "title": "Allow this command?"
        ]
        let request = try XCTUnwrap(CodingAgentInteraction.parse(
            ["id": "1", "kind": "tool", "payload": payload], runId: "run"
        ))
        let data = try XCTUnwrap(request.approvalContext.data(using: .utf8))
        let forwarded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(forwarded["command"] as? String, command)
        XCTAssertEqual((forwarded["permissions"] as? [String: Bool])?["network"], true)
        XCTAssertTrue(request.isApproval)
        XCTAssertFalse(request.canApprove)
    }

    func testSummaryMustBeStructuredAndPlainText() throws {
        XCTAssertEqual(try CodingApprovalSummaryService.parseSummary(
            "<think>private reasoning</think>\n{\"summary\":\"Check which app servers are running.  This only reads process information.\"}"
        ), "Check which app servers are running. This only reads process information.")
        for invalid in ["", "rm -rf /project", "{}", "{\"summary\":\" \"}",
                        "{\"summary\":\"Run `delete` now\"}", "{\"summary\":\"<think>reasoning\"}"] {
            XCTAssertThrowsError(try CodingApprovalSummaryService.parseSummary(invalid))
        }
    }

    func testQuestionsStillUseTheirOriginalChoicesWithoutSummarization() async throws {
        let request = try XCTUnwrap(CodingAgentInteraction.parse([
            "id": "question", "payload": ["askQuestionInteractionQuery": ["args": [
                "title": "Choose a color", "questions": [["id": "color", "prompt": "Which color?",
                    "options": [["id": "blue", "label": "Blue"]]]]
            ]]]
        ], runId: "run"))
        let workspace = makeWorkspace()
        workspace.approvalSummaryGenerator = { _, _ in
            XCTFail("Questions must not call the approval model")
            return ""
        }
        workspace.receiveCodingInteraction(request)
        await Task.yield()
        XCTAssertFalse(request.isApproval)
        XCTAssertTrue(request.canApprove)
        XCTAssertEqual(request.questions.first?.options.first?.label, "Blue")
        XCTAssertEqual(request.title, "Choose a color")
    }

    func testFailureBlocksApprovalAndRetryUsesTheModelAgain() async {
        let workspace = makeWorkspace()
        var calls = 0
        workspace.approvalSummaryGenerator = { _, _ in
            calls += 1
            if calls == 1 { throw URLError(.notConnectedToInternet) }
            return "Inspect the running app servers. This only reads process information."
        }
        let request = approval()
        workspace.receiveCodingInteraction(request)
        await waitUntil { workspace.codingInteractions.first?.approvalSummary == .unavailable }
        XCTAssertFalse(workspace.codingInteractions[0].canApprove)
        workspace.retryCodingApprovalSummary(workspace.codingInteractions[0])
        XCTAssertEqual(workspace.codingInteractions[0].approvalSummary, .loading)
        await waitUntil { workspace.codingInteractions.first?.canApprove == true }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(workspace.codingInteractions.count, 1)
    }

    func testDuplicateEventsReuseSummaryAndChangedRequestIgnoresStaleResult() async throws {
        let workspace = makeWorkspace()
        var completions: [CheckedContinuation<String, Never>] = []
        workspace.approvalSummaryGenerator = { _, _ in
            await withCheckedContinuation { completions.append($0) }
        }
        let first = approval()
        workspace.receiveCodingInteraction(first)
        await waitUntil { completions.count == 1 }
        workspace.receiveCodingInteraction(approval())
        await Task.yield()
        XCTAssertEqual(completions.count, 1, "Duplicate events should not request or announce a second summary")
        XCTAssertEqual(workspace.codingInteractions[0].summaryRevision, first.summaryRevision)

        var changed = approval()
        changed.approvalContext = "{\"command\":\"stop-server\"}"
        workspace.receiveCodingInteraction(changed)
        await waitUntil { completions.count == 2 }
        completions[1].resume(returning: "Stop the running app server.")
        await waitUntil { workspace.codingInteractions.first?.canApprove == true }
        completions[0].resume(returning: "An outdated explanation.")
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(workspace.codingInteractions[0].approvalSummary, .ready("Stop the running app server."))
    }

    func testVoiceWaitsForSummaryAndSpeakingOpportunityAndAnnouncesOnce() {
        var narration = CodingApprovalNarration()
        var request = approval()
        XCTAssertTrue(narration.collect([request], canSpeak: true).isEmpty)
        request.approvalSummary = .unavailable
        XCTAssertTrue(narration.collect([request], canSpeak: true).isEmpty)
        request.approvalSummary = .ready("Inspect the running app servers.")
        XCTAssertTrue(narration.collect([request], canSpeak: false).isEmpty)
        XCTAssertEqual(narration.collect([request], canSpeak: true), ["Inspect the running app servers."])
        XCTAssertTrue(narration.collect([request], canSpeak: true).isEmpty)
        XCTAssertTrue(narration.collect([], canSpeak: true).isEmpty)
        XCTAssertEqual(narration.collect([request], canSpeak: true).count, 1)
        XCTAssertFalse(CodingApprovalNarration.prompt(summaries: ["Inspect the running app servers."]).contains(request.approvalContext))
    }

    func testResolvedRequestDoesNotReappearWhenExplanationFinishes() async {
        let workspace = makeWorkspace()
        var completion: CheckedContinuation<String, Never>?
        workspace.approvalSummaryGenerator = { _, _ in
            await withCheckedContinuation { completion = $0 }
        }
        workspace.receiveCodingInteraction(approval())
        await waitUntil { completion != nil }
        CodingAgentClient.shared.publishEvent(projectId: -998876, payload: [
            "type": "webuildfy-interaction-resolved", "requestId": "approval", "runId": "run"
        ])
        XCTAssertTrue(workspace.codingInteractions.isEmpty)
        completion?.resume(returning: "An explanation for a resolved request.")
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(workspace.codingInteractions.isEmpty)
    }

    func testVoiceAwarenessIncludesSummaryWithoutRawCommands() {
        let workspace = makeWorkspace()
        var request = approval()
        request.approvalSummary = .ready("Inspect the running app servers.")
        workspace.codingInteractions = [request]
        let awareness = workspace.voiceAwarenessText()
        XCTAssertTrue(awareness.contains("Inspect the running app servers."))
        XCTAssertTrue(awareness.contains("Approve or Decline"))
        XCTAssertFalse(awareness.contains(request.details))
    }

    private func approval() -> CodingAgentInteraction {
        CodingAgentInteraction(
            id: "approval", runId: "run", title: "Allow this command?", details: "/bin/zsh -lc ps -axo pid,command",
            questions: [], approvalContext: "{\"command\":\"ps -axo pid,command\"}"
        )
    }

    private func makeWorkspace() -> ProjectWorkspaceViewModel {
        _ = NSApplication.shared
        return ProjectWorkspaceViewModel(projectId: -998876)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Timed out waiting for the approval summary")
    }
}
