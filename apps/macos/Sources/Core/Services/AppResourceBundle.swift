import Foundation

enum AppResourceBundle {
    /// Signed macOS apps keep resources inside Contents/Resources. SwiftPM's
    /// generated accessor instead looks beside the executable's bundle.
    static let bundle: Bundle = {
        if let resources = Bundle.main.resourceURL,
           let packaged = Bundle(url: resources.appendingPathComponent("WebuildfyMac_WebuildfyMac.bundle")) {
            return packaged
        }
#if SWIFT_PACKAGE
        return Bundle.module
#else
        return Bundle.main
#endif
    }()
}
