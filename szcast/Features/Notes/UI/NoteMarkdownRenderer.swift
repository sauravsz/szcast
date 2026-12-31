import AppKit
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

/// Keeps a note's parse and reveal state in step with its text view, restyling only what changed.
@MainActor
final class NoteMarkdownRenderer: NSObject, @MainActor NSTextStorageDelegate {
    private(set) var markdown = NoteMarkdown.empty
    private(set) var revealed = IndexSet()
    /// The Render Markdown setting; flipping it takes effect on the next `reset()`.
    var isEnabled: Bool
    var fontSize: CGFloat = NoteMarkdownTypography.defaultBodySize
    var noteID = NoteID(rawValue: "")
    var foldState = NoteFoldState()
    weak var textView: NoteTextView? {
        didSet { textView?.textStorage?.delegate = self }
    }

    /// The edit not yet parsed, as the range it covered in `markdown` and the one it covers now.
    private var pendingEdit: (old: NSRange, new: NSRange)?
    private var isStyling = false
    private var copiedCodeLines: Set<Int> = []

    init(isEnabled: Bool) {
        self.isEnabled = isEnabled
        super.init()
    }

    /// A full parse and restyle, after an install, a setting flip or an appearance change.
    func reset() {
        guard let textView, let storage = textView.textStorage else { return }
        NoteMarkdownStyler.invalidateColors()
        pendingEdit = nil
        guard isEnabled else {
            markdown = .empty
            revealed = []
            restyle(NSRange(location: 0, length: storage.length)) {
                storage.setAttributes(NoteMarkdownStyler.literal(baseSize: fontSize), range: $0)
            }
            textView.font = NoteMarkdownTypography.body(baseSize: fontSize)
            textView.typingAttributes = NoteMarkdownStyler.literal(baseSize: fontSize)
            return
        }
        markdown = NoteMarkdownParser.parse(units: Self.units(of: storage))
        revealed = nextRevealed()
        apply(IndexSet(integersIn: markdown.lines.indices))
        textView.typingAttributes = currentTypingAttributes()
    }

    func setFontSize(_ size: CGFloat) {
        let clamped = NoteMarkdownTypography.clamped(size)
        guard abs(clamped - fontSize) > 0.01 else { return }
        fontSize = clamped
        reset()
    }

    func toggleFold(at lineIndex: Int) -> Bool {
        guard foldState.toggle(lineIndex: lineIndex, noteID: noteID, in: markdown) else { return false }
        var linesToRefresh = IndexSet(integer: lineIndex)
        if let folded = foldState.foldableRange(startingAt: lineIndex, in: markdown) {
            linesToRefresh.insert(integersIn: folded)
        }
        apply(linesToRefresh)
        return true
    }

    func unfoldAll() {
        let hidden = foldState.hiddenLines(for: noteID, in: markdown)
        foldState.unfoldAll(for: noteID)
        if !hidden.isEmpty { reset() }
    }

