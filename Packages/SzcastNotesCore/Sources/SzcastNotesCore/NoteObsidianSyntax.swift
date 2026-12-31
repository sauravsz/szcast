import Foundation

/// Position of a line inside a multi-line Markdown band such as a callout, table, or math block.
public enum NoteBandEdge: Sendable, Equatable {
    case single
    case top
    case middle
    case bottom

    public static func at(index: Int, in count: Int) -> Self {
        if count <= 1 { return .single }
        if index == 0 { return .top }
        if index == count - 1 { return .bottom }
        return .middle
    }
}

/// Obsidian-compatible callout categories parsed from `> [!TYPE]` quote headers.
public enum NoteCalloutKind: String, Sendable, Equatable, CaseIterable {
    case note
    case abstract
    case info
    case todo
    case tip
    case success
    case question
    case warning
    case failure
    case danger
    case bug
    case example
    case quote

    public init?(rawMarker: String) {
        let key = rawMarker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "note": self = .note
        case "abstract", "summary", "tldr": self = .abstract
        case "info": self = .info
        case "todo": self = .todo
        case "tip", "hint", "important": self = .tip
        case "success", "check", "done": self = .success
        case "question", "help", "faq": self = .question
        case "warning", "caution", "attention": self = .warning
        case "failure", "fail", "missing": self = .failure
        case "danger", "error": self = .danger
        case "bug": self = .bug
        case "example": self = .example
        case "quote", "cite": self = .quote
        default: return nil
        }
    }

    public var defaultTitle: String {
        switch self {
        case .note: "Note"
        case .abstract: "Summary"
        case .info: "Info"
        case .todo: "Todo"
        case .tip: "Tip"
        case .success: "Success"
        case .question: "Question"
        case .warning: "Warning"
        case .failure: "Failure"
        case .danger: "Danger"
        case .bug: "Bug"
        case .example: "Example"
        case .quote: "Quote"
        }
    }

    public var symbolName: String {
        switch self {
        case .note: "pencil"
        case .abstract: "doc.text"
        case .info: "info.circle"
        case .todo: "checkmark.circle"
        case .tip: "flame"
        case .success: "checkmark"
        case .question: "questionmark.circle"
        case .warning: "exclamationmark.triangle"
        case .failure: "xmark.circle"
        case .danger: "bolt.fill"
        case .bug: "ant.fill"
        case .example: "list.bullet"
        case .quote: "quote.opening"
        }
    }
}

/// Column alignment inside a GFM Markdown table.
public enum NoteTableAlignment: Sendable, Equatable {
    case left
    case center
    case right
}

/// Layout and cell geometry derived from one parsed GFM table row.
public struct NoteTableLineInfo: Sendable, Equatable {
    public let position: NoteBandEdge
    public let isHeader: Bool
    public let isDelimiter: Bool
    public let alignments: [NoteTableAlignment]
    public let columnMaxChars: [Int]
    public let pipeRanges: [NSRange]
    public let cellRanges: [NSRange]

    public init(
        position: NoteBandEdge,
        isHeader: Bool,
        isDelimiter: Bool,
        alignments: [NoteTableAlignment],
        columnMaxChars: [Int],
        pipeRanges: [NSRange],
        cellRanges: [NSRange]
    ) {
        self.position = position
        self.isHeader = isHeader
        self.isDelimiter = isDelimiter
        self.alignments = alignments
        self.columnMaxChars = columnMaxChars
        self.pipeRanges = pipeRanges
        self.cellRanges = cellRanges
    }
}

/// Pure helpers that detect Obsidian block extensions and GFM table geometry without altering source.
public enum NoteObsidianBlockParser {
    public static func refine(
        lines: inout [NoteMarkdown.Line], units: [UInt16]
    ) -> (tables: [Int: NoteTableLineInfo], quotes: [Int: NoteBandEdge]) {
        refineFrontmatter(lines: &lines, units: units)
        refineMathBlocks(lines: &lines, units: units)
        refineCallouts(lines: &lines, units: units)
        let tables = parseTables(lines: lines, units: units)
        let quotes = parseQuoteBands(lines: lines)
        return (tables, quotes)
    }

