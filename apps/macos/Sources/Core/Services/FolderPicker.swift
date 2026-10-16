import AppKit

enum FolderPicker {
    @MainActor
    static func pickFolder() -> (name: String, path: String)? {
        let panel = NSOpenPanel()
        panel.title = "Choose project folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        let path = url.path
        let name = url.lastPathComponent
        return (name, path)
    }
}
