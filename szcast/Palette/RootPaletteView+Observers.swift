import SwiftUI

extension RootPaletteView {
    /// The emoji grid's observers, split out so `stateObservers` stays within type-checker reach.
    @ViewBuilder
    private func emojiObservers(_ content: some View) -> some View {
        content
            .onChange(of: vm.emojiCategoryFilter) { land() }
            .onChange(of: vm.emojiShowingAIResults) { _, showingAI in
                guard vm.mode == .emoji else { return }
                scheduleEmojiAISearch()
                if showingAI {
                    land(restoringSelection: false)
                }
            }
            .onChange(of: emojiAISearch.revision) {
                guard vm.mode == .emoji else { return }
                _ = reconcileSnapshot(screen: screen)
            }
            .onChange(of: core.aiSettings.defaultModel) {
                if vm.mode == .emoji { scheduleEmojiAISearch() }
            }
            .onChange(of: settings.aiEnabled) {
                if vm.mode == .emoji { scheduleEmojiAISearch() }
            }
            .onChange(of: core.pinnedEmoji.revision) { emojiGridChanged() }
            .onChange(of: (screen as? EmojiScreen)?.frequentlyUsed) { old, new in
                guard let old, let new else { return }
                (screen as? EmojiScreen)?.frequentlyUsedChanged(from: old, to: new)
                emojiGridChanged()
            }
            .onChange(of: vm.emojiGridColumnsOverride) { emojiGridChanged() }
            .onChange(of: settings.emojiGridColumns) { emojiGridChanged() }
            .onChange(of: vm.emojiGridZoomToken) {
                guard let zoom = vm.emojiGridZoom else { return }
                (screen as? EmojiScreen)?.zoom(zoom)
            }
    }

