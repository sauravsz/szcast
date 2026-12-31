import Foundation

/// Obsidian Live Preview rules for which syntax markers reveal under focus and selection.
public enum NoteRevealPolicy {
    public static func revealedLines(
        selection: NSRange, markdown: NoteMarkdown, isFocused: Bool
    ) -> IndexSet {
        guard isFocused, selection.location != NSNotFound else { return IndexSet() }
        var revealed = IndexSet(integersIn: markdown.lineIndexes(intersecting: selection))
        guard let first = revealed.first, let last = revealed.last else { return revealed }
        for block in markdown.fenceBlocks where block.overlaps(first...last) {
            revealed.insert(block.lowerBound)
            revealed.insert(block.upperBound)
        }
        return revealed
    }

    /// Block decorations remain visually rendered while editing; only raw fence/frontmatter syntax reveals.
    public static func hidesMarker(of line: NoteMarkdown.Line, isRevealed: Bool) -> Bool {
        guard line.markerRange != nil else { return false }
        switch line.kind {
        case .bullet, .ordered, .task, .quote, .callout, .rule, .heading:
            return true
        case .frontmatter, .mathBlock, .fenceOpen, .fenceClose:
            return !isRevealed
        default:
            return !isRevealed
        }
    }

    /// Token-level inline reveal: hide formatting syntax unless the caret touches that token.
    public static func hidesInlineMarkers(
        of inline: NoteMarkdown.Inline, selection: NSRange, isFocused: Bool
    ) -> Bool {
        if case .image = inline.kind {
            guard isFocused, selection.length > 0 else { return true }
            return NSIntersectionRange(inline.range, selection).length == 0
        }
        guard isFocused, selection.location != NSNotFound else { return true }
        if selection.length == 0 {
            return !(selection.location >= inline.range.location
                && selection.location <= NSMaxRange(inline.range))
        }
        return NSIntersectionRange(inline.range, selection).length == 0
    }

    /// Never inside syntax its line hides: every spot there looks the same, and typing splits it.
    public static func restingCaret(
        _ proposed: Int, from previous: Int, steppingByCharacter: Bool, markdown: NoteMarkdown,
        revealed: IndexSet
    ) -> Int {
        guard let index = markdown.lineIndex(at: proposed) else { return proposed }
        let line = markdown.lines[index]
        let isRevealed = revealed.contains(index)
        let contentStart = visibleStart(of: line)
        if let marker = line.markerRange, marker.location..<contentStart ~= proposed,
            hidesMarker(of: line, isRevealed: isRevealed)
        {
            // Only a character step off the content start crosses back; a repeat click there stays put.
            guard steppingByCharacter, previous == contentStart, index > 0 else { return contentStart }
            return NSMaxRange(markdown.lines[index - 1].contentRange)
        }
        guard !isRevealed else { return proposed }
        return caret(leavingDelimitersOf: markdown.inlines(of: line), at: proposed)
    }

    private static func visibleStart(of line: NoteMarkdown.Line) -> Int {
        if case .callout(_, _, true, let titleOffset) = line.kind {
            return titleOffset
        }
        return line.contentRange.location
    }

    private static func caret(
        leavingDelimitersOf inlines: [NoteMarkdown.Inline], at proposed: Int
    ) -> Int {
        for inline in inlines {
            for marker in inline.markerRanges
            where marker.location < proposed && proposed < NSMaxRange(marker) {
                return marker.location < inline.contentRange.location ? NSMaxRange(marker) : marker.location
            }
        }
        return proposed
    }

    /// Carries a revealed set across an edit so stale lines can still be found and re-hidden.
    public static func shifted(
        _ revealed: IndexSet, editedOldLines: Range<Int>, editedNewLines: Range<Int>
    ) -> IndexSet {
        let delta = editedNewLines.count - editedOldLines.count
        var shifted = IndexSet()
        for index in revealed where !editedOldLines.contains(index) {
            shifted.insert(index < editedOldLines.lowerBound ? index : index + delta)
        }
        shifted.insert(integersIn: editedNewLines)
        return shifted
    }
}
