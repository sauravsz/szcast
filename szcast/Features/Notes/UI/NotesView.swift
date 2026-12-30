import SwiftUI

struct NotesView: View {
    @Environment(NotesCoordinator.self) private var notes
    /// Measured, since the capsule scales with Interface Size and grows a button while fitting is off.
    @State private var actionsWidth: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Colors.panelScrim)
        .background(GlassEffectView())
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        // The band above is the title bar; AppKit must not inset the content a second time.
        .ignoresSafeArea()
        .onChange(of: notes.showsFormattingBar && notes.hasActiveNote) { _, shown in
            if !shown { notes.closeHeadingMenu() }
        }
    }

    /// Lies over the real title bar and leaves its presses alone, so the system drags the window.
    private var titleBar: some View {
        HStack(spacing: 0) {
            Color.clear
                .overlay { NoteTitlebarDragRegion(onDoubleClick: notes.moveToTopRight) }
            NoteTitlebarActions()
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { actionsWidth = $0 }
        }
        .frame(height: Theme.Size.noteTitlebar)
        .overlay { title }
    }

    private var title: some View {
        Text(notes.activeTitle)
            .font(Theme.Typography.noteTitle)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, titleInset)
            .allowsHitTesting(false)
    }

    private var titleInset: CGFloat {
        max(Theme.Size.noteTitleInset, actionsWidth + Theme.Spacing.md)
    }

    @ViewBuilder
    private var content: some View {
        if notes.hasActiveNote {
            editorSurface
        } else {
            emptyState
        }
    }

    private var editorSurface: some View {
        VStack(spacing: 0) {
            if let conflict = notes.saveConflict {
                NoteConflictBanner(
                    isExternallyDeleted: conflict.isExternallyDeleted,
                    onReload: { notes.reloadExternalVersion(conflict) },
                    onKeepDraft: { notes.keepLocalDraft(conflict) }
                )
                .disabled(notes.isResolvingConflict)
            }
            NoteEditorView(
                input: notes.editorInput,
                rendersMarkdown: notes.rendersMarkdown,
                fontSize: notes.fontSize,
                notesDirectory: notes.notesDirectory,
                availableNoteTitles: notes.availableNoteTitles,
                onOpenWikilink: notes.openWikilink,
                onHeightChange: notes.heightDidInvalidate,
                onSourceChange: notes.updateSource,
                onCharacterCountChange: notes.updateCounts,
                onFormattingChange: notes.updateFormatting,
                onReady: notes.editorReady
            )
            if notes.showsFormattingBar {
                formattingBand
            } else {
                footer
            }
        }
    }

    /// The count hides first, and the band keeps the offered width so the bar never widens a note.
    private var formattingBand: some View {
        HStack(spacing: Theme.Spacing.md) {
            ViewThatFits(in: .horizontal) {
                counts
                Color.clear.frame(width: 0, height: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            NoteFormattingBar()
                .fixedSize()
        }
        .padding(.leading, Theme.Size.noteEditorInset)
        .padding(.trailing, Theme.Spacing.md)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        .frame(height: Theme.Size.bottomBarHeight)
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.lg) {
            SymbolImage(name: "text.page", size: Theme.Size.noteEmptyGlyph)
                .foregroundStyle(Theme.Colors.textTertiary)
            Text("No Notes")
                .font(Theme.Typography.rowTitle)
                .foregroundStyle(Theme.Colors.textSecondary)
            Button("Create Note", action: notes.createNote)
                .buttonStyle(.plain)
                .font(Theme.Typography.bar)
                .padding(.horizontal, Theme.Spacing.xl)
                .frame(height: Theme.Size.barButtonHeight)
                .frosted(in: Capsule())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        counts
            .frame(maxWidth: .infinity)
            .frame(height: Theme.Size.noteFooterHeight)
    }

    private var counts: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Text(notes.wordCountLabel)
                .accessibilityLabel("\(notes.wordCount) words in this note")
            Text(verbatim: "·")
                .accessibilityHidden(true)
            Text(notes.characterCountLabel)
                .accessibilityLabel("\(notes.characterCount) characters in this note")
        }
        .font(Theme.Typography.rowTrailing)
        .foregroundStyle(Theme.Colors.textTertiary)
        .lineLimit(1)
    }
}

private struct NoteTitlebarDragRegion: NSViewRepresentable {
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> NoteTitlebarDragView {
        let view = NoteTitlebarDragView()
        view.onDoubleClick = onDoubleClick
        return view
    }
    func updateNSView(_ view: NoteTitlebarDragView, context: Context) {
        view.onDoubleClick = onDoubleClick
    }
}

