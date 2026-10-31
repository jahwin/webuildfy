import AppKit
import Network
import WebKit
import XCTest
@testable import WebuildfyMac

@MainActor
final class WorkspacePreviewRetryTests: XCTestCase {
    func testReloadRetriesAnUnreachableFirstDocument() async throws {
        _ = NSApplication.shared
        let server = try PreviewTestServer(failures: ["/first": 0])
        try await server.start()
        let url = URL(string: server.url("/first"))!
        await server.stopListening()
        let host = WorkspacePreviewWebHost(projectId: -987_655)
        defer { host.remove("first") }
        let failedTwice = expectation(description: "Reload retries the requested address")
        var failures = 0
        host.onDocumentFinished = { tabId, succeeded in
            XCTAssertFalse(succeeded)
            failures += 1
            if failures == 1 {
                host.reload(tabId)
            } else if failures == 2 {
                failedTwice.fulfill()
            }
        }
        host.load(url, in: "first")
        await fulfillment(of: [failedTwice], timeout: 10)
    }

    func testEveryWaitingTabRetriesUntilItsDocumentLoads() async throws {
        let server = try PreviewTestServer(failures: ["/first": 2, "/second": 4])
        try await server.start()
        defer { server.stop() }
        let model = workspace(server: server, paths: ["/first", "/second"])
        defer { stop(model) }

        let loaded = expectation(description: "Both tabs load after startup errors")
        loaded.expectedFulfillmentCount = 2
        var loadedTabs = Set<String>()
        var failures = 0
        let finished = model.webHost.onDocumentFinished
        model.webHost.onDocumentFinished = { tabId, succeeded in
            finished?(tabId, succeeded)
            if succeeded, loadedTabs.insert(tabId).inserted {
                loaded.fulfill()
            } else if !succeeded {
                failures += 1
            }
        }

        sendStatus("running")
        await fulfillment(of: [loaded], timeout: 20)
        XCTAssertEqual(failures, 6)
        XCTAssertEqual(server.requests["/first"], 3)
        XCTAssertEqual(server.requests["/second"], 5)

        let requests = server.requests
        try await Task.sleep(for: .milliseconds(2_300))
        XCTAssertEqual(server.requests, requests, "Successful tabs must stop refreshing")
    }

    func testStoppingActionCancelsRetries() async throws {
        let server = try PreviewTestServer(failures: ["/first": .max])
        try await server.start()
        defer { server.stop() }
        let model = workspace(server: server, paths: ["/first"])
        defer { stop(model) }

        let failed = expectation(description: "Preview fails while the action runs")
        var reportedFailure = false
        let finished = model.webHost.onDocumentFinished
        model.webHost.onDocumentFinished = { tabId, succeeded in
            finished?(tabId, succeeded)
            if !succeeded, !reportedFailure {
                reportedFailure = true
                failed.fulfill()
            }
        }

        sendStatus("running")
        await fulfillment(of: [failed], timeout: 10)
        sendStatus("stopped")
        let requests = server.requests
        try await Task.sleep(for: .milliseconds(2_300))
        XCTAssertEqual(server.requests, requests, "Stopped actions must not reload failed tabs")
    }

    private func workspace(server: PreviewTestServer, paths: [String]) -> ProjectWorkspaceViewModel {
        _ = NSApplication.shared
        let model = ProjectWorkspaceViewModel(projectId: -987_654)
        model.projectActions = [ProjectAction(
            id: 1, projectId: -987_654, name: "Dev server", command: "dev",
            previewUrl: server.url("/"), workingDirectory: nil, runOnStartup: false,
            runOnClose: false, isLongRunning: true, sortOrder: 0, createdAt: "",
            status: "idle", livePreviewUrl: nil, previewReady: false
        )]
        model.previewTabs = paths.map { path in
            WorkspacePreviewTab(id: path, label: path, url: server.url(path), isPrimary: false, isBookmarked: false)
        }
        model.activeTabId = paths[0]
        for tab in model.previewTabs {
            // A view with no first document reproduces WebKit's no-op reload case.
            _ = model.webHost.webView(for: tab.id)
        }
        return model
    }

    private func sendStatus(_ status: String) {
        ProjectActionsClient.shared.publishStatusEvent(projectId: -987_654, payload: ["actionId": 1, "status": status])
    }

    private func stop(_ model: ProjectWorkspaceViewModel) {
        sendStatus("stopped")
        for tab in model.previewTabs { model.webHost.remove(tab.id) }
    }
}

/// Real HTTP responses exercise WebKit's navigation callbacks, including successful
/// navigation to a temporary 503 page before the application becomes ready.
@MainActor
final class PreviewTestServer {
    private let listener: NWListener
    private let failures: [String: Int]
    private let content: String?
    var contentURL: URL?
    private let redirects: [String: String]
    private var connections: [NWConnection] = []
    private var requestCounts: [String: Int] = [:]

    var requests: [String: Int] {
        requestCounts.filter { failures[$0.key] != nil }
    }

    init(failures: [String: Int], content: String? = nil, redirects: [String: String] = [:]) throws {
        self.failures = failures
        self.content = content
        self.redirects = redirects
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                self?.accept(connection)
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.listener.stateUpdateHandler = nil
                    continuation.resume()
                case .failed(let error):
                    self?.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            Task { @MainActor in
                guard let self, let data, !data.isEmpty,
                      let request = String(data: data, encoding: .utf8),
                      let path = request.split(separator: " ").dropFirst().first.map(String.init)
                else { connection.cancel(); return }
                self.requestCounts[path, default: 0] += 1
                if let target = self.redirects[path] {
                    let response = "HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                let unavailable = self.requestCounts[path, default: 0] <= self.failures[path, default: 0]
                let status = unavailable ? "503 Service Unavailable" : "200 OK"
                let fileContent = self.contentURL.flatMap { try? String(contentsOf: $0) }
                let body = unavailable ? "<html><body>\(status)</body></html>" : fileContent ?? self.content ?? "<html><body>\(status)</body></html>"
                let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    func url(_ path: String) -> String {
        "http://127.0.0.1:\(listener.port!.rawValue)\(path)"
    }

    func stop() {
        listener.cancel()
        connections.forEach { $0.cancel() }
    }

    func stopListening() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [weak self] state in
                if case .cancelled = state {
                    self?.listener.stateUpdateHandler = nil
                    continuation.resume()
                }
            }
            listener.cancel()
        }
    }
}
