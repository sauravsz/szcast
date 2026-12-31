import Foundation

/// A note's Markdown as ranged lines; one line is one TextKit paragraph and one restyle unit.
public struct NoteMarkdown: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case blank
            case paragraph
            case heading(level: Int)
            case bullet
            case ordered(number: Int)
            case task(checked: Bool)
            case quote(depth: Int)
            case callout(kind: NoteCalloutKind, edge: NoteBandEdge, isHeader: Bool, titleOffset: Int)
            case rule
            case frontmatter(edge: NoteBandEdge)
            case mathBlock(edge: NoteBandEdge)
            case fenceOpen(language: String?)
            case fenceClose
            case code
            /// A row of a GFM table, which stays literal: no inline spans, no block syntax.
            case table

            public var isList: Bool {
                switch self {
                case .bullet, .ordered, .task: true
                default: false
                }
            }

            public var isFenced: Bool {
                switch self {
                case .fenceOpen, .fenceClose, .code: true
                default: false
                }
            }
        }

        public let kind: Kind
        /// The whole line including its terminator, so ranges tile the source with no gaps.
        public let range: NSRange
        /// The line without leading block syntax and without its terminator.
        public let contentRange: NSRange
        /// Leading indentation plus block marker plus the space after it; nil when there is none.
        public let markerRange: NSRange?
        /// The three characters `[ ]` or `[x]` of a task; nil otherwise.
        public let checkboxRange: NSRange?
        /// List nesting depth from the indent stack, 0 for top level and for non-list lines.
        public let level: Int

        public init(
            kind: Kind,
            range: NSRange,
            contentRange: NSRange,
            markerRange: NSRange?,
            checkboxRange: NSRange?,
            level: Int
        ) {
            self.kind = kind
            self.range = range
            self.contentRange = contentRange
            self.markerRange = markerRange
            self.checkboxRange = checkboxRange
            self.level = level
        }
    }

    public struct Inline: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case strong, emphasis, strongEmphasis, strikethrough, code, highlight, math
            case link(destination: String)
            case wikilink(target: String, alias: String?)
            case autolink
            case image(destination: String, alt: String)
        }

        public let kind: Kind
        public let range: NSRange
        public let contentRange: NSRange
        /// Every syntax run to hide: opening and closing delimiters, and `](url)` for a link.
        public let markerRanges: [NSRange]

        public init(kind: Kind, range: NSRange, contentRange: NSRange, markerRanges: [NSRange]) {
            self.kind = kind
            self.range = range
            self.contentRange = contentRange
            self.markerRanges = markerRanges
        }
    }

    /// The source the lines were parsed from; line shapes alone do not identify a note.
    public let units: [UInt16]
    public let lines: [Line]
    /// Line index ranges of fenced blocks, open line through close line (or last line if unclosed).
    public let fenceBlocks: [ClosedRange<Int>]
    public let tableLines: [Int: NoteTableLineInfo]
    public let quoteBands: [Int: NoteBandEdge]

    public static let empty = NoteMarkdown(
        units: [], lines: [], fenceBlocks: [], tableLines: [:], quoteBands: [:])

    public init(
        units: [UInt16],
        lines: [Line],
        fenceBlocks: [ClosedRange<Int>],
        tableLines: [Int: NoteTableLineInfo] = [:],
        quoteBands: [Int: NoteBandEdge] = [:]
    ) {
        self.units = units
        self.lines = lines
        self.fenceBlocks = fenceBlocks
        self.tableLines = tableLines
        self.quoteBands = quoteBands
    }

    /// Scanned on demand: every consumer wants one line, and storing all of them costs more.
    public func inlines(of line: Line) -> [Inline] {
        switch line.kind {
        case .paragraph, .heading, .quote, .bullet, .ordered, .task:
            return NoteInlineScanner(units: units)
                .inlines(in: line.contentRange.location..<NSMaxRange(line.contentRange))
        case .callout(_, _, let isHeader, let titleOffset):
            let start = isHeader ? min(titleOffset, NSMaxRange(line.contentRange)) : line.contentRange.location
            let end = NSMaxRange(line.contentRange)
            guard start < end else { return [] }
            return NoteInlineScanner(units: units).inlines(in: start..<end)
        default:
            return []
        }
    }

    /// Binary search; the parser's trailing empty line is what a caret at the very end lands on.
    public func lineIndex(at location: Int) -> Int? {
        guard let last = lines.last, 0...NSMaxRange(last.range) ~= location else { return nil }
        var low = 0
        var high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].range.location <= location {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    /// An empty range touches its own line; a range ending at a line start does not reach it.
    public func lineIndexes(intersecting range: NSRange) -> Range<Int> {
        guard let first = lineIndex(at: range.location) else { return 0..<0 }
        guard range.length > 0, let last = lineIndex(at: NSMaxRange(range) - 1) else {
            return first..<(first + 1)
        }
        return first..<(max(first, last) + 1)
    }
}
