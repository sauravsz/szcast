import AppKit
import Carbon.HIToolbox
import SwiftUI
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

@Observable
@MainActor
final class NoteCompletionState {
    struct Option: Identifiable, Equatable {
        let id: String
        let title: String
        let symbolName: String
        let detail: String?
        let action: Action
    }

    enum Action: Equatable {
        case slash(NoteSlashCommand)
        case wikilink(title: String)
    }

    private(set) var options: [Option] = []
    private(set) var selectedIndex = 0
    private(set) var replacementRange = NSRange(location: 0, length: 0)

    func update(options: [Option], replacementRange: NSRange) {
        self.options = options
        self.replacementRange = replacementRange
        selectedIndex = options.isEmpty ? 0 : min(selectedIndex, options.count - 1)
    }

    func moveSelection(by delta: Int) {
        guard !options.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + options.count) % options.count
    }

    func selectIndex(_ index: Int) {
        guard options.indices.contains(index) else { return }
        selectedIndex = index
    }

    var currentOption: Option? {
        options.indices.contains(selectedIndex) ? options[selectedIndex] : nil
    }
}

/// Floating Slash `/` and `[[Wikilink]]` completion menu anchored cleanly beneath the Note caret.
@MainActor
final class NoteCompletionController {
    let state = NoteCompletionState()
    private var panel: NotesPanel?
    private(set) weak var hostWindow: NSWindow?
    private weak var hostTextView: NoteTextView?
    var onSelect: ((NoteCompletionState.Option, NSRange) -> Void)?

    var isVisible: Bool { panel?.isVisible == true && !state.options.isEmpty }

    func refresh(
        in textView: NoteTextView,
        availableNoteTitles: [String]
    ) {
        guard let window = textView.window, textView.isFocused,
            let match = Self.detectTrigger(in: textView, availableTitles: availableNoteTitles),
            !match.options.isEmpty
        else {
            dismiss()
            return
        }
        state.update(options: match.options, replacementRange: match.range)
        show(underCaretOf: textView, in: window)
    }

    func handleKeyDown(_ event: NSEvent, hasMarkedText: Bool = false) -> Bool {
        guard isVisible, !hasMarkedText, hostTextView?.hasMarkedText() != true,
            event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        else { return false }
        switch Int(event.keyCode) {
        case kVK_UpArrow:
            state.moveSelection(by: -1)
            return true
        case kVK_DownArrow:
            state.moveSelection(by: 1)
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab:
            guard !event.isARepeat else { return true }
            commitSelection()
            return true
        case kVK_Escape:
            guard !event.isARepeat else { return true }
            dismiss()
            return true
        default:
            return false
        }
    }

    func commitSelection() {
        guard let option = state.currentOption else {
            dismiss()
            return
        }
        let range = state.replacementRange
        dismiss()
        onSelect?(option, range)
    }

    func dismiss() {
        hostWindow = nil
        hostTextView = nil
        state.update(options: [], replacementRange: NSRange(location: 0, length: 0))
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func show(underCaretOf textView: NoteTextView, in host: NSWindow) {
        let panel = ensurePanel()
        panel.applyThemeAppearance(Theme.activePreset)
        if panel.parent !== host {
            panel.parent?.removeChildWindow(panel)
            host.addChildWindow(panel, ordered: .above)
        }
        hostWindow = host
        hostTextView = textView
        let selection = textView.selectedRange()
        var actualRange = NSRange(location: selection.location, length: 0)
        var caretScreenRect = textView.firstRect(forCharacterRange: actualRange, actualRange: &actualRange)
        if caretScreenRect == .zero {
            let winFrame = host.frame
            caretScreenRect = CGRect(x: winFrame.minX + 24, y: winFrame.midY, width: 1, height: 18)
        }
        let width: CGFloat = 248
        let rows = min(state.options.count, 7)
        let height = CGFloat(rows) * 30 + 12
        var origin = CGPoint(x: caretScreenRect.minX, y: caretScreenRect.minY - height - 4)
        if let screen = host.screen?.visibleFrame {
            if origin.y < screen.minY + 8 {
                origin.y = caretScreenRect.maxY + 4
            }
            origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - width - 8)
        }
        panel.setFrame(NSRect(origin: origin, size: CGSize(width: width, height: height)), display: true)
        panel.orderFront(nil)
    }

    private func ensurePanel() -> NotesPanel {
        if let panel { return panel }
        let preset = Theme.activePreset
        let root = NoteCompletionMenuView(state: state) { [weak self] index in
            self?.state.selectIndex(index)
            self?.commitSelection()
        }
        .environment(\.paletteThemePreset, preset)
        .environment(\.themeTokens, ThemeTokens.tokens(for: preset))
        .preferredColorScheme(ThemeAppearancePolicy.colorScheme(for: preset))
        .motionScope()
        let hosting = NSHostingView(rootView: root)
        let panel = NotesPanel(
            content: hosting, size: CGSize(width: 248, height: 180),
            styleMask: .borderless, acceptsMain: false)
        panel.applyThemeAppearance(preset)
        panel.acceptsKey = false
        panel.isFloatingPanel = true
        panel.hasShadow = true
        self.panel = panel
        return panel
    }

