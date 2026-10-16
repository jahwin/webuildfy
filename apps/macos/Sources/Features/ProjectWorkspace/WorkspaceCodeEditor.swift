import AppKit
import SwiftUI

struct WorkspaceCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var fileName: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, fileName: fileName)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = true
        scroll.backgroundColor = WorkspaceCodeTheme.background
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.contentView.drawsBackground = true
        scroll.contentView.backgroundColor = WorkspaceCodeTheme.background

        let textView = WorkspaceHighlightTextView()
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.enabledTextCheckingTypes = 0
        textView.drawsBackground = true
        textView.backgroundColor = WorkspaceCodeTheme.background
        textView.insertionPointColor = .white
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.typingAttributes = WorkspaceCodeTheme.baseAttributes
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor(calibratedRed: 38 / 255, green: 79 / 255, blue: 120 / 255, alpha: 0.85),
        ]
        textView.linkTextAttributes = WorkspaceCodeTheme.baseAttributes

        scroll.documentView = textView
        scroll.autoresizingMask = [.width, .height]
        context.coordinator.textView = textView
        context.coordinator.replaceText(text, fileName: fileName)
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = context.coordinator.textView else { return }
        if textView.string != text {
            context.coordinator.replaceText(text, fileName: fileName)
        } else if context.coordinator.fileName != fileName {
            context.coordinator.fileName = fileName
            context.coordinator.highlight()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var fileName: String
        fileprivate weak var textView: WorkspaceHighlightTextView?
        private var isHighlighting = false

        init(text: Binding<String>, fileName: String) {
            self.text = text
            self.fileName = fileName
        }

        func replaceText(_ value: String, fileName: String) {
            self.fileName = fileName
            guard let textView else { return }
            isHighlighting = true
            textView.string = value
            highlight()
            isHighlighting = false
        }

        func highlight() {
            guard let textView, let storage = textView.textStorage else { return }
            let selection = textView.selectedRange()
            isHighlighting = true
            storage.beginEditing()
            WorkspaceCodeHighlighter.apply(to: storage, fileName: fileName)
            storage.endEditing()
            textView.typingAttributes = WorkspaceCodeTheme.baseAttributes
            if selection.location <= (textView.string as NSString).length {
                textView.setSelectedRange(selection)
            }
            isHighlighting = false
        }

        func textDidChange(_ notification: Notification) {
            guard !isHighlighting, let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
            highlight()
        }
    }
}

private final class WorkspaceHighlightTextView: NSTextView {
    override func layout() {
        super.layout()
        guard let container = textContainer, let clip = enclosingScrollView?.contentView else { return }
        let width = max(clip.bounds.width - textContainerInset.width * 2, 40)
        if abs(container.containerSize.width - width) > 0.5 {
            container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }
}

private enum WorkspaceCodeTheme {
    static let background = NSColor(srgbRed: 10 / 255, green: 10 / 255, blue: 10 / 255, alpha: 1)
    static let text = NSColor(srgbRed: 212 / 255, green: 212 / 255, blue: 212 / 255, alpha: 1)
    static let keyword = NSColor(srgbRed: 86 / 255, green: 156 / 255, blue: 214 / 255, alpha: 1)
    static let control = NSColor(srgbRed: 197 / 255, green: 134 / 255, blue: 192 / 255, alpha: 1)
    static let string = NSColor(srgbRed: 206 / 255, green: 145 / 255, blue: 120 / 255, alpha: 1)
    static let number = NSColor(srgbRed: 181 / 255, green: 206 / 255, blue: 168 / 255, alpha: 1)
    static let comment = NSColor(srgbRed: 106 / 255, green: 153 / 255, blue: 85 / 255, alpha: 1)
    static let type = NSColor(srgbRed: 78 / 255, green: 201 / 255, blue: 176 / 255, alpha: 1)
    static let attribute = NSColor(srgbRed: 156 / 255, green: 220 / 255, blue: 254 / 255, alpha: 1)
    static let function = NSColor(srgbRed: 220 / 255, green: 220 / 255, blue: 170 / 255, alpha: 1)

