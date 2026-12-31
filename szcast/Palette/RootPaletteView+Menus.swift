import SwiftUI

extension RootPaletteView {
    /// The one path opening the Actions menu, sampling the state its rows depend on.
    func openActions() {
        let (currentScreen, resolution) = resolvedScreenWithReconcile()
        snapshotCoordinator.menuActionStamp = resolution.snapshot.stamp(at: resolution.selectedIndex)
        snapshotCoordinator.menuSnapshotGeneration = resolution.snapshot.generation
        let launcher = currentScreen as? LauncherScreen
        selectionIsRunning = launcher.map { $0.isRunning(at: resolution.selectedIndex) } ?? false
        open(.actions, highlighting: 0)
    }

    func toggleActions() {
        if openMenu == .actions {
            closeMenus()
        } else {
            openActions()
        }
    }

    /// Opens on the active filter, so the current value is the highlighted row like a pop-up's.
    func toggleClipboardFilter() {
        if openMenu == .clipboardFilter {
            closeMenus()
            return
        }
        let active = ClipboardFilter.allCases.firstIndex(of: vm.clipboardFilter) ?? 0
        open(.clipboardFilter, highlighting: active)
    }

    func toggleFileSearchFilter() {
        if openMenu == .fileSearchFilter {
            closeMenus()
            return
        }
        let active = FileSearchFilter.allCases.firstIndex(of: vm.fileSearchFilter) ?? 0
        open(.fileSearchFilter, highlighting: active)
    }

    func performFilterAction() -> Bool {
        switch PaletteFilterAction.resolve(
            collapsed: isCollapsed, mode: vm.mode,
            commandHasAccessory: extensionCommandScreen?.searchAccessory != nil)
        {
        case .extensionAccessory: toggleExtensionSearchAccessory()
        case .clipboardFilter: toggleClipboardFilter()
        case .fileSearchFilter: toggleFileSearchFilter()
        case .emojiCategory: toggleEmojiCategory()
        case .dictionaryScope: toggleDictionaryScope()
        case .aiModel: toggleAIModel()
        case .ignored: return false
        }
        return true
    }

    func toggleEmojiCategory() {
        if openMenu == .emojiCategory {
            closeMenus()
            return
        }
        let active = EmojiCategoryFilter.allCases.firstIndex(of: vm.emojiCategoryFilter) ?? 0
        open(.emojiCategory, highlighting: active)
    }

    func toggleDictionaryScope() {
        if openMenu == .dictionaryScope {
            closeMenus()
            return
        }
        guard dictionary.hasThesaurus else { return }
        let active = DictionaryScope.allCases.firstIndex(of: dictionary.scope) ?? 0
        open(.dictionaryScope, highlighting: active)
    }

    func toggleExtensionSearchAccessory() {
        if openMenu == .extensionAccessory {
            closeMenus()
            return
        }
        guard let accessory = extensionCommandScreen?.searchAccessory else { return }
        let value = extensions.accessorySelection(accessory)
        open(.extensionAccessory, highlighting: accessory.index(of: value))
    }

    func toggleAIModel() {
        if openMenu == .aiModel {
            closeMenus()
            return
        }
        let refreshTask = core.aiChatCoordinator.prepareModelSwitcher()
        let menu = ModelMenu(coordinator: core.aiChatCoordinator, chat: quickAI)
        modelMenu = menu
        open(.aiModel, highlighting: menu.initialHighlight)
        let presentation = vm.menuPresentationToken
        let focus = vm.focusToken
        Task { @MainActor in
            await refreshTask.value
            guard !refreshTask.isCancelled, openMenu == .aiModel else { return }
            vm.publishModelRefresh(presentation: presentation, focus: focus) {
                guard let previous = modelMenu else { return }
                let updated = ModelMenu(coordinator: core.aiChatCoordinator, chat: quickAI)
                modelMenu = updated
                let query = vm.menuQuery
                let preferred =
                    query.isEmpty
                    ? updated.initialHighlight : (menuContent?.preferredSelection ?? 0)
                let row = menuHighlight.refreshedRow(
                    previous: previous.visibleIDs(query), current: updated.visibleIDs(query),
                    preferred: preferred)
                menuHighlight.row = row
                syncMenuPanel(presenting: false)
            }
        }
    }

