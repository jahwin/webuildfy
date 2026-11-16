import AppKit
import SwiftUI

struct WorkspaceCodingSkillsPanel: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    var bounds: CGSize
    var offsetLeft: CGFloat = 0
    var isHiddenForCapture = false

    @State private var origin = CGPoint(x: 14, y: 12)
    @State private var dragOrigin: CGPoint?
    @State private var panelSize = CGSize(width: 288, height: 220)
    @State private var isDragging = false
    @State private var didPlace = false
    @State private var showForm = false
    @State private var editingId: Int?
    @State private var name = ""
    @State private var skillDescription = ""
    @State private var content = ""
    @State private var formError: String?
    @FocusState private var isFocused: Bool

    private var panelWidth: CGFloat {
        let available = bounds.width > 1 ? bounds.width : 288
        return min(288, max(220, available - 28))
    }

    private var panelMaxHeight: CGFloat {
        let available = bounds.height > 1 ? bounds.height : 480
        return min(available * 0.52, 512)
    }

    private var defaultOrigin: CGPoint {
        CGPoint(x: 14 + offsetLeft, y: 12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ribbon
            if showForm {
                form
            }
            bodyContent
        }
        .frame(width: panelWidth, alignment: .topLeading)
        .fixedSize(horizontal: true, vertical: true)
        .background(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.94))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .preference(key: SkillsPanelSizeKey.self, value: proxy.size)
                    .allowsHitTesting(false)
            }
        }
        .onPreferenceChange(SkillsPanelSizeKey.self) { size in
            guard size.width > 1, size.height > 1 else { return }
            panelSize = size
            if !isDragging {
                origin = clamped(origin)
            }
        }
        .offset(x: origin.x, y: origin.y)
        .opacity(isHiddenForCapture ? 0 : 1)
        .allowsHitTesting(!isHiddenForCapture)
        .accessibilityHidden(isHiddenForCapture)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onExitCommand {
            viewModel.isSkillsOpen = false
        }
        .onAppear {
            if !didPlace {
                didPlace = true
                origin = clamped(defaultOrigin)
            }
            isFocused = true
            viewModel.reloadProjectSkills()
        }
        .onChange(of: offsetLeft) { _, _ in
            guard !isDragging else { return }
            origin = clamped(defaultOrigin)
        }
        .onChange(of: bounds) { _, _ in
            if !isDragging {
                origin = clamped(origin)
            }
        }
    }

    private var ribbon: some View {
        HStack(spacing: 8) {
            Text("Skills")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                iconButton(
                    systemImage: "plus",
                    help: "Add skill",
                    isActive: showForm && editingId == nil
                ) {
                    if showForm, editingId == nil {
                        resetForm()
                    } else {
                        startCreate()
                    }
                }
                iconButton(systemImage: "xmark", help: "Close skills") {
                    viewModel.isSkillsOpen = false
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color.white.opacity(isDragging ? 0.07 : 0.04))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .onHover { hovering in
            if isDragging {
                NSCursor.closedHand.set()
            } else if hovering {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .accessibilityLabel("Drag skills panel")
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 6) {
            skillField("Skill name", text: $name, limit: ProjectSkillMatching.nameMax)
            skillField("Short description", text: $skillDescription, limit: ProjectSkillMatching.descriptionMax)
            TextEditor(text: $content)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.9))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 80, maxHeight: 160)
                .padding(6)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                    if content.isEmpty {
                        Text("Instructions for the next coding task...")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .allowsHitTesting(false)
                    }
                }
            if let message = formError ?? viewModel.skillsError {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { resetForm() }
                    .buttonStyle(WorkspaceButtonStyle())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Button {
                    submitForm()
                } label: {
                    HStack(spacing: 4) {
                        if viewModel.isSavingProjectSkill {
                            ProgressView().controlSize(.mini)
                        }
                        Text(editingId == nil ? "Create" : "Save")
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .disabled(viewModel.isSavingProjectSkill)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var bodyContent: some View {
        SkillsHugScroll(maxHeight: max(96, panelMaxHeight - (showForm ? 280 : 40))) {
            if viewModel.projectSkills.isEmpty {
                Text("No skills yet. Add one to include it in the next coding task.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
            } else {
                VStack(spacing: 4) {
                    if !showForm, let message = viewModel.skillsError {
                        Text(message)
                            .font(.system(size: 10))
                            .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(viewModel.projectSkills) { skill in
                        skillRow(skill)
                    }
                }
                .padding(6)
            }
        }
    }

    private func skillRow(_ skill: ProjectSkill) -> some View {
        let isSelected = viewModel.selectedCodingSkillIds.contains(skill.id)
        return HStack(alignment: .top, spacing: 3) {
            Button {
                viewModel.toggleProjectSkillSelected(skill.id)
            } label: {
                HStack(alignment: .top, spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isSelected ? Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255).opacity(0.7) : Color.clear)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(isSelected ? Color.clear : Color.white.opacity(0.22), lineWidth: 1)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                        }
                    }
                    .frame(width: 14, height: 14)
                    .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skill.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .lineLimit(1)
                        Text(skill.description.isEmpty ? skill.content : skill.description)
                            .font(.system(size: 10))
                            .foregroundStyle(Color.white.opacity(0.48))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(WorkspaceButtonStyle())
            .help(isSelected ? "Remove \(skill.name) from next task" : "Use \(skill.name) on next task")

            VStack(spacing: 3) {
                rowAction(systemImage: "pencil", help: "Edit \(skill.name)") {
                    startEdit(skill)
                }
                rowAction(systemImage: "trash", help: "Delete \(skill.name)", isDanger: true) {
                    _ = viewModel.deleteProjectSkill(id: skill.id)
                }
                .disabled(viewModel.isSavingProjectSkill)
            }
        }
        .padding(.leading, 7)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(
            isSelected ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.12) : Color.white.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isSelected ? Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.28) : Color.white.opacity(0.05),
                    lineWidth: 1
                )
        }
    }

    private func skillField(_ placeholder: String, text: Binding<String>, limit: Int) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.9))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
            .onChange(of: text.wrappedValue) { _, value in
                if value.count > limit {
                    text.wrappedValue = String(value.prefix(limit))
                }
            }
    }

    private func iconButton(
        systemImage: String,
        help: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(isActive ? 0.95 : 0.78))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(isActive ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
        .help(help)
    }

    private func rowAction(
        systemImage: String,
        help: String,
        isDanger: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isDanger ? Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255) : Color.white.opacity(0.72))
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
        .help(help)
    }

    private func startCreate() {
        name = ""
        skillDescription = ""
        content = ""
        editingId = nil
        showForm = true
        formError = nil
        viewModel.skillsError = nil
    }

    private func startEdit(_ skill: ProjectSkill) {
        name = skill.name
        skillDescription = skill.description
        content = skill.content
        editingId = skill.id
        showForm = true
        formError = nil
        viewModel.skillsError = nil
    }

    private func resetForm() {
        name = ""
        skillDescription = ""
        content = ""
        editingId = nil
        showForm = false
        formError = nil
        viewModel.skillsError = nil
    }

    private func submitForm() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedContent.isEmpty else {
            formError = "Name and instructions are required."
            return
        }
        formError = nil
        let error: String?
        if let editingId {
            error = viewModel.updateProjectSkill(
                id: editingId,
                name: name,
                description: skillDescription,
                content: content
            )
        } else {
            error = viewModel.createProjectSkill(
                name: name,
                description: skillDescription,
                content: content
            )
        }
        if error == nil {
            resetForm()
        }
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        let width = bounds.width > 1 ? bounds.width : panelWidth + 28
        let height = bounds.height > 1 ? bounds.height : panelSize.height + 24
        let maxX = max(0, width - panelSize.width)
        let maxY = max(0, height - panelSize.height)
        return CGPoint(
            x: min(max(0, point.x), maxX),
            y: min(max(0, point.y), maxY)
        )
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if dragOrigin == nil {
                    dragOrigin = origin
                    isDragging = true
                }
                let base = dragOrigin ?? origin
                origin = clamped(
                    CGPoint(x: base.x + value.translation.width, y: base.y + value.translation.height)
                )
            }
            .onEnded { _ in
                dragOrigin = nil
                isDragging = false
                NSCursor.openHand.set()
            }
    }
}

private struct SkillsHugScroll<Content: View>: View {
    var maxHeight: CGFloat
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: SkillsContentHeightKey.self, value: proxy.size.height)
                    }
                }
        }
        .frame(height: contentHeight > 0 ? min(maxHeight, contentHeight) : nil)
        .onPreferenceChange(SkillsContentHeightKey.self) { height in
            if abs(height - contentHeight) > 0.5 {
                contentHeight = height
            }
        }
    }
}

private struct SkillsContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SkillsPanelSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}
