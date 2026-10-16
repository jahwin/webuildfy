import XCTest
import WebKit
@testable import WebuildfyMac

final class PreviewAddressTests: XCTestCase {
    func testPortsRemainDistinct() {
        XCTAssertFalse(PreviewAddress.matches("http://localhost:3000", "http://localhost:3001"))
        XCTAssertEqual(PreviewAddress.display("http://localhost:3000"), "localhost:3000")
        XCTAssertEqual(PreviewAddress.display("http://localhost:3001/login?next=home"), "localhost:3001/login?next=home")
    }

    func testEquivalentLocalAddressesDoNotReload() {
        XCTAssertTrue(PreviewAddress.matches("http://127.0.0.1:3000", "http://localhost:3000/"))
        XCTAssertTrue(PreviewAddress.matches("http://localhost", "http://localhost:80/"))
        XCTAssertFalse(PreviewAddress.matches("http://localhost:3000/a", "http://localhost:3000/b"))
    }

    func testFragmentAndQueryNavigationRemainDistinct() {
        XCTAssertFalse(PreviewAddress.matches("http://localhost:3000/#one", "http://localhost:3000/#two"))
        XCTAssertFalse(PreviewAddress.matches("http://localhost:3000/?page=1", "http://localhost:3000/?page=2"))
    }
}

@MainActor
final class PreviewReloadTests: XCTestCase {
    func testLocalAutomaticReloadIsBlockedImmediately() {
        let host = WorkspacePreviewWebHost()
        XCTAssertTrue(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: .reload))
        XCTAssertTrue(host.shouldBlockAutomaticReload(tabId: "test", url: "http://127.0.0.1:4321/", type: .reload))
        XCTAssertFalse(host.shouldBlockAutomaticReload(tabId: "test", url: "https://example.com/", type: .reload))
    }

    func testFormsAndClientNavigationAreAllowed() {
        let host = WorkspacePreviewWebHost()
        for type in [WKNavigationType.other, .formSubmitted, .formResubmitted, .linkActivated, .backForward] {
            for _ in 0..<10 {
                XCTAssertFalse(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: type))
            }
        }
    }

    func testManualReloadIsAllowedOnce() {
        let host = WorkspacePreviewWebHost()
        host.reload("test")
        XCTAssertFalse(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: .reload))
        XCTAssertTrue(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: .reload))
    }
}
