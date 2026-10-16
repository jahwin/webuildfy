import Foundation

struct PreviewAddressHistoryEntry: Codable, Equatable, Identifiable {
    var url: String
    var title: String
    var visitedAt: Date
    var visitCount: Int

    var id: String { url }
}

enum PreviewAddressHistoryStore {
    private static let defaultURL = DatabasePaths.applicationSupportDirectory
        .appendingPathComponent("preview-address-history.json")
    private static var storageURL = defaultURL
    private static var cache: [PreviewAddressHistoryEntry]?
    private static let maxEntries = 50

    static func entries() -> [PreviewAddressHistoryEntry] {
        if let cache { return cache }
        let loaded = load()
        cache = loaded
        return loaded
    }

    static func record(url: String, title: String?, countVisit: Bool) {
        guard let normalized = PreviewAddress.normalize(url) else { return }
        var items = entries()
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let index = items.firstIndex(where: { PreviewAddress.samePage($0.url, normalized) }) {
            if countVisit {
                items[index].visitCount += 1
                items[index].visitedAt = Date()
            }
            if !cleanTitle.isEmpty {
                items[index].title = cleanTitle
            }
            items[index].url = normalized
        } else {
            items.append(
                PreviewAddressHistoryEntry(
                    url: normalized,
                    title: cleanTitle,
                    visitedAt: Date(),
                    visitCount: 1
                )
            )
        }
        items.sort { lhs, rhs in
            if lhs.visitedAt != rhs.visitedAt { return lhs.visitedAt > rhs.visitedAt }
            return lhs.visitCount > rhs.visitCount
        }
        if items.count > maxEntries {
            items = Array(items.prefix(maxEntries))
        }
        cache = items
        persist(items)
    }

    static func forget(url: String) {
        guard let normalized = PreviewAddress.normalize(url) else { return }
        var items = entries()
        items.removeAll { PreviewAddress.samePage($0.url, normalized) }
        cache = items
        persist(items)
    }

    static func useIsolatedStore(_ url: URL) {
        storageURL = url
        cache = []
    }

    static func restoreStore(url: URL, entries: [PreviewAddressHistoryEntry]) {
        storageURL = url
        cache = entries
    }

    private static func load() -> [PreviewAddressHistoryEntry] {
        guard let data = try? Data(contentsOf: storageURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([PreviewAddressHistoryEntry].self, from: data)) ?? []
    }

    private static func persist(_ items: [PreviewAddressHistoryEntry]) {
        let directory = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}

struct PreviewAddressSuggestion: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case open
        case history
        case localhost
    }

    var url: String
    var title: String
    var subtitle: String
    var kind: Kind
    var sectionID: String
    var sectionTitle: String

    var id: String { "\(kind.rawValue)|\(url)" }
}

struct PreviewAddressSuggestionSection: Identifiable, Equatable {
    var id: String
    var title: String
    var items: [PreviewAddressSuggestion]
}

enum PreviewAddressSuggestions {
    struct LocalServer: Equatable {
        var port: Int
        var note: String
    }

    static let localServers: [LocalServer] = [
        LocalServer(port: 3000, note: "Next.js, React, Express"),
        LocalServer(port: 5173, note: "Vite"),
        LocalServer(port: 8080, note: "Common dev server"),
        LocalServer(port: 8000, note: "Django, Python"),
        LocalServer(port: 4200, note: "Angular"),
        LocalServer(port: 5000, note: "Flask, ASP.NET"),
        LocalServer(port: 3001, note: "Extra Node app"),
        LocalServer(port: 4000, note: "Phoenix, Gatsby"),
        LocalServer(port: 4321, note: "Astro"),
        LocalServer(port: 5500, note: "Live Server"),
        LocalServer(port: 8888, note: "Jupyter"),
        LocalServer(port: 9000, note: "PHP, Play"),
        LocalServer(port: 4173, note: "Vite preview"),
        LocalServer(port: 5174, note: "Vite"),
        LocalServer(port: 8081, note: "Metro, webpack"),
        LocalServer(port: 1337, note: "Strapi, Svelte"),
    ]

    static func make(query: String, history: [PreviewAddressHistoryEntry]) -> [PreviewAddressSuggestion] {
        sections(query: query, history: history).flatMap(\.items)
    }

    static func sections(query: String, history: [PreviewAddressHistoryEntry]) -> [PreviewAddressSuggestionSection] {
        let needle = needle(from: query)
        let localIntent = prefersLocalServers(needle)
        let historyItems = historySuggestions(needle: needle, history: history, limit: needle.isEmpty ? 5 : 8)
        var localItems = localSuggestions(needle: needle, query: query, excluding: historyItems.map(\.url))

        if needle.isEmpty {
            localItems = Array(localItems.prefix(6))
        } else if !localIntent {
            localItems = Array(localItems.prefix(4))
        } else {
            localItems = Array(localItems.prefix(8))
        }

        var sections: [PreviewAddressSuggestionSection] = []
        func append(_ id: String, _ title: String, _ items: [PreviewAddressSuggestion]) {
            guard !items.isEmpty else { return }
            sections.append(PreviewAddressSuggestionSection(id: id, title: title, items: items))
        }

        if localIntent {
            append("local", "Local development", localItems)
            append("recent", "Recent", historyItems)
        } else {
            append("recent", "Recent", historyItems)
            append("local", "Local development", localItems)
        }

        if let open = openSuggestion(query: query),
           !sections.flatMap(\.items).contains(where: { PreviewAddress.samePage($0.url, open.url) })
        {
            sections.insert(
                PreviewAddressSuggestionSection(id: "open", title: "Go to", items: [open]),
                at: 0
            )
        }
        return sections
    }