    // A click from an older panel tree must not address a new snapshot by index.
    @MainActor
    final class ModelMenu {
        let content: PopoverMenuContent
        let snapshot: PaletteState.ModelMenuSnapshot<AIModelOption>
        let initialHighlight: Int
        var displayedQuery: String?

        init(coordinator: AIChatCoordinator, chat: AIChatState) {
            let built = AIModelMenu.models(coordinator: coordinator, chat: chat)
            content = built.content
            snapshot = built.snapshot
            initialHighlight = built.initialHighlight
        }

        func visibleRows(_ text: String) -> [PaletteState.ModelMenuRow<AIModelOption.ID>] {
            let query = ActionMenuSearchQuery(text)
            return snapshot.visibleRows { query.isEmpty || query.score($0) != nil }
        }

        func visibleIDs(_ text: String) -> [AIModelOption.ID?] {
            let query = ActionMenuSearchQuery(text)
            return snapshot.visibleIDs { query.isEmpty || query.score($0) != nil }
        }
    }

    var quickAI: AIChatState { core.aiChats.quickAI }

    func toggleAIAttachments() {
        if openMenu == .aiAttachments {
            closeMenus()
            return
        }
        open(.aiAttachments, highlighting: 0)
    }

    func toggleAIReasoning() {
        if openMenu == .aiReasoning {
            closeMenus()
            return
        }
        open(
            .aiReasoning,
            highlighting: AIModelMenu.reasoningHighlight(
                coordinator: core.aiChatCoordinator, chat: quickAI))
    }

    /// Every header menu states its own width, so resizing one never moves another.
    func headerMenu(
        _ popover: PopoverMenuContent, width: CGFloat, extraRowsHeight: CGFloat = 0,
        onActivate: ((Int) -> Void)? = nil
    ) -> PaletteMenuContent {
        let filtered = popover.matching(
            ActionMenuSearchQuery(vm.menuQuery),
            rawQuery: vm.menuQuery,
            learningSnapshot: core.learningStore.snapshot(for: .actionMenu),
            learningContext: core.currentLearningContext())
        return PaletteMenuContent(
            popover: filtered.content, selection: $menuHighlight.row, width: width,
            search: PopoverMenu.Search(placeholder: String(localized: "Search…"), placement: .top),
            onActivate: onActivate ?? activateMenuItem, preferredSelection: filtered.bestMatch,
            extraRowsHeight: extraRowsHeight)
    }

    /// Every open path lands here, so the highlight is always stated rather than left behind.
    func open(_ menu: OpenMenu, highlighting row: Int) {
        vm.menuQuery = ""
        if menu != .aiModel { modelMenu = nil }
        menuHighlight = PaletteState.MenuHighlight(row: row)
        let source = snapshotCoordinator.tracker.current
        vm.noteMenuPresentation(generation: source.generation, rowID: source.rowID(at: vm.selection))
        openMenu = menu
        vm.menuOpen = true
    }

    func closeMenus() {
        let wasArgumentOptions = openMenu == .argumentOptions
        let returningArgument = wasArgumentOptions ? argumentOptionsField : nil
        menuPanel.hide()
        if menuOpen {
            if let field = returningArgument,
               !screen.hidesSearchField,
               headerAccessory?.fieldNames.contains(field) == true
            {
                argumentFocused = field
                searchFocused = false
            } else if vm.mode != .systemsReaderSave {
                searchFocused = !screen.hidesSearchField
            }
        }
        openMenu = nil
        modelMenu = nil
        openWithReturnsToActions = false
        argumentOptionsField = nil
        inputOptions = nil
        snapshotCoordinator.menuActionStamp = nil
        snapshotCoordinator.menuSnapshotGeneration = nil
        vm.menuQuery = ""
        // Stated here rather than mirrored later: the window delegate reads it during this turn.
        vm.menuOpen = false
    }

    func presentPendingOpenWithMenu(fromActions: Bool) {
        guard let targetURL = vm.consumePendingOpenWithURL() else { return }
        openWithReturnsToActions = fromActions
        open(.openWith(targetURL), highlighting: 0)
    }

    func openInputOptions(
        _ content: PopoverMenuContent, corner: MenuPanelCorner, selection: Int
    ) {
        inputOptions = content
        open(.inputOptions(corner), highlighting: selection)
    }

    func menuQueryChanged() {
        guard menuOpen, let content = menuContent else { return }
        let next =
            content.preferredSelection
            ?? (0..<content.rowCount).first(where: content.isSelectable) ?? -1
        menuHighlight.row = next
        syncMenuPanel(presenting: false)
    }

