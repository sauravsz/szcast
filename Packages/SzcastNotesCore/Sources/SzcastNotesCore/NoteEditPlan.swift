import Foundation

/// One replacement and where the selection lands afterwards, both in source coordinates.
public struct NoteEditPlan: Sendable, Equatable {
    public let range: NSRange
    public let replacement: String
    /// Expressed against the source after the replacement.
    public let selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }
}
