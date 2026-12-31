import AppKit
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

@MainActor
final class NoteTextView: NSTextView, InjectableTextView {
    var editorUndoManager: UndoManager?
    weak var editing: NoteTextViewEditing?
    /// True during `mouseDown`'s drag loop; revealing mid-drag would shift text under the pointer.
    private(set) var isDragSelecting = false
    private(set) var isSteppingByCharacter = false

    /// Tracked here because the window still names this view first responder while it resigns.
    private var isFirstResponder = false
    private var keyObservers: [NotificationToken] = []
    private var isHandlingKeyDown = false
    private let completionController = NoteCompletionController()
    private var didWireCompletion = false

    private static let checkboxSlop: CGFloat = 3

    override var undoManager: UndoManager? { editorUndoManager }

    var isFocused: Bool { isFirstResponder && window?.isKeyWindow == true }

    private var rendersMarkdown: Bool { editing?.rendersMarkdown == true }

    /// One undoable replacement that reaches `textDidChange`, so autosave and restyling see it.
    @discardableResult
    func performEdit(_ plan: NoteEditPlan) -> Bool {
        if plan.range.length == 0 && plan.replacement.isEmpty {
            setSelectedRange(plan.selection)
            return true
        }
        breakUndoCoalescing()
        guard let textStorage, shouldChangeText(in: plan.range, replacementString: plan.replacement)
        else { return false }
        textStorage.replaceCharacters(in: plan.range, with: plan.replacement)
        setSelectedRange(plan.selection)
        didChangeText()
        breakUndoCoalescing()
        return true
    }

    func replaceUnchangedSelection(
        with text: String, source: String, range: NSRange
    ) -> Bool {
        guard isEditable, range.length > 0, string == source, selectedRange() == range else {
            return false
        }
        return performEdit(
            NoteEditPlan(
                range: range, replacement: text,
                selection: NSRange(location: range.location + (text as NSString).length, length: 0)))
    }

    func format(_ action: NoteEditAction) {
        perform(action)
    }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    /// The frame never gets shorter than the clip view, so only the layout knows the text's height.
    func textHeight(upTo limit: CGFloat) -> CGFloat {
        guard let textLayoutManager else { return frame.height }
        var height: CGFloat = 0
        // Summed: until the next draw, the lines below an edit keep their old origins.
        textLayoutManager.enumerateTextLayoutFragments(
            from: textLayoutManager.documentRange.location, options: [.ensuresLayout]
        ) { fragment in
            height += fragment.layoutFragmentFrame.height
            return height < limit
        }
        return height + textContainerInset.height * 2
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard textStorage?.length == 0 else { return }
        let bodyFont = NoteMarkdownTypography.body(
            baseSize: editing?.editorFontSize ?? NoteMarkdownTypography.defaultBodySize)
        NSAttributedString(
            string: String(localized: "Start writing…"),
            attributes: [
                .font: bodyFont,
                .foregroundColor: NSColor(Theme.Colors.textTertiary)
            ]
        ).draw(at: textContainerOrigin)
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        if completionController.handleKeyDown(event, hasMarkedText: hasMarkedText()) { return }
        isHandlingKeyDown = true
        defer { isHandlingKeyDown = false }
        super.keyDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        guard !perform(.newline) else { return }
        super.insertNewline(sender)
        refreshCompletions()
    }

    override func deleteBackward(_ sender: Any?) {
        if isHandlingKeyDown, rendersMarkdown, let editing, !hasMarkedText(),
            let pairPlan = NoteAutoPair.planBackspace(
                selection: selectedRange(), in: editing.markdown.units)
        {
            performEdit(pairPlan)
            refreshCompletions()
            return
        }
        guard !perform(.deleteBackward) else {
            refreshCompletions()
            return
        }
        super.deleteBackward(sender)
        refreshCompletions()
    }