    static let font = NSFont(name: "Menlo", size: 13) ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 20
        style.lineSpacing = 2
        style.lineBreakMode = .byWordWrapping
        return style
    }()

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: text,
            .paragraphStyle: paragraph,
        ]
    }
}

private enum WorkspaceCodeHighlighter {
    private static let maxHighlightLength = 400_000

    static func apply(to storage: NSTextStorage, fileName: String) {
        let full = NSRange(location: 0, length: storage.length)
        guard full.length > 0 else { return }
        storage.setAttributes(WorkspaceCodeTheme.baseAttributes, range: full)
        guard full.length <= maxHighlightLength else { return }

        let language = languageID(for: fileName)
        let text = storage.string as NSString
        var index = 0
        while index < text.length {
            index = paintNextToken(in: text, storage: storage, at: index, language: language)
        }
    }

    private static func paintNextToken(in text: NSString, storage: NSTextStorage, at index: Int, language: String) -> Int {
        let character = text.character(at: index)
        if isWhitespace(character) {
            return index + 1
        }

        if let commentEnd = commentEnd(in: text, at: index, language: language) {
            paint(storage, NSRange(location: index, length: commentEnd - index), WorkspaceCodeTheme.comment)
            return commentEnd
        }

        if isStringDelimiter(character, language: language) {
            let end = stringEnd(in: text, at: index, language: language)
            paint(storage, NSRange(location: index, length: end - index), WorkspaceCodeTheme.string)
            return end
        }

        if isNumberStart(text, index) {
            let end = scan(text, from: index + 1) { isNumberPart($0) }
            paint(storage, NSRange(location: index, length: end - index), WorkspaceCodeTheme.number)
            return end
        }

        if isIdentifierStart(character) {
            let end = scan(text, from: index + 1, isIdentifierPart)
            let word = text.substring(with: NSRange(location: index, length: end - index))
            if let color = color(for: word, language: language, followedByParen: isCall(text, end)) {
                paint(storage, NSRange(location: index, length: end - index), color)
            }
            return end
        }

        if character == UInt16(UnicodeScalar("<").value), usesMarkup(language), tagLooksReal(text, index) {
            return paintTag(in: text, storage: storage, at: index, language: language)
        }

        return index + 1
    }

    private static func paintTag(in text: NSString, storage: NSTextStorage, at start: Int, language: String) -> Int {
        var index = start + 1
        if index < text.length, text.character(at: index) == UInt16(UnicodeScalar("/").value) {
            index += 1
        }
        let nameStart = index
        index = scan(text, from: index, isIdentifierPart)
        if index > nameStart {
            paint(storage, NSRange(location: nameStart, length: index - nameStart), WorkspaceCodeTheme.keyword)
        }

        while index < text.length {
            let character = text.character(at: index)
            if character == UInt16(UnicodeScalar(">").value) {
                return index + 1
            }
            if character == UInt16(UnicodeScalar("/").value),
               index + 1 < text.length,
               text.character(at: index + 1) == UInt16(UnicodeScalar(">").value) {
                return index + 2
            }
            if isStringDelimiter(character, language: language) {
                let end = stringEnd(in: text, at: index, language: language)
                paint(storage, NSRange(location: index, length: end - index), WorkspaceCodeTheme.string)
                index = end
                continue
            }
            if isIdentifierStart(character) {
                let end = scan(text, from: index + 1, isIdentifierPart)
                paint(storage, NSRange(location: index, length: end - index), WorkspaceCodeTheme.attribute)
                index = end
                continue
            }
            index += 1
        }
        return index
    }

