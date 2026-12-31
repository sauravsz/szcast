import SwiftUI
#if canImport(SzcastCalcCore)
import SzcastCalcCore
#endif

/// The root search: favorites, meetings, suggestions, then one section per kind, led by any card.
struct LauncherScreen: PaletteScreen {
    let appIndex: AppIndex
    let favorites: FavoritesStore
    let visibility: VisibilityStore
    let core: AppCore
    let vm: PaletteState
    /// Sampled by `openActions`, so Restart and Quit can't move while the menu is up.
    let running: Bool
    /// The join card's meeting, resolved by the coordinator; nil unless one is due.
    let meeting: MeetingEvent?
    let now: Date
    var snapshotGeneration: UInt64
    var displaySelection: Int?
    let snapshotQuery: String
    let snapshotFilter: String
    let openActions: () -> Void
    let openArgumentOptions: (String) -> Void
    /// Called when an action reorders the list, so the highlight scrolls back into view.
    let scrollToFollow: () -> Void
    let validateStamp: (ActivationStamp) -> (screen: LauncherScreen, index: Int)?
    let commitSelection: (Int) -> Void

    private let results: [AppEntry]
    private let calc: CalcResult?
    private let color: ColorValue?
    private let weather: WeatherResult?
    private let travel: TravelResult?
    private let flight: FlightResult?
    /// Only the empty query pins favorites — a category shows its sections without one of its own.
    private let pinsFavorites: Bool
    private let pinnedFavorites: [FavoritesStore.Item]
    /// How many follow the favorites as Meetings; zero unless the field is empty.
    private let meetingCount: Int
    /// How many follow the meetings as Suggestions; zero unless the field is empty.
    private let suggestionCount: Int
    private let matchCount: Int
    private let files: [FileSearchResult]
    /// The `Use "…" with` section, below every result; empty unless something is typed.
    private let fallbacks: [(fallback: Fallback, entry: AppEntry)]
    /// Resolved in `init`: the palette indexes this several times per event, so it can't recompute.
    let rows: [Row]

