import AppKit
import SwiftUI

/// Live text view handle. The editor keeps keystrokes here and publishes the string after a short pause.
final class WorkspaceEditorTextSource {
    weak var textView: NSTextView?
    var filePath: String?
    var appliedGeneration = 0
    var editRevision = 0
    var lastEditTime: TimeInterval = 0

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
    var usesFindBar = true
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
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = usesFindBar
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
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.viewportChanged),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.finishAgentAnimation),
                                               name: NSScrollView.willStartLiveScrollNotification, object: scroll)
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
        if !pathChanged, contentChanged, let reveal, reveal.path == filePath, reveal.animateChanges, reveal.id != context.coordinator.appliedReveal {
            context.coordinator.applyAgentText(text, fileName: fileName, generation: contentGeneration, revealID: reveal.id, proposed: reveal.agentChanges)
        } else if pathChanged || contentChanged {
            context.coordinator.replaceText(text, fileName: fileName, generation: contentGeneration)
        } else if context.coordinator.fileName != fileName {
            context.coordinator.fileName = fileName
            context.coordinator.highlightFull()
        }
        context.coordinator.configure(self)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.publishTask?.cancel()
        coordinator.highlightTask?.cancel()
        coordinator.finishAgentAnimation()
        NotificationCenter.default.removeObserver(coordinator)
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
        fileprivate var appliedReveal: UUID?
        private var explicitLookup = false
        private weak var navigation: WorkspaceEditorNavigation?
        fileprivate weak var lineNumberRuler: WorkspaceLineNumberRulerView?
        fileprivate var publishTask: Task<Void, Never>?
        fileprivate var appliedGeneration = 0
        private var textSource: WorkspaceEditorTextSource?
        private var onTyping: (() -> Void)?
        private var pendingEdit: WorkspacePendingEdit?
        fileprivate var highlightTask: Task<Void, Never>?
        private var highlightRevision = 0
        private var syntaxSnapshot: WorkspaceSyntaxSnapshot?
        private var highlightedViewport: NSRange?
        private var viewportUpdateScheduled = false
        private var agentAnimationTask: Task<Void, Never>?
        private var hiddenAgentRange: NSRange?
        var isAnimatingAgentChange: Bool { hiddenAgentRange != nil }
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
            if textSource?.textView !== textView { textSource?.editRevision = 0 }
            textSource?.textView = textView
            textSource?.filePath = filePath
            textSource?.appliedGeneration = appliedGeneration
            textView?.formatFileName = editor.fileName
            textView?.onUserInteraction = { [weak self] in self?.finishAgentAnimation() }
            editor.navigation?.capturePath = filePath
            editor.navigation?.captureSelections = { [weak self] in
                self?.textView?.selectedRanges.map(\.rangeValue) ?? []
            }
            editor.navigation?.capture = { [weak self] in
                guard let view = self?.textView else { return .init() }
                return WorkspaceEditorPosition(selection: view.selectedRange(), scrollOrigin: view.enclosingScrollView?.contentView.bounds.origin ?? .zero)
            }
            if editor.lookup != nil {
                textView?.onSymbolHover = { [weak self] offset in self?.hover(at: offset) }
                textView?.onSymbolAction = { [weak self] offset, query in self?.resolve(at: offset, query: query, automatic: false) }
            } else {
                textView?.onSymbolHover = nil
                textView?.onSymbolAction = nil
            }
            if let reveal = editor.reveal, reveal.path == filePath, reveal.id != appliedReveal {
                invalidateLookup()
                appliedReveal = reveal.id
                guard !reveal.animateChanges else { return }
                editor.navigation?.capturePath = nil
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
            finishAgentAnimation()
            self.fileName = fileName
            guard let textView else { return }
            publishTask?.cancel()
            pendingEdit = nil
            isHighlighting = true
            textView.undoManager?.removeAllActions()
            textView.textStorage?.setAttributedString(NSAttributedString(string: value, attributes: WorkspaceCodeTheme.baseAttributes))
            textView.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: (value as NSString).length))
            lineCount = 1
            highlightFull()
            isHighlighting = false
            appliedGeneration = generation
            textView.formatFileName = fileName
            textSource?.textView = textView
            textSource?.appliedGeneration = generation
            textSource?.editRevision = 0
            textSource?.lastEditTime = 0
            knownLine = 0
            knownLineStart = 0
            lineNumberRuler?.resetLineCache()
            lineNumberRuler?.setLineCount(lineCount)
        }

        /// Commit the complete result once. Only its visible glyphs are revealed over time, so
        /// saves, voice snapshots and user edits can never observe a partially applied AI result.
        func applyAgentText(_ value: String, fileName: String, generation: Int, revealID: UUID, proposed: [WorkspaceEditorTextChange]) {
            guard let view = textView, let storage = view.textStorage else { return }
            finishAgentAnimation()
            invalidateLookup()
            publishTask?.cancel()
            highlightTask?.cancel()
            let change = WorkspaceEditorTextChangeSet(from: view.string, to: value, proposed: proposed)
            let selections = view.selectedRanges.map { change.mapSelection($0.rangeValue) }
            let visible = visibleCharacters()
            let preferred = change.changes.first { NSLocationInRange($0.range.location, visible) }?.range.location ?? visible.location
            let viewport = captureViewport(preferredOffset: preferred)
            let oldText = view.string as NSString
            let lineDelta = change.changes.reduce(0) { delta, edit in
                let inserted = edit.replacement as NSString
                return delta + WorkspaceEditorTextMetrics.newlineCount(in: inserted, range: NSRange(location: 0, length: inserted.length))
                    - WorkspaceEditorTextMetrics.newlineCount(in: oldText, range: edit.range)
            }
            isHighlighting = true
            view.suppressAutomaticScrolling = true
            view.undoManager?.removeAllActions()
            storage.beginEditing()
            for edit in change.changes.reversed() {
                storage.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.replacement, attributes: WorkspaceCodeTheme.baseAttributes))
            }
            storage.endEditing()
            view.selectedRanges = selections.map { NSValue(range: $0) }
            view.typingAttributes = WorkspaceCodeTheme.baseAttributes
            lineCount = max(1, lineCount + lineDelta)
            lineNumberRuler?.resetLineCache()
            lineNumberRuler?.setLineCount(lineCount)
            knownLine = 0
            knownLineStart = 0
            pendingEdit = nil
            self.fileName = fileName
            appliedGeneration = generation
            appliedReveal = revealID // Do not run the old asynchronous scroll-to-caret reveal.
            textSource?.appliedGeneration = generation
            textSource?.editRevision = 0
            textSource?.lastEditTime = 0
            view.layoutSubtreeIfNeeded()
            if let viewport, let scroll = view.enclosingScrollView {
                let mapped = change.map(viewport.offset)
                let y = lineY(at: mapped) - viewport.screenY
                var bounds = scroll.contentView.bounds
                bounds.origin = NSPoint(x: viewport.x, y: max(0, y))
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            view.suppressAutomaticScrolling = false
            isHighlighting = false
            highlightFull()
            updateSelectionStatus()
            let updatedVisible = visibleCharacters()
            if let insertion = change.insertedRanges.first(where: { NSIntersectionRange($0, updatedVisible).length > 0 }) {
                beginAgentAnimation(in: insertion)
            }
        }

        private func visibleCharacters() -> NSRange {
            guard let view = textView, let layout = view.layoutManager, let container = view.textContainer else { return .init() }
            var rect = view.visibleRect
            rect.origin.x -= view.textContainerOrigin.x
            rect.origin.y -= view.textContainerOrigin.y
            return layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: rect, in: container), actualGlyphRange: nil)
        }

        private func lineY(at offset: Int) -> CGFloat {
            guard let view = textView, let layout = view.layoutManager, let storage = view.textStorage else { return 0 }
            let length = storage.length
            guard length > 0 else { return view.textContainerOrigin.y }
            let range = NSRange(location: min(max(0, offset), length - 1), length: 1)
            layout.ensureLayout(forCharacterRange: range)
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + view.textContainerOrigin.y
        }

        private func captureViewport(preferredOffset: Int) -> (offset: Int, screenY: CGFloat, x: CGFloat)? {
            guard let view = textView, let scroll = view.enclosingScrollView else { return nil }
            let visible = visibleCharacters()
            // Anchor the start of the edited section if it is on screen; otherwise keep the
            // current top line anchored. A user who scrolled away is never dragged back.
            let offset = NSLocationInRange(preferredOffset, visible) ? preferredOffset : visible.location
            return (offset, lineY(at: offset) - scroll.contentView.bounds.minY, scroll.contentView.bounds.minX)
        }

        private func beginAgentAnimation(in inserted: NSRange) {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                  let view = textView, let storage = view.textStorage else { return }
            let visible = NSIntersectionRange(inserted, visibleCharacters())
            guard visible.length > 0, visible.length <= 8_000 else { return }
            // Expand to grapheme boundaries, then stay inside the inserted region.
            let range = NSIntersectionRange(inserted, (storage.string as NSString).rangeOfComposedCharacterSequences(for: visible))
            let frames = WorkspaceEditorTypingFrames(text: (storage.string as NSString).substring(with: range), start: range.location)
            guard !frames.offsets.isEmpty else { return }
            hiddenAgentRange = range
            view.layoutManager?.addTemporaryAttribute(.foregroundColor, value: NSColor.clear, forCharacterRange: range)
            let generation = appliedGeneration
            let started = ProcessInfo.processInfo.systemUptime
            // Adaptive batches, at most 24 frames / 0.8 seconds even for a large insertion.
            let duration = min(0.8, max(0.15, Double(range.length) / 240))
            agentAnimationTask = Task { @MainActor [weak self] in
                for (index, offset) in frames.offsets.enumerated() {
                    let due = started + duration * Double(index + 1) / Double(frames.offsets.count)
                    let delay = max(0, due - ProcessInfo.processInfo.systemUptime)
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    guard let self, self.appliedGeneration == generation, let hidden = self.hiddenAgentRange else { return }
                    self.restoreSyntax(in: NSRange(location: hidden.location, length: offset - hidden.location))
                    self.hiddenAgentRange = offset < NSMaxRange(hidden) ? NSRange(location: offset, length: NSMaxRange(hidden) - offset) : nil
                }
                self?.agentAnimationTask = nil
            }
        }

        @objc func finishAgentAnimation() {
            agentAnimationTask?.cancel()
            agentAnimationTask = nil
            if let hiddenAgentRange { restoreSyntax(in: hiddenAgentRange) }
            hiddenAgentRange = nil
        }

        private func restoreSyntax(in range: NSRange) {
            guard range.length > 0, let view = textView, let layout = view.layoutManager,
                  NSMaxRange(range) <= (view.textStorage?.length ?? 0) else { return }
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            if let snapshot = syntaxSnapshot, snapshot.length == view.textStorage?.length {
                for span in snapshot.spans(in: range) {
                    layout.addTemporaryAttribute(.foregroundColor, value: span.color, forCharacterRange: NSIntersectionRange(span.range, range))
                }
            }
        }

        /// Tokenize an immutable snapshot away from AppKit's typing/layout callbacks.
        /// Only the current revision may publish, and only visible colors touch the layout manager.
        func highlightFull() {
            highlightTask?.cancel()
            highlightRevision &+= 1
            syntaxSnapshot = nil
            highlightedViewport = nil
            let revision = highlightRevision, name = fileName
            highlightTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard let self, let source = self.textView?.string else { return }
                let snapshot = await WorkspaceSyntaxRenderer.shared.render(source, fileName: name)
                guard !Task.isCancelled, self.highlightRevision == revision,
                      let snapshot else { return }
                self.syntaxSnapshot = snapshot
                self.lineCount = snapshot.lineCount
                self.lineNumberRuler?.setLineCount(snapshot.lineCount)
                self.viewportChanged()
            }
        }

        @objc fileprivate func viewportChanged() {
            guard !viewportUpdateScheduled, syntaxSnapshot != nil else { return }
            viewportUpdateScheduled = true
            // Bounds notifications can arrive inside TextKit layout. Never reenter layout there.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.viewportUpdateScheduled = false
                self.applyVisibleHighlights()
            }
        }

        private func applyVisibleHighlights() {
            guard let snapshot = syntaxSnapshot, let view = textView,
                  let layout = view.layoutManager, let container = view.textContainer,
                  snapshot.length == view.textStorage?.length else { return }
            var rect = view.visibleRect
            rect.origin.x -= view.textContainerOrigin.x
            rect.origin.y -= view.textContainerOrigin.y
            let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
            let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard visible.length > 0, visible != highlightedViewport else { return }
            highlightedViewport = visible
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: visible)
            for span in snapshot.spans(in: visible) {
                layout.addTemporaryAttribute(.foregroundColor, value: span.color,
                                             forCharacterRange: NSIntersectionRange(span.range, visible))
            }
            if let hiddenAgentRange {
                layout.addTemporaryAttribute(.foregroundColor, value: NSColor.clear, forCharacterRange: hiddenAgentRange)
            }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !isHighlighting else { return true }
            finishAgentAnimation()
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
            finishAgentAnimation()
            invalidateLookup()
            onTyping?()
            textSource?.editRevision += 1
            textSource?.lastEditTime = ProcessInfo.processInfo.systemUptime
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
            // Color changes are temporary layout attributes, never undoable text-storage edits.
            highlightFull()
            textView.typingAttributes = WorkspaceCodeTheme.baseAttributes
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
                            .buttonStyle(WorkspaceButtonStyle())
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
    var onUserInteraction: (() -> Void)?
    var suppressAutomaticScrolling = false

    override func scrollRangeToVisible(_ range: NSRange) {
        if !suppressAutomaticScrolling { super.scrollRangeToVisible(range) }
    }

    override func scrollWheel(with event: NSEvent) {
        onUserInteraction?()
        super.scrollWheel(with: event)
    }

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
        onUserInteraction?()
        if onSymbolAction != nil, event.modifierFlags.contains(.command), let offset = symbolOffset(for: event) {
            setSelectedRange(NSRange(location: offset, length: 0))
            onSymbolAction?(offset, .definition)
        } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        onUserInteraction?()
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

