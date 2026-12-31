import AppKit
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

extension NSAttributedString.Key {
    /// Set over a whole line so the paragraph TextKit vends carries it at index 0.
    static let noteBlockDecoration = NSAttributedString.Key("szcast.note.blockDecoration")
    /// Target title of an internal `[[wikilink]]` span.
    static let noteWikilink = NSAttributedString.Key("szcast.note.wikilink")
    /// Source line index for code copy actions.
    static let noteCodeBlockStart = NSAttributedString.Key("szcast.note.codeBlockStart")
}

/// What `NoteBlockLayoutFragment` draws for one line; immutable so it can cross to the layout pass.
final class NoteBlockDecoration: NSObject, Sendable {
    enum Shape: Sendable, Equatable, Hashable {
        enum CodeRow: Sendable, Hashable { case top, middle, bottom, single }
        case code(CodeRow, language: String?)
        case quote(depth: Int)
        case rule
        case bullet(level: Int)
        /// The source's own label, such as `3.` or `3)`.
        case ordered(level: Int, label: String)
        case task(level: Int, checked: Bool)
        case image(NSImage, size: CGSize)
        case heading(level: Int)
        case callout(kind: NoteCalloutKind, edge: NoteBandEdge, isHeader: Bool, defaultTitle: String?)
        case table(edge: NoteBandEdge, isHeader: Bool, isDelimiter: Bool, columnCount: Int)
        case frontmatter(edge: NoteBandEdge)
        case mathBlock(edge: NoteBandEdge)
    }

    let shape: Shape
    /// Band, bar, rule, bullet or box.
    let fill: NSColor
    /// Number text or language label; a checkmark is cut out of the box instead.
    let ink: NSColor
    let bodyPointSize: CGFloat
    let isFoldable: Bool
    let isFolded: Bool
    let isCopied: Bool

    init(
        shape: Shape,
        fill: NSColor,
        ink: NSColor,
        bodyPointSize: CGFloat,
        isFoldable: Bool = false,
        isFolded: Bool = false,
        isCopied: Bool = false
    ) {
        self.shape = shape
        self.fill = fill
        self.ink = ink
        self.bodyPointSize = bodyPointSize
        self.isFoldable = isFoldable
        self.isFolded = isFolded
        self.isCopied = isCopied
    }

    /// Value equality, so restyling a line to the same look does not read as a change.
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NoteBlockDecoration else { return false }
        return shape == other.shape && fill == other.fill && ink == other.ink
            && bodyPointSize == other.bodyPointSize && isFoldable == other.isFoldable
            && isFolded == other.isFolded && isCopied == other.isCopied
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(shape)
        hasher.combine(fill)
        hasher.combine(ink)
        hasher.combine(bodyPointSize)
        hasher.combine(isFoldable)
        hasher.combine(isFolded)
        hasher.combine(isCopied)
        return hasher.finalize()
    }
}