    static func menuHeight(for sections: [PreviewAddressSuggestionSection]) -> CGFloat {
        let rows = sections.reduce(0) { $0 + $1.items.count }
        guard rows > 0 else { return 0 }
        return 12 + CGFloat(sections.count) * 22 + CGFloat(rows) * 40 + 28
    }

    private static func openSuggestion(query: String) -> PreviewAddressSuggestion? {
        guard PreviewAddress.canOfferDirectOpen(query), let url = PreviewAddress.normalize(query) else { return nil }
        return PreviewAddressSuggestion(
            url: url,
            title: "Open \(PreviewAddress.display(url))",
            subtitle: url,
            kind: .open,
            sectionID: "open",
            sectionTitle: "Go to"
        )
    }

    private static func historySuggestions(
        needle: String,
        history: [PreviewAddressHistoryEntry],
        limit: Int
    ) -> [PreviewAddressSuggestion] {
        let sorted = history.sorted { lhs, rhs in
            if lhs.visitedAt != rhs.visitedAt { return lhs.visitedAt > rhs.visitedAt }
            return lhs.visitCount > rhs.visitCount
        }
        let matched = sorted.filter { entry in
            guard !needle.isEmpty else { return true }
            let display = PreviewAddress.display(entry.url).lowercased()
            return display.contains(needle)
                || entry.url.lowercased().contains(needle)
                || entry.title.lowercased().contains(needle)
        }
        return matched.prefix(limit).map { entry in
            let display = PreviewAddress.display(entry.url)
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return PreviewAddressSuggestion(
                url: entry.url,
                title: title.isEmpty ? display : title,
                subtitle: title.isEmpty ? "" : display,
                kind: .history,
                sectionID: "recent",
                sectionTitle: "Recent"
            )
        }
    }

    private static func localSuggestions(needle: String, query: String, excluding urls: [String]) -> [PreviewAddressSuggestion] {
        guard needle.isEmpty || prefersLocalServers(needle) || needle.contains("local") || needle.contains("127.") else {
            return []
        }
        var servers = localServers.filter { matches($0, needle: needle) }
        if let port = explicitPort(in: query), !servers.contains(where: { $0.port == port }) {
            let typed = String(port)
            let stillTypingKnownPort = localServers.contains { server in
                let text = String(server.port)
                return text.hasPrefix(typed) && text != typed
            }
            if !stillTypingKnownPort {
                servers.insert(LocalServer(port: port, note: "Custom port"), at: 0)
            }
        }
        servers.sort { lhs, rhs in
            let left = rank(lhs.port, needle: needle)
            let right = rank(rhs.port, needle: needle)
            if left != right { return left < right }
            let leftIndex = localServers.firstIndex { $0.port == lhs.port } ?? 999
            let rightIndex = localServers.firstIndex { $0.port == rhs.port } ?? 999
            return leftIndex < rightIndex
        }
        return servers.compactMap { server in
            let url = "http://localhost:\(server.port)"
            if urls.contains(where: { PreviewAddress.samePage($0, url) }) { return nil }
            return PreviewAddressSuggestion(
                url: url,
                title: "localhost:\(server.port)",
                subtitle: server.note,
                kind: .localhost,
                sectionID: "local",
                sectionTitle: "Local development"
            )
        }
    }

    private static func matches(_ server: LocalServer, needle: String) -> Bool {
        if needle.isEmpty { return true }
        let portText = String(server.port)
        let display = "localhost:\(portText)"
        if display.contains(needle) || portText.contains(needle.filter(\.isNumber).isEmpty ? needle : needle.filter(\.isNumber)) {
            return true
        }
        if "localhost".hasPrefix(needle) || needle == "127.0.0.1" || needle == "0.0.0.0" { return true }
        if needle.hasPrefix("localhost:") || needle.hasPrefix("127.0.0.1:") || needle.hasPrefix("0.0.0.0:") {
            let suffix = needle.split(separator: ":").last.map(String.init) ?? ""
            let digits = suffix.filter(\.isNumber)
            if digits.isEmpty { return true }
            return portText.hasPrefix(digits)
        }
        let digits = needle.filter(\.isNumber)
        if !digits.isEmpty, needle.allSatisfy({ $0.isNumber || $0 == ":" }) {
            return portText.hasPrefix(digits)
        }
        return false
    }

    private static func rank(_ port: Int, needle: String) -> Int {
        let digits = needle.filter(\.isNumber)
        guard !digits.isEmpty else { return 1 }
        let text = String(port)
        if text == digits { return 0 }
        if text.hasPrefix(digits) { return 1 }
        return 2
    }

    private static func explicitPort(in query: String) -> Int? {
        let value = needle(from: query)
        if let port = Int(value.filter(\.isNumber)), value.allSatisfy({ $0.isNumber }), (1...65535).contains(port) {
            return port
        }
        for prefix in ["localhost:", "127.0.0.1:", "0.0.0.0:"] where value.hasPrefix(prefix) {
            let rest = value.dropFirst(prefix.count)
            let digits = rest.prefix { $0.isNumber }
            if let port = Int(digits), (1...65535).contains(port), !digits.isEmpty {
                return port
            }
        }
        return nil
    }

    private static func prefersLocalServers(_ needle: String) -> Bool {
        if needle.isEmpty { return false }
        if needle.allSatisfy(\.isNumber) { return true }
        if needle.hasPrefix("localhost") || needle.hasPrefix("127.0.0.1") || needle.hasPrefix("0.0.0.0") { return true }
        if needle.hasPrefix(":") { return true }
        if "localhost".hasPrefix(needle), needle.count >= 2 { return true }
        return false
    }

    private static func needle(from query: String) -> String {
        var value = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        return value
    }
}