struct WorkspaceSyntaxSpan {
    var range: NSRange
    var color: NSColor
}

struct WorkspaceSyntaxSnapshot {
    var length: Int
    var lineCount: Int
    var colors: [WorkspaceSyntaxSpan]

    /// Binary search avoids walking all tokens when scrolling near the end of a large file.
    func spans(in range: NSRange) -> ArraySlice<WorkspaceSyntaxSpan> {
        var lower = 0, upper = colors.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if NSMaxRange(colors[middle].range) <= range.location { lower = middle + 1 }
            else { upper = middle }
        }
        let start = lower
        while lower < colors.count, colors[lower].range.location < NSMaxRange(range) { lower += 1 }
        return colors[start..<lower]
    }
}

/// Owns the lexer and its caches on a serial executor, never on the UI actor.
actor WorkspaceSyntaxRenderer {
    static let shared = WorkspaceSyntaxRenderer()
    private init() {}

    func render(_ text: String, fileName: String) -> WorkspaceSyntaxSnapshot? {
        guard !Task.isCancelled else { return nil }
        let storage = NSMutableAttributedString(string: text)
        let count = WorkspaceCodeHighlighter.apply(to: storage, fileName: fileName)
        guard !Task.isCancelled else { return nil }
        var colors: [WorkspaceSyntaxSpan] = []
        storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let color = value as? NSColor, !color.isEqual(WorkspaceCodeTheme.text) {
                colors.append(WorkspaceSyntaxSpan(range: range, color: color))
            }
        }
        return WorkspaceSyntaxSnapshot(length: storage.length, lineCount: count, colors: colors)
    }
}

