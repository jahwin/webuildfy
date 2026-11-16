import AppKit
import Observation

struct WorkspaceEditorPosition: Equatable {
    var selection = NSRange(location: 0, length: 0)
    var scrollOrigin: NSPoint = .zero
}

struct WorkspaceEditorVisit: Equatable {
    var path: String
    var position: WorkspaceEditorPosition
}

struct WorkspaceEditorReveal {
    var id = UUID()
    var path: String
    var position: WorkspaceEditorPosition
    var restoreScroll: Bool
    var animateChanges = false
    var agentChanges: [WorkspaceEditorTextChange] = []
}

struct WorkspaceNavigationHistory {
    private(set) var back: [WorkspaceEditorVisit] = []
    private(set) var forward: [WorkspaceEditorVisit] = []

    mutating func record(_ origin: WorkspaceEditorVisit) {
        back.append(origin)
        if back.count > 100 { back.removeFirst() }
        forward.removeAll()
    }

    mutating func goBack(from origin: WorkspaceEditorVisit) {
        guard !back.isEmpty else { return }
        back.removeLast()
        forward.append(origin)
    }

    mutating func goForward(from origin: WorkspaceEditorVisit) {
        guard !forward.isEmpty else { return }
        forward.removeLast()
        back.append(origin)
    }

    mutating func updatePaths(_ transform: (String) -> String?) {
        back = back.compactMap { visit in
            transform(visit.path).map { WorkspaceEditorVisit(path: $0, position: visit.position) }
        }
        forward = forward.compactMap { visit in
            transform(visit.path).map { WorkspaceEditorVisit(path: $0, position: visit.position) }
        }
    }
}

@MainActor
@Observable
final class WorkspaceEditorNavigation {
    var reveal: WorkspaceEditorReveal?
    var selectionStatus = "Ln 1, Col 1"
    @ObservationIgnored var capturePath: String?
    @ObservationIgnored var captureSelections: (() -> [NSRange])?
    @ObservationIgnored var capture: (() -> WorkspaceEditorPosition)?
}

struct WorkspaceEditorDraft {
    var target: WorkspaceFileTarget
    var content: String
    var savedContent: String
    var position: WorkspaceEditorPosition
    var loadError: String? = nil
    var isDirty: Bool { content != savedContent }
}