    func flashCopiedCode(startingAt lineIndex: Int) {
        copiedCodeLines.insert(lineIndex)
        apply(IndexSet(integer: lineIndex))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard let self, self.copiedCodeLines.remove(lineIndex) != nil else { return }
            self.apply(IndexSet(integer: lineIndex))
        }
    }

    func sourceDidChange() {
        syncSource()
        selectionDidChange()
    }

    func selectionDidChange() {
        guard isEnabled, !isStyling, let textView else { return }
        syncSource()
        guard !textView.isDragSelecting else { return }
        let next = nextRevealed()
        var changed = revealed.symmetricDifference(next)
        for index in next where markdown.lines.indices.contains(index) {
            let line = markdown.lines[index]
            if line.kind == .table || !markdown.inlines(of: line).isEmpty {
                changed.insert(index)
            }
        }
        revealed = next
        if !changed.isEmpty { apply(changed) }
        textView.typingAttributes = currentTypingAttributes()
    }

    func currentTypingAttributes() -> NoteMarkdownStyler.Attributes {
        guard isEnabled, let textView else { return NoteMarkdownStyler.literal(baseSize: fontSize) }
        return NoteMarkdownStyler.typingAttributes(
            at: textView.selectedRange(), in: markdown, baseSize: fontSize)
    }

    /// Left alone mid-edit: a pending edit means the parse no longer matches the text.
    func restingCaret(_ proposed: NSRange, from previous: NSRange) -> NSRange {
        guard isEnabled, pendingEdit == nil, proposed.length == 0 else { return proposed }
        let location = NoteRevealPolicy.restingCaret(
            proposed.location, from: previous.location,
            steppingByCharacter: textView?.isSteppingByCharacter == true, markdown: markdown,
            revealed: revealed)
        return NSRange(location: location, length: 0)
    }

    /// The parse of the source as it is right now, for edit plans that must not act on a stale one.
    func syncedMarkdown() -> NoteMarkdown {
        syncSource()
        return markdown
    }

    // MARK: - Edits

    /// Undo and marked text change storage without `textDidChange`, so every callback checks here.
    private func syncSource() {
        guard isEnabled, !isStyling, let edit = pendingEdit, let storage = textView?.textStorage
        else { return }
        pendingEdit = nil
        let old = markdown
        markdown = NoteMarkdownParser.parse(units: Self.units(of: storage))

        let oldLines = old.lineIndexes(intersecting: edit.old)
        let newLines = markdown.lineIndexes(intersecting: edit.new)
        revealed = NoteRevealPolicy.shifted(revealed, editedOldLines: oldLines, editedNewLines: newLines)
        foldState.shift(
            noteID: noteID, oldRange: edit.old, delta: edit.new.length - edit.old.length)
        apply(restyleScope(old: old, oldLines: oldLines, newLines: newLines))
    }

    /// The edited lines and one on each side, widened over later lines whose kind or depth changed.
    private func restyleScope(old: NoteMarkdown, oldLines: Range<Int>, newLines: Range<Int>) -> IndexSet {
        let lines = markdown.lines
        guard !lines.isEmpty else { return [] }
        let lower = max(0, newLines.lowerBound - 1)
        let upper = min(lines.count, max(newLines.upperBound, newLines.lowerBound + 1) + 1)
        var scope = IndexSet(integersIn: lower..<upper)
        let delta = newLines.count - oldLines.count

        let shiftedBlocks = old.fenceBlocks.map { block -> ClosedRange<Int> in
            guard block.lowerBound >= oldLines.upperBound else { return block }
            return (block.lowerBound + delta)...(block.upperBound + delta)
        }
        if shiftedBlocks != markdown.fenceBlocks {
            scope.insert(integersIn: lower..<lines.count)
            return scope
        }

        var index = upper
        while index < lines.count {
            let oldIndex = index - delta
            let unchanged =
                old.lines.indices.contains(oldIndex) && old.lines[oldIndex].kind == lines[index].kind
                && old.lines[oldIndex].level == lines[index].level
            if !unchanged {
                scope.insert(index)
            } else if !(lines[index].kind.isList || lines[index].kind == .blank) {
                break
            }
            index += 1
        }
        return scope
    }

    /// Storage reports every mutation here, undo and marked text included; styling never does.
    func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing edited: NSTextStorageEditActions,
        range: NSRange, changeInLength delta: Int
    ) {
        guard edited.contains(.editedCharacters) else { return }
        let before = NSRange(location: range.location, length: range.length - delta)
        guard let pending = pendingEdit else {
            pendingEdit = (old: before, new: range)
            return
        }
        let lower = min(pending.old.location, before.location)
        let upper = max(NSMaxRange(pending.new), NSMaxRange(before))
        let shift = pending.new.length - pending.old.length
        pendingEdit = (old: NSRange(lower..<(upper - shift)), new: NSRange(lower..<(upper + delta)))
    }

    private static func units(of storage: NSTextStorage) -> [UInt16] {
        let string = storage.mutableString
        return [UInt16](unsafeUninitializedCapacity: string.length) { buffer, count in
            if let base = buffer.baseAddress {
                string.getCharacters(base, range: NSRange(location: 0, length: string.length))
            }
            count = string.length
        }
    }

    // MARK: - Styling

    private func nextRevealed() -> IndexSet {
        guard let textView else { return [] }
        return NoteRevealPolicy.revealedLines(
            selection: textView.selectedRange(), markdown: markdown, isFocused: textView.isFocused)
    }

    private func apply(_ indexes: IndexSet) {
        guard let textView, let text = textView.textStorage?.mutableString else { return }
        let expanded = expandedScope(indexes)
        let hidden = foldState.hiddenLines(for: noteID, in: markdown)
        let selection = textView.selectedRange()
        let isFocused = textView.isFocused
        let codeTokensByBlock = syntaxTokens(for: expanded, text: text)

        for range in expanded.rangeView where range.lowerBound < markdown.lines.count {
            let lines = range.clamped(to: markdown.lines.indices)
            let span = NSUnionRange(
                markdown.lines[lines.lowerBound].range, markdown.lines[lines.upperBound - 1].range)
            restyle(span) { _ in
                for index in lines {
                    let blockTokens = fenceBlockIndex(containing: index).flatMap { codeTokensByBlock[$0] } ?? []
                    let context = NoteMarkdownStyler.RenderContext(
                        baseFontSize: fontSize,
                        selection: selection,
                        isFocused: isFocused,
                        foldState: foldState,
                        noteID: noteID,
                        isFoldedLine: hidden.contains(index),
                        codeTokens: blockTokens,
                        copiedCodeLines: copiedCodeLines)
                    let style = NoteMarkdownStyler.style(
                        at: index, in: markdown, text: text,
                        isRevealed: revealed.contains(index), context: context)
                    textView.textStorage?.setAttributes(style.base, range: markdown.lines[index].range)
                    for run in style.runs {
                        textView.textStorage?.addAttributes(run.attributes, range: run.range)
                    }
                }
            }
        }
    }

    private func expandedScope(_ indexes: IndexSet) -> IndexSet {
        var scope = indexes
        for index in indexes where markdown.lines.indices.contains(index) {
            if let block = fenceBlock(containing: index) {
                scope.insert(integersIn: block)
            } else if markdown.lines[index].kind == .table {
                var row = index
                while row > 0 && markdown.lines[row - 1].kind == .table { row -= 1 }
                while row < markdown.lines.count && markdown.lines[row].kind == .table {
                    scope.insert(row)
                    row += 1
                }
            }
        }
        return scope
    }

    private func fenceBlock(containing lineIndex: Int) -> ClosedRange<Int>? {
        markdown.fenceBlocks.first { $0.contains(lineIndex) }
    }

    private func fenceBlockIndex(containing lineIndex: Int) -> Int? {
        markdown.fenceBlocks.firstIndex { $0.contains(lineIndex) }
    }

    private func syntaxTokens(
        for scope: IndexSet, text: NSString
    ) -> [Int: [(range: NSRange, kind: SyntaxKind)]] {
        var result: [Int: [(range: NSRange, kind: SyntaxKind)]] = [:]
        for (blockIdx, block) in markdown.fenceBlocks.enumerated()
        where scope.contains(where: { block.contains($0) }) {
            let openLine = markdown.lines[block.lowerBound]
            guard case .fenceOpen(let lang) = openLine.kind,
                block.upperBound > block.lowerBound + 1
            else { continue }
            let codeStart = markdown.lines[block.lowerBound + 1].range.location
            let lastCodeIdx =
                markdown.lines[block.upperBound].kind == .fenceClose
                ? block.upperBound - 1 : block.upperBound
            guard lastCodeIdx > block.lowerBound else { continue }
            let codeEnd = NSMaxRange(markdown.lines[lastCodeIdx].contentRange)
            let codeLen = max(0, codeEnd - codeStart)
            guard codeLen > 0, codeLen <= 32_768 else { continue }
            let body = text.substring(with: NSRange(location: codeStart, length: codeLen))
            let tokens = SyntaxHighlighter.tokens(in: body, language: lang).map {
                (
                    range: NSRange(location: codeStart + $0.range.location, length: $0.range.length),
                    kind: $0.kind
                )
            }
            result[blockIdx] = tokens
        }
        return result
    }

    /// Attribute writes skip `shouldChangeText`, which is what keeps styling off the undo stack.
    private func restyle(_ range: NSRange, _ write: (NSRange) -> Void) {
        guard let textView, let storage = textView.textStorage else { return }
        let range = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard range.length > 0 else { return }
        isStyling = true
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            storage.beginEditing()
            write(range)
            storage.endEditing()
        }
        isStyling = false
        invalidateLayout(range)
    }

    /// Without this, a paragraph keeps the fragment it was vended before its decoration changed.
    private func invalidateLayout(_ range: NSRange) {
        guard let textView, let content = textView.textContentStorage,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            let textRange = NSTextRange(location: start, end: end)
        else { return }
        textView.textLayoutManager?.invalidateLayout(for: textRange)
    }
}

