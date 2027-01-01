import SwiftUI

extension RootPaletteView {
    // MARK: - Actions

    /// Every reset lands here, so handlers that fire together agree in whatever order they run.
    func land(restoringSelection: Bool = false) {
        if argumentFocused != nil { argumentFocused = nil }
        let resolution = reconcileSnapshot(
            screen: screen, forceLanding: true, restoringSelection: restoringSelection)
        let landing = resolution.selectedIndex
        let restored = restoringSelection ? vm.restoredSelection : nil
        scroll = ScrollIntent(kind: restored != nil ? .follow : landing == 0 ? .top : .center)
    }

    func move(_ delta: Int, from currentSelection: Int, in screen: any PaletteScreen) {
        let count = screen.rows.count
        guard count > 0 else { return }
        let next = min(max(currentSelection + delta, 0), count - 1)
        vm.selection = next
        snapshotCoordinator.tracker.noteSelection(index: next)
        scroll = ScrollIntent(kind: .follow)
    }

    func moveVertically(_ delta: Int) -> KeyPress.Result {
        let (currentScreen, resolution) = resolvedScreenWithReconcile()
        let currentSelection = resolution.selectedIndex
        // A control editing with ↑/↓ keeps them; only ⇥ leaves it.
        guard !currentScreen.ownsVerticalKeys(at: currentSelection) else { return .ignored }
        // Moving off a command takes its argument fields with it, so hand focus back first.
        if argumentFocused != nil { returnFocusToSearchField() }
        guard let next = currentScreen.move(delta, axis: .vertical, from: currentSelection) else {
            move(delta, from: currentSelection, in: currentScreen)
            return .handled
        }
        vm.selection = next
        snapshotCoordinator.tracker.noteSelection(index: next)
        scroll = ScrollIntent(kind: .follow)
        return .handled
    }

    /// ←/→: consumed only by a horizontally navigating screen, else the caret keeps them.
    /// Bare ←/→ only, on a horizontally navigating screen; ⇧⌥⌘ chords always edit the search text.
    func moveHorizontally(_ delta: Int, modifiers: EventModifiers) -> Bool {
        guard modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
        let (currentScreen, resolution) = resolvedScreenWithReconcile()
        guard let next = currentScreen.move(
            delta, axis: .horizontal, from: resolution.selectedIndex)
        else { return false }
        vm.selection = next
        snapshotCoordinator.tracker.noteSelection(index: next)
        scroll = ScrollIntent(kind: .follow)
        return true
    }

    /// Claimed whole on the launcher and emoji grid, so a press at an end cannot reach the caret.
    func movePinnedOrFavorite(
        _ delta: Int, modifiers: SwiftUI.EventModifiers
    ) -> KeyPress.Result? {
        let mods = modifiers.intersection([.command, .control, .option, .shift])
        guard mods == [.command, .option], !isCollapsed,
            !vm.isControlListOpen, !menuOpen, !hasMarkedText
        else {
            return nil
        }
        guard let target = validatedSelectionTarget() else { return .handled }
        if let launcher = target.screen as? LauncherScreen {
            if launcher.moveFavorite(delta, at: target.index), menuOpen { closeMenus() }
            return .handled
        }
        guard let emoji = target.screen as? EmojiScreen else { return nil }
        emoji.movePin(delta, at: target.index)
        _ = reconcileSnapshot(screen: screen)
        return .handled
    }

    func moveMenu(_ delta: Int) {
        guard let content = menuContent,
              let row = PaletteMenuRouting.nextRow(
                  from: menuHighlight.row, delta: delta, count: content.rowCount,
                  selectable: { content.isSelectable($0) }
              ) else { return }
        menuHighlight.row = row
    }

