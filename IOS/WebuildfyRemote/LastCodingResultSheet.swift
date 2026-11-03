import SwiftUI

struct CodingResult: Hashable, Decodable {
    let task: String
    let summary: String
    var status = "done"
    var isSample = false

    private enum CodingKeys: String, CodingKey { case task, summary, status }

    static let sample = CodingResult(
        task: "Add a project preview to the mobile workspace.",
        summary: "Added a 16:9 preview panel above the chat composer and verified the layout on the iPhone simulator.",
        isSample: true
    )
}

struct LastCodingResultSheet: View {
    let result: CodingResult?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if result.isSample {
                                Text("Example result")
                                    .font(.footnote)
                                    .foregroundStyle(RemoteTheme.muted)
                            }
                            Text(resultLabel(result.status))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(RemoteTheme.purpleSoft)
                            section("Your task", icon: "text.quote", text: result.task)
                            section("What happened", icon: "sparkles", text: resultText(result))
                        }
                        .padding(16)
                    }
                } else {
                    ContentUnavailableView(
                        "No coding result available",
                        systemImage: "doc.text",
                        description: Text("The latest finished task for this project will appear here.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RemoteTheme.background)
            .navigationTitle("Last coding task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func resultLabel(_ status: String) -> String {
        switch status {
        case "stopped": "Stopped"
        case "error": "Failed"
        case "streaming": "Summarizing"
        case "done": "Completed"
        default: "Finished"
        }
    }

    private func resultText(_ result: CodingResult) -> String {
        if !result.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return result.summary }
        switch result.status {
        case "stopped": return "The task was stopped."
        case "error": return "The task failed."
        case "streaming": return "The Mac is preparing the summary."
        default: return "The Mac hasn’t provided a summary yet."
        }
    }

    private func section(_ title: String, icon: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RemoteTheme.purpleSoft)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .remotePanel()
    }
}
