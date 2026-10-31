import AppKit
import Observation

@MainActor
@Observable
final class CodingPreviewTools {
    private final class Session {
        let tabId: String
        var origins: Set<String>
        var calls = 0
        var screenshots: [[String: Any]] = []
        var diagnosticReads = 0
        init(tabId: String, origins: Set<String>) { self.tabId = tabId; self.origins = origins }
    }

    private weak var workspace: ProjectWorkspaceViewModel?
    private let projectId: Int
    private let server = CodingPreviewToolServer()
    private var sessions: [String: Session] = [:]
    private var stoppedRuns: Set<String> = []
    private var busy = false
    private var failureCounts: [String: Int] = [:]
    var viewports: [String: CGSize] = [:]
    private(set) var startupError: String?
    private(set) var verificationReports: [String: [String: Any]] = [:]

    init(workspace: ProjectWorkspaceViewModel, projectId: Int) {
        self.workspace = workspace
        self.projectId = projectId
        server.execute = { [weak self] name, arguments in
            guard let self else { return CodingPreviewToolServer.failure("The workspace has closed.") }
            return await self.execute(name, arguments: arguments)
        }
    }

    func start() async {
        do { try await server.start(); startupError = nil }
        catch { startupError = "The app could not start its preview tools." }
    }

    var configuration: [String: Any]? {
        server.url.map { ["webuildfy_preview": ["http": ["type": 1, "url": $0]]] }
    }

    func finish(runId: String) {
        stoppedRuns.insert(runId)
        guard let session = sessions.removeValue(forKey: runId) else { return }
        if let workspace {
            Task {
                _ = try? await workspace.webHost.evaluateJavaScript(tabId: session.tabId, source: "(window.__webuildfyCancelledRuns ||= []).push(\(CodingPreviewScripts.literal(runId))); void 0;")
            }
        }
        viewports[session.tabId] = nil
        workspace?.webHost.testingOrigins[session.tabId] = nil
        workspace?.webHost.blockedTestingNavigation[session.tabId] = nil
        workspace?.webHost.approvedTestingNavigations[session.tabId] = nil
        workspace?.webHost.allowsApprovedTestingInputNavigation.remove(session.tabId)
        workspace?.resolvePreviewApprovals(runId: runId)
    }

    func stop() {
        for runId in Array(sessions.keys) { finish(runId: runId) }
        server.stop()
    }

    func execute(_ name: String, arguments: [String: Any]) async -> [String: Any] {
        let fingerprint = "\(arguments["runId"] as? String ?? ""):\(name):\((try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]))?.hashValue ?? 0)"
        guard failureCounts[fingerprint, default: 0] < 3 else {
            return CodingPreviewToolServer.failure("This exact check has failed three times. Stop retrying it and report the verification limitation.")
        }
        let result = await perform(name, arguments: arguments)
        if result["isError"] as? Bool == true { failureCounts[fingerprint, default: 0] += 1 }
        else { failureCounts[fingerprint] = nil }
        return result
    }