    func activateMenuItem(_ index: Int) {
        if openMenu == .actions {
            guard validatedMenuTarget() != nil else { return }
        } else if case .openWith = openMenu, snapshotCoordinator.menuActionStamp != nil {
            guard validatedMenuTarget() != nil else { return }
        }
        guard let content = menuContent, (0..<content.rowCount).contains(index) else { return }
        guard content.isSelectable(index) else { return }
        if openMenu == .aiModel {
            guard vm.isVisible, vm.menuOpen, vm.mode == .ai, let modelMenu,
                modelMenu.displayedQuery == vm.menuQuery
            else { return }
            let coordinator = core.quickAICoordinator
            vm.dispatchModel(
                at: index, displayed: modelMenu.visibleRows(vm.menuQuery),
                current: { coordinator.modelOptions },
                selectConfigure: {
                    performMenuItem(index, in: content) { coordinator.showSettings() }
                },
                selectModel: { option in
                    performMenuItem(index, in: content) { coordinator.selectModel(option) }
                })
            return
        }
        performMenuItem(index, in: content) { content.activate(index) }
    }

    private func performMenuItem(_ index: Int, in content: PaletteMenuContent, action: () -> Void) {
        if let title = content.titleAt(index), !title.isEmpty {
            let q = vm.menuQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            core.learningStore.recordInteraction(
                scope: .actionMenu, itemKey: "palette:" + title,
                query: q.isEmpty ? nil : q, signal: .open,
                context: core.currentLearningContext())
        }
        if content.keepsMenuOpen(index) {
            let fromActions = openMenu == .actions
            action()
            presentPendingOpenWithMenu(fromActions: fromActions)
            return
        }
        // Close first: an action opening a window must find the palette key, or nothing hides it.
        let closedArgumentMenu = openMenu == .argumentOptions
        closeMenus()
        // A mouse click on a row takes the caret with it; menus close back into the field.
        if !closedArgumentMenu, argumentFocused == nil, !screen.hidesSearchField { searchFocused = true }
        action()
    }

    /// For the chords the panel hands over as tokens, which work while a menu is open.
    func performShortcut(_ shortcut: PaletteShortcut) {
        guard let target = validatedShortcutTarget(shortcut) else { return }
        let previousRowID = snapshotCoordinator.menuActionStamp?.rowID
        let performed = target.screen.perform(shortcut, at: target.index)
        if performed, !shortcut.closesMenu, openMenu == .actions {
            refreshMenuActionStampIfNeeded(previousRowID: previousRowID)
        }
    }

    /// A ring hop leaves a step back — except the hop closing the ring on the launcher, its root.
    func cycleMode() {
        switch PaletteTabAction.resolve(
            mode: vm.mode, aiEnabled: settings.aiEnabled,
            clipboardEnabled: settings.clipboardEnabled)
        {
        case .carryQuery(.launcher):
            vm.mode = .launcher
            vm.resetNavigation()
        case .carryQuery(let mode): vm.pushCarryingQuery(mode: mode)
        case .freshScreen(let mode): vm.push(mode: mode)
        case .ask: core.quickAICoordinator.ask(vm.query)
        }
    }

    func advanceTabFocus(backwards: Bool) {
        let (currentScreen, resolution) = resolvedScreenWithReconcile()
        let currentSelection = resolution.selectedIndex
        if currentScreen.tab(at: currentSelection, backwards: backwards) { return }
        if let next = currentScreen.tabTarget(from: currentSelection, backwards: backwards) {
            vm.selection = next
            snapshotCoordinator.tracker.noteSelection(index: next)
            scroll = ScrollIntent(kind: .follow)
            return
        }
        guard !isExtensionForm else { return }
        guard let accessory = headerAccessory, !accessory.fieldNames.isEmpty else {
            return cycleMode()
        }
        // Read from the local value: a `@FocusState` set in this tick still reads back stale.
        let next = accessory.field(after: argumentFocused, backwards: backwards)
        argumentFocused = next
        searchFocused = next == nil
    }

