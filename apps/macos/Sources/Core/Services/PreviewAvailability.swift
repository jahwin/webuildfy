import Darwin
import Foundation

enum PreviewReachability {
    /// Pause between checks. The first check is immediate; later ones back off and then stay at 2 seconds.
    static func retryDelay(afterAttempt attempt: Int) -> Duration {
        let milliseconds = [250, 500, 1_000, 1_500]
        let delay = attempt >= 0 && attempt < milliseconds.count ? milliseconds[attempt] : 2_000
        return .milliseconds(delay)
    }

    static func isServerUnavailable(_ error: Error) -> Bool {
        let nsError = error as NSError
        if isUnavailable(nsError) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isUnavailable(underlying as NSError)
        }
        return false
    }

    /// Main-frame preview load failed while a dev server may still be starting.
    static func shouldRetryPreviewLoad(error: Error, url: String) -> Bool {
        if isServerUnavailable(error) { return true }
        guard PreviewAddress.isLocalDev(url) else { return false }
        let nsError = error as NSError
        if nsError.domain == "WebKitErrorDomain" {
            return nsError.code != 102
        }
        return false
    }

    static func shouldRetryPreviewResponse(statusCode: Int?) -> Bool {
        statusCode.map { (500..<600).contains($0) } ?? false
    }

    private static func isUnavailable(_ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        switch error.code {
        case NSURLErrorTimedOut,
             NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorNotConnectedToInternet,
             NSURLErrorResourceUnavailable,
             NSURLErrorSecureConnectionFailed:
            return true
        default:
            return false
        }
    }
}

struct PreviewServerIdentity: Hashable, Sendable {
    var host: String
    var port: Int

    init?(urlString: String) {
        guard let normalized = PreviewAddress.normalize(urlString),
              let url = URL(string: normalized),
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty
        else { return nil }
        if rawHost == "127.0.0.1" || rawHost == "0.0.0.0" || rawHost == "::1" || rawHost == "[::1]" {
            host = "localhost"
        } else {
            host = rawHost
        }
        let scheme = url.scheme?.lowercased() == "https" ? "https" : "http"
        port = url.port ?? (scheme == "https" ? 443 : 80)
    }

    /// Addresses to try, cheapest first. Local servers are probed on IPv4 so a DNS lookup is unnecessary.
    var probeHosts: [String] {
        host == "localhost" ? ["127.0.0.1", "::1"] : [host]
    }
}

enum PreviewPortProbe {
    static func isOpen(_ server: PreviewServerIdentity) async -> Bool {
        for host in server.probeHosts {
            if await isOpen(host: host, port: server.port) { return true }
        }
        return false
    }

    static func isOpen(host: String, port: Int, timeout: TimeInterval = 0.35) async -> Bool {
        guard port > 0, port < 65_536 else { return false }
        return await Task.detached(priority: .utility) {
            connect(host: host, port: UInt16(port), timeout: timeout)
        }.value
    }

    /// Non-blocking TCP connect. A refused local port returns immediately; nothing is sent to the server.
    private static func connect(host: String, port: UInt16, timeout: TimeInterval) -> Bool {
        var hints = addrinfo()
        hints.ai_flags = host.unicodeScalars.allSatisfy(isNumericHost) ? AI_NUMERICHOST : AI_ADDRCONFIG
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let info else { return false }
        defer { freeaddrinfo(info) }

        var cursor: UnsafeMutablePointer<addrinfo>? = info
        while let node = cursor {
            cursor = node.pointee.ai_next
            let socketFD = socket(node.pointee.ai_family, node.pointee.ai_socktype, node.pointee.ai_protocol)
            if socketFD < 0 { continue }
            defer { Darwin.close(socketFD) }

            let flags = fcntl(socketFD, F_GETFL, 0)
            if flags < 0 || fcntl(socketFD, F_SETFL, flags | O_NONBLOCK) < 0 { continue }

            if Darwin.connect(socketFD, node.pointee.ai_addr, node.pointee.ai_addrlen) == 0 { return true }
            if errno != EINPROGRESS { continue }

            var pollFD = pollfd(fd: socketFD, events: Int16(POLLOUT), revents: 0)
            if poll(&pollFD, 1, Int32(timeout * 1_000)) <= 0 { continue }

            var soError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            let optionResult = withUnsafeMutablePointer(to: &soError) { pointer in
                getsockopt(socketFD, SOL_SOCKET, SO_ERROR, pointer, &length)
            }
            if optionResult == 0 && soError == 0 { return true }
        }
        return false
    }

    private static func isNumericHost(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "." || scalar == ":" || scalar.isASCII && scalar.value >= 48 && scalar.value <= 57
            || (scalar.value >= 65 && scalar.value <= 70) || (scalar.value >= 97 && scalar.value <= 102)
    }
}
