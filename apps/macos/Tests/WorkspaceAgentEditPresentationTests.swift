import AppKit
import SwiftUI
import XCTest
@testable import WebuildfyMac

final class WorkspaceAgentEditPresentationTests: XCTestCase {
    func testReplacementTrimsUnchangedCodeAndPreservesGraphemeBoundaries() {
        for (before, after) in [
            ("before 🦊 old\r\nafter", "before 🦊 new 🧑🏽‍💻\r\nafter"),
            ("same", "same"), ("", "new"), ("old", ""),
            ("const café = 1;", "const cafe\u{301} = 1;"),
            ("a👩‍👩‍👧b", "a👩‍👩‍👧‍👦b")
        ] {
            let change = WorkspaceEditorTextChange(from: before, to: after)
            let result = (before as NSString).replacingCharacters(in: change.range, with: change.replacement)
            XCTAssertTrue(result.utf16.elementsEqual(after.utf16))
        }
        let change = WorkspaceEditorTextChange(from: "start\nend", to: "start\nnew\nend")
        XCTAssertEqual(change.range, NSRange(location: 6, length: 0))
        XCTAssertEqual(change.map(6), 6)
        XCTAssertEqual(change.map(6, insertionAffinityAfter: true), 10)
        XCTAssertEqual(change.map(9), 13)
        let frames = WorkspaceEditorTypingFrames(text: String(repeating: "🧑🏽‍💻e\u{301}\r\n", count: 1000), start: 7)
        XCTAssertLessThanOrEqual(frames.offsets.count, 24)
        XCTAssertEqual(frames.offsets.last, 7 + String(repeating: "🧑🏽‍💻e\u{301}\r\n", count: 1000).utf16.count)
    }

    @MainActor
    func testVoiceInsertionStaysAnchoredThroughAnimationAndSnapshotIsComplete() async throws {
        let editor = try EditorHarness()
        defer { editor.close() }
        let target = (editor.view.string as NSString).range(of: "const value140").location
        editor.focus(at: target)
        let originalY = editor.screenY(at: target)
        let originalScroll = editor.scroll.contentView.bounds.origin.y
        let addition = String(repeating: "// generated code 🦊\n", count: 12)
        try await editor.voiceEdit(range: .init(location: target, length: 0), replacement: addition)
        XCTAssertEqual(editor.screenY(at: target), originalY, accuracy: 1)
        XCTAssertEqual(editor.scroll.contentView.bounds.origin.y, originalScroll, accuracy: 1)
        XCTAssertTrue(editor.view.string.contains(addition))
        XCTAssertEqual(editor.model.voiceEditorContext()?.content, editor.view.string, "Snapshots always include the full result, including during the visual reveal")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(editor.coordinator.isAnimatingAgentChange)
        }
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(40))
            XCTAssertEqual(editor.scroll.contentView.bounds.origin.y, originalScroll, accuracy: 1)
        }
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange)
        XCTAssertEqual(editor.model.editorTextSource.editRevision, 0, "Animation must not publish intermediate text edits")
        XCTAssertEqual(editor.view.string, editor.model.editorContent)
    }

    @MainActor
    func testInsertionsAndDeletionsAboveViewportPreserveVisibleCode() async throws {
        let editor = try EditorHarness()
        defer { editor.close() }
        let marker = "const value180"
        let original = editor.view.string as NSString
        let offset = original.range(of: marker).location
        editor.focus(at: offset)
        let beforeY = editor.screenY(at: offset)
        let addition = String(repeating: "// inserted above viewport\n", count: 40)
        try await editor.voiceEdit(range: .init(location: 0, length: 0), replacement: addition)
        let moved = (editor.view.string as NSString).range(of: marker).location
        XCTAssertEqual(editor.screenY(at: moved), beforeY, accuracy: 1)
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange, "Do not animate or follow an offscreen target")
        try await editor.voiceEdit(range: .init(location: 0, length: addition.utf16.count), replacement: "")
        XCTAssertEqual(editor.screenY(at: offset), beforeY, accuracy: 1)
        XCTAssertEqual(editor.view.string, original as String)
    }

    @MainActor
    func testSuccessiveWrappedUpdatesStayAnchoredAndDoNotReplay() async throws {
        let editor = try EditorHarness()
        defer { editor.close() }
        let target = (editor.view.string as NSString).range(of: "const value140").location
        editor.focus(at: target)
        let originalY = editor.screenY(at: target)
        let originalScroll = editor.scroll.contentView.bounds.origin.y
        let addition = "const generated = \"" + String(repeating: "wrapped text ", count: 80) + "\";\n"
        try await editor.voiceEdit(range: .init(location: target, length: 0), replacement: addition)
        XCTAssertEqual(editor.screenY(at: target), originalY, accuracy: 1)
        try await editor.voiceEdit(range: .init(location: target, length: 0), replacement: "// next result\n")
        let expected = editor.view.string
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(40))
            XCTAssertEqual(editor.scroll.contentView.bounds.origin.y, originalScroll, accuracy: 1)
        }
        XCTAssertEqual(editor.view.string, expected)
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange)
        editor.refresh()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange, "An unrelated view update must not replay an old reveal")
    }

    @MainActor
    func testSeparateVoiceTargetsPreserveUnchangedCodeBetweenThem() async throws {
        let editor = try EditorHarness()
        defer { editor.close() }
        let marker = "const value140"
        let target = (editor.view.string as NSString).range(of: marker).location
        editor.focus(at: target)
        let originalY = editor.screenY(at: target)
        let snapshot = try XCTUnwrap(editor.model.voiceEditorContext())
        let result = editor.model.applyBackendVoiceEdit(snapshot,
            ranges: [.init(location: 0, length: 0), .init(location: editor.view.string.utf16.count, length: 0)],
            replacements: [String(repeating: "// first edit\n", count: 30), "\n// second edit"])
        XCTAssertTrue(result.contains("Updated"))
        editor.refresh()
        try await Task.sleep(for: .milliseconds(200))
        let moved = (editor.view.string as NSString).range(of: marker).location
        XCTAssertEqual(editor.screenY(at: moved), originalY, accuracy: 1)
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange)
    }

    @MainActor
    func testCodingAgentFileResultKeepsTargetVisibleWithoutExplicitRanges() async throws {
        let editor = try EditorHarness()
        defer { editor.close() }
        let target = (editor.view.string as NSString).range(of: "const value140").location
        editor.focus(at: target)
        let originalY = editor.screenY(at: target)
        let originalScroll = editor.scroll.contentView.bounds.origin.y
        let position = editor.model.editorNavigation.capture!()
        editor.model.editorContent = (editor.view.string as NSString).replacingCharacters(in: NSRange(location: target, length: 0), with: "// coding agent result\n")
        editor.model.editorSavedContent = editor.model.editorContent
        editor.model.editorNavigation.reveal = .init(path: "/project/main.ts", position: position, restoreScroll: true, animateChanges: true)
        editor.refresh()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(editor.screenY(at: target), originalY, accuracy: 1)
        XCTAssertEqual(editor.scroll.contentView.bounds.origin.y, originalScroll, accuracy: 1)
        XCTAssertEqual(editor.view.string, editor.model.editorSavedContent)
        XCTAssertFalse(editor.model.isEditorDirty)
    }

    @MainActor
    func testManualTypingScrollingAndFileSwitchStopThePresentation() async throws {
        let editor = try EditorHarness()
        defer { editor.close() }
        let target = (editor.view.string as NSString).range(of: "const value100").location
        editor.focus(at: target)
        let addition = String(repeating: "// generated\n", count: 8)
        try await editor.voiceEdit(range: .init(location: target, length: 0), replacement: addition)
        editor.view.insertText("manual", replacementRange: NSRange(location: target, length: 0))
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange)
        let typed = editor.view.string
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertEqual(editor.view.string, typed)
        editor.model.pullLiveEditorText()
        try await editor.voiceEdit(range: .init(location: target, length: 0), replacement: addition)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: editor.scroll)
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange)
        try await editor.voiceEdit(range: .init(location: target, length: 0), replacement: addition)
        editor.model.openFile = .init(path: "/project/other.ts", name: "other.ts")
        editor.model.editorContent = "const other = 1;"
        editor.refresh()
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertFalse(editor.coordinator.isAnimatingAgentChange)
        XCTAssertEqual(editor.view.string, "const other = 1;")
    }
}