    private func perform(_ name: String, arguments: [String: Any]) async -> [String: Any] {
        guard let workspace, let runId = arguments["runId"] as? String,
              !stoppedRuns.contains(runId),
              workspace.codingRuns.contains(where: { $0.runId == runId && $0.status == "working" }),
              !workspace.isEndingSession else { return CodingPreviewToolServer.failure("This coding task is no longer running.") }
        guard !busy else { return CodingPreviewToolServer.failure("The shared preview is busy. Retry after the current action completes; do not start another browser.") }
        busy = true
        defer { busy = false }
        let session: Session
        if let current = sessions[runId] { session = current }
        else {
            let tabId = workspace.activeTabId
            guard workspace.activeTab != nil else { return CodingPreviewToolServer.failure("No preview tab is configured. Report that browser verification is unavailable.") }
            if sessions.values.contains(where: { $0.tabId == tabId }) {
                return CodingPreviewToolServer.failure("Another coding task owns this preview tab. Wait for it to finish.")
            }
            var origins = Set(workspace.projectActions.compactMap { $0.effectivePreviewURL.flatMap(Self.origin) })
            if let url = workspace.currentPreviewPageURL(), PreviewAddress.isLocalDev(url), let origin = Self.origin(url) { origins.insert(origin) }
            session = Session(tabId: tabId, origins: origins)
            sessions[runId] = session
            workspace.webHost.testingOrigins[tabId] = origins
        }
        session.calls += 1
        guard session.calls <= 96 else { return CodingPreviewToolServer.failure("The task reached its browser action limit. Report the remaining verification limits; do not retry.") }
        let tabId = session.tabId
        do {
            if name == "preview_navigate", (arguments["action"] as? String ?? "open") == "open" {
                guard let raw = arguments["url"] as? String, let url = URL(string: raw),
                      let origin = Self.origin(raw) else { return CodingPreviewToolServer.failure("Use an absolute HTTP or HTTPS test URL without credentials.") }
                guard await authorizeOrigin(origin, session: session, runId: runId) else { return CodingPreviewToolServer.failure("Navigation was declined. Do not bypass this decision.") }
                if Self.navigationNeedsApproval(raw) {
                    let approved = await workspace.requestPreviewApproval(runId: runId, details: ["action": "Open a potentially consequential test URL", "url": Self.redactedURL(raw), "effect": "The address suggests signing out, deleting or resetting data, publishing, payment, or another saved-state change."])
                    guard approved, sessions[runId] === session else { return CodingPreviewToolServer.failure("Navigation was declined or the task ended. Do not bypass this decision.") }
                    workspace.webHost.approvedTestingNavigations[tabId, default: []].insert(raw)
                }
                workspace.webHost.blockedTestingNavigation[tabId] = nil
                workspace.webHost.load(url, in: tabId, force: true)
                return CodingPreviewToolServer.result(await wait(tabId: tabId, arguments: [:]))
            }
            if name == "preview_report" {
                let observed: [String] = (session.screenshots.isEmpty ? ["No browser screenshots were captured or visually verified through these tools."] : [])
                    + (session.diagnosticReads == 0 ? ["Browser diagnostics were not checked through these tools."] : [])
                let report: [String: Any] = ["tested": arguments["tested"] as? String ?? "", "issuesFixed": arguments["issuesFixed"] as? String ?? "", "remainingIssues": arguments["remainingIssues"] as? String ?? "", "limitations": arguments["limitations"] as? String ?? "", "observedLimitations": observed, "capturedScreenshots": session.screenshots, "diagnosticReads": session.diagnosticReads]
                verificationReports[runId] = report
                return CodingPreviewToolServer.result(["ok": true, "verification": report, "instruction": "Include this verification and observed limitations in your final answer. Capturing an image alone does not establish that the UI passed."])
            }
            if name == "preview_diagnostics" {
                session.diagnosticReads += 1
                let authorized = workspace.webHost.currentURL(for: tabId).flatMap(Self.origin).map(session.origins.contains) == true
                var diagnostics: [String: Any] = ["ok": true, "pageDiagnosticsAvailable": false, "limitation": "No loaded page in an authorized testing environment. Open a configured test URL before browser verification."]
                if authorized, let page = try? await object(CodingPreviewScripts.diagnostics, tabId: tabId) {
                    diagnostics = page
                    diagnostics["pageDiagnosticsAvailable"] = true
                }
                diagnostics["configuredTestURLs"] = workspace.projectActions.compactMap(\.effectivePreviewURL).map(Self.redactedURL)
                diagnostics["networkFailures"] = workspace.webHost.entries(for: tabId).filter { $0.error != nil || ($0.status ?? 0) >= 400 }.prefix(30).map {
                    ["url": Self.redactedURL($0.url), "status": $0.status as Any? ?? NSNull(), "error": $0.error as Any? ?? NSNull(), "time": $0.startedAt.timeIntervalSince1970] as [String: Any]
                }
                diagnostics["blockedNavigation"] = workspace.webHost.blockedTestingNavigation[tabId].map(Self.redactedURL) as Any? ?? NSNull()
                var logs: [[String: Any]] = []
                for action in workspace.projectActions.filter({ $0.isRunning || ["error", "failed"].contains($0.status) }).prefix(4) {
                    let result = await ProjectActionsClient.shared.getLogs(projectId: projectId, actionId: action.id)
                    logs.append(["name": action.name, "running": action.isRunning, "logs": String((result.logs ?? "").suffix(12_000))])
                }
                diagnostics["developmentServerLogs"] = logs
                return CodingPreviewToolServer.result(diagnostics)
            }
            guard let current = workspace.webHost.currentURL(for: tabId), let origin = Self.origin(current),
                  await authorizeOrigin(origin, session: session, runId: runId) else {
                return CodingPreviewToolServer.failure("Open a configured test URL before inspecting or interacting with the page.")
            }
            switch name {
            case "preview_navigate":
                workspace.webHost.blockedTestingNavigation[tabId] = nil
                switch arguments["action"] as? String {
                case "reload": workspace.webHost.reload(tabId)
                case "back":
                    guard workspace.webHost.canGoBack(tabId) else { return CodingPreviewToolServer.failure("There is no previous page.") }
                    workspace.webHost.goBack(tabId)
                case "forward":
                    guard workspace.webHost.canGoForward(tabId) else { return CodingPreviewToolServer.failure("There is no next page.") }
                    workspace.webHost.goForward(tabId)
                default: return CodingPreviewToolServer.failure("Unknown navigation action.")
                }
                return CodingPreviewToolServer.result(await wait(tabId: tabId, arguments: [:]))
            case "preview_snapshot":
                var snapshot = try await object(PreviewComputerUseRunner.snapshotScript, tabId: tabId)
                snapshot["layout"] = try await object(CodingPreviewScripts.layout, tabId: tabId)
                return CodingPreviewToolServer.result(snapshot)
            case "preview_wait": return CodingPreviewToolServer.result(await wait(tabId: tabId, arguments: arguments))
            case "preview_viewport":
                if arguments["restore"] as? Bool == true { viewports[tabId] = nil }
                else {
                    guard let width = arguments["width"] as? Int, let height = arguments["height"] as? Int,
                          (240...2560).contains(width), (240...1600).contains(height) else {
                        return CodingPreviewToolServer.failure("Provide width 240–2560 and height 240–1600 in CSS pixels.")
                    }
                    viewports[tabId] = CGSize(width: width, height: height)
                }
                try await Task.sleep(for: .milliseconds(350))
                let actual = try await object("({width:innerWidth,height:innerHeight})", tabId: tabId)
                if let requested = viewports[tabId], (actual["width"] as? Double != requested.width || actual["height"] as? Double != requested.height) {
                    return CodingPreviewToolServer.failure("The preview could not apply the requested viewport. Keep the app preview visible and report the actual size; do not claim this size was tested.")
                }
                return CodingPreviewToolServer.result(["ok": true, "viewport": actual])
            case "preview_screenshot":
                guard !workspace.webHost.isLoading(tabId) else { return CodingPreviewToolServer.failure("The page is still loading. Wait for the page before capturing it.") }
                let image = try await workspace.webHost.captureFullPage(tabId: tabId)
                let viewport = try await object("({width:innerWidth,height:innerHeight})", tabId: tabId)
                let maxPixelSize = max(viewport["width"] as? Double ?? 0, viewport["height"] as? Double ?? 0)
                guard maxPixelSize > 1, let data = WorkspacePreviewCapture.jpegData(from: image, maxPixelSize: maxPixelSize), data.count <= 8 * 1024 * 1024 else {
                    return CodingPreviewToolServer.failure("Could not encode the preview screenshot.")
                }
                let file = try WorkspacePreviewCapture.writeJPEG(data, projectId: projectId)
                let capture: [String: Any] = ["path": file.path, "viewport": viewport, "url": workspace.webHost.currentURL(for: tabId) ?? ""]
                session.screenshots.append(capture)
                return CodingPreviewToolServer.result(["ok": true, "screenshot": capture, "instruction": "Inspect this image before reporting visual verification. This captures the viewport; scroll and capture again for content below it."], image: data.base64EncodedString())
            case "preview_interact":
                return CodingPreviewToolServer.result(try await interact(arguments, session: session, runId: runId))
            default: return CodingPreviewToolServer.failure("Unknown preview tool.")
            }
        } catch { return CodingPreviewToolServer.failure("Preview action failed: \(error.localizedDescription). Inspect the page before retrying; report persistent failures.") }
    }

