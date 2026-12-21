import XCTest
@testable import WebuildfyMac

@MainActor
final class CodingAgentEventSubscriptionTests: XCTestCase {
    private final class Recorder {
        var events: [String] = []
    }

    func testLiveWorkspaceKeepsReceivingAfterAThrownAwayWorkspaceRegisters() {
        let client = CodingAgentClient.shared

        let live = Recorder()
        client.observeEvents(owner: live) { [weak live] _, payload in
            live?.events.append(payload["type"] as? String ?? "")
        }

        // SwiftUI constructs State(initialValue:) values during redraws and can
        // discard them. The transient workspace must not replace the live one.
        do {
            let transient = Recorder()
            client.observeEvents(owner: transient) { [weak transient] _, payload in
                transient?.events.append(payload["type"] as? String ?? "")
            }
        }

        withExtendedLifetime(live) {
            client.publishEvent(projectId: 7, payload: ["type": "webuildfy-ui"])
        }

        XCTAssertEqual(live.events, ["webuildfy-ui"])
    }

    func testEveryLiveWorkspaceSubscriptionReceivesEvents() {
        let client = CodingAgentClient.shared
        let first = Recorder()
        let second = Recorder()
        client.observeEvents(owner: first) { [weak first] _, payload in
            first?.events.append(payload["type"] as? String ?? "")
        }
        client.observeEvents(owner: second) { [weak second] _, payload in
            second?.events.append(payload["type"] as? String ?? "")
        }

        withExtendedLifetime((first, second)) {
            client.publishEvent(projectId: 7, payload: ["type": "webuildfy-ui"])
        }

        XCTAssertEqual(first.events, ["webuildfy-ui"])
        XCTAssertEqual(second.events, ["webuildfy-ui"])
    }

    func testTransientWorkspaceStateCannotStealCodingProgress() {
        _ = NSApplication.shared
        let live = ProjectWorkspaceViewModel(projectId: -77001)
        let transient = ProjectWorkspaceViewModel(projectId: -77001)

        withExtendedLifetime(transient) {
            CodingAgentClient.shared.publishEvent(projectId: -77001, payload: [
                "type": "webuildfy-ui",
                "runId": "run-1",
                "status": "working",
                "lastCommand": "Build the settings screen",
                "items": [["id": "start", "label": "Starting a task", "status": "in_progress"]],
                "lastCommandSummaryStatus": "idle",
            ])
        }

        XCTAssertEqual(live.codingRuns.map(\.runId), ["run-1"])
        XCTAssertEqual(live.selectedCodingRun?.items.map(\.label), ["Starting a task"])
    }
}
