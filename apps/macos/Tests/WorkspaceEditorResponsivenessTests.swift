import AppKit
import SwiftUI
import XCTest
@testable import WebuildfyMac

final class WorkspaceEditorResponsivenessTests: XCTestCase {
    func testMultilineMarkupAndUnfinishedStringsRenderWithExactLineCount() async throws {
        let text = "const View = () => (\r\n  <Box\r\n    title=\"🦊\"\r\n  >hello</Box>\r\n);\r\nconst unfinished = `tail\\"
        let result = await WorkspaceSyntaxRenderer.shared.render(text, fileName: "View.tsx")
        let snapshot = try XCTUnwrap(result)
        XCTAssertEqual(snapshot.length, text.utf16.count)
        XCTAssertEqual(snapshot.lineCount, 6)
        XCTAssertFalse(snapshot.colors.isEmpty)
        for span in snapshot.colors {
            XCTAssertGreaterThan(span.range.length, 0)
            XCTAssertLessThanOrEqual(NSMaxRange(span.range), snapshot.length)
        }
        let tail = (text as NSString).range(of: "const unfinished")
        XCTAssertFalse(snapshot.spans(in: tail).isEmpty, "Code after a multiline JSX tag must still be colored")
    }

    func testLargeFilesUsePlainTextAndCancelledWorkDoesNotPublish() async throws {
        let text = String(repeating: "const value = 1;\n", count: 30_000)
        let result = await WorkspaceSyntaxRenderer.shared.render(text, fileName: "large.ts")
        let snapshot = try XCTUnwrap(result)
        XCTAssertEqual(snapshot.lineCount, 30_001)
        XCTAssertTrue(snapshot.colors.isEmpty)
        let task = Task {
            try? await Task.sleep(for: .seconds(1))
            return await WorkspaceSyntaxRenderer.shared.render(text, fileName: "large.ts")
        }
        task.cancel()
        let cancelled = await task.value
        XCTAssertNil(cancelled)
    }

    @MainActor
    func testTypingAfterAgentReplacementKeepsLiveContextAndUndo() async throws {
        _ = NSApplication.shared
        let model = WorkspaceFileExplorerModel()
        let path = "/project/View.tsx"
        model.openFile = .init(path: path, name: "View.tsx")
        model.editorContent = "const before = 1;\n"
        model.editorSavedContent = model.editorContent
        let binding = Binding(get: { model.editorContent }, set: {
            model.applyTypedEditorText($0, generation: model.editorTextSource.appliedGeneration)
        })
        func editor() -> WorkspaceCodeEditor {
            WorkspaceCodeEditor(text: binding, fileName: "View.tsx", filePath: path,
                                contentGeneration: model.editorGeneration, textSource: model.editorTextSource,
                                onTyping: { model.noteEditorTyping() }, navigation: model.editorNavigation)
        }
        let host = NSHostingView(rootView: editor())
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: host.bounds,
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; model.discardEditor() }
        let view = try XCTUnwrap(model.editorTextSource.textView)
        window.makeFirstResponder(view)
        // Simulate the same external-generation replacement used by returned voice edits.
        let replacement = String(repeating: "const View = () => (\n<Box\n title=\"hello\"\n/>);\n", count: 2000)
        model.editorContent = replacement
        host.rootView = editor()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(view.string, replacement)
        XCTAssertEqual(model.editorTextSource.appliedGeneration, model.editorGeneration)
        let offset = replacement.utf16.count
        view.setSelectedRange(NSRange(location: offset, length: 0))
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<40 { view.insertText("x", replacementRange: view.selectedRange()) }
        for _ in 0..<20 { view.deleteBackward(nil) }
        let duration = ProcessInfo.processInfo.systemUptime - start
        print("Editor regression: 60 insert/delete operations after agent replacement: \(duration)s")
        XCTAssertLessThan(duration, 1.5, "Typing must not synchronously tokenize the whole document")
        XCTAssertEqual(view.string, replacement + String(repeating: "x", count: 20))
        XCTAssertTrue(model.isEditorActivelyTyping)
        let context = try XCTUnwrap(model.voiceEditorContext())
        XCTAssertEqual(context.content, view.string, "Voice capture includes typing before the debounce publishes")
        XCTAssertEqual(context.cursorOffset, offset + 20)
        XCTAssertTrue(view.undoManager?.canUndo == true)
        view.breakUndoCoalescing()
        view.undoManager?.undo()
        XCTAssertNotEqual(view.string, context.content)
        view.undoManager?.redo()
        XCTAssertEqual(view.string, context.content)
        // Let coloring complete; it must never become part of the edit's undo history.
        try await Task.sleep(for: .milliseconds(600))
        view.scrollRangeToVisible(NSRange(location: 0, length: 5))
        for _ in 0..<100 {
            if view.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let color = try XCTUnwrap(view.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor)
        let storedColor = try XCTUnwrap(view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        XCTAssertFalse(color.isEqual(storedColor), "Syntax color must be visible without modifying the buffer's attributes")
        view.undoManager?.undo()
        XCTAssertNotEqual(view.string, context.content)
        view.undoManager?.redo()
        XCTAssertEqual(view.string, context.content)
        XCTAssertEqual(model.editorGeneration, model.editorTextSource.appliedGeneration)
    }

    func testSourceMapHandlesUnicodeCRLFAndClampedCoordinates() {
        let text = "🦊 one\r\ntwo\nlast\r"
        let map = WorkspaceSourceMap(text)
        for offset in [0, 2, 7, 8, 11, 12, text.utf16.count] {
            XCTAssertEqual(map.position(at: offset), WorkspaceSourcePosition.at(offset, in: text))
        }
        for position in [WorkspaceSourcePosition(line: 0, character: 99), .init(line: 1, character: 2),
                         .init(line: 2, character: 2), .init(line: 99, character: 1)] {
            XCTAssertEqual(map.offset(at: position), position.offset(in: text))
        }
    }
}