    func syncMenuPanel(presenting: Bool) {
        guard vm.isVisible, vm.menuOpen, let content = menuContent, let corner = menuCorner else {
            if menuOpen || vm.menuOpen { closeMenus() } else { menuPanel.hide() }
            return
        }
        let view = content.view(corner)
        modelMenu?.displayedQuery = vm.menuQuery
        if presenting, let hostWindow {
            menuPanel.show(
                view, corner: corner, parent: hostWindow, core: core,
                onKeyDown: handleMenuPanelKey, onDismiss: closeMenus)
        } else {
            menuPanel.update(view, corner: corner, core: core)
        }
    }

    private func handleMenuPanelKey(_ event: NSEvent) -> Bool {
        let marked = (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true
        guard vm.keyOwner(markedText: marked) == .menu else { return false }
        if event.charactersIgnoringModifiers == "\u{1B}" {
            if !event.isARepeat { escapeMenu() }
            return true
        }
        let panel = hostWindow as? PalettePanel
        if vm.mode.isNativeEditor, event.modifierFlags.contains(.command), !event.isARepeat,
           panel?.onCommandShortcut?(event) == true { return true }
        let route = PaletteMenuRouting.resolve(event, actionsOpen: openMenu == .actions)
        switch route {
        case .consume: return true
        case .passThrough: return false
        case .forwardCommand: return panel?.onCommandShortcut?(event) == true
        case .move(let delta): moveMenu(delta)
        case .activate: activateMenuItem(menuHighlight.row)
        case .toggleActions: toggleActions()
        case .filter: return performFilterAction()
        case .tertiary, .secondary, .copyCalculation, .pasteKeepingOpen:
            guard let target = validatedMenuTarget() else { return true }
            switch route {
            case .tertiary: return target.screen.tertiary(at: target.index)
            case .secondary: return target.screen.secondary(at: target.index)
            case .copyCalculation: return target.screen.perform(.copyCalculation, at: target.index)
            default: return target.screen.pasteKeepingWindowOpen(at: target.index)
            }
        case .shortcut(let shortcut):
            let previousRowID = snapshotCoordinator.menuActionStamp?.rowID
            guard let target = validatedShortcutTarget(shortcut),
                  target.screen.perform(shortcut, at: target.index) else { return false }
            if let url = vm.consumePendingOpenWithURL() {
                openWithReturnsToActions = true
                open(.openWith(url), highlighting: 0)
            } else if shortcut.closesMenu {
                closeMenus()
            } else {
                refreshMenuActionStampIfNeeded(previousRowID: previousRowID)
            }
        }
        return true
    }

    func escapeMenu() {
        if !vm.menuQuery.isEmpty {
            vm.menuQuery = ""
        } else if case .openWith = openMenu, openWithReturnsToActions {
            openWithReturnsToActions = false
            openActions()
        } else {
            closeMenus()
        }
    }

    /// An action can remove the last visible pin; never leave an invisible menu owning input.
    func refreshActionsMenu() {
        guard openMenu == .actions else { return }
        guard menuContent != nil else {
            closeMenus()
            return
        }
        syncMenuPanel(presenting: false)
    }

    /// A row is addressed by index, so a file staged or dropped under the open menu re-lays it.
    func refreshAttachmentsMenu() {
        guard openMenu == .aiAttachments else { return }
        guard let content = menuContent else {
            closeMenus()
            return
        }
        menuHighlight.row = min(menuHighlight.row, max(content.rowCount - 1, 0))
        syncMenuPanel(presenting: false)
    }

    var menuCorner: MenuPanelCorner? {
        switch openMenu {
        case .app: .bottomLeading
        case .actions where presentation == .compactWidgets:
            .belowControl(
                CGRect(
                    x: 0, y: 0, width: metrics.size.panelWidth - metrics.spacing.md,
                    height: presentation.height(in: metrics)))
        case .actions, .openWith: .bottomTrailing
        case .argumentOptions: .belowHeaderTrailing
        case .inputOptions(let corner): corner
        case .clipboardFilter, .fileSearchFilter, .emojiCategory, .dictionaryScope, .aiModel,
            .aiReasoning,
            .aiAttachments, .extensionAccessory:
            .belowHeaderTrailing
        case nil: nil
        }
    }
}
