import AppKit
import SwiftUI

struct SpacesManageCard: View {
    let space: Space
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 0) {
                cover
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.white.opacity(0.02))
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
                    }

                VStack(alignment: .leading, spacing: 6) {
                    Text(space.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                        Text(projectCountLabel)
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(Color.white.opacity(0.48))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15)
                .padding(.top, 14)
                .padding(.bottom, 16)
            }
            .background(Color.white.opacity(isSelected ? 0.04 : 0.03))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isSelected ? 2 : 1)
            }
            .shadow(color: isSelected ? StarterTheme.violet.opacity(0.14) : .clear, radius: 0)
            .offset(y: isHovering ? -1 : 0)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovering)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    @ViewBuilder
    private var cover: some View {
        if let imagePath = space.imagePath,
           FileManager.default.fileExists(atPath: imagePath),
           let nsImage = NSImage(contentsOfFile: imagePath) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
        } else {
            ZStack {
                RadialGradient(
                    colors: [StarterTheme.violet.opacity(0.18), .clear],
                    center: .top,
                    startRadius: 0,
                    endRadius: 160
                )
                Color.white.opacity(0.03)
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 32))
                    .foregroundStyle(StarterTheme.purpleSoft.opacity(0.65))
            }
        }
    }

    private var borderColor: Color {
        if isSelected {
            return Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.55)
        }
        if isHovering {
            return Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.35)
        }
        return Color.white.opacity(0.08)
    }

    private var projectCountLabel: String {
        space.projectCount == 1 ? "1 project" : "\(space.projectCount) projects"
    }
}

struct SpacesEmptyStateView: View {
    var isCreating: Bool
    let onCreateSpace: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "square.3.layers.3d")
                .font(.system(size: 44))
                .foregroundStyle(StarterTheme.purpleSoft.opacity(0.75))
                .padding(.bottom, 14)

            Text("No spaces yet")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(StarterTheme.foreground)

            Text("Create a space to organize your projects into groups.")
                .font(.system(size: 14))
                .foregroundStyle(Color.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 352)
                .padding(.top, 8)
                .padding(.bottom, 20)

            Button(action: onCreateSpace) {
                HStack(spacing: 8) {
                    if isCreating {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text("Create Space")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [StarterTheme.violet.opacity(0.92), StarterTheme.indigo.opacity(0.88)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(isCreating)
        }
        .frame(maxWidth: .infinity, minHeight: 288)
    }
}

struct CreateSpaceDialogView: View {
    let isPresented: Bool
    var isSubmitting: Bool
    let onClose: () -> Void
    let onSubmit: (String, String?) async -> Void
    let onSelectImage: () -> String?

    @State private var name = ""
    @State private var imagePath: String?
    @State private var imageLabel: String?

    var body: some View {
        if isPresented {
            ZStack {
                Color.black.opacity(0.62)
                    .ignoresSafeArea()
                    .onTapGesture {
                        if !isSubmitting { onClose() }
                    }

                VStack(spacing: 0) {
                    header
                    form
                }
                .frame(width: 384)
                .background {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 18 / 255, green: 18 / 255, blue: 18 / 255), Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                }
            }
            .onAppear {
                name = ""
                imagePath = nil
                imageLabel = nil
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 14))
                    .foregroundStyle(StarterTheme.purpleSoft)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Spaces")
                        .font(.system(size: 11, weight: .semibold))
                        .kerning(0.44)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.white.opacity(0.45))
                    Text("Create space")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                }
            }

            Spacer(minLength: 0)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .disabled(isSubmitting)
        }
        .padding(16)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Name")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))

            TextField("Design, Client work, Experiments...", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.04))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                )
                .padding(.top, 6)
                .disabled(isSubmitting)

            Text("Image (optional)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
                .padding(.top, 16)

            HStack(spacing: 10) {
                Button {
                    if let path = onSelectImage() {
                        imagePath = path
                        imageLabel = URL(fileURLWithPath: path).lastPathComponent
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "photo.badge.plus")
                        Text("Choose image")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.white.opacity(0.04))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    )
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)

                Text(imageLabel ?? "No image selected")
                    .font(.system(size: 12))
                    .foregroundStyle(imageLabel == nil ? Color.white.opacity(0.38) : Color.white.opacity(0.62))
                    .lineLimit(1)
            }
            .padding(.top, 6)

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white.opacity(0.78))
                    .disabled(isSubmitting)

                Button {
                    Task {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        await onSubmit(trimmed, imagePath)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isSubmitting {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text("Create space")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(canSubmit ? StarterTheme.violet : Color.white.opacity(0.12))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit || isSubmitting)
            }
            .padding(.top, 16)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .background(Color.white.opacity(0.02))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct DeleteSpaceDialogView: View {
    let space: Space?
    var isDeleting: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        if let space {
            ZStack {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onCancel)

                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255))
                            .font(.system(size: 18))

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Delete space?")
                                .font(.system(size: 16, weight: .semibold))
                            Text("\(space.name) will be removed. Projects inside it will become unassigned.")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.white.opacity(0.58))
                        }

                        Spacer(minLength: 0)

                        Button(action: onCancel) {
                            Image(systemName: "xmark")
                                .foregroundStyle(Color.white.opacity(0.65))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
                    }

                    HStack {
                        Spacer()
                        Button("Cancel", action: onCancel)
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.white.opacity(0.78))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))

                        Button(action: onConfirm) {
                            HStack(spacing: 6) {
                                if isDeleting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "trash")
                                }
                                Text("Delete space")
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(red: 254 / 255, green: 202 / 255, blue: 202 / 255))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.16))
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255).opacity(0.45), lineWidth: 1))
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isDeleting)
                    }
                    .padding(16)
                }
                .frame(width: 416)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                )
            }
        }
    }
}

