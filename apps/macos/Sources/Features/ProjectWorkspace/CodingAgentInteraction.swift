import SwiftUI

struct CodingAgentInteraction: Identifiable {
    struct Key: Hashable {
        let runId: String
        let requestId: String
    }

    enum ApprovalSummary: Equatable {
        case loading
        case ready(String)
        case unavailable
    }

    struct Question: Identifiable {
        struct Option: Identifiable { let id: String; let label: String }
        let id: String
        let prompt: String
        let options: [Option]
        let allowMultiple: Bool
        let isSecret: Bool
    }
    let id: String
    let runId: String
    let title: String
    let details: String
    let questions: [Question]
    var approvalContext = ""
    var approvalSummary: ApprovalSummary = .loading
    var summaryRevision = UUID()

    var key: Key { Key(runId: runId, requestId: id) }
    var isApproval: Bool { questions.isEmpty }
    var canApprove: Bool {
        if !isApproval { return true }
        if case .ready = approvalSummary { return true }
        return false
    }

    static func parse(_ request: [String: Any], runId: String) -> CodingAgentInteraction? {
        guard let id = request["id"] as? String, let payload = request["payload"] as? [String: Any] else { return nil }
        let questionArgs = (payload["askQuestionInteractionQuery"] as? [String: Any])?["args"] as? [String: Any]
        let questions = (questionArgs?["questions"] as? [[String: Any]] ?? []).compactMap { item -> Question? in
            guard let id = item["id"] as? String else { return nil }
            let options = (item["options"] as? [[String: Any]] ?? []).compactMap { option -> Question.Option? in
                guard let id = option["id"] as? String, let label = option["label"] as? String else { return nil }
                return .init(id: id, label: label)
            }
            return Question(id: id, prompt: item["prompt"] as? String ?? "", options: options, allowMultiple: item["allowMultiple"] as? Bool ?? false, isSecret: item["isSecret"] as? Bool ?? false)
        }
        func describe(_ value: Any, depth: Int = 0) -> [String] {
            guard depth < 5 else { return [] }
            if let text = value as? String { return text.isEmpty ? [] : [String(text.prefix(1600))] }
            if let object = value as? [String: Any] {
                let hidden: Set<String> = ["id", "toolCallId", "execId", "data", "blobId", "spanContext", "mimeType", "title", "detail"]
                return object.keys.sorted().filter { !hidden.contains($0) }.flatMap { describe(object[$0]!, depth: depth + 1) }.prefix(12).map { $0 }
            }
            if let list = value as? [Any] { return list.prefix(8).flatMap { describe($0, depth: depth + 1) } }
            return []
        }
        let payloadTitle = (payload["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = questionArgs?["title"] as? String
            ?? payloadTitle.flatMap { $0.isEmpty ? nil : $0 }
            ?? (request["kind"] as? String == "tool" ? "Allow this action?" : "Agent needs your input")
        let described = describe(payload).joined(separator: "\n")
        let detail = (payload["detail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let details = questions.isEmpty ? [detail, described].filter { !$0.isEmpty }.joined(separator: "\n") : ""
        let context = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return CodingAgentInteraction(id: id, runId: runId, title: title, details: details, questions: questions, approvalContext: context)
    }
}

struct CodingAgentInteractionCard: View {
    let request: CodingAgentInteraction
    let retrySummary: () -> Void
    let respond: (Bool, [[String: Any]]) async -> Void
    @State private var choices: [String: Set<String>] = [:]
    @State private var answers: [String: String] = [:]
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(request.isApproval ? "Approval needed" : request.title, systemImage: "questionmark.bubble")
                .font(.system(size: 12, weight: .semibold))
            if request.isApproval {
                approvalExplanation
            } else if !request.details.isEmpty {
                ScrollView { Text(request.details).font(.system(size: 11)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 120)
            }
            if !request.questions.isEmpty {
                ScrollView { VStack(alignment: .leading, spacing: 8) {
            ForEach(request.questions) { question in
                Text(question.prompt).font(.system(size: 11, weight: .medium))
                ForEach(question.options) { option in
                    Toggle(option.label, isOn: Binding(get: { choices[question.id, default: []].contains(option.id) }, set: { selected in
                        if !question.allowMultiple { choices[question.id] = selected ? [option.id] : [] }
                        else if selected { choices[question.id, default: []].insert(option.id) }
                        else { choices[question.id, default: []].remove(option.id) }
                    })).toggleStyle(.checkbox).font(.system(size: 11))
                }
                if question.isSecret {
                    SecureField("Your answer", text: Binding(get: { answers[question.id] ?? "" }, set: { answers[question.id] = $0 }))
                        .textFieldStyle(.roundedBorder)
                } else {
                    TextField("Your answer", text: Binding(get: { answers[question.id] ?? "" }, set: { answers[question.id] = $0 }))
                        .textFieldStyle(.roundedBorder)
                }
            }
                }}.frame(maxHeight: 240)
            }
            HStack {
                Button("Decline") { submit(false) }
                    .workspaceButtonFeedback()
                Spacer()
                Button(request.questions.isEmpty ? "Approve" : "Send answer") { submit(true) }
                    .buttonStyle(.borderedProminent)
                    .workspaceButtonFeedback()
                    .disabled(!request.canApprove || request.questions.contains { choices[$0.id, default: []].isEmpty && answers[$0.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
            .controlSize(.large)
        }
        .padding(10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .disabled(sending)
    }

    @ViewBuilder
    private var approvalExplanation: some View {
        switch request.approvalSummary {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Explaining what this action will do…")
            }
            .font(.system(size: 11))
        case .ready(let summary):
            Text(summary)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .unavailable:
            Text("Couldn’t explain this request. Check the model in Commit, Summary & Memory settings, then retry.")
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry explanation", action: retrySummary)
                .font(.system(size: 11))
                .controlSize(.large)
                .workspaceButtonFeedback()
        }
    }
    private func submit(_ approved: Bool) {
        sending = true
        let result: [[String: Any]] = request.questions.map { ["questionId": $0.id, "selectedOptionIds": Array(choices[$0.id, default: []]).sorted(), "freeformText": answers[$0.id, default: ""]] }
        Task { await respond(approved, result); sending = false }
    }
}
