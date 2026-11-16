import AppKit
import Foundation
import Observation

struct WorkspaceFileEntry: Identifiable, Equatable, Sendable {
    let name: String
    let path: String
    let isDirectory: Bool

    var id: String { path }
}

struct WorkspaceFileTarget: Equatable, Sendable {
    var path: String
    var name: String
}

enum WorkspaceFileNameDialog: Equatable, Identifiable {
    case rename(WorkspaceFileEntry)
    case createFile
    case createFolder

    var id: String {
        switch self {
        case .rename(let entry):
            "rename:\(entry.path)"
        case .createFile:
            "create-file"
        case .createFolder:
            "create-folder"
        }
    }

    var title: String {
        switch self {
        case .rename: "Rename item"
        case .createFile: "New file"
        case .createFolder: "New folder"
        }
    }

    var fieldLabel: String {
        switch self {
        case .rename: "New name"
        case .createFile: "File name"
        case .createFolder: "Folder name"
        }
    }

    var confirmLabel: String {
        switch self {
        case .rename: "Rename"
        case .createFile: "Create file"
        case .createFolder: "Create folder"
        }
    }

    var systemImage: String {
        switch self {
        case .rename: "pencil"
        case .createFile: "doc.badge.plus"
        case .createFolder: "folder.badge.plus"
        }
    }

    var initialValue: String {
        switch self {
        case .rename(let entry): entry.name
        case .createFile, .createFolder: ""
        }
    }
}

struct ProjectDirectoryListing: Sendable {
    var path: String
    var entries: [WorkspaceFileEntry]
}

struct ProjectFileContents: Sendable {
    var target: WorkspaceFileTarget
    var content: String
}

struct ProjectFileExplorerError: Error, Sendable {
    var message: String
}

enum ProjectFileExplorerService {
    static let maxReadBytes = 2 * 1024 * 1024

    private static let skippedDirectoryNames: Set<String> = [
        "node_modules",
        ".git",
        "dist",
        "build",
        ".next",
        "coverage",
        ".turbo",
        "__pycache__",
        ".cache",
        "out",
    ]