    private static func refineFrontmatter(lines: inout [NoteMarkdown.Line], units: [UInt16]) {
        guard lines.count >= 3, isRuleDash(lines[0], units: units) else { return }
        var closeIndex: Int?
        var hasKeyValue = false
        let limit = min(lines.count - 1, 48)
        if limit >= 1 {
            for index in 1...limit {
                let line = lines[index]
                if isRuleDash(line, units: units) {
                    closeIndex = index
                    break
                }
                if case .heading = line.kind { return }
                let text = substring(line.range, units: units)
                if isYAMLKeyValueLine(text) { hasKeyValue = true }
            }
        }
        guard let closeIndex, hasKeyValue else { return }
        for index in 0...closeIndex {
            let line = lines[index]
            let edge = NoteBandEdge.at(index: index, in: closeIndex + 1)
            lines[index] = NoteMarkdown.Line(
                kind: .frontmatter(edge: edge), range: line.range, contentRange: line.contentRange,
                markerRange: index == 0 || index == closeIndex ? line.contentRange : nil,
                checkboxRange: nil, level: 0)
        }
    }

    private static func isYAMLKeyValueLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let colon = trimmed.firstIndex(of: ":") else {
            return false
        }
        let key = trimmed[..<colon]
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." })
        else { return false }
        let after = trimmed.index(after: colon)
        return after == trimmed.endIndex || trimmed[after].isWhitespace
    }

    private static func refineMathBlocks(lines: inout [NoteMarkdown.Line], units: [UInt16]) {
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if case .frontmatter = line.kind {
                index += 1
                continue
            }
            if line.kind.isFenced || line.kind == .table {
                index += 1
                continue
            }
            let trimmed = substring(line.contentRange, units: units)
                .trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("$$") {
                if trimmed.count >= 4 && trimmed.hasSuffix("$$") && trimmed != "$$" {
                    lines[index] = NoteMarkdown.Line(
                        kind: .mathBlock(edge: .single), range: line.range,
                        contentRange: line.contentRange, markerRange: nil, checkboxRange: nil, level: 0)
                    index += 1
                    continue
                }
                if trimmed == "$$" || trimmed.hasPrefix("$$") {
                    var end = index + 1
                    var foundClose = false
                    while end < lines.count {
                        let candidate = substring(lines[end].contentRange, units: units)
                            .trimmingCharacters(in: .whitespaces)
                        if candidate == "$$" || candidate.hasSuffix("$$") {
                            foundClose = true
                            break
                        }
                        end += 1
                    }
                    if foundClose {
                        let spanCount = end - index + 1
                        for row in index...end {
                            let target = lines[row]
                            let edge = NoteBandEdge.at(index: row - index, in: spanCount)
                            lines[row] = NoteMarkdown.Line(
                                kind: .mathBlock(edge: edge), range: target.range,
                                contentRange: target.contentRange,
                                markerRange: row == index || row == end ? target.contentRange : nil,
                                checkboxRange: nil, level: 0)
                        }
                        index = end + 1
                        continue
                    }
                }
            }
            index += 1
        }
    }

    private static func refineCallouts(lines: inout [NoteMarkdown.Line], units: [UInt16]) {
        var index = 0
        while index < lines.count {
            guard case .quote(let depth) = lines[index].kind, depth == 1,
                let parsed = parseCalloutHeader(lines[index], units: units)
            else {
                index += 1
                continue
            }
            var end = index
            while end + 1 < lines.count {
                guard case .quote = lines[end + 1].kind else { break }
                if parseCalloutHeader(lines[end + 1], units: units) != nil { break }
                end += 1
            }
            let count = end - index + 1
            for row in index...end {
                let target = lines[row]
                let edge = NoteBandEdge.at(index: row - index, in: count)
                let isHeader = row == index
                lines[row] = NoteMarkdown.Line(
                    kind: .callout(
                        kind: parsed.kind, edge: edge, isHeader: isHeader,
                        titleOffset: isHeader ? parsed.titleOffset : 0),
                    range: target.range, contentRange: target.contentRange,
                    markerRange: isHeader ? parsed.markerRange : target.markerRange,
                    checkboxRange: nil, level: target.level)
            }
            index = end + 1
        }
    }

    private struct CalloutHeaderMatch {
        let kind: NoteCalloutKind
        let markerRange: NSRange
        let titleOffset: Int
    }

    private static func parseCalloutHeader(
        _ line: NoteMarkdown.Line, units: [UInt16]
    ) -> CalloutHeaderMatch? {
        let start = line.contentRange.location
        let end = NSMaxRange(line.contentRange)
        guard end - start >= 4 else { return nil }
        guard units[start] == 0x5B, units[start + 1] == 0x21 else { return nil }
        var closeBracket = start + 2
        while closeBracket < end, units[closeBracket] != 0x5D {
            closeBracket += 1
        }
        guard closeBracket < end, closeBracket > start + 2 else { return nil }
        let rawType = substring(
            NSRange(location: start + 2, length: closeBracket - (start + 2)), units: units)
        guard let kind = NoteCalloutKind(rawMarker: rawType) else { return nil }
        var markerEnd = closeBracket + 1
        if markerEnd < end, units[markerEnd] == 0x2B || units[markerEnd] == 0x2D {
            markerEnd += 1
        }
        while markerEnd < end, units[markerEnd] == 0x20 || units[markerEnd] == 0x09 {
            markerEnd += 1
        }
        let prefixStart = line.markerRange?.location ?? line.range.location
        return CalloutHeaderMatch(
            kind: kind,
            markerRange: NSRange(location: prefixStart, length: markerEnd - prefixStart),
            titleOffset: markerEnd)
    }

    private static func parseQuoteBands(lines: [NoteMarkdown.Line]) -> [Int: NoteBandEdge] {
        var result: [Int: NoteBandEdge] = [:]
        var index = 0
        while index < lines.count {
            guard case .quote = lines[index].kind else {
                index += 1
                continue
            }
            var end = index
            while end + 1 < lines.count, case .quote = lines[end + 1].kind {
                end += 1
            }
            let count = end - index + 1
            for row in index...end {
                result[row] = NoteBandEdge.at(index: row - index, in: count)
            }
            index = end + 1
        }
        return result
    }

    private static func parseTables(
        lines: [NoteMarkdown.Line], units: [UInt16]
    ) -> [Int: NoteTableLineInfo] {
        var result: [Int: NoteTableLineInfo] = [:]
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .table else {
                index += 1
                continue
            }
            var end = index
            while end + 1 < lines.count, lines[end + 1].kind == .table {
                end += 1
            }
            let count = end - index + 1
            let rows = (index...end).map { splitTableRow(lines[$0].contentRange, units: units) }
            let colCount = rows.map { $0.cells.count }.max() ?? 0
            let delimiterIdx = rows.firstIndex { isDelimiterRow($0.cells, units: units) }
            let alignments = parseAlignments(
                delimiterIdx.map { rows[$0].cells } ?? [], columnCount: colCount, units: units)
            var maxChars = Array(repeating: 4, count: max(colCount, 1))
            for (rowOffset, row) in rows.enumerated() where rowOffset != delimiterIdx {
                for (col, cell) in row.cells.enumerated() where col < colCount {
                    let trimmed = substring(cell, units: units)
                        .trimmingCharacters(in: .whitespaces)
                    maxChars[col] = max(maxChars[col], min(trimmed.count, 32))
                }
            }
            for rowOffset in 0..<count {
                let lineIndex = index + rowOffset
                let split = rows[rowOffset]
                result[lineIndex] = NoteTableLineInfo(
                    position: NoteBandEdge.at(index: rowOffset, in: count),
                    isHeader: rowOffset == 0 && delimiterIdx == 1,
                    isDelimiter: rowOffset == delimiterIdx,
                    alignments: alignments,
                    columnMaxChars: maxChars,
                    pipeRanges: split.pipes,
                    cellRanges: split.cells)
            }
            index = end + 1
        }
        return result
    }

    private struct TableSplit {
        let pipes: [NSRange]
        let cells: [NSRange]
    }

    private static func splitTableRow(_ range: NSRange, units: [UInt16]) -> TableSplit {
        let start = range.location
        let end = NSMaxRange(range)
        var pipes: [NSRange] = []
        var cursor = start
        while cursor < end {
            if units[cursor] == 0x5C {
                cursor += 2
                continue
            }
            if units[cursor] == 0x7C {
                pipes.append(NSRange(location: cursor, length: 1))
            }
            cursor += 1
        }
        var cells: [NSRange] = []
        if pipes.count >= 2 {
            for idx in 0..<(pipes.count - 1) {
                let left = NSMaxRange(pipes[idx])
                let right = pipes[idx + 1].location
                cells.append(NSRange(location: left, length: max(0, right - left)))
            }
        } else if pipes.count == 1 {
            let p = pipes[0].location
            if p > start { cells.append(NSRange(location: start, length: p - start)) }
            if p + 1 < end { cells.append(NSRange(location: p + 1, length: end - (p + 1))) }
        } else {
            cells.append(range)
        }
        return TableSplit(pipes: pipes, cells: cells)
    }

    private static func isDelimiterRow(_ cells: [NSRange], units: [UInt16]) -> Bool {
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let text = substring(cell, units: units).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return false }
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return !trimmed.isEmpty && trimmed.allSatisfy { $0 == "-" }
        }
    }

    private static func parseAlignments(
        _ cells: [NSRange], columnCount: Int, units: [UInt16]
    ) -> [NoteTableAlignment] {
        (0..<max(columnCount, 0)).map { index in
            guard index < cells.count else { return .left }
            let text = substring(cells[index], units: units).trimmingCharacters(in: .whitespaces)
            if text.hasPrefix(":"), text.hasSuffix(":") { return .center }
            if text.hasSuffix(":") { return .right }
            return .left
        }
    }

    private static func isRuleDash(_ line: NoteMarkdown.Line, units: [UInt16]) -> Bool {
        guard line.kind == .rule else { return false }
        return substring(line.contentRange, units: units)
            .trimmingCharacters(in: .whitespaces)
            .allSatisfy { $0 == "-" }
    }

    private static func substring(_ range: NSRange, units: [UInt16]) -> String {
        guard range.location >= 0, NSMaxRange(range) <= units.count else { return "" }
        return String(decoding: units[range.location..<NSMaxRange(range)], as: UTF16.self)
    }
}

