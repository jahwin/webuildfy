import Foundation

/// A single bounded replacement, trimming unchanged text on both sides at grapheme boundaries.
/// Used only for external updates, never on the keystroke path.
struct WorkspaceEditorTextChange {
    var range: NSRange
    var replacement: String
    var insertedLength: Int { replacement.utf16.count }

    init(from old: String, to new: String) {
        var oldStart = old.startIndex, newStart = new.startIndex
        while oldStart < old.endIndex, newStart < new.endIndex, old[oldStart].utf16.elementsEqual(new[newStart].utf16) {
            old.formIndex(after: &oldStart)
            new.formIndex(after: &newStart)
        }
        var oldEnd = old.endIndex, newEnd = new.endIndex
        while oldEnd > oldStart, newEnd > newStart {
            let a = old.index(before: oldEnd), b = new.index(before: newEnd)
            guard old[a].utf16.elementsEqual(new[b].utf16) else { break }
            oldEnd = a; newEnd = b
        }
        range = NSRange(oldStart..<oldEnd, in: old)
        replacement = String(new[newStart..<newEnd])
    }

    func map(_ offset: Int, insertionAffinityAfter: Bool = false) -> Int {
        if offset < range.location { return offset }
        if offset >= NSMaxRange(range) {
            if range.length == 0, offset == range.location, !insertionAffinityAfter { return offset }
            return offset + insertedLength - range.length
        }
        return range.location + min(offset - range.location, insertedLength)
    }
}

/// Preserve separate voice targets so an unchanged section between edits keeps its position.
struct WorkspaceEditorTextChangeSet {
    let changes: [WorkspaceEditorTextChange]

    init(from old: String, to new: String, proposed: [WorkspaceEditorTextChange] = []) {
        let sorted = proposed.sorted { $0.range.location < $1.range.location }
        let length = old.utf16.count
        let valid = !sorted.isEmpty && sorted.allSatisfy { $0.range.location >= 0 && $0.range.length >= 0 && NSMaxRange($0.range) <= length }
            && zip(sorted, sorted.dropFirst()).allSatisfy { NSMaxRange($0.0.range) <= $0.1.range.location }
        if valid {
            let result = NSMutableString(string: old)
            for change in sorted.reversed() { result.replaceCharacters(in: change.range, with: change.replacement) }
            if result.isEqual(to: new) { changes = sorted; return }
        }
        changes = [WorkspaceEditorTextChange(from: old, to: new)]
    }

    func map(_ offset: Int, insertionAffinityAfter: Bool = false) -> Int {
        var delta = 0
        for change in changes {
            if offset < change.range.location { return offset + delta }
            if offset < NSMaxRange(change.range) || (offset == change.range.location && change.range.length == 0 && !insertionAffinityAfter) {
                return change.map(offset, insertionAffinityAfter: insertionAffinityAfter) + delta
            }
            delta += change.insertedLength - change.range.length
        }
        return offset + delta
    }

    func mapSelection(_ selection: NSRange) -> NSRange {
        if let changed = changes.last(where: { NSIntersectionRange(selection, $0.range).length > 0 }) {
            return NSRange(location: map(NSMaxRange(changed.range), insertionAffinityAfter: true), length: 0)
        }
        let start = map(selection.location, insertionAffinityAfter: true)
        let end = map(NSMaxRange(selection), insertionAffinityAfter: true)
        return NSRange(location: start, length: max(0, end - start))
    }

    var insertedRanges: [NSRange] {
        var delta = 0
        return changes.map { change in
            defer { delta += change.insertedLength - change.range.length }
            return NSRange(location: change.range.location + delta, length: change.insertedLength)
        }
    }
}

/// At most 24 display-only steps. Never split a composed character (including emoji and CRLF).
struct WorkspaceEditorTypingFrames {
    var offsets: [Int]

    init(text: String, start: Int) {
        var boundaries = [start]
        var offset = start
        for character in text {
            offset += character.utf16.count
            boundaries.append(offset)
        }
        let count = boundaries.count - 1
        guard count > 0 else { offsets = []; return }
        let frames = min(24, count)
        offsets = (1...frames).map { boundaries[($0 * count + frames - 1) / frames] }
    }
}