    private static let nonTextExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "ico", "bmp",
        "mp4", "mov", "webm", "mp3", "wav", "ogg",
        "zip", "tar", "gz", "7z", "rar",
        "pdf", "doc", "docx", "xls", "xlsx",
        "woff", "woff2", "ttf", "eot",
        "exe", "dll", "so", "dylib", "bin", "wasm",
    ]

    static func expandedPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        return (trimmed as NSString).expandingTildeInPath
    }

    /// Collapse `.` / `..` and trim trailing slashes without following symlinks or firmlinks.
    /// Matches Node `path.resolve` / `path.join`, not `fs.realpath`.
    static func normalizePath(_ path: String) -> String {
        let expanded = expandedPath(path)
        guard !expanded.isEmpty else { return expanded }

        let components = (expanded as NSString).pathComponents
        var stack: [String] = []
        for component in components {
            if component == "." { continue }
            if component == ".." {
                if stack.count > 1 { stack.removeLast() }
                continue
            }
            stack.append(component)
        }
        if stack.isEmpty { return "/" }
        return trimTrailingSlash(NSString.path(withComponents: stack))
    }

    static func canonicalPath(_ path: String) -> String {
        let normalized = normalizePath(path)
        guard !normalized.isEmpty else { return normalized }
        return trimTrailingSlash((normalized as NSString).resolvingSymlinksInPath)
    }

    static func standardize(_ path: String) -> String {
        normalizePath(path)
    }

    static func isPath(_ path: String, within roots: [String]) -> Bool {
        let pathVariants = containmentVariants(path)
        return roots.contains { root in
            containmentVariants(root).contains { base in
                pathVariants.contains { candidate in
                    isContained(candidate, in: base)
                }
            }
        }
    }

    static func join(_ parentDirectory: String, _ name: String) -> String {
        normalizePath((parentDirectory as NSString).appendingPathComponent(name))
    }

    private static func trimTrailingSlash(_ path: String) -> String {
        if path.count > 1, path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }

    private static func isContained(_ path: String, in root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    private static func containmentVariants(_ path: String) -> [String] {
        var seen = Set<String>()
        var variants: [String] = []

        func add(_ raw: String) {
            let value = normalizePath(raw)
            guard !value.isEmpty, !seen.contains(value) else { return }
            seen.insert(value)
            variants.append(value)
        }

        add(path)
        add(canonicalPath(path))
        add((path as NSString).standardizingPath)

        for current in variants {
            if current.hasPrefix("/private/") {
                add(String(current.dropFirst("/private".count)))
            } else if current.hasPrefix("/") {
                add("/private" + current)
            }

            let dataPrefix = "/System/Volumes/Data"
            if current.hasPrefix(dataPrefix) {
                add(String(current.dropFirst(dataPrefix.count)))
            } else if current.hasPrefix("/") {
                add(dataPrefix + current)
            }
        }

        return variants
    }

    static func folders(for project: Project) -> [ProjectWorkspaceMember] {
        if let members = project.workspace?.projects, !members.isEmpty {
            return members
        }
        guard !project.path.isEmpty else { return [] }
        return [
            ProjectWorkspaceMember(
                id: project.id,
                name: project.name,
                path: project.path,
                createdAt: project.createdAt
            ),
        ]
    }

    static func roots(for project: Project) -> [String] {
        var paths = [String]()
        if !project.path.isEmpty {
            paths.append(project.path)
        }
        for member in project.workspace?.projects ?? [] where !member.path.isEmpty {
            paths.append(member.path)
        }

        var unique = [String]()
        for path in paths {
            let normalized = normalizePath(path)
            if !normalized.isEmpty, !unique.contains(normalized) {
                unique.append(normalized)
            }
        }
        return unique
    }

    static func listDirectory(directoryPath: String, roots: [String], showHidden: Bool) throws -> ProjectDirectoryListing {
        guard !roots.isEmpty else {
            throw ProjectFileExplorerError(message: "Project path is not configured.")
        }

        let targetPath = normalizePath(directoryPath.isEmpty ? roots[0] : directoryPath)
        guard isPath(targetPath, within: roots) else {
            throw ProjectFileExplorerError(message: "Path is outside the project workspace.")
        }

        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDirectory)
        if !exists {
            throw ProjectFileExplorerError(message: "Directory not found.")
        }
        if !isDirectory.boolValue {
            throw ProjectFileExplorerError(message: "Path is not a directory.")
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: targetPath)
        var entries = [WorkspaceFileEntry]()
        for name in names {
            let childPath = join(targetPath, name)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: childPath, isDirectory: &isDirectory) else {
                continue
            }
            var isLink = false
            if let attrs = try? FileManager.default.attributesOfItem(atPath: childPath) {
                isLink = (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
            }
            let isDir = isDirectory.boolValue && !isLink
            if shouldSkip(name: name, isDirectory: isDir, showHidden: showHidden) {
                continue
            }
            entries.append(
                WorkspaceFileEntry(
                    name: name,
                    path: childPath,
                    isDirectory: isDir
                )
            )
        }

        entries.sort { left, right in
            if left.isDirectory != right.isDirectory {
                return left.isDirectory && !right.isDirectory
            }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }

        return ProjectDirectoryListing(path: targetPath, entries: entries)
    }

    static func readFile(filePath: String, roots: [String]) throws -> ProjectFileContents {
        let targetPath = try assertEntry(filePath, roots: roots, requireExists: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDirectory) else {
            throw ProjectFileExplorerError(message: "File not found.")
        }
        if isDirectory.boolValue {
            throw ProjectFileExplorerError(message: "Path is not a file.")
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: targetPath)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        if size > maxReadBytes {
            throw ProjectFileExplorerError(
                message: "File is too large to open (\(Int(ceil(Double(size) / 1024))) KB). Max size is \(maxReadBytes / 1024) KB."
            )
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: targetPath))
        let name = URL(fileURLWithPath: targetPath).lastPathComponent
        if isLikelyBinary(name: name, data: data) {
            throw ProjectFileExplorerError(message: "This file looks binary and cannot be edited here.")
        }

        return ProjectFileContents(
            target: WorkspaceFileTarget(path: targetPath, name: name),
            content: String(decoding: data, as: UTF8.self)
        )
    }

    static func writeFile(filePath: String, roots: [String], content: String) throws -> WorkspaceFileTarget {
        let targetPath = try assertEntry(filePath, roots: roots, requireExists: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ProjectFileExplorerError(message: "Path is not a file.")
        }
        try content.write(to: URL(fileURLWithPath: targetPath), atomically: true, encoding: .utf8)
        return WorkspaceFileTarget(path: targetPath, name: URL(fileURLWithPath: targetPath).lastPathComponent)
    }

    static func rename(entryPath: String, newName: String, roots: [String]) throws -> WorkspaceFileTarget {
        let name = try sanitize(newName)
        let targetPath = try assertEntry(entryPath, roots: roots, requireExists: true)
        if isProjectRoot(targetPath, roots: roots) {
            throw ProjectFileExplorerError(message: "Cannot rename the project root folder.")
        }

        let destination = join((targetPath as NSString).deletingLastPathComponent, name)

        if destination == targetPath {
            return WorkspaceFileTarget(path: targetPath, name: name)
        }
        if FileManager.default.fileExists(atPath: destination) {
            throw ProjectFileExplorerError(message: "An item with that name already exists.")
        }

        try FileManager.default.moveItem(atPath: targetPath, toPath: destination)
        return WorkspaceFileTarget(path: destination, name: name)
    }

    static func delete(entryPath: String, roots: [String]) throws {
        let targetPath = try assertEntry(entryPath, roots: roots, requireExists: true)
        if isProjectRoot(targetPath, roots: roots) {
            throw ProjectFileExplorerError(message: "Cannot delete the project root folder.")
        }
        try FileManager.default.removeItem(atPath: targetPath)
    }

    static func createFile(directoryPath: String, fileName: String, roots: [String]) throws -> WorkspaceFileTarget {
        let name = try sanitize(fileName)
        let parent = try assertDirectory(directoryPath, roots: roots)
        let destination = join(parent, name)
        if FileManager.default.fileExists(atPath: destination) {
            throw ProjectFileExplorerError(message: "An item with that name already exists.")
        }
        try Data().write(to: URL(fileURLWithPath: destination), options: .atomic)
        return WorkspaceFileTarget(path: destination, name: name)
    }

    static func createFolder(directoryPath: String, folderName: String, roots: [String]) throws -> WorkspaceFileTarget {
        let name = try sanitize(folderName)
        let parent = try assertDirectory(directoryPath, roots: roots)
        let destination = join(parent, name)
        if FileManager.default.fileExists(atPath: destination) {
            throw ProjectFileExplorerError(message: "An item with that name already exists.")
        }
        try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: false)
        return WorkspaceFileTarget(path: destination, name: name)
    }

    static func parentPath(of path: String) -> String? {
        let normalized = normalizePath(path)
        guard !normalized.isEmpty, normalized != "/" else { return nil }
        let parent = normalizePath((normalized as NSString).deletingLastPathComponent)
        if parent.isEmpty || parent == normalized { return nil }
        return parent
    }

    private static func isProjectRoot(_ path: String, roots: [String]) -> Bool {
        let normalized = normalizePath(path)
        let canonical = canonicalPath(path)
        return roots.contains { root in
            normalized == normalizePath(root) || canonical == canonicalPath(root)
        }
    }

    private static func shouldSkip(name: String, isDirectory: Bool, showHidden: Bool) -> Bool {
        if !showHidden, name.hasPrefix(".") {
            return true
        }
        return isDirectory && skippedDirectoryNames.contains(name)
    }

    private static func sanitize(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            throw ProjectFileExplorerError(message: "Invalid name.")
        }
        if trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("\0") {
            throw ProjectFileExplorerError(message: "Name cannot contain path separators.")
        }
        return trimmed
    }

    private static func assertEntry(_ path: String, roots: [String], requireExists: Bool) throws -> String {
        guard !roots.isEmpty else {
            throw ProjectFileExplorerError(message: "Project path is not configured.")
        }
        let targetPath = normalizePath(path)
        guard isPath(targetPath, within: roots) else {
            throw ProjectFileExplorerError(message: "Path is outside the project workspace.")
        }
        if requireExists, !FileManager.default.fileExists(atPath: targetPath) {
            throw ProjectFileExplorerError(message: "Path not found.")
        }
        return targetPath
    }

    private static func assertDirectory(_ path: String, roots: [String]) throws -> String {
        let targetPath = try assertEntry(path, roots: roots, requireExists: false)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDirectory)
        if !exists {
            throw ProjectFileExplorerError(message: "Directory not found.")
        }
        if !isDirectory.boolValue {
            throw ProjectFileExplorerError(message: "Path is not a directory.")
        }
        return targetPath
    }

    private static func isLikelyBinary(name: String, data: Data) -> Bool {
        let extensionName = fileExtension(name)
        if !extensionName.isEmpty, nonTextExtensions.contains(extensionName) {
            return true
        }
        return data.prefix(4096).contains(0)
    }

    private static func fileExtension(_ name: String) -> String {
        let lastDot = name.lastIndex(of: ".")
        guard let lastDot, lastDot != name.startIndex, name.index(after: lastDot) != name.endIndex else {
            return ""
        }
        return name[name.index(after: lastDot)...].lowercased()
    }
}

