import SwiftUI

struct RootPaletteView: View {
    @Environment(AppCore.self) private var core
    @Environment(PaletteState.self) private var vm
    @Environment(AppIndex.self) private var appIndex
    @Environment(ClipboardStore.self) private var store
    @Environment(FavoritesStore.self) private var favorites
    @Environment(VisibilityStore.self) private var visibility
    @Environment(CalculatorHistoryStore.self) private var calcHistory
    /// Observed so the card re-evaluates when a snapshot lands or consent changes.
    @Environment(CurrencyRateStore.self) private var currencyRates
    @Environment(EmojiIndex.self) private var emojiIndex
    @Environment(EmojiAISearchService.self) private var emojiAISearch
    @Environment(FrequentEmojiStore.self) private var frequentEmoji
    @Environment(FileSearchSession.self) private var fileSearch
    @Environment(DictionarySession.self) private var dictionary
    @Environment(MenuSearchSession.self) private var menuSearch
    @Environment(WindowSwitchSession.self) private var windowSwitch
    @Environment(CalendarStore.self) private var calendarStore
    /// Observed so the join card's countdown redraws on the minute boundary.
    @Environment(MeetingClock.self) private var meetingClock
    @Environment(UninstallSession.self) private var uninstall
    @Environment(QuicklinkStore.self) private var quicklinks
    @Environment(SnippetsStore.self) private var snippets
    @Environment(ExtensionManager.self) private var extensions
    @Environment(RootWidgetStore.self) private var widgetStore
    @Environment(ExtensionWidgetManager.self) private var widgetManager
    @Environment(AppSettings.self) private var settings
    @Environment(\.metrics) private var metrics
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    /// Kept apart from the search field's own focus. See docs/features/palette.md.
    @FocusState private var argumentFocused: String?
    /// Which in-window menu is open; at most one, so the state cannot disagree with itself.
    @State private var openMenu: OpenMenu?
    @State private var openWithReturnsToActions = false
    /// Sampled once by `openActions`, so the running-only rows can't appear while the menu is up.
    @State private var selectionIsRunning = false
    @State private var menuHighlight = PaletteState.MenuHighlight(row: 0)
    @State private var modelMenu: ModelMenu?
    /// The argument field whose choices are up, so `menuContent` can rebuild the same menu.
    @State private var argumentOptionsField: String?
    @State private var inputOptions: PopoverMenuContent?
    @State private var menuPanel = MenuPanelController()
    /// The palette's own window, reported by `WindowReader`; the menu hangs off its frame.
    @State private var hostWindow: NSWindow?
    @State private var installedEscapePanelID: ObjectIdentifier?
    /// The pending scroll request; modes are exclusive, so one piece of state serves all.
    @State private var scroll = ScrollIntent(kind: .top)
    @State private var compactSelection = CompactBarSelection()
    @State private var snapshotCoordinator = PaletteSnapshotCoordinator()

    private var presentation: PalettePresentation { core.paletteCoordinator.presentation }
    private var isCollapsed: Bool { presentation != .expanded }
    private var bareWindow: Bool { presentation == .compactBar }

    private var canActOnSelection: Bool {
        switch presentation {
        case .expanded: true
        case .compactBar: false
        case .compactWidgets: selectedWidgetSlot != nil
        }
    }

