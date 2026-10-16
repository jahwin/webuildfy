import AppKit
import CoreGraphics

enum WindowMetrics {
    static func visibleFrame(for screen: NSScreen? = NSScreen.main) -> CGRect {
        (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
    }

    /// Fills the usable screen area (menu bar + dock excluded), matching the green “zoom” button.
    static func maximizedFrame(for screen: NSScreen? = NSScreen.main) -> CGRect {
        visibleFrame(for: screen)
    }

    static func maximizedContentSize(for screen: NSScreen? = NSScreen.main) -> CGSize {
        let frame = maximizedFrame(for: screen)
        return CGSize(width: frame.width, height: frame.height)
    }
}