    private func authorizeOrigin(_ origin: String, session: Session, runId: String) async -> Bool {
        guard let workspace else { return false }
        if session.origins.contains(origin) { return true }
        let approved = await workspace.requestPreviewApproval(runId: runId, details: ["action": "Authorize browser testing on an additional origin", "origin": origin, "scope": "This coding task only. Existing login cookies may be used. State-changing actions still require separate approval."])
        guard approved, sessions[runId] === session else { return false }
        session.origins.insert(origin)
        workspace.webHost.testingOrigins[session.tabId] = session.origins
        return true
    }

    private func interact(_ arguments: [String: Any], session: Session, runId: String) async throws -> [String: Any] {
        guard let workspace else { throw CancellationError() }
        let tabId = session.tabId
        let action = arguments["action"] as? String ?? ""
        if action == "scroll" {
            let direction = arguments["direction"] as? String ?? "down"
            guard ["up", "down", "left", "right"].contains(direction) else { return ["ok": false, "error": "Invalid direction."] }
            return try await object(PreviewComputerUseRunner.scrollScript(direction: direction, amount: min(max((arguments["amount"] as? NSNumber)?.doubleValue ?? 420, 1), 1600)), tabId: tabId)
        }
        let ref = arguments["ref"] as? String ?? ""
        let inspection = PreviewComputerUseRunner.findScript(ref: ref, action: "function(el) { const value = String(el.value || ''); let valueHash = 0; for(const char of value) valueHash = ((valueHash << 5) - valueHash + char.charCodeAt(0)) | 0; return {ok:true,metadata:{tag:el.tagName,type:el.type||'',href:el.getAttribute('href')||'',label:[el.getAttribute('aria-label'),el.innerText,el.getAttribute('title'),el.name,el.id,el.getAttribute('href'),el.form?.getAttribute('action')].filter(Boolean).join(' ').slice(0,500),valueHash}}; }")
        var target: Data?
        var controlLabel = "Focused control"
        if action == "click" || action == "type" {
            guard !ref.isEmpty, ref.allSatisfy(\.isNumber) else { return ["ok": false, "error": "Use a numbered ref from a fresh snapshot."] }
            let inspected = try await object(inspection, tabId: tabId)
            guard inspected["ok"] as? Bool == true else { return inspected }
            target = try JSONSerialization.data(withJSONObject: ["metadata": inspected["metadata"] ?? [:], "url": inspected["url"] ?? ""], options: [.sortedKeys])
            controlLabel = (inspected["metadata"] as? [String: Any])?["label"] as? String ?? "Page control"
            if action == "type", (arguments["text"] as? String ?? "").count > 2000 { return ["ok": false, "error": "Type at most 2000 characters per action."] }
        } else if action == "key" {
            guard ["Enter", "Tab", "Escape", "ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight", "Backspace"].contains(arguments["key"] as? String ?? "") else {
                return ["ok": false, "error": "Unsupported key."]
            }
        } else { return ["ok": false, "error": "Unsupported interaction."] }
        // Approve only a destructive target, rather than every DOM event.
        if action == "key", arguments["key"] as? String == "Enter" {
            let focus = try await object(CodingPreviewScripts.focusedAction, tabId: tabId)
            controlLabel = focus["description"] as? String ?? "Focused control"
        }
        let needsApproval = Self.interactionNeedsApproval(action: action, key: arguments["key"] as? String, control: controlLabel)
        let pageURL = workspace.webHost.currentURL(for: tabId)
        var approved = true
        if needsApproval { approved = await workspace.requestPreviewApproval(runId: runId, details: ["action": "Perform a destructive or consequential browser action", "interaction": action, "control": controlLabel, "page": Self.redactedURL(pageURL ?? ""), "effect": "This control indicates deletion, database changes, irreversible reset, payment, or another consequential operation."]) }
        guard approved, sessions[runId] === session else { return ["ok": false, "error": "The interaction was declined or the task ended. Do not bypass the decision."] }
        guard pageURL == workspace.webHost.currentURL(for: tabId) else { return ["ok": false, "error": "The page changed while approval was pending. Inspect it again before requesting a new action."] }
        if let target {
            let inspected = try await object(inspection, tabId: tabId)
            let current = try JSONSerialization.data(withJSONObject: ["metadata": inspected["metadata"] ?? [:], "url": inspected["url"] ?? ""], options: [.sortedKeys])
            guard inspected["ok"] as? Bool == true, current == target else { return ["ok": false, "error": "The control changed while awaiting approval. Take a fresh snapshot; the previous approval cannot apply to the new control."] }
        }
        let script: String
        switch action {
        case "click": script = PreviewComputerUseRunner.findScript(ref: ref, action: PreviewComputerUseRunner.clickAction)
        case "type": script = PreviewComputerUseRunner.typeScript(ref: ref, text: arguments["text"] as? String ?? "", runKey: runId)
        default: script = PreviewComputerUseRunner.keyScript(arguments["key"] as? String ?? "")
        }
        workspace.webHost.allowsApprovedTestingInputNavigation.insert(tabId)
        defer { workspace.webHost.allowsApprovedTestingInputNavigation.remove(tabId) }
        let result: [String: Any]
        if action == "type" {
            result = try await workspace.webHost.evaluateAsyncJavaScript(tabId: tabId, expression: script) as? [String: Any] ?? ["ok": false, "error": "Typing returned no result."]
        } else { result = try await object(script, tabId: tabId) }
        _ = await wait(tabId: tabId, arguments: [:])
        return result
    }

