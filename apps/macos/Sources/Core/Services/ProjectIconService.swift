import Foundation
import SQLite3

enum ProjectIconService {
    struct ProjectIconState: Sendable {
        let projectId: Int
        let folderPath: String
        let iconPath: String?
        let iconSourcePath: String?
        let iconSourceMtime: Double?
        let iconDeepScanRootMtime: Double?
    }

    struct IconUpdate: Sendable {
        let projectId: Int
        let iconPath: String?
        let iconSourcePath: String?
        let iconSourceMtime: Double?
        let iconDeepScanRootMtime: Double?
    }

    /// Known paths only — safe to run on every projects-page visit.
    static func syncQuick(databaseURL: URL, projects: [ProjectIconState]) throws -> [IconUpdate] {
        try sync(databaseURL: databaseURL, projects: projects, includeDeepScan: false)
    }

    /// Bounded folder scan for projects still missing an icon.
    static func syncDeepScan(databaseURL: URL, projects: [ProjectIconState]) throws -> [IconUpdate] {
        try sync(databaseURL: databaseURL, projects: projects, includeDeepScan: true)
    }

    private static func sync(
        databaseURL: URL,
        projects: [ProjectIconState],
        includeDeepScan: Bool
    ) throws -> [IconUpdate] {
        var updates: [IconUpdate] = []
        updates.reserveCapacity(projects.count)

        var effective = Dictionary(uniqueKeysWithValues: projects.map { ($0.projectId, $0) })

        try ProjectStore.withDatabaseConnection(databaseURL) { database in
            if !includeDeepScan {
                for project in projects {
                    let resolved = resolveIconQuick(for: project)
                    guard hasIconChange(from: project, to: resolved) else { continue }

                    try persistIcon(database: database, projectId: project.projectId, resolved: resolved)
                    let update = IconUpdate(
                        projectId: project.projectId,
                        iconPath: resolved.iconPath,
                        iconSourcePath: resolved.iconSourcePath,
                        iconSourceMtime: resolved.iconSourceMtime,
                        iconDeepScanRootMtime: resolved.iconDeepScanRootMtime ?? project.iconDeepScanRootMtime
                    )
                    updates.append(update)
                    effective[project.projectId] = project.applying(update)
                }
                return
            }

            for project in projects {
                let current = effective[project.projectId] ?? project
                guard needsDeepScan(current) else { continue }

                let rootMtime = ProjectIconDiscovery.modificationTime(for: current.folderPath)
                let resolved = resolveIconDeepScan(for: current, rootMtime: rootMtime)

                guard hasIconChange(from: current, to: resolved)
                    || resolved.iconDeepScanRootMtime != current.iconDeepScanRootMtime
                else { continue }

                try persistIcon(database: database, projectId: current.projectId, resolved: resolved)
                let update = IconUpdate(
                    projectId: current.projectId,
                    iconPath: resolved.iconPath,
                    iconSourcePath: resolved.iconSourcePath,
                    iconSourceMtime: resolved.iconSourceMtime,
                    iconDeepScanRootMtime: resolved.iconDeepScanRootMtime
                )
                updates.append(update)
                effective[current.projectId] = current.applying(update)
            }
        }

        return updates
    }

    private struct ResolvedIcon: Equatable {
        var iconPath: String?
        var iconSourcePath: String?
        var iconSourceMtime: Double?
        var iconDeepScanRootMtime: Double?
    }

    private static func hasIconChange(from previous: ProjectIconState, to resolved: ResolvedIcon) -> Bool {
        resolved.iconPath != previous.iconPath
            || resolved.iconSourcePath != previous.iconSourcePath
            || resolved.iconSourceMtime != previous.iconSourceMtime
    }

    private static func hasValidCachedIcon(_ project: ProjectIconState) -> Bool {
        let fileManager = FileManager.default
        guard let cached = project.iconPath, fileManager.fileExists(atPath: cached) else { return false }
        guard let source = project.iconSourcePath,
              fileManager.fileExists(atPath: source),
              let recordedMtime = project.iconSourceMtime,
              modificationTimesMatch(source, recordedMtime)
        else { return false }
        return true
    }

    private static func needsDeepScan(_ project: ProjectIconState) -> Bool {
        if hasValidCachedIcon(project) { return false }

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: project.folderPath) else { return false }

        guard ProjectIconDiscovery.modificationTime(for: project.folderPath) != nil else {
            return project.iconDeepScanRootMtime == nil
        }

        if let scanned = project.iconDeepScanRootMtime, modificationTimesMatch(project.folderPath, scanned) {
            return false
        }

