import Foundation

public enum NoteEditAction: Sendable, Equatable {
    public enum InlineStyle: Sendable, CaseIterable { case bold, italic, strikethrough, code, highlight }
    public enum ListStyle: Sendable { case bullet, ordered, task }

    case newline
    case deleteBackward
    case indent
    case outdent
    case toggleInline(InlineStyle)
    case toggleLink
    /// Level 0 turns the line back into a plain paragraph.
    case setHeading(level: Int)
    case toggleList(ListStyle)
    case toggleCodeBlock
    case toggleQuote
    case insertCallout(NoteCalloutKind)
    case insertTable
    case insertMathBlock
    case insertDivider
    case toggleTask(lineIndex: Int)
    case toggleTaskWithChildren(lineIndex: Int)
    /// The `[] ` input rule.
    case typedSpace
    case pasteURL(String)
}