/// Measures the band only: macOS 27.2 starts no move from `performDrag(with:)`.
private final class NoteTitlebarDragView: NSView {
    var onDoubleClick: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        (window as? NotesPanel)?.claimsTitleBarDoubleClick = { [weak self] event in
            self?.claimDoubleClick(event) ?? false
        }
    }

    private func claimDoubleClick(_ event: NSEvent) -> Bool {
        guard let window, bounds.contains(convert(event.locationInWindow, from: nil)),
            // The traffic lights sit inside the band; a double-click on one stays theirs.
            !(window.contentView?.superview?.hitTest(event.locationInWindow) is NSButton)
        else { return false }
        onDoubleClick?()
        return true
    }
}

/// Persistent conflict recovery banner shown above the editor until the user picks a version.
private struct NoteConflictBanner: View {
    let isExternallyDeleted: Bool
    let onReload: () -> Void
    let onKeepDraft: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            SymbolImage(name: "exclamationmark.triangle.fill", size: Theme.Size.noteGlyph)
                .foregroundStyle(Theme.Colors.warning)
                .accessibilityHidden(true)
            Text(
                isExternallyDeleted
                    ? String(localized: "Removed on disk — draft not saved.")
                    : String(localized: "Changed on disk — draft not saved.")
            )
            .font(Theme.Typography.metaLabel)
            .foregroundStyle(Theme.Colors.textPrimary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.Spacing.xs) {
                Button(
                    isExternallyDeleted
                        ? String(localized: "Discard Draft")
                        : String(localized: "Load Disk Version"),
                    action: onReload
                )
                .buttonStyle(.plain)
                .font(Theme.Typography.metaLabel.weight(.medium))
                .foregroundStyle(Theme.Colors.textSecondary)
                .padding(.horizontal, Theme.Spacing.sm)
                .padding(.vertical, Theme.Spacing.xs)
                .background(Theme.Colors.controlSurface, in: Capsule())
                .accessibilityLabel(
                    isExternallyDeleted
                        ? String(localized: "Discard your unsaved draft")
                        : String(localized: "Discard your draft and load the version from disk")
                )
                .tooltip(
                    isExternallyDeleted
                        ? String(localized: "Discard your unsaved draft")
                        : String(localized: "Discard your draft and load the version from disk"),
                    edge: .bottom
                )
                Button(String(localized: "Keep My Draft"), action: onKeepDraft)
                    .buttonStyle(.plain)
                    .font(Theme.Typography.metaLabel.weight(.medium))
                    .foregroundStyle(Theme.Colors.warning)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, Theme.Spacing.xs)
                    .background(Theme.Colors.warning.opacity(0.14), in: Capsule())
                    .accessibilityLabel(
                        String(localized: "Replace the file on disk with your draft")
                    )
                    .tooltip(
                        String(localized: "Replace the file on disk with your draft"),
                        edge: .bottom
                    )
            }
            .fixedSize()
        }
        .padding(.horizontal, Theme.Size.noteEditorInset)
        .padding(.vertical, Theme.Spacing.sm)
        .background(Theme.Colors.warning.opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.Colors.warning.opacity(0.28))
                .frame(height: 1)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The title bar's trailing controls: the launcher's footer capsule, with glyphs instead of pills.
private struct NoteTitlebarActions: View {
    @Environment(NotesCoordinator.self) private var notes

    var body: some View {
        HStack(spacing: Theme.Spacing.xxs) {
            if !notes.fitsWindowToNote {
                action(
                    "arrow.up.and.down.text.horizontal", String(localized: "Fit Window to Note"),
                    String(localized: "Fit Window to Note"), notes.fitWindowToNote)
            }
            action(
                "plus", String(localized: "Create Note"), String(localized: "Create Note  ⌘N"),
                notes.createNote)
            action(
                "rectangle.stack", String(localized: "Browse Notes"),
                String(localized: "Browse Notes  ⌘P"), notes.searchNotes)
            action(
                "folder", String(localized: "Open Notes Folder"),
                String(localized: "Open Notes Folder  ⌘O"), notes.openNotesFolder)
        }
        .padding(Theme.Spacing.xs)
        .frosted(in: Capsule())
        .padding(.trailing, Theme.Spacing.md)
    }

    private func action(
        _ symbol: String,
        _ label: String,
        _ help: String,
        _ perform: @escaping () -> Void
    ) -> some View {
        BarButton(action: perform) {
            SymbolImage(name: symbol, size: Theme.Size.noteGlyph)
        }
        .accessibilityLabel(label)
        .tooltip(help, edge: .bottom)
    }
}
