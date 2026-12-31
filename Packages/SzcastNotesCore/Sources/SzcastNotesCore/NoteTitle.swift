import Foundation

/// A note's title is its filename; one the user has not named yet borrows its first line to show.
public enum NoteTitle {
    public static let untitled = "Untitled"

    public static func displayName(_ title: String) -> String {
        guard isUnnamed(title) else { return title }
        return String(localized: "Untitled") + title.dropFirst(untitled.count)
    }

    /// Wide enough that the scanned prefix is covered even where every character is four bytes.
    public static let headByteCount = 4096

    private static let scanLimit = 1024
    private static let displayLimit = 120

    /// True only for the names `create` claims — `Untitled`, `Untitled 2`, … — never a typed one.
    public static func isUnnamed(_ title: String) -> Bool {
        guard title.hasPrefix(untitled) else { return false }
        let suffix = title.dropFirst(untitled.count)
        guard !suffix.isEmpty else { return true }
        let digits = suffix.dropFirst()
        return suffix.hasPrefix(" ") && !digits.isEmpty
            && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The first line carrying visible text, without its Markdown markers and capped to one row.
    public static func firstLine(of source: String) -> String? {
        let head = String(source.prefix(scanLimit))
        let text = head as NSString
        let markdown = NoteMarkdownParser.parse(head)
        for line in markdown.lines {
            let title = visibleText(of: line, in: markdown, text: text)
            guard !title.isEmpty else { continue }
            return String(title.prefix(displayLimit))
        }
        return nil
    }

    /// A line as it reads when rendered, with the setting on or off: syntax never titles a note.
    private static func visibleText(
        of line: NoteMarkdown.Line, in markdown: NoteMarkdown, text: NSString
    ) -> String {
        switch line.kind {
        case .blank, .rule, .fenceOpen, .fenceClose, .frontmatter: return ""
        default: break
        }
        var contentStart = line.contentRange.location
        if case .callout(_, _, true, let titleOffset) = line.kind {
            contentStart = min(titleOffset, NSMaxRange(line.contentRange))
        }
        let contentEnd = NSMaxRange(line.contentRange)
        guard contentStart <= contentEnd, contentEnd <= text.length else { return "" }
        var visible = ""
        var cursor = contentStart
        let markers = markdown.inlines(of: line).flatMap(\.markerRanges)
        for marker in markers.sorted(by: { $0.location < $1.location }) {
            guard marker.location >= cursor, NSMaxRange(marker) <= contentEnd else { continue }
            visible += text.substring(with: NSRange(cursor..<marker.location))
            cursor = NSMaxRange(marker)
        }
        if cursor < contentEnd {
            visible += text.substring(with: NSRange(cursor..<contentEnd))
        }
        return visible.trimmingCharacters(in: .whitespaces)
    }
}
