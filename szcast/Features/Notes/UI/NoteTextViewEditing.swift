import Foundation
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

@MainActor
protocol NoteTextViewEditing: AnyObject {
    var rendersMarkdown: Bool { get }
    var editorFontSize: CGFloat { get }
    var markdown: NoteMarkdown { get }
    var notesDirectory: URL? { get }
    var availableNoteTitles: [String] { get }
    func focusChanged()
    func appearanceChanged()
    func dragSelectionEnded()
    func toggleFold(atLine index: Int) -> Bool
    func copyCodeBlock(startingAtLine index: Int)
    func openWikilink(named title: String)
    func requestHeightSync()
}

extension NoteTextViewEditing {
    var editorFontSize: CGFloat { NoteMarkdownTypography.defaultBodySize }
    var availableNoteTitles: [String] { [] }
    func toggleFold(atLine index: Int) -> Bool { false }
    func copyCodeBlock(startingAtLine index: Int) {}
    func openWikilink(named title: String) {}
    func requestHeightSync() {}
}