    private func object(_ script: String, tabId: String) async throws -> [String: Any] {
        guard let workspace else { throw CancellationError() }
        let result = try await workspace.webHost.evaluateJavaScript(tabId: tabId, source: script)
        return result as? [String: Any] ?? ["ok": false, "error": "The preview returned no page state."]
    }

    private func wait(tabId: String, arguments: [String: Any]) async -> [String: Any] {
        let timeout = min(max((arguments["timeoutMs"] as? NSNumber)?.doubleValue ?? 6000, 100), 8000)
        let text = CodingPreviewScripts.literal(arguments["text"] as? String ?? "")
        let selector = CodingPreviewScripts.literal(arguments["selector"] as? String ?? "")
        let deadline = Date().addingTimeInterval(timeout / 1000)
        repeat {
            guard !Task.isCancelled, let workspace, !workspace.isEndingSession else { return ["ok": false, "error": "Testing stopped."] }
            if workspace.webHost.blockedTestingNavigation[tabId] != nil {
                return ["ok": false, "error": "Navigation was blocked by testing boundaries. Use explicit navigation to request approval for another origin or a consequential URL. Browser downloads require a manual destination."]
            }
            if !workspace.webHost.isLoading(tabId), let document = workspace.webHost.entries(for: tabId).first(where: { $0.resourceType == "mainFrame" }), document.error != nil || (document.status ?? 0) >= 400 {
                return ["ok": false, "error": document.error ?? "The page returned HTTP \(document.status ?? 0)."]
            }
            if !workspace.webHost.isLoading(tabId), let state = try? await object("({ok:document.readyState !== 'loading' && (!\(text) || document.body?.innerText.includes(\(text))) && (!\(selector) || !!document.querySelector(\(selector))), viewport:{width:innerWidth,height:innerHeight},url:location.href})", tabId: tabId), state["ok"] as? Bool == true {
                return state
            }
            try? await Task.sleep(for: .milliseconds(100))
        } while Date() < deadline
        return ["ok": false, "error": "The page or expected content did not become ready before the timeout."]
    }

