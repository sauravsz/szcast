import AppKit
import SwiftUI
import UniformTypeIdentifiers
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

@MainActor
@Observable
final class NotesCoordinator {
    private enum Presentation: Equatable {
        case editor
        case create(source: String)
        case daily
        case search
        case note(NoteID)
    }

    private let store: NotesStore
    private let settings: AppSettings
    private let appIndex: AppIndex
    private unowned let core: AppCore
    @ObservationIgnored private lazy var windowController = NotesWindowController(coordinator: self)
    @ObservationIgnored private lazy var switcherController = NoteSwitcherWindowController(
        coordinator: self)
    @ObservationIgnored private lazy var headingMenuController = NoteHeadingMenuWindowController(
        coordinator: self)
    @ObservationIgnored private lazy var actionsMenuController = NoteActionsMenuWindowController(
        coordinator: self)
    @ObservationIgnored private var menuBarController: NotesMenuBarController?
    @ObservationIgnored private var resignActiveObserver: NotificationToken?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var issueTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var wordCountTask: Task<Void, Never>?
    @ObservationIgnored private var operationID = 0
    @ObservationIgnored private var pendingIssue: (issue: NotesStore.Issue, generation: Int)?
    private var pendingPresentation: Presentation?
    private var enablementGeneration = 0
    private(set) var isSwitcherPresented = false
    private(set) var switcherSelection: NoteID?
    private(set) var switcherFocusRevision = 0
    private(set) var characterCount = 0
    private(set) var wordCount = 0
    private(set) var formatting = NoteFormatting.plain
    private(set) var isFormattingBarExpanded: Bool
    private(set) var fitsWindowToNote: Bool
    private(set) var isHeadingMenuPresented = false
    /// A press closes the menu before its button fires, so the button must not reopen it.
    @ObservationIgnored private var headingMenuWasOpenAtPress = false
    /// The heading button in the panel's flipped content space, reported by the bar as it lays out.
    @ObservationIgnored var headingButtonFrame: CGRect = .zero
    private var switcherRename = NoteSwitcherRenameState()
    private var presentationGeneration = 0

    @ObservationIgnored private let saveFormattingBarExpanded: @Sendable (Bool) -> Void
    @ObservationIgnored private let saveFitsWindowToNote: @Sendable (Bool) -> Void

