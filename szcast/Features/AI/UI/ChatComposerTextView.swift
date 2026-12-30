import AppKit
import SwiftUI

/// The window's composer field: Return sends, ⇧↩ and ⌥↩ break the line, and it grows to a cap.
struct ChatComposerTextView: NSViewRepresentable {
    @Binding var text: String
    /// A new value pulls focus into the field: a switched chat is one you are about to type into.
    let focusKey: UUID
    let maximumTextHeight: CGFloat
    let handle: ComposerTextViewHandle
    @Binding var isFileDragTargeted: Bool
    let onDropFiles: ([URL]) -> Void
    let onInvalidate: (ComposerTextView) -> Void
    let onSubmit: () -> Void

    var typography: ChatTypography = ChatTypography()

    private var font: NSFont { typography.bodyFont() }

    static func lineHeight(for typography: ChatTypography = ChatTypography()) -> CGFloat {
        let f = typography.bodyFont()
        return (f.ascender - f.descender + f.leading).rounded(.up)
    }

    static func maximumHeight(in availableHeight: CGFloat, typography: ChatTypography = ChatTypography()) -> CGFloat {
        let lh = lineHeight(for: typography)
        let lines = (availableHeight * Theme.Size.aiChatComposerHeightFraction / lh).rounded(.down)
        return max(1, min(Theme.Size.aiChatComposerMaxLines, lines)) * lh
    }

    static func textHeight(
        _ text: String, width: CGFloat, maximumHeight: CGFloat, typography: ChatTypography = ChatTypography()
    ) -> CGFloat {
        let f = typography.bodyFont()
        let lh = lineHeight(for: typography)
        let measured = (text.hasSuffix("\n") ? text + " " : text) as NSString
        let height = measured.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: f]
        ).height.rounded(.up)
        return min(max(lh, height), maximumHeight)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onInvalidate: onInvalidate, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ComposerTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let textView = scroll.documentView as? ComposerTextView else { return scroll }
        handle.textView = textView
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = font
        textView.textColor = .labelColor
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.string = text
        textView.setAccessibilityLabel(String(localized: "Message"))
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? ComposerTextView else { return }
        if context.coordinator.focusedKey != focusKey { onInvalidate(textView) }
        context.coordinator.text = $text
        context.coordinator.onInvalidate = onInvalidate
        context.coordinator.onSubmit = onSubmit
        textView.onDropFiles = onDropFiles
        textView.onFileDragTargeted = { [$isFileDragTargeted] in $isFileDragTargeted.wrappedValue = $0 }
        // Only an outside write lands here; echoing the view's own text back would reset the caret.
        if !textView.hasMarkedText(), textView.string != text { textView.string = text }
        if textView.font != font { textView.font = font }
        guard context.coordinator.focusedKey != focusKey else { return }
        context.coordinator.focusedKey = focusKey
        // Next turn: on first mount the view has no window to become first responder of yet.
        Task { @MainActor [weak textView] in
            guard let textView else { return }
            textView.window?.makeFirstResponder(textView)
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let textView = scroll.documentView as? ComposerTextView else { return }
        coordinator.onInvalidate(textView)
        textView.isEditable = false
        textView.delegate = nil
        textView.onDropFiles = nil
        textView.onFileDragTargeted = nil
    }

    /// Measured from the text rather than the text view, whose width lags the proposal by a pass.
    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: NSScrollView, context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return CGSize(
            width: width,
            height: Self.textHeight(text, width: width, maximumHeight: maximumTextHeight))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var onInvalidate: (ComposerTextView) -> Void
        var onSubmit: () -> Void
        var focusedKey: UUID?

        init(
            text: Binding<String>, onInvalidate: @escaping (ComposerTextView) -> Void,
            onSubmit: @escaping () -> Void
        ) {
            self.text = text
            self.onInvalidate = onInvalidate
            self.onSubmit = onSubmit
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView,
                !textView.hasMarkedText()
            else { return }
            text.wrappedValue = textView.string
        }

        /// Never called mid-composition, so Return confirming an input method's text stays its own.
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                onSubmit()
            }
            return true
        }
    }
}

/// szcast's own editor, so dictation, snippets and Quick Actions write into it in process.
final class ComposerTextView: NSTextView, InjectableTextView {
    var onDropFiles: (([URL]) -> Void)?
    var onFileDragTargeted: ((Bool) -> Void)?