/// Tracks collapsed headings and nested list sections per note without mutating disk Markdown.
public struct NoteFoldState: Sendable, Equatable {
    private var foldedLineOffsetsByNote: [String: Set<Int>] = [:]

    public init() {}

    public func foldedOffsets(for id: NoteID) -> Set<Int> {
        foldedLineOffsetsByNote[id.rawValue] ?? []
    }

    public func isFolded(lineIndex: Int, noteID: NoteID, in markdown: NoteMarkdown) -> Bool {
        guard markdown.lines.indices.contains(lineIndex) else { return false }
        return foldedOffsets(for: noteID).contains(markdown.lines[lineIndex].range.location)
    }

    public func foldableRange(startingAt lineIndex: Int, in markdown: NoteMarkdown) -> ClosedRange<Int>? {
        guard markdown.lines.indices.contains(lineIndex) else { return nil }
        let line = markdown.lines[lineIndex]
        switch line.kind {
        case .heading(let level):
            var end = lineIndex
            for row in (lineIndex + 1)..<markdown.lines.count {
                if case .heading(let nextLevel) = markdown.lines[row].kind, nextLevel <= level {
                    break
                }
                end = row
            }
            if end == lineIndex { return nil }
            if markdown.lines[end].kind == .blank, markdown.lines[end].range.length == 0 {
                end -= 1
            }
            return end > lineIndex ? (lineIndex + 1)...end : nil
        case .bullet, .ordered, .task:
            var end = lineIndex
            for row in (lineIndex + 1)..<markdown.lines.count {
                let candidate = markdown.lines[row]
                if candidate.kind.isList {
                    if candidate.level <= line.level { break }
                    end = row
                } else {
                    break
                }
            }
            return end > lineIndex ? (lineIndex + 1)...end : nil
        default:
            return nil
        }
    }

