import Foundation

/// A screen to return to, held with enough state that going back looks like never having left.
struct PaletteFrame: Equatable {
    let mode: PaletteMode
    let query: String
    let selection: Int
    var rowID: String?
    var snippetFolderPath: String?
}

@MainActor
@Observable
final class PaletteState {
    var mode: PaletteMode = .launcher { didSet { restoredSelection = nil } }
    /// The screens below `mode`, innermost last: a summon starts a new one, navigating pushes on.
    private(set) var backStack: [PaletteFrame] = []
    var query: String = "" { didSet { restoredSelection = nil } }
    @ObservationIgnored private(set) var restoredSelection: Int? {
        didSet { restoredRowID = nil }
    }
    @ObservationIgnored private var restoredRowID: String?
    @ObservationIgnored var navigationRowID: ((PaletteMode, String, Int) -> String?)?
    enum WidgetCommandAction: Equatable {
        case selectSlot(Int)
        case activateItem(Int)
        case resize(Int)
        case reorder(Int)
        case configure
        case refresh
        case remove
        case openActions
    }

    var selection: Int = 0
    var selectedWidgetIndex: Int?
    var widgetPageByID: [String: Int] = [:]
    private(set) var widgetCommandAction: WidgetCommandAction?
    private(set) var widgetCommandToken = UUID()
    private(set) var optionCommandHeld = false
    /// True while an IME holds marked text, which leaves `query` empty. The panel publishes it.
    var isComposing = false
    var clipboardFilter: ClipboardFilter = .all {
        didSet { if oldValue != clipboardFilter { restoredSelection = nil } }
    }
    var fileSearchFilter: FileSearchFilter = .all
    var emojiCategoryFilter: EmojiCategoryFilter = .all
    var emojiShowingAIResults = false
    var snippetFolderPath: String? {
        didSet { if oldValue != snippetFolderPath { selection = 0; restoredSelection = nil } }
    }
    /// Nil means the configured default; zoom only overrides it for this picker session.
    var emojiGridColumnsOverride: EmojiGridColumns?
    /// Ordering out leaves the SwiftUI tree mounted, so a media preview needs this to stop playing.
    private(set) var isVisible = false
    /// Changes every time the palette is shown so the search field can re-focus.
    var focusToken = UUID()
    /// Bumped when a screen opens fresh, so its list lands again even when nothing else changed.
    var resetToken = UUID()
    /// Bumped when an action reorders the list, so the highlight scrolls back into view.
    var followToken = UUID()
    /// Bumped when an action rewrites the query, so the field lands with the caret after it.
    private(set) var queryRewriteToken = UUID()
    /// ⇧⌘P is intercepted before AppKit's `runPageLayout:` so it works even while a menu is open.
    private(set) var pinChordToken = UUID()
    /// AppKit binds ⌘. to `cancelOperation:`, so the field editor eats it before `onKeyPress`.
    private(set) var stopChordToken = UUID()
    /// Bumped when AppKit resolves ⌘1…⌘0 to a slot index from the physical number row.
    private(set) var favoriteSlotToken = UUID()
    private(set) var favoriteSlotIndex: Int?
    /// Bumped for ⌘0 / ⌘+ / ⌘-, which the panel claims before the field editor can.
    private(set) var emojiGridZoomToken = UUID()
    private(set) var emojiGridZoom: EmojiGridZoom?
    var forceExpanded = false
    /// The paste target, mirrored on every show; `prepare` resets the screen, not this.
    var pasteTarget: PasteTarget?
    /// Values typed into a row's inline argument fields, keyed by `argumentKey`.
    var commandArguments: [String: String] = [:]
    struct ArgumentRequest: Equatable {
        // Reopening the same command can coalesce both writes into one SwiftUI update.
        let id = UUID()
        let entryID: String
        let focus: UUID
        let query: String
    }

