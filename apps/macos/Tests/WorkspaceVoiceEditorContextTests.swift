import AppKit
import XCTest
@testable import WebuildfyMac

final class WorkspaceVoiceEditorContextTests: XCTestCase {
    @MainActor
    func testBackendEditAppliesOnlyCapturedRangesAndPreservesLaterTyping() {
        let model = WorkspaceFileExplorerModel()
        let path = "/project/a.ts"
        model.openFile = .init(path: path, name: "a.ts")
        model.editorContent = "🦊 first(); second();"
        model.editorSavedContent = model.editorContent
        model.editorNavigation.capturePath = path
        let first = (model.editorContent as NSString).range(of: "first")
        let second = (model.editorContent as NSString).range(of: "second")
        model.editorNavigation.captureSelections = { [first, second] }
        let snapshot = model.voiceEditorContext()!
        XCTAssertEqual(VoiceBackendEditTarget.selection.ranges(in: snapshot, function: nil), [first, second])
        let result = model.applyBackendVoiceEdit(snapshot, ranges: [first, second], replacements: ["one", "two"])
        XCTAssertTrue(result.contains("unsaved"))
        XCTAssertEqual(model.editorContent, "🦊 one(); two();")
        XCTAssertEqual(model.editorSavedContent, "🦊 first(); second();")
        XCTAssertEqual(model.editorNavigation.reveal?.position.selection.location, first.location + 3)
        model.editorContent = "user typed"
        XCTAssertTrue(model.applyBackendVoiceEdit(snapshot, ranges: [first], replacements: ["wrong"]).contains("newer changes"))
        XCTAssertEqual(model.editorContent, "user typed")
        model.discardEditor()
        XCTAssertTrue(model.applyBackendVoiceEdit(snapshot, ranges: [first], replacements: ["wrong"]).contains("closed or reopened"))
    }

    func testBackendEditTargetsAndResponseValidation() throws {
        let text = "🦊 function greet() { return 1 }"
        let selected = (text as NSString).range(of: "return 1")
        let function = WorkspaceCodeScope(name: "greet", kind: "function", range: NSRange(location: 3, length: (text as NSString).length - 3), signature: "function greet()")
        let context = WorkspaceVoiceEditorContext(path: "/project/a.ts", content: text, savedContent: text,
                                                  selections: [selected], scopes: [function])
        XCTAssertEqual(VoiceBackendEditTarget.cursor.ranges(in: context, function: nil), [NSRange(location: selected.location, length: 0)])
        XCTAssertEqual(VoiceBackendEditTarget.function.ranges(in: context, function: context.scope), [function.range])
        XCTAssertEqual(VoiceBackendEditTarget.file.ranges(in: context, function: nil), [NSRange(location: 0, length: (text as NSString).length)])
        XCTAssertEqual(try VoiceBackendFileEditor.parseReplacements("{\"replacements\":[\"return 2\"]}", count: 1), ["return 2"])
        XCTAssertThrowsError(try VoiceBackendFileEditor.parseReplacements("{\"replacements\":[]}", count: 1))
    }

    @MainActor
    func testBackendCursorInsertionUsesUTF16Offset() {
        let model = WorkspaceFileExplorerModel()
        let path = "/project/a.ts"
        model.openFile = .init(path: path, name: "a.ts")
        model.editorContent = "🦊 done();"
        model.editorSavedContent = model.editorContent
        model.editorNavigation.capturePath = path
        model.editorNavigation.captureSelections = { [NSRange(location: 3, length: 0)] }
        let snapshot = model.voiceEditorContext()!
        let ranges = VoiceBackendEditTarget.cursor.ranges(in: snapshot, function: nil)!
        XCTAssertTrue(model.applyBackendVoiceEdit(snapshot, ranges: ranges, replacements: ["await "]).contains("unsaved"))
        XCTAssertEqual(model.editorContent, "🦊 await done();")
        model.discardEditor()
    }

