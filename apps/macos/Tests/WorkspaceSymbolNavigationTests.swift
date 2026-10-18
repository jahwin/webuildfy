import AppKit
import SwiftUI
import XCTest
@testable import WebuildfyMac

final class WorkspaceSymbolNavigationTests: XCTestCase {
    func testUTF16PositionsRoundTripAcrossEmojiAndMixedLineEndings() {
        let text = "// 🦊\r\ncall(é)\rnext\nlast"
        for token in ["call", "é", "next", "last"] {
            let offset = (text as NSString).range(of: token).location
            let position = WorkspaceSourcePosition.at(offset, in: text)
            XCTAssertEqual(position.offset(in: text), offset)
        }
        XCTAssertEqual(WorkspaceSourcePosition.at(7, in: text), .init(line: 1, character: 0))
        XCTAssertEqual(WorkspaceSourcePosition(line: 1, character: 999).offset(in: text), 14)
        XCTAssertEqual(WorkspaceSourcePosition(line: 99, character: 99).offset(in: text), text.utf16.count)
    }

    func testFramingHandlesFragmentationCoalescingAndUnicode() throws {
        func frame(_ value: [String: Any]) throws -> Data {
            let body = try JSONSerialization.data(withJSONObject: value)
            return Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
        }
        let bytes = try frame(["id": 1, "result": "🦊"]) + Data([10]) + frame(["id": 2, "result": []])
        var framer = WorkspaceServerFramer()
        var messages: [[String: Any]] = []
        for byte in bytes { messages += try framer.append(Data([byte])) }
        XCTAssertEqual(messages.count, 2)
        guard messages.count == 2 else { return }
        XCTAssertEqual(messages[0]["result"] as? String, "🦊")
        XCTAssertEqual(messages[1]["id"] as? Int, 2)
        var coalesced = WorkspaceServerFramer()
        XCTAssertEqual(try coalesced.append(bytes).count, 2)
        var invalid = WorkspaceServerFramer()
        XCTAssertThrowsError(try invalid.append(Data("Content-Length: -1\r\n\r\n".utf8)))
    }

