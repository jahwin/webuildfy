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
        XCTAssertEqual(loaded?.tabs.map(\.id), ["tab-b"])
        XCTAssertEqual(loaded?.previewDevicesByTab["tab-b"], "iphone-14")
        XCTAssertEqual(loaded?.previewHeightsByTab["tab-b"], 720)
    }

    func testMissingActiveTabFallsBackToFirstTab() {
        let projectId = 42_002
        PreviewSessionStore.clear(projectId: projectId)
        defer { PreviewSessionStore.clear(projectId: projectId) }

        PreviewSessionStore.save(
            StoredPreviewSession(
                activeTabId: "missing-tab",
                tabs: [
                    StoredPreviewTab(
                        id: "tab-home",
                        label: "Home",
                        url: "http://localhost:3000",
                        isPrimary: false,
                        isBookmarked: false,
                        bookmarkId: nil
                    ),
                ]
            ),
            projectId: projectId
        )

        XCTAssertEqual(PreviewSessionStore.load(projectId: projectId)?.activeTabId, "tab-home")
    }

    func testEmptyProjectPreviewTabIsDropped() {
        let projectId = 42_003
        PreviewSessionStore.clear(projectId: projectId)
        defer { PreviewSessionStore.clear(projectId: projectId) }

        PreviewSessionStore.save(
            StoredPreviewSession(
                activeTabId: "primary-42003",
                tabs: [
                    StoredPreviewTab(
                        id: "primary-42003",
                        label: "Project",
                        url: nil,
                        isPrimary: true,
                        isBookmarked: false,
                        bookmarkId: nil
                    ),
                    StoredPreviewTab(
                        id: "tab-server",
                        label: "App",
                        url: "http://localhost:3000/dashboard",
                        isPrimary: false,
                        isBookmarked: false,
                        bookmarkId: nil
                    ),
                ]
            ),
            projectId: projectId
        )

        let loaded = PreviewSessionStore.load(projectId: projectId)
        XCTAssertEqual(loaded?.tabs.map(\.id), ["tab-server"])
        XCTAssertEqual(loaded?.activeTabId, "tab-server")
    }

    func testSessionWithoutPrimaryTabStaysThatWay() {
        let projectId = 42_004
        PreviewSessionStore.clear(projectId: projectId)
        defer { PreviewSessionStore.clear(projectId: projectId) }

        PreviewSessionStore.save(
            StoredPreviewSession(
                activeTabId: "tab-a",
                tabs: [
                    StoredPreviewTab(
                        id: "tab-a",
                        label: "App",
                        url: "http://localhost:5173",
                        isPrimary: false,
                        isBookmarked: false,
                        bookmarkId: nil
                    ),
                ]
            ),
            projectId: projectId
        )

        let loaded = PreviewSessionStore.load(projectId: projectId)
        XCTAssertEqual(loaded?.tabs.count, 1)
        XCTAssertFalse(loaded?.tabs.contains(where: \.isPrimary) ?? true)
    }
}
