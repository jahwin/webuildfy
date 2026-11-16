import Foundation

struct ProjectAction: Identifiable, Equatable, Sendable {
    let id: Int
    let projectId: Int
    var name: String
    var command: String
    var previewUrl: String?
    var workingDirectory: String?
    var runOnStartup: Bool
    var runOnClose: Bool
    var isLongRunning: Bool
    var sortOrder: Int
    var createdAt: String
    var status: String
    var livePreviewUrl: String?
    var previewReady: Bool

    var isRunning: Bool { status == "running" }

    var effectivePreviewURL: String? {
        if let livePreviewUrl, !livePreviewUrl.isEmpty { return livePreviewUrl }
        if let previewUrl, !previewUrl.isEmpty { return previewUrl }
        return nil
    }
}

struct ProjectActionsCommandResult: Sendable {
    var ok: Bool
    var error: String?
    var actions: [ProjectAction] = []
    var action: ProjectAction?
    var logs: String?
    var logsRunning: Bool = false
    var stoppedCount: Int = 0
    /// Per-action open/close hook failures reported by the actions host.
    var hookFailures: [ProjectActionHookFailure] = []
}

struct ProjectActionHookFailure: Sendable, Equatable {
    let actionId: Int?
    let name: String
    let message: String
}

enum ProjectActionsLaunchError: LocalizedError {
    case hostMissing
    case timedOut
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .hostMissing:
            "The project actions host is missing from this app. Rebuild with apps/macos/scripts/build-app.sh."
        case .timedOut:
            "The project actions host took too long to start."
        case .failed(let message):
            message
        }
    }
}
