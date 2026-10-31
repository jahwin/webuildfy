import AppKit
import Foundation

struct PreviewComputerUseCredentials: Sendable {
    var apiKey: String
    var baseURL: String
    var model: String
}

@MainActor
final class PreviewComputerUseRunner {
    static let shared = PreviewComputerUseRunner()

    private var cancelled = false
    private var running = false
    private var activeToken: UUID?
    private var activeRequest: URLSessionDataTask?
    private var followTask: Task<Void, Never>?
    private var followAction: PreviewComputerUseOverlayState.CursorAction = .move
    private var lastSpoken = ""
    private var lastSpokenAt = Date.distantPast

    func stop(workspace: ProjectWorkspaceViewModel) -> String {
        guard running else { return "No computer use is running." }
        cancelled = true
        activeToken = nil
        activeRequest?.cancel()
        activeRequest = nil
        followTask?.cancel()
        followTask = nil
        running = false
        workspace.finishComputerUse(message: "Stopped computer use.", success: false)
        return "Stopped computer use."
    }

    func run(workspace: ProjectWorkspaceViewModel, instruction: String, credentials: PreviewComputerUseCredentials?) async -> String {
        guard let credentials else {
            return "Could not run the preview test. Add the preview automation base URL, API key, and model in Settings."
        }
        guard workspace.activeTab?.hasLoadedOnce == true else {
            return "The project preview is not ready to test yet."
        }

        let token = UUID()
        let tabId = workspace.activeTabId
        activeToken = token
        cancelled = false
        running = true
        lastSpoken = ""
        workspace.beginComputerUse()
        narrate(workspace, token, "I'm going through the preview now.")

        defer {
            followTask?.cancel()
            if activeToken == token {
                running = false
                activeRequest = nil
            }
        }

        let model = credentials.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gpt-4.1-mini"
            : credentials.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = await readSnapshot(workspace: workspace, tabId: tabId)
        var messages: [[String: Any]] = [
            ["role": "system", "content": Self.systemPrompt(instruction)],
            [
                "role": "user",
                "content": "Here is the current preview DOM snapshot. Test this request now:\n\(instruction)\n\n\(Self.jsonString(snapshot))",
            ],
        ]

        let started = Date()
        var steps: [String] = []
        var finishResult: [String: Any]?

        do {
            for _ in 0..<12 {
                if !still(token) { return "The preview test was cancelled." }
                if Date().timeIntervalSince(started) > 55 { break }

                let response = try await chat(credentials: credentials, model: model, messages: messages, token: token)
                if !still(token) { return "The preview test was cancelled." }
                guard let choice = Self.objectArray(response["choices"]).first,
                      let message = Self.dictionary(choice["message"])
                else {
                    let text = "The preview model returned no message."
                    workspace.finishComputerUse(message: text, success: false)
                    return text
                }

                messages.append(message)
                let toolCalls = Self.objectArray(message["tool_calls"])
                if toolCalls.isEmpty {
                    let text = Self.messageText(message["content"])
                    let failed = text.range(
                        of: #"fail|could not|didn't|did not|missing"#,
                        options: .regularExpression
                    ) != nil
                    finishResult = [
                        "success": !failed,
                        "summary": text.isEmpty ? "The preview test finished without a clear result." : text,
                    ]
                    break
                }

                for call in toolCalls {
                    if !still(token) { return "The preview test was cancelled." }
                    let callID = call["id"] as? String ?? UUID().uuidString
                    let function = call["function"] as? [String: Any] ?? [:]
                    let name = function["name"] as? String ?? ""
                    let args = Self.parseArguments(function["arguments"])
                    let output = await execute(
                        name: name,
                        args: args,
                        workspace: workspace,
                        tabId: tabId,
                        token: token
                    )
                    if !still(token) { return "The preview test was cancelled." }

                    if !name.isEmpty, name != "snapshot", name != "finish" {
                        let label = Self.stepLabel(name: name, args: args)
                        steps.append(label)
                        if name != "click", name != "type", name != "screenshot" {
                            narrate(workspace, token, Self.spokenStep(name: name, args: args, label: label))
                            workspace.showComputerUseStatus(label)
                        }
                    }

                    if output["finished"] as? Bool == true || (output["finished"] as? NSNumber)?.boolValue == true {
                        finishResult = output
                    }

                    messages.append([
                        "role": "tool",
                        "tool_call_id": callID,
                        "content": Self.toolContent(output),
                    ])

                    if name == "screenshot", Self.isOk(output), let dataUrl = output["dataUrl"] as? String {
                        Self.keepLatestScreenshot(&messages)
                        messages.append([
                            "role": "user",
                            "content": [
                                [
                                    "type": "text",
                                    "text": "This is the current preview screenshot. Use it only to decide your next preview action. Do not call any other agent.",
                                ],
                                [
                                    "type": "image_url",
                                    "image_url": ["url": dataUrl],
                                ],
                            ],
                        ])
                    }
                }

                if finishResult != nil { break }
            }
        } catch {
            if !still(token) || Self.isCancellation(error) {
                return "The preview test was cancelled."
            }
            let text = error.localizedDescription
            workspace.finishComputerUse(message: text, success: false)
            return text
        }

        if !still(token) { return "The preview test was cancelled." }

        let summary: String
        let success: Bool
        if let finishResult {
            summary = Self.clip(Self.text(finishResult["summary"]).isEmpty ? "The preview test finished." : Self.text(finishResult["summary"]))
            success = Self.bool(finishResult["success"], default: true)
        } else if steps.isEmpty {
            summary = "I could not complete the preview test in time."
            success = false
        } else {
            summary = "I ran out of steps after: \(steps.joined(separator: ", ")). I could not confirm the result."
            success = false
        }
        workspace.finishComputerUse(message: summary, success: success)
        return summary
    }

