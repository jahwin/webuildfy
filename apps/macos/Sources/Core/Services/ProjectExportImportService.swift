import AppKit
import Foundation
import SQLite3
import UniformTypeIdentifiers

struct ProjectImportFolderSummary: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let originalPath: String
    let pathExists: Bool
}

struct ProjectImportProjectSummary: Identifiable, Equatable {
    let exportKey: String
    let name: String
    let folders: [ProjectImportFolderSummary]
    let hasWebuildfyData: Bool

    var id: String { exportKey }
}

struct ProjectImportSummary: Equatable {
    let exportedAt: String?
    let projectCount: Int
    let spaceCount: Int
    let projects: [ProjectImportProjectSummary]
}

struct ProjectImportPrepareResult {
    let importId: String
    let summary: ProjectImportSummary
}

struct ProjectImportApplyResult {
    struct Row: Equatable {
        let name: String
        let detail: String
    }

    let imported: [Row]
    let skipped: [Row]
    let errors: [Row]
}

@MainActor
enum ProjectExportImportService {
    private struct PendingImport {
        let stagingDirectory: URL
        let manifest: ProjectExportManifest
    }

    private static var pendingImports: [String: PendingImport] = [:]

    static func exportAllProjects(
        databaseURL: URL,
        destinationURL: URL,
        includeSpaceImages: Bool = true,
        includeWebuildfyData: Bool = true
    ) throws -> (projectCount: Int, spaceCount: Int) {
        let build = try buildManifest(
            databaseURL: databaseURL,
            includeSpaceImages: includeSpaceImages
        )
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        defer { try? FileManager.default.removeItem(at: staging) }

        let manifestURL = staging.appendingPathComponent(ProjectExportFormat.manifestFilename)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(build.manifest).write(to: manifestURL)

        for image in build.spaceImages {
            let destination = staging.appendingPathComponent(image.relativePath)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: image.sourceURL, to: destination)
        }

        var manifest = build.manifest
        if includeWebuildfyData {
            var updatedProjects = manifest.projects
            for index in updatedProjects.indices {
                guard let primaryPath = updatedProjects[index].folders.first?.path else { continue }
                let copied = try ProjectExportArchive.copyWebuildfyFolder(
                    from: URL(fileURLWithPath: primaryPath),
                    to: staging.appendingPathComponent("projects/\(updatedProjects[index].exportKey)/webuildfy", isDirectory: true)
                )
                let current = updatedProjects[index]
                updatedProjects[index] = ProjectExportManifest.Project(
                    exportKey: current.exportKey,
                    name: current.name,
                    displayName: current.displayName,
                    workspaceName: current.workspaceName,
                    isPinned: current.isPinned,
                    projectType: current.projectType,
                    createdAt: current.createdAt,
                    lastOpenedAt: current.lastOpenedAt,
                    lastActivityAt: current.lastActivityAt,
                    downloadFolderPaths: current.downloadFolderPaths,
                    spaceExportKey: current.spaceExportKey,
                    folders: current.folders,
                    actions: current.actions,
                    notes: current.notes,
                    skills: current.skills,
                    previewBookmarks: current.previewBookmarks,
                    previewSession: current.previewSession,
                    hasWebuildfyData: copied
                )
            }
            manifest = ProjectExportManifest(
                formatVersion: manifest.formatVersion,
                exportedAt: manifest.exportedAt,
                app: manifest.app,
                spaces: manifest.spaces,
                projects: updatedProjects
            )
            try encoder.encode(manifest).write(to: manifestURL)
        }