    private static func commentEnd(in text: NSString, at index: Int, language: String) -> Int? {
        let length = text.length
        guard index < length else { return nil }
        let character = text.character(at: index)
        let slash = UInt16(UnicodeScalar("/").value)
        let star = UInt16(UnicodeScalar("*").value)
        let hash = UInt16(UnicodeScalar("#").value)
        let dash = UInt16(UnicodeScalar("-").value)
        let less = UInt16(UnicodeScalar("<").value)

        if character == slash, index + 1 < length {
            let next = text.character(at: index + 1)
            if next == slash, usesSlashComments(language) {
                return lineEnd(text, index)
            }
            if next == star, usesBlockComments(language) {
                var cursor = index + 2
                while cursor + 1 < length {
                    if text.character(at: cursor) == star, text.character(at: cursor + 1) == slash {
                        return cursor + 2
                    }
                    cursor += 1
                }
                return length
            }
        }

        if character == hash, usesHashComments(language) {
            return lineEnd(text, index)
        }

        if character == less, index + 3 < length,
           text.character(at: index + 1) == UInt16(UnicodeScalar("!").value),
           text.character(at: index + 2) == dash,
           text.character(at: index + 3) == dash,
           language == "html" || language == "xml" || language == "markdown" {
            var cursor = index + 4
            while cursor + 2 < length {
                if text.character(at: cursor) == dash,
                   text.character(at: cursor + 1) == dash,
                   text.character(at: cursor + 2) == UInt16(UnicodeScalar(">").value) {
                    return cursor + 3
                }
                cursor += 1
            }
            return length
        }

        return nil
    }

    private static func stringEnd(in text: NSString, at index: Int, language: String) -> Int {
        let quote = text.character(at: index)
        let length = text.length
        if quote == UInt16(UnicodeScalar("`").value), usesTemplateStrings(language) {
            var cursor = index + 1
            while cursor < length {
                let character = text.character(at: cursor)
                if character == UInt16(UnicodeScalar("\\").value) {
                    cursor += 2
                    continue
                }
                if character == quote { return cursor + 1 }
                cursor += 1
            }
            return length
        }

        if (quote == UInt16(UnicodeScalar("'").value) || quote == UInt16(UnicodeScalar("\"").value)),
           index + 2 < length,
           text.character(at: index + 1) == quote,
           text.character(at: index + 2) == quote,
           language == "python" {
            var cursor = index + 3
            while cursor + 2 < length {
                if text.character(at: cursor) == quote,
                   text.character(at: cursor + 1) == quote,
                   text.character(at: cursor + 2) == quote {
                    return cursor + 3
                }
                cursor += 1
            }
            return length
        }

        var cursor = index + 1
        while cursor < length {
            let character = text.character(at: cursor)
            if character == UInt16(UnicodeScalar("\\").value), language != "json" {
                cursor += 2
                continue
            }
            if character == quote { return cursor + 1 }
            if character == 10 || character == 13, quote != UInt16(UnicodeScalar("`").value), language != "python" {
                return cursor
            }
            cursor += 1
        }
        return length
    }

    private static func color(for word: String, language: String, followedByParen: Bool) -> NSColor? {
        if controlKeywords(language).contains(word) {
            return WorkspaceCodeTheme.control
        }
        if keywords(language).contains(word) {
            return WorkspaceCodeTheme.keyword
        }
        if word.first?.isUppercase == true, usesTypeColor(language) {
            return WorkspaceCodeTheme.type
        }
        if followedByParen, usesFunctionColor(language) {
            return WorkspaceCodeTheme.function
        }
        return nil
    }

    private static func paint(_ storage: NSTextStorage, _ range: NSRange, _ color: NSColor) {
        guard range.length > 0, range.location + range.length <= storage.length else { return }
        var attributes = WorkspaceCodeTheme.baseAttributes
        attributes[.foregroundColor] = color
        storage.setAttributes(attributes, range: range)
    }

    private static func languageID(for fileName: String) -> String {
        let name = fileName.lowercased()
        let byName: [String: String] = [
            "dockerfile": "shell",
            "makefile": "shell",
            ".gitignore": "ini",
            ".env": "ini",
            ".env.local": "ini",
            ".env.example": "ini",
        ]
        if let match = byName[name] { return match }
        let extensionName = fileExtension(name)
        let byExtension: [String: String] = [
            "js": "javascript", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript",
            "ts": "typescript", "tsx": "typescript",
            "json": "json",
            "html": "html", "htm": "html", "vue": "html", "svelte": "html",
            "css": "css", "scss": "css", "sass": "css", "less": "css",
            "md": "markdown", "mdx": "markdown",
            "yaml": "yaml", "yml": "yaml",
            "xml": "xml",
            "sql": "sql", "prisma": "sql",
            "py": "python",
            "rb": "ruby",
            "go": "go",
            "rs": "rust",
            "java": "java",
            "kt": "kotlin",
            "swift": "swift",
            "php": "php",
            "cs": "csharp",
            "cpp": "cpp", "c": "c", "h": "c",
            "sh": "shell", "bash": "shell", "zsh": "shell",
            "graphql": "javascript", "gql": "javascript",
            "toml": "ini", "env": "ini",
        ]
        return byExtension[extensionName] ?? "plaintext"
    }

