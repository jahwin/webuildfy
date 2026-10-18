import SwiftUI

extension View {
    /// Backgrounds and chrome reach the top edge; use inner padding (e.g. 44pt) only where traffic lights sit.
    func extendUnderWindowTitleBar() -> some View {
        ignoresSafeArea(.container, edges: .top)
    }
}

/// Top inset for sidebar brand under macOS traffic lights (`hiddenInset`).
enum WindowChromeMetrics {
    static let sidebarBrandTopInset: CGFloat = 44
    /// Electron `.project-talk-page.is-macos .project-talk-browser-chrome` uses `padding-left: 5rem`.
    static let projectWorkspaceChromeLeadingInset: CGFloat = 80
    /// Square controls in the browser toolbar that sits beside the traffic lights.
    static let browserToolbarButtonSize: CGFloat = 30
    static let browserToolbarTopPadding: CGFloat = 7
    /// Vertical center of those controls, measured from the top of the window content.
    static var browserToolbarButtonCenterFromTop: CGFloat {
        browserToolbarTopPadding + browserToolbarButtonSize / 2
    }
}
