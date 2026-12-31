import Foundation

/// The formatting a selection already carries; each flag means that toggle would remove it.
public struct NoteFormatting: Sendable, Equatable {
    /// 1 to 6 when every heading-able line is that heading, 0 when every one is a paragraph.
    public var headingLevel: Int?
    public var inlineStyles: Set<NoteEditAction.InlineStyle>
    public var isLink: Bool
    public var isCodeBlock: Bool
    public var isQuote: Bool
    public var list: NoteEditAction.ListStyle?

    public init(
        headingLevel: Int?,
        inlineStyles: Set<NoteEditAction.InlineStyle>,
        isLink: Bool,
        isCodeBlock: Bool,
        isQuote: Bool,
        list: NoteEditAction.ListStyle?
    ) {
        self.headingLevel = headingLevel
        self.inlineStyles = inlineStyles
        self.isLink = isLink
        self.isCodeBlock = isCodeBlock
        self.isQuote = isQuote
        self.list = list
    }

    public static let plain = NoteFormatting(
        headingLevel: nil, inlineStyles: [], isLink: false, isCodeBlock: false, isQuote: false, list: nil)
}
