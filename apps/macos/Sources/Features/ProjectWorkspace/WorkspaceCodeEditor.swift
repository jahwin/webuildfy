import AppKit
import SwiftUI

/// Live text view handle. The editor keeps keystrokes here and publishes the string after a short pause.
final class WorkspaceEditorTextSource {
    weak var textView: NSTextView?
    var appliedGeneration = 0
    var editRevision = 0

    func liveText() -> String? { textView?.string }
}

struct WorkspaceCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var fileName: String
    var filePath: String = ""
    var contentGeneration: Int = 0
    var textSource: WorkspaceEditorTextSource? = nil
    var onTyping: (() -> Void)? = nil
    var navigation: WorkspaceEditorNavigation? = nil
    var reveal: WorkspaceEditorReveal? = nil
    var lookup: ((Int, WorkspaceSymbolQuery) async throws -> [WorkspaceSymbolLocation])? = nil
    var onNavigate: ((WorkspaceSymbolLocation) -> Void)? = nil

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
        textView.textContainerInset = NSSize(width: 10, height: 12)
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
        scroll.contentView.postsBoundsChangedNotifications = true
        let ruler = WorkspaceLineNumberRulerView(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = textView
        scroll.hasVerticalRuler = true
        scroll.verticalRulerView = ruler
        scroll.rulersVisible = true
        context.coordinator.textView = textView
        context.coordinator.lineNumberRuler = ruler
        context.coordinator.replaceText(text, fileName: fileName, generation: contentGeneration)
        context.coordinator.configure(self)
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        let pathChanged = context.coordinator.filePath != filePath
        let contentChanged = context.coordinator.appliedGeneration != contentGeneration
        if pathChanged {
            context.coordinator.invalidateLookup()
            context.coordinator.textView?.undoManager?.removeAllActions()
        }
        if pathChanged || contentChanged {
            context.coordinator.replaceText(text, fileName: fileName, generation: contentGeneration)
        } else if context.coordinator.fileName != fileName {
            context.coordinator.fileName = fileName
            context.coordinator.highlightFull()
        }
        context.coordinator.configure(self)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.publishTask?.cancel()
        coordinator.invalidateLookup()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var fileName: String
        fileprivate weak var textView: WorkspaceHighlightTextView?
        private var isHighlighting = false
        var filePath = ""
        private var lookup: ((Int, WorkspaceSymbolQuery) async throws -> [WorkspaceSymbolLocation])?
        private var onNavigate: ((WorkspaceSymbolLocation) -> Void)?
        private var lookupTask: Task<Void, Never>?
        private var lookupID = UUID()
        private var hoverRange: NSRange?
        private var popover: NSPopover?
        private var appliedReveal: UUID?
        private var explicitLookup = false
        private weak var navigation: WorkspaceEditorNavigation?
        fileprivate weak var lineNumberRuler: WorkspaceLineNumberRulerView?
        fileprivate var publishTask: Task<Void, Never>?
        fileprivate var appliedGeneration = 0
        private var textSource: WorkspaceEditorTextSource?
        private var onTyping: (() -> Void)?
        private var pendingEdit: WorkspacePendingEdit?
        private var highlightSession = WorkspaceHighlightSession()
        private var lineCount = 1
        private var knownLine = 0
        private var knownLineStart = 0

        func configure(_ editor: WorkspaceCodeEditor) {
            filePath = editor.filePath
            navigation = editor.navigation
            lookup = editor.lookup
            onNavigate = editor.onNavigate
            onTyping = editor.onTyping
            textSource = editor.textSource
            textSource?.textView = textView
            textView?.formatFileName = editor.fileName
            editor.navigation?.capturePath = filePath
            editor.navigation?.captureSelections = { [weak self] in
                self?.textView?.selectedRanges.map(\.rangeValue) ?? []
            }
            editor.navigation?.capture = { [weak self] in
                guard let view = self?.textView else { return .init() }
                return WorkspaceEditorPosition(selection: view.selectedRange(), scrollOrigin: view.enclosingScrollView?.contentView.bounds.origin ?? .zero)
            }
            guard editor.lookup != nil else { return }
            textView?.onSymbolHover = { [weak self] offset in self?.hover(at: offset) }
            textView?.onSymbolAction = { [weak self] offset, query in self?.resolve(at: offset, query: query, automatic: false) }
            if let reveal = editor.reveal, reveal.path == filePath, reveal.id != appliedReveal {
                invalidateLookup()
                editor.navigation?.capturePath = nil
                appliedReveal = reveal.id
                // SwiftUI has to finish sizing the text view before restoring the viewport.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.appliedReveal == reveal.id, self.filePath == reveal.path, let view = self.textView else { return }
                    view.layoutSubtreeIfNeeded()
                    let length = (view.string as NSString).length
                    let start = min(reveal.position.selection.location, length)
                    view.setSelectedRange(NSRange(location: start, length: min(reveal.position.selection.length, length - start)))
                    if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
                    if reveal.restoreScroll, let scroll = view.enclosingScrollView {
                        scroll.contentView.scroll(to: reveal.position.scrollOrigin)
                        scroll.reflectScrolledClipView(scroll.contentView)
                    } else { view.scrollRangeToVisible(view.selectedRange()) }
                    view.window?.makeFirstResponder(view)
                    self.navigation?.capturePath = reveal.path
                }
            }
        }

        func invalidateLookup() {
            lookupID = UUID()
            lookupTask?.cancel()
            lookupTask = nil
            explicitLookup = false
            hoverRange = nil
            popover?.close()
            popover = nil
        }

        private func hover(at offset: Int?) {
            guard !explicitLookup else { return }
            guard let offset, let view = textView, let range = view.symbolRange(at: offset) else {
                // Keep an already displayed popover reachable as the pointer moves into it.
                lookupID = UUID()
                lookupTask?.cancel()
                hoverRange = nil
                return
            }
            guard hoverRange != range else { return }
            invalidateLookup()
            hoverRange = range
            resolve(at: offset, query: .definition, automatic: true)
        }

        private func resolve(at offset: Int, query: WorkspaceSymbolQuery, automatic: Bool) {
            guard let lookup, let view = textView, let range = view.symbolRange(at: offset) else { return }
            lookupTask?.cancel()
            let id = UUID()
            lookupID = id
            explicitLookup = !automatic
            let path = filePath, source = view.string
            let symbol = (source as NSString).substring(with: range)
            if !automatic {
                show(symbol: symbol, locations: [], message: query == .definition ? "Finding definition…" : "Finding references…", range: range, query: query, offset: offset)
            }
            lookupTask = Task { [weak self] in
                defer { if self?.lookupID == id { self?.explicitLookup = false } }
                do {
                    if automatic { try await Task.sleep(for: .milliseconds(450)) }
                    let locations = try await lookup(offset, query)
                    try Task.checkCancellation()
                    guard let self, self.lookupID == id, self.filePath == path, self.textView?.string == source else { return }
                    if !automatic, query == .definition, locations.count == 1 {
                        self.invalidateLookup()
                        self.onNavigate?(locations[0])
                    } else if !automatic || !locations.isEmpty {
                        self.show(symbol: symbol, locations: locations, message: locations.isEmpty ? "No locations found." : nil, range: range, query: query, offset: offset)
                    }
                } catch is CancellationError {
                } catch {
                    guard let self, !Task.isCancelled, self.lookupID == id, self.filePath == path, self.textView?.string == source else { return }
                    self.show(symbol: symbol, locations: [], message: error.localizedDescription, range: range, query: query, offset: offset)
                }
            }
        }

        private func show(symbol: String, locations: [WorkspaceSymbolLocation], message: String?, range: NSRange, query: WorkspaceSymbolQuery, offset: Int) {
            guard let view = textView, let layout = view.layoutManager, let container = view.textContainer else { return }
            popover?.close()
            let panel = NSPopover()
            panel.behavior = .transient
            panel.contentViewController = NSHostingController(rootView: WorkspaceSymbolPopover(
                symbol: symbol, locations: locations, message: message, query: query,
                navigate: { [weak self] location in self?.invalidateLookup(); self?.onNavigate?(location) },
                references: { [weak self] in self?.resolve(at: offset, query: .references, automatic: false) }
            ))
            var rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
            rect.origin.x += view.textContainerOrigin.x
            rect.origin.y += view.textContainerOrigin.y
            popover = panel
            panel.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        }

        init(text: Binding<String>, fileName: String) {
            self.text = text
            self.fileName = fileName
        }

        func replaceText(_ value: String, fileName: String, generation: Int) {
            self.fileName = fileName
            guard let textView else { return }
            publishTask?.cancel()
            pendingEdit = nil
            isHighlighting = true
            textView.undoManager?.removeAllActions()
            textView.string = value
            let undo = textView.undoManager
            undo?.disableUndoRegistration()
            highlightFull()
            undo?.enableUndoRegistration()
            isHighlighting = false
            appliedGeneration = generation
            textView.formatFileName = fileName
            textSource?.textView = textView
            textSource?.appliedGeneration = generation
            textSource?.editRevision = 0
            knownLine = 0
            knownLineStart = 0
            lineNumberRuler?.resetLineCache()
            lineNumberRuler?.setLineCount(lineCount)
        }

        func highlightFull() {
            guard let textView, let storage = textView.textStorage else { return }
            storage.beginEditing()
            lineCount = WorkspaceCodeHighlighter.apply(to: storage, fileName: fileName, session: &highlightSession)
            storage.endEditing()
            textView.typingAttributes = WorkspaceCodeTheme.baseAttributes
            lineNumberRuler?.setLineCount(lineCount)
            lineNumberRuler?.needsDisplay = true
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !isHighlighting else { return true }
            let existing = textView.string as NSString
            let replacement = (replacementString ?? "") as NSString
            let oldNewlines = WorkspaceEditorTextMetrics.newlineCount(in: existing, range: affectedCharRange)
            let newNewlines = WorkspaceEditorTextMetrics.newlineCount(in: replacement, range: NSRange(location: 0, length: replacement.length))
            pendingEdit = WorkspacePendingEdit(
                location: affectedCharRange.location,
                replacedLength: affectedCharRange.length,
                insertedLength: replacement.length,
                newlineDelta: newNewlines - oldNewlines
            )
            return true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            lineNumberRuler?.needsDisplay = true
            updateSelectionStatus()
        }

        private func updateSelectionStatus() {
            guard !isHighlighting, let view = textView, let navigation else { return }
            let position = caretPosition(offset: view.selectedRange().location, in: view.string as NSString)
            let count = view.selectedRanges.reduce(0) { $0 + $1.rangeValue.length }
            let status = "Ln \(position.line + 1), Col \(position.column + 1)" + (count > 0 ? " · \(count) selected" : "")
            let path = filePath
            DispatchQueue.main.async { [weak self, weak navigation] in
                guard self?.filePath == path, navigation?.selectionStatus != status else { return }
                navigation?.selectionStatus = status
            }
        }

        /// Line and column for the caret without copying the whole file.
        private func caretPosition(offset: Int, in text: NSString) -> (line: Int, column: Int) {
            let offset = min(max(0, offset), text.length)
            if offset < knownLineStart {
                knownLine = 0
                knownLineStart = 0
            }
            var line = knownLine
            var start = knownLineStart
            var range = NSRange(location: start, length: offset - start)
            while range.length > 0 {
                let found = text.rangeOfCharacter(from: .newlines, options: [], range: range)
                guard found.location != NSNotFound, found.location < offset else { break }
                var next = found.location + 1
                if text.character(at: found.location) == 13, next < text.length, text.character(at: next) == 10 { next += 1 }
                line += 1
                start = next
                if start >= offset { break }
                range = NSRange(location: start, length: offset - start)
            }
            knownLine = line
            knownLineStart = start
            return (line, offset - start)
        }

        func textDidChange(_ notification: Notification) {
            guard !isHighlighting, let textView = notification.object as? NSTextView else { return }
            invalidateLookup()
            onTyping?()
            textSource?.editRevision += 1
            let edit = pendingEdit
            pendingEdit = nil
            if let edit {
                lineCount = max(1, lineCount + edit.newlineDelta)
                lineNumberRuler?.noteEdit(location: edit.location, replacedLength: edit.replacedLength, insertedLength: edit.insertedLength, newlineDelta: edit.newlineDelta)
                if edit.location < knownLineStart {
                    knownLine = 0
                    knownLineStart = 0
                }
            }
            schedulePublish()
            guard let storage = textView.textStorage else { return }
            let undo = textView.undoManager
            undo?.disableUndoRegistration()
            isHighlighting = true
            storage.beginEditing()
            if let edit, WorkspaceCodeHighlighter.applyIncremental(to: storage, fileName: fileName, session: &highlightSession, edit: edit) {
                lineCount = max(lineCount, highlightSession.lineStates.count)
            } else {
                lineCount = WorkspaceCodeHighlighter.apply(to: storage, fileName: fileName, session: &highlightSession)
            }
            storage.endEditing()
            textView.typingAttributes = WorkspaceCodeTheme.baseAttributes
            isHighlighting = false
            undo?.enableUndoRegistration()
            lineNumberRuler?.setLineCount(lineCount)
        }

        private func schedulePublish() {
            publishTask?.cancel()
            let generation = textSource?.appliedGeneration ?? appliedGeneration
            publishTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard (self.textSource?.appliedGeneration ?? self.appliedGeneration) == generation else { return }
                guard let value = self.textView?.string else { return }
                self.text.wrappedValue = value
            }
        }
    }
}