struct SpaceDetailPanelView: View {
    let space: Space
    let displayProjects: [Project]
    var isUpdating: Bool
    var isAssigning: Bool
    let onClose: () -> Void
    let onUpdateName: (String) async -> Void
    let onChooseImage: () async -> Void
    let onRemoveImage: () async -> Void
    let onDelete: () -> Void
    let onAssign: (Int) async -> Void
    let onRemove: (Int) async -> Void

    @State private var name: String

    init(
        space: Space,
        displayProjects: [Project],
        isUpdating: Bool,
        isAssigning: Bool,
        onClose: @escaping () -> Void,
        onUpdateName: @escaping (String) async -> Void,
        onChooseImage: @escaping () async -> Void,
        onRemoveImage: @escaping () async -> Void,
        onDelete: @escaping () -> Void,
        onAssign: @escaping (Int) async -> Void,
        onRemove: @escaping (Int) async -> Void
    ) {
        self.space = space
        self.displayProjects = displayProjects
        self.isUpdating = isUpdating
        self.isAssigning = isAssigning
        self.onClose = onClose
        self.onUpdateName = onUpdateName
        self.onChooseImage = onChooseImage
        self.onRemoveImage = onRemoveImage
        self.onDelete = onDelete
        self.onAssign = onAssign
        self.onRemove = onRemove
        _name = State(initialValue: space.name)
    }

    private var projectsInSpace: [Project] {
        displayProjects.filter { $0.spaceId == space.id }
    }