    public func hiddenLines(for noteID: NoteID, in markdown: NoteMarkdown) -> IndexSet {
        let offsets = foldedOffsets(for: noteID)
        guard !offsets.isEmpty else { return IndexSet() }
        var hidden = IndexSet()
        for (index, line) in markdown.lines.enumerated() where offsets.contains(line.range.location) {
            if let range = foldableRange(startingAt: index, in: markdown) {
                hidden.insert(integersIn: range)
            }
        }
        return hidden
    }

    public mutating func toggle(lineIndex: Int, noteID: NoteID, in markdown: NoteMarkdown) -> Bool {
        guard markdown.lines.indices.contains(lineIndex),
            foldableRange(startingAt: lineIndex, in: markdown) != nil
        else { return false }
        let offset = markdown.lines[lineIndex].range.location
        var set = foldedLineOffsetsByNote[noteID.rawValue] ?? []
        if !set.insert(offset).inserted {
            set.remove(offset)
        }
        foldedLineOffsetsByNote[noteID.rawValue] = set.isEmpty ? nil : set
        return true
    }

    public mutating func clear(noteID: NoteID) {
        foldedLineOffsetsByNote.removeValue(forKey: noteID.rawValue)
    }

    public mutating func unfoldAll(for noteID: NoteID) {
        foldedLineOffsetsByNote.removeValue(forKey: noteID.rawValue)
    }