private struct WorkspaceSymbolPopover: View {
    var symbol: String
    var locations: [WorkspaceSymbolLocation]
    var message: String?
    var query: WorkspaceSymbolQuery
    var navigate: (WorkspaceSymbolLocation) -> Void
    var references: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(query == .definition ? "Definition" : "References") · \(symbol)")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(2)
            if let message { Text(message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if !locations.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(locations.enumerated()), id: \.offset) { _, location in
                            Button { navigate(location) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(location.label, systemImage: "arrow.turn.down.right")
                                        .font(.system(size: 12, design: .monospaced))
                                    Text(location.path).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(location.path)
                        }
                    }
                }
                .frame(height: min(CGFloat(locations.count) * 48, 240))
            }
            if query == .definition { Button("Find References", action: references).font(.system(size: 12)) }
        }
        .padding(12)
        .frame(width: 380, alignment: .leading)
    }
}

private final class WorkspaceHighlightTextView: NSTextView {
    var formatFileName = ""
    var onSymbolHover: ((Int?) -> Void)?
    var onSymbolAction: ((Int, WorkspaceSymbolQuery) -> Void)?
    private var symbolTrackingArea: NSTrackingArea?
    private var menuOffset: Int?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let symbolTrackingArea { removeTrackingArea(symbolTrackingArea) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        symbolTrackingArea = tracking
    }

