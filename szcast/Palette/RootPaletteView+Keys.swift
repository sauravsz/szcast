import SwiftUI

extension RootPaletteView {
    /// Split from `body`: one chain of this length is past what the type-checker will infer.
    @ViewBuilder
    func keyHandlers(_ content: some View, selection sel: Int) -> some View {
        content
            // Repeat included: holding the key keeps stepping, as the bare-key form does.
            .onKeyPress(keys: [.downArrow], phases: [.down, .repeat]) { press in
                if let reorder = movePinnedOrFavorite(1, modifiers: press.modifiers) { return reorder }
                if vm.isControlListOpen { return .ignored }
                if menuOpen {
                    moveMenu(1)
                    return .handled
                }
                // Marked text owns these keys: an IME drives its candidate window with them.
                if hasMarkedText { return .ignored }
                if isCollapsed {
                    if bareWindow, compactSelection.command != nil {
                        activateCompactSelection()
                        return .handled
                    }
                    vm.selectedWidgetIndex = nil
                    vm.selection = bareWindow ? 0 : screen.landingSelection
                    scroll = ScrollIntent(kind: .top)
                    core.paletteCoordinator.expandFromCompact()
                    return .handled
                }
                if selectedWidgetSlot != nil {
                    vm.selectedWidgetIndex = nil
                    vm.selection = screen.landingSelection
                    scroll = ScrollIntent(kind: .top)
                    return .handled
                }
                return moveVertically(1)
            }
            .onKeyPress(keys: [.upArrow], phases: [.down, .repeat]) { press in
                if let reorder = movePinnedOrFavorite(-1, modifiers: press.modifiers) { return reorder }
                if vm.isControlListOpen { return .ignored }
                if menuOpen {
                    moveMenu(-1)
                    return .handled
                }
                if hasMarkedText { return .ignored }
                if presentation == .compactWidgets {
                    let slots = visibleWidgetSlots
                    guard !slots.isEmpty else { return .ignored }
                    vm.selectedWidgetIndex = min(vm.selectedWidgetIndex ?? 0, slots.count - 1)
                    return .handled
                }
                let mods = press.modifiers.intersection([.command, .control, .option, .shift])
                if isCollapsed {
                    if mods == [.command, .shift],
                        !widgetStore.visibleSlots().isEmpty
                    {
                        vm.query = ""
                        vm.selectedWidgetIndex = 0
                        core.paletteCoordinator.expandFromCompact()
                        return .handled
                    }
                    return .ignored
                }
                if !visibleWidgetSlots.isEmpty,
                    mods == [.command, .shift] || vm.selectedWidgetIndex != nil
                        || sel <= 0
                {
                    let slots = visibleWidgetSlots
                    vm.selectedWidgetIndex = min(vm.selectedWidgetIndex ?? 0, slots.count - 1)
                    return .handled
                }
                return moveVertically(-1)
            }
            .onKeyPress(keys: [.leftArrow], phases: [.down, .repeat]) { press in
                if vm.isControlListOpen { return .ignored }
                if menuOpen { return .handled }
                if hasMarkedText { return .ignored }
                if moveCompactSelection(-1, modifiers: press.modifiers) { return .handled }
                if let (idx, slot) = selectedWidgetSlot {
                    let mods = press.modifiers.intersection([.command, .control, .option, .shift])
                    if mods == [.command, .option] {
                        widgetActions.reorderSelectedWidget(slot: slot, index: idx, delta: -1)
                        return .handled
                    }
                    if mods.isEmpty {
                        widgetActions.stepWidgetHorizontal(index: idx, slot: slot, delta: -1)
                        return .handled
                    }
                }
                return moveHorizontally(-1, modifiers: press.modifiers) ? .handled : .ignored
            }
            .onKeyPress(keys: [.rightArrow], phases: [.down, .repeat]) { press in
                if vm.isControlListOpen { return .ignored }
                if menuOpen { return .handled }
                if hasMarkedText { return .ignored }
                if moveCompactSelection(1, modifiers: press.modifiers) { return .handled }
                if let (idx, slot) = selectedWidgetSlot {
                    let mods = press.modifiers.intersection([.command, .control, .option, .shift])
                    if mods == [.command, .option] {
                        widgetActions.reorderSelectedWidget(slot: slot, index: idx, delta: 1)
                        return .handled
                    }
                    if mods.isEmpty {
                        widgetActions.stepWidgetHorizontal(index: idx, slot: slot, delta: 1)
                        return .handled
                    }
                }
                return moveHorizontally(1, modifiers: press.modifiers) ? .handled : .ignored
            }
            .onKeyPress(keys: [.space], phases: .down) { press in
                guard !bareWindow, !menuOpen, !hasMarkedText, !vm.isControlListOpen,
                    press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
                    let (_, slot) = selectedWidgetSlot
                else { return .ignored }
                widgetActions.activateWidgetSlot(slot)
                return .handled
            }
            // Plain ↵ runs an open menu's row or non-form selection; ⌘↵ submits forms.
            .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")], phases: .down) { press in
                let command = press.modifiers.contains(.command)
                let option = press.modifiers.contains(.option)
                switch keyOwner {
                case .inputMethod, .controlList: return .ignored
                case .menu:
                    if !command, !option { activateMenuItem(menuHighlight.row) }
                    return .handled
                case .palette: break
                }
                if bareWindow, !command, !option {
                    activateCompactSelection()
                    return .handled
                }
                if presentation == .compactWidgets, !canActOnSelection {
                    return hasMarkedText ? .ignored : .handled
                }
                if vm.mode.isNativeEditor { return .ignored }
                if isExtensionForm { return handleFormReturn(press) }
                let currentScreen = screen
                guard command || option else {
                    // The fallback for a hidden-field screen or focused inline argument field.
                    let answersWithoutFocus =
                        (currentScreen.hidesSearchField && currentScreen.rows.isEmpty)
                        || argumentFocused != nil
                    guard searchFocused || answersWithoutFocus else { return .ignored }
                    activateSelection()
                    return .handled
                }
                guard let target = validatedSelectionTarget() else { return .handled }
                if command, press.modifiers.contains(.control),
                   target.screen.tertiary(at: target.index)
                {
                    return .handled
                }
                if command, press.modifiers.contains(.shift),
                   target.screen.perform(.copyCalculation, at: target.index)
                {
                    return .handled
                }
                if command {
                    return target.screen.secondary(at: target.index) ? .handled : .ignored
                }
                return target.screen.pasteKeepingWindowOpen(at: target.index) ? .handled : .ignored
            }
            .onKeyPress(.escape) {
                if let panel = hostWindow as? PalettePanel, let onEscape = panel.onEscape {
                    return onEscape() ? .handled : .ignored
                }
                if hasMarkedText {
                    vm.isComposing = true
                    return .ignored
                }
                if menuOpen {
                    escapeMenu()
                    return .handled
                }
                if vm.isControlListOpen {
                    vm.dismissControlList()
                    return .handled
                }
                if argumentFocused != nil {
                    returnFocusToSearchField()
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(keys: [.tab], phases: .down) { press in
                let handled = vm.routeTab(
                    markedText: hasMarkedText, backwards: press.modifiers.contains(.shift),
                    advance: advanceTabFocus)
                return handled ? .handled : .ignored
            }
            .modifier(
                ExtensionShortcutKeys(
                    screen: { keyOwner == .palette ? screen as? ExtensionCommandScreen : nil },
                    selection: sel)
            )
            .onKeyPress(phases: .down) { press in
                guard press.modifiers.contains(.command),
                    press.modifiers.isDisjoint(with: [.option, .shift, .control]),
                    ASCIIKeyboardLayout.matches(press.key, character: "k")
                else { return .ignored }
                // A control's open list owns the screen, so a second panel may never open over it.
                guard !vm.isControlListOpen else { return .handled }
                guard canActOnSelection else { return .handled }
                let (currentScreen, resolution) = resolvedScreenWithReconcile()
                if selectedWidgetSlot == nil {
                    guard !resolution.snapshot.rowIDs.isEmpty || currentScreen.actsWithoutRows else {
                        return .handled
                    }
                    // An error calc card has no actions, so don't open an empty panel.
                    guard currentScreen.hasPrimaryAction(at: resolution.selectedIndex) else {
                        return .handled
                    }
                    // ⌘K opens exactly what the footer advertises, never a menu it doesn't offer.
                    guard currentScreen.hasActions(at: resolution.selectedIndex) else {
                        return .handled
                    }
                }
                toggleActions()
                return .handled
            }
            .onKeyPress(phases: .down) { press in
                guard !bareWindow, !menuOpen, !hasMarkedText,
                    press.modifiers.intersection([.command, .control, .option, .shift]) == .control,
                    ASCIIKeyboardLayout.matches(press.key, character: "x"),
                    selectedWidgetSlot != nil
                else { return .ignored }
                widgetActions.removeSelectedWidget()
                return .handled
            }
            // The screen answers row chords; a bare backspace is intercepted in `sendEvent`.
            .onKeyPress(phases: .down) { press in
                let isDeleteKey = press.key == .delete || press.key == .deleteForward
                if isDeleteKey, menuOpen { return .handled }
                guard
                    let shortcut = PaletteShortcut.resolve(
                        command: press.modifiers.contains(.command),
                        shift: press.modifiers.contains(.shift),
                        option: press.modifiers.contains(.option),
                        control: press.modifiers.contains(.control),
                        isDeleteKey: isDeleteKey,
                        matches: { ASCIIKeyboardLayout.matches(press.key, character: $0) })
                else { return .ignored }
                guard !shortcut.requiresExpanded || !isCollapsed else { return .ignored }
                guard let target = validatedShortcutTarget(shortcut) else { return .ignored }
                let previousRowID = snapshotCoordinator.menuActionStamp?.rowID
                guard target.screen.perform(shortcut, at: target.index) else { return .ignored }
                if shortcut.closesMenu, menuOpen {
                    closeMenus()
                } else if !shortcut.closesMenu, openMenu == .actions {
                    refreshMenuActionStampIfNeeded(previousRowID: previousRowID)
                }
                return .handled
            }
            // Never gated on the rows: an over-narrow filter empties them, and this is the way out.
            .onKeyPress(phases: .down) { press in
                guard press.modifiers.intersection([.command, .control, .option, .shift]) == .command,
                    ASCIIKeyboardLayout.matches(press.key, character: "p")
                else { return .ignored }
                return performFilterAction() ? .handled : .ignored
            }
    }
}
