import AppKit
import SwiftUI

struct WorkspaceProjectNotesPanel: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    let previewSize: CGSize
    let isHiddenForCapture: Bool

    private enum EditorMode {
        case new
        case edit(ProjectNote)
    }

    @State private var selectedNoteID: Int?
    @State private var visibleNoteID: Int?
    @State private var editorMode: EditorMode?
    @State private var title = ""
    @State private var content = ""
    @State private var errorMessage: String?
    @State private var confirmingClose = false
    @State private var confirmingDeletion = false
    @State private var origin: CGPoint?
    @State private var isHoveringDragArea = false
    @GestureState private var dragTranslation: CGSize? = nil
    @FocusState private var titleFocused: Bool

    private static let headerHeight: CGFloat = 44
    private static let noteRowHeight: CGFloat = 38
    private static let listPadding: CGFloat = 6

    private var selectedNote: ProjectNote? {
        viewModel.projectNotes.first { $0.id == selectedNoteID }
    }

    private var hasUnsavedChanges: Bool {
        switch editorMode {
        case .new:
            return !title.isEmpty || !content.isEmpty
        case .edit(let note):
            return title != note.title || content != note.content
        case nil:
            return false
        }
    }

    private var panelSize: CGSize {
        let listHeight = Self.noteRowHeight * CGFloat(min(viewModel.projectNotes.count, 6))
            + Self.listPadding * 2
        let height = editorMode != nil || selectedNote != nil
            ? 320
            : Self.headerHeight + 1 + max(44, listHeight)
        return CGSize(
            width: min(340, max(0, previewSize.width - 28)),
            height: min(height, max(0, previewSize.height - 24))
        )
    }

    private var restingOrigin: CGPoint {
        origin ?? CGPoint(x: 14, y: previewSize.height - panelSize.height - 12)
    }

    var body: some View {
        let panelOrigin = clampedOrigin(from: restingOrigin, translation: dragTranslation ?? .zero)

        VStack(spacing: 0) {
            header
            Divider()
            panelContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: panelSize.width, height: panelSize.height)
        .background(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255))
        .clipShape(.rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(StarterTheme.cardBorder)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.34), radius: 12, y: 8)
        .offset(x: panelOrigin.x, y: panelOrigin.y)
        .opacity(isHiddenForCapture ? 0 : 1)
        .allowsHitTesting(!isHiddenForCapture)
        .accessibilityHidden(isHiddenForCapture)
        .animation(nil, value: isHiddenForCapture)
        .environment(\.colorScheme, .dark)
        .onExitCommand {
            if !isHiddenForCapture { close() }
        }
        .onAppear {
            viewModel.reloadProjectNotes()
        }
        .onChange(of: previewSize) { _, _ in
            if let origin {
                self.origin = clampedOrigin(from: origin, translation: .zero)
            }
        }
        .onDisappear {
            if isHoveringDragArea { NSCursor.arrow.set() }
        }
        .alert("Discard unsaved changes?", isPresented: $confirmingClose) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard and close", role: .destructive) {
                viewModel.isNotesMenuOpen = false
            }
        }
        .alert("Delete this note?", isPresented: $confirmingDeletion, presenting: selectedNote) { note in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                delete(note)
            }
        } message: { note in
            Text(note.title)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if selectedNote != nil && editorMode == nil {
                ExplorerIconButton(systemImage: "chevron.left", help: "Back to notes", action: showNoteList)
            }

            Label("Project notes", systemImage: "pencil.and.list.clipboard")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(dragGesture)
                .onHover {
                    isHoveringDragArea = $0
                    updateDragCursor()
                }
                .onChange(of: dragTranslation != nil) { _, _ in
                    updateDragCursor()
                }
                .accessibilityAddTraits(.isHeader)

            if selectedNote == nil && editorMode == nil {
                noteAction("New note", systemImage: "plus", isProminent: true) {
                    beginEditing(.new)
                }
            }

            ExplorerIconButton(systemImage: "xmark", help: "Close notes", action: close)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(height: Self.headerHeight)
        .background(Color.white.opacity(0.04))
    }

    private func noteAction(
        _ title: String,
        systemImage: String? = nil,
        isProminent: Bool = false,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(role == .destructive ? StarterTheme.errorText :
                (isProminent ? StarterTheme.purpleSoft : Color.white.opacity(0.82)))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                isProminent ? StarterTheme.violet.opacity(0.14) : Color.white.opacity(0.06),
                in: .rect(cornerRadius: 6)
            )
        }
        .buttonStyle(WorkspaceButtonStyle())
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($dragTranslation) { value, translation, _ in
                translation = value.translation
            }
            .onEnded { value in
                origin = clampedOrigin(from: restingOrigin, translation: value.translation)
            }
    }

    private func clampedOrigin(from origin: CGPoint, translation: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(0, origin.x + translation.width), max(0, previewSize.width - panelSize.width)),
            y: min(max(0, origin.y + translation.height), max(0, previewSize.height - panelSize.height))
        )
    }

    private func updateDragCursor() {
        if dragTranslation != nil {
            NSCursor.closedHand.set()
        } else if isHoveringDragArea {
            NSCursor.openHand.set()
        } else if NSCursor.current == .openHand || NSCursor.current == .closedHand {
            NSCursor.arrow.set()
        }
    }

    private var noteList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(viewModel.projectNotes) { note in
                    Button {
                        selectedNoteID = note.id
                    } label: {
                        HStack(spacing: 8) {
                            Text(note.title)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: Self.noteRowHeight)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help(note.title)
                }
            }
            .scrollTargetLayout()
            .padding(Self.listPadding)
        }
        .scrollPosition(id: $visibleNoteID)
        .scrollIndicators(.visible)
    }

    @ViewBuilder
    private var panelContent: some View {
        switch editorMode {
        case .new:
            noteEditor(heading: "New note", submitLabel: "Save note")
        case .edit:
            noteEditor(heading: "Edit note", submitLabel: "Save changes")
        case nil:
            if let selectedNote {
                noteReader(selectedNote)
            } else if viewModel.projectNotes.isEmpty {
                Text("No notes yet")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                noteList
            }
        }
    }

    private func noteReader(_ note: ProjectNote) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(note.title)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Updated \(noteDate(note.updatedAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(note.content)
                        .font(.system(size: 14))
                        .lineSpacing(4)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .scrollIndicators(.visible)
            .id(note.id)

            Divider()
            VStack(alignment: .leading, spacing: 8) {
                errorLabel
                HStack {
                    noteAction("Delete", role: .destructive) {
                        confirmingDeletion = true
                    }

                    Spacer()

                    noteAction("Edit note", systemImage: "pencil") {
                        beginEditing(.edit(note))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
    }

    private func noteEditor(heading: String, submitLabel: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            TextField("Title", text: $title, prompt: Text("Note title"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .font(.system(size: 14))
                .focused($titleFocused)

            Text("Note")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextEditor(text: $content)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.visible)
                .accessibilityLabel("Note")
                .padding(6)
                .frame(maxHeight: .infinity)
                .background(Color.black.opacity(0.15), in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(StarterTheme.cardBorder)
                        .allowsHitTesting(false)
                }

            errorLabel

            HStack {
                Spacer()
                noteAction("Cancel", action: finishEditing)
                noteAction(submitLabel, isProminent: true, action: save)
            }
        }
        .padding(18)
        .defaultFocus($titleFocused, true)
    }

    @ViewBuilder
    private var errorLabel: some View {
        if let errorMessage {
            Text(errorMessage)
                .font(.callout)
                .foregroundStyle(StarterTheme.errorText)
        }
    }

    private func beginEditing(_ mode: EditorMode) {
        switch mode {
        case .new:
            title = ""
            content = ""
        case .edit(let note):
            title = note.title
            content = note.content
        }
        errorMessage = nil
        editorMode = mode
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedContent.isEmpty else {
            errorMessage = "Enter a title and note text before saving."
            return
        }
        guard trimmedTitle.count <= 80 else {
            errorMessage = "Use 80 characters or fewer for the title."
            titleFocused = true
            return
        }

        switch editorMode {
        case .new:
            errorMessage = viewModel.createProjectNote(title: trimmedTitle, content: trimmedContent)
            if errorMessage == nil {
                visibleNoteID = viewModel.projectNotes.first?.id
            }
        case .edit(let note):
            errorMessage = viewModel.updateProjectNote(id: note.id, title: trimmedTitle, content: trimmedContent)
        case nil:
            return
        }
        if errorMessage == nil {
            finishEditing()
        }
    }

    private func finishEditing() {
        editorMode = nil
        errorMessage = nil
        titleFocused = false
    }

    private func close() {
        if hasUnsavedChanges {
            confirmingClose = true
        } else {
            viewModel.isNotesMenuOpen = false
        }
    }

    private func delete(_ note: ProjectNote) {
        errorMessage = viewModel.deleteProjectNote(id: note.id)
        if errorMessage == nil {
            if visibleNoteID == note.id { visibleNoteID = nil }
            showNoteList()
        }
    }

    private func showNoteList() {
        selectedNoteID = nil
        errorMessage = nil
    }

    private static let storedDateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private func noteDate(_ value: String) -> String {
        guard let date = Self.storedDateFormat.date(from: value) else { return value }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
