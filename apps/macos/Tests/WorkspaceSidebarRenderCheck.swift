import AppKit
import SwiftUI
import XCTest
@testable import WebuildfyMac

final class WorkspaceSidebarRenderCheck: XCTestCase {
    @MainActor func testRenderSidebarStates() throws {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let model = ProjectWorkspaceViewModel(projectId: -987654)
        model.project = Project(id: -987654, name: "izitini", displayName: nil, path: "/tmp", spaceId: nil, workspaceId: nil, projectType: "Next.js", isPinned: false, createdAt: "2026-10-18", lastOpenedAt: nil, lastActivityAt: nil, downloadFolderPaths: [], iconPath: nil, iconSourcePath: nil, iconSourceMtime: nil, iconDeepScanRootMtime: nil, workspace: nil)
        model.previewTabs = [
            WorkspacePreviewTab(id: "preview", label: "izitini", url: "http://localhost:3000", isPrimary: true, isBookmarked: false, canGoBack: true),
            WorkspacePreviewTab(id: "docs", label: "Documentation", url: "https://example.com/docs", isPrimary: false, isBookmarked: true),
            WorkspacePreviewTab(id: "new", label: "New tab", url: nil, isPrimary: false, isBookmarked: false)
        ]
        model.activeTabId = "preview"
        model.gitBranch = "development"
        model.gitChangeCount = 3
        for index in 0..<9 {
            model.previewTabs.append(WorkspacePreviewTab(id: "extra-\(index)", label: "A very long reference tab title \(index)", url: "https://example.com", isPrimary: false, isBookmarked: false))
        }
        for (width, expanded) in [(1200.0, true), (780.0, true), (780.0, false)] {
            let content = VStack(spacing: 0) {
                ProjectWorkspaceBrowserChrome(viewModel: model, isSidebarExpanded: .constant(expanded))
                HStack(spacing: 0) {
                    ProjectWorkspaceTabSidebar(viewModel: model, isExpanded: expanded)
                        .frame(width: expanded ? 232 : 56)
                    StarterTheme.background
                }
                ProjectWorkspaceBottomBar(viewModel: model, onEndSession: {})
            }
            .frame(width: width, height: 650)
            .environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: content)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: "/tmp/webuildfy-sidebar-design/sidebar-\(Int(width))-\(expanded).png"))
        }
        model.reorderTabs(fromId: "new", toId: "preview", placeAfter: false)
        XCTAssertEqual(model.previewTabs.first?.id, "new")
        model.reorderTabs(fromId: "new", toId: "docs", placeAfter: true)
        XCTAssertEqual(Array(model.previewTabs.prefix(3).map(\.id)), ["preview", "docs", "new"])
        let count = model.previewTabs.count
        model.closeTab("docs")
        XCTAssertEqual(model.previewTabs.count, count, "Bookmarked tabs remain protected")
        model.addTab()
        XCTAssertEqual(model.previewTabs.last?.id, model.activeTabId)
        model.closeTab(model.activeTabId)
        XCTAssertEqual(model.previewTabs.count, count)
        XCTAssertTrue(model.previewTabs.contains { $0.id == model.activeTabId })
    }
}