    /// Right at an inline field's end and Left at its start continue the same ring as Tab.
    func installHeaderArrowHandler(in window: NSWindow?) {
        guard let panel = window as? PalettePanel else { return }
        panel.onActionsShortcut = { event in
            let key = ASCIIKeyboardLayout.character(for: event) ?? event.charactersIgnoringModifiers
            guard key?.lowercased() == "k", !core.isDimmingPaletteForDialog else { return false }
            return event.isARepeat || toggleActionsFromKeyboard()
        }
        panel.onHeaderFieldBoundaryArrow = { boundary in
            if bareWindow {
                return moveCompactSelection(boundary == .leading ? -1 : 1)
            }
            guard !menuOpen, !vm.isControlListOpen, !isCollapsed,
                let accessory = headerAccessory, !accessory.fieldNames.isEmpty
            else { return false }
            switch boundary {
            case .leading:
                // Query's left edge keeps its normal caret behavior; an argument moves back.
                guard argumentFocused != nil else { return false }
                advanceTabFocus(backwards: true)
            case .trailing:
                advanceTabFocus(backwards: false)
            }
            return true
        }
    }

    /// Handles bare Escape before AppKit responders can swallow it, leaving menus and IME alone.
    func installHeaderEscapeHandler(in window: NSWindow?) {
        guard let panel = window as? PalettePanel,
            installedEscapePanelID != ObjectIdentifier(panel)
        else { return }
        installedEscapePanelID = ObjectIdentifier(panel)
        let controllerEscape = panel.onEscape
        panel.onEscape = {
            if panel.hasMarkedText {
                vm.isComposing = true
                return false
            }
            if vm.isComposing { vm.isComposing = false }
            if menuOpen {
                escapeMenu()
                return true
            }
            if vm.menuOpen { closeMenus() }
            if vm.isControlListOpen {
                vm.dismissControlList()
                return true
            }
            if argumentFocused != nil {
                returnFocusToSearchField()
                return true
            }
            let wasExpandedCompactRoot =
                settings.compactMode && vm.mode == .launcher && presentation == .expanded
            let handled = controllerEscape?() ?? false
            if handled, wasExpandedCompactRoot, isCollapsed {
                resetCompactSelection()
            }
            return handled
        }
    }

    /// AppKit selects the whole query as the field editor comes back, which is the wanted reset.
    func returnFocusToSearchField() {
        argumentFocused = nil
        searchFocused = true
    }

    /// The palette was opened to fill one row's fields, so the caret starts in the first empty one.
    func focusPendingArgument(
        _ request: PaletteState.ArgumentRequest, requiresKeyWindow: Bool = false
    ) {
        guard vm.pendingArgument == request else { return }
        let (resolved, preview) = resolvedScreenWithPreview()
        let index = preview.selectedIndex
        let entryID: String?
        if let links = resolved as? QuicklinkListScreen {
            // Quicklink rows are indexed by UUID, but the shortcut names their launcher entry.
            let rows = links.rows
            entryID = rows.indices.contains(index) ? rows[index].entryID : nil
        } else if let launcher = resolved as? LauncherScreen, launcher.rows.indices.contains(index),
            case .entry(let entry) = launcher.rows[index]
        {
            entryID = entry.id
        } else {
            entryID = nil
        }
        let canFocus =
            !isCollapsed && keyOwner == .palette && index == vm.selection
            && (!requiresKeyWindow || hostWindow?.isKeyWindow == true)
        vm.consumeArgumentRequest(request, selectedEntryID: entryID, canFocus: canFocus) {
            let accessory = resolved.headerAccessory(at: index, focus: $argumentFocused)
            guard let field = accessory?.firstIncompleteField else { return }
            argumentFocused = field
            searchFocused = false
        }
    }

    /// An `options=` field is chosen from the palette's own menu, never typed into.
    func openArgumentOptions(_ field: String) {
        guard let accessory = headerAccessory, accessory.optionsMenu(field) != nil else { return }
        argumentFocused = field
        searchFocused = false
        argumentOptionsField = field
        open(.argumentOptions, highlighting: 0)
    }

