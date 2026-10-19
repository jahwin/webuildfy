import Network
import XCTest
@testable import WebuildfyMac

final class PreviewAvailabilityTests: XCTestCase {
    func testServerIdentityIgnoresPathAndLoopbackAlias() {
        let page = PreviewServerIdentity(urlString: "http://localhost:5173/dashboard?next=1")
        let alias = PreviewServerIdentity(urlString: "http://127.0.0.1:5173")
        XCTAssertEqual(page, alias)
        XCTAssertEqual(page?.port, 5173)
        XCTAssertNotEqual(page, PreviewServerIdentity(urlString: "http://localhost:3000"))
        XCTAssertEqual(PreviewServerIdentity(urlString: "http://localhost")?.port, 80)
    }

    func testRetryDelayBacksOffThenStaysSlow() {
        XCTAssertEqual(PreviewReachability.retryDelay(afterAttempt: 0), .milliseconds(250))
        XCTAssertEqual(PreviewReachability.retryDelay(afterAttempt: 1), .milliseconds(500))
        XCTAssertEqual(PreviewReachability.retryDelay(afterAttempt: 3), .milliseconds(1_500))
        XCTAssertEqual(PreviewReachability.retryDelay(afterAttempt: 8), .milliseconds(2_000))
    }

    func testOnlyConnectionFailuresCountAsUnavailable() {
        let refused = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)
        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        let wrapped = NSError(
            domain: "WebKitErrorDomain",
            code: 0,
            userInfo: [NSUnderlyingErrorKey: refused]
        )
        XCTAssertTrue(PreviewReachability.isServerUnavailable(refused))
        XCTAssertTrue(PreviewReachability.isServerUnavailable(wrapped))
        XCTAssertFalse(PreviewReachability.isServerUnavailable(cancelled))
    }

    func testLocalPreviewLoadFailuresRetry() {
        let url = "http://localhost:5173"
        let webkit = NSError(domain: "WebKitErrorDomain", code: 101)
        let interrupted = NSError(domain: "WebKitErrorDomain", code: 102)
        let remote = NSError(domain: "WebKitErrorDomain", code: 101)
        XCTAssertTrue(PreviewReachability.shouldRetryPreviewLoad(error: webkit, url: url))
        XCTAssertFalse(PreviewReachability.shouldRetryPreviewLoad(error: interrupted, url: url))
        XCTAssertFalse(PreviewReachability.shouldRetryPreviewLoad(error: webkit, url: "https://example.com"))
        XCTAssertFalse(PreviewReachability.shouldRetryPreviewLoad(error: remote, url: "https://example.com"))
    }

    func testServerErrorResponsesRemainPending() {
        XCTAssertTrue(PreviewReachability.shouldRetryPreviewResponse(statusCode: 503))
        XCTAssertTrue(PreviewReachability.shouldRetryPreviewResponse(statusCode: 500))
        XCTAssertFalse(PreviewReachability.shouldRetryPreviewResponse(statusCode: 200))
        XCTAssertFalse(PreviewReachability.shouldRetryPreviewResponse(statusCode: 404))
        XCTAssertFalse(PreviewReachability.shouldRetryPreviewResponse(statusCode: nil))
    }

    func testClosedPortDoesNotWaitForTheTimeout() async {
        let started = Date()
        let open = await PreviewPortProbe.isOpen(host: "127.0.0.1", port: 1, timeout: 2)
        XCTAssertFalse(open)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testOpenPortIsDetected() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in connection.cancel() }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue {
                        resumed.resume { continuation.resume(returning: port) }
                    }
                case .failed(let error):
                    resumed.resume { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: .global(qos: .utility))
        }
        defer { listener.cancel() }

        let open = await PreviewPortProbe.isOpen(host: "127.0.0.1", port: Int(port), timeout: 1)
        XCTAssertTrue(open)
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private var resumed = false
    func resume(_ body: () -> Void) {
        guard !resumed else { return }
        resumed = true
        body()
    }
}
