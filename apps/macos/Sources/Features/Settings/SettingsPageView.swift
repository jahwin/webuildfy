import AppKit
import SwiftUI

struct SettingsPageView: View {
    @Environment(AppState.self) private var appState
    var showsAppSidebar = true
    var onClose: (() -> Void)?
    @State private var viewModel = SettingsViewModel()
    @State private var runtimeInfo: CodingRuntimeInfo?
    @State private var runtimeInfoError: String?
    @State private var showsVoiceAccount = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if showsAppSidebar {
                AppSidebarView(activeItem: .settings) {
                    EmptyView()
                }
            }

                HStack(alignment: .top, spacing: 0) {
                    SettingsCategoriesSidebar(activeSection: Binding(
                        get: { viewModel.activeSection },
                        set: { viewModel.activeSection = $0 }
                    ))

                    VStack(spacing: 0) {
                        SettingsPageHeader(
                            section: viewModel.activeSection,
                            isSaving: viewModel.isSaving,
                            isSaveDisabled: viewModel.isLoading,
                            onClose: onClose
                        ) {
                            Task { _ = await viewModel.saveAiSettings() }
                        }

                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                if let error = viewModel.error {
                                    SettingsAlertBanner(message: error, isError: true)
                                }
                                if let saved = viewModel.savedMessage {
                                    SettingsAlertBanner(message: saved, isError: false)
                                }

                                if viewModel.isLoading {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("Loading settings...")
                                            .font(.system(size: 14))
                                            .foregroundStyle(Color.white.opacity(0.55))
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 160)
                                } else {
                                    sectionContent
                                }
                            }
                            .padding(.horizontal, 32)
                            .padding(.top, 28)
                            .padding(.bottom, 48)
                            .frame(maxWidth: 896, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                RadialGradient(
                    colors: [StarterTheme.violet.opacity(0.055), .clear],
                    center: UnitPoint(x: 0.72, y: 0),
                    startRadius: 0,
                    endRadius: 400
                )
                StarterTheme.background
            }
        }
        .task(id: appState.databaseStatus) {
            await syncDatabaseAndRefresh()
        }
        .sheet(isPresented: $showsVoiceAccount) {
            voiceAccountDialog
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch viewModel.activeSection {
        case .general:
            generalSection
            MobileCatalogSettings()
        case .voice:
            voiceSection
        case .commitMessages:
            credentialFieldsSection(
                bucket: AiSettingsCredentialKeys.openAiText,
                fields: AiSettingsSchema.openAiTextFields
            )
        case .previewAutomation:
            credentialFieldsSection(
                bucket: AiSettingsCredentialKeys.previewComputerUse,
                fields: AiSettingsSchema.previewComputerUseFields
            )
        case .codingAgent:
            codingAgentSection
        case .previewWelcome:
            previewWelcomeSection
        case .previewSizes:
            previewSizesSection
        case .projectsData:
            projectsDataSection
        }
    }

    private var projectsDataSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let projectsTransferError = viewModel.projectsTransferError {
                SettingsAlertBanner(message: projectsTransferError, isError: true)
            }
            if let projectsTransferMessage = viewModel.projectsTransferMessage {
                SettingsAlertBanner(message: projectsTransferMessage, isError: false)
            }

            if let pending = viewModel.pendingProjectImport, let databaseURL = viewModel.activeDatabaseURL {
                SettingsProjectImportPanel(
                    databaseURL: databaseURL,
                    importId: pending.importId,
                    summary: pending.summary,
                    onClose: { viewModel.cancelProjectsImport() },
                    onCompleted: { result in
                        viewModel.completeProjectsImport(result)
                        appState.notifySpacesDidChange()
                    }
                )
            } else {
                SettingsSubsectionHeader(title: "Export")
                Text("Save spaces, project folders, actions, notes, skills, preview bookmarks, and optional `.webuildfy` plan data into one archive.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.48))

                Toggle("Include space cover images", isOn: Binding(
                    get: { viewModel.includeSpaceImagesExport },
                    set: { viewModel.includeSpaceImagesExport = $0 }
                ))
                .toggleStyle(.checkbox)
                Toggle("Include `.webuildfy` folders from project directories", isOn: Binding(
                    get: { viewModel.includeWebuildfyDataExport },
                    set: { viewModel.includeWebuildfyDataExport = $0 }
                ))
                .toggleStyle(.checkbox)

                Button {
                    Task { await viewModel.exportProjects() }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isExportingProjects { ProgressView().controlSize(.small) }
                        Image(systemName: "square.and.arrow.up")
                        Text("Export all projects")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isExportingProjects)

                SettingsSubsectionHeader(title: "Import")
                Text("Open a `.webuildfy-export.zip` from this Mac or from WeBuildfy Electron. Remap folders if your projects live somewhere else.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.48))

                Button {
                    Task { await viewModel.beginProjectsImport() }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isPreparingProjectsImport { ProgressView().controlSize(.small) }
                        Image(systemName: "square.and.arrow.down")
                        Text("Import projects…")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isPreparingProjectsImport)
            }
        }
    }

    private var generalSection: some View {
        VStack(spacing: 0) {
            SettingsFieldRow(label: "Your name") {
                SettingsStyledTextField(text: Binding(
                    get: { viewModel.developerName },
                    set: {
                        viewModel.developerName = $0
                        viewModel.savedMessage = nil
                    }
                ), placeholder: "Alex")
            }
            SettingsFieldRow(label: "Assistant name") {
                SettingsStyledTextField(text: Binding(
                    get: { viewModel.voiceAgentName },
                    set: {
                        viewModel.voiceAgentName = $0
                        viewModel.savedMessage = nil
                    }
                ), placeholder: AiSettingsDefaults.voiceAgentName)
            }
            SettingsFieldRow(label: "Interface sounds") {
                SettingsSoundToggle(isOn: Binding(
                    get: { !viewModel.uiSoundsMuted },
                    set: { viewModel.setUiSoundsMuted(!$0) }
                ))
            }
            SettingsFieldRow(label: "Sound volume") {
                HStack(spacing: 12) {
                    Slider(
                        value: Binding(
                            get: { viewModel.uiSoundsVolume },
                            set: { viewModel.setUiSoundsVolume($0) }
                        ),
                        in: 0...1,
                        onEditingChanged: { editing in
                            if !editing, !viewModel.uiSoundsMuted {
                                UiSounds.play(.modalOpen)
                            }
                        }
                    )
                    .disabled(viewModel.uiSoundsMuted)
                    Text("\(Int(viewModel.uiSoundsVolume * 100))%")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .frame(width: 44, alignment: .trailing)
                        .monospacedDigit()
                }
            }
        }
    }

    private var voiceSection: some View {
        VStack(spacing: 0) {
            SettingsFieldRow(label: "Personality", alignTop: true) {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsPersonalityEditor(text: Binding(
                        get: { viewModel.voiceAgentPersonality },
                        set: {
                            viewModel.voiceAgentPersonality = $0
                            viewModel.savedMessage = nil
                        }
                    ))
                    Text("This prompt is the voice agent's personality. It is sent on every call, along with your name and the open project. Save after editing.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Reset to default") {
                        viewModel.resetVoiceAgentPersonality()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 216 / 255, green: 205 / 255, blue: 255 / 255))
                }
            }
            SettingsFieldRow(label: "Voice API") {
                Picker("", selection: Binding(
                    get: { viewModel.voiceApiMode },
                    set: { viewModel.setVoiceApiMode($0) }
                )) {
                    ForEach(VoiceApiMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 320, alignment: .leading)
            }

            SettingsFieldRow(label: "Authentication") {
                Picker("", selection: Binding(
                    get: { usesChatGPTForVoice ? "chatgpt" : "apiKey" },
                    set: { authentication in
                        viewModel.updateCredential(
                            bucket: AiSettingsCredentialKeys.voice,
                            field: AiSettingsCredentialKeys.voiceAuthentication,
                            value: authentication
                        )
                        if authentication == "chatgpt", !viewModel.chatGPTVoiceConfigured {
                            showsVoiceAccount = true
                        }
                    }
                )) {
                    Text("OpenAI API key").tag("apiKey")
                    Text("Sign in with ChatGPT").tag("chatgpt")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 320, alignment: .leading)
            }
            if usesChatGPTForVoice {
                SettingsFieldRow(label: "ChatGPT account") {
                    VStack(alignment: .leading, spacing: 8) {
                        if viewModel.chatGPTVoiceConfigured {
                            Text(viewModel.chatGPTVoiceEmail.isEmpty
                                 ? "Signed in with ChatGPT"
                                 : viewModel.chatGPTVoiceEmail)
                                .font(.system(size: 13, weight: .medium))
                            Text("This ChatGPT session token is used for Realtime and GPT-Live.")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.42))
                            HStack {
                                Button("Sign in again") { showsVoiceAccount = true }
                                Button("Sign out") {
                                    Task { await viewModel.signOutChatGPTVoice() }
                                }
                            }
                        } else {
                            Button("Sign in with ChatGPT") { showsVoiceAccount = true }
                                .buttonStyle(.borderedProminent)
                            Text("Opens ChatGPT in a small window. After you log in, the bearer token is captured and used as the API token.")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.42))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            ForEach(AiSettingsSchema.voiceCredentialFields(mode: viewModel.voiceApiMode)) { field in
                if !(usesChatGPTForVoice && field.key == AiSettingsCredentialKeys.voiceApiKey) {
                    SettingsFieldRow(label: field.label) {
                        VStack(alignment: .leading, spacing: 4) {
                            SettingsStyledTextField(
                                text: credentialBinding(bucket: AiSettingsCredentialKeys.voice, field: field.key),
                                placeholder: field.placeholder ?? "",
                                isSecure: field.isSecure
                            )
                            if field.key == AiSettingsCredentialKeys.voiceApiKey {
                                Link("Open OpenAI API keys", destination: URL(string: "https://platform.openai.com/api-keys")!)
                                    .buttonStyle(.bordered)
                                Text("Sign in to OpenAI Platform, create a project API key, then paste it here and click Save changes.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.white.opacity(0.42))
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if field.key == AiSettingsCredentialKeys.backendApiKey, viewModel.backendKeyConfigured {
                                Text("A key is configured. Leave blank to keep it.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255))
                            } else if let help = field.help {
                                Text(help)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.white.opacity(0.42))
                            }
                        }
                    }
                }
            }
        }
    }

    private var voiceAccountDialog: some View {
        ChatGPTVoiceSignInDialog(
            onCaptured: { session in
                Task {
                    await viewModel.applyChatGPTVoiceSession(session)
                    showsVoiceAccount = false
                }
            },
            onCancel: { showsVoiceAccount = false }
        )
    }

    private var usesChatGPTForVoice: Bool {
        viewModel.credentialBucket(AiSettingsCredentialKeys.voice)[AiSettingsCredentialKeys.voiceAuthentication] == "chatgpt"
    }

    private var codingFullAccess: Bool {
        viewModel.credentialBucket(AiSettingsCredentialKeys.coding)[AiSettingsCredentialKeys.codingFullAccess] == "true"
    }

    private var codingRuntime: CursorRuntime {
        CursorRuntime.normalized(viewModel.credentials[AiSettingsCredentialKeys.coding]?[AiSettingsCredentialKeys.cursorRuntime])
    }

    private var usesCustomCodexProvider: Bool {
        viewModel.credentialBucket(AiSettingsCredentialKeys.coding)[AiSettingsCredentialKeys.codexProvider] == "custom"
    }

    @MainActor
    private func refreshRuntimeInfo() async {
        let result = await CodingAgentClient.shared.runtimeInfo()
        runtimeInfo = result.runtimeInfo
        runtimeInfoError = result.ok ? nil : (result.error ?? "Version unavailable")
    }

    private var codingAgentSection: some View {
        VStack(spacing: 0) {
            SettingsFieldRow(label: "Coding engine") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("", selection: Binding(
                        get: { codingRuntime },
                        set: { runtime in
                            viewModel.updateCredential(bucket: AiSettingsCredentialKeys.coding,
                                field: AiSettingsCredentialKeys.cursorRuntime, value: runtime.rawValue)
                        }
                    )) {
                        ForEach(CursorRuntime.allCases) { runtime in
                            Text(runtime.label).tag(runtime)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 320, alignment: .leading)
                    Text("Stop active tasks before switching. Each engine keeps its own conversation; switching back restores it. Save your choice to use it in the workspace.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.55))
                    if codingRuntime == .bridge {
                        Text("Uses Cursor’s native tool permissions with sandboxing off, as in the Rust engine. Custom approval prompts, web-fetch blocking, outside-project command rules, and live steering are available only with Rust SDK. Your Rust settings are saved but do not apply to bridge runs.")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.65))
                    }
                }
            }
            SettingsFieldRow(label: "Engine version") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(runtimeInfo?.label(for: codingRuntime) ?? runtimeInfoError ?? "Checking version…")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .textSelection(.enabled)
                    if let runtimeInfo {
                        Text("Agent host: \(runtimeInfo.hostVersion)")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    Button("Refresh version") { Task { await refreshRuntimeInfo() } }
                        .buttonStyle(.plain)
                        .foregroundStyle(StarterTheme.purpleSoft)
                }
                .task(id: codingRuntime) { await refreshRuntimeInfo() }
            }
            if codingRuntime == .codex {
                SettingsFieldRow(label: "Codex provider") {
                    Picker("", selection: Binding(
                        get: { usesCustomCodexProvider },
                        set: {
                            viewModel.updateCredential(bucket: AiSettingsCredentialKeys.coding,
                                field: AiSettingsCredentialKeys.codexProvider, value: $0 ? "custom" : "chatgpt")
                        }
                    )) {
                        Text("ChatGPT account").tag(false)
                        Text("Custom API provider").tag(true)
                    }.labelsHidden().pickerStyle(.menu).frame(maxWidth: 320, alignment: .leading)
                }
                if usesCustomCodexProvider {
                    credentialFieldsSection(bucket: AiSettingsCredentialKeys.coding, fields: AiSettingsSchema.codexCustomFields)
                } else {
                    SettingsCodexAccountSection(credentials: AiSettingsSchema.codingCredentials(viewModel.credentialBucket(AiSettingsCredentialKeys.coding)))
                    codingModelPicker
                }
                credentialFieldsSection(bucket: AiSettingsCredentialKeys.coding, fields: AiSettingsSchema.codexFields.filter { $0.key != AiSettingsCredentialKeys.codexModel })
                SettingsFieldRow(label: "Reasoning effort") {
                    Picker("", selection: credentialBinding(bucket: AiSettingsCredentialKeys.coding, field: AiSettingsCredentialKeys.codexEffort)) {
                        Text("Codex default").tag("")
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                        Text("Extra high").tag("xhigh")
                    }.labelsHidden().pickerStyle(.menu).frame(maxWidth: 320, alignment: .leading)
                }
                SettingsFieldRow(label: "Sandbox") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("", selection: Binding(
                            get: { viewModel.credentialBucket(AiSettingsCredentialKeys.coding)[AiSettingsCredentialKeys.codexSandbox] ?? "workspace-write" },
                            set: { viewModel.updateCredential(bucket: AiSettingsCredentialKeys.coding, field: AiSettingsCredentialKeys.codexSandbox, value: $0) }
                        )) {
                            Text("Write within workspace").tag("workspace-write")
                            Text("Read only").tag("read-only")
                        }.disabled(codingFullAccess).labelsHidden().pickerStyle(.menu).frame(maxWidth: 320, alignment: .leading)
                        Text("With Full Access off, Codex requests approval for additional access through the task’s existing approval cards. Network access is restricted by default.")
                            .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55))
                    }
                }
            } else {
                credentialFieldsSection(bucket: AiSettingsCredentialKeys.coding, fields: AiSettingsSchema.codingAgentFields.filter { $0.key != "cursorAgentModel" })
                codingModelPicker
            }
            SettingsFieldRow(label: "Permissions") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Enable Full Access", isOn: Binding(
                        get: { codingFullAccess },
                        set: {
                            viewModel.updateCredential(bucket: AiSettingsCredentialKeys.coding,
                                                       field: AiSettingsCredentialKeys.codingFullAccess,
                                                       value: $0 ? "true" : "false")
                        }
                    ))
                    Text("Coding tasks can run commands, access files and the network, and use preview tools without approval. This applies to tasks started from your Mac or paired iPhone.")
                        .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55))
                }
            }
            if codingRuntime == .rust && !codingFullAccess {
                SettingsFieldRow(label: "Interaction prompts") {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: Binding(
                            get: {
                                AiSettingsSchema.normalizedCursorInteractionPolicy(
                                    viewModel.credentials[AiSettingsCredentialKeys.coding]?[AiSettingsCredentialKeys.cursorInteractionPolicy]
                                )
                            },
                            set: { mode in
                                viewModel.updateCredential(
                                    bucket: AiSettingsCredentialKeys.coding,
                                    field: AiSettingsCredentialKeys.cursorInteractionPolicy,
                                    value: mode.rawValue
                                )
                            }
                        )) {
                            ForEach(CursorInteractionPolicy.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 320, alignment: .leading)
                        Text("Choose automatic approval, automatic denial, or a prompt before each action. Questions require an answer unless prompts are denied.")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                }
                SettingsFieldRow(label: "Web fetch") {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: Binding(
                            get: {
                                AiSettingsSchema.normalizedCursorWebFetch(
                                    viewModel.credentials[AiSettingsCredentialKeys.coding]?[AiSettingsCredentialKeys.cursorWebFetch]
                                )
                            },
                            set: { mode in
                                viewModel.updateCredential(
                                    bucket: AiSettingsCredentialKeys.coding,
                                    field: AiSettingsCredentialKeys.cursorWebFetch,
                                    value: mode.rawValue
                                )
                            }
                        )) {
                            ForEach(CursorWebFetchPolicy.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 320, alignment: .leading)
                        Text("When allowed, the coding agent may approve fetch requests from Cursor during a run.")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                }
                SettingsFieldRow(label: "Outside project") {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsStyledTextField(
                            text: credentialBinding(
                                bucket: AiSettingsCredentialKeys.coding,
                                field: AiSettingsCredentialKeys.cursorOutsideCommands
                            ),
                            placeholder: "rm, mkdir",
                            isSecure: false
                        )
                        Text("The agent can work outside the project, but commands in this list are blocked there. Delete tools also respect rm, and file writes cannot create outside folders when mkdir is listed. Separate names with commas, for example rm, mkdir, mv. Leave blank to use rm and mkdir.")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                }
            }
        }
    }

    private var codingModelPicker: some View {
        SettingsCodingModelPicker(runtime: codingRuntime,
            credentials: AiSettingsSchema.codingCredentials(viewModel.credentialBucket(AiSettingsCredentialKeys.coding)),
            selection: credentialBinding(bucket: AiSettingsCredentialKeys.coding,
                field: codingRuntime == .codex ? AiSettingsCredentialKeys.codexModel : "cursorAgentModel"))
            .id(codingRuntime)
    }

    private func credentialFieldsSection(bucket: String, fields: [AiCredentialField]) -> some View {
        VStack(spacing: 0) {
            ForEach(fields) { field in
                SettingsFieldRow(label: field.label) {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsStyledTextField(
                            text: credentialBinding(bucket: bucket, field: field.key),
                            placeholder: field.placeholder ?? "",
                            isSecure: field.isSecure
                        )
                        if field.key == AiSettingsCredentialKeys.codexCustomApiKey, viewModel.codexCustomKeyConfigured {
                            Text("API key saved").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        if let help = field.help {
                            Text(help)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.42))
                        }
                    }
                }
            }
        }
    }

    private var previewWelcomeSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSubsectionHeader(title: "Background image")
            Text("Shown behind “Welcome to” and the project name when the preview has no page open. A calm scene is used until you add a photo.")
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.48))
                .fixedSize(horizontal: false, vertical: true)

            previewWelcomeThumbnail
                .frame(width: 320, height: 180)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }

            HStack(spacing: 10) {
                Button {
                    Task { await viewModel.choosePreviewWelcomeImage() }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isSavingPreviewWelcome {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "photo")
                        }
                        Text(viewModel.previewWelcomeImagePath == nil ? "Add image" : "Replace image")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.9))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(StarterTheme.violet.opacity(0.85))
                    }
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isSavingPreviewWelcome)

                if viewModel.previewWelcomeImagePath != nil {
                    Button {
                        Task { await viewModel.removePreviewWelcomeImage() }
                    } label: {
                        Text("Remove")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSavingPreviewWelcome)
                }
            }

            if let previewWelcomeError = viewModel.previewWelcomeError {
                Text(previewWelcomeError)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
            }
        }
    }

    @ViewBuilder
    private var previewWelcomeThumbnail: some View {
        if let imagePath = viewModel.previewWelcomeImagePath,
           let nsImage = NSImage(contentsOfFile: imagePath) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFill()
        } else {
            PreviewWelcomeDefaultScene()
        }
    }

    private var previewSizesSection: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsSubsectionHeader(title: "Built-in sizes")
                VStack(spacing: 0) {
                    ForEach(BuiltInPreviewDeviceOption.all) { device in
                        SettingsListRow(
                            title: device.label,
                            meta: device.width.map { "\($0)px" } ?? "Full width"
                        )
                    }
                }
            }

            if !viewModel.previewDevices.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSubsectionHeader(title: "Custom sizes")
                    VStack(spacing: 0) {
                        ForEach(viewModel.previewDevices) { device in
                            SettingsListRow(title: device.label, meta: "\(device.width)px") {
                                Task { await viewModel.removePreviewDevice(id: device.id) }
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                SettingsSubsectionHeader(title: "Add a custom size")
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Name")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.5))
                        SettingsStyledTextField(
                            text: Binding(
                                get: { viewModel.newPreviewLabel },
                                set: { viewModel.newPreviewLabel = $0 }
                            ),
                            placeholder: "Large tablet"
                        )
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Width (px)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.5))
                        SettingsStyledTextField(
                            text: Binding(
                                get: { viewModel.newPreviewWidth },
                                set: { viewModel.newPreviewWidth = $0 }
                            ),
                            placeholder: "1024"
                        )
                        .frame(width: 120)
                    }

                    Button {
                        Task { _ = await viewModel.addPreviewDevice() }
                    } label: {
                        HStack(spacing: 6) {
                            if viewModel.isSavingPreviewDevice {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "plus")
                            }
                            Text("Add size")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(Color.white.opacity(0.88))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSavingPreviewDevice)
                }

                if let previewDeviceError = viewModel.previewDeviceError {
                    Text(previewDeviceError)
                        .font(.system(size: 13))
                        .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                }
            }
        }
    }

    private func credentialBinding(bucket: String, field: String) -> Binding<String> {
        Binding(
            get: { viewModel.credentialBucket(bucket)[field] ?? "" },
            set: { viewModel.updateCredential(bucket: bucket, field: field, value: $0) }
        )
    }

    @MainActor
    private func syncDatabaseAndRefresh() async {
        switch appState.databaseStatus {
        case .bootstrapping:
            viewModel.isLoading = true
        case .failed(let message):
            viewModel.error = message
            viewModel.isLoading = false
            viewModel.setDatabaseURL(nil)
        case .ready(let path):
            viewModel.setDatabaseURL(URL(fileURLWithPath: path))
            await viewModel.refresh()
        }
    }
}

#Preview {
    SettingsPageView()
        .environment(AppState(databaseStatus: .ready(path: "/tmp/preview.db")))
}