    init(
        appIndex: AppIndex, favorites: FavoritesStore, visibility: VisibilityStore,
        currencyRates: CurrencyRateStore, core: AppCore, vm: PaletteState, running: Bool,
        meeting: MeetingEvent?, now: Date,
        snapshotGeneration: UInt64 = 0,
        displaySelection: Int? = nil,
        openActions: @escaping () -> Void, openArgumentOptions: @escaping (String) -> Void,
        scrollToFollow: @escaping () -> Void,
        validateStamp: @escaping (ActivationStamp) -> (screen: LauncherScreen, index: Int)?,
        commitSelection: @escaping (Int) -> Void
    ) {
        self.appIndex = appIndex
        self.favorites = favorites
        self.visibility = visibility
        self.core = core
        self.vm = vm
        self.running = running
        self.now = now
        self.snapshotGeneration = snapshotGeneration
        self.displaySelection = displaySelection
        self.snapshotQuery = vm.query
        self.snapshotFilter = ""
        self.openActions = openActions
        self.openArgumentOptions = openArgumentOptions
        self.scrollToFollow = scrollToFollow
        self.validateStamp = validateStamp
        self.commitSelection = commitSelection

        // Listed even when hidden from search: the shortcut that opened it must still be answered.
        let pinned = vm.argumentEntryID.flatMap(core.customCommands.command(entryID:))
            .map(AppEntry.init).flatMap { $0.name == vm.query ? $0 : nil }
        let ordered =
            pinned.map { AppIndex.Results(entries: [$0], matchCount: 1) }
            ?? appIndex.orderedResults(
                query: vm.query, visibility: visibility, favorites: favorites, hotKeys: core.hotKeys)
        var results = ordered.entries
        var matchCount = ordered.matchCount
        // A typed web address leads: nothing the index holds answers it better.
        if pinned == nil, let browser = CommandCatalog.openInBrowser(for: vm.query),
            visibility.isVisible(browser)
        {
            results.insert(browser, at: 0)
            matchCount += 1
        }
        // No card over a pinned row: its fields hang off the selection, which must start on it.
        // Read-only lookups here; AppCore triggers network fetches outside SwiftUI init/body.
        let weather = pinned == nil ? WeatherService.shared.cachedWeather(query: vm.query) : nil
        let travel = pinned == nil && weather == nil ? TravelTimeService.shared.cachedTravel(query: vm.query) : nil
        let flight =
            (pinned == nil && weather == nil && travel == nil)
            ? FlightTrackerService.shared.cachedFlight(query: vm.query) : nil
        let calc =
            (pinned == nil && weather == nil && travel == nil && flight == nil)
            ? CalcMemo.evaluate(vm.query, rates: currencyRates.rates, format: core.calcNumberFormat) : nil
        // After the calculator: `#FF5733` is never arithmetic, so the two can't both answer.
        let color =
            (calc == nil && pinned == nil && weather == nil && travel == nil && flight == nil)
            ? ColorValue.parse(vm.query) : nil
        let files = pinned == nil ? core.fileSearchCoordinator.launcherFiles(for: vm.query) : []
        let fallbacks = core.fallbackCoordinator.entries(for: vm.query)
        let pinsFavorites = vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let pinnedFavorites = favorites.orderedItems(
            entries: Array(results.prefix(ordered.favoriteCount)),
            files: pinsFavorites ? core.fileSearchCoordinator.favoriteFiles : [])
        results.removeFirst(ordered.favoriteCount)

        let entries =
            pinnedFavorites.map(Row.init) + results.map(Row.entry) + files.map(Row.file)
            + fallbacks.map { Row.fallback($0.fallback, $0.entry) }
        // At most one of them leads, so the flat index keeps a single-row offset.
        let meeting = pinsFavorites ? meeting : nil
        self.meeting = meeting
        self.results = results
        self.weather = weather
        self.travel = travel
        self.flight = flight
        self.calc = calc
        self.files = files
        self.fallbacks = fallbacks
        self.color = color
        self.pinsFavorites = pinsFavorites
        self.pinnedFavorites = pinnedFavorites
        self.meetingCount = pinsFavorites ? ordered.meetingCount : 0
        self.suggestionCount = pinsFavorites ? ordered.suggestionCount : 0
        self.matchCount = matchCount
        if let weather {
            self.rows = [.weather(weather)] + entries
        } else if let travel {
            self.rows = [.travel(travel)] + entries
        } else if let flight {
            self.rows = [.flight(flight)] + entries
        } else if let calc {
            self.rows = [.calc(calc)] + entries
        } else if let color {
            self.rows = [.color(color)] + entries
        } else if let meeting {
            self.rows = [.meeting(meeting)] + entries
        } else {
            self.rows = entries
        }
    }

    /// The card is a row like any other, so the flat selection indexes `rows` with no offset.
    enum Row: Equatable, Identifiable {
        case calc(CalcResult)
        case meeting(MeetingEvent)
        case color(ColorValue)
        case weather(WeatherResult)
        case travel(TravelResult)
        case flight(FlightResult)
        case entry(AppEntry)
        /// Prefixed, because an application's entry id is the same bundle path a file hit carries.
        case file(FileSearchResult)
        /// Prefixed, because the same command can also be a ranked hit above its own fallback row.
        case fallback(Fallback, AppEntry)

        init(_ favorite: FavoritesStore.Item) {
            switch favorite {
            case .entry(let entry): self = .entry(entry)
            case .file(let file): self = .file(file)
            }
        }

        var favoriteKey: String? {
            switch self {
            case .entry(let entry):
                CommandCatalog.isQueryDriven(entry) ? nil : entry.preferenceKey
            case .file(let file): file.favoriteKey
            default: nil
            }
        }

        var id: String {
            switch self {
            case .calc: return "calc-card"
            case .meeting: return "meeting-card"
            case .color: return "color-card"
            case .weather: return "weather-card"
            case .travel: return "travel-card"
            case .flight: return "flight-card"
            case .entry(let app): return app.id
            case .file(let result): return "file-" + result.id
            case .fallback(let fallback, _): return "fallback-" + fallback.id
            }
        }
    }

    /// The pill carries no selection, so the screen applies the clamp the palette applies.
    private var clampedSelection: Int {
        let count = rows.count
        let raw = displaySelection ?? vm.selection
        return count == 0 ? 0 : min(max(raw, 0), count - 1)
    }