        try ProjectExportArchive.createZip(from: staging, destinationZip: destinationURL)
        return (manifest.projects.count, manifest.spaces?.count ?? 0)
    }

    static func prepareImport(from archiveURL: URL) throws -> ProjectImportPrepareResult {
        let importId = UUID().uuidString
        let importsRoot = importsRootDirectory()
        let staging = importsRoot.appendingPathComponent(importId, isDirectory: true)
        if FileManager.default.fileExists(atPath: staging.path) {
            try FileManager.default.removeItem(at: staging)
        }
        try ProjectExportArchive.extractZip(archiveURL, to: staging)
        let manifest = try ProjectExportArchive.readManifest(from: staging)
        try validate(manifest)
        pendingImports[importId] = PendingImport(stagingDirectory: staging, manifest: manifest)
        return ProjectImportPrepareResult(importId: importId, summary: summarize(manifest, stagingDirectory: staging))
    }

    static func cancelImport(importId: String) {
        guard let pending = pendingImports.removeValue(forKey: importId) else { return }
        try? FileManager.default.removeItem(at: pending.stagingDirectory)
    }

    static func applyImport(
        databaseURL: URL,
        importId: String,
        folderMappings: [String: [String]],
        skipExisting: Bool = true,
        restoreWebuildfyData: Bool = true
    ) throws -> ProjectImportApplyResult {
        guard let pending = pendingImports.removeValue(forKey: importId) else {
            throw ProjectExportImportError.expiredImport
        }

        defer { try? FileManager.default.removeItem(at: pending.stagingDirectory) }

        var imported: [ProjectImportApplyResult.Row] = []
        var skipped: [ProjectImportApplyResult.Row] = []
        var errors: [ProjectImportApplyResult.Row] = []

        for project in pending.manifest.projects {
            do {
                let resolved = try resolveFolders(project: project, folderMappings: folderMappings)
                if try projectExists(at: resolved[0].path, databaseURL: databaseURL), skipExisting {
                    skipped.append(.init(name: displayName(for: project), detail: "Folder already registered."))
                    continue
                }
                if try projectExists(at: resolved[0].path, databaseURL: databaseURL), !skipExisting {
                    throw ProjectExportImportError.validation("A project with this folder already exists.")
                }

                var created = try ProjectStore.create(
                    databaseURL: databaseURL,
                    name: project.folders.first?.name ?? project.name,
                    path: resolved[0].path,
                    spaceId: nil
                )

                for folder in resolved.dropFirst() {
                    created = try ProjectStore.addFolderToWorkspace(
                        databaseURL: databaseURL,
                        projectId: ProjectDisplayLogic.primaryProjectId(for: created),
                        folderName: folder.name,
                        folderPath: folder.path
                    )
                }

                let primaryId = ProjectDisplayLogic.primaryProjectId(for: created)
                if let label = project.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                    created = try ProjectStore.updateDisplayName(databaseURL: databaseURL, projectId: primaryId, displayName: label)
                } else if resolved.count == 1,
                          let workspaceLabel = project.workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !workspaceLabel.isEmpty {
                    created = try ProjectStore.updateDisplayName(databaseURL: databaseURL, projectId: primaryId, displayName: workspaceLabel)
                }

                if project.isPinned == true {
                    try ProjectStore.updatePinned(databaseURL: databaseURL, projectId: primaryId, isPinned: true)
                }

                if let workspaceName = project.workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !workspaceName.isEmpty,
                   let workspaceId = created.workspaceId {
                    created = try ProjectStore.updateWorkspaceName(databaseURL: databaseURL, workspaceId: workspaceId, name: workspaceName)
                }

                if let spaceId = try resolveSpaceId(
                    manifest: pending.manifest,
                    spaceExportKey: project.spaceExportKey,
                    stagingDirectory: pending.stagingDirectory,
                    databaseURL: databaseURL
                ) {
                    try SpaceStore.assignProject(databaseURL: databaseURL, projectId: primaryId, spaceId: spaceId)
                }

                try importRelatedRecords(databaseURL: databaseURL, projectId: primaryId, project: project)

                if restoreWebuildfyData, project.hasWebuildfyData == true {
                    try ProjectExportArchive.restoreWebuildfyFolder(
                        from: pending.stagingDirectory.appendingPathComponent("projects/\(project.exportKey)", isDirectory: true),
                        to: URL(fileURLWithPath: resolved[0].path, isDirectory: true)
                    )
                }

                imported.append(.init(name: displayName(for: project), detail: "Added to library."))
            } catch {
                errors.append(.init(name: displayName(for: project), detail: error.localizedDescription))
            }
        }

        return ProjectImportApplyResult(imported: imported, skipped: skipped, errors: errors)
    }

    static func pickExportDestination() -> URL? {
        let panel = NSSavePanel()
        panel.title = "Export WeBuildfy projects"
        panel.nameFieldStringValue = defaultExportFilename()
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    static func pickImportArchive() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Import WeBuildfy projects"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    static func pickImportFolder(defaultPath: String?) -> (name: String, path: String)? {
        let panel = NSOpenPanel()
        panel.title = "Select project folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let defaultPath, !defaultPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: defaultPath)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.lastPathComponent, url.path)
    }

    private static func defaultExportFilename() -> String {
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(10)
        return "webuildfy-projects-\(stamp).\(ProjectExportFormat.fileExtension)"
    }

    private static func importsRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent(AppConfiguration.bundleIdentifier, isDirectory: true)
        return base.appendingPathComponent("project-imports", isDirectory: true)
    }

    private struct BuiltManifest {
        let manifest: ProjectExportManifest
        let spaceImages: [(relativePath: String, sourceURL: URL)]
    }

    private static func buildManifest(databaseURL: URL, includeSpaceImages: Bool) throws -> BuiltManifest {
        let allProjects = try ProjectStore.fetchAll(databaseURL: databaseURL)
        let allSpaces = try SpaceStore.fetchAll(databaseURL: databaseURL)
        var spaceExportKeys: [Int: String] = [:]
        var spaceImages: [(String, URL)] = []

        let spaces: [ProjectExportManifest.Space] = allSpaces.map { space in
            let exportKey = "space-\(UUID().uuidString)"
            spaceExportKeys[space.id] = exportKey
            var imageFile: String?
            if includeSpaceImages, let imagePath = space.imagePath, FileManager.default.fileExists(atPath: imagePath) {
                let filename = (imagePath as NSString).lastPathComponent
                imageFile = "spaces/\(exportKey)/\(filename)"
                spaceImages.append((imageFile!, URL(fileURLWithPath: imagePath)))
            }
            return ProjectExportManifest.Space(
                exportKey: exportKey,
                name: space.name,
                imageFile: imageFile,
                createdAt: space.createdAt,
                updatedAt: space.updatedAt
            )
        }

        let displayProjects = ProjectDisplayLogic.displayProjects(allProjects)
        var exportedProjects: [ProjectExportManifest.Project] = []

        for project in displayProjects {
            let exportKey = "project-\(UUID().uuidString)"
            let primaryId = ProjectDisplayLogic.primaryProjectId(for: project)
            let folders: [ProjectExportManifest.Folder]
            if project.isWorkspace, let members = project.workspace?.projects {
                folders = members.map { .init(name: $0.name, path: $0.path) }
            } else {
                folders = [.init(name: project.name, path: project.path)]
            }

            let actions = try fetchActions(databaseURL: databaseURL, projectId: primaryId)
            let notes = try ProjectNoteStore.fetch(databaseURL: databaseURL, projectId: primaryId)
            let skills = try ProjectSkillStore.fetch(databaseURL: databaseURL, projectId: primaryId)
            let bookmarks = try PreviewBookmarkStore.fetch(databaseURL: databaseURL, projectId: primaryId)

            exportedProjects.append(
                ProjectExportManifest.Project(
                    exportKey: exportKey,
                    name: project.name,
                    displayName: project.displayName,
                    workspaceName: project.workspace?.name,
                    isPinned: project.isPinned,
                    projectType: project.projectType,
                    createdAt: project.createdAt,
                    lastOpenedAt: project.lastOpenedAt,
                    lastActivityAt: project.lastActivityAt,
                    downloadFolderPaths: project.downloadFolderPaths,
                    spaceExportKey: project.spaceId.flatMap { spaceExportKeys[$0] },
                    folders: folders,
                    actions: actions,
                    notes: notes.map { .init(title: $0.title, content: $0.content) },
                    skills: skills.map { .init(name: $0.name, description: $0.description, content: $0.content) },
                    previewBookmarks: bookmarks.map { .init(url: $0.url, label: $0.label, sortOrder: $0.sortOrder) },
                    previewSession: PreviewSessionStore.exportDictionary(projectId: primaryId),
                    hasWebuildfyData: folders.contains { FileManager.default.fileExists(atPath: ($0.path as NSString).appendingPathComponent(".webuildfy")) }
                )
            )
        }

        let manifest = ProjectExportManifest(
            formatVersion: ProjectExportFormat.version,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            app: "webuildfy-macos",
            spaces: spaces,
            projects: exportedProjects
        )
        return BuiltManifest(manifest: manifest, spaceImages: spaceImages)
    }

    private static func fetchActions(databaseURL: URL, projectId: Int) throws -> [ProjectExportManifest.Action] {
        try ProjectStore.withDatabaseConnection(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = """
            SELECT name, command, preview_url, working_directory, run_on_startup, run_on_close, is_long_running, sort_order
            FROM project_actions
            WHERE project_id = ?
            ORDER BY sort_order ASC, id ASC;
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(projectId))

            var rows: [ProjectExportManifest.Action] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                rows.append(
                    ProjectExportManifest.Action(
                        name: SQLiteHelpers.stringColumn(statement, index: 0) ?? "",
                        command: SQLiteHelpers.stringColumn(statement, index: 1) ?? "",
                        previewUrl: SQLiteHelpers.stringColumn(statement, index: 2),
                        workingDirectory: SQLiteHelpers.stringColumn(statement, index: 3),
                        runOnStartup: sqlite3_column_int(statement, 4) == 1,
                        runOnClose: sqlite3_column_int(statement, 5) == 1,
                        isLongRunning: sqlite3_column_int(statement, 6) == 1,
                        sortOrder: Int(sqlite3_column_int64(statement, 7))
                    )
                )
            }
            return rows
        }
    }

    private static func validate(_ manifest: ProjectExportManifest) throws {
        guard manifest.formatVersion == ProjectExportFormat.version else {
            throw ProjectExportImportError.validation("Unsupported export version.")
        }
    }

    private static func summarize(_ manifest: ProjectExportManifest, stagingDirectory: URL) -> ProjectImportSummary {
        ProjectImportSummary(
            exportedAt: manifest.exportedAt,
            projectCount: manifest.projects.count,
            spaceCount: manifest.spaces?.count ?? 0,
            projects: manifest.projects.map { project in
                ProjectImportProjectSummary(
                    exportKey: project.exportKey,
                    name: displayName(for: project),
                    folders: project.folders.map { folder in
                        ProjectImportFolderSummary(
                            name: folder.name,
                            originalPath: folder.path,
                            pathExists: FileManager.default.fileExists(atPath: folder.path)
                        )
                    },
                    hasWebuildfyData: project.hasWebuildfyData == true
                        && FileManager.default.fileExists(
                            atPath: stagingDirectory
                                .appendingPathComponent("projects/\(project.exportKey)/webuildfy").path
                        )
                )
            }
        )
    }

    private static func displayName(for project: ProjectExportManifest.Project) -> String {
        if let display = project.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !display.isEmpty {
            return display
        }
        if let workspace = project.workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !workspace.isEmpty {
            return workspace
        }
        return project.name
    }

    private struct ResolvedFolder {
        let name: String
        let path: String
    }

    private static func resolveFolders(
        project: ProjectExportManifest.Project,
        folderMappings: [String: [String]]
    ) throws -> [ResolvedFolder] {
        let mapping = folderMappings[project.exportKey] ?? []
        return try project.folders.enumerated().map { index, folder in
            let mapped = mapping.indices.contains(index) ? mapping[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let path = mapped.isEmpty ? folder.path : mapped
            guard !path.isEmpty else {
                throw ProjectExportImportError.validation("Every project folder needs a path on this Mac.")
            }
            guard FileManager.default.fileExists(atPath: path) else {
                throw ProjectExportImportError.validation("Selected folder does not exist.")
            }
            return ResolvedFolder(name: folder.name, path: path)
        }
    }

    private static func projectExists(at path: String, databaseURL: URL) throws -> Bool {
        let projects = try ProjectStore.fetchAll(databaseURL: databaseURL)
        return projects.contains { $0.path == path }
    }

    private static func resolveSpaceId(
        manifest: ProjectExportManifest,
        spaceExportKey: String?,
        stagingDirectory: URL,
        databaseURL: URL
    ) throws -> Int? {
        guard let spaceExportKey,
              let exportedSpace = manifest.spaces?.first(where: { $0.exportKey == spaceExportKey }) else {
            return nil
        }

        let desiredName = exportedSpace.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = try SpaceStore.fetchAll(databaseURL: databaseURL)
            .first(where: { $0.name.compare(desiredName, options: .caseInsensitive) == .orderedSame }) {
            return existing.id
        }

        var imagePath: String?
        if let imageFile = exportedSpace.imageFile {
            let source = stagingDirectory.appendingPathComponent(imageFile)
            if FileManager.default.fileExists(atPath: source.path) {
                imagePath = source.path
            }
        }

        let created = try SpaceStore.create(databaseURL: databaseURL, name: desiredName, imagePath: imagePath)
        return created.id
    }

    private static func importRelatedRecords(
        databaseURL: URL,
        projectId: Int,
        project: ProjectExportManifest.Project
    ) throws {
        for action in project.actions ?? [] {
            try insertAction(databaseURL: databaseURL, projectId: projectId, action: action)
        }
        for note in project.notes ?? [] {
            try ProjectNoteStore.create(databaseURL: databaseURL, projectId: projectId, title: note.title, content: note.content)
        }
        for skill in project.skills ?? [] {
            _ = try ProjectSkillStore.create(
                databaseURL: databaseURL,
                projectId: projectId,
                name: skill.name,
                description: skill.description ?? "",
                content: skill.content
            )
        }
        for bookmark in project.previewBookmarks ?? [] {
            _ = try PreviewBookmarkStore.create(
                databaseURL: databaseURL,
                projectId: projectId,
                url: bookmark.url,
                label: bookmark.label
            )
        }
        PreviewSessionStore.importFromExport(project.previewSession, projectId: projectId)
    }

    private static func insertAction(
        databaseURL: URL,
        projectId: Int,
        action: ProjectExportManifest.Action
    ) throws {
        try ProjectStore.withDatabaseConnection(databaseURL) { database in
            var statement: OpaquePointer?
            let sql = """
            INSERT INTO project_actions (
                project_id, name, command, preview_url, working_directory,
                run_on_startup, run_on_close, is_long_running, sort_order
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(projectId))
            SQLiteHelpers.bindText(statement, index: 2, value: action.name)
            SQLiteHelpers.bindText(statement, index: 3, value: action.command)
            SQLiteHelpers.bindText(statement, index: 4, value: action.previewUrl)
            SQLiteHelpers.bindText(statement, index: 5, value: action.workingDirectory)
            sqlite3_bind_int(statement, 6, action.runOnStartup == true ? 1 : 0)
            sqlite3_bind_int(statement, 7, action.runOnClose == true ? 1 : 0)
            sqlite3_bind_int(statement, 8, action.isLongRunning == false ? 0 : 1)
            sqlite3_bind_int64(statement, 9, Int64(action.sortOrder ?? 0))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
            }
        }
    }
}