@MainActor
@Observable
final class WorkspaceFileExplorerModel {
    var projectDisplayName = "Project"
    var folders: [ProjectWorkspaceMember] = []
    var activeFolderId: Int = 0
    var currentPath = ""
    var entries: [WorkspaceFileEntry] = []
    var isLoading = false
    var error: String?
    var showHidden = false

    var nameDialog: WorkspaceFileNameDialog?
    var nameDialogError: String?
    var isNameSubmitting = false

    var openFile: WorkspaceFileTarget? {
        didSet {
            if let path = openFile?.path, !editorTabPaths.contains(path) {
                editorTabPaths.append(path)
            }
        }
    }
    /// The open buffer. Ignored by SwiftUI so typing does not rebuild the editor on every character.
    @ObservationIgnored var editorContent = "" {
        didSet {
            guard editorContent != oldValue else { return }
            editorContentRevision &+= 1
            if !applyingTypedEditorText { editorGeneration &+= 1 }
            refreshEditorDirty()
        }
    }
    @ObservationIgnored var editorSavedContent = "" {
        didSet { refreshEditorDirty() }
    }
    private(set) var isEditorDirty = false
    /// Bumps when the buffer is replaced from outside the text view, so the editor reloads that text.
    var editorGeneration = 0 {
        didSet { if editorGeneration != oldValue { consumedEditorRevision = 0 } }
    }
    let editorTextSource = WorkspaceEditorTextSource()
    @ObservationIgnored private var applyingTypedEditorText = false
    @ObservationIgnored private var forcedEditorDirty: Bool?
    @ObservationIgnored private var consumedEditorRevision = 0
    @ObservationIgnored private var editorContentRevision = 0
    var isEditorLoading = false
    var isEditorSaving = false
    var editorError: String?
    private(set) var editorLoadError: String?
    var confirmDiscardEdits = false
    private(set) var tabPendingDiscard: WorkspaceFileTarget?

    let editorNavigation = WorkspaceEditorNavigation()
    var editorHistory = WorkspaceNavigationHistory()
    var isEditorNavigating = false
    private var editorTabPaths: [String] = []
    private var editorDrafts: [String: WorkspaceEditorDraft] = [:]
    private let symbolService = WorkspaceSymbolService()
    private var editorSession = UUID()
    private var scopeTask: Task<Void, Never>?
    private var scopePath: String?
    private var scopeRevision = -1
    private var editorScopes: [WorkspaceCodeScope] = []
    private var scopeStatus = "Function information is being prepared."
    private var voiceDiskChanges: [String: String] = [:]
    var pendingVoiceDiskContent: String? {
        get { openFile.flatMap { voiceDiskChanges[$0.path] } }
        set { if let path = openFile?.path { voiceDiskChanges[path] = newValue } }
    }


    var hasUnsavedEditorChanges: Bool {
        isEditorDirty || editorDrafts.values.contains { $0.target.path != openFile?.path && $0.isDirty }
    }

