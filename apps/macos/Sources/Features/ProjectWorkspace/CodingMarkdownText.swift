import SwiftUI

/// Turns a coding-agent summary into readable text: headings, lists, code, and emphasis.
struct CodingMarkdownText: View {
    var text: String
    var color: Color = Color.white.opacity(0.88)
    var headingColor: Color = Color.white.opacity(0.96)

    var body: some View {
        let groups = CodingMarkdown.groups(in: text)
        if groups.isEmpty {
            bodyText(text)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    groupView(group, isFirst: index == 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func groupView(_ group: CodingMarkdown.Group, isFirst: Bool) -> some View {
        switch group {
        case .block(let block):
            blockView(block, isFirst: isFirst)
        case .list(let items):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    listItem(item)
                }
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: CodingMarkdown.Block, isFirst: Bool) -> some View {
        switch block {
        case .heading(let level, let text):
            CodingMarkdown.renderedText(text, size: headingSize(level), color: headingColor, bold: true)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, isFirst ? 0 : 6)
        case .paragraph(let text):
            bodyText(text)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(StarterTheme.violet.opacity(0.85))
                    .frame(width: 2)
                bodyText(text)
            }
        case .code(let language, let text):
            codeBlock(language: language, text: text)
        case .rule:
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.vertical, 2)
        case .table(let headers, let rows):
            table(headers: headers, rows: rows)
        case .bullet, .number:
            EmptyView()
        }
    }

    @ViewBuilder
    private func listItem(_ block: CodingMarkdown.Block) -> some View {
        switch block {
        case .bullet(let level, let text):
            listRow(marker: "•", level: level, text: text, numbered: false)
        case .number(let level, let index, let text):
            listRow(marker: "\(index).", level: level, text: text, numbered: true)
        default:
            EmptyView()
        }
    }

