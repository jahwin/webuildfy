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

    func testSameServerIgnoresPath() {
        XCTAssertTrue(PreviewAddress.sameServer("http://localhost:3000", "http://localhost:3000/dashboard"))
        XCTAssertTrue(PreviewAddress.sameServer("http://127.0.0.1:3000/a?x=1", "http://localhost:3000/b#section"))
        XCTAssertTrue(PreviewAddress.sameServer("http://localhost", "http://localhost:80/app"))
        XCTAssertFalse(PreviewAddress.sameServer("http://localhost:3000", "http://localhost:3001/"))
        XCTAssertFalse(PreviewAddress.sameServer("http://localhost", "http://localhost:3000"))
        XCTAssertFalse(PreviewAddress.sameServer("http://example.com/a", "http://other.com/a"))
    }

    func testFragmentAndQueryNavigationRemainDistinct() {
        XCTAssertFalse(PreviewAddress.matches("http://localhost:3000/#one", "http://localhost:3000/#two"))
        XCTAssertFalse(PreviewAddress.matches("http://localhost:3000/?page=1", "http://localhost:3000/?page=2"))
    }

    func testDirectOpenRequiresARealHost() {
        XCTAssertTrue(PreviewAddress.canOfferDirectOpen("github.com"))
        XCTAssertTrue(PreviewAddress.canOfferDirectOpen("localhost:8080"))
        XCTAssertFalse(PreviewAddress.canOfferDirectOpen("8080"))
        XCTAssertFalse(PreviewAddress.canOfferDirectOpen("vite"))
    }
}

final class PreviewAddressSuggestionTests: XCTestCase {
    func testEmptyQueryShowsRecentPagesAndCommonPorts() {
        let history = [
            PreviewAddressHistoryEntry(
                url: "https://github.com/",
                title: "GitHub",
                visitedAt: Date(),
                visitCount: 2
            )
        ]
        let items = PreviewAddressSuggestions.make(query: "", history: history)
        XCTAssertEqual(items.first?.title, "GitHub")
        XCTAssertTrue(items.contains { $0.url == "http://localhost:8080" })
        XCTAssertTrue(items.contains { $0.url == "http://localhost:8000" })
        XCTAssertTrue(items.contains { $0.url == "http://localhost:5173" })
        XCTAssertTrue(items.contains { $0.url == "http://localhost:3000" })
    }

    func testPortQuerySuggestsMatchingLocalServers() {
        let items = PreviewAddressSuggestions.make(query: "808", history: [])
        XCTAssertEqual(items.first?.url, "http://localhost:8080")
        XCTAssertTrue(items.contains { $0.url == "http://localhost:8081" })
        XCTAssertFalse(items.contains { $0.url == "http://localhost:3000" })
        XCTAssertFalse(items.contains { $0.url == "http://localhost:8000" })
    }

    func testLocalhostQueryListsDevelopmentPorts() {
        let items = PreviewAddressSuggestions.make(query: "localhost", history: [])
        XCTAssertTrue(items.contains { $0.url == "http://localhost:3000" })
        XCTAssertTrue(items.contains { $0.url == "http://localhost:8000" })
        XCTAssertTrue(items.contains { $0.url == "http://localhost:8080" })
        XCTAssertTrue(items.contains { $0.url == "http://localhost:5173" })
    }

    func testTypedHostOffersDirectOpen() {
        let items = PreviewAddressSuggestions.make(query: "github.com/webuildfy", history: [])
        XCTAssertEqual(items.first?.kind, .open)
        XCTAssertEqual(items.first?.url, "https://github.com/webuildfy")
    }

    func testHistoryMatchesSavedTitles() {
        let history = [
            PreviewAddressHistoryEntry(
                url: "http://localhost:5173/",
                title: "Vite App",
                visitedAt: Date(),
                visitCount: 1
            )
        ]
        let items = PreviewAddressSuggestions.make(query: "vite", history: history)
        XCTAssertEqual(items.first?.url, "http://localhost:5173/")
        XCTAssertEqual(items.first?.kind, .history)
    }

    func testCustomPortIsOffered() {
        let items = PreviewAddressSuggestions.make(query: "9999", history: [])
        XCTAssertEqual(items.first?.url, "http://localhost:9999")
    }
}

final class PreviewAddressHistoryStoreTests: XCTestCase {
    func testVisitIsCountedOnceAndTitleIsUpdated() {
        let previousURL = DatabasePaths.applicationSupportDirectory
            .appendingPathComponent("preview-address-history.json")
        let previous = PreviewAddressHistoryStore.entries()
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("address-history-\(UUID().uuidString).json")
        PreviewAddressHistoryStore.useIsolatedStore(temp)
        defer {
            PreviewAddressHistoryStore.restoreStore(url: previousURL, entries: previous)
            try? FileManager.default.removeItem(at: temp)
        }

        PreviewAddressHistoryStore.record(url: "http://localhost:8080", title: nil, countVisit: true)
        PreviewAddressHistoryStore.record(url: "http://localhost:8080/", title: "Dev Server", countVisit: false)
        let items = PreviewAddressHistoryStore.entries()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].visitCount, 1)
        XCTAssertEqual(items[0].title, "Dev Server")

        PreviewAddressHistoryStore.forget(url: "localhost:8080")
        XCTAssertTrue(PreviewAddressHistoryStore.entries().isEmpty)
    }
}

final class WorkspacePreviewWebsiteDataStoreTests: XCTestCase {
    func testProfileIdentifierIsStablePerProject() {
        let first = WorkspacePreviewWebsiteDataStore.profileIdentifier(for: 42)
        let second = WorkspacePreviewWebsiteDataStore.profileIdentifier(for: 42)
        XCTAssertEqual(first, second)
    }

    func testProfileIdentifierDiffersAcrossProjects() {
        let a = WorkspacePreviewWebsiteDataStore.profileIdentifier(for: 1)
        let b = WorkspacePreviewWebsiteDataStore.profileIdentifier(for: 2)
        XCTAssertNotEqual(a, b)
    }
}

@MainActor
final class PreviewReloadTests: XCTestCase {
    func testLocalAutomaticReloadIsBlockedImmediately() {
        let host = WorkspacePreviewWebHost(projectId: 0)
        XCTAssertTrue(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: .reload))
        XCTAssertTrue(host.shouldBlockAutomaticReload(tabId: "test", url: "http://127.0.0.1:4321/", type: .reload))
        XCTAssertFalse(host.shouldBlockAutomaticReload(tabId: "test", url: "https://example.com/", type: .reload))
    }

    func testFormsAndClientNavigationAreAllowed() {
        let host = WorkspacePreviewWebHost(projectId: 0)
        for type in [WKNavigationType.other, .formSubmitted, .formResubmitted, .linkActivated, .backForward] {
            for _ in 0..<10 {
                XCTAssertFalse(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: type))
            }
        }
    }

    func testManualReloadIsAllowedOnce() {
        let host = WorkspacePreviewWebHost(projectId: 0)
        host.reload("test")
        XCTAssertFalse(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: .reload))
        XCTAssertTrue(host.shouldBlockAutomaticReload(tabId: "test", url: "http://localhost:3000/", type: .reload))
    }
}