    var snapshot: PaletteSnapshot {
        PaletteSnapshot(
            generation: snapshotGeneration,
            mode: PaletteMode.launcher.rawValue,
            query: snapshotQuery,
            filter: snapshotFilter,
            rowIDs: rows.map(\.id))
    }

    func stamp(at selection: Int) -> ActivationStamp? {
        guard let row = row(at: selection) else { return nil }
        return ActivationStamp(
            snapshotGeneration: snapshotGeneration,
            query: snapshotQuery,
            filter: snapshotFilter,
            rowID: row.id)
    }

    func row(for stamp: ActivationStamp) -> (index: Int, row: Row)? {
        guard let index = snapshot.validatedIndex(for: stamp),
              let row = row(at: index)
        else { return nil }
        return (index, row)
    }

    private func stamp(forRowID rowID: String) -> ActivationStamp {
        ActivationStamp(
            snapshotGeneration: snapshotGeneration,
            query: snapshotQuery,
            filter: snapshotFilter,
            rowID: rowID)
    }

    var primaryActionTitle: String {
        switch row(at: clampedSelection) {
        case .calc: return String(localized: "Copy Answer")
        case .color: return String(localized: "Copy Color")
        case .weather: return String(localized: "Copy Weather")
        case .travel: return String(localized: "Copy Travel Time")
        case .flight: return String(localized: "Copy Flight Status")
        case .meeting(let meeting):
            return meeting.link == nil
                ? String(localized: "Open in Calendar") : String(localized: "Join Meeting")
        case .entry(let app):
            if app.kind == .snippet {
                switch core.settings.snippetsDefaultAction {
                case .paste: return String(localized: "Paste Snippet")
                case .copy: return String(localized: "Copy Snippet")
                case .copyAndPaste: return String(localized: "Copy & Paste Snippet")
                }
            }
            return app.kind.descriptor.openVerb.resolved()
        case .file(let result):
            return result.isDirectory ? String(localized: "Open Folder") : String(localized: "Open File")
        case .fallback(let fallback, _): return fallback.openVerb
        case nil: return String(localized: "Open Application")
        }
    }

    private func row(at selection: Int) -> Row? {
        rows.indices.contains(selection) ? rows[selection] : nil
    }

    /// What the controls are is the owning feature's business; this only forwards.
    func headerAccessory(
        at selection: Int, focus: FocusState<String?>.Binding
    )
        -> PaletteHeaderAccessory?
    {
        guard let entry = entry(at: selection), let entryStamp = stamp(at: selection) else {
            return nil
        }
        let onSubmit = {
            guard let target = validateStamp(entryStamp) else { return }
            target.screen.activate(at: target.index)
        }
        // A quicklink asks for its values in root search too, so the fallback never leaves it.
        if entry.kind == .quicklink {
            return QuicklinkArgumentsAccessory.make(
                quicklink: quicklink(for: entry), core: core, vm: vm, focus: focus,
                placement: .afterQuery, onOpenOptions: openArgumentOptions,
                onSubmit: onSubmit)
        }
        if entry.kind == .customCommand {
            return CustomCommandArgumentsAccessory.make(
                command: core.customCommands.command(entryID: entry.id), vm: vm,
                metrics: core.settings.paletteMetrics, focus: focus,
                onSubmit: onSubmit)
        }
        return ExtensionArgumentsAccessory.make(
            entry: entry, coordinator: core.extensionCoordinator,
            values: { name in headerFieldBinding(entry: entry, name: name) },
            focus: focus, metrics: core.settings.paletteMetrics,
            onSubmit: onSubmit)
    }

    private func headerFieldBinding(entry: AppEntry, name: String) -> Binding<String> {
        let key = PaletteState.argumentKey(entry.id, name)
        return Binding(get: { vm.commandArguments[key] ?? "" }, set: { vm.commandArguments[key] = $0 })
    }

    private func quicklink(for entry: AppEntry) -> Quicklink? {
        Quicklink.id(fromEntryID: entry.id).flatMap(core.quicklinks.quicklink)
    }

    private func entry(at selection: Int) -> AppEntry? {
        guard case .entry(let app) = row(at: selection) else { return nil }
        return app
    }