    private func listRow(marker: String, level: Int, text: String, numbered: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(marker)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(
                    numbered
                        ? Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255)
                        : Color.white.opacity(0.42)
                )
                .frame(minWidth: numbered ? 20 : 14, alignment: numbered ? .trailing : .center)
            bodyText(text)
        }
        .padding(.leading, CGFloat(level) * 16)
    }

    private func bodyText(_ source: String) -> some View {
        CodingMarkdown.renderedText(source, size: 13, color: color)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func codeBlock(language: String?, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let language, !language.isEmpty {
                Text(language)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.4))
            }
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255).opacity(0.9))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        }
    }

    private func table(headers: [String], rows: [[String]]) -> some View {
        let columns = max(headers.count, rows.map(\.count).max() ?? 0)
        return VStack(spacing: 0) {
            if !headers.isEmpty {
                tableRow(headers, columns: columns, isHeader: true)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                tableRow(row, columns: columns, isHeader: false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private func tableRow(_ cells: [String], columns: Int, isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columns, id: \.self) { index in
                CodingMarkdown.renderedText(index < cells.count ? cells[index] : "", size: 12, color: color, bold: isHeader)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
            }
        }
        .background(isHeader ? Color.white.opacity(0.05) : Color.clear)
        .overlay(alignment: .bottom) {
            if isHeader {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: 17
        case 2: 15
        default: 13
        }
    }
}

enum CodingMarkdown {
    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullet(level: Int, text: String)
        case number(level: Int, index: Int, text: String)
        case code(language: String?, text: String)
        case quote(String)
        case rule
        case table(headers: [String], rows: [[String]])
    }

    enum Group: Equatable {
        case block(Block)
        case list([Block])
    }

    struct Piece: Equatable {
        enum Style: Equatable {
            case text(bold: Bool, italic: Bool)
            case code(bold: Bool)
            case link(String)
        }

        var text: String
        var style: Style
    }

    static func groups(in source: String) -> [Group] {
        var groups: [Group] = []
        var list: [Block] = []
        func flushList() {
            if !list.isEmpty {
                groups.append(.list(list))
                list.removeAll()
            }
        }
        for block in blocks(in: source) {
            switch block {
            case .bullet, .number:
                list.append(block)
            default:
                flushList()
                groups.append(.block(block))
            }
        }
        flushList()
        return groups
    }

    static func blocks(in source: String) -> [Block] {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [Block] = []
        var index = 0
        var paragraph: [String] = []

        func flushParagraph() {
            let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraph.removeAll()
            if !text.isEmpty {
                blocks.append(.paragraph(text))
            }
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                let fence = trimmed.hasPrefix("```") ? "```" : "~~~"
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                index += 1
                var code: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence) {
                        index += 1
                        break
                    }
                    code.append(lines[index])
                    index += 1
                }
                blocks.append(.code(language: language.isEmpty ? nil : language, text: code.joined(separator: "\n")))
                continue
            }

            if isRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }

            if let heading = heading(from: trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quote: [String] = []
                while index < lines.count {
                    let current = lines[index].trimmingCharacters(in: .whitespaces)
                    if current.isEmpty || !current.hasPrefix(">") { break }
                    var content = String(current.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quote.append(content)
                    index += 1
                }
                let text = quote.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    blocks.append(.quote(text))
                }
                continue
            }

            if isTableStart(lines, at: index) {
                flushParagraph()
                blocks.append(parseTable(lines, from: &index))
                continue
            }

            if let item = listItem(from: line) {
                flushParagraph()
                blocks.append(item)
                index += 1
                appendContinuations(lines, index: &index, to: &blocks)
                continue
            }

            paragraph.append(trimmed)
            index += 1
        }

        flushParagraph()
        return blocks
    }

    static func pieces(in source: String) -> [Piece] {
        merged(parseInline(source[...], bold: false, italic: false))
    }

    static func renderedText(_ source: String, size: CGFloat, color: Color, bold: Bool = false) -> Text {
        let parts = merged(parseInline(source[...], bold: bold, italic: false))
        guard let first = parts.first else {
            return Text(source).font(.system(size: size)).foregroundColor(color)
        }
        return parts.dropFirst().reduce(render(first, size: size, color: color)) { partial, part in
            partial + render(part, size: size, color: color)
        }
    }

    private static func render(_ piece: Piece, size: CGFloat, color: Color) -> Text {
        switch piece.style {
        case .text(let isBold, let isItalic):
            var font = Font.system(size: size, weight: isBold ? .semibold : .regular)
            if isItalic { font = font.italic() }
            return Text(piece.text).font(font).foregroundColor(color)
        case .code(let isBold):
            return Text(piece.text)
                .font(.system(size: max(12, size - 1), weight: isBold ? .semibold : .medium, design: .monospaced))
                .foregroundColor(Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255))
        case .link(let url):
            var attributed = AttributedString(piece.text)
            attributed.font = .system(size: size, weight: .medium)
            attributed.foregroundColor = StarterTheme.purpleSoft
            attributed.underlineStyle = .single
            if let destination = URL(string: url) {
                attributed.link = destination
            }
            return Text(attributed)
        }
    }

    private static func parseInline(_ source: Substring, bold: Bool, italic: Bool) -> [Piece] {
        var pieces: [Piece] = []
        var rest = source
        var plain = ""

        func flushPlain() {
            if !plain.isEmpty {
                pieces.append(Piece(text: plain, style: .text(bold: bold, italic: italic)))
                plain.removeAll(keepingCapacity: true)
            }
        }

        while let first = rest.first {
            if first == "\\", rest.count > 1 {
                let escaped = rest[rest.index(after: rest.startIndex)]
                if "\\`*_{}[]()#+-.!|>".contains(escaped) {
                    flushPlain()
                    pieces.append(Piece(text: String(escaped), style: .text(bold: bold, italic: italic)))
                    rest = rest.dropFirst(2)
                    continue
                }
            }

            if first == "`" {
                let ticks = rest.prefix { $0 == "`" }.count
                let after = rest.dropFirst(ticks)
                let closer = String(repeating: "`", count: ticks)
                if let range = after.range(of: closer) {
                    flushPlain()
                    var content = String(after[..<range.lowerBound])
                    if content.count >= 2, content.hasPrefix(" "), content.hasSuffix(" ") {
                        content.removeFirst()
                        content.removeLast()
                    }
                    pieces.append(Piece(text: content, style: .code(bold: bold)))
                    rest = after[range.upperBound...]
                    continue
                }
            }

            if rest.hasPrefix("***"), let range = rangeOfClosing(in: rest.dropFirst(3), marker: "***") {
                flushPlain()
                let inner = rest[rest.index(rest.startIndex, offsetBy: 3)..<range.lowerBound]
                pieces.append(contentsOf: parseInline(inner, bold: true, italic: true))
                rest = rest[range.upperBound...]
                continue
            }

            if rest.hasPrefix("**"), let range = rangeOfClosing(in: rest.dropFirst(2), marker: "**") {
                flushPlain()
                let innerStart = rest.index(rest.startIndex, offsetBy: 2)
                let inner = rest[innerStart..<range.lowerBound]
                pieces.append(contentsOf: parseInline(inner, bold: true, italic: italic))
                rest = rest[range.upperBound...]
                continue
            }

            if first == "*", !rest.dropFirst().hasPrefix("*"), let range = rangeOfClosing(in: rest.dropFirst(), marker: "*") {
                flushPlain()
                let inner = rest[rest.index(after: rest.startIndex)..<range.lowerBound]
                pieces.append(contentsOf: parseInline(inner, bold: bold, italic: true))
                rest = rest[range.upperBound...]
                continue
            }

            if first == "!" && rest.dropFirst().hasPrefix("[") {
                if let link = link(in: rest.dropFirst()) {
                    flushPlain()
                    pieces.append(Piece(text: link.label, style: .text(bold: bold, italic: italic)))
                    rest = link.rest
                    continue
                }
            }

            if first == "[", let link = link(in: rest) {
                flushPlain()
                pieces.append(Piece(text: link.label, style: .link(link.url)))
                rest = link.rest
                continue
            }

            plain.append(first)
            rest = rest.dropFirst()
        }

        flushPlain()
        return pieces
    }

    private static func link(in source: Substring) -> (label: String, url: String, rest: Substring)? {
        guard source.first == "[" else { return nil }
        guard let labelEnd = source.range(of: "](") else { return nil }
        let label = source[source.index(after: source.startIndex)..<labelEnd.lowerBound]
        let urlStart = labelEnd.upperBound
        guard let urlEnd = source[urlStart...].firstIndex(of: ")") else { return nil }
        let url = source[urlStart..<urlEnd]
        guard !label.isEmpty, !url.isEmpty, !label.contains("\n") else { return nil }
        return (String(label), String(url), source[source.index(after: urlEnd)...])
    }

    private static func rangeOfClosing(in source: Substring, marker: String) -> Range<Substring.Index>? {
        var index = source.startIndex
        while index < source.endIndex {
            if source[index] == "`" {
                let ticks = source[index...].prefix { $0 == "`" }.count
                let afterTicks = source.index(index, offsetBy: ticks, limitedBy: source.endIndex) ?? source.endIndex
                let closer = String(repeating: "`", count: ticks)
                if let found = source[afterTicks...].range(of: closer) {
                    index = found.upperBound
                    continue
                }
            }
            if source[index...].hasPrefix(marker) {
                let end = source.index(index, offsetBy: marker.count)
                return index..<end
            }
            index = source.index(after: index)
        }
        return nil
    }

    private static func merged(_ parts: [Piece]) -> [Piece] {
        var result: [Piece] = []
        for part in parts where !part.text.isEmpty {
            if let last = result.last, last.style == part.style {
                result[result.count - 1].text += part.text
            } else {
                result.append(part)
            }
        }
        return result
    }

    private static func appendContinuations(_ lines: [String], index: inout Int, to blocks: inout [Block]) {
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || indentWidth(line) == 0 { return }
            if heading(from: trimmed) != nil || isRule(trimmed) || trimmed.hasPrefix(">") { return }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return }
            if listItem(from: line) != nil || isTableStart(lines, at: index) { return }
            guard !blocks.isEmpty else { return }
            let last = blocks.count - 1
            switch blocks[last] {
            case .bullet(let level, let text):
                blocks[last] = .bullet(level: level, text: text + " " + trimmed)
            case .number(let level, let number, let text):
                blocks[last] = .number(level: level, index: number, text: text + " " + trimmed)
            default:
                return
            }
            index += 1
        }
    }

    private static func listItem(from line: String) -> Block? {
        let indent = indentWidth(line)
        let rest = line.drop { $0 == " " || $0 == "\t" }
        let level = listLevel(indent: indent)

        var digits = ""
        var cursor = rest.startIndex
        while cursor < rest.endIndex, rest[cursor].isNumber {
            digits.append(rest[cursor])
            cursor = rest.index(after: cursor)
        }
        if !digits.isEmpty, cursor < rest.endIndex, rest[cursor] == "." || rest[cursor] == ")" {
            let afterMarker = rest.index(after: cursor)
            if afterMarker < rest.endIndex, rest[afterMarker].isWhitespace {
                let text = rest[rest.index(after: afterMarker)...].trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    return .number(level: level, index: Int(digits) ?? 1, text: text)
                }
            }
        }

        if let marker = rest.first, "-*+".contains(marker) {
            let afterMarker = rest.index(after: rest.startIndex)
            if afterMarker < rest.endIndex, rest[afterMarker].isWhitespace {
                let text = rest[rest.index(after: afterMarker)...].trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    return .bullet(level: level, text: text)
                }
            }
        }
        return nil
    }

    private static func heading(from trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        var index = trimmed.startIndex
        while level < 6, index < trimmed.endIndex, trimmed[index] == "#" {
            level += 1
            index = trimmed.index(after: index)
        }
        guard level > 0, index < trimmed.endIndex, trimmed[index].isWhitespace else { return nil }
        var text = trimmed[trimmed.index(after: index)...].trimmingCharacters(in: .whitespaces)
        if let space = text.lastIndex(of: " ") {
            let suffix = text[text.index(after: space)...]
            if !suffix.isEmpty, suffix.allSatisfy({ $0 == "#" }) {
                text = String(text[..<space]).trimmingCharacters(in: .whitespaces)
            }
        }
        guard !text.isEmpty else { return nil }
        return (level, text)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let chars = Set(trimmed)
        return chars == ["-"] || chars == ["*"] || chars == ["_"]
    }

    private static func indentWidth(_ line: String) -> Int {
        var width = 0
        for character in line {
            if character == " " {
                width += 1
            } else if character == "\t" {
                width += 2
            } else {
                break
            }
        }
        return width
    }

    private static func listLevel(indent: Int) -> Int {
        guard indent >= 2 else { return 0 }
        return min(6, 1 + (indent - 2) / 4)
    }

    private static func isTableStart(_ lines: [String], at index: Int) -> Bool {
        guard index + 1 < lines.count, lines[index].contains("|") else { return false }
        return isSeparator(lines[index + 1])
    }

    private static func parseTable(_ lines: [String], from index: inout Int) -> Block {
        let headers = cells(lines[index])
        index += 2
        var rows: [[String]] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || !trimmed.contains("|") { break }
            rows.append(cells(lines[index]))
            index += 1
        }
        return .table(headers: headers, rows: rows)
    }

    private static func isSeparator(_ line: String) -> Bool {
        guard line.contains("|") else { return false }
        let parts = cells(line)
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy(isSeparatorCell)
    }

    private static func isSeparatorCell(_ part: String) -> Bool {
        var value = part
        if value.hasPrefix(":") { value.removeFirst() }
        if value.hasSuffix(":") { value.removeLast() }
        return value.count >= 3 && value.allSatisfy { $0 == "-" }
    }

    private static func cells(_ line: String) -> [String] {
        var parts = line.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if parts.first?.isEmpty == true { parts.removeFirst() }
        if parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }
}
