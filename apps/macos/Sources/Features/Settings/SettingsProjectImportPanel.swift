import SwiftUI

struct SettingsProjectImportPanel: View {
    let databaseURL: URL
    let importId: String
    let summary: ProjectImportSummary
    let onClose: () -> Void
    let onCompleted: (ProjectImportApplyResult) -> Void

    @State private var folderMappings: [String: [String]]
    @State private var skipExisting = true
    @State private var restoreWebuildfyData = true
    @State private var isApplying = false
    @State private var error: String?

    init(
        databaseURL: URL,
        importId: String,
        summary: ProjectImportSummary,
        onClose: @escaping () -> Void,
        onCompleted: @escaping (ProjectImportApplyResult) -> Void
    ) {
        self.databaseURL = databaseURL
        self.importId = importId
        self.summary = summary
        self.onClose = onClose
        self.onCompleted = onCompleted

        var initial: [String: [String]] = [:]
        for project in summary.projects {
            initial[project.exportKey] = project.folders.map { folder in
                folder.pathExists ? folder.originalPath : ""
            }
        }
        _folderMappings = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import projects")
                        .font(.system(size: 15, weight: .semibold))
                    Text("\(summary.projectCount) projects · \(summary.spaceCount) spaces")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                Spacer()
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.plain)
            }

            if let error {
                SettingsAlertBanner(message: error, isError: true)
            }

            Toggle("Skip projects whose main folder is already registered", isOn: $skipExisting)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
            Toggle("Restore `.webuildfy` plan and agent data when included", isOn: $restoreWebuildfyData)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(summary.projects) { project in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(project.name)
                                    .font(.system(size: 13, weight: .semibold))
                                if project.hasWebuildfyData {
                                    Text("Includes .webuildfy")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(StarterTheme.violet.opacity(0.18)))
                                }
                            }
                            ForEach(Array(project.folders.enumerated()), id: \.offset) { index, folder in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(folder.name)
                                            .font(.system(size: 12))
                                        Text(folderMappings[project.exportKey, default: []].indices.contains(index)
                                            ? folderMappings[project.exportKey]?[index] ?? folder.originalPath
                                            : folder.originalPath)
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.white.opacity(0.42))
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    if !folder.pathExists {
                                        Button("Choose folder") {
                                            chooseFolder(exportKey: project.exportKey, index: index, defaultPath: folder.originalPath)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 12, weight: .semibold))
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.white.opacity(0.03))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.08)))
                        }
                    }
                }
            }
            .frame(maxHeight: 280)

            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(.plain)
                Button {
                    Task { await apply() }
                } label: {
                    HStack(spacing: 6) {
                        if isApplying { ProgressView().controlSize(.small) }
                        Text("Import projects")
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(StarterTheme.violet.opacity(0.88)))
                .disabled(isApplying)
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white.opacity(0.02))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.1)))
        }
        .onDisappear {
            ProjectExportImportService.cancelImport(importId: importId)
        }
    }

    private func cancel() {
        ProjectExportImportService.cancelImport(importId: importId)
        onClose()
    }

    private func chooseFolder(exportKey: String, index: Int, defaultPath: String) {
        guard let picked = ProjectExportImportService.pickImportFolder(defaultPath: defaultPath) else { return }
        var rows = folderMappings[exportKey] ?? []
        if rows.count <= index {
            rows += Array(repeating: "", count: index - rows.count + 1)
        }
        rows[index] = picked.path
        folderMappings[exportKey] = rows
    }

    @MainActor
    private func apply() async {
        isApplying = true
        error = nil
        do {
            let result = try ProjectExportImportService.applyImport(
                databaseURL: databaseURL,
                importId: importId,
                folderMappings: folderMappings,
                skipExisting: skipExisting,
                restoreWebuildfyData: restoreWebuildfyData
            )
            onCompleted(result)
        } catch {
            self.error = error.localizedDescription
        }
        isApplying = false
    }
}