    public mutating func shift(noteID: NoteID, oldRange: NSRange, delta: Int) {
        guard let offsets = foldedLineOffsetsByNote[noteID.rawValue], !offsets.isEmpty else { return }
        guard delta != 0 || oldRange.length > 0 else { return }
        let oldEnd = NSMaxRange(oldRange)
        var updated = Set<Int>()
        for offset in offsets {
            if offset < oldRange.location {
                updated.insert(offset)
            } else if offset == oldRange.location {
                if oldRange.length == 0 {
                    updated.insert(offset)
                }
            } else if offset >= oldEnd {
                let shifted = offset + delta
                if shifted >= 0 { updated.insert(shifted) }
            }
        }
        foldedLineOffsetsByNote[noteID.rawValue] = updated.isEmpty ? nil : updated
    }
}

/// Interactive slash commands invoked with `/` at line start or word boundary in Notes.
public enum NoteSlashCommand: String, CaseIterable, Identifiable, Sendable {
    case heading1
    case heading2
    case heading3
    case bulletList
    case numberedList
    case todoList
    case calloutNote
    case calloutTip
    case calloutWarning
    case table
    case codeBlock
    case quote
    case divider
    case mathBlock
    case highlight

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .bulletList: "Bullet List"
        case .numberedList: "Numbered List"
        case .todoList: "Todo Checklist"
        case .calloutNote: "Callout — Note"
        case .calloutTip: "Callout — Tip"
        case .calloutWarning: "Callout — Warning"
        case .table: "Table (2×2)"
        case .codeBlock: "Code Block"
        case .quote: "Block Quote"
        case .divider: "Divider"
        case .mathBlock: "Math Block"
        case .highlight: "Highlight"
        }
    }

    public var symbolName: String {
        switch self {
        case .heading1: "h.square"
        case .heading2: "h.square"
        case .heading3: "h.square"
        case .bulletList: "list.bullet"
        case .numberedList: "list.number"
        case .todoList: "checklist"
        case .calloutNote: "pencil"
        case .calloutTip: "flame"
        case .calloutWarning: "exclamationmark.triangle"
        case .table: "tablecells"
        case .codeBlock: "chevron.left.forwardslash.chevron.right"
        case .quote: "quote.opening"
        case .divider: "minus"
        case .mathBlock: "function"
        case .highlight: "highlighter"
        }
    }

    public var keywords: [String] {
        switch self {
        case .heading1: ["h1", "title", "heading"]
        case .heading2: ["h2", "subtitle", "heading"]
        case .heading3: ["h3", "heading"]
        case .bulletList: ["ul", "list", "bullet"]
        case .numberedList: ["ol", "number", "ordered"]
        case .todoList: ["task", "checkbox", "todo", "checklist"]
        case .calloutNote: ["callout", "note", "admonition"]
        case .calloutTip: ["callout", "tip", "hint"]
        case .calloutWarning: ["callout", "warning", "alert"]
        case .table: ["table", "grid"]
        case .codeBlock: ["code", "fence", "snippet"]
        case .quote: ["quote", "blockquote"]
        case .divider: ["hr", "rule", "line", "divider"]
        case .mathBlock: ["math", "latex", "equation"]
        case .highlight: ["highlight", "mark"]
        }
    }

    public static func matching(_ query: String) -> [Self] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return Array(allCases) }
        return allCases.filter { cmd in
            cmd.title.lowercased().contains(needle)
                || cmd.keywords.contains { $0.contains(needle) }
        }
    }

    public var snippet: (text: String, caretOffset: Int) {
        switch self {
        case .heading1: ("# ", 2)
        case .heading2: ("## ", 3)
        case .heading3: ("### ", 4)
        case .bulletList: ("- ", 2)
        case .numberedList: ("1. ", 3)
        case .todoList: ("- [ ] ", 6)
        case .calloutNote: ("> [!NOTE] ", 10)
        case .calloutTip: ("> [!TIP] ", 9)
        case .calloutWarning: ("> [!WARNING] ", 13)
        case .table: ("| Column 1 | Column 2 |\n| --- | --- |\n|  |  |", 42)
        case .codeBlock: ("```\n\n```", 4)
        case .quote: ("> ", 2)
        case .divider: ("---\n", 4)
        case .mathBlock: ("$$\n\n$$", 3)
        case .highlight: ("====", 2)
        }
    }

    public func planReplacing(_ slashRange: NSRange) -> NoteEditPlan {
        let insertion = snippet
        return NoteEditPlan(
            range: slashRange,
            replacement: insertion.text,
            selection: NSRange(location: slashRange.location + insertion.caretOffset, length: 0))
    }
}

