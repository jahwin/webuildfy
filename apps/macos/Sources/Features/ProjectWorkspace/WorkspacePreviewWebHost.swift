import AppKit
import Foundation
import SwiftUI
import WebKit

struct WorkspaceNetworkResponseBody: Equatable {
    var body: String
    var truncated: Bool
}

struct WorkspaceNetworkEntry: Identifiable, Equatable {
    var id: String
    var tabId: String
    var url: String
    var method: String
    var resourceType: String? = nil
    var status: Int? = nil
    var statusText: String? = nil
    var mimeType: String? = nil
    var startedAt: Date
    var finishedAt: Date? = nil
    var durationMs: Int? = nil
    var size: Int? = nil
    var requestHeaders: [String: String] = [:]
    var responseHeaders: [String: String] = [:]
    var requestBody: String? = nil
    var responseBody: String? = nil
    var responseBodyTruncated = false
    var error: String? = nil
}

private final class PreviewDownloadTicket {
    let download: WKDownload
    let destination: URL

    init(download: WKDownload, destination: URL) {
        self.download = download
        self.destination = destination
    }
}

final class WorkspacePreviewWebHost: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate {
    var onStateChange: ((String) -> Void)?
    var testingOrigins: [String: Set<String>] = [:]
    var blockedTestingNavigation: [String: String] = [:]
    var approvedTestingNavigations: [String: Set<String>] = [:]
    var allowsApprovedTestingInputNavigation: Set<String> = []
    /// Main-frame load finished. `false` means the preview should be retried while its action runs.
    var onDocumentFinished: ((String, Bool) -> Void)?
    var onOpenNewTab: ((URL) -> Void)?
    /// Filename suggestion plus completion with a file URL, or `nil` to cancel the download.
    var requestDownloadDestination: ((String, @escaping (URL?) -> Void) -> Void)?
    /// Blob / data URL saves bridged from injected JavaScript.
    var onScriptDownload: ((String, Data) -> Void)?
    /// Called after WebKit finishes writing a download to the URL we chose.
    var onDownloadFinished: ((URL) -> Void)?
    /// Called when WebKit fails after a destination was chosen.
    var onDownloadFailed: ((URL, String) -> Void)?

    private let scriptProxy = WorkspaceNetworkScriptProxy()
    private let downloadScriptProxy = WorkspaceNetworkScriptProxy()
    private let locationScriptProxy = WorkspaceNetworkScriptProxy()
    private var views: [String: WKWebView] = [:]
    private var tabByView: [ObjectIdentifier: String] = [:]
    private var navigationStartedAt: [ObjectIdentifier: Date] = [:]
    private var entryIdByNavigation: [ObjectIdentifier: String] = [:]
    private var requestedURL: [String: String] = [:]
    private var userReloadTabs: Set<String> = []
    private var titleObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var urlObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var pageHrefByTab: [String: String] = [:]
    private var faviconByTab: [String: Data] = [:]
    private var faviconOrigin: [String: String] = [:]
    private var faviconByOrigin: [String: Data] = [:]
    private var faviconTasks: [String: Task<Void, Never>] = [:]
    private(set) var entries: [WorkspaceNetworkEntry] = []

    private let maxEntriesPerTab = 300
    private let maxBodyBytes = 256 * 1024
    private var cropTabId: String?
    private var cropComplete: ((CGRect, CGSize) -> Void)?
    private var cropCancel: (() -> Void)?
    private var authPopups: [WorkspacePreviewAuthPopup] = []
    private(set) var isReleasingContent = false
    /// Keeps each in-flight download alive and remembers the file URL we handed WebKit.
    private var previewDownloadTickets: [ObjectIdentifier: PreviewDownloadTicket] = [:]

    private let websiteDataStore: WKWebsiteDataStore

    /// Desktop Safari user agent so Google OAuth accepts the sign-in popup.
    private static let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    init(projectId: Int) {
        websiteDataStore = WorkspacePreviewWebsiteDataStore.dataStore(for: projectId)
        super.init()
        scriptProxy.target = self
        locationScriptProxy.target = self
    }