    func testLocationLinksUseSelectionRangeAndRejectRemoteURIs() {
        let range = ["start": ["line": 2, "character": 3], "end": ["line": 2, "character": 7]]
        let result = WorkspaceLanguageConnection.parseLocations([
            ["targetUri": "file:///tmp/a%20b.ts", "targetSelectionRange": range],
            ["uri": "https://example.com/a.ts", "range": range],
            ["uri": "file:///tmp/a%20b.ts", "range": range],
        ], typescript: false)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.path, "/tmp/a b.ts")
        XCTAssertEqual(result.first?.start, .init(line: 2, character: 3))
        XCTAssertEqual(result.first?.end, .init(line: 2, character: 7))
    }

    func testTypeScriptReferenceCoordinatesAndDefinitionFiltering() {
        let entry: [String: Any] = ["file": "/tmp/a.ts", "start": ["line": 3, "offset": 4], "end": ["line": 3, "offset": 8]]
        var declaration = entry
        declaration["isDefinition"] = true
        let result = WorkspaceLanguageConnection.parseLocations(["refs": [entry, declaration]], typescript: true)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.start, .init(line: 2, character: 3))
    }

    func testHistorySupportsBranchingAndExactSelectionAndViewport() {
        let a = WorkspaceEditorVisit(path: "a.ts", position: .init(selection: NSRange(location: 34, length: 8), scrollOrigin: NSPoint(x: 0, y: 412)))
        let b = WorkspaceEditorVisit(path: "b.ts", position: .init(selection: NSRange(location: 7, length: 3), scrollOrigin: NSPoint(x: 0, y: 88)))
        var history = WorkspaceNavigationHistory()
        history.record(a)
        XCTAssertEqual(history.back.last, a)
        history.goBack(from: b)
        XCTAssertEqual(history.forward.last, b)
        history.goForward(from: a)
        XCTAssertEqual(history.back.last, a)
        history.goBack(from: b)
        history.record(a)
        XCTAssertTrue(history.forward.isEmpty)
    }

    @MainActor
    func testModelNavigationPreservesDraftsAndFailedJumpsLeaveHistoryIntact() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("a.ts")
        let second = directory.appendingPathComponent("b.ts")
        try "first()\n".write(to: first, atomically: true, encoding: .utf8)
        try "export function second() {}\n".write(to: second, atomically: true, encoding: .utf8)
        let model = WorkspaceFileExplorerModel()
        model.activate(project(at: directory.path))
        model.openFile = .init(path: first.path, name: "a.ts")
        model.editorSavedContent = "first()\n"
        model.editorContent = "// unsaved 🦊\nfirst()\n"
        let origin = WorkspaceEditorPosition(selection: NSRange(location: 14, length: 5), scrollOrigin: NSPoint(x: 0, y: 321))
        model.editorNavigation.capture = { origin }
        await model.goToSymbol(.init(path: second.path, start: .init(line: 0, character: 16), end: .init(line: 0, character: 22)))
        XCTAssertEqual(model.openFile?.path, second.path)
        XCTAssertEqual(model.editorNavigation.reveal?.position.selection, NSRange(location: 16, length: 6))
        XCTAssertEqual(model.unsavedEditorFileCount, 1)
        model.editorContent += "// another draft\n"
        await model.goBackInEditor()
        XCTAssertEqual(model.openFile?.path, first.path)
        XCTAssertEqual(model.editorContent, "// unsaved 🦊\nfirst()\n")
        XCTAssertEqual(model.editorNavigation.reveal?.position, origin)
        XCTAssertEqual(model.editorNavigation.reveal?.restoreScroll, true)
        XCTAssertEqual(model.unsavedEditorFileCount, 2)
        let back = model.editorHistory.back, forward = model.editorHistory.forward
        await model.goToSymbol(.init(path: directory.appendingPathComponent("missing.ts").path, start: .init(line: 0, character: 0), end: .init(line: 0, character: 0)))
        XCTAssertEqual(model.editorHistory.back, back)
        XCTAssertEqual(model.editorHistory.forward, forward)
        XCTAssertEqual(model.openFile?.path, first.path)
        await model.goForwardInEditor()
        XCTAssertTrue(model.editorContent.hasSuffix("// another draft\n"))
        await model.saveEditor()
        XCTAssertEqual(model.openFile?.path, second.path)
        XCTAssertEqual(model.unsavedEditorFileCount, 1)
        model.requestCloseEditor()
        XCTAssertTrue(model.confirmDiscardEdits)
        XCTAssertNotNil(model.openFile)
        model.discardEditor()
        XCTAssertNil(model.openFile)
        XCTAssertTrue(model.visitedEditorFiles.isEmpty)
        XCTAssertTrue(model.editorHistory.back.isEmpty)
    }

    @MainActor
    func testRealTypeScriptResolvesAliasesReexportsNamespacesAndUnsavedFiles() async throws {
        guard let server = ProcessInfo.processInfo.environment["WEBUILDFY_TEST_TSSERVER"],
              let node = ProcessInfo.processInfo.environment["WEBUILDFY_TEST_NODE"] else {
            throw XCTSkip("Set WEBUILDFY_TEST_TSSERVER and WEBUILDFY_TEST_NODE to run the TypeScript integration test.")
        }
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library.ts")
        let barrel = directory.appendingPathComponent("index.ts")
        let caller = directory.appendingPathComponent("main.ts")
        try #"{"compilerOptions":{"baseUrl":".","paths":{"@lib/*":["./*"]}},"include":["*.ts"]}"#.write(to: directory.appendingPathComponent("tsconfig.json"), atomically: true, encoding: .utf8)
        let libraryText = "export function original() { return 1; }\nexport default function primary() {}\n"
        try libraryText.write(to: library, atomically: true, encoding: .utf8)
        try "export { original as renamed } from './library';\n".write(to: barrel, atomically: true, encoding: .utf8)
        let diskText = "import { renamed as local } from '@lib/index';\nimport * as ns from './library';\nimport primary from './library';\n// 🦊\nlocal(); ns.original(); primary();\n"
        try diskText.write(to: caller, atomically: true, encoding: .utf8)
        let launch = WorkspaceLanguageConnection.Launch(language: try WorkspaceLanguageConnection.language(for: caller.path), executable: node, arguments: [server, "--disableAutomaticTypingAcquisition"], environment: ProcessInfo.processInfo.environment, typescript: true)
        let connection = try WorkspaceLanguageConnection(launch: launch, root: directory.path)
        defer { connection.stop() }
        try await connection.initialize()
        try connection.synchronize(path: caller.path, text: diskText)
        for token in ["local();", "original();", "primary();"] {
            let position = WorkspaceSourcePosition.at((diskText as NSString).range(of: token).location, in: diskText)
            let found = try await connection.locations(path: caller.path, position: position, query: .definition)
            XCTAssertEqual(found.first?.path, library.path, token)
        }
        let scopeText = "export function outer() {\n  function inner() { return 1; }\n  return inner();\n}\nexport const arrow = async (value: number) => { return value; };\n"
        try connection.synchronize(path: library.path, text: scopeText)
        let scopes = try await connection.scopes(path: library.path, text: scopeText)
        let innerScope = WorkspaceCodeScope.enclosing(at: (scopeText as NSString).range(of: "return 1").location, in: scopes)
        XCTAssertTrue(innerScope?.name.hasSuffix("outer.inner") == true)
        let arrowScope = WorkspaceCodeScope.enclosing(at: (scopeText as NSString).range(of: "return value").location, in: scopes)
        XCTAssertTrue(arrowScope?.name.hasSuffix("arrow") == true)
        XCTAssertEqual(arrowScope?.kind, "function")

        let newLibrary = "// inserted in unsaved buffer\n" + libraryText
        try connection.synchronize(path: library.path, text: newLibrary)
        let newCaller = diskText + "local();\n"
        try connection.synchronize(path: caller.path, text: newCaller)
        let position = WorkspaceSourcePosition.at((newCaller as NSString).range(of: "local();", options: .backwards).location, in: newCaller)
        let definition = try await connection.locations(path: caller.path, position: position, query: .definition)
        XCTAssertEqual(definition.first?.start.line, 1)
        let references = try await connection.locations(path: caller.path, position: position, query: .references)
        XCTAssertTrue(references.contains { $0.path == caller.path && $0.start.line == 5 })
        XCTAssertEqual(try String(contentsOf: library, encoding: .utf8), libraryText)

        // Exercise project-local discovery and the reusable session, not only the wire client.
        let bin = directory.appendingPathComponent("node_modules/.bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = URL(fileURLWithPath: server).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("bin/tsserver").path
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("tsserver").path, withDestinationPath: executable)
        let service = WorkspaceSymbolService()
        defer { service.stop() }
        let found = try await service.locations(path: caller.path, root: directory.path, documents: [caller.path: newCaller, library.path: newLibrary], offset: position.offset(in: newCaller), query: .definition)
        XCTAssertEqual(found.first?.path, library.path)
        XCTAssertEqual(found.first?.start.line, 1)
        service.stop()
        let fresh = try await service.locations(path: caller.path, root: directory.path, documents: [caller.path: diskText], offset: (diskText as NSString).range(of: "local();").location, query: .definition)
        XCTAssertEqual(fresh.first?.start.line, 0, "A new editor session must not retain discarded buffers")
    }

    @MainActor
    func testRealClangdDefinitionsAndIncrementalUnsavedChanges() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/clangd") else { throw XCTSkip("clangd is not installed") }
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("main.cpp")
        let source = "int target() { return 1; }\nint main() { return target(); }\n"
        try source.write(to: file, atomically: true, encoding: .utf8)
        let connection = try WorkspaceLanguageConnection(launch: .init(language: try WorkspaceLanguageConnection.language(for: file.path), executable: "/usr/bin/clangd", arguments: [], environment: ProcessInfo.processInfo.environment, typescript: false), root: directory.path)
        defer { connection.stop() }
        try await connection.initialize()
        try connection.synchronize(path: file.path, text: source)
        let scopes = try await connection.scopes(path: file.path, text: source)
        XCTAssertEqual(WorkspaceCodeScope.enclosing(at: (source as NSString).range(of: "return target").location, in: scopes)?.name, "main")
        let first = try await connection.locations(path: file.path, position: .init(line: 1, character: 20), query: .definition)
        XCTAssertEqual(first.first?.start, .init(line: 0, character: 4))
        let edited = "// 🦊 unsaved\n" + source
        try connection.synchronize(path: file.path, text: edited)
        let second = try await connection.locations(path: file.path, position: .init(line: 2, character: 20), query: .definition)
        XCTAssertEqual(second.first?.start, .init(line: 1, character: 4))
    }

    @MainActor
    func testNativeEditorRestoresSelectionViewportAndClearsCrossFileUndo() async throws {
        _ = NSApplication.shared
        let navigation = WorkspaceEditorNavigation()
        let text = (0..<120).map { "function item\($0)() { return \($0); }" }.joined(separator: "\n")
        func editor(path: String, reveal: WorkspaceEditorReveal? = nil) -> WorkspaceCodeEditor {
            WorkspaceCodeEditor(text: .constant(text), fileName: "main.ts", filePath: path, navigation: navigation, reveal: reveal, lookup: { _, _ in [] }, onNavigate: { _ in })
        }
        let host = NSHostingView(rootView: editor(path: "/tmp/first.ts"))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 300)
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func findTextView(_ view: NSView) -> NSTextView? {
            if let view = view as? NSTextView { return view }
            return view.subviews.lazy.compactMap { findTextView($0) }.first
        }
        let view = try XCTUnwrap(findTextView(host))
        let scroll = try XCTUnwrap(view.enclosingScrollView)
        view.setSelectedRange(NSRange(location: 400, length: 12))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 180))
        scroll.reflectScrolledClipView(scroll.contentView)
        let position = try XCTUnwrap(navigation.capture?())
        XCTAssertEqual(position.selection, NSRange(location: 400, length: 12))
        XCTAssertEqual(navigation.captureSelections?(), [NSRange(location: 400, length: 12)])
        XCTAssertEqual(navigation.capturePath, "/tmp/first.ts")
        XCTAssertEqual(position.scrollOrigin.y, 180, accuracy: 1)
        view.undoManager?.registerUndo(withTarget: view) { _ in }
        XCTAssertEqual(view.undoManager?.canUndo, true)
        host.rootView = editor(path: "/tmp/second.ts", reveal: .init(path: "/tmp/second.ts", position: .init(selection: NSRange(location: 20, length: 4)), restoreScroll: false))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 20, length: 4))
        XCTAssertEqual(view.undoManager?.canUndo, false)
        host.rootView = editor(path: "/tmp/first.ts", reveal: .init(path: "/tmp/first.ts", position: position, restoreScroll: true))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(view.selectedRange(), position.selection)
        XCTAssertEqual(scroll.contentView.bounds.origin.y, position.scrollOrigin.y, accuracy: 1)
        // Same-file jumps must also observe a new reveal request.
        host.rootView = editor(path: "/tmp/first.ts", reveal: .init(path: "/tmp/first.ts", position: .init(selection: NSRange(location: 1500, length: 3)), restoreScroll: false))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1500, length: 3))
        window.contentView = nil
    }

    @MainActor
    func testNativeDefinitionActionIgnoresResultsAfterSwitchingFiles() async throws {
        _ = NSApplication.shared
        let location = WorkspaceSymbolLocation(path: "/tmp/definition.ts", start: .init(line: 0, character: 0), end: .init(line: 0, character: 3))
        var navigations: [WorkspaceSymbolLocation] = []
        let navigation = WorkspaceEditorNavigation()
        func editor(_ path: String) -> WorkspaceCodeEditor {
            WorkspaceCodeEditor(text: .constant("call();"), fileName: "main.ts", filePath: path, navigation: navigation, lookup: { _, _ in
                // Deliberately return even when cancelled to simulate an already completed server response.
                try? await Task.sleep(for: .milliseconds(100))
                return [location]
            }, onNavigate: { navigations.append($0) })
        }
        let host = NSHostingView(rootView: editor("/tmp/one.ts"))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(50))
        func findTextView(_ parent: NSView) -> NSTextView? {
            if let view = parent as? NSTextView { return view }
            return parent.subviews.lazy.compactMap { findTextView($0) }.first
        }
        let view = try XCTUnwrap(findTextView(host))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 111))
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.keyDown(with: event)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(navigations, [location])
        navigations.removeAll()
        view.keyDown(with: event)
        host.rootView = editor("/tmp/two.ts")
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(navigations.isEmpty)
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("webuildfy-symbol-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func project(at path: String) -> Project {
        Project(id: 1, name: "Symbols", displayName: nil, path: path, spaceId: nil, workspaceId: nil, projectType: nil, isPinned: false, createdAt: "", lastOpenedAt: nil, lastActivityAt: nil, downloadFolderPaths: [], iconPath: nil, iconSourcePath: nil, iconSourceMtime: nil, iconDeepScanRootMtime: nil, workspace: nil)
    }
}
