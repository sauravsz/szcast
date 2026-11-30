import Foundation

/// What the composer may do with a pasted file. Pure, so a harness pins it rather than a chat.
enum AIAttachmentPolicy {
    /// The verdict: how a file goes out, or that it cannot.
    enum Kind: Equatable, Sendable {
        case image
        case pdf
        case text
        case wordDocument
        case epub
    }

    static let pdfMIMEType = "application/pdf"
    static let selectionMIMEType = "text/x-szcast-selection"

    /// `newlines` is not a subset of `controlCharacters`: U+2028 would slip a forged header past.
    private static let unsafeInName = CharacterSet.controlCharacters.union(.newlines)

    /// Extensions, not `UTType`: installed apps declare types, so conformance differs per Mac.
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"
    ]

    private static let wordExtensions: Set<String> = [
        "docx", "doc", "rtf", "rtfd"
    ]

    private static let epubExtensions: Set<String> = [
        "epub"
    ]

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "jsonl", "yaml", "yml", "toml", "ini",
        "xml", "html", "css", "js", "jsx", "ts", "tsx", "swift", "m", "mm", "h", "c", "cc",
        "cpp", "hpp", "rs", "go", "rb", "py", "php", "java", "kt", "sh", "zsh", "bash", "sql",
        "log", "conf", "plist", "patch", "diff"
    ]

    /// Nil for anything szcast will not attach, which the composer refuses by name.
    static func kind(forFileName name: String) -> Kind? {
        let ext = (name as NSString).pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        if ext == "pdf" { return .pdf }
        if wordExtensions.contains(ext) { return .wordDocument }
        if epubExtensions.contains(ext) { return .epub }
        if textExtensions.contains(ext) { return .text }
        return nil
    }

    /// Only the PDF spelling reaches a transport; an inlined file's fence hint is its extension.
    static func mimeType(forFileName name: String) -> String {
        (name as NSString).pathExtension.lowercased() == "pdf" ? pdfMIMEType : "text/plain"
    }

    /// A fence long enough that a Markdown file holding its own fence cannot escape.
    static func prompt(text: String, documents: [AIDocument]) -> String {
        let inlined = documents.compactMap(block).joined(separator: "\n\n")
        guard !inlined.isEmpty else { return text }
        return text.isEmpty ? inlined : inlined + "\n\n" + text
    }

    /// Formats only selected-text attachments inline so follow-up turns retain selection context.
    static func selectionPrompt(text: String, documents: [AIDocument]) -> String {
        prompt(text: text, documents: documents.filter { $0.mimeType == selectionMIMEType })
    }

    /// Bounds captured selection text within `maxBytes` on a scalar boundary while preserving formatting.
    static func boundedSelection(
        _ raw: String, maxBytes: Int = AIAttachmentBudget.maxInlinedTextBytes
    ) -> String? {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard raw.utf8.count > maxBytes else { return raw }
        let suffix = "\n… [truncated]"
        let budget = max(0, maxBytes - suffix.utf8.count)
        var byteCount = 0
        var endIndex = raw.startIndex
        for idx in raw.indices {
            let charBytes = raw[idx].utf8.count
            guard byteCount + charBytes <= budget else { break }
            byteCount += charBytes
            endIndex = raw.index(after: idx)
        }
        return String(raw[..<endIndex]) + suffix
    }

    private static func block(for document: AIDocument) -> String? {
        guard document.mimeType != pdfMIMEType,
            let contents = String(data: document.data, encoding: .utf8)
        else { return nil }
        let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: contents) + 1))
        if document.mimeType == selectionMIMEType {
            let cleanName = sanitized(name: document.name)
            let sourceName = cleanName.hasPrefix("Selected Text · ")
                ? String(cleanName.dropFirst("Selected Text · ".count))
                : cleanName
            let header = sourceName.isEmpty || sourceName == "Selected Text"
                ? "Selected text:"
                : "Selected text (from \(sourceName)):"
            return """
                \(header)
                \(fence)
                \(contents)
                \(fence)
                """
        }
        let hint = (document.name as NSString).pathExtension.lowercased()
        return """
            Attached file: \(sanitized(name: document.name))
            \(fence)\(hint)
            \(contents)
            \(fence)
            """
    }

    /// A file named `a\nAttached file: passwd` must not be able to forge a second header.
    static func sanitized(name: String) -> String {
        let cleaned = name.unicodeScalars
            .filter { !Self.unsafeInName.contains($0) }
        return String(String.UnicodeScalarView(cleaned)).prefix(64).description
    }

    private static func longestBacktickRun(in text: String) -> Int {
        var longest = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }
}
