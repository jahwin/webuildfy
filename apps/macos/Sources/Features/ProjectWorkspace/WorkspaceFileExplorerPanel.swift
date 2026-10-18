import AppKit
import SwiftUI

struct WorkspacePreviewSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 1, next.height > 1 {
            value = next
        }
    }
}

struct WorkspaceFileExplorerPanel: View {
    @Bindable var model: WorkspaceFileExplorerModel
    let project: Project
    var isHiddenForCapture = false
    var previewSize: CGSize
    let onClose: () -> Void
    let onAddContext: (WorkspaceFileEntry) -> Void

    @State private var origin = CGPoint(x: 14, y: 12)
    @State private var dragOrigin: CGPoint?
    @State private var panelSize = CGSize(width: 288, height: 280)
    @State private var panelWindowFrame: CGRect = .zero
    @State private var isSettingsOpen = false
    @State private var menuPath: String?
    @State private var isDragging = false

    var body: some View {
        panel
            .frame(width: panelWidth, alignment: .topLeading)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: PanelSizeKey.self, value: proxy.size)
                }
            }
            .onPreferenceChange(PanelSizeKey.self) { size in
                guard size.width > 1, size.height > 1 else { return }
                panelSize = size
                origin = clamped(origin)
            }
            .background {
                ExplorerPanelFrameReader { panelWindowFrame = $0 }
            }
            .background {
                ExplorerDismissMonitor(isActive: menuPath != nil, panelFrame: panelWindowFrame) {
                    menuPath = nil
                }
            }
            .offset(x: origin.x, y: origin.y)
            .opacity(isHiddenForCapture ? 0 : 1)
            .allowsHitTesting(!isHiddenForCapture)
            .accessibilityHidden(isHiddenForCapture)
            .onAppear {
                model.activate(project)
            }
            .onChange(of: previewSize) { _, _ in
                origin = clamped(origin)
            }
            .onChange(of: model.entries.map(\.path)) { _, _ in
                menuPath = nil
            }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header.zIndex(3)
            meta.zIndex(2)
            toolbar.zIndex(1)
            list
            hint
        }
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.94))
                .shadow(color: Color.black.opacity(0.3), radius: 12, y: 8)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
        .overlayPreferenceValue(ExplorerRowAnchorKey.self) { anchors in
            if let menuPath, let entry = model.entries.first(where: { $0.path == menuPath }), let anchor = anchors[menuPath] {
                GeometryReader { proxy in
                    let rect = proxy[anchor]
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { self.menuPath = nil }
                    ExplorerEntryMenu(
                        entry: entry,
                        onRename: {
                            self.menuPath = nil
                            model.beginRename(entry)
                        },
                        onDelete: {
                            self.menuPath = nil
                            model.pendingDelete = entry
                        },
                        onReveal: {
                            self.menuPath = nil
                            model.reveal(entry)
                        }
                    )
                    .fixedSize()
                    .offset(menuOffset(for: rect, in: proxy.size))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Files")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                ExplorerIconButton(
                    systemImage: "gearshape",
                    isActive: isSettingsOpen || model.showHidden,
                    help: "Explorer settings"
                ) {
                    isSettingsOpen.toggle()
                }
                .popover(isPresented: $isSettingsOpen, arrowEdge: .bottom) {
                    settingsMenu
                }

                ExplorerIconButton(
                    systemImage: "arrow.clockwise",
                    isDisabled: model.isLoading,
                    showsProgress: model.isLoading,
                    help: "Refresh folder"
                ) {
                    model.refresh()
                }

                ExplorerIconButton(systemImage: "xmark", help: "Close file explorer", action: onClose)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 10,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 10,
                style: .continuous
            )
            .fill(Color.white.opacity(0.04))
        }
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
        .accessibilityLabel("Drag file explorer panel")
    }

    private var settingsMenu: some View {
        Toggle(isOn: showHiddenBinding) {
            Text("Show hidden files")
                .font(.system(size: 12))
        }
        .toggleStyle(.checkbox)
        .padding(12)
        .frame(width: 196, alignment: .leading)
    }

    private var showHiddenBinding: Binding<Bool> {
        Binding(
            get: { model.showHidden },
            set: { model.setShowHidden($0) }
        )
    }

    private var meta: some View {
        HStack(spacing: 8) {
            Text(model.projectDisplayName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(1)
                .layoutPriority(1)
                .help(metaProjectHelp)

            if model.showsFolderSwitcher {
                folderSwitcher
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let folder = model.activeFolder, !metaFolderNameMatchesProject(folder.name) {
                Text(folder.name)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
                    .help(folder.path)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    private var metaProjectHelp: String {
        guard let folder = model.activeFolder,
              metaFolderNameMatchesProject(folder.name)
        else { return model.projectDisplayName }
        return folder.path
    }

    private func metaFolderNameMatchesProject(_ folderName: String) -> Bool {
        folderName.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveCompare(
                model.projectDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
            ) == .orderedSame
    }

    private var folderSwitcher: some View {
        let active = model.activeFolder
        return Menu {
            ForEach(model.folders) { folder in
                Button {
                    model.selectFolder(folder.id)
                } label: {
                    if folder.id == model.activeFolderId {
                        Label(folder.name, systemImage: "checkmark")
                    } else {
                        Text(folder.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 11, weight: .medium))
                Text(active?.name ?? "Folder")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(Color.white.opacity(0.82))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background {
                Capsule().fill(Color.white.opacity(0.04))
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
        }
        .menuStyle(.borderlessButton)
        .disabled(model.isLoading)
        .opacity(model.isLoading ? 0.55 : 1)
        .help(active?.path ?? "")
        .accessibilityLabel("Workspace folders")
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            ExplorerIconButton(
                systemImage: "chevron.left",
                size: 22,
                isDisabled: !model.canGoUp || model.isLoading,
                help: "Go up one folder"
            ) {
                closeTransientMenus()
                model.openParentDirectory()
            }

            Text(model.currentFolderLabel)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.58))
                .lineLimit(1)
                .help(model.currentPath)

            Spacer(minLength: 0)

            ExplorerIconButton(
                systemImage: "doc.badge.plus",
                size: 22,
                isDisabled: model.isLoading || model.isNameSubmitting,
                help: "New file in current directory"
            ) {
                closeTransientMenus()
                model.beginCreateFile()
            }

            ExplorerIconButton(
                systemImage: "folder.badge.plus",
                size: 22,
                isDisabled: model.isLoading || model.isNameSubmitting,
                help: "New folder in current directory"
            ) {
                closeTransientMenus()
                model.beginCreateFolder()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    private var list: some View {
        ExplorerFileList(maxHeight: listMaxHeight) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let error = model.error {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(StarterTheme.errorText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }

                if model.error == nil, model.entries.isEmpty, !model.isLoading {
                    Text("This folder is empty.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }

                ForEach(model.entries) { entry in
                    ExplorerEntryRow(
                        entry: entry,
                        isMenuOpen: menuPath == entry.path,
                        onOpen: {
                            closeTransientMenus()
                            model.openEditor(for: entry)
                        },
                        onMenu: {
                            isSettingsOpen = false
                            menuPath = menuPath == entry.path ? nil : entry.path
                        },
                        onAdd: {
                            onAddContext(entry)
                        },
                        onRename: {
                            menuPath = nil
                            model.beginRename(entry)
                        },
                        onDelete: {
                            menuPath = nil
                            model.pendingDelete = entry
                        },
                        onReveal: {
                            menuPath = nil
                            model.reveal(entry)
                        }
                    )
                    .anchorPreference(key: ExplorerRowAnchorKey.self, value: .bounds) { [entry.path: $0] }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var hint: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 11, weight: .medium))
                .padding(.top, 1)
            Text("Click files to edit, folders to open, use + to add context, or the file/folder buttons to create items here.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 9))
        .foregroundStyle(Color.white.opacity(0.42))
        .padding(.horizontal, 12)
        .padding(.top, 7)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if dragOrigin == nil {
                    dragOrigin = origin
                    isDragging = true
                    closeTransientMenus()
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

    private var panelWidth: CGFloat {
        let available = previewSize.width > 1 ? previewSize.width : 288
        return min(288, max(220, available - 28))
    }

    private var panelMaxHeight: CGFloat {
        let available = previewSize.height > 1 ? previewSize.height : 640
        return min(available * 0.52, 512)
    }

    private var listMaxHeight: CGFloat {
        max(72, panelMaxHeight - 148)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        let width = previewSize.width > 1 ? previewSize.width : panelWidth + 28
        let height = previewSize.height > 1 ? previewSize.height : panelMaxHeight + 24
        let maxX = max(0, width - panelSize.width)
        let maxY = max(0, height - panelSize.height)
        return CGPoint(x: min(max(0, point.x), maxX), y: min(max(0, point.y), maxY))
    }

    private func menuOffset(for rect: CGRect, in size: CGSize) -> CGSize {
        let menuWidth: CGFloat = 176
        let menuHeight: CGFloat = 118
        var x = rect.maxX - menuWidth - 6
        x = min(max(8, x), max(8, size.width - menuWidth - 8))
        var y = rect.maxY + 4
        if y + menuHeight > size.height - 8 {
            y = max(8, rect.minY - menuHeight - 4)
        }
        return CGSize(width: x, height: y)
    }

    private func closeTransientMenus() {
        isSettingsOpen = false
        menuPath = nil
    }
}

struct WorkspaceFileExplorerModals: View {
    @Bindable var model: WorkspaceFileExplorerModel

    var body: some View {
        ZStack {
            if model.nameDialog != nil {
                WorkspaceFileNameModal(model: model)
            }
            if model.openFile != nil {
                WorkspaceFileEditorModal(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert(deleteTitle, isPresented: deletePresented) {
            Button("Delete", role: .destructive) {
                guard let entry = model.pendingDelete else { return }
                model.pendingDelete = nil
                Task { await model.delete(entry) }
            }
            Button("Cancel", role: .cancel) {
                model.pendingDelete = nil
            }
        } message: {
            Text(deleteMessage)
        }
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { model.pendingDelete != nil },
            set: { isPresented in
                if !isPresented {
                    model.pendingDelete = nil
                }
            }
        )
    }

    private var deleteTitle: String {
        let name = model.pendingDelete?.name ?? "item"
        return "Delete \"\(name)\"?"
    }

    private var deleteMessage: String {
        let kind = model.pendingDelete?.isDirectory == true ? "folder" : "file"
        return "This \(kind) will be removed from disk. This cannot be undone."
    }
}

private struct ExplorerEntryRow: View {
    let entry: WorkspaceFileEntry
    let isMenuOpen: Bool
    let onOpen: () -> Void
    let onMenu: () -> Void
    let onAdd: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onReveal: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onOpen) {
                HStack(spacing: 7) {
                    ExplorerFileIcon(name: entry.name, isDirectory: entry.isDirectory)
                    Text(entry.name)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if entry.isDirectory {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(entry.isDirectory
                ? "\(entry.name) — click to open, right-click for options, or use + to add context"
                : "\(entry.name) — click to edit, right-click for options, or use + to add context")

            ExplorerIconButton(
                systemImage: "ellipsis",
                isActive: isMenuOpen,
                help: "More options for \(entry.name)"
            ) {
                onMenu()
            }
            .opacity(isHovering || isMenuOpen ? 1 : 0)

            ExplorerAddButton(help: "Add \(entry.name) to coding agent context", action: onAdd)
                .padding(.trailing, 6)
        }
        .background(isHovering ? Color.white.opacity(0.06) : Color.clear)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Rename \(entry.isDirectory ? "folder" : "file")", action: onRename)
            Button("Delete \(entry.isDirectory ? "folder" : "file")", role: .destructive, action: onDelete)
            Divider()
            Button("Reveal in Finder", action: onReveal)
        }
    }
}

private struct ExplorerEntryMenu: View {
    let entry: WorkspaceFileEntry
    let onRename: () -> Void
    let onDelete: () -> Void
    let onReveal: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            menuItem(systemImage: "pencil", title: "Rename \(itemLabel)", action: onRename)
            menuItem(systemImage: "trash", title: "Delete \(itemLabel)", isDanger: true, action: onDelete)
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            menuItem(systemImage: "folder", title: "Reveal in Finder", action: onReveal)
        }
        .padding(6)
        .frame(width: 176)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.98))
                .shadow(color: Color.black.opacity(0.35), radius: 10, y: 8)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
    }

    private var itemLabel: String {
        entry.isDirectory ? "folder" : "file"
    }

    private func menuItem(systemImage: String, title: String, isDanger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isDanger ? StarterTheme.errorText : Color.white.opacity(0.88))
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct WorkspaceFileNameModal: View {
    @Bindable var model: WorkspaceFileExplorerModel
    @State private var value = ""
    @State private var fieldError: String?

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture {
                    model.cancelNameDialog()
                }

            if let dialog = model.nameDialog {
                nameCard(dialog)
                    .id(dialog.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            value = model.nameDialog?.initialValue ?? ""
            fieldError = nil
        }
        .onExitCommand {
            model.cancelNameDialog()
        }
    }

    private func nameCard(_ dialog: WorkspaceFileNameDialog) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: dialog.systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(StarterTheme.purpleSoft)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text("FILE EXPLORER")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.4)
                        .foregroundStyle(Color.white.opacity(0.45))
                    Text(dialog.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                }

                Spacer(minLength: 8)

                ExplorerIconButton(
                    systemImage: "xmark",
                    size: 32,
                    iconSize: 14,
                    isDisabled: model.isNameSubmitting,
                    help: "Close"
                ) {
                    model.cancelNameDialog()
                }
            }
            .padding(16)
            .background(Color.white.opacity(0.03))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(contextLabel(dialog))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.04))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    }
                    .padding(.bottom, 14)

                Text(dialog.fieldLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))

                ExplorerNameField(
                    text: $value,
                    isDisabled: model.isNameSubmitting,
                    onSubmit: { submit(dialog) },
                    onCancel: { model.cancelNameDialog() }
                )
                .frame(height: 20)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.75), lineWidth: 1)
                }
                .padding(.top, 6)

                if let visibleError = fieldError ?? model.nameDialogError {
                    Text(visibleError)
                        .font(.system(size: 12))
                        .foregroundStyle(StarterTheme.errorText)
                        .padding(.top, 8)
                }
            }
            .padding(16)

            HStack {
                Spacer()
                Button("Cancel") {
                    model.cancelNameDialog()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.white.opacity(0.82))
                .disabled(model.isNameSubmitting)

                Button {
                    submit(dialog)
                } label: {
                    HStack(spacing: 6) {
                        if model.isNameSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(dialog.confirmLabel)
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(model.isNameSubmitting ? Color.white.opacity(0.35) : .white)
                    .frame(minWidth: 104)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(model.isNameSubmitting ? Color.white.opacity(0.12) : StarterTheme.violet)
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.isNameSubmitting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Color.white.opacity(0.02))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
        }
        .frame(width: 352)
        .background(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.98))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.55), radius: 32, y: 16)
    }

    private func contextLabel(_ dialog: WorkspaceFileNameDialog) -> String {
        switch dialog {
        case .rename(let entry):
            "Renaming \(entry.isDirectory ? "folder" : "file") in \(model.currentFolderLabel)"
        case .createFile:
            "Creating file in \(model.currentFolderLabel)"
        case .createFolder:
            "Creating folder in \(model.currentFolderLabel)"
        }
    }

    private func submit(_ dialog: WorkspaceFileNameDialog) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            fieldError = "\(dialog.fieldLabel) is required."
            return
        }
        if trimmed.contains("/") || trimmed.contains("\\") {
            fieldError = "Name cannot include path separators."
            return
        }
        if case .rename(let entry) = dialog, trimmed == entry.name.trimmingCharacters(in: .whitespacesAndNewlines) {
            model.cancelNameDialog()
            return
        }
        fieldError = nil
        Task { await model.submitName(trimmed) }
    }
}

