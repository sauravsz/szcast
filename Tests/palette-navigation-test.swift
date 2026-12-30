import CoreGraphics
import Foundation

/// Going back has to look like never having left: same screen, same query, same row.
@main
@MainActor
struct PaletteNavigationTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func searchingLauncher() -> PaletteState {
        let vm = PaletteState()
        vm.prepare(mode: .launcher)
        vm.query = "clipboard"
        vm.selection = 3
        return vm
    }

    static func focusAndSelectionOwnership() {
        let vm = searchingLauncher()
        vm.noteVisible(true)
        let first = vm.focusToken
        expect(vm.acceptsFocus(first), "first summon accepts immediate typing")
        vm.navigationRowID = { mode, query, index in
            mode == .launcher && query == "clipboard" && index == 3 ? "selected" : nil
        }
        vm.push(mode: .clipboard)
        expect(!vm.acceptsFocus(first), "push invalidates deferred search focus")
        let nested = vm.focusToken
        expect(vm.pop(), "return from nested screen")
        expect(!vm.acceptsFocus(nested), "a closed screen cannot reclaim focus")
        expect(vm.query == "clipboard", "back restores the original query")
        expect(vm.restoredIndex(in: ["selected", "other"]) == 0, "selection follows the surviving row ID")
        expect(vm.restoredIndex(in: ["other"]) == nil, "removed row never activates its former neighbor")
        vm.query = "next"
        expect(vm.restoredIndex(in: ["selected"]) == nil, "typing releases the old identity")

        let token = vm.focusToken
        vm.menuOpen = true
        expect(vm.keyOwner(markedText: false) == .menu && !vm.acceptsFocus(token), "menu owns input")
        vm.menuQuery = "x"
        expect(vm.query == "next", "menu typing leaves the underlying query alone")
        expect(vm.keyOwner(markedText: true) == .inputMethod, "marked Return cannot invoke a menu item")
        vm.menuOpen = false
        vm.noteControlListOpen(true)
        expect(vm.keyOwner(markedText: false) == .controlList, "open control list owns navigation")
        expect(!vm.acceptsFocus(token), "pending caret work cannot steal control-list focus")
        vm.noteControlListOpen(false)
        vm.isComposing = true
        expect(vm.keyOwner(markedText: false) == .palette, "stale composition flag loses to live markedText")
        expect(vm.keyOwner(markedText: true) == .inputMethod, "live marked text blocks row submission")
        vm.isComposing = false
        expect(vm.keyOwner(markedText: false) == .palette, "composition ends without a second command")
        vm.noteVisible(false)
        expect(!vm.acceptsFocus(token), "hidden panel refuses deferred focus")
        vm.prepare(mode: .launcher)
        vm.noteVisible(true)
        expect(!vm.acceptsFocus(token) && vm.acceptsFocus(vm.focusToken), "only the fresh summon owns focus")
        expect(
            vm.menuQuery.isEmpty && vm.query.isEmpty && !vm.menuOpen,
            "fresh summon has no stale menu or query")
    }

    static func deferredInputRaces() {
        let vm = searchingLauncher()
        vm.noteVisible(true)
        var focuses = 0
        vm.pendingArgumentEntryID = "A"
        guard let first = vm.pendingArgument else { expect(false, "argument request created"); return }
        vm.consumeArgumentRequest(first, selectedEntryID: "B", canFocus: true) { focuses += 1 }
        expect(focuses == 0 && vm.pendingArgument == nil, "a new row never inherits deferred focus")
        vm.pendingArgumentEntryID = "A"
        guard let reopened = vm.pendingArgument else { expect(false, "argument request renewed"); return }
        for request in [first, reopened, reopened] {
            vm.consumeArgumentRequest(request, selectedEntryID: "A", canFocus: true) { focuses += 1 }
        }
        expect(focuses == 1 && vm.pendingArgument == nil, "only the new request focuses, and only once")

        vm.prepare(mode: .ai)
        vm.menuOpen = true
        vm.noteMenuPresentation(generation: 4, rowID: "A")
        let oldPresentation = vm.menuPresentationToken
        let focus = vm.focusToken
        vm.menuOpen = false
        vm.noteMenuPresentation(generation: 4, rowID: "A")
        vm.menuOpen = true
        var updates = 0
        var highlight = PaletteState.MenuHighlight(row: 0)
        highlight.row = 1
        vm.publishModelRefresh(presentation: oldPresentation, focus: focus) {
            updates += 1
            highlight.row = 0
        }
        expect(updates == 0 && highlight.row == 1, "reopening the menu retires the original refresh")
        let presentation = vm.menuPresentationToken
        vm.publishModelRefresh(presentation: presentation, focus: focus) {
            updates += 1
            highlight.row = highlight.refreshedRow(previous: ["A", "B"], current: ["B", "A"], preferred: 1)
        }
        expect(updates == 1 && highlight.row == 0, "current refresh follows the highlighted model ID")
        let removed = highlight.refreshedRow(previous: ["B"], current: ["A"], preferred: 0)
        expect(removed == -1, "a removed model cannot transfer Return to its replacement")
        vm.prepare(mode: .ai)
        vm.menuOpen = true
        vm.publishModelRefresh(presentation: presentation, focus: focus) { updates += 1 }
        expect(updates == 1, "a previous focus epoch cannot publish a refresh")

        vm.prepare(mode: .launcher)
        vm.noteMenuPresentation(generation: 10, rowID: "A")
        vm.menuOpen = true
        var dispatched: [String] = []
        func dispatch(_ generation: UInt64, _ id: String) {
            let target = vm.resolveSelection(generation: generation, rowID: id) { id }
            if let target { dispatched.append(target) }
        }
        dispatch(11, "B")
        dispatch(10, "B")
        dispatch(11, "A")
        dispatch(10, "A")
        expect(dispatched == ["A"], "a filter shortcut uses only its original row and snapshot")
        vm.menuOpen = false
        dispatch(11, "B")
        expect(dispatched == ["A", "B"], "closing the filter releases its stamp")
    }

    static func modelDispatchBeforeRefresh() {
        struct Option: Identifiable, Equatable {
            let id: String
            let title: String
        }
        let vm = PaletteState()
        let first = Option(id: "A", title: "Shared")
        let selected = Option(id: "B", title: "Shared")
        let replacement = Option(id: "C", title: "Shared")
        let updated = Option(id: "B", title: "Updated")
        let displayed = [first.id, selected.id]
        var dispatched: [Option] = []
        func activate(_ row: Int, visible: [String?], current: [Option]) {
            vm.dispatchModel(at: row, displayed: visible, current: current) { dispatched.append($0) }
        }

        activate(1, visible: displayed, current: [first, selected])
        expect(dispatched == [selected], "the displayed model dispatches exactly once")
        activate(1, visible: displayed, current: [first, replacement])
        expect(dispatched == [selected], "removal before refresh dispatches neither B nor its replacement")
        activate(1, visible: displayed, current: [updated, first])
        expect(dispatched == [selected, updated], "reorder before refresh dispatches the current B once")

        dispatched.removeAll()
        activate(0, visible: [nil, selected.id], current: [first, selected])
        activate(0, visible: [selected.id], current: [replacement])
        activate(-1, visible: displayed, current: [first, selected])
        activate(0, visible: [], current: [first])
        expect(dispatched.isEmpty, "loading, removed, cleared and non-model rows cannot select a model")
        activate(1, visible: [nil, selected.id], current: [first, updated])
        activate(0, visible: [selected.id], current: [first, updated])
        expect(dispatched == [updated, updated], "filtered B works with and without the loading row")
    }

    static func modelMenuSnapshotRegression() {
        struct Option: Identifiable, Equatable {
            let id: String
            let title: String
        }
        let vm = PaletteState()
        let modelA = Option(id: "A", title: "Alpha")
        let modelB = Option(id: "B", title: "Beta")
        let updatedB = Option(id: "B", title: "Beta Updated")
        var reads = 0
        func readCatalog() -> [Option] {
            reads += 1
            return reads == 1 ? [modelB, modelA] : [modelA]
        }

        var dispatched: [Option] = []
        var configured = 0
        func activate(
            _ row: Int, in rows: [PaletteState.ModelMenuRow<String>], current: () -> [Option]
        ) {
            vm.dispatchModel(
                at: row, displayed: rows, current: current,
                selectConfigure: { configured += 1 },
                selectModel: { dispatched.append($0) })
        }

        let initial = PaletteState.ModelMenuSnapshot(
            options: readCatalog(), isLoading: false,
            loadingTitle: "Loading models…", configureTitle: "Configure AI", title: \.title)
        expect(reads == 1, "snapshot construction reads the catalog exactly once")
        expect(
            initial.rows == [.model("B"), .model("A")] && initial.titles == ["Beta", "Alpha"],
            "snapshot rows and titles match the single sample order")
        activate(0, in: initial.visibleRows { _ in true }, current: { readCatalog() })
        expect(
            reads == 2 && dispatched.isEmpty && configured == 0,
            "activating stale displayed B against divergent live [A] dispatches nothing")

        let sole = PaletteState.ModelMenuSnapshot(
            options: [modelB], isLoading: false,
            loadingTitle: "Loading models…", configureTitle: "Configure AI", title: \.title)
        activate(0, in: sole.visibleRows { _ in true }, current: { [] })
        expect(
            dispatched.isEmpty && configured == 0,
            "removed sole option B never falls back to a cached action or Configure AI")

        let configureOnly = PaletteState.ModelMenuSnapshot<Option>(
            options: [], isLoading: false,
            loadingTitle: "Loading models…", configureTitle: "Configure AI", title: \.title)
        expect(
            configureOnly.rows == [.configure] && configureOnly.titles == ["Configure AI"],
            "empty non-loading snapshot emits Configure AI explicitly")
        var configureCatalogReads = 0
        activate(0, in: configureOnly.visibleRows { _ in true }, current: {
            configureCatalogReads += 1
            return [modelA]
        })
        expect(
            configured == 1 && dispatched.isEmpty && configureCatalogReads == 0,
            "Configure AI dispatches configure without reading live modelOptions")

        let loadingOnly = PaletteState.ModelMenuSnapshot<Option>(
            options: [], isLoading: true,
            loadingTitle: "Loading models…", configureTitle: "Configure AI", title: \.title)
        expect(
            loadingOnly.rows == [.loading] && loadingOnly.titles == ["Loading models…"],
            "empty loading snapshot emits only the loading row")
        var loadingCatalogReads = 0
        activate(0, in: loadingOnly.visibleRows { _ in true }, current: {
            loadingCatalogReads += 1
            return [modelA]
        })
        activate(0, in: loadingOnly.visibleRows { _ in true }, current: {
            loadingCatalogReads += 1
            return []
        })
        expect(
            configured == 1 && dispatched.isEmpty && loadingCatalogReads == 0,
            "loading row never dispatches or reads live modelOptions")

        let loadingWithModels = PaletteState.ModelMenuSnapshot(
            options: [modelB, modelA], isLoading: true,
            loadingTitle: "Loading models…", configureTitle: "Configure AI", title: \.title)
        let allRows = loadingWithModels.visibleRows { _ in true }
        activate(0, in: allRows, current: { [modelA, updatedB] })
        expect(dispatched.isEmpty && configured == 1, "loading prefix row is ignored")
        activate(1, in: allRows, current: { [modelA, updatedB] })
        expect(dispatched == [updatedB], "reordering [B, A] -> [A, B] dispatches current B once")

        let betaQuery = ActionMenuSearchQuery("  bt ")
        let loadingQuery = ActionMenuSearchQuery("load")
        let emptyQuery = ActionMenuSearchQuery("   ")
        let betaOnly = loadingWithModels.visibleRows { betaQuery.isEmpty || betaQuery.score($0) != nil }
        let loadingMatch = loadingWithModels.visibleRows { loadingQuery.isEmpty || loadingQuery.score($0) != nil }
        let allMatch = loadingWithModels.visibleRows { emptyQuery.isEmpty || emptyQuery.score($0) != nil }
        expect(
            betaOnly == [.model("B")] && loadingMatch == [.loading]
                && allMatch == [.loading, .model("B"), .model("A")],
            "ActionMenuSearchQuery filtering keeps titles and row identities aligned")
        activate(0, in: loadingMatch, current: { [modelA, updatedB] })
        activate(0, in: betaOnly, current: { [modelA, updatedB] })
        expect(dispatched == [updatedB, updatedB], "filtered model row dispatches current B once")

        let unmovedHighlight = PaletteState.MenuHighlight(row: 0)
        expect(
            unmovedHighlight.refreshedRow(
                previous: initial.visibleIDs { _ in true },
                current: [modelA.id], preferred: 0) == 0,
            "unmoved highlight adopts preferred row when catalog refreshes")

        var highlight = PaletteState.MenuHighlight(row: 0)
        highlight.row = 0
        expect(
            highlight.refreshedRow(
                previous: loadingOnly.visibleIDs { _ in true },
                current: initial.visibleIDs { _ in true }, preferred: 1) == 1,
            "refreshing from loading row adopts preferred model row")
        expect(
            highlight.refreshedRow(
                previous: configureOnly.visibleIDs { _ in true },
                current: initial.visibleIDs { _ in true }, preferred: 0) == 0,
            "refreshing from Configure AI adopts preferred model row")
        expect(
            highlight.refreshedRow(
                previous: sole.visibleIDs { _ in true },
                current: [modelA.id], preferred: 0) == -1,
            "refreshing away from removed B never selects replacement A")
    }

    static func formDispatch() {
        let vm = PaletteState()
        vm.prepare(mode: .snippetEditor)
        vm.noteVisible(true)
        var submissions = 0
        func submit(enabled: Bool, marked: Bool = false, repeating: Bool = false) -> Bool? {
            vm.routePanelReturn(markedText: marked, commandOnly: true, isRepeat: repeating) {
                (enabled, { submissions += 1 })
            }
        }
        expect(submit(enabled: false) == true && submissions == 0, "disabled save is swallowed")
        expect(submit(enabled: true, marked: true) == false && submissions == 0, "IME owns Return")
        expect(submit(enabled: true, repeating: true) == true && submissions == 0, "repeat does not submit")
        expect(submit(enabled: true) == true && submissions == 1, "enabled save is dispatched once")

        expect(
            PaletteState.resolvePanelReturn(
                keyOwner: .inputMethod, isFormEditor: true, commandOnly: true,
                isRepeat: false, canSubmit: true) == .passThrough,
            "IME always passes Return through")
        expect(
            PaletteState.resolvePanelReturn(
                keyOwner: .controlList, isFormEditor: true, commandOnly: true,
                isRepeat: false, canSubmit: true) == .passThrough,
            "open control list passes Return through")
        expect(
            PaletteState.resolvePanelReturn(
                keyOwner: .menu, isFormEditor: false, commandOnly: false,
                isRepeat: false, canSubmit: false) == .consume,
            "open menu consumes panel Return")
        expect(
            PaletteState.resolvePanelReturn(
                keyOwner: .palette, isFormEditor: false, commandOnly: true,
                isRepeat: false, canSubmit: true) == nil,
            "non-editor chords stay eligible for other handlers")
        expect(
            PaletteState.resolvePanelReturn(
                keyOwner: .palette, isFormEditor: true, commandOnly: true,
                isRepeat: false, canSubmit: true) == .submit,
            "enabled form editor submits on fresh Cmd-Return")
        expect(
            PaletteState.resolvePanelReturn(
                keyOwner: .palette, isFormEditor: true, commandOnly: true,
                isRepeat: true, canSubmit: true) == .consume,
            "repeated Cmd-Return is consumed without resubmitting")
        expect(
            PaletteState.resolvePanelReturn(
                keyOwner: .palette, isFormEditor: true, commandOnly: true,
                isRepeat: false, canSubmit: false) == .consume,
            "disabled form editor consumes Cmd-Return")

        var moves: [Bool] = []
        func tab(_ backwards: Bool, marked: Bool = false) -> Bool {
            vm.routeTab(markedText: marked, backwards: backwards) { moves.append($0) }
        }
        expect(tab(false) && tab(true), "Tab and Shift-Tab reach the form")
        vm.noteControlListOpen(true)
        expect(tab(false) && submit(enabled: true) == false, "control list takes precedence")
        vm.noteControlListOpen(false)
        vm.menuOpen = true
        expect(tab(true) && submit(enabled: true) == true, "menu consumes form keys")
        vm.menuOpen = false
        expect(!tab(false, marked: true), "marked text leaves Tab to the input method")
        expect(moves == [false, true] && submissions == 1, "no extra traversal or submission")
    }

    static func main() {
        focusAndSelectionOwnership()
        deferredInputRaces()
        modelDispatchBeforeRefresh()
        modelMenuSnapshotRegression()
        formDispatch()
        openingDisarmed()
        deliberateMovementArms()
        scrollingDisarms()
        driftDoesNotRearm()
        theDisarmTokenClearsLitRows()

        let vm = searchingLauncher()
        expect(!vm.canGoBack, "a prepared screen is a root with nothing behind it")

        vm.push(mode: .clipboard)
        expect(
            vm.mode == .clipboard && vm.query.isEmpty && vm.selection == 0,
            "a pushed screen opens as fresh as a prepared one")
        expect(vm.canGoBack, "the screen it was pushed over is still there to return to")

        vm.emojiCategoryFilter = .pinned
        vm.emojiGridColumnsOverride = .six

        expect(vm.pop(), "a pushed screen has a step back")
        expect(
            vm.mode == .launcher && vm.query == "clipboard" && vm.selection == 3,
            "the back step restores the screen, its query and its selection")
        expect(!vm.canGoBack, "the restored screen is the root again")
        expect(!vm.pop(), "a root has nowhere left to go")
        expect(
            vm.mode == .launcher && vm.query == "clipboard",
            "a refused back step leaves the screen untouched")

        let freshEmoji = searchingLauncher()
        freshEmoji.emojiCategoryFilter = .category(.flags)
        freshEmoji.emojiGridColumnsOverride = .ten
        freshEmoji.prepare(mode: .emoji)
        expect(
            freshEmoji.emojiCategoryFilter == .all && freshEmoji.emojiGridColumnsOverride == nil,
            "a fresh emoji screen restores all categories and the configured grid default")

        // A list snapped to the top would throw away the very selection being restored.
        let tokens = searchingLauncher()
        tokens.push(mode: .emoji)
        let reset = tokens.resetToken
        let follow = tokens.followToken
        expect(tokens.pop(), "the emoji screen goes back to the launcher")
        expect(tokens.resetToken == reset, "a back step does not snap the restored list to the top")
        expect(tokens.followToken != follow, "it scrolls the restored row into view instead")

        let nested = searchingLauncher()
        nested.push(mode: .ai)
        nested.query = "why is the sky blue"
        nested.push(mode: .aiHistory)
        expect(
            nested.pop() && nested.mode == .ai && nested.query == "why is the sky blue",
            "history returns to the chat draft it was opened over")
        expect(
            nested.pop() && nested.mode == .launcher && nested.query == "clipboard",
            "and chat returns to the search that found it")

        // `replace` is for a screen swapping its own contents, which is not a step of its own.
        let replaced = searchingLauncher()
        replaced.push(mode: .ai)
        replaced.replace(mode: .ai)
        expect(replaced.canGoBack, "starting a new chat keeps whatever chat was opened over")
        expect(
            replaced.pop() && replaced.mode == .launcher,
            "so one back step still lands on the launcher")

        let editing = searchingLauncher()
        editing.push(mode: .snippets)
        editing.query = "sign-off"
        editing.selection = 2
        editing.push(mode: .snippetEditor)
        expect(editing.query.isEmpty, "the snippet editor does not inherit the browser query")
        editing.noteEditingField(true)
        expect(
            editing.pop(preservingSelection: true) && editing.mode == .snippets && editing.query == "sign-off"
                && editing.selection == 2 && editing.restoredSelection == 2 && !editing.isEditingField,
            "leaving a snippet editor restores its browser and releases the form keyboard")
        editing.query = "new search"
        expect(editing.restoredSelection == nil, "typing a new query releases the restored selection")
        expect(
            editing.pop() && editing.mode == .launcher && editing.query == "clipboard",
            "the snippet browser still returns to the launcher search")
        editing.prepare(mode: .snippets)
        expect(editing.restoredSelection == nil, "a fresh summon releases the restored selection")
        expect(vm.restoredSelection == nil, "other screens keep their existing navigation behaviour")

        let clipboard = PaletteState()
        clipboard.prepare(mode: .clipboard)
        clipboard.query = "draft"
        clipboard.clipboardFilter = .text
        clipboard.query = ""
        clipboard.clipboardFilter = .all
        clipboard.selection = 2
        clipboard.preserveSelection()
        clipboard.clipboardFilter = .all
        expect(
            clipboard.selection == 2 && clipboard.restoredSelection == 2,
            "a programmatic query and filter change keeps its chosen row through the observers")
        clipboard.clipboardFilter = .link
        expect(clipboard.restoredSelection == nil, "a new type filter releases the preserved selection")
        clipboard.selection = 1
        clipboard.preserveSelection()
        clipboard.query = "another"
        expect(clipboard.restoredSelection == nil, "a new query releases the preserved selection")

        let quicklink = searchingLauncher()
        quicklink.push(mode: .quicklinks)
        quicklink.query = "GitHub"
        quicklink.selection = 1
        quicklink.push(mode: .quicklinkEditor)
        expect(
            quicklink.mode.isNativeEditor && quicklink.query.isEmpty,
            "the quicklink editor owns its keyboard without inheriting the browser query")
        expect(
            quicklink.pop(preservingSelection: true) && quicklink.mode == .quicklinks
                && quicklink.query == "GitHub" && quicklink.restoredSelection == 1,
            "leaving a quicklink editor restores its browser query and row")
        quicklink.pushCarryingQuery(mode: .launcher)
        expect(quicklink.restoredSelection == nil, "a ring hop does not carry the restored row along")
        expect(
            !PaletteMode.extensionCommand.isNativeEditor && !PaletteMode.quicklinks.isNativeEditor,
            "native editor keyboard routing excludes extensions and browsers")

        let event = searchingLauncher()
        event.query = "Create Event"
        event.push(mode: .eventEditor)
        event.noteEditingField(true)
        expect(
            event.mode.isNativeEditor && event.query.isEmpty,
            "the event editor owns its keyboard without inheriting the launcher query")
        expect(
            event.pop(preservingSelection: true) && event.mode == .launcher
                && event.query == "Create Event" && event.restoredSelection == 3 && !event.isEditingField,
            "leaving an event editor restores the launcher query and selected row")
        event.prepare(mode: .eventEditor)
        expect(!event.canGoBack, "an event editor summoned by a hotkey starts without a previous screen")

        let command = searchingLauncher()
        command.query = "Create Custom Command"
        command.push(mode: .customCommandEditor)
        command.noteEditingField(true)
        expect(
            command.mode.isNativeEditor && command.query.isEmpty,
            "the command editor owns its keyboard without inheriting the launcher query")
        expect(
            command.pop(preservingSelection: true) && command.mode == .launcher
                && command.query == "Create Custom Command" && command.restoredSelection == 3
                && !command.isEditingField,
            "leaving a command editor restores the launcher query and selected row")
        command.prepare(mode: .customCommandEditor)
        expect(!command.canGoBack, "a command editor summoned directly starts without a previous screen")

        let commands = searchingLauncher()
        commands.push(mode: .customCommands)
        commands.query = "Screens"
        commands.selection = 2
        commands.push(mode: .customCommandEditor)
        commands.noteEditingField(true)
        expect(
            commands.pop(preservingSelection: true) && commands.mode == .customCommands
                && commands.query == "Screens" && commands.restoredSelection == 2
                && !commands.isEditingField,
            "closing a command editor restores its browser query and selection")
        expect(commands.pop() && commands.mode == .launcher, "the command browser returns to root search")

        for mode: PaletteMode in [.snippetEditor, .quicklinkEditor, .eventEditor, .customCommandEditor] {
            let switched = searchingLauncher()
            switched.push(mode: mode)
            switched.push(mode: .clipboard)
            expect(
                switched.pop() && switched.mode == .launcher && switched.query == "clipboard"
                    && !switched.canGoBack,
                "switching away from \(mode) never restores an editor without its session")
            switched.push(mode: mode)
            switched.push(mode: .quicklinkEditor)
            expect(
                switched.pop() && switched.mode == .launcher && !switched.canGoBack,
                "switching between editors preserves only the original browser")
            switched.prepare(mode: mode)
            switched.push(mode: .clipboard)
            expect(!switched.canGoBack, "a directly summoned editor leaves no dead back frame")
        }

        let summoned = searchingLauncher()
        summoned.push(mode: .clipboard)
        summoned.prepare(mode: .emoji)
        expect(!summoned.canGoBack, "a summon is a new root, not a step onto the old stack")

        let ringed = searchingLauncher()
        ringed.push(mode: .clipboard)
        ringed.resetNavigation()
        expect(
            !ringed.canGoBack && ringed.mode == .clipboard,
            "closing the Tab ring drops the stack without disturbing the screen")

        let hopped = searchingLauncher()
        hopped.pushCarryingQuery(mode: .clipboard)
        expect(
            hopped.mode == .clipboard && hopped.query == "clipboard" && hopped.selection == 3,
            "a ring hop carries the query and the row it was on")
        expect(
            hopped.pop() && hopped.mode == .launcher && hopped.query == "clipboard",
            "and the screen it crossed from is the step back")

        // Direct-entry and launcher-opened sub-modes both land on blank root search;
        // nested sub-screens still pop to their parent sub-screen first.
        for directMode: PaletteMode in [.fileSearch, .snippets, .clipboard] {
            let direct = PaletteState()
            direct.prepare(mode: directMode)
            direct.query = ""
            expect(
                !direct.canGoBack && direct.goBackOrReturnToRoot() && direct.mode == .launcher
                    && direct.query.isEmpty && !direct.forceExpanded,
                "direct-entry \(directMode) falls back to blank launcher on empty back/escape")
            expect(
                !direct.goBackOrReturnToRoot() && direct.mode == .launcher,
                "launcher itself reports false when there is nowhere further back")

            let fromLauncher = searchingLauncher()
            fromLauncher.forceExpanded = true
            fromLauncher.push(mode: directMode)
            expect(
                fromLauncher.goBackOrReturnToRoot() && fromLauncher.mode == .launcher
                    && fromLauncher.query.isEmpty && !fromLauncher.forceExpanded
                    && !fromLauncher.canGoBack,
                "leaving \(directMode) opened from launcher drops the old query and collapses")
        }

        let nestedBack = searchingLauncher()
        nestedBack.push(mode: .ai)
        nestedBack.query = "draft"
        nestedBack.push(mode: .aiHistory)
        expect(
            nestedBack.goBackOrReturnToRoot() && nestedBack.mode == .ai
                && nestedBack.query == "draft",
            "nested sub-screen still pops back to its parent sub-screen first")
        expect(
            nestedBack.goBackOrReturnToRoot() && nestedBack.mode == .launcher
                && nestedBack.query.isEmpty && !nestedBack.forceExpanded && !nestedBack.canGoBack,
            "leaving the top-level sub-screen then lands on blank root search")

        let stale = PaletteState()
        stale.prepare(mode: .fileSearch)
        stale.isComposing = true
        stale.noteControlListOpen(true)
        stale.dismissControlList()
        expect(
            !stale.isControlListOpen,
            "dismissControlList clears a stale flag immediately outside extension commands")
        stale.noteControlListOpen(true)
        stale.pushCarryingQuery(mode: .snippets)
        expect(
            !stale.isComposing && !stale.isControlListOpen,
            "pushCarryingQuery clears stale composition and control-list flags")
        stale.isComposing = true
        stale.noteControlListOpen(true)
        stale.resetNavigation()
        expect(
            !stale.isComposing && !stale.isControlListOpen,
            "resetNavigation clears stale composition and control-list flags")
        stale.prepare(mode: .extensionCommand)
        stale.noteControlListOpen(true)
        let beforeDismiss = stale.controlListDismissToken
        stale.dismissControlList()
        expect(
            stale.isControlListOpen && stale.controlListDismissToken != beforeDismiss,
            "extension commands still signal mounted pickers via controlListDismissToken")

        let chatted = searchingLauncher()
        chatted.push(mode: .ai)
        chatted.query = "why is the sky blue"
        chatted.push(mode: .clipboard)
        expect(
            chatted.pop() && chatted.mode == .ai && chatted.query == "why is the sky blue",
            "Tab out of chat leaves the draft to come back to")
        expect(
            chatted.pop() && chatted.mode == .launcher,
            "and a second step back reaches the launcher the ring started on")

        let pasted = searchingLauncher()
        pasted.query = "\nfirst pasted row,\r\nsecond pasted row\u{2028}third\n"
        expect(
            pasted.collapseQueryLineBreaks() && pasted.query == "first pasted row, second pasted row third",
            "a multi-line paste collapses to one line with no edge breaks")
        expect(
            !pasted.collapseQueryLineBreaks() && pasted.query == "first pasted row, second pasted row third",
            "a single-line query is left alone")

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static let rest = CGPoint(x: 400, y: 300)

    /// A palette shown with the pointer already resting over a row: disarmed, anchored there.
    static func shown() -> PaletteState {
        let state = PaletteState()
        state.disarmHoverHighlight(pointerAt: rest)
        return state
    }

    static func armed() -> PaletteState {
        let state = shown()
        state.notePointerMoved(to: CGPoint(x: rest.x + 40, y: rest.y))
        return state
    }

    static func openingDisarmed() {
        let state = shown()
        expect(!state.hoverHighlightArmed, "a palette just shown is disarmed")
        state.notePointerMoved(to: rest)
        expect(!state.hoverHighlightArmed, "a mouse-moved event that has not moved arms nothing")
        let state2 = armed()
        state2.prepare(mode: .clipboard)
        expect(!state2.hoverHighlightArmed, "switching mode disarms the highlight again")
    }

    static func deliberateMovementArms() {
        expect(armed().hoverHighlightArmed, "a pointer moved across the panel arms the highlight")

        let diagonal = shown()
        diagonal.notePointerMoved(to: CGPoint(x: rest.x + 3, y: rest.y + 3))
        expect(diagonal.hoverHighlightArmed, "movement is measured as a distance, not per axis")

        let creeping = shown()
        for step in 1...4 {
            creeping.notePointerMoved(to: CGPoint(x: rest.x + CGFloat(step), y: rest.y))
        }
        expect(creeping.hoverHighlightArmed, "and it accumulates: the anchor holds while it moves")
    }

    static func scrollingDisarms() {
        let scrolled = armed()
        scrolled.disarmHoverHighlight(pointerAt: rest)
        expect(!scrolled.hoverHighlightArmed, "a scroll drops the highlight")

        let stillScrolling = armed()
        // Re-anchor each scroll event so pointer drift cannot accumulate into a deliberate move.
        for step in 1...20 {
            stillScrolling.disarmHoverHighlight(
                pointerAt: CGPoint(x: rest.x + CGFloat(step), y: rest.y))
            stillScrolling.notePointerMoved(to: CGPoint(x: rest.x + CGFloat(step), y: rest.y))
        }
        expect(
            !stillScrolling.hoverHighlightArmed,
            "a wheel nudging the mouse a point per click stays disarmed for the whole gesture")
    }

    static func driftDoesNotRearm() {
        let state = armed()
        state.disarmHoverHighlight(pointerAt: rest)
        // The mouse-moved AppKit delivers as the gesture ends carries the pointer it already had.
        state.notePointerMoved(to: rest)
        expect(!state.hoverHighlightArmed, "the gesture's own trailing mouse-moved re-arms nothing")
        state.notePointerMoved(to: CGPoint(x: rest.x + 2, y: rest.y + 1))
        expect(!state.hoverHighlightArmed, "nor does a hand resting on the mouse jogging it a point")
        state.notePointerMoved(to: CGPoint(x: rest.x + 12, y: rest.y))
        expect(state.hoverHighlightArmed, "a real move afterwards brings the highlight back")
    }

    static func theDisarmTokenClearsLitRows() {
        let state = armed()
        let token = state.hoverDisarmToken
        state.disarmHoverHighlight(pointerAt: rest)
        expect(state.hoverDisarmToken != token, "disarming bumps the token that clears lit rows")

        let quiet = state.hoverDisarmToken
        state.disarmHoverHighlight(pointerAt: rest)
        state.notePointerMoved(to: rest)
        expect(
            state.hoverDisarmToken == quiet,
            "an already-disarmed palette bumps nothing, so a scroll re-renders no rows")

        state.notePointerMoved(to: CGPoint(x: rest.x + 40, y: rest.y))
        expect(
            state.hoverDisarmToken == quiet, "and arming is silent: pointer movement never rebuilds")
    }
}