    private(set) var pendingArgument: ArgumentRequest?
    var pendingArgumentEntryID: String? {
        get { pendingArgument?.entryID }
        set {
            pendingArgument = newValue.map {
                ArgumentRequest(entryID: $0, focus: focusToken, query: query)
            }
        }
    }
    /// The row a shortcut opened root search onto, listed alone while the query is its name.
    var argumentEntryID: String?
    /// True once ⌘ has been *held*, which numbers the favorite rows. The panel is the only writer.
    private(set) var commandHeld = false
    /// A chord is a tap, so the numbering waits out the tap before it claims the trailing labels.
    @ObservationIgnored private var commandHoldTask: Task<Void, Never>?
    /// Set by a chord: the numbering stays hidden until ⌘ is let go.
    @ObservationIgnored private var commandChorded = false
    /// True while a form field owns the keyboard, so the palette's own text keys stay out of it.
    private(set) var isEditingField = false
    /// True while a control inside a screen has a list open, which owns the arrows and ↵ whole.
    private(set) var isControlListOpen = false
    /// Bumped when a press lands outside an open control list, which is how the list learns of it.
    private(set) var controlListDismissToken = UUID()
    /// True only once the pointer has moved of its own accord; untracked, so it never re-renders.
    @ObservationIgnored private(set) var hoverHighlightArmed = false
    /// Bumped when the highlight drops, so a lit row clears even though the pointer never left it.
    private(set) var hoverDisarmToken = UUID()
    /// Where the pointer stood when the list last moved on its own; movement is measured from here.
    @ObservationIgnored private var hoverAnchor: CGPoint = .zero
    /// True while a palette menu is open. See docs/features/palette.md#menu-open-input-freeze.
    @ObservationIgnored var menuOpen = false { didSet { onMenuOpenChanged?(menuOpen) } }
    var menuQuery = ""
    /// Fired when `menuOpen` flips, so the panel can hide the caret without a focus swap.
    @ObservationIgnored var onMenuOpenChanged: ((Bool) -> Void)?
    /// A fresh presentation resets a long popover to the row it opens with.
    private(set) var menuPresentationToken = UUID()
    @ObservationIgnored private var menuSourceGeneration: UInt64?
    @ObservationIgnored private var menuSourceRowID: String?
    private(set) var openWithToken = UUID()
    @ObservationIgnored private var pendingOpenWithURL: URL?

    func presentOpenWith(for url: URL) {
        pendingOpenWithURL = url
        openWithToken = UUID()
    }

    func consumePendingOpenWithURL() -> URL? {
        let url = pendingOpenWithURL
        pendingOpenWithURL = nil
        return url
    }

    func noteVisible(_ visible: Bool) {
        isVisible = visible
        if !visible {
            pendingArgumentEntryID = nil
            menuOpen = false
            menuQuery = ""
            selectedWidgetIndex = nil
            optionCommandHeld = false
        }
    }

    enum KeyOwner {
        case inputMethod, menu, controlList, palette
    }

    func keyOwner(markedText: Bool) -> KeyOwner {
        if markedText { return .inputMethod }
        // The menu has its own editor; the palette's composition flag belongs to its parent.
        if menuOpen { return .menu }
        return isControlListOpen ? .controlList : .palette
    }

    func acceptsFocus(_ token: UUID) -> Bool {
        isVisible && token == focusToken && !menuOpen && !isControlListOpen
    }

    func consumeArgumentRequest(
        _ request: ArgumentRequest, selectedEntryID: String?, canFocus: Bool, focus: () -> Void
    ) {
        guard pendingArgument == request else { return }
        pendingArgument = nil
        guard canFocus, acceptsFocus(request.focus), query == request.query,
            selectedEntryID == request.entryID
        else { return }
        focus()
    }

    func routeTab(markedText: Bool, backwards: Bool, advance: (Bool) -> Void) -> Bool {
        switch keyOwner(markedText: markedText) {
        case .inputMethod: return false
        case .controlList, .menu: return true
        case .palette:
            advance(backwards)
            return true
        }
    }