@MainActor
private final class EditorHarness {
    let model = WorkspaceFileExplorerModel()
    let host: NSHostingView<WorkspaceCodeEditor>
    let window: NSWindow
    let view: NSTextView
    var scroll: NSScrollView { view.enclosingScrollView! }
    var coordinator: WorkspaceCodeEditor.Coordinator { view.delegate as! WorkspaceCodeEditor.Coordinator }

    init() throws {
        _ = NSApplication.shared
        model.openFile = .init(path: "/project/main.ts", name: "main.ts")
        model.editorContent = (0..<300).map { "const value\($0) = \($0);" }.joined(separator: "\n")
        model.editorSavedContent = model.editorContent
        host = NSHostingView(rootView: Self.editor(model))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 320)
        window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        view = try XCTUnwrap(model.editorTextSource.textView)
        window.makeFirstResponder(view)
    }

    static func editor(_ model: WorkspaceFileExplorerModel) -> WorkspaceCodeEditor {
        WorkspaceCodeEditor(text: Binding(get: { model.editorContent }, set: {
            model.applyTypedEditorText($0, generation: model.editorTextSource.appliedGeneration)
        }), fileName: model.openFile!.name, filePath: model.openFile!.path, contentGeneration: model.editorGeneration,
        textSource: model.editorTextSource, onTyping: { model.noteEditorTyping() }, navigation: model.editorNavigation,
        reveal: model.editorNavigation.reveal)
    }

    func refresh() { host.rootView = Self.editor(model); host.layoutSubtreeIfNeeded() }
    func close() { window.contentView = nil; model.discardEditor() }

    func lineY(at offset: Int) -> CGFloat {
        let layout = view.layoutManager!
        layout.ensureLayout(for: view.textContainer!)
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: offset), effectiveRange: nil).minY + view.textContainerOrigin.y
    }
    func screenY(at offset: Int) -> CGFloat { lineY(at: offset) - scroll.contentView.bounds.minY }
    func focus(at offset: Int) {
        view.setSelectedRange(NSRange(location: offset, length: 0))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, lineY(at: offset) - 80)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    func voiceEdit(range: NSRange, replacement: String) async throws {
        view.setSelectedRange(range)
        let snapshot = try XCTUnwrap(model.voiceEditorContext())
        let result = model.applyBackendVoiceEdit(snapshot, ranges: [range], replacements: [replacement])
        XCTAssertTrue(result.contains("Updated"), result)
        refresh()
        try await Task.sleep(for: .milliseconds(20))
    }
}