    private func still(_ token: UUID) -> Bool {
        !cancelled && activeToken == token
    }

    private func execute(
        name: String,
        args: [String: Any],
        workspace: ProjectWorkspaceViewModel,
        tabId: String,
        token: UUID
    ) async -> [String: Any] {
        if !still(token) { return ["ok": false, "error": "The preview test was cancelled."] }
        switch name {
        case "snapshot":
            stopFollow()
            return await readSnapshot(workspace: workspace, tabId: tabId)
        case "click":
            let ref = Self.text(args["ref"])
            guard !ref.isEmpty else { return ["ok": false, "error": "Missing element ref."] }
            return await click(ref: ref, workspace: workspace, tabId: tabId, token: token)
        case "type":
            let ref = Self.text(args["ref"])
            let text = args["text"] as? String ?? ""
            guard !ref.isEmpty else { return ["ok": false, "error": "Missing element ref."] }
            return await type(ref: ref, text: text, workspace: workspace, tabId: tabId, token: token)
        case "key":
            let key = Self.text(args["key"])
            guard !key.isEmpty else { return ["ok": false, "error": "Missing key."] }
            let result = await runScript(Self.keyScript(key), workspace: workspace, tabId: tabId)
            _ = await waitForQuiet(workspace, tabId: tabId, token: token)
            return result
        case "scroll":
            let direction = Self.text(args["direction"]).isEmpty ? "down" : Self.text(args["direction"])
            let amount = Self.number(args["amount"]) ?? 420
            let result = await runScript(Self.scrollScript(direction: direction, amount: amount), workspace: workspace, tabId: tabId)
            _ = await waitForQuiet(workspace, tabId: tabId, token: token, extraMs: 200)
            return result
        case "wait":
            let text = Self.text(args["text"])
            if !text.isEmpty {
                let limit = min(Self.number(args["ms"]) ?? 4000, 8000)
                return await runScript(Self.waitForTextScript(text, timeoutMs: limit), workspace: workspace, tabId: tabId)
            }
            let ms = min(max(Self.number(args["ms"]) ?? 400, 100), 5000)
            guard await pause(ms, token: token) else {
                return ["ok": false, "error": "The preview test was cancelled."]
            }
            return ["ok": true]
        case "screenshot":
            return await screenshot(workspace: workspace, tabId: tabId, token: token)
        case "finish":
            let summary = Self.text(args["summary"])
            return [
                "finished": true,
                "success": Self.bool(args["success"], default: true),
                "summary": summary.isEmpty ? "The preview test finished." : summary,
            ]
        default:
            return ["ok": false, "error": "Unknown action: \(name)"]
        }
    }

    private func click(
        ref: String,
        workspace: ProjectWorkspaceViewModel,
        tabId: String,
        token: UUID
    ) async -> [String: Any] {
        let located = await runScript(Self.findScript(ref: ref, action: Self.locateAction), workspace: workspace, tabId: tabId)
        guard Self.isOk(located) else { return located }
        let label = Self.text(located["text"]).isEmpty ? "Clicking element \(ref)" : "Clicking \(Self.text(located["text"]))"
        let spoken = Self.text(located["text"]).isEmpty ? "I'm clicking this." : "I'm clicking \(Self.text(located["text"]))."
        startFollow(tabId: tabId, ref: ref, hint: Self.text(located["text"]), action: .move, token: token, workspace: workspace)
        showCursor(.move, message: label, result: located, workspace: workspace, token: token)
        guard await pause(280, token: token) else { return ["ok": false, "error": "The preview test was cancelled."] }
        followAction = .click
        showCursor(.click, message: label, result: located, workspace: workspace, token: token)
        narrate(workspace, token, spoken)
        guard await pause(90, token: token) else { return ["ok": false, "error": "The preview test was cancelled."] }

        let result = await runScript(Self.findScript(ref: ref, action: Self.clickAction), workspace: workspace, tabId: tabId)
        _ = await pause(180, token: token)
        hideCursor(workspace, token: token)
        guard await waitForQuiet(workspace, tabId: tabId, token: token) else {
            return ["ok": false, "error": "The preview test was cancelled."]
        }
        return result
    }

