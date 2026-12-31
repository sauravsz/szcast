import SwiftUI

struct RootPaletteView: View {
    @Environment(AppCore.self) var core
    @Environment(PaletteState.self) var vm
    @Environment(AppIndex.self) var appIndex
    @Environment(ClipboardStore.self) private var store
    @Environment(FavoritesStore.self) private var favorites
    @Environment(VisibilityStore.self) private var visibility
    @Environment(CalculatorHistoryStore.self) private var calcHistory
    /// Observed so the card re-evaluates when a snapshot lands or consent changes.
    @Environment(CurrencyRateStore.self) private var currencyRates
    @Environment(EmojiIndex.self) var emojiIndex
    @Environment(EmojiAISearchService.self) var emojiAISearch
    @Environment(FrequentEmojiStore.self) var frequentEmoji
    @Environment(FileSearchSession.self) var fileSearch
    @Environment(DictionarySession.self) var dictionary
    @Environment(MenuSearchSession.self) var menuSearch
    @Environment(WindowSwitchSession.self) var windowSwitch
    @Environment(CalendarStore.self) var calendarStore
    /// Observed so the join card's countdown redraws on the minute boundary.
    @Environment(MeetingClock.self) private var meetingClock
    @Environment(UninstallSession.self) var uninstall
    @Environment(QuicklinkStore.self) private var quicklinks
    @Environment(SnippetsStore.self) var snippets
    @Environment(ExtensionManager.self) var extensions
    @Environment(RootWidgetStore.self) var widgetStore
    @Environment(ExtensionWidgetManager.self) var widgetManager
    @Environment(AppSettings.self) var settings
    @Environment(\.metrics) var metrics
    @Environment(\.openURL) var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState var searchFocused: Bool
    /// Kept apart from the search field's own focus. See docs/features/palette.md.
    @FocusState var argumentFocused: String?
    /// Which in-window menu is open; at most one, so the state cannot disagree with itself.
    @State var openMenu: OpenMenu?
    @State var openWithReturnsToActions = false
    /// Sampled once by `openActions`, so the running-only rows can't appear while the menu is up.
    @State var selectionIsRunning = false
    @State var menuHighlight = PaletteState.MenuHighlight(row: 0)
    @State var modelMenu: ModelMenu?
    /// The argument field whose choices are up, so `menuContent` can rebuild the same menu.
    @State var argumentOptionsField: String?
    @State var inputOptions: PopoverMenuContent?
    @State var menuPanel = MenuPanelController()
    /// The palette's own window, reported by `WindowReader`; the menu hangs off its frame.
    @State var hostWindow: NSWindow?
    @State var installedEscapePanelID: ObjectIdentifier?
    /// The pending scroll request; modes are exclusive, so one piece of state serves all.
    @State var scroll = ScrollIntent(kind: .top)
    @State var compactSelection = CompactBarSelection()
    @State var snapshotCoordinator = PaletteSnapshotCoordinator()

    var presentation: PalettePresentation { core.paletteCoordinator.presentation }
    var isCollapsed: Bool { presentation != .expanded }
    var bareWindow: Bool { presentation == .compactBar }

    var canActOnSelection: Bool {
        switch presentation {
        case .expanded: true
        case .compactBar: false
        case .compactWidgets: selectedWidgetSlot != nil
        }
    }

    var widgetActions: PaletteWidgetActions {
        PaletteWidgetActions(
            core: core, vm: vm, widgetStore: widgetStore, widgetManager: widgetManager,
            settings: settings, presentation: presentation
        )
    }

    var visibleWidgetSlots: [WidgetSlot] { widgetActions.visibleWidgetSlots }
    var selectedWidgetSlot: (index: Int, slot: WidgetSlot)? { widgetActions.selectedWidgetSlot }

    private var renderingOutset: CGFloat { presentation.renderingOutset }

    var screen: any PaletteScreen {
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

    var extensionScreen: ExtensionScreen {
        guard vm.mode == .extensionCommand, case .rendered(let tree) = extensions.state else {
            return .empty
        }
        return ExtensionScreen(tree: tree, query: vm.query)
    }

    func makeLauncherScreen(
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

    /// An extension keeps its own stack, so it can have a step back the palette cannot see.
    var hasBackStep: Bool {
        vm.canGoBack
            || (vm.mode != .launcher && !vm.mode.isNativeEditor)
            || (vm.mode == .snippets && vm.snippetFolderPath != nil)
            || (vm.mode == .totp && core.totpStore.isFormActive)
            || (vm.mode == .extensionCommand && extensions.navigationDepth > 1)
    }

    /// Never promises a step the click does not take: a root screen closes rather than backs.
    var backHelp: String {
        hasBackStep
            ? String(localized: "Esc to go back or ⌘ Esc to go to root search")
            : String(localized: "Esc to close or ⌘ Esc to go to root search")
    }

    func goBack() {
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
}

/// The palette's in-window menus. One optional of these is the whole "only one is open" invariant.
enum OpenMenu: Equatable {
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
struct PaletteHideObserver: ViewModifier {
    @Environment(PaletteState.self) private var vm
    let onHide: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: vm.isVisible) { _, visible in
            if !visible { onHide() }
        }
    }
}

/// Its own modifier: the palette's body is already at the type-checker's limit.
struct SearchFieldHiding: ViewModifier {
    let hidden: Bool
    let apply: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: hidden) { _, hidden in apply(hidden) }
    }
}

@MainActor
final class PaletteSnapshotCoordinator {
    var tracker = PaletteSnapshotTracker()
    var menuActionStamp: ActivationStamp?
    var menuSnapshotGeneration: UInt64?
}

struct PaletteSnapshotInput: Equatable {
    let mode: String
    let query: String
    let filter: String
    let rowIDs: [String]
}