        return true
    }

    private static func resolveIconQuick(for project: ProjectIconState) -> ResolvedIcon {
        let fileManager = FileManager.default

        if hasValidCachedIcon(project) {
            return ResolvedIcon(
                iconPath: project.iconPath,
                iconSourcePath: project.iconSourcePath,
                iconSourceMtime: project.iconSourceMtime,
                iconDeepScanRootMtime: project.iconDeepScanRootMtime
            )
        }

        if let source = project.iconSourcePath,
           fileManager.fileExists(atPath: source),
           let sourceMtime = ProjectIconDiscovery.modificationTime(for: source),
           project.iconSourceMtime == sourceMtime,
           let cached = project.iconPath,
           fileManager.fileExists(atPath: cached) {
            return ResolvedIcon(
                iconPath: cached,
                iconSourcePath: source,
                iconSourceMtime: sourceMtime,
                iconDeepScanRootMtime: project.iconDeepScanRootMtime
            )
        }

        guard fileManager.fileExists(atPath: project.folderPath) else {
            ProjectIconStorage.removeProjectDirectory(projectId: project.projectId)
            return ResolvedIcon(
                iconPath: nil,
                iconSourcePath: nil,
                iconSourceMtime: nil,
                iconDeepScanRootMtime: project.iconDeepScanRootMtime
            )
        }

        guard let discovered = ProjectIconDiscovery.discoverSourcePath(in: project.folderPath),
              let sourceMtime = ProjectIconDiscovery.modificationTime(for: discovered)
        else {
            if project.iconPath != nil || project.iconSourcePath != nil {
                ProjectIconStorage.removeProjectDirectory(projectId: project.projectId)
            }
            return ResolvedIcon(
                iconPath: nil,
                iconSourcePath: nil,
                iconSourceMtime: nil,
                iconDeepScanRootMtime: project.iconDeepScanRootMtime
            )
        }

        return cacheDiscoveredIcon(
            projectId: project.projectId,
            discovered: discovered,
            sourceMtime: sourceMtime,
            existing: project
        )
    }

    private static func resolveIconDeepScan(for project: ProjectIconState, rootMtime: Double?) -> ResolvedIcon {
        let scanMarker = rootMtime ?? project.iconDeepScanRootMtime

        guard let discovered = ProjectIconDiscovery.discoverSourcePathDeepScan(in: project.folderPath),
              let sourceMtime = ProjectIconDiscovery.modificationTime(for: discovered)
        else {
            return ResolvedIcon(
                iconPath: project.iconPath,
                iconSourcePath: project.iconSourcePath,
                iconSourceMtime: project.iconSourceMtime,
                iconDeepScanRootMtime: scanMarker
            )
        }

        var resolved = cacheDiscoveredIcon(
            projectId: project.projectId,
            discovered: discovered,
            sourceMtime: sourceMtime,
            existing: project
        )
        resolved.iconDeepScanRootMtime = scanMarker
        return resolved
    }

    private static func cacheDiscoveredIcon(
        projectId: Int,
        discovered: String,
        sourceMtime: Double,
        existing: ProjectIconState
    ) -> ResolvedIcon {
        if existing.iconSourcePath == discovered,
           existing.iconSourceMtime == sourceMtime,
           let cached = existing.iconPath,
           FileManager.default.fileExists(atPath: cached) {
            return ResolvedIcon(
                iconPath: cached,
                iconSourcePath: discovered,
                iconSourceMtime: sourceMtime,
                iconDeepScanRootMtime: existing.iconDeepScanRootMtime
            )
        }

        do {
            if let cached = try ProjectIconStorage.copyIcon(projectId: projectId, sourcePath: discovered) {
                return ResolvedIcon(
                    iconPath: cached,
                    iconSourcePath: discovered,
                    iconSourceMtime: sourceMtime,
                    iconDeepScanRootMtime: existing.iconDeepScanRootMtime
                )
            }
        } catch {
            // Fall back to letter emblem if copy fails.
        }

        ProjectIconStorage.removeProjectDirectory(projectId: projectId)
        return ResolvedIcon(
            iconPath: nil,
            iconSourcePath: nil,
            iconSourceMtime: nil,
            iconDeepScanRootMtime: existing.iconDeepScanRootMtime
        )
    }

    private static func modificationTimesMatch(_ path: String, _ recorded: Double) -> Bool {
        guard let current = ProjectIconDiscovery.modificationTime(for: path) else { return false }
        return abs(current - recorded) < 0.001
    }

    private static func persistIcon(
        database: OpaquePointer,
        projectId: Int,
        resolved: ResolvedIcon
    ) throws {
        var statement: OpaquePointer?
        let sql = """
        UPDATE projects
        SET icon_path = ?, icon_source_path = ?, icon_source_mtime = ?, icon_deep_scan_root_mtime = ?
        WHERE id = ?;
        """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
        defer { sqlite3_finalize(statement) }

        SQLiteHelpers.bindText(statement, index: 1, value: resolved.iconPath)
        SQLiteHelpers.bindText(statement, index: 2, value: resolved.iconSourcePath)
        if let iconSourceMtime = resolved.iconSourceMtime {
            sqlite3_bind_double(statement, 3, iconSourceMtime)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        if let scanMtime = resolved.iconDeepScanRootMtime {
            sqlite3_bind_double(statement, 4, scanMtime)
        } else {
            sqlite3_bind_null(statement, 4)
        }
        sqlite3_bind_int64(statement, 5, Int64(projectId))

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProjectStoreError.queryFailed(SQLiteHelpers.message(for: database))
        }
    }
}

private extension ProjectIconService.ProjectIconState {
    func applying(_ update: ProjectIconService.IconUpdate) -> ProjectIconService.ProjectIconState {
        ProjectIconService.ProjectIconState(
            projectId: projectId,
            folderPath: folderPath,
            iconPath: update.iconPath,
            iconSourcePath: update.iconSourcePath,
            iconSourceMtime: update.iconSourceMtime,
            iconDeepScanRootMtime: update.iconDeepScanRootMtime
        )
    }
}