    init(
        store: NotesStore,
        settings: AppSettings,
        appIndex: AppIndex,
        core: AppCore,
        isFormattingBarExpanded: Bool = false,
        saveFormattingBarExpanded: @escaping @Sendable (Bool) -> Void = { _ in },
        fitsWindowToNote: Bool = true,
        saveFitsWindowToNote: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.store = store
        self.settings = settings
        self.appIndex = appIndex
        self.core = core
        self.isFormattingBarExpanded = isFormattingBarExpanded
        self.saveFormattingBarExpanded = saveFormattingBarExpanded
        self.fitsWindowToNote = fitsWindowToNote
        self.saveFitsWindowToNote = saveFitsWindowToNote
        NoteImageCache.notesDirectory = store.notesDirectory
        store.onIssue = { [weak self] issue in
            guard let self else { return }
            present(issue, generation: enablementGeneration)
        }
        let center = NotificationCenter.default
        resignActiveObserver = NotificationToken(
            center.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushAutosaveIfNoConflict() }
            },
            center: center)
    }

    var notesDirectory: URL { store.notesDirectory }

    var editorInput: NoteEditorInput {
        NoteEditorInput(
            id: store.activeID ?? NoteID(rawValue: ""),
            source: store.source,
            epoch: store.editorEpoch)
    }

    var hasActiveNote: Bool { store.activeID != nil }
    var saveConflict: NoteSaveConflict? { store.saveConflict }
    var hasConflict: Bool { store.hasConflict }
    var isResolvingConflict: Bool { store.isResolvingConflict }
    /// UTF-16 units, straight off the text storage: the only length TextKit hands back in O(1).
    var characterCountLabel: String {
        String(localized: "\(characterCount) characters")
    }
    var wordCountLabel: String {
        String(localized: "\(wordCount) words")
    }

    var searchQueryBinding: Binding<String> {
        Binding(
            get: { [weak self] in self?.store.searchQuery ?? "" },
            set: { [weak self] in self?.store.updateSearchQuery($0) })
    }

    var activeTitle: String { store.activeTitle }
    var rendersMarkdown: Bool { true }
    var showsFormattingBar: Bool { settings.notesShowsFormattingBar }
    var fontSize: CGFloat { settings.notesFontSize }
    var availableNoteTitles: [String] { store.summaries.map(\.displayTitle) }
    var isSearching: Bool { store.isSearching }
    var visibleNotes: [NoteSummary] {
        let q = store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.summaries }
        let base = store.searchResults.map(\.summary)
        let snap = core.learningStore.snapshot(for: .note)
        guard !snap.items.isEmpty else { return base }
        let ctx = core.currentLearningContext()
        return base.enumerated().sorted { lhs, rhs in
            let lBoost = AdaptiveRanker.boost(
                for: lhs.element.id.rawValue, query: q, snapshot: snap, context: ctx).total
            let rBoost = AdaptiveRanker.boost(
                for: rhs.element.id.rawValue, query: q, snapshot: snap, context: ctx).total
            let lScore = lBoost - Double(lhs.offset) * 140
            let rScore = rBoost - Double(rhs.offset) * 140
            return lScore != rScore ? lScore > rScore : lhs.offset < rhs.offset
        }.map(\.element)
    }
    var switcherEditingID: NoteID? { switcherRename.id }
    var isRenamingSwitcherNote: Bool { switcherRename.isActive }
    var switcherTitleDraftBinding: Binding<String> {
        Binding(
            get: { [weak self] in self?.switcherRename.draft ?? "" },
            set: { [weak self] in self?.switcherRename.updateDraft($0) })
    }

    func applyEnabled() {
        enablementGeneration &+= 1
        let generation = enablementGeneration
        appIndex.setCommandsVisible(
            [.showNotes, .createNote, .createDailyNote, .searchNotes], settings.notesEnabled)
        applyMenuBarItem()
        guard !settings.notesEnabled else { return }
        presentationGeneration &+= 1
        pendingPresentation = nil
        loadTask?.cancel()
        loadTask = nil
        operationTask?.cancel()
        closeHeadingMenu()
        closeSwitcher(focusEditor: false)
        windowController.hide(restoreFocus: false)
        Task { [weak self] in
            guard let self else { return }
            _ = await store.flush()
            guard generation == enablementGeneration, !settings.notesEnabled else { return }
            store.stop()
        }
    }

    func applyMenuBarItem() {
        let shows = settings.notesEnabled && settings.notesShowsInMenuBar
        guard shows != (menuBarController != nil) else { return }
        menuBarController?.remove()
        menuBarController = shows ? NotesMenuBarController(coordinator: self) : nil
    }

    /// Quit waits on this so the 300 ms autosave debounce cannot swallow the last edit.
    func prepareForTermination() async -> Bool {
        let saved = await store.retrySave()
        if !saved { windowController.show(focusEditor: true) }
        return saved
    }

    func keepLocalDraft(_ confirmed: NoteSaveConflict) {
        guard !store.isResolvingConflict, store.saveConflict == confirmed else { return }
        runOperation { [weak self] generation in
            guard let self, !Task.isCancelled, store.saveConflict == confirmed else { return }
            let kept = await store.keepLocalDraft(confirming: confirmed)
            guard kept, settings.notesEnabled, !Task.isCancelled else { return }
            if permitsCompletion(generation) { windowController.show(focusEditor: true) }
        }
    }

    func reloadExternalVersion(_ confirmed: NoteSaveConflict) {
        guard !store.isResolvingConflict, let request = store.reloadRequest,
            request.conflict == confirmed
        else { return }
        runOperation { [weak self] generation in
            guard let self, !Task.isCancelled else { return }
            let reloaded = await store.reloadExternalVersion(request) { [weak self] in
                self?.permitsCompletion(generation) ?? false
            }
            guard reloaded, settings.notesEnabled, !Task.isCancelled else { return }
            if permitsCompletion(generation) { windowController.show(focusEditor: true) }
        }
    }

    func toggle() {
        if windowController.isVisible {
            hide()
        } else {
            request(.editor)
        }
    }

    func createNote() {
        createNote(text: "")
    }

    func createNote(text: String) {
        request(.create(source: text))
    }

    func openDailyNote() {
        request(.daily)
    }

    func isNotePinned(_ id: NoteID) -> Bool {
        settings.notesPinnedIDs.contains(id.rawValue)
    }

    func toggleNotePinned(_ id: NoteID) {
        var pinned = settings.notesPinnedIDs
        if let idx = pinned.firstIndex(of: id.rawValue) {
            pinned.remove(at: idx)
        } else {
            pinned.insert(id.rawValue, at: 0)
        }
        settings.notesPinnedIDs = pinned
    }

    func widgetNotes() -> (pinned: [NoteSummary], recent: [NoteSummary]) {
        let pinnedOrder = settings.notesPinnedIDs
        let byID = Dictionary(uniqueKeysWithValues: store.summaries.map { ($0.id.rawValue, $0) })
        let pinned = pinnedOrder.compactMap { byID[$0] }
        let pinnedSet = Set(pinned.map(\.id))
        let recent = store.summaries.filter { !pinnedSet.contains($0.id) }
        return (pinned, recent)
    }

    func searchNotes() {
        request(.search)
    }

    func open(_ id: NoteID) {
        request(.note(id))
    }

    func copyDeepLink(to id: NoteID) {
        core.deepLinkCoordinator.copyLink(toNote: id)
    }

    func openSwitcher() {
        guard settings.notesEnabled, store.isLoaded else { return }
        closeHeadingMenu()
        if isSwitcherPresented {
            switcherFocusRevision &+= 1
            return
        }
        isSwitcherPresented = true
        switcherSelection = store.activeID ?? store.summaries.first?.id
        switcherFocusRevision &+= 1
        windowController.presentSwitcher(switcherController)
    }

    func closeSwitcher(focusEditor: Bool = true) {
        guard isSwitcherPresented || !store.searchQuery.isEmpty else { return }
        switcherRename.cancel()
        isSwitcherPresented = false
        switcherSelection = nil
        store.cancelSearch()
        switcherController.hide()
        if focusEditor { windowController.focusEditor() }
    }

    func hide() {
        closeHeadingMenu()
        closeActionsMenu()
        presentationGeneration &+= 1
        pendingPresentation = nil
        closeSwitcher(focusEditor: false)
        windowController.hide(restoreFocus: true)
        Task { await store.flush() }
    }

    func flushAutosaveIfNoConflict() {
        guard !store.hasConflict, !store.isResolvingConflict else { return }
        Task { [weak self] in
            guard let self, !self.store.hasConflict, !self.store.isResolvingConflict else { return }
            await self.store.flush()
        }
    }

    func handleEscape() {
        if actionsMenuController.isOpen {
            closeActionsMenu(restoreFocus: true)
        } else if isHeadingMenuPresented {
            closeHeadingMenu()
        } else if isSwitcherPresented {
            closeSwitcher()
        } else {
            hide()
        }
    }

    func reconcileSwitcherSelection() {
        let notes = visibleNotes
        guard !notes.isEmpty else {
            switcherSelection = nil
            return
        }
        if let switcherSelection, notes.contains(where: { $0.id == switcherSelection }) { return }
        switcherSelection = notes.first?.id
    }

    func moveSwitcherSelection(by offset: Int) {
        let notes = visibleNotes
        guard !notes.isEmpty else {
            switcherSelection = nil
            return
        }
        guard let current = switcherSelection,
            let index = notes.firstIndex(where: { $0.id == current })
        else {
            switcherSelection = notes[offset < 0 ? notes.count - 1 : 0].id
            return
        }
        switcherSelection = notes[(index + offset + notes.count) % notes.count].id
    }

    func selectSwitcherNote() {
        guard let switcherSelection else { return }
        recordNoteSearchPick(switcherSelection)
        select(switcherSelection)
    }

    func activateSwitcherNote(_ id: NoteID) {
        recordNoteSearchPick(id)
        switcherRename.cancel()
        select(id)
    }

    private func recordNoteSearchPick(_ id: NoteID) {
        let q = store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        core.learningStore.recordInteraction(
            scope: .note, itemKey: id.rawValue, query: q.isEmpty ? nil : q,
            signal: .open, path: store.notesDirectory.appendingPathComponent(id.rawValue).path,
            context: core.currentLearningContext())
        if !q.isEmpty, let idx = visibleNotes.firstIndex(where: { $0.id == id }), idx > 0 {
            let skipped = Array(visibleNotes.prefix(idx).prefix(2).map(\.id.rawValue))
            core.learningStore.recordSkip(
                scope: .note, query: q, skippedItemKeys: skipped, chosenItemKey: id.rawValue)
        }
    }

    /// Renaming edits the filename, so the field starts from that and never from a derived line.
    func beginSwitcherRename(_ summary: NoteSummary) {
        switcherRename.begin(id: summary.id, title: summary.title)
    }

    func commitSwitcherRename() {
        guard let committed = switcherRename.commit() else { return }
        rename(committed.id, to: committed.title)
        switcherFocusRevision &+= 1
    }

    func cancelSwitcherRename() {
        guard switcherRename.isActive else { return }
        switcherRename.cancel()
        switcherFocusRevision &+= 1
    }

    func select(_ id: NoteID) {
        runOperation { [weak self] generation in
            guard let self else { return }
            let selected = await store.select(id) { [weak self] in
                self?.permitsCompletion(generation) ?? false
            }
            guard selected, settings.notesEnabled, !Task.isCancelled else {
                if !settings.notesEnabled { store.stop() }
                return
            }
            guard permitsCompletion(generation) else { return }
            closeSwitcher()
            windowController.show(focusEditor: true)
        }
    }

    func rename(_ id: NoteID, to title: String) {
        runOperation { [weak self] generation in
            guard let self else { return }
            let renamedID = await store.rename(id, to: title)
            guard let renamedID, settings.notesEnabled, !Task.isCancelled else {
                if !settings.notesEnabled { store.stop() }
                return
            }
            switcherSelection = renamedID
            if renamedID == store.activeID, permitsCompletion(generation) {
                windowController.show(focusEditor: false)
            }
        }
    }

    func trashSwitcherSelection() {
        guard let id = switcherSelection ?? store.activeID else { return }
        trash(id)
    }

    func handleDeleteShortcut() -> Bool {
        guard isSwitcherPresented, !switcherRename.isActive else { return false }
        trashSwitcherSelection()
        return true
    }

    func trash(_ id: NoteID) {
        guard let title = store.summaries.first(where: { $0.id == id })?.displayTitle else { return }
        let target = store.trashTarget(for: id)
        runOperation { [weak self] generation in
            guard let self, !Task.isCancelled else { return }
            let confirmed = await core.confirm(
                title: String(localized: "Move “\(title)” to Trash?"),
                message: String(localized: "You can recover it from the Trash in Finder."),
                symbol: nil,
                confirmTitle: String(localized: "Move to Trash"))
            guard confirmed, settings.notesEnabled, !Task.isCancelled else { return }
            await performTrash(target, generation: generation)
        }
    }

    func deleteActiveNoteImmediately() {
        guard settings.notesEnabled, let id = store.activeID else { return }
        let target = store.trashTarget(for: id)
        closeActionsMenu()
        closeHeadingMenu()
        runOperation { [weak self] generation in
            guard let self, self.settings.notesEnabled, !Task.isCancelled else { return }
            await self.performTrash(target, generation: generation)
        }
    }

    private func performTrash(_ target: NotesStore.TrashTarget, generation: Int) async {
        let switcherOrder = visibleNotes.map(\.id)
        let removed = await store.trash(target)
        guard removed, settings.notesEnabled, !Task.isCancelled else {
            if !settings.notesEnabled { store.stop() }
            return
        }
        switcherSelection = NoteSwitcherSelection.replacement(
            afterRemoving: target.id,
            from: switcherOrder,
            fallback: store.activeID ?? store.summaries.first?.id)
        if store.summaries.isEmpty { closeSwitcher(focusEditor: false) }
        guard permitsCompletion(generation) else { return }
        windowController.show(focusEditor: !isSwitcherPresented)
    }

    func selectPreviousNote() {
        cycleNote(by: -1)
    }

    func selectNextNote() {
        cycleNote(by: 1)
    }

    private func cycleNote(by offset: Int) {
        guard settings.notesEnabled, store.summaries.count > 1, let activeID = store.activeID,
            let index = store.summaries.firstIndex(where: { $0.id == activeID })
        else { return }
        closeActionsMenu()
        closeHeadingMenu()
        let count = store.summaries.count
        let target = store.summaries[(index + offset + count) % count]
        select(target.id)
    }

    func increaseFontSize() {
        settings.notesFontSize = NoteMarkdownTypography.clamped(settings.notesFontSize + 1)
    }

    func decreaseFontSize() {
        settings.notesFontSize = NoteMarkdownTypography.clamped(settings.notesFontSize - 1)
    }

    func resetFontSize() {
        settings.notesFontSize = NoteMarkdownTypography.defaultBodySize
    }

    func heightDidInvalidate() {
        if fitsWindowToNote { windowController.fitOnHeightChange() }
    }

    func notesDirectoryDidChange() {
        NoteImageCache.clear()
        NoteImageCache.notesDirectory = store.notesDirectory
        windowController.reloadEditorStyles()
    }

    func openWikilink(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let existing = store.summaries.first(where: {
            $0.displayTitle.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                || NoteTitle.displayName($0.title).compare(
                    trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            select(existing.id)
        } else {
            createNote(text: "# \(trimmed)\n\n")
        }
    }

    func duplicateActiveNote() {
        guard settings.notesEnabled, store.activeID != nil else { return }
        createNote(text: store.source)
    }

    func renameActiveNote() {
        guard settings.notesEnabled, let id = store.activeID,
            let summary = store.summaries.first(where: { $0.id == id })
        else { return }
        openSwitcher()
        beginSwitcherRename(summary)
    }

    func copyActiveNoteDeeplink() {
        guard let id = store.activeID else { return }
        copyDeepLink(to: id)
    }

    func createQuicklinkForActiveNote() {
        guard let id = store.activeID,
            let url = core.deepLinkCoordinator.noteURL(for: id)
        else { return }
        let draft = Quicklink(name: activeTitle, link: url.absoluteString, iconSymbol: "note.text")
        do {
            _ = try core.quicklinks.add(draft)
            core.showMessage(String(localized: "Quicklink created"))
        } catch {
            core.showMessage(String(localized: "Couldn’t create quicklink"), tone: .danger)
        }
    }

    enum ExportFormat {
        case markdown, plainText, html
    }

    func copyActiveNote(as format: ExportFormat) {
        guard store.activeID != nil else { return }
        let payload: String
        switch format {
        case .markdown: payload = store.source
        case .plainText: payload = NoteMarkdownExport.plainText(from: store.source)
        case .html: payload = NoteMarkdownExport.html(title: activeTitle, from: store.source)
        }
        guard Paster.copyPlainText(payload) else { return }
        core.showMessage(String(localized: "Copied"))
    }

    func exportActiveNote(as format: ExportFormat) {
        guard store.activeID != nil else { return }
        let savePanel = NSSavePanel()
        let baseName = activeTitle.isEmpty ? "Note" : activeTitle
        let ext: String
        let content: String
        switch format {
        case .markdown:
            ext = "md"
            content = store.source
            savePanel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        case .plainText:
            ext = "txt"
            content = NoteMarkdownExport.plainText(from: store.source)
            savePanel.allowedContentTypes = [.plainText]
        case .html:
            ext = "html"
            content = NoteMarkdownExport.html(title: baseName, from: store.source)
            savePanel.allowedContentTypes = [.html]
        }
        savePanel.nameFieldStringValue = "\(baseName).\(ext)"
        NSApp.activate(ignoringOtherApps: true)
        savePanel.begin { [weak self] response in
            guard response == .OK, let url = savePanel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try content.write(to: url, atomically: true, encoding: .utf8)
                    core.showMessage(String(localized: "Note exported"))
                } catch {
                    core.showMessage(String(localized: "Couldn’t export note"), tone: .danger)
                }
            }
        }
    }

    func shareActiveNote() {
        guard store.activeID != nil else { return }
        windowController.shareText(store.source)
    }

    func openNotesSettings() {
        closeActionsMenu()
        core.settingsCoordinator.showSettings(tab: .notes)
    }

    func toggleActionsMenu() {
        guard settings.notesEnabled else { return }
        closeHeadingMenu()
        if isSwitcherPresented { closeSwitcher(focusEditor: true) }
        windowController.toggleActionsMenu(actionsMenuController, items: buildActionMenuItems())
    }

    func closeActionsMenu(restoreFocus: Bool = false) {
        actionsMenuController.close(restoreParentFocus: restoreFocus)
    }

    private func runInPlace(_ action: () -> Void) {
        windowController.restoreFocus()
        action()
    }

    func actionMenuSnapshot() -> LearningScopeSnapshot {
        core.learningStore.snapshot(for: .actionMenu)
    }

    func currentActionMenuContext() -> LearningContext? {
        core.currentLearningContext()
    }

    func recordActionMenuChoice(id: String, query: String) {
        core.learningStore.recordInteraction(
            scope: .actionMenu, itemKey: "notes:" + id,
            query: query.isEmpty ? nil : query, signal: .open,
            context: core.currentLearningContext())
    }

    private func buildActionMenuItems() -> [NoteActionMenuItem] {
        let hasNote = hasActiveNote
        return [
            NoteActionMenuItem(
                id: "new", title: String(localized: "New Note"), section: .note,
                symbol: "square.and.pencil", shortcut: ["⌘", "N"], isDestructive: false
            ) { [weak self] in self?.createNote() },
            NoteActionMenuItem(
                id: "browse", title: String(localized: "Browse Notes"), section: .note,
                symbol: "list.bullet", shortcut: ["⌘", "P"], isDestructive: false
            ) { [weak self] in self?.searchNotes() },
            NoteActionMenuItem(
                id: "prev", title: String(localized: "Previous Note"), section: .note,
                symbol: "chevron.left", shortcut: ["⌘", "["], isDestructive: false
            ) { [weak self] in self?.selectPreviousNote() },
            NoteActionMenuItem(
                id: "next", title: String(localized: "Next Note"), section: .note,
                symbol: "chevron.right", shortcut: ["⌘", "]"], isDestructive: false
            ) { [weak self] in self?.selectNextNote() },
            NoteActionMenuItem(
                id: "rename", title: String(localized: "Rename Note"), section: .note,
                symbol: "pencil", shortcut: ["⇧", "⌘", "R"], isDestructive: false
            ) { [weak self] in self?.renameActiveNote() },
            NoteActionMenuItem(
                id: "dup", title: String(localized: "Duplicate Note"), section: .note,
                symbol: "plus.square.on.square", shortcut: ["⌘", "D"], isDestructive: false
            ) { [weak self] in self?.duplicateActiveNote() },
            NoteActionMenuItem(
                id: "bold", title: String(localized: "Bold"), section: .format,
                symbol: "bold", shortcut: ["⌘", "B"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleInline(.bold)) } },
            NoteActionMenuItem(
                id: "italic", title: String(localized: "Italic"), section: .format,
                symbol: "italic", shortcut: ["⌘", "I"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleInline(.italic)) } },
            NoteActionMenuItem(
                id: "highlight", title: String(localized: "Highlight"), section: .format,
                symbol: "highlighter", shortcut: ["⇧", "⌘", "H"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleInline(.highlight)) } },
            NoteActionMenuItem(
                id: "strike", title: String(localized: "Strikethrough"), section: .format,
                symbol: "strikethrough", shortcut: ["⇧", "⌘", "X"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleInline(.strikethrough)) } },
            NoteActionMenuItem(
                id: "code", title: String(localized: "Inline Code"), section: .format,
                symbol: "chevron.left.forwardslash.chevron.right", shortcut: ["⌘", "E"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleInline(.code)) } },
            NoteActionMenuItem(
                id: "link", title: String(localized: "Insert Link"), section: .format,
                symbol: "link", shortcut: ["⇧", "⌘", "K"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleLink) } },
            NoteActionMenuItem(
                id: "callout", title: String(localized: "Insert Callout"), section: .format,
                symbol: "text.bubble", shortcut: [], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.insertCallout(.note)) } },
            NoteActionMenuItem(
                id: "table", title: String(localized: "Insert Table"), section: .format,
                symbol: "tablecells", shortcut: [], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.insertTable) } },
            NoteActionMenuItem(
                id: "codeblock", title: String(localized: "Code Block"), section: .format,
                symbol: "curlybraces", shortcut: ["⌥", "⌘", "C"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleCodeBlock) } },
            NoteActionMenuItem(
                id: "quote", title: String(localized: "Block Quote"), section: .format,
                symbol: "text.quote", shortcut: ["⇧", "⌘", "B"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.format(.toggleQuote) } },
            NoteActionMenuItem(
                id: "copy-plain", title: String(localized: "Copy Plain Text"), section: .copyExport,
                symbol: "doc.on.clipboard", shortcut: [], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.copyActiveNote(as: .plainText) } },
            NoteActionMenuItem(
                id: "copy-md", title: String(localized: "Copy as Markdown"), section: .copyExport,
                symbol: "doc.richtext", shortcut: [], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.copyActiveNote(as: .markdown) } },
            NoteActionMenuItem(
                id: "copy-html", title: String(localized: "Copy as HTML"), section: .copyExport,
                symbol: "chevron.left.slash.chevron.right", shortcut: [], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.copyActiveNote(as: .html) } },
            NoteActionMenuItem(
                id: "export-md", title: String(localized: "Export as Markdown…"), section: .copyExport,
                symbol: "square.and.arrow.up", shortcut: [], isDestructive: false
            ) { [weak self] in self?.exportActiveNote(as: .markdown) },
            NoteActionMenuItem(
                id: "export-plain", title: String(localized: "Export as Plain Text…"), section: .copyExport,
                symbol: "doc.text", shortcut: [], isDestructive: false
            ) { [weak self] in self?.exportActiveNote(as: .plainText) },
            NoteActionMenuItem(
                id: "export-html", title: String(localized: "Export as HTML…"), section: .copyExport,
                symbol: "globe", shortcut: [], isDestructive: false
            ) { [weak self] in self?.exportActiveNote(as: .html) },
            NoteActionMenuItem(
                id: "share", title: String(localized: "Share…"), section: .copyExport,
                symbol: "square.and.arrow.up.on.square", shortcut: [], isDestructive: false
            ) { [weak self] in self?.shareActiveNote() },
            NoteActionMenuItem(
                id: "quicklink", title: String(localized: "Create Quicklink to Note"), section: .copyExport,
                symbol: "link.badge.plus", shortcut: ["⇧", "⌘", "L"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.createQuicklinkForActiveNote() } },
            NoteActionMenuItem(
                id: "deeplink", title: String(localized: "Copy Note Deeplink"), section: .copyExport,
                symbol: "link", shortcut: ["⌥", "⌘", "L"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.copyActiveNoteDeeplink() } },
            NoteActionMenuItem(
                id: "finder", title: String(localized: "Reveal in Finder"), section: .view,
                symbol: "folder", shortcut: ["⌘", "O"], isDestructive: false
            ) { [weak self] in self?.openNotesFolder() },
            NoteActionMenuItem(
                id: "find", title: String(localized: "Find in Note"), section: .view,
                symbol: "magnifyingglass", shortcut: ["⌘", "F"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.windowController.showFindBar() } },
            NoteActionMenuItem(
                id: "bar", title: String(localized: "Toggle Formatting Bar"), section: .view,
                symbol: "menubar.rectangle", shortcut: ["⌥", "⌘", "T"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.toggleFormattingBar() } },
            NoteActionMenuItem(
                id: "zoom-in", title: String(localized: "Increase Font Size"), section: .view,
                symbol: "plus.magnifyingglass", shortcut: ["⌘", "+"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.increaseFontSize() } },
            NoteActionMenuItem(
                id: "zoom-out", title: String(localized: "Decrease Font Size"), section: .view,
                symbol: "minus.magnifyingglass", shortcut: ["⌘", "-"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.decreaseFontSize() } },
            NoteActionMenuItem(
                id: "zoom-reset", title: String(localized: "Reset Font Size"), section: .view,
                symbol: "arrow.counterclockwise", shortcut: ["⌘", "0"], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.resetFontSize() } },
            NoteActionMenuItem(
                id: "unfold", title: String(localized: "Unfold All Sections"), section: .view,
                symbol: "arrow.up.and.down", shortcut: [], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.windowController.unfoldAllSections() } },
            NoteActionMenuItem(
                id: "fit",
                title: fitsWindowToNote
                    ? String(localized: "Keep Window Height")
                    : String(localized: "Fit Window to Note"),
                section: .view, symbol: "arrow.up.left.and.arrow.down.right", shortcut: [], isDestructive: false
            ) { [weak self] in
                guard let self else { return }
                self.runInPlace {
                    if self.fitsWindowToNote { self.keepWindowHeight() } else { self.fitWindowToNote() }
                }
            },
            NoteActionMenuItem(
                id: "top-right", title: String(localized: "Move to Top-Right"), section: .view,
                symbol: "rectangle.inset.topright.filled", shortcut: [], isDestructive: false
            ) { [weak self] in self?.runInPlace { self?.moveToTopRight() } },
            NoteActionMenuItem(
                id: "settings", title: String(localized: "Notes Settings…"), section: .view,
                symbol: "gearshape", shortcut: ["⌘", ","], isDestructive: false
            ) { [weak self] in self?.openNotesSettings() }
        ] + (hasNote
            ? [
                NoteActionMenuItem(
                    id: "trash", title: String(localized: "Move to Trash"), section: .danger,
                    symbol: "trash", shortcut: ["⇧", "⌥", "⌘", "D"], isDestructive: true
                ) { [weak self] in
                    guard let self, let id = self.store.activeID else { return }
                    self.trash(id)
                }
            ] : [])
    }

    /// Points Notes at a folder as it is; nothing is moved out of the old one.
    func chooseNotesFolder() {
        let currentDir = store.notesDirectory
        Task {
            guard
                let url = await FolderPicker.choose(
                    message: String(localized: "Choose the folder your notes are kept in."),
                    startingAt: currentDir)
            else { return }
            settings.notesFolder = AppPaths.contentFolderSetting(for: url, named: "Notes")
        }
    }

    func resetNotesFolder() {
        settings.notesFolder = nil
    }

    func openNotesFolder() {
        guard let fileURL = store.activeFileURL else {
            NSWorkspace.shared.open(store.notesDirectory)
            return
        }
        AppLauncher.showInFinder(fileURL)
    }

    func moveToTopRight() {
        windowController.moveToTopRight()
    }

    func keepWindowHeight() {
        guard fitsWindowToNote else { return }
        fitsWindowToNote = false
        saveFitsWindowToNote(false)
    }

    func fitWindowToNote() {
        guard !fitsWindowToNote else { return }
        fitsWindowToNote = true
        saveFitsWindowToNote(true)
        windowController.fitToEditor()
    }

    func updateSource(_ source: String) {
        closeHeadingMenu()
        store.updateSource(source)
    }

    func updateCounts(_ input: NoteEditorInput, _ characterCount: Int) {
        guard input == editorInput else { return }
        self.characterCount = characterCount
        wordCountTask?.cancel()
        wordCountTask = Task { [weak self] in
            let wordCount = await NoteWordCount.count(in: input.source)
            guard let self, !Task.isCancelled, input == editorInput else { return }
            self.wordCount = wordCount
        }
    }

    /// Id and epoch, not the whole input: comparing a long source on every caret move is not free.
    func updateFormatting(_ input: NoteEditorInput, _ formatting: NoteFormatting) {
        let current = editorInput
        guard input.id == current.id, input.epoch == current.epoch, formatting != self.formatting else {
            return
        }
        self.formatting = formatting
    }

    func format(_ action: NoteEditAction) {
        windowController.format(action)
    }

    /// Collapsing takes the heading button with it, so its menu cannot outlive it.
    func toggleFormattingBar() {
        guard showsFormattingBar else { return }
        closeHeadingMenu()
        // Explicit, because the chord changes this from outside any view's transaction.
        withAnimation(Self.barMotion) { isFormattingBarExpanded.toggle() }
        saveFormattingBarExpanded(isFormattingBarExpanded)
    }

    private static var barMotion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil : Theme.MenuMotion.chevronAnimation
    }

    func toggleHeadingMenu() {
        guard !headingMenuWasOpenAtPress else {
            headingMenuWasOpenAtPress = false
            return
        }
        guard !isHeadingMenuPresented else { return closeHeadingMenu() }
        isHeadingMenuPresented = true
        windowController.presentHeadingMenu(headingMenuController)
    }

    func chooseHeading(_ level: Int) {
        closeHeadingMenu()
        format(.setHeading(level: level))
    }

    func closeHeadingMenu() {
        guard isHeadingMenuPresented else { return }
        isHeadingMenuPresented = false
        headingMenuController.hide()
    }

    func noteWindowMouseDown() {
        headingMenuWasOpenAtPress = isHeadingMenuPresented
        closeHeadingMenu()
        closeActionsMenu()
    }

    func editorReady(_ textView: NoteTextView) {
        windowController.editorReady(textView)
    }

    private func request(_ presentation: Presentation) {
        guard settings.notesEnabled else { return }
        closeHeadingMenu()
        pendingPresentation = presentation
        guard loadTask == nil else { return }
        let generation = enablementGeneration
        loadTask = Task { [weak self] in
            guard let self else { return }
            let loaded =
                switch presentation {
                case .create(let source):
                    await store.create(source: source)
                case .daily:
                    await store.openOrCreateDailyNote()
                case .editor, .search, .note:
                    await store.start()
                }
            guard generation == enablementGeneration else {
                if !settings.notesEnabled { store.stop() }
                return
            }
            loadTask = nil
            guard loaded, settings.notesEnabled, !Task.isCancelled else { return }
            if case .create = presentation,
                pendingPresentation == presentation || pendingPresentation == .create(source: "")
            {
                pendingPresentation = .editor
            } else if presentation == .daily, pendingPresentation == .daily {
                pendingPresentation = .editor
            }
            guard let next = pendingPresentation else { return }
            pendingPresentation = nil
            await present(next)
        }
    }

    private func present(_ presentation: Presentation) async {
        switch presentation {
        case .editor:
            closeSwitcher()
            windowController.show(focusEditor: true)
        case .create(let source):
            await showEditor { await store.create(source: source) }
        case .daily:
            await showEditor { await store.openOrCreateDailyNote() }
        case .note(let id):
            await showEditor { await store.select(id) }
        case .search:
            // The switcher hangs off the note window, so that window has to exist first.
            windowController.show(focusEditor: false)
            openSwitcher()
        }
    }

    /// Shown only if the change landed and no newer show or hide claimed the window meanwhile.
    private func showEditor(after change: () async -> Bool) async {
        let generation = presentationGeneration
        guard await change(), settings.notesEnabled, !Task.isCancelled,
            generation == presentationGeneration
        else { return }
        closeSwitcher()
        windowController.show(focusEditor: true)
    }

    /// A newer show or hide retires an older operation's right to put what it loaded on screen.
    private func permitsCompletion(_ generation: Int) -> Bool {
        windowController.isVisible && generation == presentationGeneration
    }

    /// One collection operation at a time: a newer request cancels and supersedes an in-flight one.
    private func runOperation(_ body: @escaping @MainActor (Int) async -> Void) {
        operationTask?.cancel()
        operationID &+= 1
        let id = operationID
        let generation = presentationGeneration
        operationTask = Task { [weak self] in
            guard let self else { return }
            await body(generation)
            if self.operationID == id { self.operationTask = nil }
        }
    }

    private func present(_ issue: NotesStore.Issue, generation: Int) {
        guard issueTask == nil else {
            pendingIssue = (issue, generation)
            return
        }
        issueTask = Task { [weak self] in
            guard let self else { return }
            switch issue {
            case .load(let failure):
                let retry = await core.reportFailure(
                    title: String(localized: "Couldn't Open Note"),
                    message: failure.localizedDescription,
                    symbol: "text.page",
                    recovery: String(localized: "Retry"))
                if retry { _ = await store.reload() }
            case .save(let failure):
                if case .externalConflict = failure {
                    // Show conflicts only while open; the banner stays latched.
                    if generation == enablementGeneration,
                        windowController.isVisible,
                        store.shouldPresentConflict(failure, notesEnabled: settings.notesEnabled)
                    {
                        windowController.show(focusEditor: true)
                    }
                    break
                }
                let retry = await core.reportFailure(
                    title: String(localized: "Couldn't Save Note"),
                    message: failure.localizedDescription,
                    symbol: "text.page",
                    recovery: String(localized: "Retry"))
                if retry { await store.retrySave() }
            case .operation(let failure):
                _ = await core.reportFailure(
                    title: String(localized: "Couldn't Update Note"),
                    message: failure.localizedDescription,
                    symbol: "text.page",
                    recovery: nil)
            }
            issueTask = nil
            if let pendingIssue {
                self.pendingIssue = nil
                present(pendingIssue.issue, generation: pendingIssue.generation)
            }
        }
    }
}