/// Pure auto-pair and selection-wrapping rules for Obsidian Live Preview typing.
public enum NoteAutoPair {
    private static let pairs: [String: String] = [
        "[": "]",
        "(": ")",
        "\"": "\"",
        "`": "`"
    ]

    private static let wrapDelimiters: [String: String] = [
        "*": "*",
        "_": "_",
        "`": "`",
        "~": "~",
        "=": "=",
        "[": "]",
        "(": ")",
        "\"": "\""
    ]

    public static func planTyping(
        _ typed: String, selection: NSRange, in units: [UInt16], markdown: NoteMarkdown
    ) -> NoteEditPlan? {
        guard typed.count == 1 else { return nil }
        if let lineIndex = markdown.lineIndex(at: selection.location),
            isInsideCodeFence(lineIndex: lineIndex, markdown: markdown)
        {
            return nil
        }
        if selection.length > 0, let closer = wrapDelimiters[typed] {
            let nsLocation = selection.location
            let end = NSMaxRange(selection)
            guard nsLocation >= 0, end <= units.count else { return nil }
            let selected = String(decoding: units[nsLocation..<end], as: UTF16.self)
            let wrapped = typed + selected + closer
            return NoteEditPlan(
                range: selection,
                replacement: wrapped,
                selection: NSRange(location: nsLocation + 1, length: selection.length))
        }
        guard selection.length == 0 else { return nil }
        let caret = selection.location
        if let expectedCloser = pairs[typed], caret < units.count {
            let nextChar = String(decoding: [units[caret]], as: UTF16.self)
            if typed == expectedCloser && nextChar == expectedCloser {
                return NoteEditPlan(
                    range: NSRange(location: caret, length: 0),
                    replacement: "",
                    selection: NSRange(location: caret + 1, length: 0))
            }
        }
        if pairs.values.contains(typed), caret < units.count {
            let nextChar = String(decoding: [units[caret]], as: UTF16.self)
            if nextChar == typed {
                return NoteEditPlan(
                    range: NSRange(location: caret, length: 0),
                    replacement: "",
                    selection: NSRange(location: caret + 1, length: 0))
            }
        }
        guard let closer = pairs[typed] else { return nil }
        if caret < units.count {
            let next = units[caret]
            if next != 0x20 && next != 0x09 && next != 0x0A && next != 0x0D
                && next != 0x29 && next != 0x5D
            {
                return nil
            }
        }
        if typed == "\"" && caret > 0 && isWordUnit(units[caret - 1]) {
            return nil
        }
        if typed == "`", caret > 0, units[caret - 1] == NoteMarkdownParser.Unit.backtick {
            return nil
        }
        if typed == "[", caret > 0, units[caret - 1] == 0x5B {
            if caret >= 2, units[caret - 2] == 0x5B {
                return nil
            }
            // Completing `[[` keeps balanced `[[|]]` for wikilinks whether the first `[` auto-paired or not.
            if caret < units.count && units[caret] == 0x5D {
                return NoteEditPlan(
                    range: NSRange(location: caret, length: 0),
                    replacement: "[]",
                    selection: NSRange(location: caret + 1, length: 0))
            }
            return NoteEditPlan(
                range: selection,
                replacement: "[]]",
                selection: NSRange(location: caret + 1, length: 0))
        }
        if typed == "[", isCheckboxPrefixPosition(caret: caret, in: units, markdown: markdown) {
            return nil
        }
        return NoteEditPlan(
            range: selection,
            replacement: typed + closer,
            selection: NSRange(location: caret + 1, length: 0))
    }

