import XCTest
@testable import WebuildfyMac

final class VoiceAgentToolCatalogTests: XCTestCase {
    func testEveryElectronVoiceToolIsPresent() {
        let expected = [
            "editOpenFile",
            "inspectPreviewAndRunCodingTask",
            "runCodingTask",
            "getEditorContext",
            "checkCodingTask",
            "stopCodingTask",
            "restartCodingTask",
            "refreshPreview",
            "listPreviewDevices",
            "setPreviewDevice",
            "openPreviewUrl",
            "runPreviewTask",
            "stopPreviewTask",
            "addProjectNote",
            "listProjectNotes",
            "updatePlanDraft",
            "getProjectPlan",
            "addPlanNode",
            "openTerminal",
            "draftTerminalCommand",
            "clearTerminal",
            "closeTerminal",
            "setFileExplorerHiddenFiles",
            "openProjectFile",
            "listCodingSkills",
            "selectCodingSkills",
            "openFileExplorer",
            "openProjectPlan",
            "openPlanDraft",
            "openCodingSkills",
            "openProjectNotes",
            "openGit",
            "openAgentProgress",
            "openCodingChat",
            "openTranscript",
            "openPreviewNetwork",
            "openCheckpointHistory",
            "openLastCommand",
            "closeFileExplorer",
            "closeProjectPlan",
            "closePlanDraft",
            "closeCodingSkills",
            "closeProjectNotes",
            "closeGit",
            "closeAgentProgress",
            "closeCodingChat",
            "closeTranscript",
            "closePreviewNetwork",
            "closeCheckpointHistory",
            "closeLastCommand",
            "listProjectActions",
            "setProjectAction",
            "runProjectAction",
            "stopProjectAction",
        ]
        XCTAssertEqual(VoiceAgentToolCatalog.names, expected)
    }

    func testDefaultPersonalityMentionsTheDeveloper() {
        let prompt = VoiceAgentPersonality.defaultPrompt(developerName: "Alex")
        XCTAssertTrue(prompt.contains("Alex"))
        XCTAssertTrue(prompt.contains("Personality"))
        XCTAssertFalse(VoiceAgentPersonality.resolve(saved: "  Be calm. ", developerName: "Alex").contains("brutally funny"))
        XCTAssertEqual(
            VoiceAgentPersonality.resolve(saved: "  Be calm. ", developerName: "Alex"),
            "Be calm."
        )
    }

    func testTerminalDraftDoesNotIncludeEnter() {
        XCTAssertEqual(ProjectTerminalBridge.sanitize("pnpm dev\n"), "pnpm dev")
        XCTAssertEqual(ProjectTerminalBridge.sanitize("echo hi\r\n"), "echo hi")
    }
}
