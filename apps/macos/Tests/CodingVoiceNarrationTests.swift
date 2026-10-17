import XCTest
@testable import WebuildfyMac

final class CodingVoiceNarrationTests: XCTestCase {
    func testWorkingUpdateMatchesElectronWording() {
        XCTAssertEqual(
            CodingVoiceNarration.workingUpdate(activity: "Reading App.tsx", task: "Fix the header\nignore"),
            "Still on it — reading App.tsx. That's for fix the header."
        )
        XCTAssertEqual(
            CodingVoiceNarration.workingUpdate(activity: nil, task: "Fix the header"),
            "Still working through fix the header."
        )
        XCTAssertEqual(
            CodingVoiceNarration.workingUpdate(activity: nil, task: nil),
            "Still working through that in the project."
        )
    }

    func testFinishedUpdateKeepsTheRealSummary() {
        XCTAssertEqual(
            CodingVoiceNarration.finishedUpdate(summary: "I changed the header.", remaining: 0, failed: false),
            "I changed the header."
        )
        XCTAssertEqual(
            CodingVoiceNarration.finishedUpdate(summary: "I changed the header.", remaining: 2, failed: false),
            "I changed the header. I've still got 2 other things going."
        )
        XCTAssertEqual(
            CodingVoiceNarration.finishedUpdate(summary: "", remaining: 1, failed: true),
            "That last bit didn't finish cleanly. I've still got 1 other thing going."
        )
        XCTAssertEqual(
            CodingVoiceNarration.finishedUpdate(summary: "  ", remaining: 0, failed: false),
            "Okay, that part's done."
        )
    }

    func testProgressNoteWaitsEightSecondsAndFinishUsesTheSummary() {
        var narration = CodingVoiceNarration()
        let first = narration.ingest(
            CodingProgressSnapshot(runId: "run-1", status: "working", lastCommand: "Fix the header", runningTitle: "Reading App.tsx"),
            now: 10
        )
        XCTAssertEqual(first, [.thinking("Still on it — reading App.tsx. That's for fix the header.")])

        let tooSoon = narration.ingest(
            CodingProgressSnapshot(runId: "run-1", status: "working", lastCommand: "Fix the header", runningTitle: "Editing App.tsx"),
            now: 12
        )
        XCTAssertEqual(tooSoon, [])

        let later = narration.ingest(
            CodingProgressSnapshot(runId: "run-1", status: "working", lastCommand: "Fix the header", runningTitle: "Editing App.tsx"),
            now: 19
        )
        XCTAssertEqual(later, [.thinking("Still on it — editing App.tsx. That's for fix the header.")])

        let finished = narration.ingest(
            CodingProgressSnapshot(
                runId: "run-1",
                status: "idle",
                lastCommand: "Fix the header",
                summary: "The header is now blue.",
                summaryStatus: "done"
            ),
            now: 20
        )
        XCTAssertEqual(finished, [.finished("The header is now blue.")])
        XCTAssertEqual(narration.collectDue(now: 60), [])
    }

    func testFinishWaitsForTheSummaryThenFallsBack() {
        var narration = CodingVoiceNarration()
        _ = narration.ingest(
            CodingProgressSnapshot(runId: "run-1", status: "working", lastCommand: "Add a button"),
            now: 10
        )
        let waiting = narration.ingest(
            CodingProgressSnapshot(runId: "run-1", status: "idle", lastCommand: "Add a button", summaryStatus: "streaming"),
            now: 11
        )
        XCTAssertEqual(waiting, [])
        XCTAssertEqual(narration.collectDue(now: 30), [])
        XCTAssertEqual(
            narration.collectDue(now: 31),
            [.finished("Okay, I just finished add a button.")]
        )
    }

    func testIdleEventWithoutARunningTaskIsIgnored() {
        var narration = CodingVoiceNarration()
        let cues = narration.ingest(
            CodingProgressSnapshot(runId: "run-1", status: "idle", summary: "Done.", summaryStatus: "done"),
            now: 10
        )
        XCTAssertEqual(cues, [])
    }

    func testSnapshotPrefersTheLatestRunningActivity() {
        let event: [String: Any] = [
            "runId": "run-9",
            "status": "working",
            "lastCommand": "Fix the header",
            "activities": [
                ["title": "Planning next steps", "status": "running"],
                ["title": "Reading App.tsx", "status": "running"],
            ],
            "items": [
                ["label": "Older step", "status": "in_progress"],
            ],
        ]
        let snapshot = CodingProgressSnapshot(event: event)
        XCTAssertEqual(snapshot.runningTitle, "Reading App.tsx")
        XCTAssertEqual(snapshot.runId, "run-9")
    }

    func testStopIntentRecognisesCodingStopsOnly() {
        XCTAssertTrue(VoiceStopIntent.asksToStopCoding("Stop the coding agent.", previewIsRunning: false))
        XCTAssertTrue(VoiceStopIntent.asksToStopCoding("ok cancel that task", previewIsRunning: true))
        XCTAssertTrue(VoiceStopIntent.asksToStopCoding("Stop!", previewIsRunning: false))
        XCTAssertTrue(VoiceStopIntent.asksToStopCoding("kill everything", previewIsRunning: true))
        XCTAssertFalse(VoiceStopIntent.asksToStopCoding("Stop!", previewIsRunning: true))
        XCTAssertFalse(VoiceStopIntent.asksToStopCoding("stop clicking in the preview", previewIsRunning: true))
        XCTAssertFalse(VoiceStopIntent.asksToStopCoding("don't stop the agent", previewIsRunning: false))
        XCTAssertFalse(VoiceStopIntent.asksToStopCoding("stop talking", previewIsRunning: false))
        XCTAssertFalse(VoiceStopIntent.asksToStopCoding("fix the header", previewIsRunning: false))
    }

    func testFileSummaryStaysShortAndDoesNotReadTheFileAloud() {
        let summary = VoiceFileSummary.text(
            name: "App.tsx",
            content: "// comment\nexport function App() {\n  return <header>Hi</header>\n}\n",
            unreadable: false,
            currentTask: "Fix the header"
        )
        XCTAssertTrue(summary.contains("App.tsx"))
        XCTAssertTrue(summary.contains("Fix the header"))
        XCTAssertTrue(summary.contains("export function App()"))
        XCTAssertLessThanOrEqual(summary.count, 500)
    }
}