/// In-memory cache and resolver for note inline images.
@MainActor
enum NoteImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private static var missingDestinations: Set<String> = []
    static var notesDirectory: URL? {
        didSet {
            clear()
        }
    }

    /// Resolves an image destination (relative or absolute) to an `NSImage`, caching the result.
    static func image(for destination: String) -> NSImage? {
        let cleaned = cleanDestination(destination)
        guard !cleaned.isEmpty else { return nil }
        let key = cleaned as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        if missingDestinations.contains(cleaned) {
            return nil
        }
        let url: URL?
        if cleaned.hasPrefix("file://") {
            url = URL(string: cleaned)
        } else if cleaned.hasPrefix("/") {
            url = URL(fileURLWithPath: cleaned)
        } else if let notesDir = notesDirectory {
            url = notesDir.appendingPathComponent(cleaned)
        } else {
            url = nil
        }
        guard let url, FileManager.default.fileExists(atPath: url.path),
            let image = NSImage(contentsOf: url)
        else {
            if missingDestinations.count < 256 {
                missingDestinations.insert(cleaned)
            }
            return nil
        }
        cache.setObject(image, forKey: key, cost: pixelCost(of: image))
        return image
    }

    private static func cleanDestination(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = result.firstIndex(of: "#") {
            result = String(result[..<hash])
        }
        if let query = result.firstIndex(of: "?") {
            result = String(result[..<query])
        }
        return result.removingPercentEncoding ?? result
    }

    private static func pixelCost(of image: NSImage) -> Int {
        let repBytes = image.representations.reduce(0) { sum, rep in
            if let bitmap = rep as? NSBitmapImageRep {
                return sum + max(0, bitmap.bytesPerRow * bitmap.pixelsHigh)
            }
            return sum
        }
        if repBytes > 0 { return repBytes }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cg.bytesPerRow * cg.height)
        }
        return max(1, Int(image.size.width * image.size.height * 4))
    }

    /// Saves image data into `<notesDirectory>/assets/` and caches the loaded image.
    static func saveAttachment(
        data: Data,
        notesDirectory: URL,
        originalName: String? = nil,
        preferredExtension: String = "png"
    ) -> (relativePath: String, url: URL)? {
        let assetsDir = notesDirectory.appendingPathComponent("assets", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let ext = (originalName as NSString?)?.pathExtension.lowercased()
            let finalExt = (ext != nil && !ext!.isEmpty) ? ext! : preferredExtension
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
            let timeString = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let shortID = String(UUID().uuidString.prefix(8)).lowercased()
            let filename = "image-\(timeString)-\(shortID).\(finalExt)"
            let destination = assetsDir.appendingPathComponent(filename)
            try data.write(to: destination, options: .atomic)
            let relativePath = "assets/\(filename)"
            missingDestinations.remove(relativePath)
            missingDestinations.remove(destination.path)
            if let img = NSImage(data: data) {
                cache.setObject(img, forKey: relativePath as NSString, cost: pixelCost(of: img))
            }
            return (relativePath, destination)
        } catch {
            return nil
        }
    }

    /// Evicts all cached images.
    static func clear() {
        cache.removeAllObjects()
        missingDestinations.removeAll()
    }
}