private struct WorkspaceFileEditorModal: View {
    @Bindable var model: WorkspaceFileExplorerModel
    @State private var reviewsVoiceUpdate = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()
                .onTapGesture {
                    model.requestCloseEditor()
                }

            GeometryReader { geometry in
                let verticalInset: CGFloat = 55
                let horizontalInset = max(24, geometry.size.width * 0.025)

                VStack(spacing: 0) {
                    editorHeader
                    editorBody
                        .frame(minHeight: 240)
                    editorFooter
                }
                .frame(
                    width: max(360, geometry.size.width - horizontalInset * 2),
                    height: max(320, geometry.size.height - verticalInset * 2)
                )
                .background(Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255).opacity(0.98))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                }
                .shadow(color: Color.black.opacity(0.55), radius: 32, y: 16)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            WorkspaceFileEditorKeyMonitor(
                onSave: {
                    guard !model.isEditorLoading, !model.isEditorSaving, model.isEditorDirty else { return }
                    Task { await model.saveEditor() }
                },
                onClose: { model.requestCloseEditor() },
                onBack: { Task { await model.goBackInEditor() } },
                onForward: { Task { await model.goForwardInEditor() } }
            )
        }
        .alert("You have unsaved changes in one or more files. Close without saving?", isPresented: $model.confirmDiscardEdits) {
            Button("Close", role: .destructive) {
                model.discardEditor()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var editorHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            HStack(spacing: 4) {
                ExplorerIconButton(systemImage: "chevron.left", isDisabled: model.editorHistory.back.isEmpty || model.isEditorNavigating || model.isEditorSaving, help: "Go Back (⌘[)") {
                    Task { await model.goBackInEditor() }
                }
                ExplorerIconButton(systemImage: "chevron.right", isDisabled: model.editorHistory.forward.isEmpty || model.isEditorNavigating || model.isEditorSaving, help: "Go Forward (⌘])") {
                    Task { await model.goForwardInEditor() }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.openFile?.name ?? "File")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                Text(model.openFile?.path ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
                    .help(model.openFile?.path ?? "")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    Task { await model.saveEditor() }
                } label: {
                    HStack(spacing: 4) {
                        if model.isEditorSaving {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text("Save")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.22))
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.isEditorLoading || model.isEditorSaving || !model.isEditorDirty)
                .opacity(model.isEditorLoading || model.isEditorSaving || !model.isEditorDirty ? 0.45 : 1)

                ExplorerIconButton(
                    systemImage: "xmark",
                    isDisabled: model.isEditorSaving,
                    help: "Close file editor"
                ) {
                    model.requestCloseEditor()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    @ViewBuilder
    private var editorBody: some View {
        ZStack {
            Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)
            if model.isEditorLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading file...")
                        .font(.system(size: 12))
                }
                .foregroundStyle(Color.white.opacity(0.62))
            } else if let editorError = model.editorError, model.editorContent.isEmpty {
                Text(editorError)
                    .font(.system(size: 12))
                    .foregroundStyle(StarterTheme.errorText)
                    .multilineTextAlignment(.center)
                    .padding(16)
            } else {
                WorkspaceCodeEditor(
                    text: Binding(
                        get: { model.editorContent },
                        set: { model.applyTypedEditorText($0, generation: model.editorTextSource.appliedGeneration) }
                    ),
                    fileName: model.openFile?.name ?? "",
                    filePath: model.openFile?.path ?? "",
                    contentGeneration: model.editorGeneration,
                    textSource: model.editorTextSource,
                    onTyping: { model.noteEditorTyping() },
                    navigation: model.editorNavigation,
                    reveal: model.editorNavigation.reveal,
                    lookup: { offset, query in try await model.symbolLocations(offset: offset, query: query) },
                    onNavigate: { location in Task { await model.goToSymbol(location) } }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var editorFooter: some View {
        HStack {
            Text(model.editorNavigation.selectionStatus)
                .help("Voice requests use this cursor position and the exact selected text.")
            Text(footerStatus)
                .foregroundStyle(footerColor)
                .lineLimit(1)
                .help(footerStatus)
            if model.pendingVoiceDiskContent != nil {
                Button("Review update") { reviewsVoiceUpdate = true }
                    .popover(isPresented: $reviewsVoiceUpdate) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("The agent updated this file while you kept editing.").font(.headline)
                            Text("Your draft is preserved. Review the updated file below, then choose which version to keep in the editor.")
                            ScrollView {
                                Text(String((model.pendingVoiceDiskContent ?? "").prefix(50_000)))
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(height: 280)
                            if (model.pendingVoiceDiskContent?.count ?? 0) > 50_000 { Text("Preview limited to the first 50,000 characters.").font(.caption) }
                            HStack {
                                Button("Keep My Draft") { model.resolveVoiceDiskChange(useUpdatedFile: false); reviewsVoiceUpdate = false }
                                Button("Use Agent Version") { model.resolveVoiceDiskChange(useUpdatedFile: true); reviewsVoiceUpdate = false }
                            }
                        }.padding(16).frame(width: 560)
                    }
            }
            if model.visitedEditorFiles.count > 1 {
                Menu("Open files (\(model.visitedEditorFiles.count))") {
                    ForEach(model.visitedEditorFiles, id: \.path) { file in
                        Button("\(model.editorFileIsDirty(file.path) ? "● " : "")\(file.path)") {
                            Task { await model.revisitEditorFile(file) }
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.isEditorNavigating || model.isEditorSaving)
            }
            Spacer()
            Text("⌘S Save and format · F12 Definition")
                .help("⌘S saves and formats the file. ⌘-click or F12: definition. ⇧F12: references. ⌘[ / ⌘]: back and forward.")
        }
        .font(.system(size: 10))
        .foregroundStyle(Color.white.opacity(0.45))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.02))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var footerStatus: String {
        if model.pendingVoiceDiskContent != nil { return "Updated file needs review" }
        if let editorError = model.editorError, !model.editorContent.isEmpty {
            return editorError
        }
        if model.isEditorNavigating { return "Opening symbol…" }
        let count = model.unsavedEditorFileCount
        return count > 0 ? "Unsaved changes in \(count) file\(count == 1 ? "" : "s")" : "All changes saved"
    }

    private var footerColor: Color {
        if model.editorError != nil, !model.editorContent.isEmpty {
            return StarterTheme.errorText
        }
        if model.hasUnsavedEditorChanges {
            return Color(red: 252 / 255, green: 211 / 255, blue: 77 / 255)
        }
        return Color.white.opacity(0.45)
    }
}

private struct ExplorerAddButton: View {
    var help: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHovering ? Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) : StarterTheme.purpleSoft)
                .frame(width: 24, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(isHovering ? 0.34 : 0.14))
                }
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { isHovering = $0 }
    }
}