    func activateSelection() {
        guard !isCollapsed else { return }
        // An unfilled field blocks the launch; focus it instead of acting on a half-typed row.
        if let incomplete = headerAccessory?.firstIncompleteField {
            argumentFocused = incomplete
            searchFocused = false
            return
        }
        guard let target = validatedSelectionTarget(),
            target.screen.isPrimaryActionEnabled(at: target.index)
        else { return }
        target.screen.activate(at: target.index)
    }

    func validatedSelectionTarget() -> (screen: any PaletteScreen, index: Int)? {
        let committed = snapshotCoordinator.tracker.current
        let preStamp = committed.stamp(at: vm.selection)
        let (currentScreen, resolution) = resolvedScreenWithReconcile()
        return vm.resolveSelection(
            generation: resolution.snapshot.generation, rowID: resolution.selectedRowID
        ) {
            if resolution.snapshot.rowIDs.isEmpty {
                guard currentScreen.actsWithoutRows,
                    committed.mode == resolution.snapshot.mode,
                    committed.query == resolution.snapshot.query,
                    committed.filter == resolution.snapshot.filter,
                    committed.rowIDs.isEmpty
                else { return nil }
                return (currentScreen, 0)
            }
            guard let preStamp, let index = resolution.snapshot.validatedIndex(for: preStamp) else {
                return nil
            }
            return (currentScreen, index)
        }
    }

    func validatedMenuTarget() -> (screen: any PaletteScreen, index: Int)? {
        if openMenu == .actions {
            let (currentScreen, resolution) = resolvedScreenWithReconcile()
            guard snapshotCoordinator.menuSnapshotGeneration == resolution.snapshot.generation else {
                closeMenus()
                return nil
            }
            if let stamp = snapshotCoordinator.menuActionStamp {
                guard let index = resolution.snapshot.validatedIndex(for: stamp) else {
                    closeMenus()
                    return nil
                }
                return (currentScreen, index)
            }
            guard resolution.snapshot.rowIDs.isEmpty, currentScreen.actsWithoutRows else {
                closeMenus()
                return nil
            }
            return (currentScreen, 0)
        }
        if case .openWith = openMenu, let stamp = snapshotCoordinator.menuActionStamp {
            let (currentScreen, resolution) = resolvedScreenWithReconcile()
            guard snapshotCoordinator.menuSnapshotGeneration == resolution.snapshot.generation,
                  let index = resolution.snapshot.validatedIndex(for: stamp)
            else {
                closeMenus()
                return nil
            }
            return (currentScreen, index)
        }
        return validatedSelectionTarget()
    }

    func validatedShortcutTarget(
        _ shortcut: PaletteShortcut
    ) -> (screen: any PaletteScreen, index: Int)? {
        let committed = snapshotCoordinator.tracker.current
        let usesSlot: Bool
        if case .favoriteSlot = shortcut { usesSlot = true } else { usesSlot = false }
        if usesSlot || (shortcut == .newItem && committed.rowIDs.isEmpty) {
            let (currentScreen, resolution) = resolvedScreenWithReconcile()
            guard !resolution.generationChanged, resolution.snapshot == committed else { return nil }
            return vm.resolveSelection(
                generation: resolution.snapshot.generation, rowID: resolution.selectedRowID
            ) { (currentScreen, resolution.selectedIndex) }
        }
        // Both paths must sample their stamp before anything commits a replacement row.
        return menuOpen ? validatedMenuTarget() : validatedSelectionTarget()
    }

    func refreshMenuActionStampIfNeeded(previousRowID: String?) {
        guard openMenu == .actions else { return }
        let (_, resolution) = resolvedScreenWithReconcile()
        guard let previousRowID,
              let nextIndex = resolution.snapshot.index(ofRowID: previousRowID)
        else {
            closeMenus()
            return
        }
        vm.selection = nextIndex
        snapshotCoordinator.tracker.noteSelection(index: nextIndex)
        snapshotCoordinator.menuActionStamp = resolution.snapshot.stamp(at: nextIndex)
        snapshotCoordinator.menuSnapshotGeneration = resolution.snapshot.generation
    }
}