    private func type(
        ref: String,
        text: String,
        workspace: ProjectWorkspaceViewModel,
        tabId: String,
        token: UUID
    ) async -> [String: Any] {
        let located = await runScript(Self.findScript(ref: ref, action: Self.locateAction), workspace: workspace, tabId: tabId)
        guard Self.isOk(located) else { return located }
        let name = Self.text(located["text"])
        let label = "Typing into \(name.isEmpty ? "element \(ref)" : name)"
        startFollow(tabId: tabId, ref: ref, hint: name, action: .move, token: token, workspace: workspace)
        showCursor(.move, message: label, result: located, workspace: workspace, token: token)
        guard await pause(220, token: token) else { return ["ok": false, "error": "The preview test was cancelled."] }
        followAction = .type
        showCursor(.type, message: label, result: located, workspace: workspace, token: token)
        narrate(workspace, token, name.isEmpty ? "I'm typing this in." : "I'm typing in \(name).")
        let result = await runScript(Self.typeScript(ref: ref, text: text), workspace: workspace, tabId: tabId)
        hideCursor(workspace, token: token)
        guard await waitForQuiet(workspace, tabId: tabId, token: token, extraMs: 160) else {
            return ["ok": false, "error": "The preview test was cancelled."]
        }
        return result
    }