    enum PanelReturnRoute: Equatable {
        case passThrough
        case consume
        case submit
    }

    static func resolvePanelReturn(
        keyOwner: KeyOwner,
        isFormEditor: Bool,
        commandOnly: Bool,
        isRepeat: Bool,
        canSubmit: Bool
    ) -> PanelReturnRoute? {
        switch keyOwner {
        case .inputMethod, .controlList: return .passThrough
        case .menu: return .consume
        case .palette: break
        }
        guard isFormEditor, commandOnly else { return nil }
        return !isRepeat && canSubmit ? .submit : .consume
    }

    // Nil passes a non-editor chord on to the panel's other handlers.
    func routePanelReturn(
        markedText: Bool, commandOnly: Bool, isRepeat: Bool, isFormEditor: Bool? = nil,
        submission: () -> (enabled: Bool, submit: @MainActor () -> Void)?
    ) -> Bool? {
        let owner = keyOwner(markedText: markedText)
        let formEditor = isFormEditor ?? mode.isNativeEditor
        let action =
            (owner == .palette && formEditor && commandOnly && !isRepeat) ? submission() : nil
        guard let route = Self.resolvePanelReturn(
            keyOwner: owner,
            isFormEditor: formEditor,
            commandOnly: commandOnly,
            isRepeat: isRepeat,
            canSubmit: action?.enabled == true
        ) else { return nil }
        switch route {
        case .passThrough: return false
        case .consume: return true
        case .submit:
            action?.submit()
            return true
        }
    }

    var canGoBack: Bool { !backStack.isEmpty }

    private var currentFrame: PaletteFrame {
        PaletteFrame(
            mode: mode, query: query, selection: selection,
            rowID: navigationRowID?(mode, query, selection), snippetFolderPath: snippetFolderPath)
    }

    func restoredIndex(in rowIDs: [String]) -> Int? {
        if let restoredRowID { return rowIDs.firstIndex(of: restoredRowID) }
        return restoredSelection.map { min($0, max(rowIDs.count - 1, 0)) }
    }

    func prepare(mode: PaletteMode) {
        backStack.removeAll()
        replace(mode: mode)
    }

    /// Swap the screen in place, leaving whatever it was opened over still behind it.
    func replace(mode: PaletteMode) {
        openScreen(mode)
        selectedWidgetIndex = nil
        resetToken = UUID()
    }

    func push(mode: PaletteMode) {
        if !self.mode.isNativeEditor { backStack.append(currentFrame) }
        replace(mode: mode)
    }

    func pop(preservingSelection: Bool = false) -> Bool {
        guard let frame = backStack.popLast() else { return false }
        openScreen(frame.mode)
        query = frame.query
        snippetFolderPath = frame.snippetFolderPath
        selection = frame.selection
        restoredSelection = preservingSelection || frame.rowID != nil ? frame.selection : nil
        restoredRowID = frame.rowID
        // Not `resetToken`: landing the list again would throw away the selection restored here.
        followToken = UUID()
        return true
    }

    /// Pops nested sub-screens, or lands on blank root search (the compact bar in compact mode).
    @discardableResult
    func goBackOrReturnToRoot() -> Bool {
        if let parent = backStack.last, parent.mode != .launcher {
            return pop()
        }
        guard mode != .launcher else { return false }
        prepare(mode: .launcher)
        return true
    }

    /// Tab's step deeper into the ring: the screen crossed from is the step back, query and all.
    func pushCarryingQuery(mode: PaletteMode) {
        backStack.append(currentFrame)
        self.mode = mode
        isComposing = false
        isControlListOpen = false
        focusToken = UUID()
    }

    @discardableResult
    func popSnippetFolder() -> Bool {
        guard let current = snippetFolderPath else { return false }
        let parts = current.split(separator: "/")
        snippetFolderPath = parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil
        return true
    }