    static func detectTrigger(
        in textView: NoteTextView,
        availableTitles: [String]
    ) -> (options: [NoteCompletionState.Option], range: NSRange)? {
        let selection = textView.selectedRange()
        guard selection.length == 0, selection.location != NSNotFound else { return nil }
        let text = textView.string as NSString
        guard selection.location <= text.length else { return nil }
        if let markdown = textView.editing?.markdown,
            let lineIdx = markdown.lineIndex(at: selection.location),
            markdown.lines[lineIdx].kind.isFenced
        {
            return nil
        }
        let lineRange = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let lineStart = lineRange.location
        let prefix = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))

        if let wikiRange = prefix.range(of: "[[", options: .backwards) {
            let afterOpen = String(prefix[wikiRange.upperBound...])
            if !afterOpen.contains("]]") && !afterOpen.contains("\n") {
                let startOffset = lineStart + prefix.utf16.distance(from: prefix.utf16.startIndex, to: wikiRange.lowerBound)
                var replaceEnd = selection.location
                if replaceEnd + 2 <= text.length,
                    text.substring(with: NSRange(location: replaceEnd, length: 2)) == "]]"
                {
                    replaceEnd += 2
                }
                let replaceRange = NSRange(location: startOffset, length: replaceEnd - startOffset)
                let needle = afterOpen.trimmingCharacters(in: .whitespaces).lowercased()
                let matches = availableTitles.filter { title in
                    needle.isEmpty || title.lowercased().contains(needle)
                }
                var options = matches.prefix(12).map { title in
                    NoteCompletionState.Option(
                        id: "wiki:" + title,
                        title: title,
                        symbolName: "doc.text",
                        detail: nil,
                        action: .wikilink(title: title))
                }
                let trimmed = afterOpen.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty,
                    !matches.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
                {
                    options.append(
                        NoteCompletionState.Option(
                            id: "wiki-new:" + trimmed,
                            title: "Create \"\(trimmed)\"",
                            symbolName: "plus.circle",
                            detail: nil,
                            action: .wikilink(title: trimmed)))
                }
                return (options, replaceRange)
            }
        }

        if let slashIdx = prefix.lastIndex(of: "/") {
            let before = slashIdx == prefix.startIndex ? nil : prefix[prefix.index(before: slashIdx)]
            let atBoundary = before == nil || before == " " || before == "\t"
            let query = String(prefix[prefix.index(after: slashIdx)...])
            if atBoundary && !query.contains(" ") && !query.contains("/") {
                let startOffset = lineStart + prefix.utf16.distance(from: prefix.utf16.startIndex, to: slashIdx)
                let replaceRange = NSRange(location: startOffset, length: selection.location - startOffset)
                let options = NoteSlashCommand.matching(query).map { cmd in
                    NoteCompletionState.Option(
                        id: "slash:" + cmd.id,
                        title: cmd.title,
                        symbolName: cmd.symbolName,
                        detail: "/\(cmd.keywords.first ?? cmd.rawValue)",
                        action: .slash(cmd))
                }
                return (options, replaceRange)
            }
        }
        return nil
    }
}

private struct NoteCompletionMenuView: View {
    let state: NoteCompletionState
    let onCommit: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.xxs) {
                    ForEach(Array(state.options.enumerated()), id: \.element.id) { index, option in
                        let selected = index == state.selectedIndex
                        Button {
                            onCommit(index)
                        } label: {
                            HStack(spacing: Theme.Spacing.sm) {
                                Image(systemName: option.symbolName)
                                    .font(.system(size: 12))
                                    .foregroundStyle(selected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                                    .frame(width: 16)
                                Text(option.title)
                                    .font(Theme.Typography.rowTitle)
                                    .foregroundStyle(Theme.Colors.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if let detail = option.detail {
                                    Text(detail)
                                        .font(Theme.Typography.keyCap)
                                        .foregroundStyle(Theme.Colors.textTertiary)
                                }
                            }
                            .padding(.horizontal, Theme.Spacing.sm)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.menu)
                                    .fill(selected ? Theme.Colors.selection : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(Theme.Spacing.xs)
            }
            .scrollIndicators(.never)
            .onChange(of: state.selectedIndex) { _, newIdx in
                proxy.scrollTo(newIdx)
            }
        }
        .background(GlassEffectView())
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.menu))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.menu)
                .strokeBorder(Theme.Colors.border, lineWidth: Theme.Size.hairline))
    }
}
