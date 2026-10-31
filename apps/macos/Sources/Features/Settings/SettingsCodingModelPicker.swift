import SwiftUI

struct CodingModelOption: Identifiable, Equatable, Sendable {
    let id: String
    let label: String

    static func parse(_ data: [String: Any]?) -> [Self] {
        let rows = data?["items"] as? [[String: Any]] ?? data?["data"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        return rows.compactMap { row in
            guard row["hidden"] as? Bool != true,
                  let id = (row["model"] as? String ?? row["id"] as? String), !id.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let name = row["displayName"] as? String ?? id
            return Self(id: id, label: name.isEmpty ? id : name)
        }
    }
}

struct SettingsCodingModelPicker: View {
    let runtime: CursorRuntime
    let credentials: [String: String]
    @Binding var selection: String
    @State private var models: [CodingModelOption] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        SettingsFieldRow(label: runtime == .codex ? "Codex model" : "Cursor model") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Model", selection: $selection) {
                    Text(runtime == .codex ? "Codex default" : "Default (composer-2.5)").tag("")
                    if !selection.isEmpty, !models.contains(where: { $0.id == selection }) {
                        Text("\(selection) (saved)").tag(selection)
                    }
                    ForEach(models) { model in Text(model.label).tag(model.id) }
                }
                .labelsHidden().pickerStyle(.menu)
                .frame(maxWidth: 360, alignment: .leading)
                HStack {
                    Button("Refresh models") { Task { await refresh() } }
                        .disabled(loading)
                    if loading { ProgressView().controlSize(.small) }
                }
                if let error { Text(error).font(.system(size: 11)).foregroundStyle(.orange) }
                Text(runtime == .codex ? "Model access depends on your ChatGPT plan. Refresh after signing in." : "Models are loaded from Cursor using your API key.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .task { await refresh() }
        }
    }

    @MainActor
    private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let result = await CodingAgentClient.shared.codexAccountCommand(runtime == .codex ? "codexModels" : "cursorModels", credentials: credentials)
        guard !Task.isCancelled else { return }
        if result.ok {
            models = result.models
            error = models.isEmpty ? "No models were returned. Refresh after checking your account." : nil
        } else { error = result.error ?? "Could not load models." }
    }
}