private struct ExplorerFileList<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder var content: () -> Content
    @State private var contentHeight: CGFloat = 48

    var body: some View {
        ScrollView {
            content()
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: ExplorerListHeightKey.self, value: proxy.size.height)
                    }
                }
        }
        .frame(height: min(max(contentHeight, 48), maxHeight))
        .onPreferenceChange(ExplorerListHeightKey.self) { height in
            if height > 1 {
                contentHeight = height
            }
        }
    }
}

private struct ExplorerIconButton: View {
    let systemImage: String
    var size: CGFloat = 24
    var iconSize: CGFloat = 12
    var isActive = false
    var isDisabled = false
    var showsProgress = false
    var help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if showsProgress {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .medium))
                }
            }
            .foregroundStyle(Color.white.opacity(isActive ? 0.95 : 0.78))
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(isActive ? 0.14 : (isHovering && !isDisabled ? 0.12 : 0.06)))
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled && !showsProgress ? 0.4 : 1)
        .help(help)
        .accessibilityLabel(help)
        .onHover { isHovering = $0 }
    }
}

private struct ExplorerFileIcon: View {
    let name: String
    let isDirectory: Bool

    var body: some View {
        let icon = WorkspaceFileIcon.descriptor(name: name, isDirectory: isDirectory)
        Image(systemName: icon.symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(icon.color)
            .frame(width: 14, height: 14)
    }
}

private enum WorkspaceFileIcon {
    static func descriptor(name: String, isDirectory: Bool) -> (symbol: String, color: Color) {
        if isDirectory {
            return ("folder.fill", tone(.folder))
        }

        let normalized = name.lowercased()
        if let match = filenameIcons[normalized] {
            return match
        }
        if let match = extensionIcons[fileExtension(name)] {
            return match
        }
        return ("doc", tone(.default))
    }

