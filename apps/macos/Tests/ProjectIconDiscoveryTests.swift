import XCTest
@testable import WebuildfyMac

final class ProjectIconDiscoveryTests: XCTestCase {
    func testDiscoverPrefersFaviconAtRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-icon-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let logo = root.appendingPathComponent("logo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: logo)
        let favicon = root.appendingPathComponent("favicon.ico")
        try Data([0x00, 0x00, 0x01, 0x00]).write(to: favicon)

        XCTAssertEqual(ProjectIconDiscovery.discoverSourcePath(in: root.path), favicon.path)
    }

    func testDiscoverReturnsNilWhenMissing() {
        XCTAssertNil(ProjectIconDiscovery.discoverSourcePath(in: "/tmp/does-not-exist-\(UUID().uuidString)"))
    }

    func testDeepScanFindsNestedLogo() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-icon-deep-\(UUID().uuidString)", isDirectory: true)
        let nested = root.appendingPathComponent("client/src/assets", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let logo = nested.appendingPathComponent("company-logo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: logo)

        let found = ProjectIconDiscovery.discoverSourcePathDeepScan(in: root.path)
        XCTAssertEqual(
            found.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
            logo.standardizedFileURL.path
        )
    }
}
