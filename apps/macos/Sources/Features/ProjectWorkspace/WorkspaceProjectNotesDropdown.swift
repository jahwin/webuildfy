import SwiftUI

struct WorkspaceProjectNotesDropdown: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    @Binding var isOpen: Bool

    @State private var showAddForm = false
    @State private var editingNoteId: Int?
    @State private var viewingNoteId: Int?
    @State private var title = ""
    @State private var content = ""
    @State private var formError: String?

    private let amber = Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
    private let amberText = Color(red: 253 / 255, green: 230 / 255, blue: 138 / 255)
    private let panel = Color(red: 18 / 255, green: 18 / 255, blue: 20 / 255)

    private var viewingNote: ProjectNote? {
        guard let viewingNoteId else { return nil }
        return viewModel.projectNotes.first { $0.id == viewingNoteId }
    }

    var body: some View {
        WorkspaceFooterToolButton(
            title: "Notes",
            systemImage: "pencil.and.list.clipboard",
            tone: .notes,
            isActive: isOpen,
            showsChevron: true,
            chevronOpen: isOpen,
            badge: viewModel.projectNotes.isEmpty ? nil : viewModel.projectNotes.count,
            badgeForeground: StarterTheme.purpleSoft,
            badgeBackground: StarterTheme.violet.opacity(0.18)
        ) {
            isOpen.toggle()
        }
        .onAppear {
            viewModel.reloadProjectNotes()
        }
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            panelContent
                .padding(6)
                .onAppear {
                    viewModel.reloadProjectNotes()
                }
                .onDisappear {
                    resetForm()
                    viewingNoteId = nil
                }
        }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if showAddForm {
                noteForm(submitLabel: "Save") {
                    saveNewNote()
                }
            }
            bodyContent
        }
        .frame(width: 352)
        .background(panel.opacity(0.98))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack {
            Text("Project notes")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.72))
            Spacer()
            Button {
                toggleAddForm()
            } label: {
                HStack(spacing: 4) {
                    WorkspaceChromeSymbol(systemImage: "plus", size: 12, weight: .semibold)
                    Text("Add")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(amberText)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(amber.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        if let viewingNote {
            noteDetail(viewingNote)
        } else if viewModel.projectNotes.isEmpty {
            Text("No notes yet. Add one to save ideas, tasks, or agent responses.")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.45))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(viewModel.projectNotes) { note in
                        if editingNoteId == note.id {
                            noteForm(submitLabel: "Update") {
                                saveEditedNote()
                            }
                            .padding(.vertical, 6)
                        } else {
                            noteRow(note)
                        }
                    }
                }
            }
            .frame(maxHeight: listHeight)
        }
    }

    private var listHeight: CGFloat {
        let editingExtra: CGFloat = editingNoteId == nil ? 0 : 140
        let estimated = CGFloat(viewModel.projectNotes.count) * 88 + editingExtra
        return min(420, estimated)
    }

    private func noteRow(_ note: ProjectNote) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Button {
                viewingNoteId = note.id
                resetForm()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .lineLimit(1)
                    Text(note.content)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .lineLimit(1)
                    Text(formatNoteDate(note.updatedAt))
                        .font(.system(size: 9))
                        .foregroundStyle(Color.white.opacity(0.35))
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            noteControls(note)
                .padding(.trailing, 8)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
        }
    }

    private func noteDetail(_ note: ProjectNote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Text(note.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Back") {
                        viewingNoteId = nil
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }

                ScrollView {
                    Text(note.content)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.78))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 224)
            }

            noteControls(note)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func noteControls(_ note: ProjectNote) -> some View {
        VStack(spacing: 4) {
            iconButton(systemImage: "pencil", help: "Edit note", tint: Color.white.opacity(0.72)) {
                beginEdit(note)
            }
            iconButton(systemImage: "trash", help: "Delete note", tint: Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)) {
                deleteNote(note.id)
            }
        }
    }

    private func iconButton(systemImage: String, help: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            WorkspaceChromeSymbol(systemImage: systemImage, size: 12, weight: .medium)
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func noteForm(submitLabel: String, onSubmit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(
                "",
                text: $title,
                prompt: Text("Note title").foregroundStyle(Color.white.opacity(0.35))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.9))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(fieldBackground)

            ZStack(alignment: .topLeading) {
                if content.isEmpty {
                    Text("Write your note...")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.35))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $content)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 80, maxHeight: 160)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            }
            .background(fieldBackground)

            if let formError, !formError.isEmpty {
                Text(formError)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    resetForm()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.72))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Button(submitLabel) {
                    onSubmit()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(amberText)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(amber.opacity(0.22), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.white.opacity(0.04))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
    }

    private func toggleAddForm() {
        editingNoteId = nil
        viewingNoteId = nil
        showAddForm.toggle()
        title = ""
        content = ""
        formError = nil
    }

    private func beginEdit(_ note: ProjectNote) {
        showAddForm = false
        viewingNoteId = nil
        editingNoteId = note.id
        title = note.title
        content = note.content
        formError = nil
    }

    private func resetForm() {
        showAddForm = false
        editingNoteId = nil
        title = ""
        content = ""
        formError = nil
    }

    private func saveNewNote() {
        if let error = viewModel.createProjectNote(title: title, content: content) {
            formError = error
            return
        }
        resetForm()
    }

    private func saveEditedNote() {
        guard let editingNoteId else { return }
        if let error = viewModel.updateProjectNote(id: editingNoteId, title: title, content: content) {
            formError = error
            return
        }
        resetForm()
    }

    private func deleteNote(_ id: Int) {
        if viewingNoteId == id {
            viewingNoteId = nil
        }
        if editingNoteId == id {
            resetForm()
        }
        if let error = viewModel.deleteProjectNote(id: id) {
            formError = error
        }
    }

    private func formatNoteDate(_ value: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let date = parser.date(from: value) else { return value }

        let display = DateFormatter()
        display.locale = .current
        display.setLocalizedDateFormatFromTemplate("MMMdjmm")
        return display.string(from: date)
    }
}