    /// The `[] ` input rule; the plan writes the space itself, so the typed one is dropped.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let caret = selectedRange()
        if string as? String == " ", caret.length == 0,
            replacementRange.location == NSNotFound || replacementRange == caret,
            perform(.typedSpace)
        {
            completionController.dismiss()
            return
        }
        if isHandlingKeyDown, rendersMarkdown, !hasMarkedText(),
            let str = string as? String,
            let editing,
            replacementRange.location == NSNotFound || replacementRange == caret,
            let pairPlan = NoteAutoPair.planTyping(
                str, selection: caret, in: editing.markdown.units, markdown: editing.markdown)
        {
            performEdit(pairPlan)
            refreshCompletions()
            return
        }
        super.insertText(string, replacementRange: replacementRange)
        if let str = string as? String, !str.isEmpty,
           let provider = emojiSuggestionProvider,
           provider(self.string, selectedRange().location) != nil {
            complete(nil)
        }
        refreshCompletions()
    }

    static var defaultEmojiSuggestionProvider: ((_ text: String, _ cursor: Int) -> (range: NSRange, suggestions: [String])?)?
    var emojiSuggestionProvider: (
        (_ text: String, _ cursor: Int) -> (range: NSRange, suggestions: [String])?
    )? = NoteTextView.defaultEmojiSuggestionProvider

    override var rangeForUserCompletion: NSRange {
        let cursor = selectedRange().location
        if let provider = emojiSuggestionProvider,
           let match = provider(string, cursor) {
            return match.range
        }
        return super.rangeForUserCompletion
    }

    override func completions(
        forPartialWordRange charRange: NSRange,
        indexOfSelectedItem index: UnsafeMutablePointer<Int>?
    ) -> [String]? {
        let cursor = selectedRange().location
        if let provider = emojiSuggestionProvider,
           let match = provider(string, cursor),
           !match.suggestions.isEmpty {
            index?.pointee = 0
            return match.suggestions
        }
        if let index {
            return super.completions(forPartialWordRange: charRange, indexOfSelectedItem: index)
        }
        var dummy = 0
        return super.completions(forPartialWordRange: charRange, indexOfSelectedItem: &dummy)
    }

    override func moveLeft(_ sender: Any?) {
        steppingByCharacter { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        steppingByCharacter { super.moveRight(sender) }
    }

    override func moveBackward(_ sender: Any?) {
        steppingByCharacter { super.moveBackward(sender) }
    }

    override func moveForward(_ sender: Any?) {
        steppingByCharacter { super.moveForward(sender) }
    }

    private func steppingByCharacter(_ move: () -> Void) {
        isSteppingByCharacter = true
        defer { isSteppingByCharacter = false }
        move()
    }

    override func insertTab(_ sender: Any?) {
        if perform(.indent) { return }
        if navigateTableCell(forward: true) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if perform(.outdent) { return }
        if navigateTableCell(forward: false) { return }
        super.insertBacktab(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.charactersIgnoringModifiers?.lowercased() == "z",
            modifiers == .command || modifiers == [.command, .shift]
        {
            guard !event.isARepeat else { return true }
            breakUndoCoalescing()
            if modifiers == .command {
                editorUndoManager?.undo()
            } else {
                editorUndoManager?.redo()
            }
            return true
        }
        guard rendersMarkdown, let action = Self.chord(for: event) else {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat { perform(action) }
        return true
    }

    override func paste(_ sender: Any?) {
        guard !pasteImage(from: .general) else { return }
        guard !pasteLink(from: .general) else { return }
        super.paste(sender)
    }

    /// Pastes an image from pasteboard into note assets and inserts markdown image tag.
    func pasteImage(from pasteboard: NSPasteboard) -> Bool {
        // 1. Check for file URLs with image extensions
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for fileURL in urls where isImageExtension(fileURL.pathExtension) {
                if let data = try? Data(contentsOf: fileURL) {
                    return insertImage(data: data, originalName: fileURL.lastPathComponent)
                }
            }
        }

        // 2. Check for PNG or TIFF data directly on the pasteboard
        if let pngData = pasteboard.data(forType: .png) {
            return insertImage(data: pngData, originalName: "image.png")
        }
        if let tiffData = pasteboard.data(forType: .tiff),
            let bitmap = NSBitmapImageRep(data: tiffData),
            let pngData = bitmap.representation(using: .png, properties: [:])
        {
            return insertImage(data: pngData, originalName: "image.png")
        }

        return false
    }

    func insertImage(data: Data, originalName: String?) -> Bool {
        guard let notesDirectory = editing?.notesDirectory ?? NoteImageCache.notesDirectory else {
            return false
        }
        guard let result = NoteImageCache.saveAttachment(
            data: data,
            notesDirectory: notesDirectory,
            originalName: originalName
        ) else {
            return false
        }
        let alt = (originalName as NSString?)?.deletingPathExtension ?? "image"
        let markdownTag = "![\(alt)](\(result.relativePath))\n"
        let range = selectedRange()
        let plan = NoteEditPlan(
            range: range,
            replacement: markdownTag,
            selection: NSRange(location: range.location + (markdownTag as NSString).length, length: 0)
        )
        return performEdit(plan)
    }

    private func isImageExtension(_ ext: String) -> Bool {
        let imageExtensions: Set<String> = [
            "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp", "svg"
        ]
        return imageExtensions.contains(ext.lowercased())
    }

    // MARK: - Drag and Drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if hasImageOnPasteboard(sender.draggingPasteboard) {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if pasteImage(from: sender.draggingPasteboard) {
            return true
        }
        return super.performDragOperation(sender)
    }

    private func hasImageOnPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            if urls.contains(where: { isImageExtension($0.pathExtension) }) {
                return true
            }
        }
        return pasteboard.types?.contains(where: { $0 == .png || $0 == .tiff }) == true
    }

    /// Pasting a lone URL over selected text makes a link; anything else pastes as plain text.
    func pasteLink(from pasteboard: NSPasteboard) -> Bool {
        guard let string = pasteboard.string(forType: .string) else { return false }
        return perform(.pasteURL(string))
    }

    @discardableResult
    private func perform(_ action: NoteEditAction) -> Bool {
        guard let editing, editing.rendersMarkdown, !hasMarkedText() else { return false }
        let plan = NoteMarkdownEditing.plan(
            action, source: string, selection: selectedRange(), markdown: editing.markdown)
        guard let plan else { return false }
        performEdit(plan)
        return true
    }

    /// The digit key codes, stated here so a local chord needs no Carbon.
    private enum DigitKey {
        static let zero: UInt16 = 0x1D
        static let one: UInt16 = 0x12
        static let two: UInt16 = 0x13
        static let three: UInt16 = 0x14
        static let seven: UInt16 = 0x1A
        static let eight: UInt16 = 0x1C
        static let nine: UInt16 = 0x19
    }

    /// Digits match by key code, since shifted and optioned digits vary by keyboard layout.
    private static func chord(for event: NSEvent) -> NoteEditAction? {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch modifiers {
        case [.command]:
            switch key {
            case "b": return .toggleInline(.bold)
            case "i": return .toggleInline(.italic)
            case "e": return .toggleInline(.code)
            default: return nil
            }
        case [.command, .shift]:
            if key == "x" { return .toggleInline(.strikethrough) }
            if key == "b" { return .toggleQuote }
            if key == "h" { return .toggleInline(.highlight) }
            if key == "k" { return .toggleLink }
            switch event.keyCode {
            case DigitKey.seven: return .toggleList(.ordered)
            case DigitKey.eight: return .toggleList(.bullet)
            case DigitKey.nine: return .toggleList(.task)
            default: return nil
            }
        case [.command, .option]:
            if key == "c" { return .toggleCodeBlock }
            switch event.keyCode {
            case DigitKey.one: return .setHeading(level: 1)
            case DigitKey.two: return .setHeading(level: 2)
            case DigitKey.three: return .setHeading(level: 3)
            case DigitKey.zero: return .setHeading(level: 0)
            default: return nil
            }
        default:
            return nil
        }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        guard rendersMarkdown else { return super.mouseDown(with: event) }
        let point = containerPoint(for: event)
        if let foldLine = foldChevronLine(atContainerPoint: point),
            editing?.toggleFold(atLine: foldLine) == true
        {
            editing?.requestHeightSync()
            return
        }
        if let copyLine = codeCopyLine(atContainerPoint: point) {
            editing?.copyCodeBlock(startingAtLine: copyLine)
            return
        }
        guard !toggleTask(
            atContainerPoint: point,
            cascade: event.modifierFlags.contains(.command))
        else { return }
        if let target = clickedWikilink(atContainerPoint: point, event: event) {
            editing?.openWikilink(named: target)
            return
        }
        isDragSelecting = true
        super.mouseDown(with: event)
        isDragSelecting = false
        editing?.dragSelectionEnded()
    }

    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard rendersMarkdown else { return }
        let point = containerPoint(for: event)
        if checkboxLine(atContainerPoint: point) != nil
            || foldChevronLine(atContainerPoint: point) != nil
            || codeCopyLine(atContainerPoint: point) != nil
        {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    /// Toggles the task under the point; holding ⌘ cascades the new state to nested child tasks.
    func toggleTask(atContainerPoint point: CGPoint, cascade: Bool = false) -> Bool {
        guard let lineIndex = checkboxLine(atContainerPoint: point) else { return false }
        return perform(cascade ? .toggleTaskWithChildren(lineIndex: lineIndex) : .toggleTask(lineIndex: lineIndex))
    }

    /// The source offset of the link edge a click landed on, when it is within a glyph's outer 30%.
    func linkEdge(ofLinkAt characterIndex: Int, clickedAt point: CGPoint) -> Int? {
        guard let storage = textStorage, characterIndex < storage.length else { return nil }
        var link = NSRange()
        let whole = NSRange(location: 0, length: storage.length)
        guard storage.attribute(.link, at: characterIndex, longestEffectiveRange: &link, in: whole) != nil,
            link.length > 0
        else { return nil }
        let edgeFraction: CGFloat = 0.3
        if let first = glyphFrame(at: link.location), first.minY <= point.y, point.y <= first.maxY,
            point.x <= first.minX + first.width * edgeFraction
        {
            return link.location
        }
        if let last = glyphFrame(at: NSMaxRange(link) - 1), last.minY <= point.y, point.y <= last.maxY,
            point.x >= last.maxX - last.width * edgeFraction
        {
            return NSMaxRange(link)
        }
        return nil
    }

    func containerPoint(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    }

    private func checkboxLine(atContainerPoint point: CGPoint) -> Int? {
        guard let editing, let content = textContentStorage,
            let fragment = textLayoutManager?.textLayoutFragment(for: point) as? NoteBlockLayoutFragment,
            case .task(let level, _) = fragment.decoration.shape
        else { return nil }
        let firstLine = fragment.firstLine
        let box = NoteCheckboxGeometry.rect(
            level: level, firstLineHeight: firstLine.height,
            bodyPointSize: fragment.decoration.bodyPointSize
        ).offsetBy(dx: 0, dy: fragment.layoutFragmentFrame.minY + firstLine.minY)
        guard box.insetBy(dx: -Self.checkboxSlop, dy: -Self.checkboxSlop).contains(point) else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return editing.markdown.lineIndex(at: start)
    }

    private func foldChevronLine(atContainerPoint point: CGPoint) -> Int? {
        guard let editing, let content = textContentStorage,
            let fragment = textLayoutManager?.textLayoutFragment(
                for: CGPoint(x: max(1, point.x), y: point.y)
            ) as? NoteBlockLayoutFragment,
            fragment.decoration.isFoldable
        else { return nil }
        let rect = NoteBlockDrawingHelpers.foldChevronContainerRect(
            fragmentFrame: fragment.layoutFragmentFrame, firstLine: fragment.firstLine)
        guard rect.insetBy(dx: -4, dy: -4).contains(point) else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return editing.markdown.lineIndex(at: start)
    }

    private func codeCopyLine(atContainerPoint point: CGPoint) -> Int? {
        guard let editing, let content = textContentStorage,
            let fragment = textLayoutManager?.textLayoutFragment(for: point) as? NoteBlockLayoutFragment,
            case .code(let row, _) = fragment.decoration.shape,
            row == .top || row == .single
        else { return nil }
        let width = textContainer?.size.width ?? 400
        let rect = NoteBlockDrawingHelpers.copyPillContainerRect(
            fragmentFrame: fragment.layoutFragmentFrame,
            containerWidth: width,
            bodyPointSize: editing.editorFontSize)
        guard rect.insetBy(dx: -4, dy: -4).contains(point) else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return editing.markdown.lineIndex(at: start)
    }

    private func clickedWikilink(atContainerPoint point: CGPoint, event: NSEvent) -> String? {
        guard let storage = textStorage else { return nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let offset = characterIndexForInsertion(at: viewPoint)
        guard offset >= 0, offset < storage.length else { return nil }
        let checkIndex = min(offset, storage.length - 1)
        if let target = storage.attribute(.noteWikilink, at: checkIndex, effectiveRange: nil) as? String,
            let glyph = glyphFrame(at: checkIndex),
            glyph.insetBy(dx: -4, dy: -4).contains(point)
        {
            if event.modifierFlags.contains(.command)
                || linkEdge(ofLinkAt: checkIndex, clickedAt: point) == nil
            {
                return target
            }
        }
        if offset > 0,
            let target = storage.attribute(.noteWikilink, at: offset - 1, effectiveRange: nil) as? String,
            let glyph = glyphFrame(at: offset - 1),
            glyph.insetBy(dx: -4, dy: -4).contains(point)
        {
            if event.modifierFlags.contains(.command)
                || linkEdge(ofLinkAt: offset - 1, clickedAt: point) == nil
            {
                return target
            }
        }
        return nil
    }

    private func navigateTableCell(forward: Bool) -> Bool {
        guard rendersMarkdown, let editing else { return false }
        let markdown = editing.markdown
        let caret = selectedRange()
        guard let lineIdx = markdown.lineIndex(at: caret.location),
            let info = markdown.tableLines[lineIdx]
        else { return false }
        let nonDelimRows = markdown.lines.indices.filter {
            markdown.lines[$0].kind == .table && markdown.tableLines[$0]?.isDelimiter != true
        }
        var currentCol = info.cellRanges.firstIndex {
            caret.location >= $0.location && caret.location <= NSMaxRange($0)
        }
        if currentCol == nil {
            currentCol = info.cellRanges.firstIndex { caret.location < $0.location } ?? 0
        }
        if forward {
            if let col = currentCol, col + 1 < info.cellRanges.count {
                let target = info.cellRanges[col + 1]
                setSelectedRange(NSRange(location: target.location, length: 0))
                return true
            }
            if let pos = nonDelimRows.firstIndex(of: lineIdx), pos + 1 < nonDelimRows.count {
                let nextRow = nonDelimRows[pos + 1]
                if let target = markdown.tableLines[nextRow]?.cellRanges.first {
                    setSelectedRange(NSRange(location: target.location, length: 0))
                    return true
                }
            }
            let lastLine = markdown.lines[lineIdx]
            let cols = max(1, info.columnMaxChars.count)
            let emptyRow = "\n|" + String(repeating: "  |", count: cols)
            let insertAt = NSMaxRange(lastLine.contentRange)
            return performEdit(
                NoteEditPlan(
                    range: NSRange(location: insertAt, length: 0),
                    replacement: emptyRow,
                    selection: NSRange(location: insertAt + 2, length: 0)))
        } else {
            if let col = currentCol, col > 0 {
                let target = info.cellRanges[col - 1]
                setSelectedRange(NSRange(location: target.location, length: 0))
                return true
            }
            if let pos = nonDelimRows.firstIndex(of: lineIdx), pos > 0 {
                let prevRow = nonDelimRows[pos - 1]
                if let target = markdown.tableLines[prevRow]?.cellRanges.last {
                    setSelectedRange(NSRange(location: target.location, length: 0))
                    return true
                }
            }
            return false
        }
    }

    private func ensureCompletionConfigured() {
        guard !didWireCompletion else { return }
        didWireCompletion = true
        completionController.onSelect = { [weak self] option, range in
            guard let self else { return }
            let plan: NoteEditPlan
            switch option.action {
            case .slash(let cmd):
                plan = cmd.planReplacing(range)
            case .wikilink(let title):
                let replacement = "[[\(title)]]"
                plan = NoteEditPlan(
                    range: range,
                    replacement: replacement,
                    selection: NSRange(location: range.location + replacement.utf16.count, length: 0))
            }
            self.performEdit(plan)
            self.editing?.requestHeightSync()
        }
    }

    func refreshCompletions() {
        guard rendersMarkdown, let editing else {
            completionController.dismiss()
            return
        }
        ensureCompletionConfigured()
        completionController.refresh(in: self, availableNoteTitles: editing.availableNoteTitles)
    }

    func syncVisibleCompletions() {
        guard completionController.isVisible else { return }
        refreshCompletions()
    }

    var isCompletionVisible: Bool { completionController.isVisible }

    func dismissCompletions() {
        completionController.dismiss()
    }

    private func glyphFrame(at characterIndex: Int) -> CGRect? {
        guard let layout = textLayoutManager, let content = textContentStorage,
            let start = content.location(content.documentRange.location, offsetBy: characterIndex),
            let end = content.location(start, offsetBy: 1),
            let range = NSTextRange(location: start, end: end)
        else { return nil }
        var frame: CGRect?
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, segment, _, _ in
            frame = segment
            return false
        }
        return frame
    }

    // MARK: - Focus and appearance

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        isFirstResponder = true
        editing?.focusChanged()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        isFirstResponder = false
        completionController.dismiss()
        editing?.focusChanged()
        return true
    }

    /// The panel keeps its first responder while another app is active, so key state is focus too.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers = []
        completionController.dismiss()
        guard let window else { return }
        let center = NotificationCenter.default
        let focusNames: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification
        ]
        let dismissNames: [Notification.Name] = [
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification
        ]
        keyObservers = focusNames.map { name in
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == NSWindow.didResignKeyNotification { self.completionController.dismiss() }
                    self.editing?.focusChanged()
                }
            }
            return NotificationToken(token, center: center)
        } + dismissNames.map { name in
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.completionController.dismiss() }
            }
            return NotificationToken(token, center: center)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        editing?.appearanceChanged()
    }
}