    private static func tone(_ kind: Kind) -> Color {
        switch kind {
        case .folder: Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
        case .code: Color(red: 96 / 255, green: 165 / 255, blue: 250 / 255)
        case .web: Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255)
        case .style: Color(red: 192 / 255, green: 132 / 255, blue: 252 / 255)
        case .data: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)
        case .config: Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255)
        case .image: Color(red: 244 / 255, green: 114 / 255, blue: 182 / 255)
        case .media: Color(red: 251 / 255, green: 113 / 255, blue: 133 / 255)
        case .document: Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255)
        case .archive: Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
        case .secret: Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255)
        case .default: Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.85)
        }
    }

    private enum Kind {
        case folder, code, web, style, data, config, image, media, document, archive, secret, `default`
    }

    private static let extensionIcons: [String: (String, Color)] = {
        var map = [String: (String, Color)]()
        let code = ["js", "jsx", "ts", "tsx", "mjs", "cjs", "py", "rb", "go", "rs", "java", "kt", "swift", "php", "cs", "cpp", "c", "h", "vue", "svelte"]
        for ext in code { map[ext] = ("chevron.left.forwardslash.chevron.right", tone(.code)) }
        map["html"] = ("globe", tone(.web))
        map["htm"] = ("globe", tone(.web))
        for ext in ["css", "scss", "sass", "less"] { map[ext] = ("paintpalette.fill", tone(.style)) }
        map["json"] = ("curlybraces", tone(.data))
        for ext in ["yaml", "yml", "toml"] { map[ext] = ("curlybraces", tone(.config)) }
        map["xml"] = ("curlybraces", tone(.data))
        for ext in ["sql", "prisma"] { map[ext] = ("cylinder", tone(.data)) }
        for ext in ["graphql", "gql"] { map[ext] = ("curlybraces", tone(.data)) }
        map["env"] = ("lock.fill", tone(.secret))
        for ext in ["md", "mdx", "txt"] { map[ext] = ("doc.text", tone(.document)) }
        for ext in ["pdf", "doc", "docx"] { map[ext] = ("doc.richtext", tone(.document)) }
        for ext in ["png", "jpg", "jpeg", "gif", "webp", "svg", "ico"] { map[ext] = ("photo", tone(.image)) }
        for ext in ["mp4", "mov", "webm"] { map[ext] = ("film", tone(.media)) }
        for ext in ["mp3", "wav"] { map[ext] = ("waveform", tone(.media)) }
        for ext in ["csv", "xls", "xlsx"] { map[ext] = ("tablecells", tone(.data)) }
        for ext in ["zip", "tar", "gz"] { map[ext] = ("archivebox", tone(.archive)) }
        for ext in ["sh", "bash", "zsh"] { map[ext] = ("terminal", tone(.code)) }
        return map
    }()

    private static let filenameIcons: [String: (String, Color)] = [
        "package.json": ("shippingbox", tone(.config)),
        "pnpm-lock.yaml": ("lock.fill", tone(.config)),
        "package-lock.json": ("lock.fill", tone(.config)),
        "yarn.lock": ("lock.fill", tone(.config)),
        ".gitignore": ("gearshape", tone(.config)),
        ".env": ("lock.fill", tone(.secret)),
        ".env.local": ("lock.fill", tone(.secret)),
        ".env.example": ("lock.fill", tone(.secret)),
        "dockerfile": ("gearshape", tone(.config)),
        "docker-compose.yml": ("gearshape", tone(.config)),
        "docker-compose.yaml": ("gearshape", tone(.config)),
        "readme.md": ("doc.text", tone(.document)),
        "license": ("doc.text", tone(.document)),
        "license.md": ("doc.text", tone(.document)),
        "tsconfig.json": ("gearshape", tone(.config)),
        "vite.config.ts": ("gearshape", tone(.config)),
        "vite.config.js": ("gearshape", tone(.config)),
        "eslint.config.js": ("gearshape", tone(.config)),
        "prettier.config.js": ("gearshape", tone(.config)),
    ]

    private static func fileExtension(_ name: String) -> String {
        guard let lastDot = name.lastIndex(of: "."), lastDot != name.startIndex, name.index(after: lastDot) != name.endIndex else {
            return ""
        }
        return name[name.index(after: lastDot)...].lowercased()
    }
}