    private func screenshot(
        workspace: ProjectWorkspaceViewModel,
        tabId: String,
        token: UUID
    ) async -> [String: Any] {
        guard await waitForQuiet(workspace, tabId: tabId, token: token, extraMs: 120) else {
            return ["ok": false, "error": "The preview test was cancelled."]
        }
        workspace.showComputerUseStatus("Looking at the preview")
        narrate(workspace, token, "I'm looking at the page now.")
        do {
            let image = try await workspace.webHost.captureFullPage(tabId: tabId)
            guard let dataUrl = Self.screenshotDataURL(from: image) else {
                return ["ok": false, "error": "Could not capture the current preview page."]
            }
            let meta = await runScript(
                "({ url: location.href, title: document.title || '', viewport: { width: innerWidth, height: innerHeight } })",
                workspace: workspace,
                tabId: tabId
            )
            var result: [String: Any] = ["ok": true, "dataUrl": dataUrl]
            if let url = meta["url"] { result["url"] = url }
            if let title = meta["title"] { result["title"] = title }
            if let viewport = meta["viewport"] { result["viewport"] = viewport }
            return result
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func readSnapshot(workspace: ProjectWorkspaceViewModel, tabId: String) async -> [String: Any] {
        let value = try? await workspace.webHost.evaluateJavaScript(tabId: tabId, source: Self.snapshotScript)
        guard let object = Self.dictionary(value) else {
            return ["error": "Could not read the preview page."]
        }
        return Self.compact(object)
    }

    private func runScript(_ source: String, workspace: ProjectWorkspaceViewModel, tabId: String) async -> [String: Any] {
        do {
            let value = try await workspace.webHost.evaluateJavaScript(tabId: tabId, source: source)
            if let object = Self.dictionary(value) { return object }
            return ["ok": value != nil]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func showCursor(
        _ action: PreviewComputerUseOverlayState.CursorAction,
        message: String,
        result: [String: Any],
        workspace: ProjectWorkspaceViewModel,
        token: UUID
    ) {
        guard still(token) else { return }
        workspace.showComputerUseCursor(
            action: action,
            message: message,
            box: Self.readBox(result),
            viewport: Self.readViewport(result)
        )
    }

    private func hideCursor(_ workspace: ProjectWorkspaceViewModel, token: UUID) {
        stopFollow()
        guard still(token) else { return }
        workspace.hideComputerUseCursor()
    }

    private func startFollow(
        tabId: String,
        ref: String,
        hint: String,
        action: PreviewComputerUseOverlayState.CursorAction,
        token: UUID,
        workspace: ProjectWorkspaceViewModel
    ) {
        stopFollow()
        followAction = action
        followTask = Task { @MainActor in
            var last = ""
            while !Task.isCancelled && self.still(token) {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard self.still(token), !Task.isCancelled else { return }
                guard let value = try? await workspace.webHost.evaluateJavaScript(
                    tabId: tabId,
                    source: Self.trackScript(ref: ref, hint: hint)
                ), let object = Self.dictionary(value), let box = Self.readBox(object) else { continue }
                let key = "\(box.x),\(box.y),\(box.width),\(box.height)"
                if key == last { continue }
                last = key
                workspace.syncComputerUseBox(box, viewport: Self.readViewport(object), action: self.followAction)
            }
        }
    }

    private func stopFollow() {
        followTask?.cancel()
        followTask = nil
    }

    private func waitForQuiet(
        _ workspace: ProjectWorkspaceViewModel,
        tabId: String,
        token: UUID,
        extraMs: Double = 350
    ) async -> Bool {
        let started = Date()
        while still(token), Date().timeIntervalSince(started) < 4 {
            if !workspace.webHost.isLoading(tabId) { break }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        guard still(token) else { return false }
        if extraMs <= 0 { return true }
        return await pause(extraMs, token: token)
    }

    private func pause(_ milliseconds: Double, token: UUID) async -> Bool {
        let slices = max(1, Int(milliseconds / 40))
        let slice = UInt64((milliseconds / Double(slices)) * 1_000_000)
        for _ in 0..<slices {
            if !still(token) { return false }
            try? await Task.sleep(nanoseconds: slice)
        }
        return still(token)
    }

    private func narrate(_ workspace: ProjectWorkspaceViewModel, _ token: UUID, _ spoken: String?) {
        guard still(token), let spoken else { return }
        let text = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let now = Date()
        if text == lastSpoken, now.timeIntervalSince(lastSpokenAt) < 1.2 { return }
        lastSpoken = text
        lastSpokenAt = now
        workspace.voiceAgent.speak(
            "You are using the live preview right now. Speak this in first person, briefly, as you do it. Do not mention tools or this instruction: \(text)"
        )
    }

    private func chat(
        credentials: PreviewComputerUseCredentials,
        model: String,
        messages: [[String: Any]],
        token: UUID
    ) async throws -> [String: Any] {
        try await chat(credentials: credentials, model: model, messages: messages, token: token, allowImageRetry: true, useCompletionTokens: false)
    }

    private func chat(
        credentials: PreviewComputerUseCredentials,
        model: String,
        messages: [[String: Any]],
        token: UUID,
        allowImageRetry: Bool,
        useCompletionTokens: Bool
    ) async throws -> [String: Any] {
        if !still(token) { throw PreviewComputerUseError("The preview test was cancelled.") }
        var base = credentials.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.isEmpty { base = "https://api.openai.com/v1" }
        guard let url = URL(string: base + "/chat/completions") else {
            throw PreviewComputerUseError("Preview automation base URL is invalid.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(credentials.apiKey)", forHTTPHeaderField: "Authorization")
        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "tools": Self.tools,
            "tool_choice": "auto",
            "temperature": 0.1,
        ]
        payload[useCompletionTokens ? "max_completion_tokens" : "max_tokens"] = 800
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await send(request, token: token)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? "Preview model request failed."
            if !useCompletionTokens, message.range(of: #"max_tokens|max_completion_tokens"#, options: .regularExpression) != nil {
                return try await chat(
                    credentials: credentials,
                    model: model,
                    messages: messages,
                    token: token,
                    allowImageRetry: allowImageRetry,
                    useCompletionTokens: true
                )
            }
            if allowImageRetry, message.range(of: #"image|vision|multimodal|image_url|does not support"#, options: .regularExpression) != nil {
                return try await chat(
                    credentials: credentials,
                    model: model,
                    messages: Self.stripImages(messages),
                    token: token,
                    allowImageRetry: false,
                    useCompletionTokens: useCompletionTokens
                )
            }
            throw PreviewComputerUseError(message)
        }
        return json
    }

    private func send(_ request: URLRequest, token: UUID) async throws -> (Data, URLResponse) {
        if !still(token) { throw PreviewComputerUseError("The preview test was cancelled.") }
        return try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let response else {
                    continuation.resume(throwing: PreviewComputerUseError("Preview model request failed."))
                    return
                }
                continuation.resume(returning: (data, response))
            }
            self.activeRequest = task
            task.resume()
        }
    }

    private static func stepLabel(name: String, args: [String: Any]) -> String {
        switch name {
        case "click":
            return "Clicked \(text(args["ref"]).isEmpty ? "an element" : text(args["ref"]))"
        case "type":
            return "Typed into \(text(args["ref"]).isEmpty ? "a field" : text(args["ref"]))"
        case "key":
            return "Pressed \(text(args["key"]).isEmpty ? "a key" : text(args["key"]))"
        case "scroll":
            return "Scrolled \(text(args["direction"]).isEmpty ? "down" : text(args["direction"]))"
        case "wait":
            return "Waited for the page"
        case "screenshot":
            return "Looked at the preview"
        default:
            return name
        }
    }

    private static func spokenStep(name: String, args: [String: Any], label: String) -> String? {
        switch name {
        case "key":
            return "I'm pressing \(text(args["key"]).isEmpty ? "a key" : text(args["key"]))."
        case "scroll":
            return "I'm scrolling \(text(args["direction"]).isEmpty ? "down" : text(args["direction"]))."
        case "wait":
            return nil
        default:
            guard let first = label.first else { return nil }
            return "I'm \(first.lowercased())\(label.dropFirst())."
        }
    }

    private static func compact(_ snapshot: [String: Any]) -> [String: Any] {
        let elements = objectArray(snapshot["elements"]).map { element -> [String: Any] in
            var item: [String: Any] = [
                "ref": text(element["ref"]),
                "tag": text(element["tag"]),
            ]
            let role = text(element["role"])
            let type = text(element["type"])
            let label = text(element["text"])
            let value = text(element["value"])
            let href = text(element["href"])
            if !role.isEmpty { item["role"] = role }
            if !type.isEmpty { item["type"] = type }
            if !label.isEmpty { item["text"] = label }
            if !value.isEmpty { item["value"] = value }
            if !href.isEmpty { item["href"] = href }
            if bool(element["disabled"], default: false) { item["disabled"] = true }
            return item
        }
        var compact: [String: Any] = [
            "url": snapshot["url"] as Any,
            "title": snapshot["title"] as Any,
            "text": snapshot["text"] as Any,
            "elements": elements,
        ]
        if let scroll = snapshot["scroll"] { compact["scroll"] = scroll }
        return compact
    }

    private static func systemPrompt(_ instruction: String) -> String {
        """
        You are a preview tester for a local web app. You drive the current preview tab yourself.
        The user asked: \(instruction)

        Rules:
        - Start from the snapshot you are given. Call snapshot again after navigation or when refs may be stale.
        - Click and type using ref numbers from the latest snapshot only.
        - When you need to see the visual result — layout, errors, empty states, whether a page changed — call screenshot. That image is sent only to you.
        - Never ask another agent, the coding agent, or a screenshot handoff to look at the page.
        - Prefer obvious labelled controls. Do not invent credentials unless the user supplied them.
        - If a flow needs a value the user did not give, finish and say what is missing.
        - Do not try to leave the preview or open developer tools.
        - When you can confirm the request passed or failed, call finish.
        - Keep the finish summary short, spoken English, and factual.
        """
    }

    private static func parseArguments(_ raw: Any?) -> [String: Any] {
        if let object = raw as? [String: Any] { return object }
        guard let text = raw as? String, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }

    private static func messageText(_ content: Any?) -> String {
        if let text = content as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ""
    }

    private static func text(_ value: Any?) -> String {
        if let value = value as? String { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let value = value as? NSNumber { return value.stringValue }
        return ""
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private static func bool(_ value: Any?, default defaultValue: Bool) -> Bool {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return defaultValue
    }

    private static func isOk(_ object: [String: Any]) -> Bool {
        bool(object["ok"], default: false)
    }

    private static func objectArray(_ value: Any?) -> [[String: Any]] {
        if let list = value as? [[String: Any]] { return list }
        if let list = value as? [Any] { return list.compactMap { dictionary($0) } }
        if let list = value as? NSArray { return list.compactMap { dictionary($0) } }
        return []
    }

    private static func dictionary(_ value: Any?) -> [String: Any]? {
        guard let value else { return nil }
        let normalized = jsonValue(value)
        return normalized as? [String: Any]
    }

    private static func jsonValue(_ value: Any) -> Any {
        if let object = value as? [String: Any] {
            return object.mapValues { jsonValue($0) }
        }
        if let object = value as? NSDictionary {
            var next: [String: Any] = [:]
            for (key, item) in object {
                guard let key = key as? String else { continue }
                next[key] = jsonValue(item)
            }
            return next
        }
        if let list = value as? [Any] {
            return list.map { jsonValue($0) }
        }
        if let list = value as? NSArray {
            return list.map { jsonValue($0) }
        }
        return value
    }

    private static func readBox(_ object: [String: Any]) -> PreviewComputerUseBox? {
        guard let box = dictionary(object["box"]) else { return nil }
        guard let x = number(box["x"]), let y = number(box["y"]), let width = number(box["w"]), let height = number(box["h"]) else {
            return nil
        }
        return PreviewComputerUseBox(x: x, y: y, width: width, height: height)
    }

    private static func readViewport(_ object: [String: Any]) -> CGSize? {
        guard let viewport = dictionary(object["viewport"]),
              let width = number(viewport["width"]),
              let height = number(viewport["height"]),
              width > 1, height > 1
        else { return nil }
        return CGSize(width: width, height: height)
    }

    private static func jsonString(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return "{\"ok\":false}" }
        return text
    }

    private static func toolContent(_ object: [String: Any]) -> String {
        var copy = object
        copy.removeValue(forKey: "dataUrl")
        return String(jsonString(copy).prefix(8_000))
    }

    private static func clip(_ text: String) -> String {
        String(text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines).prefix(1_500))
    }

    private static func isCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return true }
        return error.localizedDescription.localizedCaseInsensitiveContains("cancelled")
    }

