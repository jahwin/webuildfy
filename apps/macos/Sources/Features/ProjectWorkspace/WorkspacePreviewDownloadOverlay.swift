import AppKit
import SwiftUI

struct WorkspacePreviewDownloadPrompt: Identifiable, Equatable {
    let id = UUID()
    let suggestedFilename: String
}

struct WorkspacePreviewDownloadOverlay: View {
    let prompt: WorkspacePreviewDownloadPrompt
    let downloadFolderPaths: [String]
    let onSaveToFolder: (String, String) -> Void
    let onChooseOtherLocation: (String) -> Void
    let onSendToCodingAgent: (String) -> Void
    let onCancel: () -> Void

    @State private var editedFilename = ""
    @State private var filenameError: String?
    @FocusState private var isFilenameFocused: Bool

    private var resolvedFilename: String? {
        WorkspacePreviewDownloadDestination.sanitizedFilename(
            editedFilename,
            fallback: prompt.suggestedFilename
        )
    }

    private var canSave: Bool {
        resolvedFilename != nil
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture(perform: onCancel)

            downloadCard
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand(perform: onCancel)
        .onAppear {
            editedFilename = prompt.suggestedFilename
            filenameError = nil
            isFilenameFocused = true
        }
        .onChange(of: prompt.id) { _, _ in
            editedFilename = prompt.suggestedFilename
            filenameError = nil
            isFilenameFocused = true
        }
    }

    private var downloadCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            content
            footer
        }
        .frame(width: 440)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.45), radius: 28, y: 12)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(StarterTheme.purpleSoft)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("PREVIEW DOWNLOAD")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(0.45))
                Text("Save downloaded file")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
            }

            Spacer(minLength: 8)

            DownloadOverlayIconButton(systemImage: "xmark", help: "Cancel download") {
                onCancel()
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            filenameRow

            if downloadFolderPaths.isEmpty {
                emptyFoldersHint
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Project download folders")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.55))

                    VStack(spacing: 6) {
                        ForEach(downloadFolderPaths, id: \.self) { path in
                            folderButton(path: path)
                        }
                    }
                }
            }

            codingAgentSection
        }
        .padding(16)
    }

    private var codingAgentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Or attach it")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))

            Button {
                guard let filename = validateFilenameForSave() else { return }
                onSendToCodingAgent(filename)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(StarterTheme.purpleSoft)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Coding agent")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                        Text("Attach it to the next coding task")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.42))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.35))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(StarterTheme.violet.opacity(0.12))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(StarterTheme.purpleSoft.opacity(0.28), lineWidth: 1)
                }
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.45)
            .help("Attach this download to the coding agent")
        }
    }

    private var filenameRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("File name")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))

            HStack(spacing: 8) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(StarterTheme.violet.opacity(0.85))

                TextField("File name", text: $editedFilename)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .focused($isFilenameFocused)
                    .onSubmit { attemptSaveToFirstFolder() }
                    .onChange(of: editedFilename) { _, _ in
                        filenameError = nil
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        filenameError != nil
                            ? StarterTheme.errorBorder
                            : Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(isFilenameFocused ? 0.75 : 0.25),
                        lineWidth: 1
                    )
            }

            if let filenameError {
                Text(filenameError)
                    .font(.system(size: 11))
                    .foregroundStyle(StarterTheme.errorText)
            }
        }
    }

    private func attemptSaveToFirstFolder() {
        guard let filename = validateFilenameForSave() else { return }
        if let path = downloadFolderPaths.first {
            onSaveToFolder(path, filename)
        } else {
            onChooseOtherLocation(filename)
        }
    }

    private func validateFilenameForSave() -> String? {
        if let resolved = resolvedFilename {
            return resolved
        }
        filenameError = "Enter a valid file name."
        return nil
    }

    private var emptyFoldersHint: some View {
        Text("Add download folders in project settings to save files inside this project with one click.")
            .font(.system(size: 12))
            .foregroundStyle(Color.white.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func folderButton(path: String) -> some View {
        let folderURL = URL(fileURLWithPath: path)
        return Button {
            guard let filename = validateFilenameForSave() else { return }
            onSaveToFolder(path, filename)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(StarterTheme.purpleSoft)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(folderURL.lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Text(path)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.35))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.035))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(!canSave)
        .opacity(canSave ? 1 : 0.45)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Cancel", action: onCancel)
                .buttonStyle(DownloadOverlaySecondaryButtonStyle())

            Button {
                guard let filename = validateFilenameForSave() else { return }
                onChooseOtherLocation(filename)
            } label: {
                Label("Choose other location…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(DownloadOverlayPrimaryButtonStyle())
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.55)
        }
        .padding(16)
        .background(Color.black.opacity(0.18))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }
}

private struct DownloadOverlayIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .frame(width: 32, height: 32)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
        .help(help)
    }
}

private struct DownloadOverlayPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.95))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 34)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [StarterTheme.violet, StarterTheme.indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .opacity(configuration.isPressed ? 0.82 : 1)
            }
            .workspaceButtonFeedback(isPressed: configuration.isPressed, cornerRadius: 9)
    }
}

private struct DownloadOverlaySecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.72))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 34)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.06 : 0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
            .workspaceButtonFeedback(isPressed: configuration.isPressed, cornerRadius: 9)
    }
}

enum WorkspacePreviewDownloadDestination {
    static func sanitizedFilename(_ raw: String, fallback: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? fallback.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        let lastComponent = (candidate as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lastComponent.isEmpty, lastComponent != ".", lastComponent != ".." else { return nil }
        return lastComponent
    }

    static func uniqueFileURL(
        inDirectory directoryPath: String,
        filename: String,
        reservedPaths: Set<String> = []
    ) -> URL {
        let directory = URL(fileURLWithPath: directoryPath, isDirectory: true)
        let sanitized = sanitizedFilename(filename, fallback: "download") ?? "download"
        let base = (sanitized as NSString).deletingPathExtension
        let ext = (sanitized as NSString).pathExtension
        var counter = 0
        while true {
            let nextName: String
            if counter == 0 {
                nextName = sanitized
            } else if ext.isEmpty {
                nextName = "\(base) (\(counter))"
            } else {
                nextName = "\(base) (\(counter)).\(ext)"
            }
            let candidate = directory.appendingPathComponent(nextName)
            if !FileManager.default.fileExists(atPath: candidate.path), !reservedPaths.contains(candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    @MainActor
    static func pickOtherLocation(suggestedFilename: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Save download"
        panel.nameFieldStringValue = suggestedFilename
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }
}
