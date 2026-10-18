import Foundation

/// Formats workspace editor text so saved files and new lines stay readable.
enum WorkspaceCodeFormatter {
    struct Result: Equatable {
        var text: String
        var caret: Int
    }

    /// Reformats a whole buffer. The caret is a UTF-16 offset and comes back on the same code.
    static func format(_ text: String, fileName: String, caret: Int = 0) -> Result {
        let source = text as NSString
        let safeCaret = min(max(0, caret), source.length)
        guard source.length <= 1_000_000, let mode = mode(for: languageID(for: fileName)) else {
            return Result(text: text, caret: safeCaret)
        }
        let spans = lineSpans(source)
        if spans.contains(where: { $0.bodyEnd - $0.bodyStart > 8_000 }) {
            return Result(text: text, caret: safeCaret)
        }
        let newline = source.range(of: "\r\n").location == NSNotFound ? "\n" : "\r\n"
        let unit = indentUnit(in: source, language: languageID(for: fileName))
        switch mode {
        case .tidy:
            return render(source, spans: spans, newline: newline, caret: safeCaret) { body, _ in
                trimTrailing(body as String)
            }
        case .braces(let syntax):
            return renderBraces(source, spans: spans, syntax: syntax, unit: unit, newline: newline, caret: safeCaret)
        case .markup(let html):
            return renderMarkup(source, spans: spans, html: html, unit: unit, newline: newline, caret: safeCaret)
        }
    }

    /// Text to insert for Return, plus the UTF-16 caret offset inside that insertion.
    static func newlineInsertion(in text: NSString, selection: NSRange, fileName: String) -> (text: String, caret: Int) {
        let location = min(max(0, selection.location), text.length)
        let selectionEnd = min(text.length, location + max(0, selection.length))
        let start = lineStart(text, location)
        let end = lineEnd(text, location)
        let line = text.substring(with: NSRange(location: start, length: end - start))
        let leading = leadingWhitespace(line)
        let language = languageID(for: fileName)
        let unit = indentUnit(in: text, language: language)
        var extra = ""
        if let syntax = newlineSyntax(for: language) {
            let scanned = scanBracePrefix(text, syntax: syntax, lineStart: start, caret: location)
            if scanned.inCode {
                if scanned.depthAtCaret > scanned.depthAtLine {
                    extra = unit
                } else if syntax.caseLabels, isCaseLabel(codeBeforeCaret(text, lineStart: start, caret: location)) {
                    extra = unit
                }
            }
        }
        if extra.isEmpty, language == "python" || language == "ruby", endsWithColon(text, lineStart: start, caret: location, language: language) {
            extra = unit
        }
        let spansLines = selectionEnd > end
        if selection.length == 0, !spansLines, !extra.isEmpty, let opener = lastNonSpace(text, from: start, to: location),
           let closer = firstNonSpace(text, from: location, to: end), matches(opener, closer) {
            let middle = "\n" + leading + extra
            return (middle + "\n" + leading, (middle as NSString).length)
        }
        let inserted = "\n" + leading + extra
        return (inserted, (inserted as NSString).length)
    }
}

private extension WorkspaceCodeFormatter {
    enum Mode {
        case tidy
        case braces(BraceSyntax)
        case markup(html: Bool)
    }

    struct BraceSyntax {
        var slashComment: Bool
        var hashComment: Bool
        var blockComment: Bool
        var nestedBlock: Bool
        var doubleQuote: Bool
        var singleQuote: Bool
        var template: Bool
        var goRaw: Bool
        var rustRaw: Bool
        var swiftMultiline: Bool
        var charLiteral: Bool
        var regex: Bool
        var caseLabels: Bool
    }

    enum Lex: Equatable {
        case code
        case block(Int)
        case string(UInt16)
        case template
        case goRaw
        case rustRaw(Int)
        case swiftMultiline
    }

    struct LineSpan {
        var bodyStart: Int
        var bodyEnd: Int
        var next: Int
    }