    private static func keepLatestScreenshot(_ messages: inout [[String: Any]]) {
        var kept = 0
        for index in stride(from: messages.count - 1, through: 0, by: -1) {
            guard let content = messages[index]["content"] as? [[String: Any]],
                  content.contains(where: { ($0["type"] as? String) == "image_url" })
            else { continue }
            kept += 1
            if kept <= 1 { continue }
            messages[index]["content"] = "Earlier preview screenshot removed to keep the context small."
        }
    }

    private static func stripImages(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { message in
            guard let content = message["content"] as? [[String: Any]] else { return message }
            var copy = message
            let text = content.compactMap { part -> String? in
                guard (part["type"] as? String) == "text" else { return nil }
                return part["text"] as? String
            }.joined(separator: "\n")
            copy["content"] = text.isEmpty
                ? "A preview screenshot was captured, but this model cannot read images."
                : text
            return copy
        }
    }

    private static func screenshotDataURL(from image: NSImage) -> String? {
        let maxWidth: CGFloat = 1280
        let scale = min(1, maxWidth / max(image.size.width, 1))
        let target = NSSize(
            width: max(1, floor(image.size.width * scale)),
            height: max(1, floor(image.size.height * scale))
        )
        let resized = NSImage(size: target)
        resized.lockFocus()
        image.draw(
            in: NSRect(origin: .zero, size: target),
            from: NSRect(origin: .zero, size: image.size),
            operation: .copy,
            fraction: 1
        )
        resized.unlockFocus()
        guard let jpeg = WorkspacePreviewCapture.jpegData(from: resized, quality: 0.72) else { return nil }
        return "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
    }

