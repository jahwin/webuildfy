import Foundation

struct ProjectWorkspaceMember: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    let path: String
    let createdAt: String

    var pathExists: Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

struct ProjectWorkspace: Equatable, Sendable {
    let id: Int
    let name: String?
    let projects: [ProjectWorkspaceMember]

    var projectCount: Int { projects.count }
    var isWorkspace: Bool { projects.count >= 2 }
}

struct ProjectGitSummary: Equatable, Sendable {
    let isRepo: Bool
    let branch: String?
    let changeCount: Int
    let hasChanges: Bool
}

struct ProjectSummary: Equatable, Sendable {
    let projectId: Int
    let noteCount: Int
    let latestNoteTitle: String?
    let actionCount: Int
    let git: ProjectGitSummary?
}

struct Project: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    let displayName: String?
    let path: String
    let spaceId: Int?
    let workspaceId: Int?
    let projectType: String?
    let isPinned: Bool
    let createdAt: String
    let lastOpenedAt: String?
    let lastActivityAt: String?
    let downloadFolderPaths: [String]
    let iconPath: String?
    let iconSourcePath: String?
    let iconSourceMtime: Double?
    let iconDeepScanRootMtime: Double?
    let workspace: ProjectWorkspace?

    var emblemImagePath: String? {
        guard let iconPath, FileManager.default.fileExists(atPath: iconPath) else { return nil }
        return iconPath
    }

    var pathExists: Bool {
        FileManager.default.fileExists(atPath: path)
    }

    var isWorkspace: Bool {
        workspace?.isWorkspace ?? false
    }

    func applyingIconUpdate(_ update: ProjectIconService.IconUpdate) -> Project {
        Project(
            id: id,
            name: name,
            displayName: displayName,
            path: path,
            spaceId: spaceId,
            workspaceId: workspaceId,
            projectType: projectType,
            isPinned: isPinned,
            createdAt: createdAt,
            lastOpenedAt: lastOpenedAt,
            lastActivityAt: lastActivityAt,
            downloadFolderPaths: downloadFolderPaths,
            iconPath: update.iconPath,
            iconSourcePath: update.iconSourcePath,
            iconSourceMtime: update.iconSourceMtime,
            iconDeepScanRootMtime: update.iconDeepScanRootMtime,
            workspace: workspace
        )
    }
}
