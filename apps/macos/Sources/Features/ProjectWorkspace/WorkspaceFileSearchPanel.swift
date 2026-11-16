import AppKit
import SwiftUI

struct WorkspaceFileSearchPanel: View {
    var model: WorkspaceFileExplorerModel
    var focusRequest: Int
    var onClose: () -> Void

    @State private var query = ""
    @State private var replacement = ""
    @State private var matchCount = 0
    @State private var matchIndex: Int?
    @State private var editRevision = 0
    @FocusState private var isFindFocused: Bool

    private var editor: NSTextView? {
        let source = model.editorTextSource
        guard !model.isEditorLoading, model.editorLoadError == nil,
              source.filePath == model.openFile?.path,
              source.appliedGeneration == model.editorGeneration else { return nil }
        return source.textView
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Find and Replace")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    ExplorerIconButton(systemImage: "xmark", iconSize: 10, help: "Close Find and Replace", action: onClose)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Find").font(.caption).foregroundStyle(.secondary)
                    TextField("Find in current file", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .focused($isFindFocused)
                        .onSubmit { moveMatch(by: 1) }
                    HStack(spacing: 4) {
                        Text(matchStatus)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        ExplorerIconButton(systemImage: "chevron.up", iconSize: 10, isDisabled: matchCount == 0, help: "Previous match") {
                            moveMatch(by: -1)
                        }
                        ExplorerIconButton(systemImage: "chevron.down", iconSize: 10, isDisabled: matchCount == 0, help: "Next match") {
                            moveMatch(by: 1)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Replace").font(.caption).foregroundStyle(.secondary)
                    TextField("Replace with", text: $replacement)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { replaceMatches(all: false) }
                    HStack(spacing: 6) {
                        replacementButton("Replace") { replaceMatches(all: false) }
                        replacementButton("Replace All") { replaceMatches(all: true) }
                    }
                    .disabled(matchCount == 0 || model.isEditorBusy)
                }
            }
            .padding(12)
        }
        .background(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255))
        .onChange(of: focusRequest, initial: true) { _, _ in isFindFocused = true }
        .onChange(of: query) { _, _ in refresh(selectMatch: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { notification in
            guard let editor, notification.object as? NSTextView === editor else { return }
            editRevision += 1
        }
        .task(id: SearchRevision(path: model.openFile?.path, generation: model.editorGeneration, edits: editRevision)) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            refresh(selectMatch: false)
        }
    }

    private var matchStatus: String {
        if query.isEmpty { return "" }
        if let matchIndex { return "\(matchIndex + 1) of \(matchCount)" }
        if matchCount == 0 { return "No matches" }
        return "\(matchCount) \(matchCount == 1 ? "match" : "matches")"
    }

    private func replacementButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(WorkspaceButtonStyle(minimumSize: 28, cornerRadius: 6))
    }

    private func matches(in text: NSString) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        var result: [NSRange] = []
        var start = 0
        while start < text.length {
            let match = text.range(of: query, options: .caseInsensitive, range: NSRange(location: start, length: text.length - start))
            guard match.location != NSNotFound, match.length > 0 else { break }
            result.append(match)
            start = NSMaxRange(match)
        }
        return result
    }

    private func refresh(selectMatch: Bool) {
        guard let editor else { matchCount = 0; matchIndex = nil; return }
        let ranges = matches(in: editor.string as NSString)
        matchCount = ranges.count
        matchIndex = ranges.firstIndex(of: editor.selectedRange())
        if selectMatch, !ranges.isEmpty {
            reveal(ranges.firstIndex { $0.location >= editor.selectedRange().location } ?? 0, in: ranges, editor: editor)
        }
    }

    private func moveMatch(by step: Int) {
        guard let editor else { return }
        let ranges = matches(in: editor.string as NSString)
        matchCount = ranges.count
        guard !ranges.isEmpty else { matchIndex = nil; return }
        let selection = editor.selectedRange()
        let index: Int
        if let current = ranges.firstIndex(of: selection) {
            index = (current + step + ranges.count) % ranges.count
        } else if step > 0 {
            index = ranges.firstIndex { $0.location >= selection.location } ?? 0
        } else {
            index = ranges.lastIndex { $0.location < selection.location } ?? (ranges.count - 1)
        }
        reveal(index, in: ranges, editor: editor)
    }

    private func reveal(_ index: Int, in ranges: [NSRange], editor: NSTextView) {
        matchIndex = index
        let range = ranges[index]
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        editor.showFindIndicator(for: range)
    }

    private func replaceMatches(all: Bool) {
        guard let editor, !model.isEditorBusy else { return }
        let text = editor.string as NSString
        let ranges = matches(in: text)
        guard let first = ranges.first, let last = ranges.last else { return }
        editor.breakUndoCoalescing()
        if all {
            let span = NSUnionRange(first, last)
            var updated = ""
            var start = span.location
            for range in ranges {
                updated += text.substring(with: NSRange(location: start, length: range.location - start))
                updated += replacement
                start = NSMaxRange(range)
            }
            editor.insertText(updated, replacementRange: span)
            refresh(selectMatch: false)
        } else {
            let selection = editor.selectedRange()
            let range = ranges.first { $0 == selection || $0.location >= selection.location } ?? first
            editor.insertText(replacement, replacementRange: range)
            refresh(selectMatch: true)
        }
        editor.breakUndoCoalescing()
    }

    private struct SearchRevision: Equatable {
        let path: String?
        let generation: Int
        let edits: Int
    }
}