    private var isLauncherEmptyQuery: Bool {
        vm.mode == .launcher && vm.query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var visibleWidgetSlots: [WidgetSlot] {
        guard !bareWindow, isLauncherEmptyQuery else { return [] }
        return widgetStore.visibleSlots()
    }

    private var selectedWidgetSlot: (index: Int, slot: WidgetSlot)? {
        let slots = visibleWidgetSlots
        guard let idx = presentation.selectedWidgetIndex(vm.selectedWidgetIndex, count: slots.count) else {
            return nil
        }
        return (idx, slots[idx])
    }

    private var renderingOutset: CGFloat { presentation.renderingOutset }

    private var screen: any PaletteScreen {
        switch vm.mode {
        case .launcher:
            return makeLauncherScreen(snapshotGeneration: snapshotCoordinator.tracker.current.generation)
        case .uninstall:
            return UninstallScreen(
                session: uninstall, core: core, vm: vm, openActions: openActions)
        case .quicklinks:
            return QuicklinkListScreen(
                store: quicklinks, core: core, vm: vm, openActions: openActions,
                openArgumentOptions: openArgumentOptions)
        case .quicklinkEditor:
            return QuicklinkEditorScreen(
                coordinator: core.quicklinkCoordinator, openMenuCorner: menuCorner,
                openInputMenu: openInputOptions)
        case .snippets:
            return SnippetsScreen(
                store: snippets, core: core, vm: vm, openActions: openActions)
        case .snippetEditor:
            return SnippetEditorScreen(
                coordinator: core.snippetCoordinator, openMenuCorner: menuCorner,
                openInputMenu: openInputOptions)
        case .emoji:
            return makeEmojiScreen()
        case .fileSearch:
            return FileSearchScreen(
                session: fileSearch, core: core, vm: vm, openActions: openActions)
        case .menuSearch:
            return MenuSearchScreen(
                session: menuSearch, core: core, vm: vm, openActions: openActions)
        case .switchWindows:
            return WindowSwitchScreen(session: windowSwitch, core: core)
        case .rooms:
            return RoomsScreen(coordinator: core.roomCoordinator, session: core.roomSession, vm: vm)
        case .roomWindows:
            return RoomPickerScreen(
                coordinator: core.roomCoordinator, session: core.roomSession, vm: vm)
        case .schedule:
            return ScheduleScreen(
                store: calendarStore, clock: meetingClock, core: core, vm: vm,
                openActions: openActions)
        case .eventEditor:
            return EventEditorScreen(
                coordinator: core.calendarCoordinator, openMenuCorner: menuCorner,
                openInputMenu: openInputOptions)
        case .customCommandEditor:
            return CustomCommandEditorScreen(
                coordinator: core.customCommandCoordinator, openMenuCorner: menuCorner,
                openInputMenu: openInputOptions)
        case .customCommands:
            return CustomCommandListScreen(
                store: core.customCommands, coordinator: core.customCommandCoordinator,
                vm: vm, metrics: metrics, openActions: openActions)
        case .meetingDetails:
            return MeetingDetailsScreen(store: calendarStore, core: core)
        case .clipboard:
            return ClipboardScreen(
                store: store, core: core, vm: vm, openActions: openActions,
                scrollToFollow: { scroll = ScrollIntent(kind: .follow) })
        case .ai:
            return AIScreen(
                vm: vm, metrics: metrics, chat: quickAI,
                coordinator: core.quickAICoordinator, chatCoordinator: core.aiChatCoordinator,
                openAttachments: toggleAIAttachments)
        case .aiHistory:
            return ChatHistoryScreen(
                history: core.chatHistory, chat: quickAI, coordinator: core.quickAICoordinator,
                vm: vm, openActions: openActions, metrics: metrics)
        case .dictionary:
            return DictionaryScreen(session: dictionary, core: core, vm: vm)
        case .calculatorHistory:
            return CalculatorHistoryScreen(
                history: calcHistory, currencyRates: currencyRates, core: core, vm: vm,
                openActions: openActions)
        case .extensionCommand:
            return ExtensionCommandScreen(
                screen: extensionScreen, extensions: extensions, vm: vm, openActions: openActions)
        case .focusTimer:
            return FocusTimerScreen(coordinator: core.focusTimerCoordinator, core: core, vm: vm)
        case .totp:
            return TOTPScreen(store: core.totpStore, core: core, vm: vm)
        case .duckDuckGoEmail:
            return DuckDuckGoEmailScreen(service: core.duckDuckGoEmailService, core: core, vm: vm)
        case .systemsReaderSave:
            return SystemsReaderSaveScreen(service: core.systemsReaderService)
        case .keesz:
            return KeeSZScreen(service: core.keeSZService, core: core, vm: vm)
        case .bitwarden:
            return BitwardenScreen(service: core.bitwardenService, core: core, vm: vm)
        case .systemStats:
            return StatsScreen(core: core, vm: vm)
        case .switchTranscriptionModel:
            return DictationModelSwitcherScreen(core: core, vm: vm)
        }
    }

    private var extensionScreen: ExtensionScreen {
        guard vm.mode == .extensionCommand, case .rendered(let tree) = extensions.state else {
            return .empty
        }
        return ExtensionScreen(tree: tree, query: vm.query)
    }

    private func makeLauncherScreen(
        snapshotGeneration: UInt64,
        displaySelection: Int? = nil
    ) -> LauncherScreen {
        LauncherScreen(
            appIndex: appIndex, favorites: favorites, visibility: visibility,
            currencyRates: currencyRates, core: core, vm: vm, running: selectionIsRunning,
            meeting: core.calendarCoordinator.cardedMeeting, now: meetingClock.now,
            snapshotGeneration: snapshotGeneration, displaySelection: displaySelection,
            openActions: openActions, openArgumentOptions: openArgumentOptions,
            scrollToFollow: { scroll = ScrollIntent(kind: .follow) },
            validateStamp: validateLauncherStamp,
            commitSelection: commitLauncherSelection)
    }

    private var snapshotMode: String {
        isCollapsed ? "\(vm.mode.rawValue):compact" : vm.mode.rawValue
    }

    private var activeFilter: String {
        switch vm.mode {
        case .clipboard: String(describing: vm.clipboardFilter)
        case .fileSearch: String(describing: vm.fileSearchFilter)
        case .emoji: String(describing: vm.emojiCategoryFilter)
        case .dictionary: String(describing: dictionary.scope)
        case .snippets: vm.snippetFolderPath ?? ""
        default: ""
        }
    }

    private static func rowIDs(in screen: any PaletteScreen) -> [String] {
        func extract<S: PaletteScreen>(_ resolved: S) -> [String] {
            resolved.rows.map { ($0.id as? String) ?? String(describing: $0.id) }
        }
        return extract(screen)
    }

    private func snapshotInput(for screen: any PaletteScreen) -> PaletteSnapshotInput {
        PaletteSnapshotInput(
            mode: snapshotMode,
            query: vm.query,
            filter: activeFilter,
            rowIDs: Self.rowIDs(in: screen))
    }

    private func effectiveLanding(
        in screen: any PaletteScreen, rowIDs: [String], restoringSelection: Bool
    ) -> Int {
        let restored = restoringSelection ? vm.restoredIndex(in: rowIDs) : nil
        return restored ?? screen.landingSelection
    }

    private func previewSnapshot(for screen: any PaletteScreen) -> PaletteSnapshotResolution {
        let input = snapshotInput(for: screen)
        return snapshotCoordinator.tracker.preview(
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs,
            currentSelection: vm.selection,
            landingSelection: effectiveLanding(
                in: screen, rowIDs: input.rowIDs,
                restoringSelection: vm.restoredSelection != nil))
    }

    private func resolvedScreenWithPreview() -> (
        screen: any PaletteScreen, preview: PaletteSnapshotResolution
    ) {
        var currentScreen = screen
        let preview = previewSnapshot(for: currentScreen)
        if var launcher = currentScreen as? LauncherScreen {
            launcher.snapshotGeneration = preview.snapshot.generation
            launcher.displaySelection = preview.selectedIndex
            currentScreen = launcher
        }
        return (currentScreen, preview)
    }

    @discardableResult
    private func reconcileSnapshot(
        screen: any PaletteScreen,
        forceLanding: Bool = false,
        restoringSelection: Bool = false
    ) -> PaletteSnapshotResolution {
        let input = snapshotInput(for: screen)
        let previousSelection = vm.selection
        let landing = effectiveLanding(
            in: screen, rowIDs: input.rowIDs, restoringSelection: restoringSelection)
        let resolution = snapshotCoordinator.tracker.reconcile(
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs,
            currentSelection: previousSelection,
            landingSelection: landing,
            forceLanding: forceLanding)
        if resolution.selectedIndex != previousSelection {
            vm.selection = resolution.selectedIndex
            if !forceLanding, resolution.preservedSelection {
                scroll = ScrollIntent(kind: .follow)
            } else if resolution.generationChanged {
                scroll = ScrollIntent(kind: resolution.selectedIndex == 0 ? .top : .center)
            }
        }
        return resolution
    }

    private func resolvedScreenWithReconcile(
        forceLanding: Bool = false,
        restoringSelection: Bool = false
    ) -> (screen: any PaletteScreen, resolution: PaletteSnapshotResolution) {
        var currentScreen = screen
        let resolution = reconcileSnapshot(
            screen: currentScreen, forceLanding: forceLanding,
            restoringSelection: restoringSelection)
        if var launcher = currentScreen as? LauncherScreen {
            launcher.snapshotGeneration = resolution.snapshot.generation
            launcher.displaySelection = resolution.selectedIndex
            currentScreen = launcher
        }
        return (currentScreen, resolution)
    }

    private func validateLauncherStamp(
        _ stamp: ActivationStamp
    ) -> (screen: LauncherScreen, index: Int)? {
        guard vm.mode == .launcher, !isCollapsed else { return nil }
        var launcher = makeLauncherScreen(snapshotGeneration: snapshotCoordinator.tracker.current.generation)
        let resolution = reconcileSnapshot(screen: launcher)
        guard let index = resolution.snapshot.validatedIndex(for: stamp) else { return nil }
        launcher.snapshotGeneration = resolution.snapshot.generation
        launcher.displaySelection = index
        return (launcher, index)
    }

    private func makeEmojiScreen() -> EmojiScreen {
        EmojiScreen(
            index: emojiIndex, frequent: frequentEmoji, pinned: core.pinnedEmoji, core: core, vm: vm,
            tone: settings.emojiSkinTone, defaultColumns: settings.emojiGridColumns,
            openActions: openActions,
            commitSelection: commitEmojiSelection)
    }

    private func commitLauncherSelection(_ index: Int) {
        guard vm.mode == .launcher else { return }
        let launcher = makeLauncherScreen(snapshotGeneration: snapshotCoordinator.tracker.current.generation)
        let input = snapshotInput(for: launcher)
        snapshotCoordinator.tracker.commitSelection(
            index: index,
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs)
    }

    private func commitEmojiSelection(_ index: Int) {
        guard vm.mode == .emoji else { return }
        let emoji = makeEmojiScreen()
        let input = snapshotInput(for: emoji)
        snapshotCoordinator.tracker.commitSelection(
            index: index,
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs)
    }

    private var hasMarkedText: Bool {
        (hostWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private var keyOwner: PaletteState.KeyOwner { vm.keyOwner(markedText: hasMarkedText) }

    private func handleFormReturn(_ press: KeyPress) -> KeyPress.Result {
        guard !vm.isEditingField else { return .ignored }
        let modifiers = press.modifiers.intersection([.command, .control, .option, .shift])
        guard modifiers == .command else { return .ignored }
        activateSelection()
        return .handled
    }

    private var isExtensionForm: Bool {
        vm.mode == .extensionCommand && extensionScreen.kind == .form
    }

    private var menuOpen: Bool { openMenu != nil }

    // MARK: - Popover menu content

    /// The clipboard type filter's rows; activating one is the only way the filter changes.
    private var clipboardFilterContent: PopoverMenuContent {
        PopoverMenuContent(
            items: ClipboardFilter.allCases.enumerated().map { index, filter in
                PopoverMenuItem(
                    title: filter.title, systemImage: filter.systemImage,
                    startsSection: index == 1
                ) {
                    vm.clipboardFilter = filter
                }
            })
    }

    private var fileSearchFilterContent: PopoverMenuContent {
        PopoverMenuContent(
            items: FileSearchFilter.allCases.map { filter in
                PopoverMenuItem(title: filter.title, systemImage: filter.systemImage) {
                    vm.fileSearchFilter = filter
                }
            })
    }

    /// All Categories stays above the divider; the remaining rows match their section order.
    private var emojiCategoryContent: PopoverMenuContent {
        PopoverMenuContent(
            items: EmojiCategoryFilter.allCases.enumerated().map { index, filter in
                PopoverMenuItem(
                    title: filter.title, systemImage: filter.systemImage,
                    startsSection: index == 1
                ) {
                    vm.emojiCategoryFilter = filter
                }
            })
    }

    private var dictionaryScopeContent: PopoverMenuContent {
        PopoverMenuContent(
            items: DictionaryScope.allCases.map { scope in
                PopoverMenuItem(title: scope.title, systemImage: scope.systemImage) {
                    dictionary.select(scope)
                }
            })
    }

    private var appMenuContent: PopoverMenuContent {
        let appName = Bundle.main.appDisplayName
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let title = version.map { "\(appName) v\($0)" } ?? appName
        return PopoverMenuContent(
            header: title,
            items: [
                PopoverMenuItem(
                    title: String(localized: "Changelog"),
                    systemImage: "clock.arrow.trianglehead.2.counterclockwise.rotate.90"
                ) {
                    if let url = URL(string: "https://github.com/sauravsz/szcast/releases") {
                        openURL(url)
                    }
                },
                PopoverMenuItem(title: String(localized: "About szcast"), systemImage: "info.circle") {
                    core.settingsCoordinator.showAbout()
                },
                PopoverMenuItem(
                    title: String(localized: "Settings"), systemImage: "gearshape", shortcut: "⌘,"
                ) {
                    core.settingsCoordinator.showSettings()
                },
                PopoverMenuItem(
                    title: String(localized: "Quit \(appName)"),
                    systemImage: "rectangle.portrait.and.arrow.right",
                    startsSection: true, isDestructive: true
                ) {
                    NSApp.terminate(nil)
                }
            ])
    }

    /// The one source every menu path addresses rows through, so none can disagree.
    private var menuContent: PaletteMenuContent? {
        switch openMenu {
        case .actions:
            if let (widgetIndex, slot) = selectedWidgetSlot {
                let page = vm.widgetPageByID[slot.id] ?? 0
                let rawMenu = WidgetActionPanelBuilder.menuContent(
                    for: slot,
                    index: widgetIndex,
                    page: page,
                    core: core,
                    widgetStore: widgetStore,
                    extensions: extensions,
                    widgetManager: widgetManager,
                    onConfigure: { configureWidgetSlot(slot) },
                    onShowError: { message in
                        Task {
                            _ = await core.reportFailure(
                                title: String(localized: "Widget Error"),
                                message: message,
                                symbol: "exclamationmark.triangle",
                                recovery: nil)
                        }
                    })
                let filtered = rawMenu.matching(
                    ActionMenuSearchQuery(vm.menuQuery),
                    rawQuery: vm.menuQuery,
                    learningSnapshot: core.learningStore.snapshot(for: .actionMenu),
                    learningContext: core.currentLearningContext())
                return PaletteMenuContent(
                    popover: filtered.content, selection: $menuHighlight.row,
                    visibleRows: Theme.Size.appMenuVisibleRows,
                    search: PopoverMenu.Search(
                        placeholder: String(localized: "Search actions…"), placement: .bottom),
                    onActivate: activateMenuItem, preferredSelection: filtered.bestMatch)
            }
            let (resolved, preview) = resolvedScreenWithPreview()
            guard snapshotCoordinator.menuSnapshotGeneration == preview.snapshot.generation else {
                return nil
            }
            if let stamp = snapshotCoordinator.menuActionStamp {
                guard preview.snapshot.validatedIndex(for: stamp) != nil else { return nil }
            } else if !preview.snapshot.rowIDs.isEmpty {
                return nil
            }
            return resolved.menuContent(
                at: preview.selectedIndex, searchQuery: ActionMenuSearchQuery(vm.menuQuery),
                menuSelection: $menuHighlight.row,
                onActivate: activateMenuItem)
        case .openWith(let targetURL):
            let filtered = OpenWithMenu.content(for: targetURL, core: core)
                .matching(
                    ActionMenuSearchQuery(vm.menuQuery),
                    rawQuery: vm.menuQuery,
                    learningSnapshot: core.learningStore.snapshot(for: .actionMenu),
                    learningContext: core.currentLearningContext())
            return PaletteMenuContent(
                popover: filtered.content, selection: $menuHighlight.row,
                visibleRows: Theme.Size.appMenuVisibleRows,
                search: PopoverMenu.Search(
                    placeholder: String(localized: "Search applications…"), placement: .bottom),
                onActivate: activateMenuItem, preferredSelection: filtered.bestMatch)
        case .app:
            let filtered = appMenuContent.matching(
                ActionMenuSearchQuery(vm.menuQuery),
                rawQuery: vm.menuQuery,
                learningSnapshot: core.learningStore.snapshot(for: .actionMenu),
                learningContext: core.currentLearningContext())
            return PaletteMenuContent(
                popover: filtered.content, selection: $menuHighlight.row,
                visibleRows: Theme.Size.appMenuVisibleRows,
                search: PopoverMenu.Search(
                    placeholder: String(localized: "Search for actions…"), placement: .bottom),
                onActivate: activateMenuItem, preferredSelection: filtered.bestMatch)
        case .clipboardFilter:
            return headerMenu(
                clipboardFilterContent, width: metrics.size.clipboardFilterMenuWidth)
        case .fileSearchFilter:
            return headerMenu(fileSearchFilterContent, width: metrics.size.fileSearchFilterMenuWidth)
        case .emojiCategory:
            return headerMenu(emojiCategoryContent, width: metrics.size.emojiCategoryMenuWidth)
        case .dictionaryScope:
            return headerMenu(dictionaryScopeContent, width: metrics.size.fileSearchFilterMenuWidth)
        case .aiModel:
            guard let modelMenu else { return nil }
            let query = vm.menuQuery
            return headerMenu(modelMenu.content, width: metrics.size.menuWidth) { index in
                guard self.modelMenu === modelMenu, vm.menuQuery == query else { return }
                activateMenuItem(index)
            }
        case .aiReasoning:
            return headerMenu(
                AIModelMenu.reasoning(
                    coordinator: core.aiChatCoordinator, chat: quickAI),
                width: metrics.size.menuWidth)
        case .aiAttachments:
            guard !quickAI.pendingAttachments.isEmpty else { return nil }
            return headerMenu(
                AIModelMenu.attachments(
                    coordinator: core.aiChatCoordinator, chat: quickAI),
                width: metrics.size.menuWidth)
        case .argumentOptions:
            guard let field = argumentOptionsField,
                let popover = headerAccessory?.optionsMenu(field)
            else { return nil }
            return headerMenu(popover, width: metrics.size.menuWidth)
        case .inputOptions(let corner):
            guard let inputOptions else { return nil }
            let width: CGFloat =
                switch corner {
                case .belowControl(let frame, _): max(metrics.size.formMenuMinimumWidth, frame.width)
                default: metrics.size.formMenuMinimumWidth
                }
            return headerMenu(
                inputOptions, width: width, extraRowsHeight: metrics.size.formMenuExtraRowsHeight)
        case .extensionAccessory:
            return extensionCommandScreen?.searchAccessoryMenu(
                searchQuery: ActionMenuSearchQuery(vm.menuQuery),
                menuSelection: $menuHighlight.row, onActivate: activateMenuItem)
        case nil: return nil
        }
    }

    var body: some View {
        _ = settings.appThemePreset
        // Resolve the screen once per render, so the flat index can't drift from the rows.
        let (screen, preview) = resolvedScreenWithPreview()
        let snapshotInput = PaletteSnapshotInput(
            mode: preview.snapshot.mode,
            query: preview.snapshot.query,
            filter: preview.snapshot.filter,
            rowIDs: preview.snapshot.rowIDs)
        let count = preview.snapshot.rowIDs.count
        let sel = preview.selectedIndex
        let resolvedHeaderAccessory =
            isCollapsed ? nil : screen.headerAccessory(at: sel, focus: $argumentFocused)
        let widgetSelected = selectedWidgetSlot != nil
        // An extension's Form has no rows to count, but ↵ still acts.
        let showActionGroup =
            widgetSelected
            || ((count > 0 || screen.actsWithoutRows) && screen.hasPrimaryAction(at: sel))

        // One header position, so focus survives the swap. See docs/features/palette.md.
        return keyHandlers(
            stateObservers(
                Group {
                    if bareWindow {
                        Color.clear
                    } else if presentation == .compactWidgets {
                        compactWidgetsBody
                    } else {
                        screen.body(selection: sel, scroll: scroll)
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) { header(accessory: resolvedHeaderAccessory) }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !isCollapsed {
                        bottomBar(
                            pillLabel: widgetSelected
                                ? String(localized: "Open") : screen.primaryActionTitle,
                            showActionGroup: showActionGroup,
                            formPrimaryShortcut: !widgetSelected
                                && screen.hidesSearchField && screen.actsWithoutRows,
                            primaryActionEnabled: widgetSelected
                                || screen.isPrimaryActionEnabled(at: sel),
                            showActions: widgetSelected || screen.hasActions(at: sel))
                    }
                }
                // No title bar, so this thin top margin is the only place left to grab the panel.
                .overlay(alignment: .topLeading) { topDragStrip }
                // The menu lives in its own window; this only reports the one to hang it from.
                .background(
                    WindowReader {
                        hostWindow = $0
                        installHeaderArrowHandler(in: $0)
                        installHeaderEscapeHandler(in: $0)
                    }
                )
                // The window's frame is the size source, so the glass and clip stay matched.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(
                    bareWindow ? .clear : Theme.Colors.panelOpaqueBackground
                )
                .overlay {
                    Theme.Colors.dialogDimming
                        .opacity(core.isDimmingPaletteForDialog && !bareWindow ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .animation(
                    reduceMotion
                        ? nil
                        : .easeOut(
                            duration: core.isDimmingPaletteForDialog
                                ? Theme.Duration.dialogEnter : Theme.Duration.dialogExit),
                    value: core.isDimmingPaletteForDialog
                )
                // Also the window's shape: without it, macOS shadows the default window outline.
                .overlay {
                    if !bareWindow, settings.appThemePreset.isFunUs {
                        RoundedRectangle(cornerRadius: metrics.radius.panel, style: .continuous)
                            .inset(by: -renderingOutset)
                            .strokeBorder(Theme.Colors.border, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: bareWindow ? 0 : metrics.radius.panel, style: .continuous
                    )
                    .inset(by: -renderingOutset)),
                snapshotInput: snapshotInput,
                selection: sel),
            selection: sel
        )
        .padding(renderingOutset)
        .tint(Theme.Colors.settingsAccent)
    }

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
    @ViewBuilder
    private func stateObservers(
        _ content: some View, snapshotInput: PaletteSnapshotInput, selection sel: Int
    ) -> some View {
        emojiObservers(content)
            .onChange(of: snapshotInput) { _, _ in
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
            .onChange(of: vm.selection) { _, newSelection in
                let input = self.snapshotInput(for: screen)
                let committed = snapshotCoordinator.tracker.current
                if input.mode == committed.mode, input.query == committed.query,
                   input.filter == committed.filter, input.rowIDs == committed.rowIDs
                {
                    snapshotCoordinator.tracker.noteSelection(index: newSelection)
                }
            }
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
            .onChange(of: vm.query) {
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
            .onChange(of: vm.mode) {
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
            // `prepare` may change nothing else, so this still lands the list as freshly opened.
            .onChange(of: vm.resetToken) {
                if menuOpen { closeMenus() }
                if argumentFocused != nil { argumentFocused = nil }
                land()
            }
            // ⌘. arrives as a token rather than a key press. See `PaletteState.pinChordToken`.
            .onChange(of: vm.pinChordToken) { performShortcut(.pin) }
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
                handleWidgetCommandAction()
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
            .onDisappear {
                emojiAISearch.cancel()
                if menuOpen { closeMenus() } else { menuPanel.hide() }
                (hostWindow as? PalettePanel)?.onHeaderFieldBoundaryArrow = nil
            }
            .onChange(of: hostWindow == nil) { _, detached in
                if detached, menuOpen || vm.menuOpen { closeMenus() }
            }
            // The first show builds this view after `prepare`, so no handler saw that reset.
            .onAppear {
                vm.navigationRowID = { [weak coordinator = snapshotCoordinator] mode, query, index in
                    guard let snapshot = coordinator?.tracker.current,
                        snapshot.mode == mode.rawValue, snapshot.query == query
                    else { return nil }
                    return snapshot.rowID(at: index)
                }
                searchFocused = !screen.hidesSearchField
                land()
                if let request = vm.pendingArgument { focusPendingArgument(request) }
                if vm.mode == .emoji { scheduleEmojiAISearch() }
            }
            .modifier(SearchFieldHiding(hidden: hidesSearchField, apply: applySearchFieldHiding))
            .onChange(of: presentation) { handlePresentationChange() }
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

    /// Split from `body`: one chain of this length is past what the type-checker will infer.
    @ViewBuilder
    private func keyHandlers(_ content: some View, selection sel: Int) -> some View {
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
                if vm.isComposing { return .ignored }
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
                if vm.isComposing { return .ignored }
                if presentation == .compactWidgets {
                    let slots = visibleWidgetSlots
                    guard !slots.isEmpty else { return .ignored }
                    vm.selectedWidgetIndex = min(vm.selectedWidgetIndex ?? 0, slots.count - 1)
                    return .handled
                }
                if isCollapsed {
                    if press.modifiers.contains([.command, .shift]),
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
                    press.modifiers.contains([.command, .shift]) || vm.selectedWidgetIndex != nil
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
                if vm.isComposing { return .ignored }
                if moveCompactSelection(-1, modifiers: press.modifiers) { return .handled }
                if let (idx, slot) = selectedWidgetSlot {
                    if press.modifiers.contains([.command, .option]) {
                        reorderSelectedWidget(slot: slot, index: idx, delta: -1)
                        return .handled
                    }
                    if press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) {
                        stepWidgetHorizontal(index: idx, slot: slot, delta: -1)
                        return .handled
                    }
                }
                return moveHorizontally(-1, modifiers: press.modifiers) ? .handled : .ignored
            }
            .onKeyPress(keys: [.rightArrow], phases: [.down, .repeat]) { press in
                if vm.isControlListOpen { return .ignored }
                if menuOpen { return .handled }
                if vm.isComposing { return .ignored }
                if moveCompactSelection(1, modifiers: press.modifiers) { return .handled }
                if let (idx, slot) = selectedWidgetSlot {
                    if press.modifiers.contains([.command, .option]) {
                        reorderSelectedWidget(slot: slot, index: idx, delta: 1)
                        return .handled
                    }
                    if press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) {
                        stepWidgetHorizontal(index: idx, slot: slot, delta: 1)
                        return .handled
                    }
                }
                return moveHorizontally(1, modifiers: press.modifiers) ? .handled : .ignored
            }
            .onKeyPress(keys: [.space], phases: .down) { press in
                guard !bareWindow, !menuOpen, !vm.isComposing, !vm.isControlListOpen,
                    press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
                    let (_, slot) = selectedWidgetSlot
                else { return .ignored }
                activateWidgetSlot(slot)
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
                    return vm.isComposing ? .ignored : .handled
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
                // If an open control list failed to claim Escape, dismiss it instead of trapping focus.
                if vm.isControlListOpen {
                    if vm.mode == .extensionCommand {
                        vm.dismissControlList()
                        return .handled
                    }
                    vm.noteControlListOpen(false)
                }
                if hasMarkedText {
                    vm.isComposing = true
                    if !menuOpen { return .ignored }
                } else if vm.isComposing {
                    vm.isComposing = false
                }
                if !menuOpen, vm.menuOpen { closeMenus() }
                let effectiveQuery =
                    (vm.mode == .bitwarden && !core.bitwardenService.isUnlocked)
                    || vm.mode.isNativeEditor
                    ? "" : vm.query
                switch PaletteEscapeAction.resolve(
                    menuOpen: menuOpen, menuQuery: vm.menuQuery,
                    argumentFocused: argumentFocused != nil, query: effectiveQuery, mode: vm.mode,
                    canGoBack: vm.canGoBack || (vm.mode == .snippets && vm.snippetFolderPath != nil),
                    behavior: settings.escapeKeyBehavior,
                    compactRootExpanded: settings.compactMode && vm.mode == .launcher
                        && presentation == .expanded)
                {
                case .clearMenuQuery, .closeMenu:
                    escapeMenu()
                case .leaveArgumentField:
                    returnFocusToSearchField()
                case .clearQuery:
                    vm.query = ""
                case .exitExtensionScreen:
                    core.extensionCoordinator.exitExtensionScreen()
                case .goBack:
                    goBack()
                case .collapsePalette:
                    vm.query = ""
                    vm.forceExpanded = false
                    resetCompactSelection()
                case .hidePalette:
                    core.paletteCoordinator.hidePalette()
                    if settings.escapeKeyBehavior == .closeAndPopToRoot {
                        core.paletteCoordinator.popToRootNow()
                    }
                }
                return .handled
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
                if !isWidgetSelectionActive(screen: currentScreen) {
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
                guard !bareWindow, !menuOpen, !vm.isComposing,
                    press.modifiers.intersection([.command, .control, .option, .shift]) == .control,
                    ASCIIKeyboardLayout.matches(press.key, character: "x"),
                    selectedWidgetSlot != nil
                else { return .ignored }
                removeSelectedWidget()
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

    private var topDragStrip: some View {
        Color.clear
            // Compact, it stops at the capsule, so a button keeps its whole press.
            .frame(width: compactCapsuleWidth, height: metrics.size.headerPadding)
            .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
    }

    /// A header sliver nothing occupies — safe to drag; the search field handles its own.
    private func headerGutter(width: CGFloat) -> some View {
        Color.clear
            .frame(width: width)
            .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
    }

    private func beginDrag() { core.paletteCoordinator.beginPaletteDrag() }
    private func endDrag() { core.paletteCoordinator.endPaletteDrag() }

    /// A command can push a Form over its own list, which takes the keyboard mid-session.
    private func applySearchFieldHiding(_ hidden: Bool) {
        searchFocused = !hidden
        if hidden { vm.query = "" }
    }

    private func header(accessory: PaletteHeaderAccessory?) -> some View {
        VStack(spacing: 0) {
            headerBar(accessory: accessory)
                // The field stops where the capsule will, so it never runs under a button.
                .frame(width: compactCapsuleWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Behind the row, which a glass container would otherwise paint over.
                .background(alignment: .topLeading) {
                    if bareWindow {
                        CompactBar(
                            commands: compactCommands, selection: compactSelection.command,
                            onRun: runCompactCommand, onSettled: { hostWindow?.invalidateShadow() })
                    }
                }
        }
        // Next turn, once the show's `land()` and search refocus are done, so neither undoes it.
        .onChange(of: vm.pendingArgument) { _, request in
            guard let request else { return }
            Task { @MainActor in
                focusPendingArgument(request, requiresKeyWindow: true)
            }
        }
        .onChange(of: argumentFocused) { _, field in vm.noteEditingField(field != nil) }
        .onChange(of: quickAI.pendingAttachments.map(\.id)) { refreshAttachmentsMenu() }
    }

    private var compactCommands: [CommandID] {
        settings.compactBarCommands.filter(appIndex.isCommandEnabled)
    }

    private var compactWidgetsBody: some View {
        let slots = visibleWidgetSlots
        return WidgetRowView(
            slots: slots,
            compact: true,
            selectedIndex: selectedWidgetSlot?.index,
            pagesByID: vm.widgetPageByID,
            showSlotBadges: vm.optionCommandHeld && selectedWidgetSlot == nil,
            showItemBadgesForSelected: vm.commandHeld || vm.optionCommandHeld,
            onSelectSlot: { idx in
                vm.selectedWidgetIndex = idx
            },
            onSetPage: { widgetID, page in
                vm.widgetPageByID[widgetID] = page
            },
            onConfigureSlot: { slot in
                configureWidgetSlot(slot)
            },
            onShowError: { title, message in
                Task {
                    _ = await core.reportFailure(
                        title: title, message: message,
                        symbol: "exclamationmark.triangle",
                        recovery: nil)
                }
            },
            onRightClickSlot: { idx in
                vm.selectedWidgetIndex = idx
                vm.noteWidgetAction(.openActions)
            }
        )
        .padding(.horizontal, metrics.spacing.md)
        .padding(.top, metrics.size.compactHeight + metrics.spacing.md)
        .padding(.bottom, metrics.spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .top)
    }

    private func resetCompactSelection() {
        compactSelection.command = nil
        if isCollapsed { vm.selectedWidgetIndex = nil }
    }

    private func moveCompactSelection(_ step: Int, modifiers: EventModifiers = []) -> Bool {
        guard bareWindow, vm.query.isEmpty, !vm.isComposing, !menuOpen,
            !vm.isControlListOpen,
            modifiers.isDisjoint(with: [.command, .control, .option, .shift])
        else { return false }
        compactSelection.move(by: step, commands: compactCommands)
        return true
    }

    private func activateCompactSelection() {
        guard let command = compactSelection.command else { return }
        runCompactCommand(command)
    }

    private func runCompactCommand(_ command: CommandID) {
        guard bareWindow, vm.isVisible, compactCommands.contains(command) else { return }
        withTransaction(\.disablesAnimations, true) {
            core.launcherCoordinator.runCommand(command)
        }
    }

    /// Where the compact capsule ends beside its buttons; nil outside the shortcut bar.
    private var compactCapsuleWidth: CGFloat? {
        guard bareWindow else { return nil }
        return CompactBarGeometry(metrics: metrics, count: compactCommands.count)
            .capsuleWidth(revealed: true)
    }

    private func headerBar(accessory: PaletteHeaderAccessory?) -> some View {
        HStack(alignment: .center, spacing: 0) {
            // Matches the list rows and section headers' own indent below.
            headerGutter(width: metrics.spacing.md * 2)
            // Every sub-screen leaves the same way, so the slot reads the same on all of them.
            if vm.mode != .launcher {
                HeaderBackButton(
                    label: hasBackStep ? String(localized: "Back") : String(localized: "Close"),
                    help: backHelp,
                    action: goBack)
            } else if settings.appThemePreset.isFunUs {
                ZStack {
                    Circle()
                        .fill(DashboardPalette.rausch)
                        .frame(width: 24, height: 24)
                    Image(systemName: vm.mode.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DashboardPalette.onAccent)
                }
                .frame(width: metrics.size.headerIconSlot)
                .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
            } else {
                Image(systemName: vm.mode.systemImage)
                    .font(metrics.typography.headerIcon)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: metrics.size.headerIconSlot)
                    .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
            }
            // slot + xl equals a row's icon + lg, so the query starts where the row titles do.
            headerGutter(width: metrics.spacing.xl)
            // One structural position: a field inside a branch loses first responder when it flips.
            headerField(accessory: accessory)
                .simultaneousGesture(TapGesture().onEnded { resetCompactSelection() })
            if let accessory {
                headerGutter(width: metrics.spacing.sm)
                accessory.view
                // Given room last: at the default priority it would split it with the field.
                Spacer(minLength: 0).layoutPriority(-1)
            }
            if tabOpensChat {
                headerGutter(width: metrics.spacing.md)
                quickAITabHint
            }
            if !isCollapsed, vm.mode == .snippets, let folderPath = vm.snippetFolderPath {
                headerGutter(width: metrics.spacing.md)
                SnippetFolderBreadcrumbButton(path: folderPath) {
                    vm.snippetFolderPath = nil
                }
            }
            if !isCollapsed, vm.mode == .clipboard {
                headerGutter(width: metrics.spacing.md)
                ClipboardFilterButton(
                    filter: vm.clipboardFilter, isOpen: openMenu == .clipboardFilter,
                    action: toggleClipboardFilter)
            }
            if !isCollapsed, vm.mode == .fileSearch {
                headerGutter(width: metrics.spacing.md)
                HeaderMenuButton(
                    title: vm.fileSearchFilter.title, systemImage: vm.fileSearchFilter.systemImage,
                    isOpen: openMenu == .fileSearchFilter,
                    help: String(localized: "Filter by type  ⌘P"),
                    action: toggleFileSearchFilter)
            }
            if !isCollapsed, vm.mode == .emoji {
                if settings.aiEnabled, !vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    headerGutter(width: metrics.spacing.sm)
                    EmojiAISearchButton(
                        isActive: vm.emojiShowingAIResults,
                        isSearching: emojiAISearch.isSearching(for: vm.query),
                        modelName: emojiAISearch.activeModelName ?? currentSelectedEmojiModelName
                    ) {
                        vm.emojiShowingAIResults.toggle()
                    }
                    .fixedSize()
                }
                headerGutter(width: metrics.spacing.md)
                HeaderMenuButton(
                    title: vm.emojiCategoryFilter.title,
                    systemImage: vm.emojiCategoryFilter.systemImage,
                    isOpen: openMenu == .emojiCategory,
                    help: String(localized: "Filter by category  ⌘P"),
                    action: toggleEmojiCategory)
            }
            if !isCollapsed, vm.mode == .dictionary, dictionary.hasThesaurus {
                headerGutter(width: metrics.spacing.md)
                HeaderMenuButton(
                    title: dictionary.scope.title, systemImage: dictionary.scope.systemImage,
                    isOpen: openMenu == .dictionaryScope,
                    help: String(localized: "Dictionary or thesaurus  ⌘P"),
                    action: toggleDictionaryScope)
            }
            if !isCollapsed, vm.mode == .ai {
                headerGutter(width: metrics.spacing.md)
                AIModelButton(
                    title: core.aiChatCoordinator.selectedModelTitle(for: quickAI),
                    icon: core.aiChatCoordinator.selectedModelIcon(for: quickAI),
                    isOpen: openMenu == .aiModel,
                    action: toggleAIModel)
                if !core.aiChatCoordinator.reasoningEfforts(for: quickAI).isEmpty {
                    headerGutter(width: metrics.spacing.md)
                    AIReasoningButton(
                        title: core.aiChatCoordinator.selectedReasoningTitle(for: quickAI),
                        isOpen: openMenu == .aiReasoning,
                        action: toggleAIReasoning)
                }
            }
            if !isCollapsed, let command = extensionCommandScreen,
                let accessory = command.searchAccessory
            {
                headerGutter(width: metrics.spacing.md)
                command.searchAccessoryButton(
                    accessory, isOpen: openMenu == .extensionAccessory,
                    action: toggleExtensionSearchAccessory)
            }
            if isCollapsed {
                if let meeting = core.calendarCoordinator.cardedMeeting {
                    CompactNextMeetingPill(meeting: meeting)
                }
                UpdatePill()
            }
            // The slack above and below, so the pill stays concentric with the capsule.
            headerGutter(
                width: bareWindow ? metrics.size.headerPadding : metrics.spacing.md * 2)
        }
        // Identical metrics in both states, so typing can't move the search bar.
        .frame(height: metrics.size.headerHeight)
        .padding(.top, metrics.size.headerPadding)
        .padding(.bottom, isCollapsed ? metrics.size.headerPadding : 0)
        .frame(maxWidth: .infinity)
    }

    /// Mode-gated ahead of the cast, which would otherwise cost every other mode a list build.
    private var extensionCommandScreen: ExtensionCommandScreen? {
        guard vm.mode == .extensionCommand else { return nil }
        return screen as? ExtensionCommandScreen
    }

    /// Whichever screen offers one; the compact bar has no room for it.
    private var headerAccessory: PaletteHeaderAccessory? {
        guard !isCollapsed else { return nil }
        let (resolved, preview) = resolvedScreenWithPreview()
        return resolved.headerAccessory(at: preview.selectedIndex, focus: $argumentFocused)
    }

    /// Nothing else advertises Tab, so the launcher says where it goes.
    private var quickAITabHint: some View {
        BarButton(chrome: .rounded, action: cycleMode) {
            HStack(spacing: metrics.spacing.sm) {
                Text("Quick AI")
                    .font(metrics.typography.bar)
                    .foregroundStyle(Theme.Colors.textSecondary)
                KeyCapChip(text: "⇥", style: .outline)
                    .accessibilityHidden(true)
            }
        }
        .tooltip(String(localized: "Press Tab to ask Quick AI"), edge: .bottom)
    }

    /// Resolved through `PaletteTabAction`, so the hint cannot promise the wrong destination.
    private var tabOpensChat: Bool {
        guard !isCollapsed, headerAccessory?.fieldNames.isEmpty ?? true else { return false }
        return PaletteTabAction.resolve(
            mode: vm.mode, aiEnabled: settings.aiEnabled,
            clipboardEnabled: settings.clipboardEnabled) == .ask
    }

    private var hidesSearchField: Bool { !isCollapsed && screen.hidesSearchField }

    private var currentSelectedEmojiModelName: String? {
        guard let selected = core.aiSettings.defaultModel else { return nil }
        switch selected {
        case .appleIntelligence: return AppleIntelligence.title
        case .localText(let id): return DictationTextModel(rawValue: id)?.title ?? id
        default: return selected.model
        }
    }

    private func hidesSearchField(accessory: PaletteHeaderAccessory?) -> Bool {
        guard !isCollapsed, accessory?.fieldNames.isEmpty ?? true else { return false }
        return screen.hidesSearchField
    }

    /// The field, kept mounted and hidden rather than swapped: a branch would tear its editor down.
    private func headerField(accessory: PaletteHeaderAccessory?) -> some View {
        let prompt = searchPrompt(accessory: accessory)
        let width = searchFieldWidth(accessory: accessory, prompt: prompt)
        let hidden = hidesSearchField(accessory: accessory)
        return searchField(prompt: prompt)
            // A ceiling, not a size, so the row squeezes a long query before the strip overruns.
            .frame(minWidth: width.map { min($0, metrics.size.searchFieldMinWidth) }, maxWidth: width)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }

    /// Fixed only where something shares the row: the accessory strip, or a screen's own title.
    private func searchFieldWidth(accessory: PaletteHeaderAccessory?, prompt: String) -> CGFloat? {
        if hidesSearchField(accessory: accessory) { return nil }
        return accessory.map { searchFieldWidth(for: $0, prompt: prompt) }
    }

    /// Capped to keep the strip on screen; empty, it measures the prompt so the strip follows it.
    private func searchFieldWidth(for accessory: PaletteHeaderAccessory, prompt: String) -> CGFloat {
        let font = metrics.typography.searchFieldNSFont
        let text = vm.query.isEmpty ? prompt : vm.query
        let typed = (text as NSString).size(withAttributes: [.font: font]).width
        let chrome = metrics.size.headerIconSlot + metrics.spacing.md * 3 + metrics.spacing.sm + metrics.spacing.xl
        let room = metrics.size.panelWidth - accessory.width - chrome
        // +8pt trailing breathing room so the text, caret, and selection never collide with the accessory.
        return min(
            max(typed + metrics.scaled(8), metrics.scaled(24)),
            max(room, metrics.size.searchFieldMinWidth))
    }

    private func searchPrompt(accessory: PaletteHeaderAccessory?) -> String {
        // Squeezed to the caret, the field has no room for a prompt; beside one it keeps it.
        if accessory?.placement == .afterQuery, vm.mode != .ai { return "" }
        if vm.mode == .extensionCommand, let placeholder = extensionScreen.searchPlaceholder {
            return placeholder
        }
        return vm.mode.placeholder
    }

    /// The one search field — empty it's a drag handle, and any text hands every press to editing.
    private func searchField(prompt: String) -> some View {
        PaletteSearchField(prompt: prompt)
            .focused($searchFocused)
            // Never branches on query — that tore down the field editor mid-keystroke once.
            .overlay {
                if settings.paletteDraggable {
                    EmptyFieldDragHandle(
                        // Marked text leaves `query` empty, and composing it is still editing.
                        isEmpty: vm.query.isEmpty && !vm.isComposing,
                        onBegan: beginDrag, onEnded: endDrag,
                        // A press that never moved was aimed at the field the handle covers.
                        onClick: { searchFocused = true })
                }
            }
    }

    /// The Uninstall screen's primary action is destructive, so its pill isn't white.
    private var pillTint: Color {
        vm.mode == .uninstall ? Theme.Colors.destructive : .primary
    }

    private func bottomBar(
        pillLabel: String, showActionGroup: Bool, formPrimaryShortcut: Bool,
        primaryActionEnabled: Bool, showActions: Bool
    ) -> some View {
        // Floating controls, no bar; the edge dissolve ghosts the rows passing beneath.
        HStack(spacing: metrics.spacing.xs) {
            HStack(spacing: 0) {
                appMenuButton
                UpdatePill()
            }
            .modifier(ExtensionToastSlot(extensions: extensions, showing: vm.mode == .extensionCommand))
            Spacer(minLength: 0)
            if showActionGroup {
                actionGroup(
                    pillLabel: pillLabel, formPrimaryShortcut: formPrimaryShortcut,
                    primaryActionEnabled: primaryActionEnabled,
                    showActions: showActions
                )
                .fixedSize()
            }
        }
        .padding(.horizontal, metrics.spacing.md)
        .frame(height: metrics.size.bottomBarHeight)
        .frame(maxWidth: .infinity)
    }

    private var appMenuButton: some View {
        MenuCircleButton {
            if openMenu == .app { closeMenus() } else { open(.app, highlighting: 0) }
        }
    }

    private func actionGroup(
        pillLabel: String, formPrimaryShortcut: Bool, primaryActionEnabled: Bool, showActions: Bool
    ) -> some View {
        HStack(spacing: 2) {
            BarButton(action: activateSelection) {
                HStack(spacing: metrics.spacing.sm) {
                    Text(pillLabel)
                        .font(metrics.typography.bar)
                        .foregroundStyle(pillTint)
                    if formPrimaryShortcut {
                        HStack(spacing: metrics.spacing.xxs) {
                            KeyCapChip(text: "⌘", style: .outline)
                            KeyCapChip(text: "↵", style: .outline)
                        }
                        .accessibilityHidden(true)
                    } else {
                        KeyCapChip(text: "↵", style: .outline)
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(!primaryActionEnabled)
            if showActions {
                BarButton(action: toggleActions) {
                    HStack(spacing: metrics.spacing.sm) {
                        Text("Actions")
                            .font(metrics.typography.bar)
                            .foregroundStyle(Theme.Colors.textSecondary)
                        HStack(spacing: metrics.spacing.xxs) {
                            KeyCapChip(text: "⌘", style: .outline)
                            KeyCapChip(text: "K", style: .outline)
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(metrics.spacing.xs)
        .frosted(in: Capsule())
    }

    /// The one path opening the Actions menu, sampling the state its rows depend on.
    private func openActions() {
        let (currentScreen, resolution) = resolvedScreenWithReconcile()
        snapshotCoordinator.menuActionStamp = resolution.snapshot.stamp(at: resolution.selectedIndex)
        snapshotCoordinator.menuSnapshotGeneration = resolution.snapshot.generation
        let launcher = currentScreen as? LauncherScreen
        selectionIsRunning = launcher.map { $0.isRunning(at: resolution.selectedIndex) } ?? false
        open(.actions, highlighting: 0)
    }

    private func toggleActions() {
        if openMenu == .actions {
            closeMenus()
        } else {
            openActions()
        }
    }

    /// Opens on the active filter, so the current value is the highlighted row like a pop-up's.
    private func toggleClipboardFilter() {
        if openMenu == .clipboardFilter {
            closeMenus()
            return
        }
        let active = ClipboardFilter.allCases.firstIndex(of: vm.clipboardFilter) ?? 0
        open(.clipboardFilter, highlighting: active)
    }

    private func toggleFileSearchFilter() {
        if openMenu == .fileSearchFilter {
            closeMenus()
            return
        }
        let active = FileSearchFilter.allCases.firstIndex(of: vm.fileSearchFilter) ?? 0
        open(.fileSearchFilter, highlighting: active)
    }

    private func performFilterAction() -> Bool {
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

    private func toggleEmojiCategory() {
        if openMenu == .emojiCategory {
            closeMenus()
            return
        }
        let active = EmojiCategoryFilter.allCases.firstIndex(of: vm.emojiCategoryFilter) ?? 0
        open(.emojiCategory, highlighting: active)
    }

    private func toggleDictionaryScope() {
        if openMenu == .dictionaryScope {
            closeMenus()
            return
        }
        guard dictionary.hasThesaurus else { return }
        let active = DictionaryScope.allCases.firstIndex(of: dictionary.scope) ?? 0
        open(.dictionaryScope, highlighting: active)
    }

    private func toggleExtensionSearchAccessory() {
        if openMenu == .extensionAccessory {
            closeMenus()
            return
        }
        guard let accessory = extensionCommandScreen?.searchAccessory else { return }
        let value = extensions.accessorySelection(accessory)
        open(.extensionAccessory, highlighting: accessory.index(of: value))
    }

    private func toggleAIModel() {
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
    private final class ModelMenu {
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

    private var quickAI: AIChatState { core.aiChats.quickAI }

    private func toggleAIAttachments() {
        if openMenu == .aiAttachments {
            closeMenus()
            return
        }
        open(.aiAttachments, highlighting: 0)
    }

    private func toggleAIReasoning() {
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
    private func headerMenu(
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
    private func open(_ menu: OpenMenu, highlighting row: Int) {
        vm.menuQuery = ""
        if menu != .aiModel { modelMenu = nil }
        menuHighlight = PaletteState.MenuHighlight(row: row)
        let source = snapshotCoordinator.tracker.current
        vm.noteMenuPresentation(generation: source.generation, rowID: source.rowID(at: vm.selection))
        openMenu = menu
        vm.menuOpen = true
    }

    private func closeMenus() {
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
            } else {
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

    private func presentPendingOpenWithMenu(fromActions: Bool) {
        guard let targetURL = vm.consumePendingOpenWithURL() else { return }
        openWithReturnsToActions = fromActions
        open(.openWith(targetURL), highlighting: 0)
    }

    private func openInputOptions(
        _ content: PopoverMenuContent, corner: MenuPanelCorner, selection: Int
    ) {
        inputOptions = content
        open(.inputOptions(corner), highlighting: selection)
    }

    private func menuQueryChanged() {
        guard menuOpen, let content = menuContent else { return }
        let next =
            content.preferredSelection
            ?? (0..<content.rowCount).first(where: content.isSelectable) ?? -1
        menuHighlight.row = next
        syncMenuPanel(presenting: false)
    }

    private func syncMenuPanel(presenting: Bool) {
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
        let modifiers = event.modifierFlags
        let navigationModifiers = modifiers.intersection([.command, .control, .option, .shift])
        if event.charactersIgnoringModifiers == "\u{1B}" {
            guard !event.isARepeat else { return true }
            escapeMenu()
            return true
        }
        if vm.mode.isNativeEditor, modifiers.contains(.command),
            !event.isARepeat,
            (hostWindow as? PalettePanel)?.onCommandShortcut?(event) == true
        {
            return true
        }
        switch event.specialKey {
        case .some(.downArrow) where navigationModifiers.isEmpty:
            moveMenu(1)
            return true
        case .some(.upArrow) where navigationModifiers.isEmpty:
            moveMenu(-1)
            return true
        case .some(.carriageReturn), .some(.enter):
            guard !event.isARepeat else { return true }
            if modifiers.contains([.command, .control]) {
                guard let target = validatedMenuTarget() else { return true }
                return target.screen.tertiary(at: target.index)
            }
            if modifiers.contains([.command, .shift]) {
                guard let target = validatedMenuTarget() else { return true }
                return target.screen.perform(.copyCalculation, at: target.index)
            }
            if modifiers.contains(.command) {
                guard let target = validatedMenuTarget() else { return true }
                return target.screen.secondary(at: target.index)
            }
            if modifiers.contains(.option) {
                guard let target = validatedMenuTarget() else { return true }
                return target.screen.pasteKeepingWindowOpen(at: target.index)
            }
            activateMenuItem(menuHighlight.row)
            return true
        case .some(.tab), .some(.backTab):
            return true
        default:
            break
        }

        guard !modifiers.isDisjoint(with: [.command, .control]) else { return false }
        let character =
            ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
        if modifiers.contains(.control) {
            if character == "n" {
                moveMenu(1)
                return true
            }
            if character == "p" {
                moveMenu(-1)
                return true
            }
        }
        if modifiers.contains(.command),
            modifiers.isDisjoint(with: [.option, .shift, .control]),
            character == "k"
        {
            guard !event.isARepeat else { return true }
            toggleActions()
            return true
        }
        if navigationModifiers == .command, character == "p" {
            guard !event.isARepeat else { return true }
            return performFilterAction()
        }
        if openMenu == .actions, let shortcut = PaletteShortcut.resolve(
            command: modifiers.contains(.command), shift: modifiers.contains(.shift),
            option: modifiers.contains(.option), control: modifiers.contains(.control),
            isDeleteKey: false, matches: { character == String($0).lowercased() })
        {
            guard !event.isARepeat else { return true }
            let wasActions = openMenu == .actions
            let previousRowID = snapshotCoordinator.menuActionStamp?.rowID
            guard let target = validatedShortcutTarget(shortcut) else { return false }
            guard target.screen.perform(shortcut, at: target.index) else { return false }
            if let url = vm.consumePendingOpenWithURL() {
                // Re-present directly in place rather than closing then reopening via `.onChange`.
                openWithReturnsToActions = wasActions
                open(.openWith(url), highlighting: 0)
                return true
            }
            if shortcut.closesMenu {
                closeMenus()
            } else if wasActions {
                refreshMenuActionStampIfNeeded(previousRowID: previousRowID)
            }
            return true
        }
        if modifiers.contains(.command),
            !event.isARepeat,
            (hostWindow as? PalettePanel)?.onCommandShortcut?(event) == true
        {
            return true
        }
        return false
    }

    private func escapeMenu() {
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
    private func refreshActionsMenu() {
        guard openMenu == .actions else { return }
        guard menuContent != nil else {
            closeMenus()
            return
        }
        syncMenuPanel(presenting: false)
    }

    /// A row is addressed by index, so a file staged or dropped under the open menu re-lays it.
    private func refreshAttachmentsMenu() {
        guard openMenu == .aiAttachments else { return }
        guard let content = menuContent else {
            closeMenus()
            return
        }
        menuHighlight.row = min(menuHighlight.row, max(content.rowCount - 1, 0))
        syncMenuPanel(presenting: false)
    }

    private var menuCorner: MenuPanelCorner? {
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

    // MARK: - Actions

    /// Every reset lands here, so handlers that fire together agree in whatever order they run.
    private func land(restoringSelection: Bool = false) {
        if argumentFocused != nil { argumentFocused = nil }
        let resolution = reconcileSnapshot(
            screen: screen, forceLanding: true, restoringSelection: restoringSelection)
        let landing = resolution.selectedIndex
        let restored = restoringSelection ? vm.restoredSelection : nil
        scroll = ScrollIntent(kind: restored != nil ? .follow : landing == 0 ? .top : .center)
    }

    private func move(_ delta: Int, from currentSelection: Int, in screen: any PaletteScreen) {
        let count = screen.rows.count
        guard count > 0 else { return }
        let next = min(max(currentSelection + delta, 0), count - 1)
        vm.selection = next
        snapshotCoordinator.tracker.noteSelection(index: next)
        scroll = ScrollIntent(kind: .follow)
    }

    private func moveVertically(_ delta: Int) -> KeyPress.Result {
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
    private func moveHorizontally(_ delta: Int, modifiers: EventModifiers) -> Bool {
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
    private func movePinnedOrFavorite(
        _ delta: Int, modifiers: SwiftUI.EventModifiers
    ) -> KeyPress.Result? {
        guard modifiers.contains(.command), modifiers.contains(.option), !isCollapsed else {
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

    private func moveMenu(_ delta: Int) {
        guard let content = menuContent else { return }
        var row = menuHighlight.row + delta
        while (0..<content.rowCount).contains(row) {
            if content.isSelectable(row) {
                menuHighlight.row = row
                return
            }
            row += delta
        }
    }

    private func activateMenuItem(_ index: Int) {
        if openMenu == .actions, selectedWidgetSlot == nil {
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
            let coordinator = core.aiChatCoordinator
            vm.dispatchModel(
                at: index, displayed: modelMenu.visibleRows(vm.menuQuery),
                current: { coordinator.modelOptions },
                selectConfigure: {
                    performMenuItem(index, in: content) { coordinator.showSettings() }
                },
                selectModel: { option in
                    performMenuItem(index, in: content) { coordinator.selectModel(option, in: quickAI) }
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
    private func performShortcut(_ shortcut: PaletteShortcut) {
        guard let target = validatedShortcutTarget(shortcut) else { return }
        let previousRowID = snapshotCoordinator.menuActionStamp?.rowID
        let performed = target.screen.perform(shortcut, at: target.index)
        if performed, !shortcut.closesMenu, openMenu == .actions {
            refreshMenuActionStampIfNeeded(previousRowID: previousRowID)
        }
    }

    /// A ring hop leaves a step back — except the hop closing the ring on the launcher, its root.
    private func cycleMode() {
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

    private func advanceTabFocus(backwards: Bool) {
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
    private func installHeaderArrowHandler(in window: NSWindow?) {
        guard let panel = window as? PalettePanel else { return }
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
    private func installHeaderEscapeHandler(in window: NSWindow?) {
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
                if vm.mode == .extensionCommand {
                    vm.dismissControlList()
                    return true
                }
                vm.noteControlListOpen(false)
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
    private func returnFocusToSearchField() {
        argumentFocused = nil
        searchFocused = true
    }

    /// The palette was opened to fill one row's fields, so the caret starts in the first empty one.
    private func focusPendingArgument(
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
    private func openArgumentOptions(_ field: String) {
        guard let accessory = headerAccessory, accessory.optionsMenu(field) != nil else { return }
        argumentFocused = field
        searchFocused = false
        argumentOptionsField = field
        open(.argumentOptions, highlighting: 0)
    }

    /// An extension keeps its own stack, so it can have a step back the palette cannot see.
    private var hasBackStep: Bool {
        vm.canGoBack
            || (vm.mode != .launcher && !vm.mode.isNativeEditor)
            || (vm.mode == .snippets && vm.snippetFolderPath != nil)
            || (vm.mode == .totp && core.totpStore.isFormActive)
            || (vm.mode == .extensionCommand && extensions.navigationDepth > 1)
    }

    /// Never promises a step the click does not take: a root screen closes rather than backs.
    private var backHelp: String {
        hasBackStep
            ? String(localized: "Esc to go back or ⌘ Esc to go to root search")
            : String(localized: "Esc to close or ⌘ Esc to go to root search")
    }

    private func goBack() {
        if vm.mode == .snippets, vm.popSnippetFolder() {
            return
        }
        if vm.mode == .customCommandEditor {
            core.customCommandCoordinator.cancelCustomCommandEditing()
            return
        }
        if vm.mode == .eventEditor {
            core.calendarCoordinator.cancelEventEditing()
            return
        }
        if vm.mode == .quicklinkEditor {
            core.quicklinkCoordinator.cancelQuicklinkEditing()
            return
        }
        if vm.mode == .snippetEditor {
            core.snippetCoordinator.cancelSnippetEditing()
            return
        }
        if vm.mode == .systemsReaderSave {
            if !vm.pop() {
                core.paletteCoordinator.hidePalette()
                vm.noteEditingField(false)
            }
            return
        }
        if vm.mode == .keesz {
            if core.keeSZService.isFormActive {
                core.keeSZService.cancelFormFlow()
                return
            }
            if core.keeSZService.resumedEntry != nil {
                core.keeSZService.clearResumedEntry()
                return
            }
        }
        if vm.mode == .bitwarden {
            if core.bitwardenService.pendingReprompt != nil {
                core.bitwardenService.cancelReprompt()
                return
            }
            if core.bitwardenService.isFormActive {
                core.bitwardenService.cancelForm()
                return
            }
            if core.bitwardenService.resumedItem != nil {
                core.bitwardenService.clearResumedItem()
                return
            }
        }
        if vm.mode == .totp, core.totpStore.isFormActive {
            core.totpStore.cancelActiveFlow()
            return
        }
        if vm.mode == .extensionCommand {
            core.extensionCoordinator.exitExtensionScreen()
            return
        }
        if !vm.goBackOrReturnToRoot() { core.paletteCoordinator.hidePalette() }
    }

    private func activateSelection() {
        if let (_, slot) = selectedWidgetSlot {
            activateWidgetSlot(slot)
            return
        }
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

    private func validatedSelectionTarget() -> (screen: any PaletteScreen, index: Int)? {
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

    private func validatedMenuTarget() -> (screen: any PaletteScreen, index: Int)? {
        if openMenu == .actions, selectedWidgetSlot == nil {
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

    private func validatedShortcutTarget(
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

    private func refreshMenuActionStampIfNeeded(previousRowID: String?) {
        guard openMenu == .actions, selectedWidgetSlot == nil else { return }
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

    private func isWidgetSelectionActive(screen: any PaletteScreen) -> Bool {
        selectedWidgetSlot != nil
    }

    private func activateWidgetSlot(_ slot: WidgetSlot, itemIndex: Int? = nil) {
        let page = vm.widgetPageByID[slot.id] ?? 0
        WidgetActionPanelBuilder.activatePrimaryAction(
            slot: slot,
            page: page,
            itemIndex: itemIndex,
            core: core,
            widgetManager: widgetManager,
            onConfigure: { configureWidgetSlot(slot) },
            onShowError: { message in
                Task {
                    _ = await core.reportFailure(
                        title: String(localized: "Widget Error"),
                        message: message,
                        symbol: "exclamationmark.triangle",
                        recovery: nil)
                }
            })
    }

    private func configureWidgetSlot(_ slot: WidgetSlot) {
        vm.selectedWidgetIndex = nil
        core.paletteCoordinator.hidePalette(restoreFocus: false)
        core.settingsCoordinator.showManageWidgets(configuring: slot.id)
    }

    private func stepWidgetHorizontal(index: Int, slot: WidgetSlot, delta: Int) {
        let slots = visibleWidgetSlots
        if slots.count <= 1 {
            let current = vm.widgetPageByID[slot.id] ?? 0
            vm.widgetPageByID[slot.id] = max(0, current + delta)
            return
        }
        let next = (index + delta + slots.count) % slots.count
        vm.selectedWidgetIndex = next
    }

    private func reorderSelectedWidget(slot: WidgetSlot, index: Int, delta: Int) {
        widgetStore.reorder(id: slot.id, delta: delta)
        let updated = visibleWidgetSlots
        if let movedIndex = updated.firstIndex(where: { $0.id == slot.id }) {
            vm.selectedWidgetIndex = movedIndex
        } else {
            vm.selectedWidgetIndex = min(max(0, index + delta), max(0, updated.count - 1))
        }
    }

    private func removeSelectedWidget() {
        guard let (index, slot) = selectedWidgetSlot else { return }
        widgetStore.remove(id: slot.id)
        let remaining = visibleWidgetSlots
        vm.selectedWidgetIndex = remaining.isEmpty ? nil : min(index, remaining.count - 1)
    }

    private func handleWidgetCommandAction() {
        guard let action = vm.widgetCommandAction else { return }
        switch action {
        case .selectSlot(let index):
            if index < 0 {
                vm.selectedWidgetIndex = nil
                vm.selection = screen.landingSelection
                if presentation == .compactWidgets {
                    core.paletteCoordinator.expandFromCompact()
                }
            } else if visibleWidgetSlots.indices.contains(index) {
                vm.selectedWidgetIndex = index
            }
        case .activateItem(let itemIndex):
            if let (_, slot) = selectedWidgetSlot {
                activateWidgetSlot(slot, itemIndex: itemIndex)
            }
        case .resize(let delta):
            if let (_, slot) = selectedWidgetSlot {
                widgetStore.resize(id: slot.id, delta: delta)
            }
        case .reorder(let delta):
            if let (index, slot) = selectedWidgetSlot {
                reorderSelectedWidget(slot: slot, index: index, delta: delta)
            }
        case .configure:
            if let (_, slot) = selectedWidgetSlot {
                configureWidgetSlot(slot)
            }
        case .refresh:
            if let (_, slot) = selectedWidgetSlot {
                if case .extensionWidget = slot.descriptor {
                    widgetManager.refresh(widgetID: slot.id, forceRestart: true)
                } else if slot.descriptor == .builtIn(.weather) {
                    let cityPref = widgetStore.preference("city", for: slot.id)
                    let city = cityPref.isEmpty ? settings.weatherDefaultCity : cityPref
                    _ = WeatherService.shared.resolveWidgetWeather(defaultCity: city)
                } else if slot.descriptor == .builtIn(.flightTracker) {
                    let code = widgetStore.preference("flightCode", for: slot.id)
                    _ = FlightTrackerService.shared.resolveWidgetFlight(code: code)
                }
            }
        case .remove:
            removeSelectedWidget()
        case .openActions:
            if selectedWidgetSlot != nil, !menuOpen {
                openActions()
            }
        }
    }

}

private struct CompactNextMeetingPill: View {
    @Environment(AppCore.self) private var core
    @Environment(MeetingClock.self) private var clock
    @Environment(\.metrics) private var metrics
    let meeting: MeetingEvent

    var body: some View {
        let pill = UpcomingWindow.rowPill(
            for: meeting, now: clock.now, calendar: .current, locale: .current)
        Button {
            core.calendarCoordinator.activateMeeting(id: meeting.id)
        } label: {
            HStack(spacing: metrics.spacing.xs) {
                CalendarBar(color: meeting.calendarColor)
                Text(meeting.title)
                    .font(metrics.typography.rowTrailing.weight(.medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: metrics.scaled(120))
                if let pill {
                    Text(pill.text)
                        .font(metrics.typography.rowTrailing.weight(.medium).monospacedDigit())
                        .foregroundStyle(pill.isImminent ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                }
            }
            .padding(.horizontal, metrics.spacing.sm)
            .padding(.vertical, metrics.spacing.xs)
            .background(
                Capsule().fill(Theme.Colors.controlSurface)
            )
        }
        .buttonStyle(.plain)
        .padding(.trailing, metrics.spacing.xs)
        .accessibilityLabel(meeting.title)
        .tooltip(meeting.title, alignment: .trailing, edge: .bottom)
    }
}

/// The palette's in-window menus. One optional of these is the whole "only one is open" invariant.
private enum OpenMenu: Equatable {
    case actions
    case openWith(URL)
    case extensionAccessory
    case argumentOptions
    case inputOptions(MenuPanelCorner)
    case app
    case clipboardFilter
    case fileSearchFilter
    case emojiCategory
    case dictionaryScope
    case aiModel
    case aiReasoning
    case aiAttachments
}

/// Reads visibility in its own body, so a summon never re-renders the palette's.
private struct PaletteHideObserver: ViewModifier {
    @Environment(PaletteState.self) private var vm
    let onHide: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: vm.isVisible) { _, visible in
            if !visible { onHide() }
        }
    }
}

/// Its own modifier: the palette's body is already at the type-checker's limit.
private struct SearchFieldHiding: ViewModifier {
    let hidden: Bool
    let apply: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: hidden) { _, hidden in apply(hidden) }
    }
}

/// The footer's menu circle; hover lives here, so a sweep never re-renders the body.
private struct MenuCircleButton: View {
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.metrics) private var metrics

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Capsule().frame(width: 14, height: 1.5)
                Capsule().frame(width: 8, height: 1.5)
            }
            .foregroundStyle(Theme.Colors.textSecondary)
            .frame(width: metrics.size.menuButton, height: metrics.size.menuButton)
            .background(Circle().fill(hovered ? Theme.Colors.rowHover : Color.clear))
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(String(localized: "Menu"))
        .frosted(in: Circle())
    }
}

/// Hover state lives here, so lighting the chevron never re-renders the header around it.
private struct HeaderBackButton: View {
    let label: String
    let help: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.metrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(metrics.typography.headerIcon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .frame(width: metrics.size.headerIconSlot)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: Theme.Duration.hover), value: hovered)
        .accessibilityLabel(label)
        .accessibilityHint(help)
        .tooltip(help, alignment: .leading, edge: .bottom)
    }
}

private struct SnippetFolderBreadcrumbButton: View {
    let path: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.metrics) private var metrics

    private var displayPath: String {
        path.split(separator: "/").joined(separator: " / ")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: metrics.spacing.xs) {
                Image(systemName: "folder.fill")
                    .font(metrics.typography.bar)
                    .accessibilityHidden(true)
                Text(displayPath)
                    .font(metrics.typography.bar)
                    .lineLimit(1)
                    .truncationMode(.head)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
            .padding(.horizontal, metrics.spacing.sm)
            .padding(.vertical, metrics.spacing.xs)
            .background(
                Capsule()
                    .fill(hovered ? Theme.Colors.rowHover : Theme.Colors.controlSurface)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(displayPath)
        .accessibilityHint(String(localized: "Return to all snippets"))
        .tooltip(String(localized: "Return to all snippets"), edge: .bottom)
    }
}

private struct EmojiAISearchButton: View {
    let isActive: Bool
    let isSearching: Bool
    let modelName: String?
    let action: () -> Void
    @Environment(\.metrics) private var metrics

    var body: some View {
        BarButton(chrome: .rounded, isSelected: isActive, action: action) {
            HStack(spacing: metrics.spacing.xs) {
                if isSearching {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "sparkles")
                        .font(metrics.typography.bar)
                        .foregroundStyle(isActive ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                }
                Text(verbatim: "AI")
                    .font(metrics.typography.bar)
                    .foregroundStyle(isActive ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                KeyCapChip(text: "⇥", style: .outline)
                    .accessibilityHidden(true)
            }
        }
        .tooltip(helpText, alignment: .trailing, edge: .bottom)
    }

    private var helpText: String {
        if let modelName {
            return String(localized: "Search with \(modelName)  ⇥")
        }
        return String(localized: "Search with AI  ⇥")
    }
}

@MainActor
private final class PaletteSnapshotCoordinator {
    var tracker = PaletteSnapshotTracker()
    var menuActionStamp: ActivationStamp?
    var menuSnapshotGeneration: UInt64?
}

private struct PaletteSnapshotInput: Equatable {
    let mode: String
    let query: String
    let filter: String
    let rowIDs: [String]
}