    var visitedEditorFiles: [WorkspaceFileTarget] {
        editorTabPaths.compactMap { path in
            path == openFile?.path ? openFile : editorDrafts[path]?.target
        }
    }

    var isEditorBusy: Bool {
        isEditorLoading || isEditorSaving || isEditorNavigating || isNameSubmitting || isDeleting
    }

    func editorFileIsDirty(_ path: String) -> Bool {
        path == openFile?.path ? isEditorDirty : editorDrafts[path]?.isDirty == true
    }

    func revisitEditorFile(_ target: WorkspaceFileTarget) async {
        guard target.path != openFile?.path, editorDrafts[target.path] != nil else { return }
        let visit = editorDrafts[target.path].map { WorkspaceEditorVisit(path: target.path, position: $0.position) }
        await navigateEditor(path: target.path, destination: nil, visit: visit, direction: 0)
    }

    var unsavedEditorFileCount: Int {
        editorDrafts.values.filter { $0.target.path != openFile?.path && $0.isDirty }.count + (isEditorDirty ? 1 : 0)
    }

    var pendingDelete: WorkspaceFileEntry?
    private(set) var isDeleting = false

    private var roots: [String] = []
    private var loadToken = 0

    var activeFolder: ProjectWorkspaceMember? {
        folders.first { $0.id == activeFolderId }
    }

    var showsFolderSwitcher: Bool {
        folders.count > 1
    }

    var canGoUp: Bool {
        guard let root = activeFolder?.path, !currentPath.isEmpty else { return false }
        return ProjectFileExplorerService.standardize(currentPath) != ProjectFileExplorerService.standardize(root)
    }

    var currentFolderLabel: String {
        guard let folder = activeFolder else { return "" }
        let current = ProjectFileExplorerService.standardize(currentPath)
        let root = ProjectFileExplorerService.standardize(folder.path)
        if current.isEmpty || current == root {
            return folder.name
        }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard current.hasPrefix(prefix) else { return folder.name }
        let relative = String(current.dropFirst(prefix.count))
        return relative.isEmpty ? folder.name : relative
    }

    var presentsModal: Bool {
        nameDialog != nil || pendingDelete != nil
    }

    func activate(_ project: Project) {
        let nextFolders = ProjectFileExplorerService.folders(for: project)
        let nextRoots = ProjectFileExplorerService.roots(for: project)
        let sameWorkspace = folders == nextFolders && roots == nextRoots && !currentPath.isEmpty
        projectDisplayName = ProjectDisplayLogic.displayName(for: project)
        folders = nextFolders
        roots = nextRoots

        guard let folder = folders.first(where: { $0.id == project.id }) ?? folders.first else {
            error = "Project path is not configured."
            entries = []
            currentPath = ""
            return
        }

        if sameWorkspace, folders.contains(where: { $0.id == activeFolderId }) {
            return
        }

        nameDialog = nil
        nameDialogError = nil
        isNameSubmitting = false
        clearEditorSession()
        editorError = nil
        confirmDiscardEdits = false
        pendingDelete = nil
        activeFolderId = folder.id
        let root = ProjectFileExplorerService.normalizePath(folder.path)
        currentPath = root
        Task { await load(root) }
    }

    func setShowHidden(_ show: Bool) {
        showHidden = show
        Task { await load(currentPath) }
    }

    func selectFolder(_ id: Int) {
        guard let folder = folders.first(where: { $0.id == id }) else { return }
        activeFolderId = id
        Task { await load(ProjectFileExplorerService.normalizePath(folder.path)) }
    }

    func openDirectory(_ path: String) {
        Task { await load(path) }
    }

    func openParentDirectory() {
        guard canGoUp, let parent = ProjectFileExplorerService.parentPath(of: currentPath) else { return }
        Task { await load(parent) }
    }

    func refresh() {
        Task { await load(currentPath) }
    }

    func openFile(at path: String) {
        let standardized = ProjectFileExplorerService.standardize(path)
        guard ProjectFileExplorerService.isPath(standardized, within: roots) else {
            error = "Path is outside the project workspace."
            return
        }
        let url = URL(fileURLWithPath: standardized)
        let name = url.lastPathComponent
        Task {
            await load(url.deletingLastPathComponent().path)
            await loadEditor(WorkspaceFileTarget(path: standardized, name: name))
        }
    }

    func openEditor(for entry: WorkspaceFileEntry) {
        guard !entry.isDirectory else {
            openDirectory(entry.path)
            return
        }
        Task { await loadEditor(WorkspaceFileTarget(path: entry.path, name: entry.name)) }
    }

    func requestCloseEditor() {
        guard !isEditorSaving, !isEditorNavigating, !isNameSubmitting, !isDeleting else { return }
        pullLiveEditorText()
        tabPendingDiscard = nil
        if hasUnsavedEditorChanges {
            confirmDiscardEdits = true
            return
        }
        clearEditorSession()
    }

    func requestCloseEditorTab(_ target: WorkspaceFileTarget) async {
        guard !isEditorBusy, editorTabPaths.contains(target.path) else { return }
        pullLiveEditorText()
        if editorFileIsDirty(target.path) {
            tabPendingDiscard = target
            confirmDiscardEdits = true
        } else {
            await closeEditorTabs([target.path])
        }
    }

    func cancelDiscardEdits() {
        confirmDiscardEdits = false
        tabPendingDiscard = nil
    }

    func confirmEditorDiscard() async {
        let target = tabPendingDiscard
        cancelDiscardEdits()
        if let target {
            guard !isEditorBusy else { return }
            await closeEditorTabs([target.path])
        } else {
            discardEditor()
        }
    }