    private static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else {
            return ""
        }
        return String(name[name.index(after: dot)...])
    }

    private static func keywords(_ language: String) -> Set<String> {
        switch language {
        case "javascript", "typescript":
            return ["const", "let", "var", "function", "class", "extends", "interface", "type", "enum", "public", "private", "protected", "readonly", "static", "async", "new", "this", "super", "typeof", "void", "null", "undefined", "true", "false", "as", "implements", "declare", "namespace", "abstract", "get", "set"]
        case "python":
            return ["def", "class", "lambda", "None", "True", "False", "self", "cls", "and", "or", "not", "is", "in", "global", "nonlocal", "pass", "with", "as", "async"]
        case "go":
            return ["func", "var", "const", "type", "struct", "interface", "package", "map", "chan", "go", "defer", "nil", "true", "false", "range"]
        case "rust":
            return ["fn", "let", "mut", "const", "struct", "enum", "impl", "trait", "type", "pub", "use", "mod", "self", "super", "crate", "where", "async", "await", "dyn", "true", "false", "ref"]
        case "swift":
            return ["let", "var", "func", "class", "struct", "enum", "protocol", "extension", "import", "typealias", "associatedtype", "self", "Self", "nil", "true", "false", "as", "is", "in", "where", "async", "await", "some", "any", "public", "private", "internal", "fileprivate", "open", "static"]
        case "java", "kotlin":
            return ["class", "interface", "enum", "extends", "implements", "public", "private", "protected", "static", "final", "void", "new", "this", "super", "null", "true", "false", "package", "fun", "val", "var", "object", "data", "sealed", "override"]
        case "csharp":
            return ["class", "interface", "enum", "struct", "public", "private", "protected", "static", "void", "new", "this", "null", "true", "false", "var", "namespace", "using", "async", "await"]
        case "c", "cpp":
            return ["int", "char", "void", "bool", "float", "double", "long", "short", "unsigned", "signed", "const", "static", "struct", "enum", "class", "public", "private", "protected", "virtual", "template", "typename", "namespace", "using", "new", "this", "nullptr", "true", "false", "auto"]
        case "php":
            return ["function", "class", "public", "private", "protected", "static", "new", "echo", "null", "true", "false", "namespace", "use"]
        case "ruby":
            return ["def", "class", "module", "end", "nil", "true", "false", "self", "do"]
        case "shell":
            return ["if", "then", "fi", "else", "elif", "for", "in", "do", "done", "case", "esac", "function", "echo", "export", "local", "return"]
        case "sql":
            return ["select", "from", "where", "and", "or", "insert", "into", "values", "update", "set", "delete", "create", "table", "join", "left", "right", "inner", "on", "as", "null", "not", "primary", "key", "int", "text", "true", "false"]
        case "css":
            return ["important"]
        default:
            return []
        }
    }

    private static func controlKeywords(_ language: String) -> Set<String> {
        switch language {
        case "javascript", "typescript", "java", "kotlin", "csharp", "php", "c", "cpp":
            return ["if", "else", "for", "while", "do", "switch", "case", "break", "continue", "return", "try", "catch", "finally", "throw", "import", "export", "from", "await", "yield", "default", "of", "in", "instanceof", "new"]
        case "python":
            return ["if", "elif", "else", "for", "while", "return", "try", "except", "finally", "raise", "import", "from", "yield", "break", "continue", "with"]
        case "go":
            return ["if", "else", "for", "switch", "case", "return", "break", "continue", "select", "import"]
        case "rust":
            return ["if", "else", "for", "while", "loop", "match", "return", "break", "continue", "use"]
        case "swift":
            return ["if", "else", "for", "while", "switch", "case", "return", "break", "continue", "guard", "defer", "throw", "try", "catch", "import"]
        case "ruby":
            return ["if", "elsif", "else", "unless", "while", "until", "for", "return", "yield", "begin", "rescue", "ensure"]
        case "sql":
            return ["select", "from", "where", "insert", "update", "delete", "join"]
        default:
            return []
        }
    }

    private static func usesMarkup(_ language: String) -> Bool {
        language == "javascript" || language == "typescript" || language == "html" || language == "xml" || language == "markdown" || language == "php"
    }

    private static func usesSlashComments(_ language: String) -> Bool {
        ["javascript", "typescript", "java", "kotlin", "swift", "php", "csharp", "cpp", "c", "go", "rust", "css", "json", "sql"].contains(language)
    }

    private static func usesBlockComments(_ language: String) -> Bool {
        usesSlashComments(language) || language == "css" || language == "sql"
    }

    private static func usesHashComments(_ language: String) -> Bool {
        ["python", "ruby", "shell", "yaml", "ini", "toml"].contains(language)
    }

    private static func usesTemplateStrings(_ language: String) -> Bool {
        language == "javascript" || language == "typescript"
    }

    private static func usesTypeColor(_ language: String) -> Bool {
        ["javascript", "typescript", "java", "kotlin", "swift", "csharp", "cpp", "rust", "go"].contains(language)
    }

    private static func usesFunctionColor(_ language: String) -> Bool {
        language != "json" && language != "ini" && language != "yaml" && language != "plaintext"
    }

    private static func isStringDelimiter(_ character: unichar, language: String) -> Bool {
        let quote = UInt16(UnicodeScalar("\"").value)
        let single = UInt16(UnicodeScalar("'").value)
        let tick = UInt16(UnicodeScalar("`").value)
        if character == quote { return true }
        if character == single { return language != "ini" }
        if character == tick { return usesTemplateStrings(language) }
        return false
    }

    private static func tagLooksReal(_ text: NSString, _ index: Int) -> Bool {
        let next = index + 1
        guard next < text.length else { return false }
        let character = text.character(at: next)
        if character == UInt16(UnicodeScalar("/").value) { return true }
        return isIdentifierStart(character)
    }

    private static func isCall(_ text: NSString, _ index: Int) -> Bool {
        var cursor = index
        while cursor < text.length, isWhitespace(text.character(at: cursor)) {
            cursor += 1
        }
        return cursor < text.length && text.character(at: cursor) == UInt16(UnicodeScalar("(").value)
    }

    private static func isNumberStart(_ text: NSString, _ index: Int) -> Bool {
        let character = text.character(at: index)
        if isDigit(character) { return true }
        if character == UInt16(UnicodeScalar(".").value), index + 1 < text.length, isDigit(text.character(at: index + 1)) {
            return true
        }
        return false
    }

    private static func lineEnd(_ text: NSString, _ index: Int) -> Int {
        var cursor = index
        while cursor < text.length {
            let character = text.character(at: cursor)
            if character == 10 || character == 13 { return cursor }
            cursor += 1
        }
        return text.length
    }

    private static func scan(_ text: NSString, from index: Int, _ include: (unichar) -> Bool) -> Int {
        var cursor = index
        while cursor < text.length, include(text.character(at: cursor)) {
            cursor += 1
        }
        return cursor
    }

    private static func isWhitespace(_ character: unichar) -> Bool {
        character == 32 || character == 9 || character == 10 || character == 13
    }

    private static func isDigit(_ character: unichar) -> Bool {
        character >= 48 && character <= 57
    }

    private static func isIdentifierStart(_ character: unichar) -> Bool {
        (character >= 65 && character <= 90) || (character >= 97 && character <= 122) || character == 95 || character == 36
    }

    private static func isIdentifierPart(_ character: unichar) -> Bool {
        isIdentifierStart(character) || isDigit(character)
    }

    private static func isNumberPart(_ character: unichar) -> Bool {
        isDigit(character)
            || character == UInt16(UnicodeScalar(".").value)
            || character == UInt16(UnicodeScalar("x").value)
            || character == UInt16(UnicodeScalar("X").value)
            || character == UInt16(UnicodeScalar("_").value)
            || (character >= 65 && character <= 70)
            || (character >= 97 && character <= 102)
    }
}