    nonisolated static func origin(_ raw: String) -> String? {
        guard let url = URLComponents(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        let renderedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(renderedHost):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    nonisolated static func redactedURL(_ raw: String) -> String {
        guard var url = URLComponents(string: raw) else { return "" }
        url.user = nil; url.password = nil; url.query = nil; url.fragment = nil
        return url.string ?? ""
    }

    nonisolated static func interactionNeedsApproval(action: String, key: String?, control: String) -> Bool {
        guard action == "click" || (action == "key" && key == "Enter") else { return false }
        return control.range(of: #"(?i)\b(delete|remove|destroy|rm|rmdir|mkfs|drop|truncate|purge|wipe|erase|migrat(?:e|ion|ions)|rollback|reset|factory|format|purchase|checkout|payment|transfer|deploy|publish)\b"#, options: .regularExpression) != nil
    }

    nonisolated static func navigationNeedsApproval(_ raw: String) -> Bool {
        guard let url = URLComponents(string: raw) else { return true }
        let values = url.path + " " + (url.queryItems ?? []).map { $0.name + "=" + ($0.value ?? "") }.joined(separator: " ")
        return values.range(of: #"(?i)(?:^|[/_?&=\s-])(delete|destroy|remove|reset|drop|truncate|purge|wipe|migrate|migration|rollback|purchase|checkout|pay|payment|publish|deploy|transfer)(?:$|[/_?&=\s-])"#, options: .regularExpression) != nil
    }
}

enum CodingPreviewScripts {
    static func literal(_ value: String) -> String {
        String(String(decoding: try! JSONSerialization.data(withJSONObject: [value]), as: UTF8.self).dropFirst().dropLast())
    }
    static let installDiagnostics = """
    (() => {
      if (window.__webuildfyDiagnostics) return;
      const entries = window.__webuildfyDiagnostics = [];
      const add = (kind, message) => { entries.push({kind, message: String(message).slice(0,2000), time:Date.now()}); if(entries.length>100) entries.shift(); };
      for (const kind of ['error','warn']) { const old = console[kind]; console[kind] = function(...args) { try { add('console.'+kind, args.map(v => typeof v==='string'?v:JSON.stringify(v)).join(' ')); } catch {} return old.apply(this,args); }; }
      addEventListener('error', e => add('runtime', e.message || 'Resource failed to load'), true);
      addEventListener('unhandledrejection', e => add('unhandledrejection', e.reason?.message || String(e.reason)));
    })()
    """
    static let focusedAction = """
    (() => { const el=document.activeElement; const form=el?.form; const submit=form?.querySelector('[type="submit"],button:not([type])'); return {description:[el?.getAttribute('aria-label'),el?.innerText,el?.name,el?.id,form?.getAttribute('action'),submit?.innerText,el?.type!=='password' && /sql|terminal|command|statement/i.test((el?.name||'')+' '+(el?.id||'')+' '+(el?.getAttribute('aria-label')||'')) ? el?.value : ''].filter(Boolean).join(' ').slice(0,2000)}; })()
    """
    static let diagnostics = """
    ({ok:true,consoleErrors:window.__webuildfyDiagnostics || [],visibleErrors:Array.from(document.querySelectorAll('[role="alert"], nextjs-portal, vite-error-overlay')).map(e=>e.innerText||e.shadowRoot?.textContent||'').filter(Boolean).map(s=>s.slice(0,3000)).slice(0,10)})
    """
    static let layout = """
    (()=>({viewport:{width:innerWidth,height:innerHeight},horizontalOverflow:document.documentElement.scrollWidth>innerWidth+1,overflowElements:Array.from(document.querySelectorAll('body *')).filter(e=>{const r=e.getBoundingClientRect();return r.width>0 && (r.right>innerWidth+1 || r.left < -1) && getComputedStyle(e).position!=='fixed';}).slice(0,20).map(e=>({tag:e.tagName,text:(e.innerText||'').slice(0,80),width:Math.round(e.getBoundingClientRect().width)}))}))()
    """
}