    func discardEditor() {
        cancelDiscardEdits()
        clearEditorSession()
    }

    private func closeEditorTabs(_ paths: Set<String>) async {
        if let activePath = openFile?.path, paths.contains(activePath) {
            let index = editorTabPaths.firstIndex(of: activePath) ?? 0
            let next = editorTabPaths.dropFirst(index + 1).first { !paths.contains($0) }
                ?? editorTabPaths.prefix(index).last { !paths.contains($0) }
            guard let next, let draft = editorDrafts[next] else {
                clearEditorSession()
                return
            }
            await revisitEditorFile(draft.target)
            guard openFile?.path != activePath else { return }
        }
        editorTabPaths.removeAll { paths.contains($0) }
        for path in paths {
            editorDrafts[path] = nil
            voiceDiskChanges[path] = nil
        }
        editorHistory.updatePaths { paths.contains($0) ? nil : $0 }
    }

    private func clearEditorSession() {
        editorSession = UUID()
        openFile = nil
        editorContent = ""
        editorSavedContent = ""
        isEditorLoading = false
        isEditorSaving = false
        isEditorNavigating = false
        editorLoadError = nil
        editorError = nil
        editorTabPaths.removeAll()
        editorDrafts.removeAll()
        editorHistory = WorkspaceNavigationHistory()
        scopeTask?.cancel()
        scopeTask = nil
        scopePath = nil
        scopeRevision = -1
        editorScopes = []
        voiceDiskChanges.removeAll()
        editorNavigation.capturePath = nil
        editorNavigation.captureSelections = nil
        editorNavigation.capture = nil
        editorNavigation.reveal = nil
        symbolService.stop()
    }

    var isEditorActivelyTyping: Bool {
        editorTextSource.appliedGeneration == editorGeneration
            && ProcessInfo.processInfo.systemUptime - editorTextSource.lastEditTime < 0.6
    }

    func noteEditorTyping() {
        scopeTask?.cancel()
        scopePath = nil
        if !isEditorDirty { isEditorDirty = true }
    }

    /// Publishes paused typing without treating it as a new file load.
    func applyTypedEditorText(_ content: String, generation: Int) {
        guard generation == editorGeneration else { return }
        consumedEditorRevision = editorTextSource.editRevision
        applyingTypedEditorText = true
        editorContent = content
        applyingTypedEditorText = false
    }

    /// Copies the text view into the model before save, navigation, or a voice snapshot.
    /// `ignoring` skips a stale buffer from before a format-on-save reload.
    func pullLiveEditorText(ignoring stale: String? = nil) {
        guard editorTextSource.appliedGeneration == editorGeneration,
              editorTextSource.editRevision != consumedEditorRevision,
              let live = editorTextSource.liveText() else { return }
        if let stale, live == stale { return }
        consumedEditorRevision = editorTextSource.editRevision
        guard live != editorContent else { return }
        applyingTypedEditorText = true
        editorContent = live
        applyingTypedEditorText = false
    }

    private func refreshEditorDirty() {
        let dirty: Bool
        if let forcedEditorDirty {
            dirty = forcedEditorDirty
        } else if editorContent.utf16.count != editorSavedContent.utf16.count {
            dirty = true
        } else {
            dirty = editorContent != editorSavedContent
        }
        if isEditorDirty != dirty { isEditorDirty = dirty }
    }

    @ObservationIgnored var onFileSaved: ((String) -> Void)?

    func saveEditor() async {
        guard let openFile, !isEditorBusy, editorLoadError == nil else { return }
        pullLiveEditorText()
        guard pendingVoiceDiskContent == nil else {
            editorError = "Review the agent's updated file before saving your newer edits."
            return
        }
        let beforeFormat = editorContent
        let position = editorNavigation.capture?() ?? WorkspaceEditorPosition(selection: NSRange(location: (beforeFormat as NSString).length, length: 0))
        let formatted = WorkspaceCodeFormatter.format(beforeFormat, fileName: openFile.name, caret: position.selection.location)
        if formatted.text != beforeFormat {
            editorContent = formatted.text
            editorNavigation.reveal = WorkspaceEditorReveal(
                path: openFile.path,
                position: WorkspaceEditorPosition(selection: NSRange(location: formatted.caret, length: 0), scrollOrigin: position.scrollOrigin),
                restoreScroll: true
            )
        }
        isEditorSaving = true
        editorError = nil
        let content = formatted.text
        let path = openFile.path
        let roots = roots
        let session = editorSession
        let result = await Self.perform {
            try ProjectFileExplorerService.writeFile(filePath: path, roots: roots, content: content)
        }
        if case .success = result { onFileSaved?(path) }
        guard session == editorSession else { return }
        isEditorSaving = false
        switch result {
        case .success:
            pullLiveEditorText(ignoring: content == beforeFormat ? nil : beforeFormat)
            if editorContent == content {
                forcedEditorDirty = false
                editorSavedContent = content
                forcedEditorDirty = nil
            } else {
                editorSavedContent = content
            }
            editorDrafts[path]?.savedContent = content
        case .failure(let failure):
            editorError = failure.message
        }
    }