    /// A dropped file attaches, as on the rest of the pane, instead of the text view typing its path.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard carriesFiles(sender) else { return super.draggingEntered(sender) }
        onFileDragTargeted?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        carriesFiles(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onFileDragTargeted?(false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = PasteboardFiles.urls(on: sender.draggingPasteboard)
        guard !files.isEmpty, let onDropFiles else { return super.performDragOperation(sender) }
        onFileDragTargeted?(false)
        onDropFiles(files)
        return true
    }

    private func carriesFiles(_ sender: any NSDraggingInfo) -> Bool {
        onDropFiles != nil
            && sender.draggingPasteboard.canReadObject(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    static var defaultEmojiSuggestionProvider: ((_ text: String, _ cursor: Int) -> (range: NSRange, suggestions: [String])?)?
    var emojiSuggestionProvider: ((_ text: String, _ cursor: Int) -> (range: NSRange, suggestions: [String])?)? =
        ComposerTextView.defaultEmojiSuggestionProvider

    static var defaultMentionSuggestionProvider: ((_ text: String, _ cursor: Int) -> (range: NSRange, suggestions: [String])?)?
    var mentionSuggestionProvider: ((_ text: String, _ cursor: Int) -> (range: NSRange, suggestions: [String])?)? =
        ComposerTextView.defaultMentionSuggestionProvider

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        guard let str = string as? String, !str.isEmpty else { return }
        let cursor = selectedRange().location
        if let mentionProvider = mentionSuggestionProvider,
           mentionProvider(self.string, cursor) != nil {
            complete(nil)
            return
        }
        if let emojiProvider = emojiSuggestionProvider,
           emojiProvider(self.string, cursor) != nil {
            complete(nil)
        }
    }

    override var rangeForUserCompletion: NSRange {
        let cursor = selectedRange().location
        if let mentionProvider = mentionSuggestionProvider,
           let match = mentionProvider(string, cursor) {
            return match.range
        }
        if let provider = emojiSuggestionProvider,
           let match = provider(string, cursor) {
            return match.range
        }
        return super.rangeForUserCompletion
    }

    override func completions(
        forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>?
    ) -> [String]? {
        let cursor = selectedRange().location
        if let mentionProvider = mentionSuggestionProvider,
           let match = mentionProvider(string, cursor),
           !match.suggestions.isEmpty {
            index?.pointee = 0
            return match.suggestions
        }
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
}

@MainActor
final class InlineMentionCompletionService {
    static let shared = InlineMentionCompletionService()

    /// Detects `@token` or leading `/slash` completion ranges at the cursor.
    func detectTrigger(in text: String, cursorLocation: Int) -> (token: String, range: NSRange)? {
        guard cursorLocation > 0 else { return nil }
        let nsText = text as NSString
        guard cursorLocation <= nsText.length else { return nil }

        let atRange = nsText.range(of: "@", options: .backwards, range: NSRange(location: 0, length: cursorLocation))
        let slashRange = nsText.range(of: "/", options: .backwards, range: NSRange(location: 0, length: cursorLocation))

        let chosenRange: NSRange
        if atRange.location != NSNotFound && (slashRange.location == NSNotFound || atRange.location > slashRange.location) {
            chosenRange = atRange
        } else if slashRange.location != NSNotFound {
            chosenRange = slashRange
        } else {
            return nil
        }

        let tokenStart = chosenRange.location
        if tokenStart > 0 {
            let prevChar = nsText.substring(with: NSRange(location: tokenStart - 1, length: 1))
            guard prevChar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
        }

        let tokenLength = cursorLocation - tokenStart
        guard tokenLength >= 1, tokenLength <= 48 else { return nil }

        let candidate = tokenLength > 1
            ? nsText.substring(with: NSRange(location: tokenStart + 1, length: tokenLength - 1))
            : ""
        guard !candidate.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }

        let prefix = nsText.substring(with: NSRange(location: tokenStart, length: 1))
        return (token: prefix + candidate, range: NSRange(location: tokenStart, length: tokenLength))
    }

    /// Built-in context mentions, dynamic MCP slugs, work directory files (`@`), and prompts/skills (`/`).
    func suggestions(
        for token: String,
        mcpSlugs: Set<String> = [],
        promptSlugs: [String] = [],
        skillSlugs: [String] = [],
        workDirectoryFiles: [String] = []
    ) -> [String] {
        if token.hasPrefix("/") {
            let query = String(token.dropFirst()).lowercased()
            let allSlash = Array(Set(promptSlugs.map { "/\($0)" } + skillSlugs.map { "/\($0)" })).sorted()
            if query.isEmpty { return allSlash }
            return allSlash.filter { $0.dropFirst().lowercased().contains(query) }
        }
        let cleanToken = token.hasPrefix("@") ? String(token.dropFirst()) : token
        let builtInMentions = [
            "@web",
            "@selection",
            "@clipboard",
            "@screen",
            "@window",
            "@notes",
            "@calendar"
        ]
        let mcpMentions = mcpSlugs.map { "@\($0)" }.sorted()
        let fileMentions = workDirectoryFiles.map { "@\($0)" }
        let all = builtInMentions + mcpMentions + fileMentions

        if cleanToken.isEmpty {
            return Array(all.prefix(30))
        }
        let lower = cleanToken.lowercased()
        let prefixed = all.filter { $0.dropFirst().lowercased().hasPrefix(lower) }
        let contained = all.filter {
            !$0.dropFirst().lowercased().hasPrefix(lower) && $0.dropFirst().lowercased().contains(lower)
        }
        return Array((prefixed + contained).prefix(30))
    }
}

@MainActor
final class ComposerTextViewHandle {
    weak var textView: ComposerTextView?
}
