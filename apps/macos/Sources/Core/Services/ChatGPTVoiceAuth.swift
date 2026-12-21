import Foundation
import WebKit

struct ChatGPTVoiceSession: Equatable {
    var accessToken: String
    var email: String?
}

enum ChatGPTVoiceAuth {
    static let loginURL = URL(string: "https://chatgpt.com/auth/login")!
    static let sessionURL = URL(string: "https://chatgpt.com/api/auth/session")!
    static let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let dataStoreIdentifier = UUID(uuidString: "7C3E1A90-4B2F-4D61-9E18-2A6F0C8B5D47")!

    static var websiteDataStore: WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: dataStoreIdentifier)
    }

    static func parseSession(_ data: Data) -> ChatGPTVoiceSession? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseSession(object)
    }

    static func parseSession(_ object: [String: Any]) -> ChatGPTVoiceSession? {
        let token = ((object["accessToken"] as? String) ?? (object["access_token"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        let user = object["user"] as? [String: Any]
        let email = ((user?["email"] as? String) ?? (object["email"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ChatGPTVoiceSession(accessToken: token, email: (email?.isEmpty == false) ? email : nil)
    }

    static func parseSessionJSON(_ raw: String) -> ChatGPTVoiceSession? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        return parseSession(data)
    }

    static func isUsableAccessToken(_ token: String, now: Date = Date()) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let segments = trimmed.split(separator: ".")
        guard segments.count == 3 else { return true }
        let payload = segments[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = payload + String(repeating: "=", count: (4 - payload.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: padded),
              let claims = try? JSONDecoder().decode(ChatGPTVoiceClaims.self, from: bytes)
        else { return true }
        return claims.exp >= now.addingTimeInterval(60).timeIntervalSince1970
    }

    static func isChatGPTHost(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") || host == "chat.openai.com"
    }

    @MainActor
    static func refreshSessionFromCookies() async -> ChatGPTVoiceSession? {
        let cookies = await allCookies()
        guard !cookies.isEmpty else { return nil }

        var request = URLRequest(url: sessionURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://chatgpt.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
        let header = HTTPCookie.requestHeaderFields(with: cookiesMatching(sessionURL, cookies: cookies))
        for (field, value) in header {
            request.setValue(value, forHTTPHeaderField: field)
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(status) else { return nil }
            return parseSession(data)
        } catch {
            return nil
        }
    }

    @MainActor
    static func clearWebsiteData() async {
        let store = websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: types, modifiedSince: .distantPast)
    }

    @MainActor
    private static func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    private static func cookiesMatching(_ url: URL, cookies: [HTTPCookie]) -> [HTTPCookie] {
        cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard let host = url.host?.lowercased() else { return false }
            return host == domain || host.hasSuffix(".\(domain)") || domain.hasSuffix("chatgpt.com")
                || domain.hasSuffix("openai.com")
        }
    }
}

private struct ChatGPTVoiceClaims: Decodable {
    let exp: TimeInterval
}
