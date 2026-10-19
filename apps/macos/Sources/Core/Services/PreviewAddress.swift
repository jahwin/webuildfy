import Foundation

enum PreviewAddress {
    static func normalize(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withProtocol: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            withProtocol = trimmed
        } else {
            withProtocol = "\(defaultProtocol(for: trimmed))://\(trimmed)"
        }

        guard var components = URLComponents(string: withProtocol),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host != nil
        else {
            return nil
        }

        if let host = components.host?.lowercased(),
           host == "127.0.0.1" || host == "0.0.0.0" || host == "::1" || host == "[::1]"
        {
            components.host = "localhost"
        }

        return components.url?.absoluteString
    }

    static func display(_ url: String) -> String {
        guard let parsed = URL(string: url), let host = parsed.host else { return url }
        let path = parsed.path.isEmpty ? "/" : parsed.path
        let suffix = path + (parsed.query.map { "?\($0)" } ?? "") + (parsed.fragment.map { "#\($0)" } ?? "")
        let authority = host + (parsed.port.map { ":\($0)" } ?? "")
        if suffix == "/" { return authority }
        return authority + suffix
    }

    static func tabLabel(for url: String?) -> String {
        guard let url, let parsed = URL(string: url) else { return "New tab" }
        let path = parsed.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let last = path.split(separator: "/").last, !last.isEmpty {
            return String(last).removingPercentEncoding ?? String(last)
        }
        return parsed.host ?? display(url)
    }

    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        samePage(lhs, rhs) && URL(string: lhs)?.fragment == URL(string: rhs)?.fragment
    }

    /// Same host and port. Path, query, and fragment are ignored. A missing port uses the
    /// scheme default (80 or 443). `127.0.0.1` and `localhost` count as the same host.
    static func sameServer(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = URL(string: lhs), let right = URL(string: rhs) else {
            return lhs == rhs
        }
        return previewHost(left) == previewHost(right) && previewPort(left) == previewPort(right)
    }

    /// Same document, including the port. `127.0.0.1` and `localhost` count as the same host,
    /// and a missing path counts as `/`. Used so an action does not reload a preview it already opened.
    static func samePage(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = URL(string: lhs), let right = URL(string: rhs) else {
            return lhs == rhs
        }
        return left.scheme?.lowercased() == right.scheme?.lowercased()
            && previewHost(left) == previewHost(right)
            && previewPort(left) == previewPort(right)
            && previewPath(left) == previewPath(right)
            && left.query == right.query
    }

    private static func previewHost(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host == "127.0.0.1" || host == "0.0.0.0" || host == "::1" || host == "[::1]" {
            return "localhost"
        }
        return host
    }

    private static func previewPort(_ url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    private static func previewPath(_ url: URL) -> String {
        let path = url.path
        if path.isEmpty || path == "/" { return "/" }
        return path
    }

    static func isLocalDev(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "0.0.0.0" || host == "::1" || host == "[::1]"
    }

    static func isSecure(_ url: String) -> Bool {
        url.lowercased().hasPrefix("https://")
    }

    /// A typed address we can open as-is. Bare ports and single words stay suggestions, not a direct open.
    static func canOfferDirectOpen(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let normalized = normalize(trimmed),
              let host = URL(string: normalized)?.host?.lowercased()
        else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "0.0.0.0" { return true }
        return host.contains(".")
    }

    private static func defaultProtocol(for input: String) -> String {
        let host = input.split(separator: "/").first.map(String.init)?.split(separator: ":").first.map(String.init) ?? input
        let lowered = host.lowercased()
        if lowered == "localhost" || lowered == "127.0.0.1" || lowered.hasPrefix("192.168.") || lowered.hasPrefix("10.") {
            return "http"
        }
        return "https"
    }
}