    static func languageID(for fileName: String) -> String {
        let name = fileName.lowercased()
        let byName = ["dockerfile": "shell", "makefile": "shell", ".gitignore": "ini", ".env": "ini", ".env.local": "ini", ".env.example": "ini"]
        if let match = byName[name] { return match }
        let extensionName = fileExtension(name)
        let byExtension = [
            "js": "javascript", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript",
            "ts": "typescript", "tsx": "typescript",
            "json": "json",
            "html": "html", "htm": "html", "vue": "html", "svelte": "html",
            "css": "css", "scss": "css", "less": "css", "sass": "sass",
            "md": "markdown", "mdx": "markdown",
            "yaml": "yaml", "yml": "yaml",
            "xml": "xml", "svg": "xml",
            "sql": "sql", "prisma": "sql",
            "py": "python", "rb": "ruby", "go": "go", "rs": "rust",
            "java": "java", "kt": "kotlin", "swift": "swift", "php": "php",
            "cs": "csharp", "cpp": "cpp", "c": "c", "h": "c",
            "sh": "shell", "bash": "shell", "zsh": "shell",
            "graphql": "graphql", "gql": "graphql",
            "toml": "ini", "env": "ini",
        ]
        return byExtension[extensionName] ?? "plaintext"
    }

    static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else { return "" }
        return String(name[name.index(after: dot)...])
    }

    static func mode(for language: String) -> Mode? {
        switch language {
        case "markdown", "plaintext", "sass": return nil
        case "python", "ruby", "yaml", "shell", "ini", "sql": return .tidy
        case "html": return .markup(html: true)
        case "xml": return .markup(html: false)
        case "json": return .braces(syntax(slash: false, hash: false, block: false, double: true, single: false, template: false, char: false, regex: false, cases: false))
        case "css": return .braces(syntax(slash: false, hash: false, block: true, double: true, single: true, template: false, char: false, regex: false, cases: false))
        case "javascript", "typescript": return .braces(syntax(slash: true, hash: false, block: true, double: true, single: true, template: true, char: false, regex: true, cases: true))
        case "go": return .braces(syntax(slash: true, hash: false, block: true, double: true, single: false, template: false, char: true, regex: false, cases: true, goRaw: true))
        case "rust": return .braces(syntax(slash: true, hash: false, block: true, double: true, single: false, template: false, char: true, regex: false, cases: false, rustRaw: true, nested: true))
        case "swift": return .braces(syntax(slash: true, hash: false, block: true, double: true, single: false, template: false, char: true, regex: false, cases: true, swiftMultiline: true))
        case "java", "kotlin", "csharp", "c", "cpp", "php":
            return .braces(syntax(slash: true, hash: language == "php", block: true, double: true, single: language == "php", template: false, char: language != "php", regex: false, cases: true))
        case "graphql": return .braces(syntax(slash: false, hash: true, block: false, double: true, single: false, template: false, char: false, regex: false, cases: false))
        default: return nil
        }
    }

    static func newlineSyntax(for language: String) -> BraceSyntax? {
        if case .braces(let syntax) = mode(for: language) { return syntax }
        switch language {
        case "python": return syntax(slash: false, hash: true, block: false, double: true, single: true, template: false, char: false, regex: false, cases: false)
        case "ruby": return syntax(slash: false, hash: true, block: false, double: true, single: true, template: false, char: false, regex: false, cases: false)
        default: return nil
        }
    }

    static func syntax(slash: Bool, hash: Bool, block: Bool, double: Bool, single: Bool, template: Bool, char: Bool, regex: Bool, cases: Bool, goRaw: Bool = false, rustRaw: Bool = false, swiftMultiline: Bool = false, nested: Bool = false) -> BraceSyntax {
        BraceSyntax(slashComment: slash, hashComment: hash, blockComment: block, nestedBlock: nested, doubleQuote: double, singleQuote: single, template: template, goRaw: goRaw, rustRaw: rustRaw, swiftMultiline: swiftMultiline, charLiteral: char, regex: regex, caseLabels: cases)
    }

    static func defaultUnit(for language: String) -> String {
        switch language {
        case "go": return "\t"
        case "rust", "swift", "java", "kotlin", "csharp", "c", "cpp", "php", "python": return "    "
        default: return "  "
        }
    }

    static func indentUnit(in text: NSString, language: String) -> String {
        var tabs = 0
        var spaces = 0
        var width = 0
        var seen = 0
        var index = 0
        while index < text.length, seen < 500 {
            let end = lineEnd(text, index)
            if end > index {
                let first = text.character(at: index)
                if first == 9 {
                    tabs += 1
                } else if first == 32 {
                    var count = 0
                    var cursor = index
                    while cursor < end, text.character(at: cursor) == 32 {
                        count += 1
                        cursor += 1
                    }
                    if count > 0 {
                        spaces += 1
                        width = width == 0 ? count : greatestCommonDivisor(width, count)
                    }
                }
            }
            seen += 1
            index = end < text.length ? end + (text.character(at: end) == 13 && end + 1 < text.length && text.character(at: end + 1) == 10 ? 2 : 1) : end
        }
        if tabs > spaces { return "\t" }
        if width == 2 { return "  " }
        if width >= 4, width.isMultiple(of: 4) { return "    " }
        return defaultUnit(for: language)
    }

    static func greatestCommonDivisor(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 {
            let remainder = x % y
            x = y
            y = remainder
        }
        return x
    }

    static func lineSpans(_ text: NSString) -> [LineSpan] {
        var spans: [LineSpan] = []
        var index = 0
        while index < text.length {
            let end = lineEnd(text, index)
            var next = end
            if end < text.length {
                next = text.character(at: end) == 13 && end + 1 < text.length && text.character(at: end + 1) == 10 ? end + 2 : end + 1
            }
            spans.append(LineSpan(bodyStart: index, bodyEnd: end, next: next))
            if next <= index { break }
            index = next
        }
        return spans
    }

    static func lineStart(_ text: NSString, _ index: Int) -> Int {
        var cursor = min(max(0, index), text.length)
        while cursor > 0 {
            let previous = text.character(at: cursor - 1)
            if previous == 10 || previous == 13 { break }
            cursor -= 1
        }
        return cursor
    }

    static func lineEnd(_ text: NSString, _ index: Int) -> Int {
        var cursor = min(max(0, index), text.length)
        while cursor < text.length {
            let character = text.character(at: cursor)
            if character == 10 || character == 13 { break }
            cursor += 1
        }
        return cursor
    }

    static func render(_ source: NSString, spans: [LineSpan], newline: String, caret: Int, body: (NSString, LineSpan) -> String) -> Result {
        let out = NSMutableString()
        var caretOut = caret
        var placed = false
        for (index, span) in spans.enumerated() {
            if index > 0 { out.append(newline) }
            let original = source.substring(with: NSRange(location: span.bodyStart, length: span.bodyEnd - span.bodyStart)) as NSString
            let formatted = body(original, span) as NSString
            let start = out.length
            out.append(formatted as String)
            let onLine = caret >= span.bodyStart && caret <= span.bodyEnd && caret < source.length
            if !placed, onLine {
                caretOut = start + mappedOffset(caret - span.bodyStart, original: original, formatted: formatted)
                placed = true
            }
        }
        if out.length > 0 { out.append(newline) }
        if caret == source.length { caretOut = out.length }
        return Result(text: out as String, caret: min(caretOut, out.length))
    }

    static func mappedOffset(_ relative: Int, original: NSString, formatted: NSString) -> Int {
        if (original as String) == (formatted as String) { return min(max(0, relative), formatted.length) }
        let leading = leadingCount(original)
        let core = trimTrailing(original.substring(from: leading) as String) as NSString
        let indentLength = max(0, formatted.length - core.length)
        if relative < leading { return relative == 0 ? 0 : indentLength }
        if relative >= leading + core.length { return formatted.length }
        return indentLength + relative - leading
    }

    static func renderBraces(_ source: NSString, spans: [LineSpan], syntax: BraceSyntax, unit: String, newline: String, caret: Int) -> Result {
        var lex = Lex.code
        var depth = 0
        var caseExtra = false
        var caseDepth = 0
        return render(source, spans: spans, newline: newline, caret: caret) { original, _ in
            if lex != .code {
                let next = scan(original, syntax: syntax, lex: lex, depth: depth)
                lex = next.lex
                depth = next.depth
                return original as String
            }
            let trimmed = trimTrailing(original as String) as NSString
            let leading = leadingCount(trimmed)
            let core = trimmed.substring(from: leading) as NSString
            if core.length == 0 { return "" }
            let closers = leadingCloserCount(core)
            let after = max(0, depth - closers)
            var lineDepth = after
            if caseExtra, after >= caseDepth { lineDepth += 1 }
            if closers > 0, after < caseDepth { caseExtra = false }
            if syntax.caseLabels, isCaseLabel(core as String) { lineDepth = depth }
            let formatted = String(repeating: unit, count: min(lineDepth, 40)) + (core as String)
            let depthBefore = depth
            let next = scan(core, syntax: syntax, lex: .code, depth: depth)
            lex = next.lex
            depth = next.depth
            if syntax.caseLabels, isCaseLabel(core as String) {
                caseDepth = depthBefore
                caseExtra = next.depth == depthBefore
            }
            return formatted
        }
    }

    static func renderMarkup(_ source: NSString, spans: [LineSpan], html: Bool, unit: String, newline: String, caret: Int) -> Result {
        var depth = 0
        var rawTag: String?
        return render(source, spans: spans, newline: newline, caret: caret) { original, _ in
            if let raw = rawTag {
                let trimmed = trimTrailing(original as String).trimmingCharacters(in: .whitespaces)
                if closingTagName(trimmed) == raw {
                    depth = max(0, depth - 1)
                    rawTag = nil
                    return String(repeating: unit, count: min(depth, 40)) + trimmed
                }
                return original as String
            }
            let trimmedRight = trimTrailing(original as String) as NSString
            let core = trimmedRight.substring(from: leadingCount(trimmedRight))
            if core.isEmpty { return "" }
            let change = markupChange(core, depth: depth, html: html)
            depth = change.nextDepth
            if let entered = change.enteredRaw { rawTag = entered }
            return String(repeating: unit, count: min(change.lineDepth, 40)) + core
        }
    }

    struct MarkupChange {
        var lineDepth: Int
        var nextDepth: Int
        var enteredRaw: String?
    }

    static func markupChange(_ core: String, depth: Int, html: Bool) -> MarkupChange {
        let text = core as NSString
        var next = depth
        var lineDepth = depth
        var sawCode = false
        var entered: String?
        var index = 0
        while index < text.length {
            guard text.character(at: index) == 60 else {
                if text.character(at: index) != 32, text.character(at: index) != 9 { sawCode = true }
                index += 1
                continue
            }
            if index + 3 < text.length, text.character(at: index + 1) == 33, text.character(at: index + 2) == 45, text.character(at: index + 3) == 45 {
                let end = text.range(of: "-->", range: NSRange(location: index + 4, length: text.length - (index + 4)))
                index = end.location == NSNotFound ? text.length : end.location + 3
                continue
            }
            let closing = index + 1 < text.length && text.character(at: index + 1) == 47
            let nameStart = index + (closing ? 2 : 1)
            var nameEnd = nameStart
            while nameEnd < text.length, isName(text.character(at: nameEnd)) { nameEnd += 1 }
            let name = text.substring(with: NSRange(location: nameStart, length: nameEnd - nameStart)).lowercased()
            var cursor = nameEnd
            var quote: UInt16 = 0
            var selfClosing = false
            while cursor < text.length {
                let character = text.character(at: cursor)
                if quote != 0 {
                    if character == quote { quote = 0 }
                    cursor += 1
                    continue
                }
                if character == 34 || character == 39 {
                    quote = character
                    cursor += 1
                    continue
                }
                if character == 47 { selfClosing = true }
                if character == 62 { cursor += 1; break }
                cursor += 1
            }
            if closing, !name.isEmpty {
                next = max(0, next - 1)
                if !sawCode { lineDepth = next }
            } else if !name.isEmpty {
                let void = selfClosing || (html && voidTags.contains(name))
                if !void {
                    next += 1
                    if html, name == "script" || name == "style", entered == nil { entered = name }
                }
            }
            sawCode = true
            index = cursor
        }
        if entered != nil, next <= depth { entered = nil }
        return MarkupChange(lineDepth: lineDepth, nextDepth: next, enteredRaw: entered)
    }

    static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]

    static func isName(_ value: UInt16) -> Bool {
        guard let scalar = UnicodeScalar(value) else { return false }
        return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) || value == 45 || value == 58
    }

    static func closingTagName(_ trimmed: String) -> String? {
        guard trimmed.lowercased().hasPrefix("</") else { return nil }
        let name = trimmed.dropFirst(2).prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" || $0 == ":" })
        return name.isEmpty ? nil : name.lowercased()
    }

    struct BraceScan {
        var lex: Lex
        var depth: Int
    }

    static func scan(_ text: NSString, syntax: BraceSyntax, lex: Lex, depth: Int) -> BraceScan {
        var lex = lex
        var depth = depth
        var index = 0
        var previous: UInt16 = 0
        while index < text.length {
            let character = text.character(at: index)
            switch lex {
            case .block(let level):
                if syntax.nestedBlock, character == 47, index + 1 < text.length, text.character(at: index + 1) == 42 {
                    lex = .block(level + 1)
                    index += 2
                    continue
                }
                if character == 42, index + 1 < text.length, text.character(at: index + 1) == 47 {
                    lex = level <= 1 ? .code : .block(level - 1)
                    index += 2
                    continue
                }
            case .string(let quote):
                if character == 92 { index += 2; continue }
                if character == quote { lex = .code }
            case .template:
                if character == 92 { index += 2; continue }
                if character == 96 { lex = .code }
            case .goRaw:
                if character == 96 { lex = .code }
            case .rustRaw(let hashes):
                if character == 34, hasHashes(text, at: index + 1, count: hashes) {
                    lex = .code
                    index += 1 + hashes
                    continue
                }
            case .swiftMultiline:
                if character == 34, index + 2 < text.length, text.character(at: index + 1) == 34, text.character(at: index + 2) == 34 {
                    lex = .code
                    index += 3
                    continue
                }
            case .code:
                if syntax.slashComment, character == 47, index + 1 < text.length, text.character(at: index + 1) == 47 { return BraceScan(lex: .code, depth: depth) }
                if syntax.hashComment, character == 35 { return BraceScan(lex: .code, depth: depth) }
                if syntax.blockComment, character == 47, index + 1 < text.length, text.character(at: index + 1) == 42 {
                    lex = .block(1)
                    index += 2
                    continue
                }
                if syntax.rustRaw, let raw = rustRaw(text, at: index) {
                    lex = .rustRaw(raw.hashes)
                    index = raw.content
                    continue
                }
                if syntax.swiftMultiline, character == 34, index + 2 < text.length, text.character(at: index + 1) == 34, text.character(at: index + 2) == 34 {
                    lex = .swiftMultiline
                    index += 3
                    continue
                }
                if syntax.template, character == 96 { lex = .template; index += 1; continue }
                if syntax.goRaw, character == 96 { lex = .goRaw; index += 1; continue }
                if syntax.charLiteral, character == 39, let end = charLiteralEnd(text, at: index) { index = end; continue }
                if syntax.regex, character == 47, canStartRegex(previous), let end = regexEnd(text, at: index) { index = end; continue }
                if (syntax.doubleQuote && character == 34) || (syntax.singleQuote && character == 39) {
                    lex = .string(character)
                    index += 1
                    continue
                }
                if character == 123 || character == 91 || character == 40 { depth += 1 }
                if character == 125 || character == 93 || character == 41 { depth = max(0, depth - 1) }
                if character != 32, character != 9 { previous = character }
            }
            index += 1
        }
        return BraceScan(lex: lex, depth: depth)
    }

    static func rustRaw(_ text: NSString, at index: Int) -> (hashes: Int, content: Int)? {
        var cursor = index
        if text.character(at: cursor) == 98 || text.character(at: cursor) == 99 {
            guard cursor + 1 < text.length, text.character(at: cursor + 1) == 114 else { return nil }
            cursor += 1
        }
        guard text.character(at: cursor) == 114 else { return nil }
        cursor += 1
        var hashes = 0
        while cursor < text.length, text.character(at: cursor) == 35 {
            hashes += 1
            cursor += 1
        }
        guard cursor < text.length, text.character(at: cursor) == 34 else { return nil }
        return (hashes, cursor + 1)
    }

    static func hasHashes(_ text: NSString, at index: Int, count: Int) -> Bool {
        guard index + count <= text.length else { return false }
        for offset in 0..<count where text.character(at: index + offset) != 35 { return false }
        return true
    }

    static func charLiteralEnd(_ text: NSString, at index: Int) -> Int? {
        guard index + 2 < text.length else { return nil }
        if text.character(at: index + 1) == 92 {
            guard index + 3 < text.length, text.character(at: index + 3) == 39 else { return nil }
            return index + 4
        }
        guard text.character(at: index + 2) == 39 else { return nil }
        return index + 3
    }

    static func canStartRegex(_ previous: UInt16) -> Bool {
        previous == 0 || "=([{!:;,&|?~+-*%^<>".utf16.contains(previous)
    }

    static func regexEnd(_ text: NSString, at index: Int) -> Int? {
        var cursor = index + 1
        var `class` = false
        while cursor < text.length {
            let character = text.character(at: cursor)
            if character == 10 || character == 13 { return nil }
            if character == 92 { cursor += 2; continue }
            if character == 91 { `class` = true }
            if character == 93 { `class` = false }
            if character == 47, !`class` { return cursor + 1 }
            cursor += 1
        }
        return nil
    }

    static func scanBracePrefix(_ text: NSString, syntax: BraceSyntax, lineStart: Int, caret: Int) -> (inCode: Bool, depthAtLine: Int, depthAtCaret: Int) {
        let prefix = text.substring(with: NSRange(location: 0, length: lineStart)) as NSString
        let atLine = scan(prefix, syntax: syntax, lex: .code, depth: 0)
        let whole = text.substring(with: NSRange(location: 0, length: caret)) as NSString
        let atCaret = scan(whole, syntax: syntax, lex: .code, depth: 0)
        return (atCaret.lex == .code, atLine.depth, atCaret.depth)
    }

    static func codeBeforeCaret(_ text: NSString, lineStart: Int, caret: Int) -> String {
        let line = text.substring(with: NSRange(location: lineStart, length: max(0, caret - lineStart))) as NSString
        return trimTrailing(line.substring(from: leadingCount(line)) as String)
    }

    static func endsWithColon(_ text: NSString, lineStart: Int, caret: Int, language: String) -> Bool {
        guard let syntax = newlineSyntax(for: language) else { return false }
        let prefix = text.substring(to: caret) as NSString
        let scanned = scan(prefix, syntax: syntax, lex: .code, depth: 0)
        guard scanned.lex == .code else { return false }
        return lastNonSpace(text, from: lineStart, to: caret) == 58
    }

    static func isCaseLabel(_ core: String) -> Bool {
        core.hasPrefix("case ") || core.hasPrefix("case\t") || core == "default:" || core.hasPrefix("default:") || core.hasPrefix("default ") || core.hasPrefix("default\t")
    }

    static func leadingCloserCount(_ text: NSString) -> Int {
        var count = 0
        var index = 0
        while index < text.length {
            let character = text.character(at: index)
            if character == 125 || character == 93 || character == 41 {
                count += 1
                index += 1
                continue
            }
            break
        }
        return count
    }

    static func leadingCount(_ text: NSString) -> Int {
        var index = 0
        while index < text.length {
            let character = text.character(at: index)
            if character != 32 && character != 9 { break }
            index += 1
        }
        return index
    }

    static func leadingWhitespace(_ text: String) -> String {
        String(text.prefix(while: { $0 == " " || $0 == "\t" }))
    }

    static func trimTrailing(_ text: String) -> String {
        var value = text
        while value.last == " " || value.last == "\t" { value.removeLast() }
        return value
    }

    static func lastNonSpace(_ text: NSString, from start: Int, to end: Int) -> UInt16? {
        var index = min(end, text.length)
        while index > start {
            index -= 1
            let character = text.character(at: index)
            if character != 32 && character != 9 { return character }
        }
        return nil
    }

    static func firstNonSpace(_ text: NSString, from start: Int, to end: Int) -> UInt16? {
        var index = max(0, start)
        let end = min(end, text.length)
        while index < end {
            let character = text.character(at: index)
            if character != 32 && character != 9 { return character }
            index += 1
        }
        return nil
    }

    static func matches(_ opener: UInt16, _ closer: UInt16) -> Bool {
        (opener == 123 && closer == 125) || (opener == 91 && closer == 93) || (opener == 40 && closer == 41)
    }
}