    func symbolRange(at offset: Int) -> NSRange? {
        let value = string as NSString
        guard offset >= 0, offset < value.length else { return nil }
        func isIdentifier(_ index: Int) -> Bool {
            let unit = value.character(at: index)
            return unit == 95 || unit == 36 || CharacterSet.alphanumerics.contains(UnicodeScalar(unit) ?? " ")
        }
        guard isIdentifier(offset) else { return nil }
        var start = offset, end = offset + 1
        while start > 0, isIdentifier(start - 1) { start -= 1 }
        while end < value.length, isIdentifier(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    private func symbolOffset(for event: NSEvent) -> Int? {
        guard let layout = layoutManager, let container = textContainer, !string.isEmpty else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: local, in: container)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local) else { return nil }
        let offset = layout.characterIndexForGlyph(at: glyph)
        return symbolRange(at: offset) == nil ? nil : offset
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onSymbolHover?(symbolOffset(for: event))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onSymbolHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        if onSymbolAction != nil, event.modifierFlags.contains(.command), let offset = symbolOffset(for: event) {
            setSelectedRange(NSRange(location: offset, length: 0))
            onSymbolAction?(offset, .definition)
        } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isEditable, flags.isEmpty, isReturn {
            insertSmartNewline()
            return
        }
        if onSymbolAction != nil, event.keyCode == 111 {
            onSymbolAction?(selectedRange().location, event.modifierFlags.contains(.shift) ? .references : .definition)
        } else { super.keyDown(with: event) }
    }