    func webView(for tabId: String) -> WKWebView {
        if let existing = views[tabId] { return existing }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: CodingPreviewScripts.installDiagnostics, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addUserScript(
            WKUserScript(
                source: WorkspaceNetworkMonitorScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        controller.addUserScript(
            WKUserScript(
                source: WorkspacePreviewDownloadBridgeScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        controller.addUserScript(
            WKUserScript(
                source: WorkspacePreviewLocationScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        controller.add(scriptProxy, name: WorkspaceNetworkMonitorScript.handlerName)
        controller.add(locationScriptProxy, name: WorkspacePreviewLocationScript.handlerName)
        downloadScriptProxy.target = self
        controller.add(downloadScriptProxy, name: WorkspacePreviewDownloadBridgeScript.handlerName)
        configuration.userContentController = controller
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        views[tabId] = webView
        let key = ObjectIdentifier(webView)
        tabByView[key] = tabId
        titleObservations[key] = webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
            self?.publish(webView)
        }
        urlObservations[key] = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
            self?.publish(webView)
        }
        return webView
    }

    func existingWebView(for tabId: String) -> WKWebView? {
        views[tabId]
    }

    func load(_ url: URL, in tabId: String, force: Bool = false) {
        let webView = webView(for: tabId)
        let target = url.absoluteString
        // The action reports the same localhost URL more than once. Loading it again
        // cancels the page that is already there and looks like a refresh loop.
        if !force, let current = webView.url?.absoluteString, PreviewAddress.matches(current, target) {
            requestedURL[tabId] = target
            return
        }
        if !force, let pending = requestedURL[tabId], PreviewAddress.matches(pending, target), webView.isLoading {
            return
        }
        requestedURL[tabId] = target
        pageHrefByTab[tabId] = target
        clearFaviconIfOriginChanged(tabId: tabId, urlString: target)
        webView.load(URLRequest(url: url))
    }

    func reload(_ tabId: String) {
        userReloadTabs.insert(tabId)
        guard let webView = views[tabId] else { return }
        // WebKit can return a navigation from reload() after a failed first load
        // without issuing a request. No history item means no document to reload.
        if webView.backForwardList.currentItem == nil,
           let target = requestedURL[tabId], let url = URL(string: target) {
            userReloadTabs.remove(tabId)
            load(url, in: tabId, force: true)
            return
        }
        if webView.reload() == nil {
            // A failed first navigation may leave no document for WebKit to reload.
            userReloadTabs.remove(tabId)
            if let target = requestedURL[tabId], let url = URL(string: target) {
                load(url, in: tabId, force: true)
            }
        }
    }

    func goBack(_ tabId: String) {
        guard let webView = views[tabId], webView.canGoBack else { return }
        webView.goBack()
    }

    func goForward(_ tabId: String) {
        guard let webView = views[tabId], webView.canGoForward else { return }
        webView.goForward()
    }

    func canGoBack(_ tabId: String) -> Bool {
        views[tabId]?.canGoBack ?? false
    }

    func canGoForward(_ tabId: String) -> Bool {
        views[tabId]?.canGoForward ?? false
    }

    func notifyViewportResize(tabId: String) {
        guard let webView = views[tabId] else { return }
        webView.evaluateJavaScript(
            "window.dispatchEvent(new Event('resize'));",
            completionHandler: nil
        )
    }

    func isLoading(_ tabId: String) -> Bool {
        views[tabId]?.isLoading ?? false
    }

    func currentURL(for tabId: String) -> String? {
        if let href = pageHrefByTab[tabId], !href.isEmpty, !isBlankPreviewURL(href) {
            return href
        }
        let webURL = views[tabId]?.url?.absoluteString
        if let webURL, !isBlankPreviewURL(webURL) {
            return webURL
        }
        return webURL
    }

    func pageTitle(for tabId: String) -> String? {
        guard let title = views[tabId]?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return nil
        }
        return title
    }

    func faviconData(for tabId: String) -> Data? {
        faviconByTab[tabId]
    }

    func beginCrop(
        tabId: String,
        onComplete: @escaping (CGRect, CGSize) -> Void,
        onCancel: @escaping () -> Void
    ) {
        cropTabId = tabId
        cropComplete = onComplete
        cropCancel = onCancel
        refreshCropOverlay(forTabId: tabId)
    }

    func endCrop() {
        cropTabId = nil
        cropComplete = nil
        cropCancel = nil
        removeCropOverlays()
    }

    @MainActor
    func captureFullPage(tabId: String) async throws -> NSImage {
        guard let webView = views[tabId] else {
            throw WorkspacePreviewCaptureError.noPreview
        }
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? WorkspacePreviewCaptureError.snapshotFailed)
                }
            }
        }
        guard image.size.width > 1, image.size.height > 1 else {
            throw WorkspacePreviewCaptureError.snapshotFailed
        }
        return image
    }

    @MainActor
    func evaluateJavaScript(tabId: String, source: String) async throws -> Any? {
        guard let webView = views[tabId] else {
            throw WorkspacePreviewCaptureError.noPreview
        }
        return try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(source) { value, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: value)
                }
            }
        }
    }

    /// Snapshot only the dragged region of the live web view. SwiftUI panels are not part of this image.
    @MainActor
    func evaluateAsyncJavaScript(tabId: String, expression: String) async throws -> Any? {
        guard let webView = views[tabId] else { throw WorkspacePreviewCaptureError.noPreview }
        return try await webView.callAsyncJavaScript("return await (\(expression));", arguments: [:], in: nil, contentWorld: .page)
    }

    @MainActor
    func captureRegion(tabId: String, rect: CGRect, viewSize: CGSize) async throws -> NSImage {
        guard let webView = views[tabId] else {
            throw WorkspacePreviewCaptureError.noPreview
        }
        let bounds = webView.bounds
        guard bounds.width > 1, bounds.height > 1, viewSize.width > 1, viewSize.height > 1 else {
            throw WorkspacePreviewCaptureError.noPreview
        }

        let scaleX = bounds.width / viewSize.width
        let scaleY = bounds.height / viewSize.height
        let region = CGRect(
            x: rect.origin.x * scaleX,
            y: rect.origin.y * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        ).integral.intersection(bounds)
        guard region.width >= WorkspacePreviewCapture.minPoints,
              region.height >= WorkspacePreviewCapture.minPoints
        else {
            throw WorkspacePreviewCaptureError.regionTooSmall
        }

        let configuration = WKSnapshotConfiguration()
        configuration.rect = region
        configuration.afterScreenUpdates = true
        let screenScale = webView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let maxPoints = WorkspacePreviewCapture.maxPixelWidth / max(screenScale, 1)
        if region.width > maxPoints {
            configuration.snapshotWidth = NSNumber(value: Double(maxPoints))
        }

        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? WorkspacePreviewCaptureError.snapshotFailed)
                }
            }
        }
        guard image.size.width > 1, image.size.height > 1 else {
            throw WorkspacePreviewCaptureError.snapshotFailed
        }
        return image
    }

    fileprivate func refreshCropOverlay(for webView: WKWebView) {
        guard let tabId = tabByView[ObjectIdentifier(webView)] else { return }
        refreshCropOverlay(forTabId: tabId)
    }

    private func refreshCropOverlay(forTabId tabId: String) {
        guard let webView = views[tabId], let container = webView.superview else { return }
        let existing = container.subviews.compactMap { $0 as? WorkspacePreviewCropNSView }
        guard cropTabId == tabId, let cropComplete, let cropCancel else {
            existing.forEach { $0.removeFromSuperview() }
            return
        }

        let crop: WorkspacePreviewCropNSView
        if let current = existing.first {
            crop = current
            existing.dropFirst().forEach { $0.removeFromSuperview() }
        } else {
            crop = WorkspacePreviewCropNSView(frame: container.bounds)
            crop.autoresizingMask = [.width, .height]
            container.addSubview(crop)
        }
        crop.frame = container.bounds
        crop.onComplete = cropComplete
        crop.onCancel = cropCancel
        crop.resetCursorRects()
    }

    private func removeCropOverlays() {
        for webView in views.values {
            webView.superview?.subviews
                .compactMap { $0 as? WorkspacePreviewCropNSView }
                .forEach { $0.removeFromSuperview() }
        }
    }

    /// Stop playback and drop live page content. Tab records stay with the caller.
    func releaseRunningContent() {
        isReleasingContent = true
        let pages = Array(views.values) + authPopups.map(\.webView)
        for webView in pages {
            webView.setAllMediaPlaybackSuspended(true)
            webView.pauseAllMediaPlayback()
            webView.evaluateJavaScript(Self.releaseMediaScript, completionHandler: nil)
            if let blank = URL(string: "about:blank") {
                webView.load(URLRequest(url: blank))
            }
        }
        let popups = authPopups
        authPopups.removeAll()
        popups.forEach { $0.close() }
    }

    private static let releaseMediaScript = """
    (function () {
      document.querySelectorAll('video, audio').forEach(function (element) {
        try {
          element.pause();
          element.muted = true;
          element.removeAttribute('src');
          while (element.firstChild) element.removeChild(element.firstChild);
          element.load();
        } catch (error) {}
      });
      if (window.speechSynthesis) {
        try { window.speechSynthesis.cancel(); } catch (error) {}
      }
      if (document.pictureInPictureElement && document.exitPictureInPicture) {
        document.exitPictureInPicture().catch(function () {});
      }
    })();
    """

    func remove(_ tabId: String) {
        guard let webView = views.removeValue(forKey: tabId) else { return }
        let key = ObjectIdentifier(webView)
        tabByView.removeValue(forKey: key)
        titleObservations.removeValue(forKey: key)
        urlObservations.removeValue(forKey: key)
        pageHrefByTab.removeValue(forKey: tabId)
        userReloadTabs.remove(tabId)
        requestedURL.removeValue(forKey: tabId)
        faviconTasks[tabId]?.cancel()
        faviconTasks.removeValue(forKey: tabId)
        faviconByTab.removeValue(forKey: tabId)
        faviconOrigin.removeValue(forKey: tabId)
        entries.removeAll { $0.tabId == tabId }
        if cropTabId == tabId {
            let cancel = cropCancel
            endCrop()
            cancel?()
        }
    }

    func rekey(from oldId: String, to newId: String) {
        guard oldId != newId, let webView = views.removeValue(forKey: oldId) else { return }
        views[newId] = webView
        tabByView[ObjectIdentifier(webView)] = newId
        if cropTabId == oldId {
            cropTabId = newId
        }
        if let url = requestedURL.removeValue(forKey: oldId) {
            requestedURL[newId] = url
        }
        if let href = pageHrefByTab.removeValue(forKey: oldId) {
            pageHrefByTab[newId] = href
        }
        if let task = faviconTasks.removeValue(forKey: oldId) {
            faviconTasks[newId] = task
        }
        if let icon = faviconByTab.removeValue(forKey: oldId) {
            faviconByTab[newId] = icon
        }
        if let origin = faviconOrigin.removeValue(forKey: oldId) {
            faviconOrigin[newId] = origin
        }
        for index in entries.indices where entries[index].tabId == oldId {
            entries[index].tabId = newId
        }
    }

    func clearEntries(for tabId: String) {
        entries.removeAll { $0.tabId == tabId }
        onStateChange?(tabId)
    }

    func entries(for tabId: String) -> [WorkspaceNetworkEntry] {
        entries
            .enumerated()
            .filter { $0.element.tabId == tabId }
            .sorted { lhs, rhs in
                if lhs.element.startedAt != rhs.element.startedAt {
                    return lhs.element.startedAt > rhs.element.startedAt
                }
                return lhs.offset > rhs.offset
            }
            .map(\.element)
    }

    @MainActor
    func fetchResponseBody(tabId: String, requestId: String) async -> WorkspaceNetworkResponseBody? {
        guard let snapshot = entries.first(where: { $0.id == requestId && $0.tabId == tabId }) else {
            return nil
        }
        if let body = snapshot.responseBody {
            return WorkspaceNetworkResponseBody(body: body, truncated: snapshot.responseBodyTruncated)
        }
        guard snapshot.method.uppercased() == "GET",
              let url = URL(string: snapshot.url),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let webView = views[tabId]
        else { return nil }

        let cookies = await cookies(from: webView)
        do {
            let replayed = try await replayGET(
                url: url,
                headers: snapshot.requestHeaders,
                cookies: cookies
            )
            if let index = entries.firstIndex(where: { $0.id == requestId && $0.tabId == tabId }) {
                entries[index].responseBody = replayed.body
                entries[index].responseBodyTruncated = replayed.truncated
                if entries[index].status == nil { entries[index].status = replayed.status }
                if entries[index].statusText == nil { entries[index].statusText = replayed.statusText }
                if entries[index].mimeType == nil { entries[index].mimeType = replayed.mimeType }
                if entries[index].size == nil { entries[index].size = replayed.size }
                if entries[index].responseHeaders.isEmpty {
                    entries[index].responseHeaders = replayed.headers
                }
            }
            onStateChange?(tabId)
            return WorkspaceNetworkResponseBody(body: replayed.body, truncated: replayed.truncated)
        } catch {
            return nil
        }
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if message.name == WorkspacePreviewDownloadBridgeScript.handlerName {
            handlePreviewDownloadScriptMessage(message.body)
            return
        }
        if message.name == WorkspacePreviewLocationScript.handlerName {
            handlePreviewLocationMessage(message)
            return
        }
        guard message.name == WorkspaceNetworkMonitorScript.handlerName,
              let body = Self.objectDictionary(message.body),
              let webView = message.webView,
              let tabId = tabByView[ObjectIdentifier(webView)]
        else { return }
        guard ingest(body, tabId: tabId) else { return }
        publish(webView)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let tabId = tabByView[ObjectIdentifier(webView)] {
            clearFaviconIfOriginChanged(tabId: tabId, urlString: requestedURL[tabId] ?? webView.url?.absoluteString ?? "")
        }
        let began = Date()
        if let navigation {
            let navKey = ObjectIdentifier(navigation)
            navigationStartedAt[navKey] = began
            if let tabId = tabByView[ObjectIdentifier(webView)] {
                let url = requestedURL[tabId] ?? webView.url?.absoluteString ?? ""
                let entryId = "nav-\(UUID().uuidString)"
                entryIdByNavigation[navKey] = entryId
                append(
                    WorkspaceNetworkEntry(
                        id: entryId,
                        tabId: tabId,
                        url: url,
                        method: "GET",
                        resourceType: "mainFrame",
                        startedAt: began
                    )
                )
            }
        }
        publish(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishDocument(webView, navigation: navigation, error: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishDocument(webView, navigation: navigation, error: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finishDocument(webView, navigation: navigation, error: error)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if let http = navigationResponse.response as? HTTPURLResponse,
           navigationResponse.isForMainFrame,
           let tabId = tabByView[ObjectIdentifier(webView)]
        {
            let url = http.url?.absoluteString ?? ""
            if let index = pendingDocumentIndex(tabId: tabId) {
                entries[index].status = http.statusCode
                entries[index].statusText = Self.statusText(for: http.statusCode)
                if let mime = http.mimeType, !mime.isEmpty {
                    entries[index].mimeType = mime
                }
                if !url.isEmpty { entries[index].url = url }
                if http.expectedContentLength > 0 {
                    entries[index].size = Int(http.expectedContentLength)
                }
                let headers = Self.headerMap(from: http)
                if !headers.isEmpty { entries[index].responseHeaders = headers }
            }
        }
        if shouldDownloadNavigationResponse(navigationResponse) {
            if let tabId = tabByView[ObjectIdentifier(webView)], testingOrigins[tabId] != nil {
                blockedTestingNavigation[tabId] = navigationResponse.response.url?.absoluteString ?? "download"
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.download)
            publish(webView)
            return
        }
        decisionHandler(.allow)
        publish(webView)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if shouldDownloadNavigationAction(navigationAction) {
            if let tabId = tabByView[ObjectIdentifier(webView)], testingOrigins[tabId] != nil {
                blockedTestingNavigation[tabId] = navigationAction.request.url?.absoluteString ?? "download"
                decisionHandler(.cancel, preferences)
                return
            }
            decisionHandler(.download, preferences)
            return
        }
        applyNavigationActionPolicy(webView, navigationAction: navigationAction) { policy in
            decisionHandler(policy, preferences)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if shouldDownloadNavigationAction(navigationAction) {
            if let tabId = tabByView[ObjectIdentifier(webView)], testingOrigins[tabId] != nil {
                blockedTestingNavigation[tabId] = navigationAction.request.url?.absoluteString ?? "download"
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.download)
            return
        }
        applyNavigationActionPolicy(webView, navigationAction: navigationAction, decisionHandler: decisionHandler)
    }

    private func applyNavigationActionPolicy(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let tabId = tabByView[ObjectIdentifier(webView)], testingOrigins[tabId] != nil,
           navigationAction.targetFrame?.isMainFrame != false, let url = navigationAction.request.url?.absoluteString,
           CodingPreviewTools.navigationNeedsApproval(url),
           !allowsApprovedTestingInputNavigation.contains(tabId),
           approvedTestingNavigations[tabId]?.remove(url) == nil {
            blockedTestingNavigation[tabId] = url
            decisionHandler(.cancel)
            return
        }
        if let tabId = tabByView[ObjectIdentifier(webView)], let origins = testingOrigins[tabId],
           navigationAction.targetFrame?.isMainFrame != false,
           let url = navigationAction.request.url,
           CodingPreviewTools.origin(url.absoluteString).map({ !origins.contains($0) }) ?? true {
            blockedTestingNavigation[tabId] = url.absoluteString
            decisionHandler(.cancel)
            return
        }
        if navigationAction.targetFrame == nil {
            if isAuthPopup(webView) {
                webView.load(navigationAction.request)
                decisionHandler(.cancel)
                return
            }
            // Only a real click should open another tab. Dev-server redirects often
            // arrive with no target frame, and opening those as a new load refreshes forever.
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                onOpenNewTab?(url)
            }
            decisionHandler(.cancel)
            return
        }
        if let tabId = tabByView[ObjectIdentifier(webView)],
           let url = navigationAction.request.url?.absoluteString
        {
            if navigationAction.targetFrame?.isMainFrame == true,
               shouldBlockAutomaticReload(tabId: tabId, url: url, type: navigationAction.navigationType) {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.targetFrame?.isMainFrame == true {
                requestedURL[tabId] = url
            }
        }
        decisionHandler(.allow)
    }

    private func shouldDownloadNavigationAction(_ navigationAction: WKNavigationAction) -> Bool {
        if navigationAction.shouldPerformDownload { return true }
        guard let url = navigationAction.request.url else { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "blob" || scheme == "data" else { return false }
        if navigationAction.navigationType == .linkActivated { return true }
        if navigationAction.targetFrame?.isMainFrame != false { return true }
        return false
    }

    private func shouldDownloadNavigationResponse(_ navigationResponse: WKNavigationResponse) -> Bool {
        if !navigationResponse.canShowMIMEType { return true }
        guard let http = navigationResponse.response as? HTTPURLResponse else { return false }
        let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return disposition.contains("attachment")
    }

    private func handlePreviewDownloadScriptMessage(_ body: Any) {
        guard let payload = Self.objectDictionary(body),
              let filename = payload["filename"] as? String,
              let base64 = payload["base64"] as? String,
              let data = Data(base64Encoded: base64),
              !data.isEmpty
        else { return }
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggested = trimmed.isEmpty ? "download" : trimmed
        onScriptDownload?(suggested, data)
    }

    /// Keep local previews stable while allowing forms, redirects and SPA routing.
    func shouldBlockAutomaticReload(tabId: String, url: String, type: WKNavigationType) -> Bool {
        guard type == .reload else { return false }
        if userReloadTabs.remove(tabId) != nil { return false }
        return PreviewAddress.isLocalDev(url)
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        guard allowsInteractiveRequests(from: webView), let window = webView.window else {
            completionHandler(nil)
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = !parameters.allowsDirectories
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        let host = frame.securityOrigin.host
        if !host.isEmpty {
            panel.message = "Choose what to upload to \(host)."
        }
        panel.beginSheetModal(for: window) { [weak self, weak webView] response in
            guard response == .OK, let webView, self?.allowsInteractiveRequests(from: webView) == true else {
                completionHandler(nil)
                return
            }
            completionHandler(panel.urls)
        }
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        guard allowsInteractiveRequests(from: webView) else {
            decisionHandler(.deny)
            return
        }

        let usageDescriptionKeys: [String]
        switch type {
        case .camera:
            usageDescriptionKeys = ["NSCameraUsageDescription"]
        case .microphone:
            usageDescriptionKeys = ["NSMicrophoneUsageDescription"]
        case .cameraAndMicrophone:
            usageDescriptionKeys = ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"]
        @unknown default:
            decisionHandler(.deny)
            return
        }

        // Starting capture without the matching privacy description can terminate the process.
        let canPrompt = usageDescriptionKeys.allSatisfy { key in
            guard let description = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return false }
            return !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        decisionHandler(canPrompt ? .prompt : .deny)
    }

    private func allowsInteractiveRequests(from webView: WKWebView) -> Bool {
        guard !isReleasingContent else { return false }
        if let tabId = tabByView[ObjectIdentifier(webView)] {
            return testingOrigins[tabId] == nil
        }
        return isAuthPopup(webView)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let tabId = tabByView[ObjectIdentifier(webView)], testingOrigins[tabId] != nil {
            blockedTestingNavigation[tabId] = navigationAction.request.url?.absoluteString ?? "popup"
            return nil
        }
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let popupView = WKWebView(frame: .zero, configuration: configuration)
        popupView.uiDelegate = self
        popupView.navigationDelegate = self
        popupView.customUserAgent = Self.safariUserAgent
        popupView.allowsBackForwardNavigationGestures = true

        let popup = WorkspacePreviewAuthPopup(webView: popupView, features: windowFeatures)
        popup.onClose = { [weak self, weak popupView] in
            guard let self, let popupView else { return }
            self.authPopups.removeAll { $0.webView === popupView }
        }
        authPopups.append(popup)
        popup.show()
        return popupView
    }

    func webViewDidClose(_ webView: WKWebView) {
        authPopups.first { $0.webView === webView }?.close()
    }

    private func isAuthPopup(_ webView: WKWebView) -> Bool {
        authPopups.contains { $0.webView === webView }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let filename = suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "download"
            : suggestedFilename
        if let requestDownloadDestination {
            requestDownloadDestination(filename) { [weak self] url in
                guard let self else {
                    completionHandler(nil)
                    return
                }
                if let url {
                    let key = ObjectIdentifier(download)
                    self.previewDownloadTickets[key] = PreviewDownloadTicket(download: download, destination: url)
                }
                completionHandler(url)
            }
        } else {
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let ticket = previewDownloadTickets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        onDownloadFinished?(ticket.destination)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let ticket = previewDownloadTickets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        onDownloadFailed?(ticket.destination, error.localizedDescription)
    }

    private func finishDocument(_ webView: WKWebView, navigation: WKNavigation?, error: Error?) {
        let navKey = navigation.map(ObjectIdentifier.init)
        let began = navKey.flatMap { navigationStartedAt.removeValue(forKey: $0) } ?? Date()
        let entryId = navKey.flatMap { entryIdByNavigation.removeValue(forKey: $0) }
        var statusCode: Int?
        if let entryId, let index = entries.firstIndex(where: { $0.id == entryId }) {
            statusCode = entries[index].status
            if let error, Self.shouldIgnore(error) {
                if entries[index].status == nil && entries[index].durationMs == nil {
                    entries.remove(at: index)
                }
            } else if let error {
                entries[index].error = error.localizedDescription
                if entries[index].durationMs == nil {
                    entries[index].durationMs = elapsedMilliseconds(since: began)
                }
                entries[index].finishedAt = Date()
            } else if entries[index].durationMs == nil {
                entries[index].durationMs = elapsedMilliseconds(since: began)
                entries[index].finishedAt = Date()
                if entries[index].url.isEmpty, let url = webView.url?.absoluteString {
                    entries[index].url = url
                }
            }
        } else if let error, !Self.shouldIgnore(error), let tabId = tabByView[ObjectIdentifier(webView)] {
            append(
                WorkspaceNetworkEntry(
                    id: "nav-\(UUID().uuidString)",
                    tabId: tabId,
                    url: requestedURL[tabId] ?? webView.url?.absoluteString ?? "",
                    method: "GET",
                    resourceType: "mainFrame",
                    startedAt: began,
                    finishedAt: Date(),
                    durationMs: elapsedMilliseconds(since: began),
                    error: error.localizedDescription
                )
            )
        }
        if error == nil {
            refreshPageIcon(webView)
        }
        publish(webView)
        guard let tabId = tabByView[ObjectIdentifier(webView)] else { return }
        if let error {
            if !Self.shouldIgnore(error) {
                let url = requestedURL[tabId] ?? webView.url?.absoluteString ?? ""
                if PreviewReachability.shouldRetryPreviewLoad(error: error, url: url) {
                    onDocumentFinished?(tabId, false)
                }
            }
        } else {
            // An HTTP error page can finish loading while the dev server is still warming up.
            onDocumentFinished?(tabId, !PreviewReachability.shouldRetryPreviewResponse(statusCode: statusCode))
        }
    }

    private func refreshPageIcon(_ webView: WKWebView) {
        guard let tabId = tabByView[ObjectIdentifier(webView)], let pageURL = webView.url else { return }
        let script = """
        (() => {
          const links = Array.from(document.querySelectorAll("link[href]"));
          const icon = links.find((node) => String(node.rel || "").toLowerCase().includes("icon"));
          if (icon && icon.href) return icon.href;
          try { return new URL("/favicon.ico", location.origin).href; } catch (error) { return ""; }
        })()
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            let href = (result as? String) ?? ""
            DispatchQueue.main.async {
                self?.fetchFavicon(href: href, tabId: tabId, pageURL: pageURL)
            }
        }
    }

    private func fetchFavicon(href: String, tabId: String, pageURL: URL) {
        guard let origin = originKey(for: pageURL.absoluteString) else { return }
        if let cached = faviconByOrigin[origin] {
            faviconByTab[tabId] = cached
            faviconOrigin[tabId] = origin
            if let webView = views[tabId] { publish(webView) }
            return
        }
        if href.hasPrefix("data:image"), let data = Self.imageData(fromDataURL: href) {
            storeFavicon(data, tabId: tabId, origin: origin)
            return
        }

        let fallback = pageURL.scheme.flatMap { scheme in
            var components = URLComponents()
            components.scheme = scheme
            components.host = pageURL.host
            components.port = pageURL.port
            components.path = "/favicon.ico"
            return components.url
        }
        let primary = URL(string: href)
        let candidates = [primary, fallback].compactMap { $0 }.reduce(into: [URL]()) { urls, url in
            if !urls.contains(url) { urls.append(url) }
        }
        guard !candidates.isEmpty else { return }

        faviconTasks[tabId]?.cancel()
        faviconTasks[tabId] = Task { [weak self] in
            for candidate in candidates {
                if Task.isCancelled { return }
                guard let data = await Self.downloadImage(candidate) else { continue }
                await MainActor.run {
                    guard let self else { return }
                    self.storeFavicon(data, tabId: tabId, origin: origin)
                }
                return
            }
        }
    }

    private func storeFavicon(_ data: Data, tabId: String, origin: String) {
        faviconByOrigin[origin] = data
        faviconByTab[tabId] = data
        faviconOrigin[tabId] = origin
        if let webView = views[tabId] { publish(webView) }
    }

    private func clearFaviconIfOriginChanged(tabId: String, urlString: String) {
        guard let next = originKey(for: urlString) else { return }
        if let current = faviconOrigin[tabId], current != next {
            faviconByTab.removeValue(forKey: tabId)
            faviconOrigin.removeValue(forKey: tabId)
        }
    }

    private func originKey(for urlString: String) -> String? {
        guard let url = URL(string: urlString), let host = url.host?.lowercased() else { return nil }
        let scheme = url.scheme?.lowercased() ?? "http"
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    private static func downloadImage(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              data.count > 16,
              data.count < 512_000,
              NSImage(data: data) != nil
        else { return nil }
        return data
    }

    private static func imageData(fromDataURL href: String) -> Data? {
        guard let comma = href.firstIndex(of: ",") else { return nil }
        let payload = String(href[href.index(after: comma)...])
        guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              NSImage(data: data) != nil
        else { return nil }
        return data
    }

    private func pendingDocumentIndex(tabId: String) -> Int? {
        entries.lastIndex {
            $0.tabId == tabId && $0.resourceType == "mainFrame" && $0.durationMs == nil && $0.error == nil
        }
    }

    private func ingest(_ body: [String: Any], tabId: String) -> Bool {
        guard let kind = body["kind"] as? String, let id = string(body["id"]), !id.isEmpty else {
            return false
        }
        let url = clip(string(body["url"]) ?? "")
        if (kind == "start" || kind == "resource") && url.isEmpty { return false }

        var incoming = WorkspaceNetworkEntry(
            id: id,
            tabId: tabId,
            url: url,
            method: (string(body["method"]) ?? "GET").uppercased(),
            resourceType: string(body["resourceType"]),
            status: positiveInt(body["status"]),
            statusText: string(body["statusText"]),
            mimeType: string(body["mimeType"]),
            startedAt: date(fromMilliseconds: body["startedAt"]) ?? Date(),
            finishedAt: kind == "start" ? nil : date(fromMilliseconds: body["finishedAt"]) ?? Date(),
            durationMs: int(body["durationMs"]),
            size: int(body["size"]),
            requestHeaders: stringDictionary(body["requestHeaders"]),
            responseHeaders: stringDictionary(body["responseHeaders"]),
            requestBody: string(body["requestBody"]),
            responseBody: string(body["responseBody"]),
            responseBodyTruncated: bool(body["truncated"]),
            error: string(body["error"])
        )
        if kind == "error", incoming.error == nil {
            incoming.error = "Request failed"
        }

        switch kind {
        case "start":
            append(incoming)
        case "finish", "error", "resource":
            upsert(incoming)
        default:
            return false
        }
        return true
    }

    private func upsert(_ incoming: WorkspaceNetworkEntry) {
        if incoming.resourceType == "mainFrame" {
            if let index = entries.lastIndex(where: {
                $0.tabId == incoming.tabId
                    && $0.resourceType == "mainFrame"
                    && Self.sameDocumentURL($0.url, incoming.url)
            }) {
                merge(incoming, into: index)
                return
            }
            if let index = pendingDocumentIndex(tabId: incoming.tabId),
               entries[index].url.isEmpty || Self.sameDocumentURL(entries[index].url, incoming.url)
            {
                merge(incoming, into: index)
                return
            }
        }
        if let index = entries.firstIndex(where: { $0.id == incoming.id && $0.tabId == incoming.tabId }) {
            merge(incoming, into: index)
            return
        }
        append(incoming)
    }

    private func merge(_ incoming: WorkspaceNetworkEntry, into index: Int) {
        var current = entries[index]
        if !incoming.url.isEmpty { current.url = incoming.url }
        if !incoming.method.isEmpty { current.method = incoming.method }
        if let value = incoming.resourceType, !value.isEmpty { current.resourceType = value }
        if let value = incoming.status { current.status = value }
        if let value = incoming.statusText, !value.isEmpty { current.statusText = value }
        if let value = incoming.mimeType, !value.isEmpty { current.mimeType = value }
        if let value = incoming.durationMs { current.durationMs = value }
        if let value = incoming.size { current.size = value }
        if !incoming.requestHeaders.isEmpty { current.requestHeaders = incoming.requestHeaders }
        if !incoming.responseHeaders.isEmpty { current.responseHeaders = incoming.responseHeaders }
        if let value = incoming.requestBody { current.requestBody = value }
        if let value = incoming.responseBody { current.responseBody = value }
        if incoming.responseBodyTruncated { current.responseBodyTruncated = true }
        if let value = incoming.error, !value.isEmpty { current.error = value }
        if let value = incoming.finishedAt { current.finishedAt = value }
        entries[index] = current
    }

    private func append(_ entry: WorkspaceNetworkEntry) {
        entries.append(entry)
        trim(tabId: entry.tabId)
    }

    private func trim(tabId: String) {
        let indexes = entries.indices.filter { entries[$0].tabId == tabId }
        guard indexes.count > maxEntriesPerTab else { return }
        let oldest = indexes
            .sorted { entries[$0].startedAt < entries[$1].startedAt }
            .prefix(indexes.count - maxEntriesPerTab)
        let remove = Set(oldest)
        entries = entries.enumerated().compactMap { remove.contains($0.offset) ? nil : $0.element }
    }

    private func handlePreviewLocationMessage(_ message: WKScriptMessage) {
        guard let webView = message.webView,
              let tabId = tabByView[ObjectIdentifier(webView)],
              let body = Self.objectDictionary(message.body)
        else { return }
        let href = (body["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty, !isBlankPreviewURL(href) else { return }
        if pageHrefByTab[tabId] == href { return }
        pageHrefByTab[tabId] = href
        publish(webView)
    }

    private func isBlankPreviewURL(_ url: String) -> Bool {
        let value = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.isEmpty || value.hasPrefix("about:")
    }

    private func publish(_ webView: WKWebView) {
        guard let tabId = tabByView[ObjectIdentifier(webView)] else { return }
        onStateChange?(tabId)
    }

    private func elapsedMilliseconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }

    private func cookies(from webView: WKWebView) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    private func replayGET(
        url: URL,
        headers: [String: String],
        cookies: [HTTPCookie]
    ) async throws -> ReplayBody {
        let configuration = URLSessionConfiguration.ephemeral
        let storage = HTTPCookieStorage()
        storage.cookieAcceptPolicy = .always
        configuration.httpCookieStorage = storage
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        for cookie in cookies where Self.cookieApplies(cookie, to: url) {
            storage.setCookie(cookie)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        for (key, value) in headers where !Self.blockedReplayHeaders.contains(key.lowercased()) {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let session = URLSession(configuration: configuration)
        let (data, response) = try await session.data(for: request)
        session.finishTasksAndInvalidate()
        guard let http = response as? HTTPURLResponse else {
            throw ReplayError.invalid
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReplayError.invalid
        }

        let headersOut = Self.headerMap(from: http)
        let mime = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType
        let rendered = Self.renderBody(data, mimeType: mime, limit: maxBodyBytes)
        return ReplayBody(
            body: rendered.text,
            truncated: rendered.truncated,
            status: http.statusCode,
            statusText: Self.statusText(for: http.statusCode),
            headers: headersOut,
            mimeType: mime,
            size: data.count
        )
    }

    private struct ReplayBody {
        var body: String
        var truncated: Bool
        var status: Int
        var statusText: String
        var headers: [String: String]
        var mimeType: String?
        var size: Int
    }

    private enum ReplayError: Error {
        case invalid
    }

    private static let blockedReplayHeaders: Set<String> = [
        "host", "content-length", "connection", "cookie", "accept-encoding", "content-encoding",
    ]

    private static func renderBody(_ data: Data, mimeType: String?, limit: Int) -> (text: String, truncated: Bool) {
        if isBinary(mimeType) {
            return ("[Binary response, \(data.count) bytes]", false)
        }
        let truncated = data.count > limit
        let slice = truncated ? data.prefix(limit) : data
        return (String(decoding: slice, as: UTF8.self), truncated)
    }

    private static func isBinary(_ mime: String?) -> Bool {
        guard let mime = mime?.lowercased() else { return false }
        if mime.hasPrefix("image/") || mime.hasPrefix("audio/") || mime.hasPrefix("video/") || mime.hasPrefix("font/") {
            return true
        }
        return mime.contains("octet-stream") || mime.contains("wasm") || mime.contains("protobuf")
    }

    private static func headerMap(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            let name = String(describing: key)
            if name.isEmpty { continue }
            result[name] = String(describing: value)
        }
        return result
    }

    private static func statusText(for code: Int) -> String {
        HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }

    private static func shouldIgnore(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return true
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return true
        }
        return false
    }

    private static func cookieApplies(_ cookie: HTTPCookie, to url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let domain = cookie.domain.lowercased()
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        guard host == bare || host.hasSuffix("." + bare) else { return false }
        if cookie.isSecure && url.scheme?.lowercased() != "https" { return false }
        let path = url.path.isEmpty ? "/" : url.path
        let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
        if cookiePath == "/" || path == cookiePath { return true }
        let prefix = cookiePath.hasSuffix("/") ? cookiePath : cookiePath + "/"
        return path.hasPrefix(prefix)
    }

    private static func sameDocumentURL(_ left: String, _ right: String) -> Bool {
        if left == right { return true }
        func normalized(_ value: String) -> String {
            guard var components = URLComponents(string: value) else { return value }
            components.fragment = nil
            if components.path.count > 1, components.path.hasSuffix("/") {
                components.path.removeLast()
            }
            return components.string ?? value
        }
        return normalized(left) == normalized(right)
    }

    private func string(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        return value as? String
    }

    private static func objectDictionary(_ value: Any?) -> [String: Any]? {
        if let typed = value as? [String: Any] { return typed }
        guard let raw = value as? NSDictionary else { return nil }
        var result: [String: Any] = [:]
        for (key, item) in raw {
            guard let key = key as? String else { continue }
            result[key] = item
        }
        return result
    }

    private func stringDictionary(_ value: Any?) -> [String: String] {
        if let typed = value as? [String: String] { return typed }
        guard let raw = Self.objectDictionary(value) else { return [:] }
        var result: [String: String] = [:]
        for (key, item) in raw {
            if item is NSNull { continue }
            result[key] = (item as? String) ?? String(describing: item)
        }
        return result
    }

    private func int(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        if let number = value as? Int { return number }
        return nil
    }

    private func positiveInt(_ value: Any?) -> Int? {
        guard let number = int(value), number > 0 else { return nil }
        return number
    }

    private func bool(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    private func date(fromMilliseconds value: Any?) -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        let milliseconds: Double?
        if let number = value as? NSNumber {
            milliseconds = number.doubleValue
        } else if let number = value as? Double {
            milliseconds = number
        } else {
            milliseconds = nil
        }
        guard let milliseconds else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    private func clip(_ value: String) -> String {
        guard value.count > 4000 else { return value }
        return String(value.prefix(4000)) + "…"
    }
}

private final class WorkspaceNetworkScriptProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private enum WorkspacePreviewLocationScript {
    static let handlerName = "webuildfyLocation"

    static let source = #"""
    (function () {
      if (window !== window.top) return;
      if (window.__webuildfyLocationInstalled) return;
      Object.defineProperty(window, "__webuildfyLocationInstalled", { value: true });

      function post() {
        try {
          window.webkit.messageHandlers.webuildfyLocation.postMessage({
            url: String(location.href || ""),
            title: String(document.title || "")
          });
        } catch (error) {}
      }

      function wrap(method) {
        var original = history[method];
        if (typeof original !== "function") return;
        history[method] = function () {
          var result = original.apply(this, arguments);
          post();
          return result;
        };
      }

      wrap("pushState");
      wrap("replaceState");
      window.addEventListener("popstate", post);
      window.addEventListener("hashchange", post);
      if (window.navigation && typeof window.navigation.addEventListener === "function") {
        try { window.navigation.addEventListener("navigate", post); } catch (error) {}
      }
      if (document.readyState === "complete" || document.readyState === "interactive") post();
      else window.addEventListener("DOMContentLoaded", post);
    })();
    """#
}

private enum WorkspaceNetworkMonitorScript {
    static let handlerName = "webuildfyNetwork"

    static let source = #"""
    (function () {
      if (window.__webuildfyNetworkInstalled) return;
      Object.defineProperty(window, "__webuildfyNetworkInstalled", { value: true });

      var MAX_BODY = 262144;
      var recentScripted = new Map();

      function post(payload) {
        try {
          window.webkit.messageHandlers.webuildfyNetwork.postMessage(payload);
        } catch (error) {}
      }

      function absoluteURL(value) {
        try {
          return new URL(String(value), window.location.href).href;
        } catch (error) {
          return String(value || "");
        }
      }

      function clip(value) {
        if (value == null) return undefined;
        var text = String(value);
        if (!text) return undefined;
        if (text.length <= MAX_BODY) return text;
        return text.slice(0, MAX_BODY);
      }

      function clipURL(value) {
        var text = String(value || "");
        if (text.length <= 2000) return text;
        return text.slice(0, 2000) + "…";
      }

      function remember(url) {
        recentScripted.set(url, Date.now());
        if (recentScripted.size > 500) {
          var first = recentScripted.keys().next().value;
          recentScripted.delete(first);
        }
      }

      function wasScripted(url) {
        var stamp = recentScripted.get(url);
        return typeof stamp === "number" && Date.now() - stamp < 20000;
      }

      function headersFrom(headers) {
        var result = {};
        if (!headers) return result;
        try {
          if (typeof Headers !== "undefined" && headers instanceof Headers) {
            headers.forEach(function (value, key) { result[key] = String(value); });
            return result;
          }
        } catch (error) {}
        if (Array.isArray(headers)) {
          headers.forEach(function (pair) {
            if (pair && pair.length >= 2) result[String(pair[0])] = String(pair[1]);
          });
          return result;
        }
        if (typeof headers === "object") {
          Object.keys(headers).forEach(function (key) {
            result[key] = String(headers[key]);
          });
        }
        return result;
      }

      function isBinaryMime(mime) {
        return /^(image|audio|video|font)\//i.test(mime || "") || /octet-stream|wasm|protobuf/i.test(mime || "");
      }

      function nextId(prefix) {
        return prefix + ":" + Date.now().toString(36) + ":" + Math.random().toString(36).slice(2, 8);
      }

      function errorMessage(error) {
        if (!error) return "Request failed";
        if (typeof error === "string") return error;
        if (error.message) return String(error.message);
        return "Request failed";
      }

      function typeFromExtension(url) {
        var path = String(url || "").split("?")[0].toLowerCase();
        if (path.endsWith(".css")) return "stylesheet";
        if (path.endsWith(".js") || path.endsWith(".mjs")) return "script";
        if (/\.(png|jpe?g|gif|webp|svg|avif|ico)$/.test(path)) return "image";
        if (/\.(woff2?|ttf|otf|eot)$/.test(path)) return "font";
        return null;
      }

      function mapInitiator(initiator, url) {
        switch (initiator) {
          case "script": return "script";
          case "css": return "stylesheet";
          case "link": return typeFromExtension(url) || "other";
          case "img":
          case "image": return "image";
          case "font": return "font";
          case "iframe":
          case "frame": return "subFrame";
          default: return initiator || "other";
        }
      }

      function resourceSize(entry) {
        if (entry.transferSize > 0) return entry.transferSize;
        if (entry.encodedBodySize > 0) return entry.encodedBodySize;
        if (entry.decodedBodySize > 0) return entry.decodedBodySize;
        return undefined;
      }

      try {
        var observer = new PerformanceObserver(function (list) {
          list.getEntries().forEach(function (entry) {
            var inFrame = false;
            try { inFrame = window.top !== window; } catch (error) { inFrame = true; }
            if (entry.entryType === "navigation") {
              post({
                kind: "resource",
                id: "perf:navigation:" + clipURL(entry.name) + ":" + Math.round(entry.startTime),
                url: clipURL(entry.name),
                method: "GET",
                resourceType: inFrame ? "subFrame" : "mainFrame",
                status: entry.responseStatus > 0 ? entry.responseStatus : undefined,
                durationMs: Math.max(0, Math.round(entry.duration)),
                size: resourceSize(entry),
                startedAt: Date.now() - Math.max(0, Math.round(entry.duration)),
                finishedAt: Date.now()
              });
              return;
            }
            if (entry.entryType !== "resource") return;
            var initiator = entry.initiatorType || "other";
            if (initiator === "fetch" || initiator === "xmlhttprequest" || initiator === "beacon" || initiator === "navigation") return;
            if (wasScripted(entry.name)) return;
            post({
              kind: "resource",
              id: "perf:" + initiator + ":" + clipURL(entry.name) + ":" + Math.round(entry.startTime),
              url: clipURL(entry.name),
              method: "GET",
              resourceType: mapInitiator(initiator, entry.name),
              status: entry.responseStatus > 0 ? entry.responseStatus : undefined,
              durationMs: Math.max(0, Math.round(entry.duration)),
              size: resourceSize(entry),
              startedAt: Date.now() - Math.max(0, Math.round(entry.duration)),
              finishedAt: Date.now()
            });
          });
        });
        try { observer.observe({ type: "resource", buffered: true }); } catch (error) {}
        try { observer.observe({ type: "navigation", buffered: true }); } catch (error) {}
      } catch (error) {}

      if (typeof window.fetch === "function") {
        var originalFetch = window.fetch.bind(window);
        window.fetch = async function (input, init) {
          var request;
          try {
            request = new Request(input, init);
          } catch (error) {
            return originalFetch(input, init);
          }
          var url = absoluteURL(request.url);
          var method = (request.method || "GET").toUpperCase();
          remember(url);
          var id = nextId("fetch");
          var started = Date.now();
          var requestHeaders = headersFrom(request.headers);
          var requestBody;
          if (method !== "GET" && method !== "HEAD") {
            try { requestBody = clip(await request.clone().text()); } catch (error) {}
          }
          post({
            kind: "start",
            id: id,
            url: clipURL(url),
            method: method,
            resourceType: "fetch",
            requestHeaders: requestHeaders,
            requestBody: requestBody,
            startedAt: started
          });
          try {
            var response = await originalFetch(request);
            var mime = "";
            var responseHeaders = {};
            try {
              mime = response.headers.get("content-type") || "";
              responseHeaders = headersFrom(response.headers);
            } catch (error) {}
            var responseBody;
            var truncated = false;
            var size;
            var lengthHeader = responseHeaders["content-length"] || responseHeaders["Content-Length"];
            if (lengthHeader && !isNaN(Number(lengthHeader))) size = Number(lengthHeader);
            if (isBinaryMime(mime)) {
              responseBody = "[Binary response" + (size ? ", " + size + " bytes" : "") + "]";
            } else {
              try {
                var cloned = response.clone();
                var text = await cloned.text();
                truncated = text.length > MAX_BODY;
                responseBody = truncated ? text.slice(0, MAX_BODY) : text;
                if (size == null) size = text.length;
              } catch (error) {}
            }
            post({
              kind: "finish",
              id: id,
              url: clipURL(url),
              method: method,
              resourceType: "fetch",
              status: response.status,
              statusText: response.statusText || undefined,
              mimeType: mime || undefined,
              responseHeaders: responseHeaders,
              responseBody: responseBody,
              truncated: truncated,
              size: size,
              durationMs: Date.now() - started,
              finishedAt: Date.now()
            });
            return response;
          } catch (error) {
            post({
              kind: "error",
              id: id,
              url: clipURL(url),
              method: method,
              resourceType: "fetch",
              error: errorMessage(error),
              durationMs: Date.now() - started,
              finishedAt: Date.now()
            });
            throw error;
          }
        };
      }

      if (window.XMLHttpRequest) {
        var originalOpen = XMLHttpRequest.prototype.open;
        var originalSend = XMLHttpRequest.prototype.send;
        var originalSetHeader = XMLHttpRequest.prototype.setRequestHeader;
        XMLHttpRequest.prototype.open = function (method, url) {
          this.__webuildfyNetwork = {
            method: String(method || "GET").toUpperCase(),
            url: absoluteURL(url),
            headers: {}
          };
          return originalOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.setRequestHeader = function (key, value) {
          if (this.__webuildfyNetwork) this.__webuildfyNetwork.headers[String(key)] = String(value);
          return originalSetHeader.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function (body) {
          var meta = this.__webuildfyNetwork || { method: "GET", url: "", headers: {} };
          var id = nextId("xhr");
          var started = Date.now();
          if (meta.url) remember(meta.url);
          var requestBody = clip(typeof body === "string" ? body : undefined);
          post({
            kind: "start",
            id: id,
            url: clipURL(meta.url),
            method: meta.method,
            resourceType: "xhr",
            requestHeaders: meta.headers,
            requestBody: requestBody,
            startedAt: started
          });
          this.addEventListener("loadend", function () {
            var raw = "";
            try { raw = this.getAllResponseHeaders() || ""; } catch (error) {}
            var responseHeaders = {};
            raw.trim().split(/[\r\n]+/).forEach(function (line) {
              var index = line.indexOf(":");
              if (index === -1) return;
              responseHeaders[line.slice(0, index).trim()] = line.slice(index + 1).trim();
            });
            var mime = responseHeaders["content-type"] || responseHeaders["Content-Type"] || "";
            var text = "";
            try {
              text = typeof this.responseText === "string" ? this.responseText : "";
            } catch (error) {}
            var sizeHeader = responseHeaders["content-length"] || responseHeaders["Content-Length"];
            var size = sizeHeader && !isNaN(Number(sizeHeader)) ? Number(sizeHeader) : (text ? text.length : undefined);
            if (this.status === 0) {
              post({
                kind: "error",
                id: id,
                url: clipURL(meta.url),
                method: meta.method,
                resourceType: "xhr",
                error: "Request failed",
                durationMs: Date.now() - started,
                finishedAt: Date.now()
              });
              return;
            }
            var responseBody = text;
            var truncated = text.length > MAX_BODY;
            if (truncated) responseBody = text.slice(0, MAX_BODY);
            if (isBinaryMime(mime)) {
              responseBody = "[Binary response" + (size ? ", " + size + " bytes" : "") + "]";
              truncated = false;
            }
            post({
              kind: "finish",
              id: id,
              url: clipURL(meta.url),
              method: meta.method,
              resourceType: "xhr",
              status: this.status,
              statusText: this.statusText || undefined,
              mimeType: mime || undefined,
              responseHeaders: responseHeaders,
              responseBody: responseBody,
              truncated: truncated,
              size: size,
              durationMs: Date.now() - started,
              finishedAt: Date.now()
            });
          });
          return originalSend.apply(this, arguments);
        };
      }

      if (window.WebSocket) {
        var NativeWebSocket = window.WebSocket;
        function WrappedWebSocket(url, protocols) {
          var socket = protocols === undefined ? new NativeWebSocket(url) : new NativeWebSocket(url, protocols);
          var absolute = absoluteURL(url);
          var id = nextId("ws");
          var started = Date.now();
          remember(absolute);
          post({
            kind: "start",
            id: id,
            url: clipURL(absolute),
            method: "GET",
            resourceType: "webSocket",
            startedAt: started
          });
          socket.addEventListener("open", function () {
            post({
              kind: "finish",
              id: id,
              url: clipURL(absolute),
              method: "GET",
              resourceType: "webSocket",
              status: 101,
              statusText: "Switching Protocols",
              durationMs: Date.now() - started,
              finishedAt: Date.now()
            });
          });
          socket.addEventListener("error", function () {
            post({
              kind: "error",
              id: id,
              url: clipURL(absolute),
              method: "GET",
              resourceType: "webSocket",
              error: "WebSocket error",
              durationMs: Date.now() - started,
              finishedAt: Date.now()
            });
          });
          return socket;
        }
        WrappedWebSocket.prototype = NativeWebSocket.prototype;
        WrappedWebSocket.CONNECTING = NativeWebSocket.CONNECTING;
        WrappedWebSocket.OPEN = NativeWebSocket.OPEN;
        WrappedWebSocket.CLOSING = NativeWebSocket.CLOSING;
        WrappedWebSocket.CLOSED = NativeWebSocket.CLOSED;
        window.WebSocket = WrappedWebSocket;
      }

      if (navigator.sendBeacon) {
        var originalBeacon = navigator.sendBeacon.bind(navigator);
        navigator.sendBeacon = function (url, data) {
          var absolute = absoluteURL(url);
          var id = nextId("beacon");
          var started = Date.now();
          remember(absolute);
          var requestBody = clip(typeof data === "string" ? data : undefined);
          post({
            kind: "start",
            id: id,
            url: clipURL(absolute),
            method: "POST",
            resourceType: "other",
            requestBody: requestBody,
            startedAt: started
          });
          var ok = false;
          try {
            ok = originalBeacon(url, data);
          } catch (error) {
            post({
              kind: "error",
              id: id,
              error: errorMessage(error),
              durationMs: Date.now() - started,
              finishedAt: Date.now()
            });
            throw error;
          }
          post({
            kind: ok ? "finish" : "error",
            id: id,
            url: clipURL(absolute),
            method: "POST",
            resourceType: "other",
            status: ok ? 204 : undefined,
            statusText: ok ? "No Content" : undefined,
            error: ok ? undefined : "Beacon failed",
            durationMs: Date.now() - started,
            finishedAt: Date.now()
          });
          return ok;
        };
      }
    })();
    """#
}

struct WorkspaceWebView: NSViewRepresentable {
    let webView: WKWebView
    var testingViewport: CGSize? = nil

    func makeNSView(context: Context) -> NSView {
        let container = WorkspacePreviewContainer()
        container.testingViewport = testingViewport
        attach(webView, to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        (container as? WorkspacePreviewContainer)?.testingViewport = testingViewport
        if container.subviews.first !== webView {
            container.subviews.forEach { $0.removeFromSuperview() }
            attach(webView, to: container)
        } else {
            (webView.navigationDelegate as? WorkspacePreviewWebHost)?.refreshCropOverlay(for: webView)
        }
    }

    private func attach(_ webView: WKWebView, to container: NSView) {
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
        (webView.navigationDelegate as? WorkspacePreviewWebHost)?.refreshCropOverlay(for: webView)
    }
}

private final class WorkspacePreviewContainer: NSView {
    var testingViewport: CGSize? { didSet { needsLayout = true } }

    override func layout() {
        super.layout()
        let size = testingViewport ?? frame.size
        if bounds.size != size { setBoundsSize(size) }
        subviews.first?.autoresizingMask = []
        subviews.first?.frame = CGRect(origin: .zero, size: size)
    }
}
