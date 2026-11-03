import Foundation

struct MobileCodingState: Codable, Equatable {
    struct Run: Codable, Equatable {
        struct Step: Codable, Equatable {
            let id: String
            let title: String
            let status: String
        }

        let id: String
        let task: String
        let isRunning: Bool
        let steps: [Step]
    }

    struct Result: Codable, Equatable {
        let task: String
        let summary: String
        let status: String
    }

    struct ActionFeedback: Codable, Equatable {
        let id: UUID
        let text: String
    }

    struct VoiceCue: Codable, Equatable {
        let id: UUID
        let text: String
        let speak: Bool
    }

    struct Approval: Codable, Equatable {
        let id: UUID
        let summary: String?
        let canApprove: Bool
        let summaryUnavailable: Bool
    }

    let approvals: [Approval]
    let voiceCues: [VoiceCue]
    let actionFeedback: ActionFeedback?
    let canSend: Bool
    let canStop: Bool
    let run: Run?
    let lastResult: Result?
    let needsAttention: Bool

    @MainActor
    init(workspace: ProjectWorkspaceViewModel) {
        approvals = workspace.codingInteractions.filter(\.isApproval).prefix(8).map { request in
            let summary: String?
            if case .ready(let text) = request.approvalSummary {
                summary = Self.bounded(text, bytes: 1024)
            } else {
                summary = nil
            }
            return Approval(id: request.summaryRevision, summary: summary, canApprove: request.canApprove,
                            summaryUnavailable: request.approvalSummary == .unavailable)
        }
        voiceCues = workspace.mobileVoiceCues
        actionFeedback = workspace.mobileActionFeedback
        canSend = Self.canSend(workspace)
        let active = workspace.codingRuns.last { $0.status == "working" }
        let finished = workspace.codingRuns.last { $0.status != "working" }
        canStop = active != nil && !workspace.isStoppingCoding && !workspace.isEndingSession
        needsAttention = active.map { run in
            workspace.codingInteractions.contains { $0.runId == run.runId }
        } ?? false
        run = (active ?? finished).map { run in
            Run(
                id: run.runId,
                task: Self.task(run),
                isRunning: run.status == "working",
                steps: run.items.suffix(18).enumerated().map { index, step in
                    Run.Step(
                        id: "\(index):\(Self.bounded(step.id, bytes: 64))",
                        title: Self.bounded(step.label, bytes: 256),
                        status: Self.stepStatus(step, run: run)
                    )
                }
            )
        }
        lastResult = finished.map { run in
            Result(
                task: Self.task(run),
                summary: Self.bounded(run.summary ?? "", bytes: 8_000),
                status: run.summaryStatus
            )
        }
    }

    @MainActor
    static func canSend(_ workspace: ProjectWorkspaceViewModel) -> Bool {
        workspace.project != nil && !workspace.isLoading && !workspace.isEndingSession &&
            !workspace.isSendingCodingPrompt && !workspace.isStoppingCoding &&
            !workspace.codingRuns.contains { $0.status == "working" }
    }

    private static func task(_ run: CodingAgentRunState) -> String {
        bounded(run.lastCommand ?? run.task, bytes: 3_000)
    }

    private static func bounded(_ value: String, bytes: Int) -> String {
        String(decoding: value.utf8.prefix(bytes), as: UTF8.self)
    }

    private static func stepStatus(_ step: CodingAgentStep, run: CodingAgentRunState) -> String {
        switch step.status {
        case "completed": "completed"
        case "error": "failed"
        case "stopped": "stopped"
        default:
            if run.summaryStatus == "stopped" { "stopped" }
            else if run.summaryStatus == "error" { "failed" }
            else if run.status != "working" { "pending" }
            else { step.status == "in_progress" ? "working" : "pending" }
        }
    }
}