    private static func jsonLiteral(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value])
        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(text.dropFirst().dropLast())
    }

    private static let locateAction = """
    function (el) {
      el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
      return { ok: true };
    }
    """

    static let clickAction = """
    function (el) {
      el.focus();
      el.click();
      return { ok: true };
    }
    """

    static func findScript(ref: String, action: String) -> String {
        """
        (\(findAndAct))(\(jsonLiteral(ref)), \(action))
        """
    }

    private static let findAndAct = """
    function findAndAct(targetRef, action) {
      const el = document.querySelector('[data-webuildfy-ref="' + targetRef + '"]');
      if (!el) return { ok: false, error: 'Element ' + targetRef + ' is gone. Take a new snapshot.' };
      el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
      const rect = el.getBoundingClientRect();
      const box = { x: Math.round(rect.x), y: Math.round(rect.y), w: Math.round(rect.width), h: Math.round(rect.height) };
      const result = action(el);
      return {
        ok: result?.ok !== false,
        error: result?.error,
        metadata: result?.metadata,
        text: (el.getAttribute('aria-label') || el.innerText || el.value || '').toString().trim().slice(0, 80),
        box,
        url: location.href,
        viewport: { width: innerWidth, height: innerHeight }
      };
    }
    """

    static func typeScript(ref: String, text: String, runKey: String? = nil) -> String {
        """
        (\(typeLikeAPerson))(\(jsonLiteral(ref)), \(jsonLiteral(text)), \(runKey.map(jsonLiteral) ?? "null"))
        """
    }

    private static let typeLikeAPerson = """
    async function typeLikeAPerson(targetRef, nextText, runKey) {
      const cancelled = () => runKey && window.__webuildfyCancelledRuns?.includes(runKey);
      if (cancelled()) return {ok:false,error:'The coding task stopped.'};
      const el = document.querySelector('[data-webuildfy-ref="' + targetRef + '"]');
      if (!el) return { ok: false, error: 'Element ' + targetRef + ' is gone. Take a new snapshot.' };
      const canType = 'value' in el || el.isContentEditable;
      if (!canType) return { ok: false, error: 'That element cannot be typed into.' };
      el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
      el.focus();
      try { el.click(); } catch (error) {}
      const setValue = (value, inputType, data) => {
        if ('value' in el) {
          const proto = el.constructor?.prototype || Object.getPrototypeOf(el);
          const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
          if (descriptor && typeof descriptor.set === 'function') descriptor.set.call(el, value);
          else el.value = value;
        } else {
          el.textContent = value;
        }
        el.dispatchEvent(new InputEvent('input', { bubbles: true, cancelable: true, data: data || null, inputType: inputType || 'insertText' }));
      };
      setValue('', 'deleteContentBackward', null);
      const chars = Array.from(String(nextText || ''));
      const delay = chars.length > 64 ? 16 : 28;
      let current = '';
      for (const char of chars) {
        if (cancelled()) return {ok:false,error:'The coding task stopped.'};
        current += char;
        el.dispatchEvent(new KeyboardEvent('keydown', { key: char, bubbles: true, cancelable: true }));
        setValue(current, 'insertText', char);
        el.dispatchEvent(new KeyboardEvent('keyup', { key: char, bubbles: true, cancelable: true }));
        await new Promise((resolve) => setTimeout(resolve, delay + Math.floor(Math.random() * 36)));
      }
      el.dispatchEvent(new Event('change', { bubbles: true }));
      const rect = el.getBoundingClientRect();
      return {
        ok: true,
        text: (el.getAttribute('aria-label') || el.innerText || el.value || '').toString().trim().slice(0, 80),
        box: { x: Math.round(rect.x), y: Math.round(rect.y), w: Math.round(rect.width), h: Math.round(rect.height) },
        url: location.href,
        viewport: { width: innerWidth, height: innerHeight }
      };
    }
    """

    static func keyScript(_ key: String) -> String {
        """
        (() => {
          const target = document.activeElement || document.body;
          const key = \(jsonLiteral(key));
          const eventInit = { key, bubbles: true, cancelable: true };
          target.dispatchEvent(new KeyboardEvent('keydown', eventInit));
          target.dispatchEvent(new KeyboardEvent('keypress', eventInit));
          target.dispatchEvent(new KeyboardEvent('keyup', eventInit));
          if (key === 'Enter' && typeof target.form?.requestSubmit === 'function') target.form.requestSubmit();
          return { ok: true, url: location.href, viewport: { width: innerWidth, height: innerHeight } };
        })()
        """
    }

    static func scrollScript(direction: String, amount: Double) -> String {
        """
        (() => {
          const delta = \(amount);
          const top = \(jsonLiteral(direction)) === 'up' ? -delta : delta;
          window.scrollBy({ top, left: 0, behavior: 'instant' });
          return { ok: true, scrollY: Math.round(scrollY), url: location.href, viewport: { width: innerWidth, height: innerHeight } };
        })()
        """
    }

    private static func waitForTextScript(_ text: String, timeoutMs: Double) -> String {
        """
        (\(waitForText))(\(jsonLiteral(text)), \(timeoutMs))
        """
    }

    private static let waitForText = """
    async function waitForText(targetText, limitMs) {
      const needle = String(targetText || '').trim().toLowerCase();
      if (!needle) return { ok: true };
      const started = Date.now();
      while (Date.now() - started < limitMs) {
        const haystack = (document.body?.innerText || '').toLowerCase();
        if (haystack.includes(needle)) return { ok: true, found: true, url: location.href };
        await new Promise((resolve) => setTimeout(resolve, 200));
      }
      return { ok: false, found: false, error: 'Did not find "' + targetText + '" on the page.' };
    }
    """

    private static func trackScript(ref: String, hint: String) -> String {
        """
        (() => {
          const targetRef = \(jsonLiteral(ref));
          const hintText = \(jsonLiteral(hint)).replace(/\\s+/g, ' ').trim().toLowerCase();
          const usable = (node) => {
            if (!node || !node.isConnected) return false;
            const rect = node.getBoundingClientRect();
            if (rect.width < 2 || rect.height < 2) return false;
            const style = getComputedStyle(node);
            return style.visibility !== 'hidden' && style.display !== 'none' && Number(style.opacity) !== 0;
          };
          const labelOf = (node) =>
            (node.getAttribute('aria-label') || node.innerText || node.getAttribute('placeholder') || node.getAttribute('name') || '')
              .toString().replace(/\\s+/g, ' ').trim().toLowerCase();
          let el = document.querySelector('[data-webuildfy-ref="' + targetRef + '"]');
          if (!usable(el) && hintText) {
            const nodes = document.querySelectorAll('button, a[href], input, textarea, select, [role="button"], [role="link"], [role="textbox"]');
            for (const node of nodes) {
              if (!usable(node)) continue;
              if (labelOf(node) === hintText) { el = node; break; }
            }
          }
          if (!usable(el)) return null;
          const rect = el.getBoundingClientRect();
          return {
            box: { x: Math.round(rect.x), y: Math.round(rect.y), w: Math.round(rect.width), h: Math.round(rect.height) },
            viewport: { width: innerWidth, height: innerHeight }
          };
        })()
        """
    }

    static let snapshotScript = """
    (() => {
      const interactive = [
        'a[href]', 'button', 'input', 'select', 'textarea', 'summary',
        '[role="button"]', '[role="link"]', '[role="textbox"]', '[role="checkbox"]',
        '[role="radio"]', '[role="tab"]', '[role="menuitem"]', '[role="switch"]',
        '[role="option"]', '[contenteditable="true"]', '[tabindex]:not([tabindex="-1"])'
      ].join(',');
      const visible = (el) => {
        const rect = el.getBoundingClientRect();
        if (rect.width < 2 || rect.height < 2) return false;
        if (rect.bottom < 0 || rect.right < 0 || rect.top > innerHeight || rect.left > innerWidth) return false;
        const style = getComputedStyle(el);
        return style.visibility !== 'hidden' && style.display !== 'none' && Number(style.opacity) !== 0;
      };
      const labelFor = (el) => {
        const labelledBy = el.getAttribute('aria-labelledby');
        const labelledText = labelledBy
          ? labelledBy.split(/\\s+/).map((id) => document.getElementById(id)?.innerText || '').join(' ').trim()
          : '';
        return (
          el.getAttribute('aria-label') || labelledText || el.getAttribute('placeholder') ||
          el.getAttribute('title') || el.getAttribute('name') || el.getAttribute('alt') ||
          (typeof el.innerText === 'string' ? el.innerText : '') ||
          (el.type !== 'password' && typeof el.value === 'string' ? el.value : '') || ''
        ).replace(/\\s+/g, ' ').trim().slice(0, 80);
      };
      document.querySelectorAll('[data-webuildfy-ref]').forEach((el) => el.removeAttribute('data-webuildfy-ref'));
      const elements = [];
      const seen = new Set();
      for (const el of document.querySelectorAll(interactive)) {
        if (!visible(el) || seen.has(el)) continue;
        seen.add(el);
        const ref = String(elements.length + 1);
        el.setAttribute('data-webuildfy-ref', ref);
        const rect = el.getBoundingClientRect();
        elements.push({
          ref,
          tag: el.tagName.toLowerCase(),
          role: el.getAttribute('role') || '',
          type: el.getAttribute('type') || '',
          name: el.getAttribute('name') || '',
          text: labelFor(el),
          value: el.type === 'password' || /password|secret|token|api.?key/i.test((el.name||'')+' '+(el.id||'')+' '+(el.getAttribute('aria-label')||'')) ? '[hidden]' : typeof el.value === 'string' ? el.value.slice(0, 80) : '',
          href: typeof el.href === 'string' ? el.href : '',
          disabled: Boolean(el.disabled) || el.getAttribute('aria-disabled') === 'true',
          box: { x: Math.round(rect.x), y: Math.round(rect.y), w: Math.round(rect.width), h: Math.round(rect.height) }
        });
        if (elements.length >= 80) break;
      }
      return {
        url: location.href,
        title: document.title || '',
        text: (document.body?.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 2500),
        scroll: {
          x: Math.round(scrollX),
          y: Math.round(scrollY),
          maxY: Math.max(0, document.documentElement.scrollHeight - innerHeight)
        },
        viewport: { width: innerWidth, height: innerHeight },
        elements
      };
    })()
    """

    private static let tools: [[String: Any]] = [
        function("snapshot", "Read the current page: URL, visible text, and numbered interactive elements.", [:], []),
        function("click", "Click an element from the latest snapshot by its ref number.", ["ref": "Element ref from the latest snapshot, such as \"3\"."], ["ref"]),
        function("type", "Type into an input, textarea, or contenteditable element from the latest snapshot.", ["ref": "Element ref from the latest snapshot.", "text": "Exact text to type into the field."], ["ref", "text"]),
        function("key", "Press a keyboard key on the focused element, such as Enter or Tab.", ["key": "Key name, such as Enter, Tab, Escape, or ArrowDown."], ["key"]),
        function("scroll", "Scroll the page to reveal more content.", ["direction": "up or down.", "amount": "Pixels to scroll. Defaults to 420."], []),
        function("wait", "Wait for the page to settle, or until visible text appears.", ["ms": "Milliseconds to wait. Defaults to 400.", "text": "Optional visible text to wait for."], []),
        function("screenshot", "Capture the current preview tab and look at the image yourself. Use this to see the visual result after a click, submit, or navigation.", [:], []),
        function("finish", "End the test with a spoken summary of what happened.", ["success": "True if the requested check passed.", "summary": "Short spoken English: what you did, what you saw, and whether it worked."], ["success", "summary"]),
    ]

    private static func function(_ name: String, _ description: String, _ fields: [String: String], _ required: [String]) -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, help) in fields {
            let type = key == "success" ? "boolean" : (key == "amount" || key == "ms" ? "number" : "string")
            properties[key] = ["type": type, "description": help]
        }
        var parameters: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { parameters["required"] = required }
        return ["type": "function", "function": ["name": name, "description": description, "parameters": parameters]]
    }
}