    /// The search field is one line, so pasted line breaks become spaces; true when it rewrote.
    func collapseQueryLineBreaks() -> Bool {
        guard query.contains(where: \.isNewline) else { return false }
        query = query.split(whereSeparator: \.isNewline).joined(separator: " ")
        return true
    }

    /// Tab closing the ring on the launcher, which is its root: nothing is left behind it.
    func resetNavigation() {
        backStack.removeAll()
        isComposing = false
        isControlListOpen = false
        focusToken = UUID()
    }

    private func openScreen(_ mode: PaletteMode) {
        self.mode = mode
        query = ""
        selection = 0
        isComposing = false
        isEditingField = false
        isControlListOpen = false
        commandArguments = [:]
        pendingArgumentEntryID = nil
        argumentEntryID = nil
        clipboardFilter = .all
        fileSearchFilter = .all
        emojiCategoryFilter = .all
        emojiShowingAIResults = false
        snippetFolderPath = nil
        emojiGridColumnsOverride = nil
        forceExpanded = false
        dropHoverHighlight()
        menuOpen = false
        menuQuery = ""
        focusToken = UUID()
    }

    /// Long enough that ⌘↵ or ⌘K never flashes the numbering, short enough to feel like a reveal.
    /// 150 ms: a chord completes well inside it, and a deliberate ⌘ hold shows digits immediately.
    private static let commandHoldDelay = Duration.milliseconds(150)

    /// U+0001 can't appear in an entry id or an argument name, so the halves stay unambiguous.
    nonisolated static func argumentKey(_ entryID: String, _ name: String) -> String {
        entryID + "\u{1}" + name
    }

    func notePinChord() {
        pinChordToken = UUID()
    }

    func noteStopChord() {
        stopChordToken = UUID()
    }

    func noteMenuPresentation(generation: UInt64, rowID: String?) {
        menuPresentationToken = UUID()
        menuSourceGeneration = generation
        menuSourceRowID = rowID
    }

    // A filter can outlive several result updates, even before the key handler runs.
    func resolveSelection<T>(generation: UInt64, rowID: String?, resolve: () -> T?) -> T? {
        if menuOpen {
            guard isVisible, generation == menuSourceGeneration, rowID == menuSourceRowID else {
                return nil
            }
        }
        return resolve()
    }

    enum ModelMenuRow<ID: Equatable>: Equatable {
        case loading
        case configure
        case model(ID)

        var modelID: ID? {
            if case .model(let id) = self { return id }
            return nil
        }
    }

    /// Derives rows, titles and options from one catalog sample so they cannot diverge.
    struct ModelMenuSnapshot<Option: Identifiable> {
        let rows: [ModelMenuRow<Option.ID>]
        let titles: [String]
        let options: [Option]
        let isLoading: Bool

        init(
            options: [Option], isLoading: Bool, loadingTitle: String, configureTitle: String,
            title: (Option) -> String
        ) {
            self.options = options
            self.isLoading = isLoading
            var rows: [ModelMenuRow<Option.ID>] = []
            var titles: [String] = []
            if isLoading {
                rows.append(.loading)
                titles.append(loadingTitle)
            }
            for option in options {
                rows.append(.model(option.id))
                titles.append(title(option))
            }
            if rows.isEmpty {
                rows.append(.configure)
                titles.append(configureTitle)
            }
            self.rows = rows
            self.titles = titles
        }

        func visibleRows(matching predicate: (String) -> Bool) -> [ModelMenuRow<Option.ID>] {
            zip(rows, titles).compactMap { row, title in
                predicate(title) ? row : nil
            }
        }

        func visibleIDs(matching predicate: (String) -> Bool) -> [Option.ID?] {
            visibleRows(matching: predicate).map(\.modelID)
        }
    }

    struct MenuHighlight {
        var row: Int { didSet { moved = true } }
        private(set) var moved = false