private struct ExplorerNameField: NSViewRepresentable {
    @Binding var text: String
    var isDisabled: Bool
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit, onCancel: onCancel)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .white.withAlphaComponent(0.92)
        field.appearance = NSAppearance(named: .darkAqua)
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onCancel = onCancel
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.isEnabled = !isDisabled
        if !context.coordinator.didFocus {
            context.coordinator.didFocus = true
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                nsView.currentEditor()?.selectAll(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onSubmit: () -> Void
        var onCancel: () -> Void
        var didFocus = false

        init(text: Binding<String>, onSubmit: @escaping () -> Void, onCancel: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
            self.onCancel = onCancel
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                onCancel()
                return true
            }
            return false
        }
    }
}

private struct ExplorerPanelFrameReader: NSViewRepresentable {
    var onChange: (CGRect) -> Void

    func makeNSView(context: Context) -> FrameView {
        let view = FrameView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: FrameView, context: Context) {
        nsView.onChange = onChange
        nsView.report()
    }

    final class FrameView: NSView {
        var onChange: (CGRect) -> Void = { _ in }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            report()
        }

        func report() {
            guard window != nil else { return }
            onChange(convert(bounds, to: nil))
        }
    }
}

private struct ExplorerDismissMonitor: NSViewRepresentable {
    var isActive: Bool
    var panelFrame: CGRect
    var onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismiss: onDismiss)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.start()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.panelFrame = panelFrame
        context.coordinator.onDismiss = onDismiss
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var isActive = false
        var panelFrame: CGRect = .zero
        var onDismiss: () -> Void
        var monitor: Any?

        init(onDismiss: @escaping () -> Void) {
            self.onDismiss = onDismiss
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, self.isActive else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 53 {
                        let dismiss = self.onDismiss
                        DispatchQueue.main.async(execute: dismiss)
                        return nil
                    }
                    return event
                }
                guard event.window != nil, self.panelFrame.width > 1, !self.panelFrame.contains(event.locationInWindow) else {
                    return event
                }
                let dismiss = self.onDismiss
                DispatchQueue.main.async(execute: dismiss)
                return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }
}

private struct ExplorerListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct PanelSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 1, next.height > 1 {
            value = next
        }
    }
}

private struct ExplorerRowAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}