    private static func isInsideCodeFence(lineIndex: Int, markdown: NoteMarkdown) -> Bool {
        let line = markdown.lines[lineIndex]
        if line.kind.isFenced { return true }
        guard line.kind == .blank, lineIndex > 0,
            markdown.lines[lineIndex - 1].kind.isFenced,
            let block = markdown.fenceBlocks.first(where: { $0.contains(lineIndex - 1) })
        else { return false }
        return markdown.lines[block.upperBound].kind != .fenceClose
    }

    /// Avoids auto-inserting `]` where the user is likely typing `[ ] ` or `- [ ] ` for a task list.
    private static func isCheckboxPrefixPosition(
        caret: Int, in units: [UInt16], markdown: NoteMarkdown
    ) -> Bool {
        guard let lineIndex = markdown.lineIndex(at: caret) else { return false }
        let line = markdown.lines[lineIndex]
        if line.kind == .bullet {
            return caret == line.contentRange.location
        }
        guard line.kind == .paragraph || line.kind == .blank else { return false }
        return units[line.range.location..<caret].allSatisfy(NoteMarkdownParser.Unit.isSpaceOrTab)
    }

    private static let emptySymmetricPairs: [[UInt16]] = [
        Array("**".utf16),
        Array("~~".utf16),
        Array("==".utf16),
        Array("_".utf16)
    ]

    public static func planBackspace(selection: NSRange, in units: [UInt16]) -> NoteEditPlan? {
        guard selection.length == 0, selection.location > 0, selection.location < units.count else {
            return nil
        }
        let prev = String(decoding: [units[selection.location - 1]], as: UTF16.self)
        let next = String(decoding: [units[selection.location]], as: UTF16.self)
        if pairs[prev] == next {
            return NoteEditPlan(
                range: NSRange(location: selection.location - 1, length: 2),
                replacement: "",
                selection: NSRange(location: selection.location - 1, length: 0))
        }
        for pair in emptySymmetricPairs {
            let count = pair.count
            let start = selection.location - count
            let end = selection.location + count
            guard start >= 0, end <= units.count else { continue }
            if Array(units[start..<selection.location]) == pair
                && Array(units[selection.location..<end]) == pair
            {
                return NoteEditPlan(
                    range: NSRange(location: start, length: count * 2),
                    replacement: "",
                    selection: NSRange(location: start, length: 0))
            }
        }
        return nil
    }

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        (unit >= 0x30 && unit <= 0x39)
            || (unit >= 0x41 && unit <= 0x5A)
            || (unit >= 0x61 && unit <= 0x7A)
            || unit > 0x7F
    }
}