        func refreshedRow<ID: Equatable>(previous: [ID?], current: [ID?], preferred: Int) -> Int {
            guard moved, previous.indices.contains(row), let choice = previous[row] else {
                return preferred
            }
            // A removed choice must not hand Return to its replacement.
            return current.firstIndex(of: choice) ?? -1
        }
    }

    // The live catalog may have changed before the displayed menu gets its refresh.
    func dispatchModel<Option: Identifiable>(
        at row: Int, displayed: [Option.ID?], current: [Option], select: (Option) -> Void
    ) {
        guard displayed.indices.contains(row), let id = displayed[row],
            let option = current.first(where: { $0.id == id })
        else { return }
        select(option)
    }

    func dispatchModel<Option: Identifiable>(
        at row: Int, displayed: [ModelMenuRow<Option.ID>], current: () -> [Option],
        selectConfigure: () -> Void, selectModel: (Option) -> Void
    ) {
        guard displayed.indices.contains(row) else { return }
        switch displayed[row] {
        case .loading:
            return
        case .configure:
            selectConfigure()
        case .model(let id):
            guard let option = current().first(where: { $0.id == id }) else { return }
            selectModel(option)
        }
    }

    func publishModelRefresh(presentation: UUID, focus: UUID, publish: () -> Void) {
        guard !Task.isCancelled, isVisible, menuOpen, mode == .ai,
            menuPresentationToken == presentation, focusToken == focus
        else { return }
        publish()
    }

    func rewriteQuery(_ text: String) {
        query = text
        queryRewriteToken = UUID()
    }

    func preserveSelection() {
        restoredSelection = selection
    }

    func noteFavoriteSlot(_ index: Int) {
        favoriteSlotIndex = index
        favoriteSlotToken = UUID()
    }

    func noteWidgetAction(_ action: WidgetCommandAction) {
        widgetCommandAction = action
        widgetCommandToken = UUID()
    }

    func noteWidgetModifiers(optionCommand: Bool) {
        guard optionCommand != optionCommandHeld else { return }
        optionCommandHeld = optionCommand
    }

    func noteEmojiGridZoom(_ zoom: EmojiGridZoom) {
        emojiGridZoom = zoom
        emojiGridZoomToken = UUID()
    }

    func noteCommandHeld(_ held: Bool) {
        commandHoldTask?.cancel()
        commandHoldTask = nil
        guard held else {
            commandHeld = false
            commandChorded = false
            return
        }
        guard !commandHeld, !commandChorded else { return }
        commandHoldTask = Task { [weak self] in
            try? await Task.sleep(for: Self.commandHoldDelay)
            guard !Task.isCancelled else { return }
            self?.commandHeld = true
        }
    }

    /// A chord's own work, such as Settings starting up, can outlast the hold delay.
    func noteCommandChord() {
        commandHoldTask?.cancel()
        commandHoldTask = nil
        commandChorded = true
        commandHeld = false
    }

    func noteEditingField(_ editing: Bool) {
        guard editing != isEditingField else { return }
        isEditingField = editing
    }

    /// Set by a control whose own list is up; the palette leaves every navigation key to it.
    func noteControlListOpen(_ open: Bool) {
        guard open != isControlListOpen else { return }
        isControlListOpen = open
    }

    func dismissControlList() {
        guard isControlListOpen else { return }
        if mode != .extensionCommand {
            isControlListOpen = false
            return
        }
        controlListDismissToken = UUID()
    }

    func notePointerMoved(to location: CGPoint) {
        guard !hoverHighlightArmed, HoverArming.isDeliberate(location, from: hoverAnchor) else {
            return
        }
        hoverHighlightArmed = true
    }

    /// Movement is measured from where the pointer stands now: drift is not a new choice.
    func disarmHoverHighlight(pointerAt location: CGPoint) {
        hoverAnchor = location
        dropHoverHighlight()
    }

    private func dropHoverHighlight() {
        guard hoverHighlightArmed else { return }
        hoverHighlightArmed = false
        hoverDisarmToken = UUID()
    }
}