    private func file(at selection: Int) -> FileSearchResult? {
        guard case .file(let result) = row(at: selection) else { return nil }
        return result
    }

    private func isCardSelected(_ selection: Int) -> Bool {
        switch row(at: selection) {
        case .calc, .meeting, .color, .weather, .travel, .flight: return true
        case .entry, .file, .fallback, nil: return false
        }
    }

    private var leadCard: LauncherList.LeadCard? {
        if let weather { return .weather(weather) }
        if let travel { return .travel(travel) }
        if let flight { return .flight(flight) }
        if let calc { return .calc(calc) }
        if let color { return .color(color) }
        return meeting.map { .meeting($0, now: now) }
    }

    /// An error card is selectable but has no action: it must drive neither the pill nor ⌘K.
    func hasPrimaryAction(at selection: Int) -> Bool {
        guard case .calc(let result) = row(at: selection) else { return true }
        return result.isActionable
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        guard let currentRow = row(at: selection), let rowStamp = stamp(at: selection) else {
            return nil
        }
        switch currentRow {
        case .calc(let result):
            return result.isActionable ? CalcActionsMenu.content(result: result, core: core) : nil
        case .color(let color):
            return ColorActionsMenu.content(color: color, core: core)
        case .weather(let weather):
            return WeatherActionsMenu.content(weather: weather, core: core)
        case .travel(let travel):
            return TravelActionsMenu.content(travel: travel, core: core)
        case .flight(let flight):
            return FlightActionsMenu.content(flight: flight, core: core)
        case .meeting(let meeting):
            return MeetingActionsMenu.content(meeting: meeting, core: core)
        case .entry(let app):
            return AppActionsMenu.content(
                app: app, searchQuery: snapshotQuery, core: core, running: running,
                favorites: favoriteActions(for: currentRow, stamp: rowStamp),
                onResetRanking: {
                    guard let target = validateStamp(rowStamp),
                          case .entry(let currentApp) = target.screen.row(at: target.index)
                    else { return }
                    target.screen.core.launcherCoordinator.resetRanking(for: currentApp)
                    target.screen.follow(.entry(currentApp))
                },
                onHideFromSearch: {
                    guard let target = validateStamp(rowStamp) else { return }
                    _ = target.screen.hideFromSearch(at: target.index)
                })
        case .file(let result):
            return FileSearchActionsMenu.content(
                result: result, core: core, target: vm.pasteTarget,
                favorites: favoriteActions(for: currentRow, stamp: rowStamp))
        case .fallback(let fallback, let app):
            return FallbackActionsMenu.content(
                fallback: fallback, entry: app, query: snapshotQuery, core: core)
        }
    }

    func actions(for stamp: ActivationStamp) -> PopoverMenuContent? {
        guard let match = row(for: stamp) else { return nil }
        return actions(at: match.index)
    }

    func activate(at selection: Int) {
        switch row(at: selection) {
        // Error cards no-op — copyCalculatorResult only acts on value payloads.
        case .calc(let result): core.calculatorCoordinator.copyCalculatorResult(result)
        case .color(let color):
            core.clipboardCoordinator.copyColor(color, as: ColorFormat.primary(for: color))
        case .weather(let weather):
            Paster.copyPlainText(weather.summaryText)
            core.paletteCoordinator.hidePalette(restoreFocus: false)
        case .travel(let travel):
            if let best = travel.fastestOption {
                Paster.copyPlainText(best.durationFormatted)
            }
            core.paletteCoordinator.hidePalette(restoreFocus: false)
        case .flight(let flight):
            Paster.copyPlainText(flight.summaryText)
            core.paletteCoordinator.hidePalette(restoreFocus: false)
        case .meeting(let meeting): core.calendarCoordinator.activateMeeting(id: meeting.id)
        case .entry(let app):
            core.launcherCoordinator.launch(
                app, searchQuery: snapshotQuery,
                arguments: core.launcherCoordinator.argumentValues(for: app))
        case .file(let result): core.fileSearchCoordinator.open(result)
        case .fallback(let fallback, _):
            core.fallbackCoordinator.run(fallback, query: snapshotQuery)
        case nil: break
        }
    }

    func activate(stamp: ActivationStamp) -> Bool {
        guard let target = validateStamp(stamp) else { return false }
        target.screen.activate(at: target.index)
        return true
    }

