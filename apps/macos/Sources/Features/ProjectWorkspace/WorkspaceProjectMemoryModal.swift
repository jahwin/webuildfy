import SwiftUI

struct WorkspaceProjectMemoryModal: View {
    let viewModel: ProjectWorkspaceViewModel

    private enum Section: String, CaseIterable {
        case memory = "Learned memory"
        case activity = "Activity"
    }

    @State private var section = Section.memory
    @State private var snapshot = ProjectMemorySnapshot()
    @State private var entries: [ProjectMemoryEvent] = []
    @State private var hasMore = false
    @State private var draft = ""
    @State private var isEditing = false
    @State private var isConfirmingClear = false
    @State private var error: String?

    private var memory: ProjectMemory { viewModel.projectMemory }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.55))
                .ignoresSafeArea()
                .onTapGesture { if !isEditing { close() } }

            VStack(alignment: .leading, spacing: 14) {
                header

                Picker("Project memory view", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(isEditing)
                .frame(maxWidth: 270)

                Group {
                    switch section {
                    case .memory: learnedMemory
                    case .activity: activity
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.08))
                        .allowsHitTesting(false)
                }

                if let message = error ?? memory.error {
                    Text(message).font(.caption).foregroundStyle(.orange)
                }

                footer
            }
            .padding(18)
            .frame(idealWidth: 690, maxWidth: 690, idealHeight: 510, maxHeight: 510)
            .background(StarterTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.13))
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.55), radius: 32, y: 16)
            .padding(22)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onExitCommand(perform: close)
        .onAppear { reload() }
        .onDisappear { memory.setEditing(false) }
        .onChange(of: memory.revision) { _, _ in if !isEditing { reload() } }
        .alert("Clear project memory?", isPresented: $isConfirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear memory", role: .destructive, action: clear)
        } message: {
            Text("This deletes the learned memory and all recorded activity for this project. New work will start a new memory.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "brain").font(.system(size: 18, weight: .medium))
                .foregroundStyle(StarterTheme.violet)
            VStack(alignment: .leading, spacing: 3) {
                Text("Project memory").font(.system(size: 17, weight: .semibold))
                Text(viewModel.displayProjectName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(WorkspaceButtonStyle(minimumSize: 30))
            .help("Close project memory")
            .accessibilityLabel("Close project memory")
        }
    }

    @ViewBuilder
    private var learnedMemory: some View {
        if isEditing {
            TextEditor(text: $draft)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(8)
                .accessibilityLabel("Learned project memory")
        } else {
            ScrollView {
                Text(snapshot.summary.isEmpty ? "Learned memory will appear here as you work on this project." : snapshot.summary)
                    .font(.system(size: 13))
                    .foregroundStyle(snapshot.summary.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }

    private var activity: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if entries.isEmpty {
                    Text("No project activity recorded yet.").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.kind).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(entry.createdAt) UTC").font(.caption2).foregroundStyle(.secondary)
                        }
                        if !entry.route.isEmpty {
                            Text(entry.route).font(.caption).foregroundStyle(StarterTheme.violet)
                                .textSelection(.enabled)
                        }
                        Text(entry.detail).font(.system(size: 12)).textSelection(.enabled)
                    }
                    Divider()
                }
                if hasMore {
                    Button("Load older activity") { loadOlder() }
                        .buttonStyle(WorkspaceButtonStyle(minimumSize: 28))
                }
            }
            .padding(12)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                isConfirmingClear = true
            } label: {
                Label("Clear memory", systemImage: "trash")
                    .padding(.horizontal, 7)
            }
            .buttonStyle(WorkspaceButtonStyle(minimumSize: 30))
            .foregroundStyle(.red)
            .disabled(entries.isEmpty && snapshot.summary.isEmpty)
            Spacer()
            if isEditing {
                Button("Cancel", action: cancelEdit)
                    .buttonStyle(WorkspaceButtonStyle(minimumSize: 30))
                Button("Save memory", action: save)
                    .keyboardShortcut(.defaultAction)
            } else if section == .memory {
                Button {
                    memory.setEditing(true)
                    reload()
                    draft = snapshot.summary
                    error = nil
                    isEditing = true
                } label: {
                    Label("Edit memory", systemImage: "pencil")
                        .padding(.horizontal, 7)
                }
                .buttonStyle(WorkspaceButtonStyle(minimumSize: 30))
            }
        }
        .font(.system(size: 12, weight: .medium))
    }

    private func reload() {
        guard let store = memory.store else { return }
        do {
            snapshot = try store.snapshot()
            if let newest = entries.first {
                // Keep pages the user has loaded when new activity arrives.
                let latest = try store.recent(limit: 41)
                if let index = latest.firstIndex(where: { $0.id == newest.id }) {
                    entries.insert(contentsOf: latest.prefix(index), at: 0)
                    return
                }
            }
            let latest = try store.recent(limit: 41)
            entries = Array(latest.prefix(40))
            hasMore = latest.count > 40
        } catch { self.error = error.localizedDescription }
    }

    private func loadOlder() {
        guard let store = memory.store, let oldest = entries.last else { return }
        do {
            let page = try store.recent(limit: 41, before: oldest.id)
            entries.append(contentsOf: page.prefix(40))
            hasMore = page.count > 40
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        do {
            guard try memory.edit(draft, basedOn: snapshot) else {
                error = "Memory changed while you were editing. Review the latest memory before saving."
                return
            }
            cancelEdit()
        } catch { self.error = error.localizedDescription }
    }

    private func cancelEdit() {
        isEditing = false
        error = nil
        memory.setEditing(false)
        reload()
    }

    private func clear() {
        do {
            try viewModel.clearProjectMemory()
            entries = []
            draft = ""
            cancelEdit()
        } catch { self.error = error.localizedDescription }
    }

    private func close() {
        guard !isConfirmingClear else { return }
        if isEditing { cancelEdit() } else { viewModel.isProjectMemoryOpen = false }
    }
}