    /// Return keeps the previous indent and steps in after an opening brace.
    private func insertSmartNewline() {
        let selection = selectedRange()
        let insertion = WorkspaceCodeFormatter.newlineInsertion(in: string as NSString, selection: selection, fileName: formatFileName)
        insertText(insertion.text, replacementRange: selection)
        let inserted = (insertion.text as NSString).length
        if insertion.caret < inserted {
            setSelectedRange(NSRange(location: selection.location + insertion.caret, length: 0))
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        menuOffset = symbolOffset(for: event)
        guard onSymbolAction != nil, menuOffset != nil else { return menu }
        let definition = NSMenuItem(title: "Go to Definition", action: #selector(goToDefinition), keyEquivalent: "")
        definition.target = self
        let references = NSMenuItem(title: "Find References", action: #selector(findReferences), keyEquivalent: "")
        references.target = self
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(references, at: 0)
        menu.insertItem(definition, at: 0)
        return menu
    }

    @objc private func goToDefinition() { onSymbolAction?(menuOffset ?? selectedRange().location, .definition) }
    @objc private func findReferences() { onSymbolAction?(menuOffset ?? selectedRange().location, .references) }

    override func layout() {
        super.layout()
        guard let container = textContainer, let clip = enclosingScrollView?.contentView else { return }
        let width = max(clip.bounds.width - textContainerInset.width * 2, 40)
        if abs(container.containerSize.width - width) > 0.5 {
            container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }
}

private final class WorkspaceLineNumberRulerView: NSRulerView {
    private var lineCount = 1
    private var anchorOffset = 0
    private var anchorLine = 1
    private var cachedLength = 0
    private let numberFont = NSFont(name: "Menlo", size: 11) ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private let currentFont = NSFont(name: "Menlo-Bold", size: 11) ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)

    override init(scrollView: NSScrollView?, orientation: NSRulerView.Orientation) {
        super.init(scrollView: scrollView, orientation: orientation)
        ruleThickness = 46
    }

    required init(coder: NSCoder) { super.init(coder: coder) }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let clip = scrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
    }

    func resetLineCache() {
        anchorOffset = 0
        anchorLine = 1
        cachedLength = 0
        needsDisplay = true
    }

    func setLineCount(_ count: Int) {
        lineCount = max(count, 1)
        let digits = max(2, String(lineCount).count)
        let sample = String(repeating: "8", count: digits) as NSString
        let width = sample.size(withAttributes: [.font: numberFont]).width + 22
        let next = max(46, width)
        if abs(ruleThickness - next) > 0.5 { ruleThickness = next }
        needsDisplay = true
    }

    /// Keeps the cached line index pointed at the same character after an edit.
    func noteEdit(location: Int, replacedLength: Int, insertedLength: Int, newlineDelta: Int) {
        let delta = insertedLength - replacedLength
        if anchorOffset >= location && anchorOffset < location + replacedLength {
            anchorOffset = 0
            anchorLine = 1
            return
        }
        if location < anchorOffset {
            anchorOffset = max(0, anchorOffset + delta)
            anchorLine = max(1, anchorLine + newlineDelta)
        }
    }

    @objc private func clipBoundsChanged() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        WorkspaceCodeTheme.background.setFill()
        bounds.fill()
        guard let textView = clientView as? NSTextView else { return }
        let gutter = NSColor.white.withAlphaComponent(0.08)
        gutter.setStroke()
        let border = NSBezierPath()
        border.move(to: NSPoint(x: bounds.maxX - 0.5, y: rect.minY))
        border.line(to: NSPoint(x: bounds.maxX - 0.5, y: rect.maxY))
        border.lineWidth = 1
        border.stroke()

        let text = textView.string as NSString
        guard text.length > 0, let layout = textView.layoutManager, let container = textView.textContainer else {
            drawNumber(1, lineY: textView.textContainerOrigin.y, height: 20, current: true)
            return
        }
        let visible = scrollView?.contentView.bounds ?? .zero
        let glyphRange = layout.glyphRange(forBoundingRect: visible, in: container)
        guard glyphRange.length > 0 else {
            drawNumber(1, lineY: textView.textContainerOrigin.y - visible.minY, height: 20, current: true)
            return
        }

        let firstChar = layout.characterIndexForGlyph(at: glyphRange.location)
        var lineNumber = self.lineNumber(at: firstChar, in: text)
        let current = self.lineNumber(at: textView.selectedRange().location, in: text)
        var glyphIndex = glyphRange.location
        var lastLineStart = -1
        while glyphIndex < NSMaxRange(glyphRange) {
            var fragment = NSRange()
            let lineRect = layout.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &fragment, withoutAdditionalLayout: false)
            if fragment.length == 0 { break }
            let charIndex = layout.characterIndexForGlyph(at: glyphIndex)
            let lineRange = text.lineRange(for: NSRange(location: min(charIndex, max(text.length - 1, 0)), length: 0))
            if lineRange.location != lastLineStart {
                if charIndex == lineRange.location {
                    let y = lineRect.minY + textView.textContainerOrigin.y - visible.minY
                    drawNumber(lineNumber, lineY: y, height: lineRect.height, current: lineNumber == current)
                }
                lineNumber += 1
                lastLineStart = lineRange.location
            }
            glyphIndex = NSMaxRange(fragment)
        }
    }