private struct PreviewComputerUseError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension ProjectWorkspaceViewModel {
    func beginComputerUse() {
        computerUseHideTask?.cancel()
        computerUseHideTask = nil
        previewComputerUse = PreviewComputerUseOverlayState()
    }

    func showComputerUseStatus(_ message: String) {
        guard var state = previewComputerUse, state.phase == .running else { return }
        state.message = message
        state.box = nil
        state.cursorAction = .idle
        state.boxSync = false
        previewComputerUse = state
    }

    func showComputerUseCursor(
        action: PreviewComputerUseOverlayState.CursorAction,
        message: String,
        box: PreviewComputerUseBox?,
        viewport: CGSize?
    ) {
        computerUseHideTask?.cancel()
        var state = previewComputerUse ?? PreviewComputerUseOverlayState()
        state.phase = .running
        state.message = message
        state.box = box
        if let viewport { state.viewport = viewport }
        state.cursorAction = action
        state.boxSync = false
        state.cursorTick += 1
        state.success = nil
        previewComputerUse = state
        switch action {
        case .click:
            UiSounds.play(.computerUseClick)
        case .type:
            UiSounds.play(.computerUseTyping)
        case .move, .idle:
            break
        }
    }

    func syncComputerUseBox(
        _ box: PreviewComputerUseBox,
        viewport: CGSize?,
        action: PreviewComputerUseOverlayState.CursorAction
    ) {
        guard var state = previewComputerUse, state.phase == .running else { return }
        state.box = box
        if let viewport { state.viewport = viewport }
        state.cursorAction = action
        state.boxSync = true
        previewComputerUse = state
    }

    func hideComputerUseCursor() {
        guard var state = previewComputerUse, state.phase == .running else { return }
        state.box = nil
        state.cursorAction = .idle
        state.message = "Computer use"
        state.boxSync = false
        previewComputerUse = state
    }

    func finishComputerUse(message: String, success: Bool) {
        computerUseHideTask?.cancel()
        var state = previewComputerUse ?? PreviewComputerUseOverlayState()
        state.phase = .done
        state.message = message
        state.success = success
        state.cursorAction = .idle
        state.box = nil
        state.boxSync = false
        previewComputerUse = state
        computerUseHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            if self.previewComputerUse?.phase == .done {
                self.previewComputerUse = nil
            }
        }
    }

    func clearComputerUse() {
        computerUseHideTask?.cancel()
        computerUseHideTask = nil
        previewComputerUse = nil
    }
}
