import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import WebuildfyMac

@MainActor
final class CodingPreviewToolTests: XCTestCase {
    func testLiveOrdinaryUIRequestVerifiesItselfWithoutSeparateTestingInstructions() async throws {
        guard ProcessInfo.processInfo.environment["WEBUILDFY_LIVE_PREVIEW_UI_TEST"] == "1" else {
            throw XCTSkip("Opt-in implementation and self-verification test using the configured coding account.")
        }
        let display = try AiSettingsStore.loadForDisplay(databaseURL: DatabasePaths.defaultDatabaseURL)
        let credentials = AiSettingsSchema.codingCredentials(display.settings.credentials[AiSettingsCredentialKeys.coding] ?? [:], text: display.settings.credentials[AiSettingsCredentialKeys.openAiText] ?? [:])
        let fixture = try await fixture()
        defer { fixture.close() }
        let tools = try XCTUnwrap(fixture.model.previewTesting)
        await tools.start()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("webuildfy-live-preview-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "<!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'><style>body{margin:0}#wide{width:900px}h1{color:red}</style></head><body><h1>Example heading</h1><div id='wide'>Example content</div></body></html>".write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        fixture.server.contentURL = root.appendingPathComponent("index.html")
        fixture.model.webHost.reload("preview")
        let project: [String: Any] = ["projectId": -987650, "projectName": "UI verification fixture", "projectPath": root.path, "primaryProjectPath": root.path, "workspaceFolders": [["name": "Fixture", "path": root.path]], "previewTools": tools.configuration ?? [:]]
        let configured = await CodingAgentClient.shared.configure(project: project, credentials: credentials)
        XCTAssertTrue(configured.ok, configured.error ?? "Configuration failed")
        guard configured.ok else { return }
        // This ordinary UI request deliberately contains no tool names or testing instructions.
        fixture.model.webHost.clearEntries(for: "preview")
        let result = await CodingAgentClient.shared.run(projectId: -987650, task: "In index.html, change the heading color to #2563eb and make the wide content fit mobile screens.", contextItems: [], previewUrl: fixture.server.url("/fixture"))
        XCTAssertTrue(result.ok, result.error ?? "Task did not start")
        guard let runId = result.runId else { return }
        await waitUntil(timeout: 240) { fixture.model.codingRuns.first(where: { $0.runId == runId })?.status == "idle" }
        let report = try XCTUnwrap(tools.verificationReports[runId], "The coding task completed without recording its own browser verification")
        XCTAssertGreaterThanOrEqual((report["capturedScreenshots"] as? [[String: Any]])?.count ?? 0, 1)
        XCTAssertGreaterThanOrEqual(report["diagnosticReads"] as? Int ?? 0, 1)
        let color = try await fixture.model.webHost.evaluateJavaScript(tabId: "preview", source: "getComputedStyle(document.querySelector('h1')).color")
        XCTAssertEqual(color as? String, "rgb(37, 99, 235)", "The agent must reload and inspect its actual implementation")
        await CodingAgentClient.shared.release(projectId: -987650)
    }
    func testLiveConfiguredCodingEngineInspectsTheExistingPreview() async throws {
        guard ProcessInfo.processInfo.environment["WEBUILDFY_LIVE_PREVIEW_TEST"] == "1" else {
            throw XCTSkip("Opt-in provider test; set WEBUILDFY_LIVE_PREVIEW_TEST=1 to use the configured coding account.")
        }
        let display = try AiSettingsStore.loadForDisplay(databaseURL: DatabasePaths.defaultDatabaseURL)
        let credentials = AiSettingsSchema.codingCredentials(display.settings.credentials[AiSettingsCredentialKeys.coding] ?? [:], text: display.settings.credentials[AiSettingsCredentialKeys.openAiText] ?? [:])
        let fixture = try await fixture()
        defer { fixture.close() }
        let tools = try XCTUnwrap(fixture.model.previewTesting)
        await tools.start()
        fixture.model.approvalSummaryGenerator = { _, _ in "Click the local fixture's Test button. This changes only a test page marker." }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("webuildfy-live-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project: [String: Any] = ["projectId": -987650, "projectName": "Browser verification fixture", "projectPath": root.path, "primaryProjectPath": root.path, "workspaceFolders": [["name": "Fixture", "path": root.path]], "previewTools": tools.configuration ?? [:]]
        let configured = await CodingAgentClient.shared.configure(project: project, credentials: credentials)
        XCTAssertTrue(configured.ok, configured.error ?? "Configuration failed")
        guard configured.ok else { return }
        let result = await CodingAgentClient.shared.run(projectId: -987650, task: "This is an integration test of the existing Webuildfy preview tools. Do not edit or read repository files, use shell tools, type, or install anything. The preview fixture is already open. Use preview_viewport at 375x812, preview_snapshot, preview_screenshot (inspect its image), preview_diagnostics, then preview_interact to click only the 'Test button' once. Routine browser testing must not request approval; wait for the click result. Finally call preview_report. The fixture deliberately contains overflow, a console/runtime error, and a failed request; report those facts, do not fix them. Report what you inspected and its limitations in a brief final reply. Use the Webuildfy runId below for all tool calls.", contextItems: [], previewUrl: fixture.server.url("/fixture"))
        XCTAssertTrue(result.ok, result.error ?? "Task did not start")
        guard let runId = result.runId else { return }
        var approvedFixtureClick = false
        await waitUntil(timeout: 180) {
            if !approvedFixtureClick, let request = fixture.model.codingInteractions.first(where: { $0.id.hasPrefix("preview-") && $0.canApprove }) {
                approvedFixtureClick = true
                Task { await fixture.model.respondToCodingInteraction(request, approved: true, answers: []) }
            }
            return fixture.model.codingRuns.first(where: { $0.runId == runId })?.status == "idle"
        }
        XCTAssertFalse(approvedFixtureClick, "Routine fixture clicks must not request approval")
        let report = try XCTUnwrap(tools.verificationReports[runId], "The live coding agent did not record browser verification")
        XCTAssertGreaterThanOrEqual((report["capturedScreenshots"] as? [[String: Any]])?.count ?? 0, 1)
        XCTAssertGreaterThanOrEqual(report["diagnosticReads"] as? Int ?? 0, 1)
        let screenshots = try XCTUnwrap(report["capturedScreenshots"] as? [[String: Any]])
        XCTAssertEqual((screenshots.first?["viewport"] as? [String: Int])?["width"], 375)
        await CodingAgentClient.shared.release(projectId: -987650)
    }
    func testLoopbackMCPListsSchemasReturnsImagesAndRejectsWrongCapabilityAndBrowserOrigins() async throws {
        let server = CodingPreviewToolServer()
        defer { server.stop() }
        var called = false
        server.execute = { name, args in
            called = true
            XCTAssertEqual(name, "preview_screenshot")
            XCTAssertEqual(args["runId"] as? String, "run")
            return CodingPreviewToolServer.result(["ok": true], image: "aW1hZ2U=")
        }
        try await server.start()
        let endpoint = try XCTUnwrap(server.url)
        let list = try await rpc(endpoint, method: "tools/list")
        let tools = try XCTUnwrap(list["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 8)
        for tool in tools {
            XCTAssertTrue(((tool["inputSchema"] as? [String: Any])?["required"] as? [String])?.contains("runId") == true)
        }
        let result = try await rpc(endpoint, method: "tools/call", params: ["name": "preview_screenshot", "arguments": ["runId": "run"]])
        XCTAssertTrue(called)
        XCTAssertEqual((result["content"] as? [[String: Any]])?.last?["type"] as? String, "image")
        var request = URLRequest(url: URL(string: endpoint + "wrong")!)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
        request.url = URL(string: endpoint)
        request.setValue("https://example.com", forHTTPHeaderField: "Origin")
        let (_, crossOrigin) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((crossOrigin as? HTTPURLResponse)?.statusCode, 400)
    }

    func testRealPreviewScreenshotsMatchAllFourViewportsAndReturnRuntimeAndNetworkErrors() async throws {
        let fixture = try await fixture()
        defer { fixture.close() }
        let tools = try XCTUnwrap(fixture.model.previewTesting)
        var paths: [String] = []
        defer { paths.forEach(WorkspacePreviewCapture.deleteFile) }
        for (width, height) in [(375, 812), (768, 1024), (1440, 900), (1920, 1080)] {
            let resized = await tools.execute("preview_viewport", arguments: ["runId": "run", "width": width, "height": height])
            XCTAssertFalse(resized["isError"] as? Bool ?? true, "\(resized)")
            let snapshot = try text(await tools.execute("preview_snapshot", arguments: ["runId": "run"]))
            XCTAssertTrue((snapshot["text"] as? String)?.contains("Ready") == true)
            XCTAssertEqual((snapshot["viewport"] as? [String: Int])?["width"], width)
            XCTAssertEqual((snapshot["layout"] as? [String: Any])?["horizontalOverflow"] as? Bool, width < 900)
            let screenshot = await tools.execute("preview_screenshot", arguments: ["runId": "run"])
            let metadata = try text(screenshot)
            let imageContent = try XCTUnwrap((screenshot["content"] as? [[String: Any]])?.last)
            let imageBytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(imageContent["data"] as? String)))
            let image = try XCTUnwrap(NSBitmapImageRep(data: imageBytes))
            XCTAssertEqual(image.pixelsWide, width)
            XCTAssertEqual(image.pixelsHigh, height)
            if let path = (metadata["screenshot"] as? [String: Any])?["path"] as? String { paths.append(path) }
        }
        let diagnostics = try text(await tools.execute("preview_diagnostics", arguments: ["runId": "run"]))
        let errors = try XCTUnwrap(diagnostics["consoleErrors"] as? [[String: Any]])
        XCTAssertTrue(errors.contains { ($0["message"] as? String)?.contains("fixture-console") == true })
        XCTAssertTrue(errors.contains { ($0["message"] as? String)?.contains("fixture-runtime") == true })
        XCTAssertFalse((diagnostics["networkFailures"] as? [[String: Any]] ?? []).isEmpty)
        let report = try text(await tools.execute("preview_report", arguments: ["runId": "run", "tested": "Fixture pages and all four sizes", "issuesFixed": "None", "remainingIssues": "Known fixture overflow", "limitations": "Fixture only"]))
        let verification = try XCTUnwrap(report["verification"] as? [String: Any])
        XCTAssertEqual((verification["capturedScreenshots"] as? [[String: Any]])?.count, 4)
        XCTAssertEqual(verification["diagnosticReads"] as? Int, 1)
        XCTAssertEqual(verification["observedLimitations"] as? [String], [])
        tools.finish(runId: "run")
        XCTAssertTrue(tools.viewports.isEmpty)
        XCTAssertTrue(fixture.model.webHost.testingOrigins.isEmpty)
    }

    func testRoutineInputIsAutomaticAndDestructiveClickStillRequiresApproval() async throws {
        let fixture = try await fixture()
        defer { fixture.close() }
        let model = fixture.model
        let tools = try XCTUnwrap(model.previewTesting)
        model.approvalSummaryGenerator = { _, _ in "Delete the selected test record." }
        let snapshot = try text(await tools.execute("preview_snapshot", arguments: ["runId": "run"]))
        let elements = try XCTUnwrap(snapshot["elements"] as? [[String: Any]])
        let ref = try XCTUnwrap(elements.first(where: { $0["tag"] as? String == "button" })?["ref"] as? String)
        let inputRef = try XCTUnwrap(elements.first(where: { $0["tag"] as? String == "input" })?["ref"] as? String)
        for args: [String: Any] in [
            ["action": "click", "ref": ref], ["action": "type", "ref": inputRef, "text": "Feedback"],
            ["action": "key", "key": "Enter"], ["action": "key", "key": "Tab"]
        ] {
            var args = args; args["runId"] = "run"
            let result = await tools.execute("preview_interact", arguments: args)
            XCTAssertFalse(result["isError"] as? Bool ?? true, "\(result)")
            XCTAssertTrue(model.codingInteractions.isEmpty)
        }
        _ = try await model.webHost.evaluateJavaScript(tabId: "preview", source: "document.querySelector('button').textContent='Delete record';document.body.dataset.clicked='';void 0;")
        let declined = Task { await tools.execute("preview_interact", arguments: ["runId": "run", "action": "click", "ref": ref]) }
        await waitUntil { model.codingInteractions.first?.canApprove == true }
        let unchanged = try await model.webHost.evaluateJavaScript(tabId: "preview", source: "document.body.dataset.clicked")
        XCTAssertEqual(unchanged as? String, "")
        await model.respondToCodingInteraction(model.codingInteractions[0], approved: false, answers: [])
        let denied = await declined.value
        XCTAssertTrue(denied["isError"] as? Bool ?? false)
        let pending = Task { await tools.execute("preview_interact", arguments: ["runId": "run", "action": "click", "ref": ref]) }
        await waitUntil { model.codingInteractions.first?.canApprove == true }
        tools.finish(runId: "run")
        let stopped = await pending.value
        XCTAssertTrue(stopped["isError"] as? Bool ?? false)
        XCTAssertTrue(model.codingInteractions.isEmpty)
    }

    func testDestructiveBrowserClassificationIncludesDatabaseOperations() {
        for label in ["Delete record", "Remove files", "Drop table", "Run migration", "Rollback database", "Factory reset"] {
            XCTAssertTrue(CodingPreviewTools.interactionNeedsApproval(action: "click", key: nil, control: label))
            XCTAssertTrue(CodingPreviewTools.interactionNeedsApproval(action: "key", key: "Enter", control: label))
        }
        for label in ["Submit feedback", "Next page", "Search", "Save draft", "Open settings"] {
            XCTAssertFalse(CodingPreviewTools.interactionNeedsApproval(action: "click", key: nil, control: label))
        }
    }

    func testCrossOriginRedirectIsBlockedByTheSharedNavigationDelegate() async throws {
        let fixture = try await fixture()
        defer { fixture.close() }
        let tools = try XCTUnwrap(fixture.model.previewTesting)
        _ = await tools.execute("preview_snapshot", arguments: ["runId": "run"])
        let result = await tools.execute("preview_navigate", arguments: ["runId": "run", "action": "open", "url": fixture.server.url("/redirect")])
        XCTAssertTrue(result["isError"] as? Bool ?? false)
        await waitUntil { fixture.model.webHost.blockedTestingNavigation["preview"] != nil }
        XCTAssertEqual(fixture.model.webHost.blockedTestingNavigation["preview"], "https://example.com/blocked")
        XCTAssertNotEqual(fixture.model.webHost.currentURL(for: "preview"), "https://example.com/blocked")
    }

    func testOriginsUseExactSchemeHostAndPortAndRejectCredentialsAndExecutableURLs() {
        XCTAssertEqual(CodingPreviewTools.origin("http://LOCALHOST:3000/a?secret=x"), "http://localhost:3000")
        XCTAssertNotEqual(CodingPreviewTools.origin("http://localhost:3000"), CodingPreviewTools.origin("http://localhost:3001"))
        for url in ["file:///etc/passwd", "javascript:alert(1)", "https://user:password@example.com", "data:text/html,hi"] {
            XCTAssertNil(CodingPreviewTools.origin(url))
        }
        XCTAssertEqual(CodingPreviewTools.redactedURL("https://user:pass@example.com/a?token=private#secret"), "https://example.com/a")
        for url in ["http://localhost:3000/api/delete?id=1", "http://localhost:3000/api?action=publish"] {
            XCTAssertTrue(CodingPreviewTools.navigationNeedsApproval(url))
        }
        XCTAssertFalse(CodingPreviewTools.navigationNeedsApproval("http://localhost:3000/products/details"))
    }

    func testReportNamesMissingEvidenceAndRepeatedFailuresStop() async throws {
        let fixture = try await fixture()
        defer { fixture.close() }
        let tools = try XCTUnwrap(fixture.model.previewTesting)
        let result = try text(await tools.execute("preview_report", arguments: ["runId": "run", "tested": "Unavailable", "limitations": "Not tested"]))
        XCTAssertEqual(((result["verification"] as? [String: Any])?["observedLimitations"] as? [String])?.count, 2)
        for _ in 0..<3 {
            let failed = await tools.execute("preview_wait", arguments: ["runId": "run", "selector": "#never-exists", "timeoutMs": 100])
            XCTAssertTrue(failed["isError"] as? Bool ?? false)
        }
        let stopped = try text(await tools.execute("preview_wait", arguments: ["runId": "run", "selector": "#never-exists", "timeoutMs": 100]))
        XCTAssertTrue((stopped["error"] as? String)?.contains("Stop retrying") == true)
        tools.finish(runId: "run")
        let late = await tools.execute("preview_snapshot", arguments: ["runId": "run"])
        XCTAssertTrue(late["isError"] as? Bool ?? false)
    }

    @MainActor private struct Fixture {
        let model: ProjectWorkspaceViewModel
        let server: PreviewTestServer
        let window: NSWindow
        func close() { model.previewTesting?.stop(); model.webHost.remove("preview"); window.orderOut(nil); server.stop() }
    }

    private func fixture() async throws -> Fixture {
        _ = NSApplication.shared
        let html = """
        <!doctype html><html><head><title>Preview fixture</title><meta name="viewport" content="width=device-width,initial-scale=1"><style>body{margin:0}#wide{width:900px}</style></head><body>
        <h1>Ready</h1><div id="wide">Wide fixture content</div><input aria-label="Name"><button onclick="document.body.dataset.clicked='yes'">Test button</button>
        <script>setTimeout(()=>{console.error('fixture-console');fetch('/missing');setTimeout(()=>{throw new Error('fixture-runtime')},10)},50)</script>
        </body></html>
        """
        let server = try PreviewTestServer(failures: ["/missing": .max], content: html, redirects: ["/redirect": "https://example.com/blocked"])
        try await server.start()
        let model = ProjectWorkspaceViewModel(projectId: -987650)
        let url = server.url("/fixture")
        model.previewTabs = [.init(id: "preview", label: "Test", url: url, isPrimary: true, isBookmarked: false)]
        model.activeTabId = "preview"
        model.registerCodingRunStarted(runId: "run", task: "Check the fixture")
        let host = NSHostingView(rootView: PreviewHarness(model: model))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        model.webHost.load(URL(string: url)!, in: "preview")
        await waitUntil { model.webHost.pageTitle(for: "preview") != nil && !model.webHost.isLoading("preview") }
        try await Task.sleep(for: .milliseconds(150))
        return Fixture(model: model, server: server, window: window)
    }

    private struct PreviewHarness: View {
        @Bindable var model: ProjectWorkspaceViewModel
        var body: some View {
            WorkspaceWebView(webView: model.webHost.webView(for: "preview"), testingViewport: model.previewTesting?.viewports["preview"])
        }
    }

    private func text(_ result: [String: Any]) throws -> [String: Any] {
        let text = try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func rpc(_ url: String, method: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["result"] as? [String: Any])
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(condition(), "Timed out waiting for the preview")
    }
}
