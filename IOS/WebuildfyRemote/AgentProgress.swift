import SwiftUI

struct AgentRun: Hashable, Decodable {
    struct Step: Hashable, Identifiable, Decodable {
        enum Status: String, Hashable, Decodable {
            case completed, working, pending, stopped, failed

            var label: String {
                switch self {
                case .completed: "Completed"
                case .working: "Working"
                case .pending: "Pending"
                case .stopped: "Stopped"
                case .failed: "Failed"
                }
            }

            var icon: String {
                switch self {
                case .completed: "checkmark.circle"
                case .working: "circle.dotted"
                case .pending: "circle"
                case .stopped: "stop.circle"
                case .failed: "exclamationmark.circle"
                }
            }
        }

        let id: String
        let title: String
        let status: Status
    }

    let id: String
    let task: String
    let isRunning: Bool
    let steps: [Step]

    static let sample = AgentRun(id: "sample", task: "Improve the mobile navigation", isRunning: true, steps: [
        Step(id: "review", title: "Review workspace screens", status: .completed),
        Step(id: "edit", title: "Update navigation and back buttons", status: .working),
        Step(id: "verify", title: "Build and verify on iPhone", status: .pending)
    ])
}

struct AgentProgress: View {
    let run: AgentRun?
    let lastResult: CodingResult?
    var canStop = false
    var emptyMessage = "No coding task yet."
    var needsAttention = false
    var onStop: (() -> Void)? = nil
    @State private var expanded = true
    @State private var showsLastResult = false
    @State private var sampleRunStopped = false

    private var isRunning: Bool {
        !sampleRunStopped && run?.isRunning == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                progressToggle
                Spacer(minLength: 4)
                Button {
                    showsLastResult = true
                } label: {
                    actionIcon("doc.text", color: RemoteTheme.purpleSoft)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View last coding result")

                if isRunning {
                    Button(role: .destructive) {
                        if let onStop { onStop() } else { sampleRunStopped = true }
                    } label: {
                        actionIcon("stop.fill", color: Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                    }
                    .buttonStyle(.plain)
                    .disabled(onStop != nil && !canStop)
                    .accessibilityLabel("Stop task")
                }
            }
            if expanded {
                if let run {
                    Divider()
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(spacing: 0) {
                                timeline(run)
                                Color.clear.frame(height: 1).id("progress-end")
                            }
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .defaultScrollAnchor(.bottom)
                        .onChange(of: run, initial: true) { previous, current in
                            guard current.isRunning || previous.isRunning else { return }
                            reader.scrollTo("progress-end", anchor: .bottom)
                        }
                    }
                } else {
                    Text(emptyMessage)
                        .font(.subheadline)
                        .foregroundStyle(RemoteTheme.muted)
                        .padding(.top, 8)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .remotePanel(radius: 12)
        .sheet(isPresented: $showsLastResult) {
            LastCodingResultSheet(result: lastResult)
        }
    }

    private var progressToggle: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Label("Agent Progress", systemImage: "list.bullet.rectangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemoteTheme.foreground)
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(RemoteTheme.muted)
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private func actionIcon(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func timeline(_ run: AgentRun) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            if needsAttention {
                Label("The agent is waiting for your response on the Mac.", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            } else if run.isRunning, !sampleRunStopped, run.steps.isEmpty {
                Text("Working…")
                    .font(.caption)
                    .foregroundStyle(RemoteTheme.purpleSoft)
            }

            ForEach(run.steps) { step in
                let status: AgentRun.Step.Status = sampleRunStopped && step.status != .completed
                    ? .stopped : step.status
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: status.icon)
                        .foregroundStyle(status == .working ? RemoteTheme.purpleSoft : RemoteTheme.muted)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                        Text(status.label)
                            .font(.caption)
                            .foregroundStyle(status == .working ? RemoteTheme.purpleSoft : RemoteTheme.muted)
                    }
                    .font(.subheadline)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}