    func refreshVoiceEditorScopes() {
        guard let file = openFile, !isEditorLoading, !isEditorActivelyTyping,
              scopePath != file.path || scopeRevision != editorContentRevision else { return }
        scopeTask?.cancel()
        scopePath = file.path
        scopeRevision = editorContentRevision
        editorScopes = []
        scopeStatus = "Function information is being prepared; use the surrounding code meanwhile."
        let content = editorContent, revision = editorContentRevision, session = editorSession
        guard let root = roots.filter({ ProjectFileExplorerService.isPath(file.path, within: [$0]) }).max(by: { $0.count < $1.count }) else { return }
        scopeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                let scopes = try await self.symbolService.scopes(path: file.path, root: root, text: content)
                guard !Task.isCancelled, self.editorSession == session, self.openFile?.path == file.path, self.editorContentRevision == revision else { return }
                self.editorScopes = scopes
                self.scopeStatus = "Cursor is outside any reported function or scope."
            } catch {
                guard !Task.isCancelled, let self, self.editorSession == session, self.openFile?.path == file.path, self.editorContentRevision == revision else { return }
                self.scopeStatus = "Function information unavailable. Cursor, selection and surrounding code are still exact."
            }
        }
    }

    func voiceEditorContext() -> WorkspaceVoiceEditorContext? {
        pullLiveEditorText()
        guard let file = openFile, !isEditorLoading, !isEditorNavigating,
              editorNavigation.capturePath == file.path,
              let selections = editorNavigation.captureSelections?(), !selections.isEmpty else { return nil }
        let hasCurrentScopes = scopePath == file.path && scopeRevision == editorContentRevision
        return WorkspaceVoiceEditorContext(path: file.path, content: editorContent, savedContent: editorSavedContent,
            selections: selections, sessionID: editorSession, projectRoot: roots.filter { ProjectFileExplorerService.isPath(file.path, within: [$0]) }.max(by: { $0.count < $1.count }), scopes: hasCurrentScopes ? editorScopes : [],
            scopeStatus: hasCurrentScopes ? scopeStatus : "Function information is being prepared; use the surrounding code meanwhile.")
    }

    func resolvedVoiceFunction(_ context: WorkspaceVoiceEditorContext) async -> WorkspaceCodeScope? {
        if let scope = context.scope, scope.kind == "function" { return scope }
        guard let root = roots.filter({ ProjectFileExplorerService.isPath(context.path, within: [$0]) }).max(by: { $0.count < $1.count }) else { return nil }
        guard let scopes = try? await symbolService.scopes(path: context.path, root: root, text: context.content) else { return nil }
        return WorkspaceCodeScope.enclosing(at: context.cursorOffset, in: scopes.filter { $0.kind == "function" })
    }

    /// Apply only to the immutable speech-time buffer. Later typing or a new editor session wins.
    func applyBackendVoiceEdit(_ context: WorkspaceVoiceEditorContext, ranges: [NSRange], replacements: [String]) -> String {
        pullLiveEditorText()
        guard context.sessionID == editorSession, context.sessionID != nil else { return "The editor was closed or reopened; no change was applied." }
        guard ranges.count == replacements.count, !ranges.isEmpty else { return "The backend returned an invalid edit; no change was applied." }
        let length = (context.content as NSString).length
        let ordered = ranges.enumerated().sorted { $0.element.location < $1.element.location }
        guard ordered.allSatisfy({ $0.element.location >= 0 && $0.element.length >= 0 && NSMaxRange($0.element) <= length }),
              zip(ordered, ordered.dropFirst()).allSatisfy({ NSMaxRange($0.0.element) <= $0.1.element.location }) else {
            return "The backend returned an invalid edit range; no change was applied."
        }
        var result = context.content as NSString
        for (index, range) in ordered.reversed() { result = result.replacingCharacters(in: range, with: replacements[index]) as NSString }
        let updated = result as String
        if openFile?.path == context.path {
            guard editorContent == context.content else { return "The file changed while I was editing. Your newer changes are preserved; please ask again." }
            let changes = ordered.map { index, range -> WorkspaceEditorTextChange in
                var change = WorkspaceEditorTextChange(from: (context.content as NSString).substring(with: range), to: replacements[index])
                change.range.location += range.location
                return change
            }
            editorContent = updated
            let first = ordered[0]
            let caret = first.element.location + (replacements[first.offset] as NSString).length
            editorNavigation.reveal = .init(path: context.path, position: .init(selection: NSRange(location: min(caret, (updated as NSString).length), length: 0)), restoreScroll: true, animateChanges: true, agentChanges: changes)
        } else if var draft = editorDrafts[context.path] {
            guard draft.content == context.content else { return "The file changed while I was editing. Your newer changes are preserved; please ask again." }
            draft.content = updated
            editorDrafts[context.path] = draft
        } else { return "The file is no longer open in the editor; no change was applied." }
        return updated == context.content ? "The backend made no changes to the open file." : "Updated \(URL(fileURLWithPath: context.path).lastPathComponent) in the editor. The change is unsaved; use Save when ready."
    }

    /// Adopt an agent result only if the user's buffer has not changed since the request.
    func reconcileVoiceEdit(_ context: WorkspaceVoiceEditorContext) async {
        pullLiveEditorText()
        let session = editorSession, roots = roots
        let result = await Self.perform { try ProjectFileExplorerService.readFile(filePath: context.path, roots: roots) }
        guard session == editorSession, case .success(let file) = result, file.content != context.savedContent else { return }
        // The disk read suspends: include keystrokes that arrived while it was in flight.
        pullLiveEditorText()
        if openFile?.path == context.path {
            guard editorContent == context.content || editorContent == file.content else {
                pendingVoiceDiskContent = file.content
                editorError = "The agent updated this file. Your newer edits are preserved; review the updated file before saving."
                return
            }
            let position = editorNavigation.capture?() ?? .init()
            editorContent = file.content
            editorSavedContent = file.content
            editorDrafts[context.path] = nil
            voiceDiskChanges[context.path] = nil
            editorNavigation.capturePath = nil
            editorNavigation.reveal = .init(path: context.path, position: position, restoreScroll: true, animateChanges: true)
        } else if var draft = editorDrafts[context.path], draft.content == context.content || draft.content == file.content {
            draft.content = file.content
            draft.savedContent = file.content
            editorDrafts[context.path] = draft
        } else if editorDrafts[context.path] != nil {
            voiceDiskChanges[context.path] = file.content
        }
    }

    func resolveVoiceDiskChange(useUpdatedFile: Bool) {
        guard let content = pendingVoiceDiskContent else { return }
        if useUpdatedFile { editorContent = content }
        editorSavedContent = content
        pendingVoiceDiskContent = nil
        editorError = nil
    }

    func symbolLocations(offset: Int, query: WorkspaceSymbolQuery) async throws -> [WorkspaceSymbolLocation] {
        pullLiveEditorText()
        guard let file = openFile,
              let root = roots.filter({ ProjectFileExplorerService.isPath(file.path, within: [$0]) }).max(by: { $0.count < $1.count }) else { return [] }
        var documents = editorDrafts.mapValues(\.content)
        documents[file.path] = editorContent
        return try await symbolService.locations(path: file.path, root: root, documents: documents, offset: offset, query: query)
    }

    func goToSymbol(_ location: WorkspaceSymbolLocation) async {
        await navigateEditor(path: location.path, destination: location, visit: nil, direction: 0)
    }

    func goBackInEditor() async {
        guard let visit = editorHistory.back.last else { return }
        await navigateEditor(path: visit.path, destination: nil, visit: visit, direction: -1)
    }

    func goForwardInEditor() async {
        guard let visit = editorHistory.forward.last else { return }
        await navigateEditor(path: visit.path, destination: nil, visit: visit, direction: 1)
    }

    private func navigateEditor(path: String, destination: WorkspaceSymbolLocation?, visit: WorkspaceEditorVisit?, direction: Int) async {
        guard let current = openFile, !isEditorBusy else { return }
        pullLiveEditorText()
        guard ProjectFileExplorerService.isPath(path, within: roots) else {
            editorError = "This symbol is outside the project workspace."
            return
        }
        isEditorNavigating = true
        let session = editorSession
        let position = editorNavigation.capture?() ?? WorkspaceEditorPosition()
        let draft: WorkspaceEditorDraft
        if path == current.path {
            draft = currentEditorDraft(target: current, position: position)
        } else if let existing = editorDrafts[path] { draft = existing }
        else {
            let roots = roots
            let result = await Self.perform { try ProjectFileExplorerService.readFile(filePath: path, roots: roots) }
            guard session == editorSession else { return }
            switch result {
            case .success(let file):
                draft = WorkspaceEditorDraft(target: file.target, content: file.content, savedContent: file.content, position: .init())
            case .failure(let failure):
                editorError = failure.message
                isEditorNavigating = false
                return
            }
        }
        // Capture again after disk I/O so edits made while the destination loads are retained.
        pullLiveEditorText()
        let latestPosition = editorNavigation.capture?() ?? position
        editorDrafts[current.path] = currentEditorDraft(target: current, position: latestPosition)
        let latestOrigin = WorkspaceEditorVisit(path: current.path, position: latestPosition)
        if direction < 0 { editorHistory.goBack(from: latestOrigin) }
        else if direction > 0 { editorHistory.goForward(from: latestOrigin) }
        else { editorHistory.record(latestOrigin) }
        let targetDraft = path == current.path ? currentEditorDraft(target: current, position: latestPosition) : draft
        openFile = targetDraft.target
        editorContent = targetDraft.content
        editorSavedContent = targetDraft.savedContent
        editorLoadError = targetDraft.loadError
        var targetPosition = visit?.position ?? targetDraft.position
        if let destination {
            let start = destination.start.offset(in: editorContent)
            let end = destination.end.offset(in: editorContent)
            targetPosition.selection = NSRange(location: start, length: max(0, end - start))
        }
        editorNavigation.capturePath = nil
        editorNavigation.reveal = WorkspaceEditorReveal(path: targetDraft.target.path, position: targetPosition, restoreScroll: visit != nil)
        editorError = nil
        isEditorNavigating = false
    }

    private func currentEditorDraft(target: WorkspaceFileTarget, position: WorkspaceEditorPosition) -> WorkspaceEditorDraft {
        WorkspaceEditorDraft(target: target, content: editorContent, savedContent: editorSavedContent, position: position, loadError: editorLoadError)
    }

    func beginRename(_ entry: WorkspaceFileEntry) {
        nameDialogError = nil
        nameDialog = .rename(entry)
    }

    func beginCreateFile() {
        nameDialogError = nil
        nameDialog = .createFile
    }

    func beginCreateFolder() {
        nameDialogError = nil
        nameDialog = .createFolder
    }

    func cancelNameDialog() {
        guard !isNameSubmitting else { return }
        nameDialog = nil
        nameDialogError = nil
    }

    func submitName(_ rawName: String) async {
        guard let dialog = nameDialog, !isEditorBusy else { return }
        isNameSubmitting = true
        nameDialogError = nil
        let parent = currentPath
        let roots = roots

        let result: Result<WorkspaceFileTarget, ProjectFileExplorerError>
        switch dialog {
        case .rename(let entry):
            result = await Self.perform {
                try ProjectFileExplorerService.rename(entryPath: entry.path, newName: rawName, roots: roots)
            }
            if case .success(let renamed) = result {
                renameEditorPaths(entry, to: renamed)
            }
        case .createFile:
            result = await Self.perform {
                try ProjectFileExplorerService.createFile(directoryPath: parent, fileName: rawName, roots: roots)
            }
        case .createFolder:
            result = await Self.perform {
                try ProjectFileExplorerService.createFolder(directoryPath: parent, folderName: rawName, roots: roots)
            }
        }

        switch result {
        case .success(let created):
            nameDialog = nil
            nameDialogError = nil
            await load(currentPath)
            isNameSubmitting = false
            if case .createFile = dialog {
                await loadEditor(created)
            }
        case .failure(let failure):
            nameDialogError = failure.message
            isNameSubmitting = false
        }
    }

    private func renameEditorPaths(_ entry: WorkspaceFileEntry, to renamed: WorkspaceFileTarget) {
        guard entry.path != renamed.path else { return }
        func renamedPath(_ path: String) -> String {
            guard entryContainsEditorPath(entry, path: path) else { return path }
            return renamed.path + String(path.dropFirst(entry.path.count))
        }
        func renamedTarget(_ path: String) -> WorkspaceFileTarget {
            WorkspaceFileTarget(path: path, name: (path as NSString).lastPathComponent)
        }

        pullLiveEditorText()
        editorTabPaths = editorTabPaths.map(renamedPath)
        for path in Array(editorDrafts.keys) {
            let newPath = renamedPath(path)
            guard newPath != path, var draft = editorDrafts.removeValue(forKey: path) else { continue }
            draft.target = renamedTarget(newPath)
            editorDrafts[newPath] = draft
        }
        for path in Array(voiceDiskChanges.keys) {
            let newPath = renamedPath(path)
            if newPath != path { voiceDiskChanges[newPath] = voiceDiskChanges.removeValue(forKey: path) }
        }
        editorHistory.updatePaths { renamedPath($0) }
        if let file = openFile, renamedPath(file.path) != file.path {
            let target = renamedTarget(renamedPath(file.path))
            let position = editorNavigation.capture?() ?? .init()
            openFile = target
            editorNavigation.capturePath = nil
            editorNavigation.reveal = .init(path: target.path, position: position, restoreScroll: true)
        }
    }

    private func entryContainsEditorPath(_ entry: WorkspaceFileEntry, path: String) -> Bool {
        path == entry.path || (entry.isDirectory && path.hasPrefix(entry.path + "/"))
    }

    func deleteDiscardsEditorChanges(_ entry: WorkspaceFileEntry) -> Bool {
        editorTabPaths.contains { entryContainsEditorPath(entry, path: $0) && editorFileIsDirty($0) }
    }

    func delete(_ entry: WorkspaceFileEntry) async {
        guard !isEditorBusy else { return }
        isDeleting = true
        let roots = roots
        let result = await Self.perform {
            try ProjectFileExplorerService.delete(entryPath: entry.path, roots: roots)
        }
        isDeleting = false
        switch result {
        case .success:
            await closeEditorTabs(Set(editorTabPaths.filter { entryContainsEditorPath(entry, path: $0) }))
            await load(currentPath)
        case .failure(let failure):
            error = failure.message
        }
    }

    func reveal(_ entry: WorkspaceFileEntry) {
        guard ProjectFileExplorerService.isPath(entry.path, within: roots) else {
            error = "Path is outside the project workspace."
            return
        }
        guard FileManager.default.fileExists(atPath: entry.path) else {
            error = "Path not found."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
    }

    private func load(_ path: String) async {
        loadToken += 1
        let token = loadToken
        isLoading = true
        error = nil
        let roots = roots
        let showHidden = showHidden
        let result = await Self.perform {
            try ProjectFileExplorerService.listDirectory(directoryPath: path, roots: roots, showHidden: showHidden)
        }
        guard token == loadToken else { return }
        isLoading = false
        switch result {
        case .success(let listing):
            currentPath = listing.path
            entries = listing.entries
            error = nil
        case .failure(let failure):
            error = failure.message
            entries = []
        }
    }

    private func loadEditor(_ target: WorkspaceFileTarget) async {
        guard !isEditorBusy, target.path != openFile?.path else { return }
        if openFile != nil {
            if editorDrafts[target.path] != nil {
                await revisitEditorFile(target)
            } else {
                await navigateEditor(path: target.path, destination: nil, visit: nil, direction: 0)
            }
            return
        }
        let session = editorSession
        openFile = target
        isEditorLoading = true
        editorError = nil
        editorLoadError = nil
        editorContent = ""
        editorSavedContent = ""
        let roots = roots
        let result = await Self.perform {
            try ProjectFileExplorerService.readFile(filePath: target.path, roots: roots)
        }
        guard session == editorSession, openFile?.path == target.path else { return }
        isEditorLoading = false
        switch result {
        case .success(let file):
            openFile = file.target
            editorContent = file.content
            editorSavedContent = file.content
            editorError = nil
            editorNavigation.reveal = .init(path: file.target.path, position: .init(), restoreScroll: false)
        case .failure(let failure):
            editorLoadError = failure.message
            editorContent = ""
            editorSavedContent = ""
        }
    }

    private static func perform<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async -> Result<T, ProjectFileExplorerError> {
        await Task.detached(priority: .userInitiated) {
            do {
                return .success(try work())
            } catch let error as ProjectFileExplorerError {
                return .failure(error)
            } catch {
                return .failure(ProjectFileExplorerError(message: error.localizedDescription))
            }
        }.value
    }
}