    func perform(_ shortcut: PaletteShortcut, stamp: ActivationStamp) -> Bool {
        guard let target = validateStamp(stamp) else { return false }
        return target.screen.perform(shortcut, at: target.index)
    }

    func secondary(stamp: ActivationStamp) -> Bool {
        guard let target = validateStamp(stamp) else { return false }
        return target.screen.secondary(at: target.index)
    }

    /// The card's meeting or a meeting row's; both answer the meeting menu's chords.
    private func meeting(at selection: Int) -> MeetingEvent? {
        switch row(at: selection) {
        case .meeting(let meeting): return meeting
        case .entry(let app) where app.kind == .meeting:
            return core.calendarCoordinator.meeting(entryID: app.id)
        default: return nil
        }
    }

    /// ⌘↵ — a meeting copies its link, an answer becomes the query, an entry on disk is revealed.
    func secondary(at selection: Int) -> Bool {
        if let meeting = meeting(at: selection) {
            return MeetingActionsMenu.secondary(meeting: meeting, core: core)
        }
        if case .calc(let result) = row(at: selection) {
            return core.calculatorCoordinator.putAnswerInSearchBar(result)
        }
        if let file = file(at: selection) {
            core.fileSearchCoordinator.showInFinder(file)
            return true
        }
        if let app = entry(at: selection) {
            if app.kind == .quickAction {
                if let command = CommandCatalog.command(for: app),
                   let builtIn = command.builtInQuickAction {
                    core.quickActionCoordinator.run(.builtIn(builtIn), forceInPlace: true)
                    return true
                }
                if let id = CustomQuickAction.id(fromEntryID: app.id) {
                    core.quickActionCoordinator.run(id: id, forceInPlace: true)
                    return true
                }
            }
            if app.canRevealInFinder {
                core.launcherCoordinator.showInFinder(app)
                return true
            }
        }
        return false
    }

    private func runningApplication(at selection: Int) -> AppEntry? {
        guard let app = entry(at: selection), app.kind == .application,
            core.runningApps.isRunning(app)
        else { return nil }
        return app
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        if shortcut == .toggleFavorite || shortcut == .pin { return toggleFavorite(at: selection) }
        if let file = file(at: selection),
            FileSearchActionsMenu.perform(shortcut, result: file, core: core)
        {
            return true
        }
        switch shortcut {
        case .hideFromSearch: return hideFromSearch(at: selection)
        case .quit, .forceQuit: return quit(at: selection, force: shortcut == .forceQuit)
        case .restart: return restart(at: selection)
        case .edit: return editItem(at: selection)
        case .copyPath: return copyPath(at: selection)
        case .copyName: return copyName(at: selection)
        case .copyFile: return copyFile(at: selection)
        case .favoriteSlot(let index): return launchSlot(at: index)
        case .copyCalculation: return copyCalculation(at: selection)
        case .recordHotKey: return recordHotKey(at: selection)
        case .setAlias: return setAlias(at: selection)
        case .configureCommand: return configure(at: selection)
        case .openInApp: return openWith(at: selection)
        case .showDetails: return showInfo(at: selection)
        case .showInFinder: return showInFinder(at: selection)
        default: return false
        }
    }

    private func copyPath(at selection: Int) -> Bool {
        if let app = entry(at: selection) {
            if app.kind == .quicklink, let ql = quicklink(for: app) {
                core.quicklinkCoordinator.copyQuicklink(id: ql.id)
                return true
            }
            Paster.copyPlainText(app.url.path)
            core.showMessage(String(localized: "Path copied to clipboard"), tone: .neutral)
            return true
        }
        if let file = file(at: selection) {
            core.fileSearchCoordinator.copyPath(file)
            return true
        }
        return false
    }

    private func copyName(at selection: Int) -> Bool {
        if let app = entry(at: selection) {
            Paster.copyPlainText(app.name)
            core.showMessage(String(localized: "Copied name"), tone: .neutral)
            return true
        }
        if let file = file(at: selection) {
            core.fileSearchCoordinator.copyName(file)
            return true
        }
        return false
    }

