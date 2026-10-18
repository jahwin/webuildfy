import XCTest
@testable import WebuildfyMac

final class PreviewSessionStoreTests: XCTestCase {
    func testRoundTripAndRestoreNormalization() {
        let projectId = 42_001
        PreviewSessionStore.clear(projectId: projectId)
        defer { PreviewSessionStore.clear(projectId: projectId) }

        let session = StoredPreviewSession(
            activeTabId: "tab-b",
            tabs: [
                StoredPreviewTab(
                    id: "primary-42",
                    label: "Home",
                    url: "http://localhost:5173",
                    isPrimary: true,
                    isBookmarked: false,
                    bookmarkId: nil
                ),
                StoredPreviewTab(
                    id: "tab-b",
                    label: "Figma",
                    url: "https://www.figma.com/file/example",
                    isPrimary: false,
                    isBookmarked: false,
                    bookmarkId: nil
                ),
            ],
            previewDevicesByTab: ["tab-b": "iphone-14"],
            previewHeightsByTab: ["tab-b": 720]
        )

        PreviewSessionStore.save(session, projectId: projectId)
        let loaded = PreviewSessionStore.load(projectId: projectId)
        XCTAssertEqual(loaded?.activeTabId, "tab-b")
        XCTAssertEqual(loaded?.tabs.count, 2)
        XCTAssertEqual(loaded?.previewDevicesByTab["tab-b"], "iphone-14")
        XCTAssertEqual(loaded?.previewHeightsByTab["tab-b"], 720)
    }

    func testMissingActiveTabFallsBackToPrimary() {
        let projectId = 42_002
        PreviewSessionStore.clear(projectId: projectId)
        defer { PreviewSessionStore.clear(projectId: projectId) }

        PreviewSessionStore.save(
            StoredPreviewSession(
                activeTabId: "missing-tab",
                tabs: [
                    StoredPreviewTab(
                        id: "primary-42002",
                        label: "Home",
                        url: nil,
                        isPrimary: true,
                        isBookmarked: false,
                        bookmarkId: nil
                    ),
                ]
            ),
            projectId: projectId
        )

        XCTAssertEqual(PreviewSessionStore.load(projectId: projectId)?.activeTabId, "primary-42002")
    }
}