    private var availableProjects: [Project] {
        displayProjects.filter { $0.spaceId != space.id }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(spacing: 0) {
                panelHeader
                ScrollView {
                    VStack(spacing: 14) {
                        coverCard
                        projectsCard
                    }
                    .padding(20)
                }
                panelFooter
            }
            .frame(width: 384)
            .background {
                ZStack {
                    LinearGradient(colors: [StarterTheme.violet.opacity(0.08), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.18))
                    Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)
                }
            }
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
            }
        }
        .onChange(of: space.name) { _, newValue in
            name = newValue
        }
    }

    private var panelHeader: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Space details")
                        .font(.system(size: 11, weight: .semibold))
                        .kerning(0.66)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.white.opacity(0.42))

                    Text(projectsInSpace.count == 1 ? "1 project" : "\(projectsInSpace.count) projects")
                        .font(.system(size: 10, weight: .semibold))
                        .kerning(0.2)
                        .textCase(.uppercase)
                        .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(StarterTheme.violet.opacity(0.22)))
                }

                Text(space.name)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(StarterTheme.foreground)
            }

            Spacer(minLength: 0)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .frame(width: 32, height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.white.opacity(0.04))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    private var coverCard: some View {
        panelCard {
            fieldLabel("Cover image")
            coverPreview
                .padding(.top, 8)

            HStack(spacing: 8) {
                compactButton(title: "Change image", systemImage: "photo.badge.plus", isLoading: isUpdating) {
                    Task { await onChooseImage() }
                }
                if space.imagePath != nil {
                    compactButton(title: "Remove", systemImage: nil, isLoading: isUpdating) {
                        Task { await onRemoveImage() }
                    }
                }
            }
            .padding(.top, 10)

            fieldLabel("Space name")
                .padding(.top, 16)

            HStack(spacing: 8) {
                TextField("Name this space", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.04))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    )
                    .disabled(isUpdating)
                    .onSubmit {
                        Task { await saveNameIfNeeded() }
                    }

                compactButton(title: "Save", systemImage: nil, isLoading: isUpdating) {
                    Task { await saveNameIfNeeded() }
                }
                .disabled(!canSaveName)
            }
            .padding(.top, 8)
        }
    }

    private var projectsCard: some View {
        panelCard {
            fieldLabel("Projects in space")
            if projectsInSpace.isEmpty {
                Text("No projects assigned yet.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .padding(.top, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(projectsInSpace) { project in
                        projectRow(project, isRemove: true) {
                            Task { await onRemove(project.id) }
                        }
                    }
                }
                .padding(.top, 8)
            }

            Divider().opacity(0.12).padding(.vertical, 12)

            fieldLabel("Add projects")
            if availableProjects.isEmpty {
                Text("All projects are already in this space.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .padding(.top, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(availableProjects) { project in
                        projectRow(project, isRemove: false) {
                            Task { await onAssign(project.id) }
                        }
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private var panelFooter: some View {
        Button(action: onDelete) {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                Text("Delete space")
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.28), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .disabled(isUpdating || isAssigning)
        .padding(20)
        .background(Color(red: 7 / 255, green: 7 / 255, blue: 7 / 255).opacity(0.96))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        Group {
            if let imagePath = space.imagePath,
               FileManager.default.fileExists(atPath: imagePath),
               let nsImage = NSImage(contentsOfFile: imagePath) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 20))
                    .foregroundStyle(StarterTheme.purpleSoft.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(16 / 9, contentMode: .fit)
        .background(
            ZStack {
                RadialGradient(colors: [StarterTheme.violet.opacity(0.18), .clear], center: .top, startRadius: 0, endRadius: 140)
                Color.white.opacity(0.03)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func panelCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.03))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        )
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .kerning(0.44)
            .textCase(.uppercase)
            .foregroundStyle(Color.white.opacity(0.42))
    }

    private func projectRow(_ project: Project, isRemove: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(ProjectDisplayLogic.displayName(for: project))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(StarterTheme.foreground)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: action) {
                Group {
                    if isAssigning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: isRemove ? "minus" : "plus")
                    }
                }
                .frame(width: 32, height: 32)
                .foregroundStyle(isRemove ? Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255) : StarterTheme.purpleSoft)
            }
            .buttonStyle(.plain)
            .disabled(isAssigning)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        )
    }

    private func compactButton(title: String, systemImage: String?, isLoading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.82))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.white.opacity(0.04))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }

    private var canSaveName: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != space.name
    }

    private func saveNameIfNeeded() async {
        guard canSaveName else { return }
        await onUpdateName(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