    private func copyFile(at selection: Int) -> Bool {
        if let file = file(at: selection) {
            core.fileSearchCoordinator.copyFile(file)
            return true
        }
        if let app = entry(at: selection), app.url.isFileURL {
            PasteboardFiles.write(app.url, to: .general)
            core.showMessage(String(localized: "Copied file"))
            return true
        }
        return copyDeepLink(at: selection)
    }

    private func showInfo(at selection: Int) -> Bool {
        if let meeting = meeting(at: selection) {
            return MeetingActionsMenu.perform(.showDetails, meeting: meeting, core: core)
        }
        if let app = entry(at: selection) {
            core.launcherCoordinator.showInfo(app)
            return true
        }
        if let file = file(at: selection) {
            core.fileSearchCoordinator.showInfo(file)
            return true
        }
        return false
    }

    private func openWith(at selection: Int) -> Bool {
        if let meeting = meeting(at: selection) {
            return MeetingActionsMenu.perform(.openInApp, meeting: meeting, core: core)
        }
        if let app = entry(at: selection), app.canRevealInFinder {
            core.launcherCoordinator.openWith(app)
            return true
        }
        if let file = file(at: selection) {
            core.fileSearchCoordinator.openWith(file)
            return true
        }
        return false
    }

    private func showInFinder(at selection: Int) -> Bool {
        if let file = file(at: selection) {
            core.fileSearchCoordinator.showInFinder(file)
            return true
        }
        if let app = entry(at: selection), app.canRevealInFinder {
            core.launcherCoordinator.showInFinder(app)
            return true
        }
        return false
    }

    private func copyDeepLink(at selection: Int) -> Bool {
        guard let app = entry(at: selection),
            let deepLink = core.launcherCoordinator.deepLink(for: app)
        else { return false }
        core.launcherCoordinator.copyDeepLink(deepLink)
        return true
    }

    private func copyCalculation(at selection: Int) -> Bool {
        guard case .calc(let result) = row(at: selection), result.isActionable else { return false }
        core.calculatorCoordinator.copyCalculationWithExpression(result)
        return true
    }

    private func recordHotKey(at selection: Int) -> Bool {
        guard let app = entry(at: selection), app.hotKeyAction != nil else { return false }
        core.launcherCoordinator.beginRecordHotKey(for: app)
        return true
    }

    private func setAlias(at selection: Int) -> Bool {
        guard let app = entry(at: selection) else { return false }
        core.launcherCoordinator.beginSetAlias(for: app)
        return true
    }

    private func configure(at selection: Int) -> Bool {
        switch row(at: selection) {
        case .entry(let app):
            core.launcherCoordinator.configure(app: app)
            return true
        case .fallback:
            core.fallbackCoordinator.showSettings()
            return true
        default:
            return false
        }
    }

    /// ⌃⇧Q or ⌃⌥⇧Q — the screen owns the chord, but only a running app has anything to quit.
    private func quit(at selection: Int, force: Bool) -> Bool {
        guard let app = runningApplication(at: selection) else { return false }
        core.launcherCoordinator.quit(app, force: force)
        return true
    }

    /// ⌘R — mirrors the Restart Application row.
    private func restart(at selection: Int) -> Bool {
        guard let app = runningApplication(at: selection) else { return false }
        core.launcherCoordinator.restart(app)
        return true
    }

    private func editItem(at selection: Int) -> Bool {
        guard let entry = entry(at: selection) else { return false }
        switch entry.kind {
        case .quicklink:
            guard let quicklink = quicklink(for: entry) else { return false }
            core.quicklinkCoordinator.editQuicklink(quicklink)
        case .snippet:
            guard let id = StoredSnippet.id(fromEntryID: entry.id),
                let record = core.snippetsStore.record(id: id)
            else { return false }
            core.snippetCoordinator.editSnippet(record)
        case .customCommand:
            guard let command = core.customCommands.command(entryID: entry.id) else { return false }
            core.customCommandCoordinator.editCustomCommand(command)
        default: return false
        }
        return true
    }

    /// The highlight stays in Favorites: the top on add, the neighbour above on remove.
    private func toggleFavorite(at selection: Int) -> Bool {
        guard let row = row(at: selection), row.favoriteKey != nil else { return false }
        let removed = favoriteIndex(of: row)
        switch row {
        case .entry(let entry): favorites.toggle(entry)
        case .file(let file): favorites.toggle(file)
        default: return false
        }
        // A typed query pins no favorites, so nothing moved and the highlight stays.
        guard pinsFavorites else { return true }
        selectFavorite(at: removed.map { $0 - 1 } ?? 0)
        return true
    }

