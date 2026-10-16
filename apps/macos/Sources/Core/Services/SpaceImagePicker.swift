import AppKit
import UniformTypeIdentifiers

enum SpaceImagePicker {
    @MainActor
    static func pickImagePath() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose space cover image"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP, .svg]

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }
        return url.path
    }
}