    private func drawNumber(_ line: Int, lineY: CGFloat, height: CGFloat, current: Bool) {
        if current {
            NSColor.white.withAlphaComponent(0.07).setFill()
            NSRect(x: 0, y: lineY, width: max(0, bounds.width - 1), height: height).fill()
        }
        let font = current ? currentFont : numberFont
        let color = current ? NSColor.white.withAlphaComponent(0.82) : NSColor.white.withAlphaComponent(0.34)
        let label = "\(line)" as NSString
        let size = label.size(withAttributes: [.font: font])
        let rect = NSRect(x: bounds.width - size.width - 12, y: lineY + (height - size.height) / 2, width: size.width, height: size.height)
        label.draw(in: rect, withAttributes: [.font: font, .foregroundColor: color])
    }

    private func lineNumber(at offset: Int, in text: NSString) -> Int {
        let offset = min(max(0, offset), text.length)
        if text.length != cachedLength && anchorOffset > text.length {
            anchorOffset = 0
            anchorLine = 1
        }
        cachedLength = text.length
        if offset >= anchorOffset {
            anchorLine += WorkspaceEditorTextMetrics.newlineCount(in: text, range: NSRange(location: anchorOffset, length: offset - anchorOffset))
        } else {
            anchorLine -= WorkspaceEditorTextMetrics.newlineCount(in: text, range: NSRange(location: offset, length: anchorOffset - offset))
            anchorLine = max(1, anchorLine)
        }
        anchorOffset = offset
        return max(1, anchorLine)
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

private struct WorkspacePendingEdit {
    var location: Int
    var replacedLength: Int
    var insertedLength: Int
    var newlineDelta: Int
}

private struct WorkspaceHighlightSession {
    var fileName = ""
    /// Lexer state at the first character of each line. Empty until the file has been colored.
    var lineStates: [UInt8] = []
}

private enum WorkspaceLexState: UInt8 {
    case normal = 0
    case blockComment = 1
    case htmlComment = 2
    case template = 3
    case tripleDouble = 4
    case tripleSingle = 5
    case pyDouble = 6
    case pySingle = 7
}

private enum WorkspaceEditorTextMetrics {
    static func newlineCount(in text: NSString, range: NSRange) -> Int {
        guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= text.length else { return 0 }
        var count = 0
        var index = range.location
        let end = NSMaxRange(range)
        while index < end {
            let character = text.character(at: index)
            if character == 13 {
                count += 1
                index += 1
                if index < end, text.character(at: index) == 10 { index += 1 }
            } else if character == 10 {
                count += 1
                index += 1
            } else {
                index += 1
            }
        }
        return count
    }
}

private enum WorkspaceCodeHighlighter {
    private static let maxHighlightLength = 400_000
    private static var keywordCache: [String: Set<String>] = [:]
    private static var controlCache: [String: Set<String>] = [:]
    private static var paintsTokens = true

    /// Colors the whole buffer and rebuilds per-line lexer state. Returns the line count.
    @discardableResult
    static func apply(to storage: NSTextStorage, fileName: String, session: inout WorkspaceHighlightSession) -> Int {
        session.fileName = fileName
        session.lineStates = [WorkspaceLexState.normal.rawValue]
        let length = storage.length
        guard length > 0 else { return 1 }
        let text = storage.string as NSString
        guard length <= maxHighlightLength else {
            session.lineStates = []
            return WorkspaceEditorTextMetrics.newlineCount(in: text, range: NSRange(location: 0, length: length)) + 1
        }
        storage.addAttribute(.foregroundColor, value: WorkspaceCodeTheme.text, range: NSRange(location: 0, length: length))
        let language = languageID(for: fileName)
        var index = 0
        while index < length {
            index = consume(text, storage: storage, at: index, language: language, states: &session.lineStates)
        }
        return max(1, session.lineStates.count)
    }

    /// Recolors only the lines touched by an edit, then stops once later lines are unchanged.
    static func applyIncremental(to storage: NSTextStorage, fileName: String, session: inout WorkspaceHighlightSession, edit: WorkspacePendingEdit) -> Bool {
        guard storage.length <= maxHighlightLength else { return true }
        guard session.fileName == fileName, !session.lineStates.isEmpty else { return false }
        let text = storage.string as NSString
        let location = min(max(0, edit.location), text.length)
        let line = lineIndex(in: text, at: location)
        let startLine = line.index > 0 ? line.index - 1 : 0
        guard startLine < session.lineStates.count else { return false }
        let startOffset = startLine == line.index ? line.start : previousLineStart(in: text, before: line.start)
        var dirtyEnd = min(text.length, edit.location + max(0, edit.insertedLength))
        if text.length > 0, dirtyEnd > 0 {
            dirtyEnd = lineEnd(text, min(dirtyEnd, text.length) - 1)
            // A newline insert splits a line. Recolor the piece that moved onto the next line too.
            if dirtyEnd < text.length {
                var after = dirtyEnd + 1
                if text.character(at: dirtyEnd) == 13, after < text.length, text.character(at: after) == 10 { after += 1 }
                if after < text.length { dirtyEnd = lineEnd(text, after) }
            }
        }
        if dirtyEnd < startOffset { dirtyEnd = startOffset }

        paintsTokens = false
        var states = Array(session.lineStates.prefix(startLine))
        let startState = session.lineStates[startLine]
        states.append(startState)
        var index = startOffset
        let language = languageID(for: fileName)
        if startState != WorkspaceLexState.normal.rawValue {
            index = closeOpenState(startState, in: text, storage: storage, from: index, language: language, states: &states)
        }
        var rejoined = false
        while index < text.length {
            let before = states.count
            index = consume(text, storage: storage, at: index, language: language, states: &states)
            if index >= dirtyEnd, states.count > before {
                let enteredLine = states.count - 1
                let oldLine = enteredLine - edit.newlineDelta
                if oldLine >= 0, oldLine < session.lineStates.count, session.lineStates[oldLine] == states[enteredLine] {
                    states.removeLast()
                    states.append(contentsOf: session.lineStates[oldLine...])
                    rejoined = true
                    break
                }
            }
            if states.count > session.lineStates.count + abs(edit.newlineDelta) + 8000 {
                paintsTokens = true
                return false
            }
        }
        paintsTokens = true
        let expectedLines = session.lineStates.count + edit.newlineDelta
        guard states.count == expectedLines else { return false }
        let repaintEnd = min(index, text.length)
        if repaintEnd > startOffset {
            storage.addAttribute(.foregroundColor, value: WorkspaceCodeTheme.text, range: NSRange(location: startOffset, length: repaintEnd - startOffset))
            var paintIndex = startOffset
            var ignored: [UInt8] = []
            if startState != WorkspaceLexState.normal.rawValue {
                paintIndex = closeOpenState(startState, in: text, storage: storage, from: paintIndex, language: language, states: &ignored)
            }
            while paintIndex < repaintEnd {
                paintIndex = consume(text, storage: storage, at: paintIndex, language: language, states: &ignored)
            }
        }
        session.lineStates = states
        return rejoined || index >= text.length
    }

    private static func consume(_ text: NSString, storage: NSTextStorage, at index: Int, language: String, states: inout [UInt8]) -> Int {
        guard index < text.length else { return index }
        let character = text.character(at: index)
        if character == 13 || character == 10 {
            var next = index + 1
            if character == 13, next < text.length, text.character(at: next) == 10 { next += 1 }
            states.append(WorkspaceLexState.normal.rawValue)
            return next
        }
        let start = index
        let next = paintNextToken(in: text, storage: storage, at: index, language: language)
        if let carried = carriedState(in: text, at: start, language: language), next > start {
            appendCrossedLines(in: text, from: start, to: next, state: carried, states: &states)
        }
        return next == index ? index + 1 : next
    }

    private static func closeOpenState(_ state: UInt8, in text: NSString, storage: NSTextStorage, from index: Int, language: String, states: inout [UInt8]) -> Int {
        let end = endOfOpenState(state, in: text, from: index, language: language)
        let color: NSColor
        switch WorkspaceLexState(rawValue: state) {
        case .template, .tripleDouble, .tripleSingle, .pyDouble, .pySingle:
            color = WorkspaceCodeTheme.string
        default:
            color = WorkspaceCodeTheme.comment
        }
        paint(storage, NSRange(location: index, length: max(0, end - index)), color)
        appendCrossedLines(in: text, from: index, to: end, state: state, states: &states)
        return end
    }

    private static func endOfOpenState(_ state: UInt8, in text: NSString, from index: Int, language: String) -> Int {
        let length = text.length
        switch WorkspaceLexState(rawValue: state) {
        case .blockComment:
            return markerEnd(text, from: index, marker: "*/")
        case .htmlComment:
            return markerEnd(text, from: index, marker: "-->")
        case .template:
            return quotedEnd(text, from: index, quote: UInt16(UnicodeScalar("`").value), language: language, allowLineBreak: true)
        case .tripleDouble:
            return tripleEnd(text, from: index, quote: UInt16(UnicodeScalar("\"").value))
        case .tripleSingle:
            return tripleEnd(text, from: index, quote: UInt16(UnicodeScalar("'").value))
        case .pyDouble:
            return quotedEnd(text, from: index, quote: UInt16(UnicodeScalar("\"").value), language: "python", allowLineBreak: true)
        case .pySingle:
            return quotedEnd(text, from: index, quote: UInt16(UnicodeScalar("'").value), language: "python", allowLineBreak: true)
        default:
            return min(index, length)
        }
    }

    private static func markerEnd(_ text: NSString, from index: Int, marker: String) -> Int {
        let found = text.range(of: marker, options: [], range: NSRange(location: index, length: text.length - index))
        return found.location == NSNotFound ? text.length : found.location + marker.utf16.count
    }

    private static func tripleEnd(_ text: NSString, from index: Int, quote: unichar) -> Int {
        var cursor = index
        while cursor + 2 < text.length {
            if text.character(at: cursor) == quote, text.character(at: cursor + 1) == quote, text.character(at: cursor + 2) == quote {
                return cursor + 3
            }
            cursor += 1
        }
        return text.length
    }

    private static func quotedEnd(_ text: NSString, from index: Int, quote: unichar, language: String, allowLineBreak: Bool) -> Int {
        var cursor = index
        while cursor < text.length {
            let character = text.character(at: cursor)
            if character == UInt16(UnicodeScalar("\\").value), language != "json" {
                cursor += 2
                continue
            }
            if character == quote { return cursor + 1 }
            if !allowLineBreak, character == 10 || character == 13 { return cursor }
            cursor += 1
        }
        return text.length
    }

    private static func carriedState(in text: NSString, at index: Int, language: String) -> UInt8? {
        guard index < text.length else { return nil }
        let slash = UInt16(UnicodeScalar("/").value)
        let star = UInt16(UnicodeScalar("*").value)
        let less = UInt16(UnicodeScalar("<").value)
        let dash = UInt16(UnicodeScalar("-").value)
        let bang = UInt16(UnicodeScalar("!").value)
        let tick = UInt16(UnicodeScalar("`").value)
        let quote = UInt16(UnicodeScalar("\"").value)
        let single = UInt16(UnicodeScalar("'").value)
        let character = text.character(at: index)
        if character == slash, index + 1 < text.length, text.character(at: index + 1) == star, usesBlockComments(language) {
            return WorkspaceLexState.blockComment.rawValue
        }
        if character == less, index + 3 < text.length,
           text.character(at: index + 1) == bang, text.character(at: index + 2) == dash, text.character(at: index + 3) == dash,
           language == "html" || language == "xml" || language == "markdown" {
            return WorkspaceLexState.htmlComment.rawValue
        }
        if character == tick, usesTemplateStrings(language) { return WorkspaceLexState.template.rawValue }
        if language == "python", character == quote || character == single {
            if index + 2 < text.length, text.character(at: index + 1) == character, text.character(at: index + 2) == character {
                return character == quote ? WorkspaceLexState.tripleDouble.rawValue : WorkspaceLexState.tripleSingle.rawValue
            }
            return character == quote ? WorkspaceLexState.pyDouble.rawValue : WorkspaceLexState.pySingle.rawValue
        }
        return nil
    }

    private static func appendCrossedLines(in text: NSString, from start: Int, to end: Int, state: UInt8, states: inout [UInt8]) {
        var index = start
        while index < end {
            let character = text.character(at: index)
            if character == 13 || character == 10 {
                index += 1
                if character == 13, index < end, text.character(at: index) == 10 { index += 1 }
                if index <= end { states.append(state) }
            } else {
                index += 1
            }
        }
    }

    private static func lineIndex(in text: NSString, at location: Int) -> (index: Int, start: Int) {
        let limit = min(max(0, location), text.length)
        var line = 0
        var start = 0
        var range = NSRange(location: 0, length: limit)
        while range.length > 0 {
            let found = text.rangeOfCharacter(from: .newlines, options: [], range: range)
            guard found.location != NSNotFound, found.location < limit else { break }
            var next = found.location + 1
            if text.character(at: found.location) == 13, next < text.length, text.character(at: next) == 10 { next += 1 }
            line += 1
            start = next
            if next >= limit { break }
            range = NSRange(location: next, length: limit - next)
        }
        return (line, start)
    }

    private static func previousLineStart(in text: NSString, before lineStart: Int) -> Int {
        guard lineStart > 0 else { return 0 }
        var index = lineStart - 1
        if index > 0, text.character(at: index) == 10, text.character(at: index - 1) == 13 { index -= 1 }
        while index > 0 {
            let character = text.character(at: index - 1)
            if character == 10 || character == 13 { return index }
            index -= 1
        }
        return 0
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
        guard paintsTokens, range.length > 0, range.location + range.length <= storage.length else { return }
        var existing = NSRange()
        if let current = storage.attribute(.foregroundColor, at: range.location, longestEffectiveRange: &existing, in: range) as? NSColor,
           current.isEqual(color), existing.location <= range.location, NSMaxRange(existing) >= NSMaxRange(range) {
            return
        }
        storage.addAttribute(.foregroundColor, value: color, range: range)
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
        if let cached = keywordCache[language] { return cached }
        let built = uncachedKeywords(language)
        keywordCache[language] = built
        return built
    }

    private static func uncachedKeywords(_ language: String) -> Set<String> {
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
        if let cached = controlCache[language] { return cached }
        let built = uncachedControlKeywords(language)
        controlCache[language] = built
        return built
    }

    private static func uncachedControlKeywords(_ language: String) -> Set<String> {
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
        switch language {
        case "javascript", "typescript", "java", "kotlin", "swift", "php", "csharp", "cpp", "c", "go", "rust", "css", "json", "sql":
            return true
        default:
            return false
        }
    }

    private static func usesBlockComments(_ language: String) -> Bool {
        usesSlashComments(language) || language == "css" || language == "sql"
    }

    private static func usesHashComments(_ language: String) -> Bool {
        switch language {
        case "python", "ruby", "shell", "yaml", "ini", "toml":
            return true
        default:
            return false
        }
    }

    private static func usesTemplateStrings(_ language: String) -> Bool {
        language == "javascript" || language == "typescript"
    }

    private static func usesTypeColor(_ language: String) -> Bool {
        switch language {
        case "javascript", "typescript", "java", "kotlin", "swift", "csharp", "cpp", "rust", "go":
            return true
        default:
            return false
        }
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