    /// ⌘1–⌘9/⌘0 — a favorite on a blank launcher; otherwise the Nth visible row, Alfred style.
    private func launchSlot(at index: Int) -> Bool {
        guard case .row(let rowIndex) = FavoriteSlots.target(
            slot: index, rowCount: rows.count, leadCardOffset: leadCard == nil ? 0 : 1),
            let rowStamp = stamp(at: rowIndex)
        else { return false }
        return activate(stamp: rowStamp)
    }

    /// ⌥⌘↑/↓ — swap with the neighbouring favorite; the ends of the section have nowhere to go.
    func moveFavorite(_ delta: Int, at selection: Int) -> Bool {
        guard let row = row(at: selection), let index = favoriteIndex(of: row) else { return false }
        let target = index + delta
        guard pinnedFavorites.indices.contains(target) else { return false }
        favorites.exchange(pinnedFavorites[index].key, with: pinnedFavorites[target].key)
        follow(row)
        return true
    }

    /// The ends drop the move they can't run; both rows call back here, never drifting.
    private func favoriteActions(for row: Row, stamp rowStamp: ActivationStamp) -> FavoriteActions {
        let index = favoriteIndex(of: row)
        return FavoriteActions(
            isFavorite: row.favoriteKey.map(favorites.keys.contains) ?? false,
            canMoveUp: index.map { $0 > 0 } ?? false,
            canMoveDown: index.map { $0 < pinnedFavorites.count - 1 } ?? false,
            toggle: {
                guard let target = validateStamp(rowStamp) else { return }
                _ = target.screen.toggleFavorite(at: target.index)
            },
            move: { delta in
                guard let target = validateStamp(rowStamp) else { return }
                _ = target.screen.moveFavorite(delta, at: target.index)
            })
    }

    private func favoriteIndex(of row: Row) -> Int? {
        pinnedFavorites.firstIndex { $0.id == row.id }
    }

    /// ⇧⌘H — the row leaves the list for good, so the highlight takes the place it vacated.
    private func hideFromSearch(at selection: Int) -> Bool {
        guard let app = entry(at: selection), !CommandCatalog.isQueryDriven(app),
            let index = rows.firstIndex(of: .entry(app))
        else { return false }
        // Each editor's Show in root search toggle is the undo, so neither hide is one-way.
        if let id = Quicklink.id(fromEntryID: app.id) {
            core.quicklinkCoordinator.setQuicklinkShowsInRootSearch(false, id: id)
        } else if let id = CustomCommand.id(fromEntryID: app.id) {
            core.customCommandCoordinator.setCustomCommandShowsInRootSearch(false, id: id)
        } else if app.canHideFromSearch {
            visibility.setItemVisible(false, for: app)
        } else {
            return false
        }
        select(row: min(index - (leadCard == nil ? 0 : 1), max(reorderedEntryRows().count - 1, 0)))
        return true
    }

    /// The list reorders under an action; keep the highlight and the scroll on the row that moved.
    private func follow(_ row: Row) {
        guard let index = reorderedEntryRows().firstIndex(of: row) else { return }
        select(row: index)
    }

    private func selectFavorite(at index: Int) {
        let count = reorderedFavorites(in: reorderedResults()).count
        select(row: min(max(index, 0), max(count - 1, 0)))
    }

    /// Re-read the order the change just invalidated; this warms the key the next render reads.
    private func reorderedResults() -> AppIndex.Results {
        appIndex.orderedResults(
            query: vm.query, visibility: visibility, favorites: favorites, hotKeys: core.hotKeys)
    }

    private func reorderedEntryRows() -> [Row] {
        let ordered = reorderedResults()
        let pinned = reorderedFavorites(in: ordered)
        return pinned.map(Row.init)
            + ordered.entries.dropFirst(ordered.favoriteCount).map(Row.entry)
            + files.map(Row.file)
            + fallbacks.map { Row.fallback($0.fallback, $0.entry) }
    }