private struct WorkspacePendingEdit {
    var location: Int
    var replacedLength: Int
    var insertedLength: Int
    var newlineDelta: Int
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

    /// Colors a worker-owned snapshot. The live editor storage is never passed here.
    @discardableResult
    static func apply(to storage: NSMutableAttributedString, fileName: String) -> Int {
        let length = storage.length
        guard length > 0 else { return 1 }
        let text = storage.string as NSString
        guard length <= maxHighlightLength else {
            return WorkspaceEditorTextMetrics.newlineCount(in: text, range: NSRange(location: 0, length: length)) + 1
        }
        storage.addAttribute(.foregroundColor, value: WorkspaceCodeTheme.text, range: NSRange(location: 0, length: length))
        let language = languageID(for: fileName)
        var index = 0
        while index < length {
            if Task.isCancelled { return 1 }
            index = max(index + 1, paintNextToken(in: text, storage: storage, at: index, language: language))
        }
        return WorkspaceEditorTextMetrics.newlineCount(in: text, range: NSRange(location: 0, length: length)) + 1
    }

    private static func paintNextToken(in text: NSString, storage: NSMutableAttributedString, at index: Int, language: String) -> Int {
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

    private static func paintTag(in text: NSString, storage: NSMutableAttributedString, at start: Int, language: String) -> Int {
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
                cursor = min(cursor + 2, length)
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

    private static func paint(_ storage: NSMutableAttributedString, _ range: NSRange, _ color: NSColor) {
        guard range.length > 0, range.location + range.length <= storage.length else { return }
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