    func testExactMultilineSelectionUnicodeAndImmutableSnapshot() throws {
        let text = "// 🦊\r\nfunc greet() {\r\n  hello()\r\n  goodbye()\r\n}\r\n"
        let range = (text as NSString).range(of: "hello()\r\n  goodbye()")
        let context = WorkspaceVoiceEditorContext(path: "/project/a.swift", content: text, savedContent: "saved", selections: [range])
        XCTAssertEqual(context.cursor, .init(line: 2, character: 2))
        XCTAssertTrue(context.awareness.contains("line 3, column 3"))
        XCTAssertTrue(context.awareness.contains("Selection 3:3–4:12"))
        XCTAssertTrue(context.awareness.contains("Unsaved buffer"))
        let url = try context.writeAttachment()
        defer { try? FileManager.default.removeItem(at: url) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["buffer"] as? String, text)
        XCTAssertEqual(json["savedBuffer"] as? String, "saved")
        let selections = try XCTUnwrap(json["selections"] as? [[String: Any]])
        XCTAssertEqual(selections.first?["text"] as? String, "hello()\r\n  goodbye()")
        XCTAssertEqual(selections.first?["offset"] as? Int, range.location)
        XCTAssertTrue(context.codingInstructions(attachment: url).contains("Preserve all pre-existing unsaved edits"))
        WorkspacePreviewCapture.deleteFile(url.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Editor snapshots use the existing attachment cleanup lifecycle")
    }

    func testCodingAttachmentCarriesExactProjectTargetAndScope() throws {
        let content = "function greet() { return '🦊'; }"
        let selection = (content as NSString).range(of: "return '🦊'")
        let scope = WorkspaceCodeScope(name: "greet", kind: "function", range: NSRange(location: 0, length: content.utf16.count), signature: "function greet()")
        let context = WorkspaceVoiceEditorContext(path: "/project/src/greet.ts", content: content,
            savedContent: "function greet() {}", selections: [selection], projectRoot: "/project", scopes: [scope])
        let url = try context.writeAttachment()
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(payload["projectRoot"] as? String, "/project")
        XCTAssertEqual(payload["relativePath"] as? String, "src/greet.ts")
        XCTAssertEqual(payload["buffer"] as? String, content)
        XCTAssertEqual((payload["enclosingSymbol"] as? [String: Any])?["name"] as? String, "greet")
        XCTAssertTrue(context.codingInstructions(attachment: url).contains("Do not search the repository to rediscover"))
        XCTAssertTrue(context.awareness.contains("Project-relative target: src/greet.ts"))
    }

    func testLargeAndMultipleSelectionsAreCompleteInAttachment() throws {
        let text = String(repeating: "selected 🦊 line\n", count: 6000)
        let end = (text as NSString).length
        let ranges = [NSRange(location: 0, length: end - 20), NSRange(location: end - 10, length: 10)]
        let context = WorkspaceVoiceEditorContext(path: "/project/a.ts", content: text, savedContent: text, selections: ranges)
        XCTAssertLessThan(context.awareness.count, 3000)
        XCTAssertTrue(context.awareness.contains("preview truncated"))
        let url = try context.writeAttachment()
        defer { try? FileManager.default.removeItem(at: url) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let selections = try XCTUnwrap(json["selections"] as? [[String: Any]])
        XCTAssertEqual(selections.count, 2)
        XCTAssertEqual(selections[0]["text"] as? String, (text as NSString).substring(with: ranges[0]))
        XCTAssertEqual(json["buffer"] as? String, text)
    }

    func testInsertionAndEmptyFileDoNotInventFunctionOrSelection() {
        let context = WorkspaceVoiceEditorContext(path: "/project/new.ts", content: "", savedContent: "", selections: [.init(location: 100, length: 10)])
        XCTAssertEqual(context.cursor, .init(line: 0, character: 0))
        XCTAssertEqual(context.selections, [.init(location: 0, length: 0)])
        XCTAssertTrue(context.awareness.contains("No text selected"))
        XCTAssertNil(context.scope)
        XCTAssertTrue(context.awareness.contains("unavailable"))
    }

    func testHierarchicalScopesChooseInnermostFunctionAndRespectEndBoundary() {
        let text = "class Box {\n  func outer() {\n    func inner() { return }\n  }\n}\n"
        let symbols: [[String: Any]] = [["name": "Box", "kind": 5,
            "range": ["start": ["line": 0, "character": 0], "end": ["line": 4, "character": 1]],
            "children": [["name": "outer", "kind": 6,
                "range": ["start": ["line": 1, "character": 2], "end": ["line": 3, "character": 3]],
                "children": [["name": "inner", "kind": 12,
                    "range": ["start": ["line": 2, "character": 4], "end": ["line": 2, "character": 26]]]]]]]]
        let scopes = WorkspaceCodeScope.parse(symbols, typescript: false, text: text)
        let innerOffset = (text as NSString).range(of: "return").location
        XCTAssertEqual(WorkspaceCodeScope.enclosing(at: innerOffset, in: scopes)?.name, "Box.outer.inner")
        XCTAssertEqual(WorkspaceCodeScope.enclosing(at: 0, in: scopes)?.kind, "scope")
        XCTAssertNil(WorkspaceCodeScope.enclosing(at: text.utf16.count, in: scopes))
    }

    @MainActor
    func testLiveSelectionCaptureAndFrozenVoiceToolTarget() async throws {
        let workspace = ProjectWorkspaceViewModel(projectId: -998877)
        workspace.isFilesOpen = true
        let model = workspace.fileExplorer
        model.openFile = .init(path: "/project/a.ts", name: "a.ts")
        model.editorContent = "first(); second();"
        model.editorSavedContent = model.editorContent
        model.editorNavigation.capturePath = "/project/a.ts"
        var selection = NSRange(location: 0, length: 7)
        model.editorNavigation.captureSelections = { [selection] in [selection] }
        let target = workspace.captureVoiceEditorTarget()
        selection = NSRange(location: 9, length: 8)
        model.editorNavigation.captureSelections = { [selection] in [selection] }
        let current = workspace.captureVoiceEditorTarget()
        XCTAssertEqual(target.context?.selections.first?.location, 0)
        XCTAssertEqual(current.context?.selections.first?.location, 9)
        let reply = await workspace.executeVoiceTool(name: "getEditorContext", arguments: [:], editorTarget: target)
        XCTAssertTrue(reply.contains("Selection 1:1–1:8"))
        workspace.isFilesOpen = false
        XCTAssertNil(workspace.captureVoiceEditorTarget().context)
        let closedReply = await workspace.executeVoiceTool(name: "getEditorContext", arguments: [:], editorTarget: workspace.captureVoiceEditorTarget())
        XCTAssertTrue(closedReply.contains("No editor cursor"))
        workspace.isFilesOpen = true
        model.openFile = .init(path: "/project/b.ts", name: "b.ts")
        XCTAssertNil(workspace.captureVoiceEditorTarget().context, "A new file must not inherit the previous view's selection")
        model.discardEditor()
    }

    @MainActor
    func testReturnedEditsRefreshUnchangedDraftButProtectNewerTyping() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a.ts")
        let project = Project(id: 1, name: "Voice", displayName: nil, path: root.path, spaceId: nil, workspaceId: nil, projectType: nil, isPinned: false, createdAt: "", lastOpenedAt: nil, lastActivityAt: nil, downloadFolderPaths: [], iconPath: nil, iconSourcePath: nil, iconSourceMtime: nil, iconDeepScanRootMtime: nil, workspace: nil)
        let model = WorkspaceFileExplorerModel()
        model.activate(project)
        model.openFile = .init(path: file.path, name: "a.ts")
        model.editorContent = "draft();"
        model.editorSavedContent = "original();"
        let context = WorkspaceVoiceEditorContext(path: file.path, content: model.editorContent, savedContent: model.editorSavedContent, selections: [.init(location: 0, length: 5)])
        try "agentUpdated();".write(to: file, atomically: true, encoding: .utf8)
        await model.reconcileVoiceEdit(context)
        XCTAssertEqual(model.editorContent, "agentUpdated();")
        XCTAssertFalse(model.isEditorDirty)
        XCTAssertEqual(model.editorNavigation.reveal?.animateChanges, true)
        XCTAssertEqual(model.editorNavigation.reveal?.restoreScroll, true)
        model.editorContent = "newerTyping();"
        try "secondAgentUpdate();".write(to: file, atomically: true, encoding: .utf8)
        await model.reconcileVoiceEdit(context)
        XCTAssertEqual(model.editorContent, "newerTyping();")
        XCTAssertEqual(model.pendingVoiceDiskContent, "secondAgentUpdate();")
        await model.saveEditor()
        XCTAssertEqual(try String(contentsOf: file), "secondAgentUpdate();", "Saving must not silently overwrite an external update")
        model.resolveVoiceDiskChange(useUpdatedFile: false)
        XCTAssertTrue(model.isEditorDirty)
        XCTAssertEqual(model.editorContent, "newerTyping();")
        XCTAssertNil(model.pendingVoiceDiskContent)
        model.discardEditor()
    }
}