    private func reorderedFavorites(in ordered: AppIndex.Results) -> [FavoritesStore.Item] {
        favorites.orderedItems(
            entries: Array(ordered.entries.prefix(ordered.favoriteCount)),
            files: pinsFavorites ? core.fileSearchCoordinator.favoriteFiles : [])
    }

    private func select(row index: Int) {
        let next = index + (leadCard == nil ? 0 : 1)
        vm.selection = next
        commitSelection(next)
        scrollToFollow()
    }

    private func openStampedActions(_ rowStamp: ActivationStamp) {
        guard let target = validateStamp(rowStamp) else { return }
        vm.selection = target.index
        commitSelection(target.index)
        target.screen.openActions()
    }

    /// The sample `openActions` takes; only an app row can ever carry the running-only actions.
    func isRunning(at selection: Int) -> Bool {
        guard let app = entry(at: selection) else { return false }
        return core.runningApps.isRunning(app)
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(content(selection: selection, scroll: scroll))
    }

    @ViewBuilder
    private func content(selection: Int, scroll: ScrollIntent) -> some View {
        let cardStamp = leadCard != nil ? stamp(at: 0) : nil
        LauncherList(
            results: results,
            selectedRowID: row(at: selection)?.id,
            favorites: pinnedFavorites,
            meetingCount: meetingCount,
            suggestionCount: suggestionCount,
            matchCount: matchCount,
            scroll: scroll,
            card: leadCard,
            cardSelected: isCardSelected(selection),
            onActivateCard: {
                guard let cardStamp, let target = validateStamp(cardStamp) else { return }
                vm.selection = target.index
                commitSelection(target.index)
                target.screen.activate(at: target.index)
            },
            onCardActions: {
                guard let cardStamp, let target = validateStamp(cardStamp),
                      target.screen.hasPrimaryAction(at: target.index)
                else { return }
                vm.selection = target.index
                commitSelection(target.index)
                target.screen.openActions()
            },
            onActivate: { app in
                _ = activate(stamp: stamp(forRowID: app.id))
            },
            onActions: { app in
                openStampedActions(stamp(forRowID: app.id))
            },
            onActivateFavorite: { index in
                guard pinnedFavorites.indices.contains(index) else { return }
                _ = activate(stamp: stamp(forRowID: pinnedFavorites[index].id))
            },
            onFavoriteActions: { index in
                guard pinnedFavorites.indices.contains(index) else { return }
                openStampedActions(stamp(forRowID: pinnedFavorites[index].id))
            },
            onDropped: { core.paletteCoordinator.dragLanded() },
            files: fileSection,
            fallbacks: fallbackSection
        )
        .onChange(of: file(at: selection)?.url) { _, _ in
            core.fileSearchCoordinator.updateQuickLookSelection(file(at: selection))
        }
        .onDisappear {
            core.fileSearchCoordinator.closeQuickLook()
        }
    }

    private var fileSection: LauncherList.FileSection? {
        guard !files.isEmpty else { return nil }
        return LauncherList.FileSection(
            results: files,
            onActivate: { index in
                guard files.indices.contains(index) else { return }
                _ = activate(stamp: stamp(forRowID: "file-" + files[index].id))
            },
            onActions: { index in
                guard files.indices.contains(index) else { return }
                openStampedActions(stamp(forRowID: "file-" + files[index].id))
            })
    }

    /// Nil when nothing is typed, which is the one state the section has no input for.
    private var fallbackSection: LauncherList.FallbackSection? {
        guard !fallbacks.isEmpty else { return nil }
        return LauncherList.FallbackSection(
            title: Fallback.sectionTitle(query: snapshotQuery),
            entries: fallbacks.map {
                LauncherList.FallbackSection.Entry(id: $0.fallback.id, app: $0.entry)
            },
            onActivate: { index in
                guard fallbacks.indices.contains(index) else { return }
                _ = activate(stamp: stamp(forRowID: "fallback-" + fallbacks[index].fallback.id))
            },
            onActions: { index in
                guard fallbacks.indices.contains(index) else { return }
                openStampedActions(stamp(forRowID: "fallback-" + fallbacks[index].fallback.id))
            },
            onConfigure: core.fallbackCoordinator.showSettings)
    }
}
