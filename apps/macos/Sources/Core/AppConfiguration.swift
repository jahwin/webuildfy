import Foundation

enum AppConfiguration {
    static let displayName = "Webuildfy"
    static let marketingVersion = "0.1.0"
    static let bundleIdentifier = "com.webuildfy.macos"
    static let databaseFileName = "webuildfy.db"

    static var defaultWindowSize: (width: Double, height: Double) {
        let size = WindowMetrics.maximizedContentSize()
        return (Double(size.width), Double(size.height))
    }
}
