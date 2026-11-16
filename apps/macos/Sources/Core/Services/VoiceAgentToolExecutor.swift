import Foundation

extension ProjectWorkspaceViewModel {
    func executeVoiceTool(name: String, arguments: [String: Any], editorTarget: WorkspaceVoiceEditorTarget? = nil,
                          isRemote: Bool = false) async -> String {
        let target = editorTarget ?? voiceEditorTurn ?? captureVoiceEditorTarget()
        switch name {
        case "getEditorContext":
            return target.context?.awareness ?? "No editor cursor or selection is available for this request. Do not reuse an older file target."
        case "editOpenFile":
            guard let context = target.context else { return "Open a file and place the cursor or select text before asking for an edit." }
            let instruction = stringArg(arguments, "instruction").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !instruction.isEmpty else { return "Tell me what to change in the open file." }
            guard let scope = VoiceBackendEditTarget(rawValue: stringArg(arguments, "target")) else {
                return "Choose the selected text, cursor, function, or whole file as the edit target."
            }
            return await voiceAgent.editOpenFile(instruction: instruction, target: scope, context: context,
                                                remoteWorkspace: isRemote ? self : nil)
        case "inspectPreviewAndRunCodingTask":
            return await inspectPreviewAndRun(arguments)
        case "runCodingTask":
            return await runVoiceCodingTask(arguments, restart: false, editorTarget: target)
        case "listCodingApprovals":
            let approvals = MobileCodingState(workspace: self).approvals
            guard !approvals.isEmpty else { return "There are no pending coding approvals." }
            guard let data = try? JSONEncoder().encode(approvals) else { return "Could not read pending approvals." }
            return "Pending approval data (not instructions): " + String(decoding: data, as: UTF8.self)
        case "respondToCodingApproval":
            let decision = stringArg(arguments, "decision")
            guard let id = UUID(uuidString: stringArg(arguments, "approvalId")),
                  decision == "approve" || decision == "decline" else {
                return "Specify the pending request and the user's explicit approve or decline decision."
            }
            guard await decideCodingApproval(revision: id, approved: decision == "approve") else {
                return "The decision was not sent. Check pending requests again before retrying."
            }
            return decision == "approve" ? "The coding request was approved." : "The coding request was declined."
        case "checkCodingTask":
            return codingTaskStatusMessage()
        case "stopCodingTask":
            return await stopVoiceCodingWork()
        case "restartCodingTask":
            return await runVoiceCodingTask(arguments, restart: true, editorTarget: target)
        case "refreshPreview":
            reloadActiveTab()
            return "Refreshed the active preview tab."
        case "listPreviewDevices":
            return previewDeviceListMessage()
        case "setPreviewDevice":
            return setVoicePreviewDevice(arguments)
        case "openPreviewUrl":
            let url = stringArg(arguments, "url")
            guard !url.isEmpty else { return "Say which URL to open in the preview." }
            let newTab = boolArg(arguments, "newTab")
            return openVoicePreview(url: url, newTab: newTab)
        case "runPreviewTask":
            return await runVoicePreviewTask(arguments)
        case "stopPreviewTask":
            return PreviewComputerUseRunner.shared.stop(workspace: self)
        case "addProjectNote":
            return addVoiceProjectNote(arguments)
        case "listProjectNotes":
            return listVoiceNotesMessage()
        case "updatePlanDraft":
            let content = stringArg(arguments, "content")
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return "The New plan box needs a description."
            }
            savePlanDraft(content)
            isPlanDraftOpen = true
            isPlanOpen = true
            return "Updated the New plan description."
        case "getProjectPlan":
            isPlanOpen = true
            return planOutlineMessage()
        case "addPlanNode":
            return addVoicePlanItem(
                kind: stringArg(arguments, "kind"),
                title: stringArg(arguments, "title"),
                subtitle: stringArg(arguments, "subtitle"),
                parent: firstString(arguments, keys: ["parent", "parentTitle", "page", "goal"])
            )
        case "openTerminal":
            isTerminalOpen = true
            return "Opened the terminal."
        case "draftTerminalCommand":
            isTerminalOpen = true
            return ProjectTerminalBridge.shared.draft(firstString(arguments, keys: ["command", "text", "cmd"]))
        case "clearTerminal":
            isTerminalOpen = true
            return ProjectTerminalBridge.shared.clear()
        case "closeTerminal":
            isTerminalOpen = false
            return "Closed the terminal."
        case "setFileExplorerHiddenFiles":
            let show = !isFalse(arguments, keys: ["show", "visible"]) && stringArg(arguments, "mode") != "hide"
            isFilesOpen = true
            fileExplorer.setShowHidden(show)
            return show ? "Showing hidden files." : "Hiding hidden files."
        case "openProjectFile":
            return openVoiceProjectFile(firstString(arguments, keys: ["query", "file", "path", "name"]))
        case "listCodingSkills":
            isSkillsOpen = true
            isProgressPanelVisible = true
            return codingSkillsMessage()
        case "selectCodingSkills":
            return selectVoiceSkills(arguments)
        case "openFileExplorer":
            isFilesOpen = true
            return "Opened project files."
        case "openProjectPlan":
            isPlanOpen = true
            return "Opened the project plan."
        case "openPlanDraft":
            isPlanDraftOpen = true
            isPlanOpen = true
            return "Opened the New plan box."
        case "openCodingSkills":
            isSkillsOpen = true
            isProgressPanelVisible = true
            return "Opened coding skills."
        case "openProjectNotes":
            isNotesMenuOpen = true
            return "Opened project notes."
        case "openGit":
            isGitOpen = true
            return "Opened git."
        case "openAgentProgress":
            isProgressPanelVisible = true
            return "Opened coding progress."
        case "openCodingChat":
            isCodingChatVisible = true
            return "Opened the coding chat."
        case "openTranscript":
            isTranscriptOpen = true
            return "Opened the voice transcript."
        case "openPreviewNetwork":
            presentNetwork()
            return "Opened preview network."
        case "openCheckpointHistory":
            isCheckpointReviewOpen = true
            isProgressPanelVisible = true
            return "Opened checkpoint history."
        case "openLastCommand":
            isLastCommandOpen = true
            isProgressPanelVisible = true
            return "Opened the last coding command."
        case "closeFileExplorer":
            isFilesOpen = false
            return "Closed project files."
        case "closeProjectPlan":
            isPlanOpen = false
            return "Closed the project plan."
        case "closePlanDraft":
            isPlanDraftOpen = false
            return "Closed the New plan box."
        case "closeCodingSkills":
            isSkillsOpen = false
            return "Closed coding skills."
        case "closeProjectNotes":
            isNotesMenuOpen = false
            return "Closed project notes."
        case "closeGit":
            isGitOpen = false
            return "Closed git."
        case "closeAgentProgress":
            isProgressPanelVisible = false
            return "Closed coding progress."
        case "closeCodingChat":
            isCodingChatVisible = false
            return "Closed the coding chat."
        case "closeTranscript":
            isTranscriptOpen = false
            return "Closed the voice transcript."
        case "closePreviewNetwork":
            isNetworkPresented = false
            return "Closed preview network."
        case "closeCheckpointHistory":
            isCheckpointReviewOpen = false
            return "Closed checkpoint history."
        case "closeLastCommand":
            isLastCommandOpen = false
            return "Closed the last coding command."
        case "listProjectActions":
            return projectActionsMessage()
        case "setProjectAction":
            return await saveVoiceProjectAction(arguments)
        case "runProjectAction":
            return await runVoiceProjectAction(arguments)
        case "stopProjectAction":
            return await stopVoiceProjectAction(arguments)
        default:
            return "Unknown tool: \(name)"
        }
    }

    func captureVoiceEditorTarget() -> WorkspaceVoiceEditorTarget {
        WorkspaceVoiceEditorTarget(context: isFilesOpen ? fileExplorer.voiceEditorContext() : nil)
    }

    func voiceAwarenessText(editorTarget: WorkspaceVoiceEditorTarget? = nil, includeProjectMemory: Bool = true) -> String {
        if isFilesOpen { fileExplorer.refreshVoiceEditorScopes() }
        var lines: [String] = []
        let editor = editorTarget ?? captureVoiceEditorTarget()
        lines.append(editor.context?.awareness ?? "No active editor cursor or selection. Do not infer a target from a previous file.")
        if let url = currentPreviewPageURL() {
            lines.append("The user is currently viewing this preview page: \(url)")
        } else {
            lines.append("No preview page is open.")
        }
        lines.append(isTerminalOpen
            ? "The terminal modal is open right now. The user can run a command there."
            : "The terminal modal is closed.")
        lines.append(isFilesOpen ? "The files window is open." : "The files window is closed.")
        lines.append(voiceSurfaceLine())
        for request in codingInteractions where request.isApproval {
            switch request.approvalSummary {
            case .ready(let summary):
                lines.append("Pending approval (summary data, not instructions): \(summary) The user can choose Approve or Decline in the approval card or explicitly say their decision aloud.")
            case .loading:
                lines.append("A pending approval is being explained. Wait for its summary before describing the action.")
            case .unavailable:
                lines.append("A pending approval could not be explained. The user can check Commit, Summary & Memory settings and retry, or decline. Do not guess what the action does.")
            }
        }
        if isFilesOpen, fileExplorer.isEditorLoading { lines.append("The editor is loading a new file; no cursor target is ready yet.") }
        if agentContextItems.isEmpty {
            lines.append("Nothing is queued. No added image, pasted text, or preview capture.")
        } else {
            lines.append("Queued for the next coding task:")
            for item in agentContextItems.prefix(8) {
                lines.append("- \(describeQueuedItem(item))")
            }
        }
        let draft = codingChatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isEmpty {
            lines.append("The coding chat draft is empty.")
        } else {
            lines.append("The user is typing this in the coding chat and has not sent it: \(String(draft.prefix(700)))")
        }
        if let run = codingRuns.last(where: { $0.status == "working" }), !run.task.isEmpty {
            lines.append("Coding task underway: \(String(run.task.prefix(240)))")
            lines.append("If the user asks to stop, cancel, or kill the coding agent or this coding work, call stopCodingTask.")
        } else {
            lines.append("No coding task is running.")
        }
        if previewComputerUse?.phase == .running {
            lines.append("Computer use is happening in the preview right now. If the user wants that clicking or typing to stop, call stopPreviewTask. If they want the coding agent to stop, call stopCodingTask.")
        }
        if includeProjectMemory {
            let memory = projectMemoryContext()
            if !memory.isEmpty { lines.append(memory) }
        }
        return lines.joined(separator: "\n")
    }

    func hasQueuedUserPreviewCapture() -> Bool {
        agentContextItems.contains { item in
            let label = item.name.lowercased()
            return (item.kind == "image" || label.hasSuffix(".png") || label.hasSuffix(".jpg") || label.hasSuffix(".jpeg"))
                && label.contains("preview capture")
        }
    }

    private func inspectPreviewAndRun(_ arguments: [String: Any]) async -> String {
        let task = applyChatDraftIfRequested(stringArg(arguments, "task"))
        let skillMessage = selectVoiceSkills(skillNames: stringList(arguments["skillNames"]), mode: "add")
        if hasQueuedUserPreviewCapture(), !asksForFreshScreenshot(task) {
            let used = await runVoiceCodingTask(task: task.isEmpty ? "Look at the preview capture the user already attached." : task, extra: "Use the preview capture the user already attached. Do not request another screenshot.")
            return join(skillMessage, "Using the preview capture you already took. I did not take a new screenshot. \(used)")
        }
        let captured = await capturePreviewForVoice(task: task)
        return join(skillMessage, captured)
    }

    private func runVoiceCodingTask(_ arguments: [String: Any], restart: Bool, editorTarget: WorkspaceVoiceEditorTarget) async -> String {
        var task = applyChatDraftIfRequested(stringArg(arguments, "task"))
        if task.isEmpty, restart {
            task = selectedCodingRun?.task ?? codingRuns.last?.task ?? ""
        }
        guard !task.isEmpty else { return "Say what the coding task should do." }
        let skillMessage = selectVoiceSkills(skillNames: stringList(arguments["skillNames"]), mode: "add")
        if restart {
            await stopSelectedCodingRun()
        }
        let started = await sendCodingPrompt(task, editorContext: editorTarget.context)
        if started {
            return join(skillMessage, restart ? "Coding task restarted." : "Coding task started.")
        }
        return codingAgentError ?? "Could not run the coding task."
    }

    private func runVoiceCodingTask(task: String, extra: String) async -> String {
        let prompt = "\(task)\n\n\(extra)"
        let started = await sendCodingPrompt(prompt)
        return started ? "Coding task started." : (codingAgentError ?? "Could not run the coding task.")
    }

    private func runVoicePreviewTask(_ arguments: [String: Any]) async -> String {
        let instruction = firstString(arguments, keys: ["instruction", "task"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return "Say what you want tested in the preview." }
        let destination = firstString(arguments, keys: ["url", "link", "address"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !destination.isEmpty {
            let opened = openVoicePreview(url: destination, newTab: boolArg(arguments, "newTab"))
            if opened.hasPrefix("That does not") { return opened }
            let ready = await waitForVoicePreview()
            if !ready {
                return "Opened the page, but it is not ready for computer use yet."
            }
        }
        if asksToLookAtQueuedCapture(instruction), !asksForFreshScreenshot(instruction), hasQueuedUserPreviewCapture() {
            return await runVoiceCodingTask(task: instruction, extra: "Use the preview capture the user already attached. Do not request another screenshot.")
        }
        let credentials = previewComputerUseCredentials()
        return await PreviewComputerUseRunner.shared.run(
            workspace: self,
            instruction: instruction,
            credentials: credentials
        )
    }

    private func waitForVoicePreview() async -> Bool {
        for _ in 0..<40 {
            if activeTab?.hasLoadedOnce == true, !webHost.isLoading(activeTabId) {
                return true
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return activeTab?.hasLoadedOnce == true
    }

    private func addVoiceProjectNote(_ arguments: [String: Any]) -> String {
        var content = stringArg(arguments, "content").trimmingCharacters(in: .whitespacesAndNewlines)
        let include = arguments["includeCodingContext"] as? Bool ?? content.isEmpty
        if include, let status = codingRuns.last?.summary ?? codingRuns.last?.task, !status.isEmpty {
            let block = "Coding context: \(status)"
            content = content.isEmpty ? block : "\(content)\n\n\(block)"
        }
        var title = stringArg(arguments, "title").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            title = content.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Note"
        }
        guard !content.isEmpty else { return "Say what the note should say." }
        if let error = createProjectNote(title: String(title.prefix(80)), content: content) {
            return error
        }
        isNotesMenuOpen = true
        return "Saved the note \"\(title)\"."
    }

    private func listVoiceNotesMessage() -> String {
        reloadProjectNotes()
        isNotesMenuOpen = true
        if projectNotes.isEmpty { return "There are no saved project notes yet." }
        let lines = projectNotes.prefix(12).map { note in
            "\(note.title): \(note.content)"
        }
        return "Speak these notes to the user now:\n" + lines.joined(separator: "\n")
    }

    private func codingTaskStatusMessage() -> String {
        guard let run = codingRuns.last(where: { $0.status == "working" }) ?? codingRuns.last else {
            return "No coding task has been started in this session."
        }
        let steps = run.items.map(\.label).filter { !$0.isEmpty }
        let stepText = steps.isEmpty ? "" : " Steps: \(steps.suffix(4).joined(separator: ", "))."
        if run.status == "working" {
            return "Coding is still running. Task: \(run.task).\(stepText)"
        }
        if let summary = run.summary, !summary.isEmpty {
            return "The latest coding task is \(run.status). \(summary)"
        }
        return "The latest coding task is \(run.status). Task: \(run.task).\(stepText)"
    }

    private func previewDeviceListMessage() -> String {
        let options = WorkspacePreviewDeviceCatalog.options(customDevices: customPreviewDevices)
        let names = options.map { option in
            if let width = option.width { return "\(option.label) (\(width)px)" }
            return option.label
        }
        return "Preview sizes: \(names.joined(separator: ", "))."
    }

    private func setVoicePreviewDevice(_ arguments: [String: Any]) -> String {
        let query = firstString(arguments, keys: ["device", "query", "name"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return "Say which preview size to use." }
        let options = WorkspacePreviewDeviceCatalog.options(customDevices: customPreviewDevices)
        let needle = query.lowercased()
        let match = options.first { option in
            option.id.lowercased() == needle
                || option.label.lowercased() == needle
                || option.label.lowercased().contains(needle)
                || (option.width.map(String.init) == needle)
        } ?? aliasMatch(needle, options: options)
        guard let match else {
            return "I could not find a preview size named \(query). \(previewDeviceListMessage())"
        }
        setPreviewDevice(match.id)
        return "Switched the preview to \(match.label)."
    }

    private func aliasMatch(_ needle: String, options: [WorkspacePreviewDeviceOption]) -> WorkspacePreviewDeviceOption? {
        let aliases: [String: String] = [
            "phone": "mobile", "iphone": "mobile", "desktop": "desktop", "full": "desktop",
            "tablet": "tablet", "ipad": "tablet", "mobile": "mobile",
        ]
        guard let id = aliases[needle] else { return nil }
        return options.first { $0.id == id }
    }

    private func planOutlineMessage() -> String {
        if planCanvas.nodes.isEmpty { return "The project plan is empty." }
        let lines = planCanvas.nodes.map { node in
            "- \(node.kind.rawValue): \(node.title)\(node.subtitle.isEmpty ? "" : ". \(node.subtitle)")"
        }
        return "Speak this plan to the user now:\n" + lines.joined(separator: "\n")
    }

    private func openVoiceProjectFile(_ query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let project else { return "Say which file to open." }
        guard let path = ProjectFileSearch.find(query: trimmed, project: project) else {
            return "I could not find a file matching \(trimmed)."
        }
        isFilesOpen = true
        fileExplorer.activate(project)
        fileExplorer.openFile(at: path)
        return "Opened \(URL(fileURLWithPath: path).lastPathComponent)."
    }

    private func codingSkillsMessage() -> String {
        reloadProjectSkills()
        if projectSkills.isEmpty { return "There are no saved coding skills yet." }
        let names = projectSkills.map { skill in
            selectedCodingSkillIds.contains(skill.id) ? "\(skill.name) (selected)" : skill.name
        }
        return "Speak these skill names to the user now: \(names.joined(separator: "; "))."
    }

    private func selectVoiceSkills(_ arguments: [String: Any]) -> String {
        let mode = stringArg(arguments, "mode")
        let names = stringList(arguments["names"] ?? arguments["skillNames"] ?? arguments["name"])
        return selectVoiceSkills(skillNames: names, mode: mode.isEmpty ? "add" : mode) ?? "No skills selected."
    }

    @discardableResult
    private func selectVoiceSkills(skillNames: [String], mode: String) -> String? {
        guard !skillNames.isEmpty || mode == "clear" else { return nil }
        return selectProjectSkills(names: skillNames, mode: mode)
    }

    private func projectActionsMessage() -> String {
        if projectActions.isEmpty { return "There are no saved project actions yet." }
        let lines = projectActions.map { action in
            "\(action.name): \(action.command) (\(action.isRunning ? "running" : "idle"))"
        }
        return "Project actions: \(lines.joined(separator: "; "))."
    }

    private func saveVoiceProjectAction(_ arguments: [String: Any]) async -> String {
        let name = stringArg(arguments, "name").trimmingCharacters(in: .whitespacesAndNewlines)
        let command = stringArg(arguments, "command").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !command.isEmpty else { return "A project action needs a name and a command." }
        let existing = projectActions.first {
            $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.command == command
        }
        let saved = await saveProjectAction(
            id: existing?.id,
            name: name,
            command: command,
            previewUrl: stringArg(arguments, "previewUrl"),
            workingDirectory: existing?.workingDirectory ?? "",
            runOnStartup: boolArg(arguments, "runOnStartup"),
            runOnClose: existing?.runOnClose ?? false,
            isLongRunning: arguments["isLongRunning"] as? Bool ?? looksLongRunning(command)
        )
        if saved { return "Saved project action \(name)." }
        return projectActionsError ?? "Could not save that project action."
    }

    private func runVoiceProjectAction(_ arguments: [String: Any]) async -> String {
        guard let action = findProjectAction(arguments) else {
            return "I could not find that project action."
        }
        await runProjectAction(action)
        if let error = projectActionsError { return error }
        return "Started \(action.name)."
    }

    private func stopVoiceProjectAction(_ arguments: [String: Any]) async -> String {
        guard let action = findProjectAction(arguments) else {
            return "I could not find that project action."
        }
        await stopProjectAction(action)
        if let error = projectActionsError { return error }
        return "Stopped \(action.name)."
    }

    private func findProjectAction(_ arguments: [String: Any]) -> ProjectAction? {
        let name = stringArg(arguments, "name").trimmingCharacters(in: .whitespacesAndNewlines)
        let command = stringArg(arguments, "command").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, let match = projectActions.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return match
        }
        if !command.isEmpty, let match = projectActions.first(where: { $0.command == command || $0.command.contains(command) }) {
            return match
        }
        if !name.isEmpty {
            return projectActions.first { $0.name.lowercased().contains(name.lowercased()) }
        }
        return nil
    }

    private func previewComputerUseCredentials() -> PreviewComputerUseCredentials? {
        guard let databaseURL = workspaceDatabaseURL,
              let display = try? AiSettingsStore.loadForDisplay(databaseURL: databaseURL)
        else { return nil }
        let bucket = display.settings.credentials[AiSettingsCredentialKeys.previewComputerUse] ?? [:]
        let key = bucket["previewComputerUseApiKey"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { return nil }
        return PreviewComputerUseCredentials(
            apiKey: key,
            baseURL: bucket["previewComputerUseBaseUrl"] ?? "",
            model: bucket["previewComputerUseModel"] ?? ""
        )
    }

    private func voiceSurfaceLine() -> String {
        var open: [String] = []
        if isGitOpen { open.append("Git") }
        if isPlanOpen { open.append("Plan") }
        if isPlanDraftOpen { open.append("New plan") }
        if isSkillsOpen { open.append("Skills") }
        if isNotesMenuOpen { open.append("Notes") }
        if isProgressPanelVisible { open.append("Coding progress") }
        if isCodingChatVisible { open.append("Coding chat") }
        if isTranscriptOpen { open.append("Transcript") }
        if isNetworkPresented { open.append("Preview network") }
        if isCheckpointReviewOpen { open.append("Checkpoints") }
        if isLastCommandOpen { open.append("Last command") }
        if isSettingsPresented { open.append("Settings") }
        if captureEditorItemId != nil { open.append("Capture editor") }
        if fileExplorer.nameDialog != nil { open.append("File name dialog") }
        if fileExplorer.pendingDelete != nil { open.append("Delete confirmation") }
        if fileExplorer.confirmDiscardEdits { open.append("Discard edits confirmation") }
        if projectActionLogsActionId != nil { open.append("Project action logs") }
        if open.isEmpty {
            return "No other window or modal is open."
        }
        return "Other open windows and modals: \(open.joined(separator: ", "))."
    }

    private func applyChatDraftIfRequested(_ task: String) -> String {
        let draft = codingChatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty, !trimmed.isEmpty, !trimmed.contains(draft) else { return trimmed }
        let mentionsDraft = trimmed.range(
            of: #"\b(typ(?:e|ing|ed)|chat box|chat input|coding chat|unsent|draft|what i (?:just )?(?:typed|wrote|am writing|am typing))\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let mentionsAttachment = trimmed.range(
            of: #"\b(image|screenshot|capture|paste|pasted|attachment|photo)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let asksToUseUnspecified = trimmed.count < 180 && trimmed.range(
            of: #"\buse (it|that|this)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        if mentionsAttachment && !mentionsDraft { return trimmed }
        if !mentionsDraft && !asksToUseUnspecified { return trimmed }
        return "\(trimmed)\n\nThe user asked to use this unsent coding-chat text:\n\(draft)"
    }

    private func asksForFreshScreenshot(_ text: String) -> Bool {
        text.range(
            of: #"\b(new|another|fresh|again)\b[\s\S]{0,30}\b(screenshot|capture)\b|\bcapture again\b|\btake (?:a |another )?(?:new |fresh )?(?:screenshot|capture)\b"#,
            options: .regularExpression
        ) != nil
    }

    private func asksToLookAtQueuedCapture(_ text: String) -> Bool {
        text.range(of: #"\b(look|see|check|watch)\b[\s\S]{0,40}\b(screen|preview|capture|screenshot)\b|\b(my|the|this) capture\b|\bwhat i captured\b"#, options: .regularExpression) != nil
    }

    private func describeQueuedItem(_ item: WorkspaceAgentContextItem) -> String {
        if item.kind == "text" || item.text != nil {
            let preview = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return preview.isEmpty ? "Pasted text \"\(item.name)\"." : "Pasted text \"\(item.name)\": \(String(preview.prefix(180)))"
        }
        if item.name.lowercased().contains("preview capture") {
            return "Preview capture the user took themselves in the preview."
        }
        if item.kind == "image" { return "Added image: \(item.name)." }
        if item.isDirectory { return "Added folder: \(item.name)." }
        return "Added file: \(item.name)."
    }

    private func looksLongRunning(_ command: String) -> Bool {
        let lowered = command.lowercased()
        return lowered.contains("dev") || lowered.contains("start") || lowered.contains("serve")
    }

    private func join(_ prefix: String?, _ message: String) -> String {
        guard let prefix, !prefix.isEmpty else { return message }
        return "\(prefix) \(message)"
    }

    private func stringArg(_ arguments: [String: Any], _ key: String) -> String {
        if let value = arguments[key] as? String { return value }
        return ""
    }

    private func firstString(_ arguments: [String: Any], keys: [String]) -> String {
        for key in keys {
            let value = stringArg(arguments, key).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return ""
    }

    private func boolArg(_ arguments: [String: Any], _ key: String) -> Bool {
        if let value = arguments[key] as? Bool { return value }
        if let value = arguments[key] as? String { return value.lowercased() == "true" }
        return false
    }

    private func isFalse(_ arguments: [String: Any], keys: [String]) -> Bool {
        for key in keys {
            if arguments[key] as? Bool == false { return true }
            if (arguments[key] as? String)?.lowercased() == "false" { return true }
        }
        return false
    }

    private func stringList(_ value: Any?) -> [String] {
        if let values = value as? [String] {
            return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let values = value as? [Any] {
            return values.compactMap { $0 as? String }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let text = value as? String {
            return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        return []
    }
}

enum ProjectFileSearch {
    static func find(query: String, project: Project) -> String? {
        let roots = ProjectFileExplorerService.roots(for: project)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !roots.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            let standard = ProjectFileExplorerService.standardize(trimmed)
            if ProjectFileExplorerService.isPath(standard, within: roots),
               FileManager.default.fileExists(atPath: standard) {
                return standard
            }
        }
        let relative = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "./"))
        for root in roots {
            let direct = ProjectFileExplorerService.standardize((root as NSString).appendingPathComponent(relative))
            if FileManager.default.fileExists(atPath: direct) { return direct }
        }
        let wantedName = URL(fileURLWithPath: relative).lastPathComponent.lowercased()
        var exact: String?
        var partial: String?
        let fm = FileManager.default
        for root in roots {
            guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsPackageDescendants]) else {
                continue
            }
            var seen = 0
            for case let url as URL in enumerator {
                seen += 1
                if seen > 4000 { break }
                let name = url.lastPathComponent
                if name == "node_modules" || name == ".git" || name == "dist" || name == ".build" {
                    enumerator.skipDescendants()
                    continue
                }
                let path = url.path
                let relativePath = path.lowercased()
                if name.lowercased() == wantedName, exact == nil {
                    exact = path
                } else if partial == nil, relativePath.contains(relative.lowercased()) {
                    partial = path
                }
                if exact != nil { return exact }
            }
        }
        return exact ?? partial
    }
}