    private func scheduleEmojiAISearch() {
        guard vm.mode == .emoji, vm.isVisible else {
            emojiAISearch.cancel()
            return
        }
        let trimmed = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if vm.emojiShowingAIResults { vm.emojiShowingAIResults = false }
            emojiAISearch.cancel()
            return
        }
        let localCount = emojiIndex.localTextResults(vm.query, frequent: frequentEmoji).count
        emojiAISearch.scheduleIfNeeded(
            query: vm.query,
            localMatchCount: localCount,
            forceAI: vm.emojiShowingAIResults
        )
    }

    /// Pins and density move cells under the selection, and can change an open Actions menu's rows.
    private func emojiGridChanged() {
        guard vm.mode == .emoji else { return }
        scroll = ScrollIntent(kind: .follow)
        refreshActionsMenu()
    }

    /// Split from `body` for the same reason `keyHandlers` is: one chain cannot carry them all.
    func stateObservers(
        _ content: some View, snapshotInput: PaletteSnapshotInput, selection sel: Int
    ) -> some View {
        let observed = emojiObservers(content)
            .onChange(of: snapshotInput) { _, _ in handleSnapshotInputChange() }
            .onChange(of: vm.selection) { _, newSelection in handleSelectionChange(newSelection) }
            // Every show bumps focusToken so the search field refocuses.
            .onChange(of: vm.focusToken) {
                if menuOpen, !vm.menuOpen { closeMenus() }
                if argumentFocused != nil { argumentFocused = nil }
                resetCompactSelection()
                searchFocused = !screen.hidesSearchField
            }
            .onChange(of: vm.isVisible) {
                resetCompactSelection()
                if !vm.isVisible {
                    emojiAISearch.cancel()
                } else if vm.mode == .emoji {
                    scheduleEmojiAISearch()
                }
            }
            .onChange(of: vm.isComposing) {
                if vm.isComposing { resetCompactSelection() }
            }
            .onChange(of: compactCommands) {
                compactSelection.reconcile(commands: compactCommands)
            }
            // A preserved screen re-summons as it was left, so a menu must end with the palette.
            .modifier(PaletteHideObserver { if menuOpen || vm.menuOpen { closeMenus() } })
            .onChange(of: vm.query) { handleQueryChange() }
            // Anything typed while the command was still starting predates its handler.
            .onChange(of: extensionScreen.searchTextHandler) { previous, handler in
                guard previous == nil, let handler, !vm.query.isEmpty else { return }
                extensions.dispatch(handler: handler, arguments: [vm.query])
            }
            .modifier(ExtensionSelectionForwarder(screen: extensionScreen, selection: sel))
            // A narrower list means the old index points at a different row, or at none.
            .onChange(of: vm.clipboardFilter) { land(restoringSelection: true) }
            // The filter is part of the query, so narrowing re-runs it rather than thinning rows.
            .onChange(of: vm.fileSearchFilter) {
                guard vm.mode == .fileSearch else { return }
                fileSearch.search(vm.query, filter: vm.fileSearchFilter)
                land()
            }
            .onChange(of: vm.mode) { handleModeChange() }
        return lifecycleObservers(observed)
    }

    private func handleSnapshotInputChange() {
        let previousMenuGen = snapshotCoordinator.menuSnapshotGeneration
        let resolution = reconcileSnapshot(screen: screen)
        let isStampedOpenWith: Bool
        if case .openWith = openMenu, snapshotCoordinator.menuActionStamp != nil {
            isStampedOpenWith = true
        } else {
            isStampedOpenWith = false
        }
        let shouldCloseMenu = (openMenu == .actions && selectedWidgetSlot == nil) || isStampedOpenWith
        if shouldCloseMenu, previousMenuGen != resolution.snapshot.generation {
            closeMenus()
        }
        vm.disarmHoverHighlight(pointerAt: NSEvent.mouseLocation)
    }

    private func handleSelectionChange(_ newSelection: Int) {
        let input = self.snapshotInput(for: screen)
        let committed = snapshotCoordinator.tracker.current
        if input.mode == committed.mode, input.query == committed.query,
           input.filter == committed.filter, input.rowIDs == committed.rowIDs
        {
            snapshotCoordinator.tracker.noteSelection(index: newSelection)
        }
    }

    private func handleQueryChange() {
        resetCompactSelection()
        if !vm.query.trimmingCharacters(in: .whitespaces).isEmpty,
            vm.selectedWidgetIndex != nil
        {
            vm.selectedWidgetIndex = nil
        }
        if vm.collapseQueryLineBreaks() { return }
        // Alfred's quick search: a leading space opens the file search screen.
        if vm.mode == .launcher,
            let term = FileSearchQuery.spaceTerm(vm.query),
            settings.fileSearchEnabled
        {
            // The space is a marker, not text: clearing it keeps the back step from
            // restoring a space-prefixed query and re-entering at once.
            vm.query = ""
            core.fileSearchCoordinator.show(query: term)
            return
        }
        // Alias + Space: typing an alias followed by Space opens the command/action set.
        if vm.mode == .launcher,
            let trigger = AliasTrigger.parse(vm.query, registeredAliases: core.aliases.allAliases)
        {
            if let entry = appIndex.entry(matchingAlias: trigger.alias) {
                vm.query = ""
                core.launcherCoordinator.launch(entry, searchQuery: trigger.remainder)
                return
            }
        }
        if vm.mode == .emoji { scheduleEmojiAISearch() }
        if vm.mode == .fileSearch { fileSearch.search(vm.query, filter: vm.fileSearchFilter) }
        if vm.mode == .launcher { core.fileSearchCoordinator.searchFromLauncher(vm.query) }
        if vm.mode == .dictionary { dictionary.lookUp(vm.query) }
        if vm.mode == .menuSearch { menuSearch.filter(vm.query) }
        if vm.mode == .switchWindows { windowSwitch.filter(vm.query) }
        // A command that took over the search text filters its own list.
        if vm.mode == .extensionCommand, let handler = extensionScreen.searchTextHandler {
            extensions.dispatch(handler: handler, arguments: [vm.query])
        }
        land(restoringSelection: true)
    }

    private func handleModeChange() {
        vm.clipboardFilter = .all
        vm.fileSearchFilter = .all
        vm.emojiCategoryFilter = .all
        if vm.mode != .emoji { vm.emojiShowingAIResults = false }
        vm.emojiGridColumnsOverride = nil
        if menuOpen { closeMenus() }
        if argumentFocused != nil { argumentFocused = nil }
        searchFocused = !screen.hidesSearchField
        if vm.mode != .uninstall { uninstall.cancel() }
        // Entering with no query is the blank screen's own request for recents.
        if vm.mode == .fileSearch {
            fileSearch.search(vm.query, filter: vm.fileSearchFilter)
        } else if vm.mode == .launcher {
            core.fileSearchCoordinator.searchFromLauncher(vm.query)
        } else {
            fileSearch.cancel()
        }
        if vm.mode == .dictionary {
            dictionary.refreshScopes()
            dictionary.lookUp(vm.query)
        } else {
            dictionary.reset()
        }
        if vm.mode == .emoji {
            scheduleEmojiAISearch()
        } else {
            emojiAISearch.cancel()
        }
        if vm.mode != .menuSearch { menuSearch.reset() }
        if vm.mode != .switchWindows { windowSwitch.reset() }
        if vm.mode != .meetingDetails { calendarStore.clearDetails() }
        if vm.mode != .rooms, vm.mode != .roomWindows { core.roomCoordinator.screensDidClose() }
        // Leaving the screen any other way than Escape still ends the command's session.
        if vm.mode != .extensionCommand, extensions.running != nil {
            Task { await extensions.stop() }
        }
        land(restoringSelection: true)
    }

    /// Split from `stateObservers` so Xcode 26.6's type-checker stays under its expression limit.
    private func lifecycleObservers(_ content: some View) -> some View {
        content
            // `prepare` may change nothing else, so this still lands the list as freshly opened.
            .onChange(of: vm.resetToken) {
                if menuOpen { closeMenus() }
                if argumentFocused != nil { argumentFocused = nil }
                land()
            }
            // ⇧⌘P and ⌘. arrive as tokens rather than key presses; see `PaletteState`.
            .onChange(of: vm.pinChordToken) { performShortcut(.pin) }
            .onChange(of: vm.stopChordToken) { performShortcut(.stop) }
            .onChange(of: vm.queryRewriteToken) { handleQueryRewriteTokenChange() }
            .onChange(of: vm.favoriteSlotToken) {
                if let index = vm.favoriteSlotIndex {
                    if isCollapsed {
                        if compactCommands.indices.contains(index) {
                            runCompactCommand(compactCommands[index])
                        }
                    } else {
                        performShortcut(.favoriteSlot(index))
                    }
                }
            }
            .onChange(of: vm.widgetCommandToken) {
                widgetActions.handleCommand(
                    landingSelection: screen.landingSelection, menuOpen: menuOpen, openActions: openActions
                )
            }
            // One optional makes "exactly one menu" structural; this only presents it.
            .onChange(of: openMenu) {
                guard menuOpen else { return }
                syncMenuPanel(presenting: true)
            }
            .onChange(of: vm.openWithToken) {
                presentPendingOpenWithMenu(fromActions: false)
            }
            // The hosted tree is its own hierarchy, so the highlight has to be pushed into it.
            .onChange(of: menuHighlight.row) { syncMenuPanel(presenting: false) }
            .onChange(of: vm.menuQuery) { menuQueryChanged() }
            .onDisappear(perform: handleDisappear)
            .onChange(of: hostWindow == nil) { _, detached in
                if detached, menuOpen || vm.menuOpen { closeMenus() }
            }
            // The first show builds this view after `prepare`, so no handler saw that reset.
            .onAppear(perform: handleFirstAppear)
            .modifier(SearchFieldHiding(hidden: hidesSearchField, apply: applySearchFieldHiding))
            .onChange(of: presentation) { handlePresentationChange() }
            .onChange(of: core.autofillCoordinator.compactProvider) {
                guard vm.isVisible else { return }
                vm.disarmHoverHighlight(pointerAt: NSEvent.mouseLocation)
                core.paletteCoordinator.syncPaletteSize()
            }
    }

    private func handleFirstAppear() {
        let coord = snapshotCoordinator
        let resolve: (PaletteMode, String, Int) -> String? = { [weak coord] mode, query, index in
            guard let snapshot = coord?.tracker.current,
                snapshot.mode == mode.rawValue, snapshot.query == query
            else { return nil }
            return snapshot.rowID(at: index)
        }
        vm.navigationRowID = resolve
        searchFocused = !screen.hidesSearchField
        land()
        if let request = vm.pendingArgument { focusPendingArgument(request) }
        if vm.mode == .emoji { scheduleEmojiAISearch() }
    }

    private func handleDisappear() {
        emojiAISearch.cancel()
        if menuOpen { closeMenus() } else { menuPanel.hide() }
        if let panel = hostWindow as? PalettePanel {
            panel.onHeaderFieldBoundaryArrow = nil
        }
    }

    private func handleQueryRewriteTokenChange() {
        if menuOpen { closeMenus() }
        searchFocused = true
        // Next turn, past the refocus that selects all, so typing extends the answer.
        let token = vm.focusToken
        let rewrite = vm.queryRewriteToken
        let query = vm.query
        Task { @MainActor in
            guard vm.acceptsFocus(token), vm.queryRewriteToken == rewrite, vm.query == query,
                searchFocused, argumentFocused == nil, keyOwner == .palette,
                let panel = hostWindow as? PalettePanel, panel.isKeyWindow
            else { return }
            panel.moveFieldEditorCaretToEnd()
        }
    }

    private func handlePresentationChange() {
        if openMenu == .actions, selectedWidgetSlot != nil { closeMenus() }
        resetCompactSelection()
        vm.disarmHoverHighlight(pointerAt: NSEvent.mouseLocation)
        core.paletteCoordinator.syncPaletteSize()
        let current = snapshotCoordinator.tracker.current
        if current.mode != snapshotMode || current.query != vm.query || current.filter != activeFilter {
            reconcileSnapshot(screen: screen, forceLanding: true)
        }
    }
}
