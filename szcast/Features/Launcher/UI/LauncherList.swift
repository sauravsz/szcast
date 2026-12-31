import SwiftUI
#if canImport(SzcastCalcCore)
import SzcastCalcCore
#endif

struct LauncherList: View {

    @Environment(AppCore.self) private var core
    @Environment(PaletteState.self) private var palette
    @Environment(RootWidgetStore.self) private var widgetStore
    @Environment(ExtensionWidgetManager.self) private var widgetManager
    @Environment(\.metrics) private var metrics
    let results: [AppEntry]
    /// The flat row id the screen has selected, not an entry id: a fallback can repeat a result.
    let selectedRowID: String?
    let favorites: [FavoritesStore.Item]
    let meetingCount: Int
    let suggestionCount: Int
    let matchCount: Int
    /// Changes only when the list should scroll, so mouse selection never yanks it.
    let scroll: ScrollIntent
    /// The card at flat index 0, when one leads. At most one ever does.
    var card: LeadCard?
    var cardSelected = false
    var onActivateCard: () -> Void = {}
    var onCardActions: () -> Void = {}
    let onActivate: (AppEntry) -> Void
    let onActions: (AppEntry) -> Void
    let onActivateFavorite: (Int) -> Void
    let onFavoriteActions: (Int) -> Void
    let onDropped: () -> Void
    var files: FileSection?
    /// The `Use "…" with` section, always last; nil when nothing is typed.
    var fallbacks: FallbackSection?
    @Environment(RunningAppsMonitor.self) private var runningApps

    /// What the fallback section draws and where its rows go, addressed by position.
    struct FallbackSection {
        /// Pairs the fallback's stable row id with the entry rendered for it.
        struct Entry {
            let id: String
            let app: AppEntry
        }

        let title: String
        let entries: [Entry]
        let onActivate: (Int) -> Void
        let onActions: (Int) -> Void
        let onConfigure: () -> Void
    }

    struct FileSection {
        let results: [FileSearchResult]
        let onActivate: (Int) -> Void
        let onActions: (Int) -> Void
    }

    /// Calc answers a typed query and the card an empty one, so only one ever leads.
    enum LeadCard: Equatable {
        case calc(CalcResult)
        case meeting(MeetingEvent, now: Date)
        case color(ColorValue)
        case weather(WeatherResult)
        case travel(TravelResult)
        case flight(FlightResult)

        var sectionTitle: String {
            switch self {
            case .calc: return String(localized: "Calculator")
            case .meeting: return String(localized: "Meeting")
            case .color: return String(localized: "Color")
            case .weather: return String(localized: "Weather")
            case .travel: return String(localized: "Travel Time")
            case .flight: return String(localized: "Flight Tracker")
            }
        }

        var rowID: String {
            switch self {
            case .calc: return "calc-card"
            case .meeting: return "meeting-card"
            case .color: return "color-card"
            case .weather: return "weather-card"
            case .travel: return "travel-card"
            case .flight: return "flight-card"
            }
        }

        /// Currency calculator cards expose a nested Refresh button that `.combine` would hide.
        var preservesChildAccessibility: Bool {
            if case .calc(let result) = self { return result.isCurrency }
            return false
        }
    }

    /// Where a row sits in the launcher's flat activation order, so ⌘1–⌘0 can name it.
    private enum Row: Identifiable {
        case header(String, id: String? = nil)
        /// Its own case, because only this header carries a gear.
        case fallbackHeader(String)
        case card(LeadCard)
        case app(AppEntry)
        /// `index` names the row inside its section, so its tap lands on the right entry.
        case favorite(FavoritesStore.Item, index: Int)
        case file(FileSearchResult, index: Int)
        case fallback(AppEntry, id: String, index: Int)
        var id: String {
            switch self {
            case .header(let title, let customID): return "header-" + (customID ?? title)
            case .fallbackHeader: return "fallback-header"
            case .card(let card): return card.rowID
            case .app(let app): return app.id
            case .favorite(let favorite, _): return favorite.id
            case .file(let result, _): return "file-" + result.id
            case .fallback(_, let id, _): return "fallback-" + id
            }
        }
    }

    private var firstRowSelected: Bool {
        if card != nil { return cardSelected }
        let firstID =
            favorites.first?.id
            ?? results.first?.id
            ?? files?.results.first.map { "file-" + $0.id }
            ?? fallbacks?.entries.first.map { "fallback-" + $0.id }
        return selectedRowID != nil && selectedRowID == firstID
    }

    /// Numbers each row the way ⌘1–⌘0 activates it: favorites, then results, files, fallbacks.
    /// The sections are drawn grouped by kind, so a running counter would mislabel them.
    private var digitsByRowID: [String: Character] {
        let order =
            favorites.map(\.id) + results.map(\.id)
            + (files?.results ?? []).map { "file-" + $0.id }
            + (fallbacks?.entries ?? []).map { "fallback-" + $0.id }
        return Dictionary(
            uniqueKeysWithValues: order.enumerated().compactMap { index, id in
                FavoriteSlots.digit(at: index).map { (id, $0) }
            })
    }

    /// Every row the fallback section contributes, always after the results.
    private var fallbackRows: [Row] {
        guard let fallbacks else { return [] }
        return [.fallbackHeader(fallbacks.title)]
            + fallbacks.entries.enumerated().map { .fallback($1.app, id: $1.id, index: $0) }
    }
    private var rows: [Row] {
        var rows: [Row] = []
        var seenHeaderIDs: Set<String> = []
        func appendHeader(_ title: String) {
            let base = "header-" + title
            if seenHeaderIDs.insert(base).inserted {
                rows.append(.header(title))
            } else {
                var suffix = 2
                while !seenHeaderIDs.insert("\(base)-\(suffix)").inserted { suffix += 1 }
                rows.append(.header(title, id: "\(title)-\(suffix)"))
            }
        }
        if let card {
            appendHeader(card.sectionTitle)
            rows.append(.card(card))
        }
        let meetings = results.prefix(meetingCount)
        let suggestions = results.dropFirst(meetingCount).prefix(suggestionCount)
        let pinnedCount = meetingCount + suggestionCount
        let matches = results.dropFirst(pinnedCount).prefix(matchCount)
        let rest = results.dropFirst(pinnedCount + matchCount)
        var grouped: [AppEntry.Kind: [AppEntry]] = [:]
        for app in rest { grouped[app.kind, default: []].append(app) }
        if !favorites.isEmpty {
            appendHeader(String(localized: "Favorites"))
            rows.append(contentsOf: favorites.enumerated().map { .favorite($1, index: $0) })
        }
        if !meetings.isEmpty {
            appendHeader(AppEntry.Kind.meeting.descriptor.sectionTitle.resolved())
            rows.append(contentsOf: meetings.map { .app($0) })
        }
        if !suggestions.isEmpty {
            appendHeader(String(localized: "Suggestions"))
            rows.append(contentsOf: suggestions.map { .app($0) })
        }
        if !matches.isEmpty {
            appendHeader(String(localized: "Results"))
            rows.append(contentsOf: matches.map { .app($0) })
        }
        // Publication order, so the groups keep a stable reading order.
        let kinds: [AppEntry.Kind] = [
            .meeting, .application, .systemSettings, .extensionCommand, .quicklink, .appleShortcut,
            .snippet, .systemAction, .windowLayout, .windowRoom, .windowCommand, .customCommand,
            .quickAction, .command
        ]
        for kind in kinds {
            guard let group = grouped[kind], !group.isEmpty else { continue }
            appendHeader(kind.descriptor.sectionTitle.resolved())
            rows.append(contentsOf: group.map { .app($0) })
        }
        // A missing kind would drop a section: assert instead of silently rendering nothing.
        assert(
            grouped.keys.allSatisfy(kinds.contains),
            "kind missing from the launcher's section order: "
                + grouped.keys.filter { !kinds.contains($0) }.map(\.rawValue).joined(separator: ", "))
        if let files {
            appendHeader(String(localized: "Files"))
            rows.append(contentsOf: files.results.enumerated().map { .file($1, index: $0) })
        }
        return rows + fallbackRows
    }

    private var showWidgetsRow: Bool {
        palette.mode == .launcher
            && palette.query.trimmingCharacters(in: .whitespaces).isEmpty
            && !widgetStore.visibleSlots().isEmpty
    }

    var body: some View {
        let rows = rows
        let digits = digitsByRowID
        let visibleWidgets = showWidgetsRow ? widgetStore.visibleSlots() : []
        let suppressRowSelection = !visibleWidgets.isEmpty && palette.selectedWidgetIndex != nil
        let effectiveSelectedRowID = suppressRowSelection ? nil : selectedRowID
        let effectiveCardSelected = cardSelected && !suppressRowSelection
        return Group {
            if results.isEmpty && favorites.isEmpty && card == nil && files == nil
                && fallbacks == nil && visibleWidgets.isEmpty
            {
                EmptyResults(text: String(localized: "No apps found"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if !visibleWidgets.isEmpty {
                                WidgetRowView(
                                    slots: visibleWidgets,
                                    selectedIndex: palette.selectedWidgetIndex,
                                    pagesByID: palette.widgetPageByID,
                                    showSlotBadges: palette.optionCommandHeld
                                        && palette.selectedWidgetIndex == nil,
                                    showItemBadgesForSelected: palette.commandHeld
                                        || palette.optionCommandHeld,
                                    onSelectSlot: { idx in
                                        palette.selectedWidgetIndex = idx
                                    },
                                    onSetPage: { widgetID, page in
                                        palette.widgetPageByID[widgetID] = page
                                    },
                                    onConfigureSlot: { slot in
                                        palette.selectedWidgetIndex = nil
                                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                                        core.settingsCoordinator.showManageWidgets(
                                            configuring: slot.id)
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
                                        palette.selectedWidgetIndex = idx
                                        palette.noteWidgetAction(.openActions)
                                    }
                                )
                                .padding(.bottom, metrics.spacing.sm)
                                .id("__widget_row")
                            }
                            ForEach(rows) { row in
                                switch row {
                                case .header(let title, _):
                                    SectionHeader(title: title, isFirst: row.id == rows.first?.id)
                                case .fallbackHeader(let title):
                                    SectionHeader(
                                        title: title, isFirst: row.id == rows.first?.id,
                                        configure: fallbacks?.onConfigure,
                                        configureHelp: String(localized: "Configure Fallbacks…"))
                                case .card(let card):
                                    LeadCardView(card: card, selected: effectiveCardSelected)
                                        .contentShape(Rectangle())
                                        .onTapGesture(perform: onActivateCard)
                                        .onRightClick(perform: onCardActions)
                                        .padding(.bottom, metrics.spacing.xs)
                                        .selectionFrame(effectiveCardSelected)
                                        .accessibilityElement(
                                            children: card.preservesChildAccessibility ? .contain : .combine
                                        )
                                        .accessibilityAddTraits(effectiveCardSelected ? [.isSelected] : [])
                                        .accessibilityAction(named: String(localized: "Open"), onActivateCard)
                                        .accessibilityAction(named: String(localized: "Actions"), onCardActions)
                                case .app(let app):
                                    AppRow(
                                        app: app,
                                        selected: app.id == effectiveSelectedRowID,
                                        running: runningApps.isRunning(app),
                                        slot: digits[row.id]
                                    )
                                    .contentShape(Rectangle())
                                    .onRowTap(drag: drag(for: app)) { onActivate(app) }
                                    .onRightClick { onActions(app) }
                                    .selectionFrame(app.id == effectiveSelectedRowID)
                                    .accessibilityAction(named: String(localized: "Open")) { onActivate(app) }
                                    .accessibilityAction(named: String(localized: "Actions")) { onActions(app) }
                                case .favorite(let favorite, let index):
                                    favoriteRow(
                                        favorite, index: index,
                                        selected: favorite.id == effectiveSelectedRowID
                                    )
                                    .contentShape(Rectangle())
                                    .onRowTap(drag: drag(for: favorite)) { onActivateFavorite(index) }
                                    .onRightClick { onFavoriteActions(index) }
                                    .selectionFrame(favorite.id == effectiveSelectedRowID)
                                    .accessibilityAction(named: String(localized: "Open")) {
                                        onActivateFavorite(index)
                                    }
                                    .accessibilityAction(named: String(localized: "Actions")) {
                                        onFavoriteActions(index)
                                    }
                                case .file(let result, let index):
                                    FileSearchRow(
                                        result: result, selected: row.id == effectiveSelectedRowID,
                                        showsLocation: true,
                                        slot: digits[row.id]
                                    )
                                    .contentShape(Rectangle())
                                    .onRowTap(drag: result.rowDrag(dropped: onDropped)) {
                                        files?.onActivate(index)
                                    }
                                    .onRightClick { files?.onActions(index) }
                                    .selectionFrame(row.id == effectiveSelectedRowID)
                                    .accessibilityAction(named: String(localized: "Open")) {
                                        files?.onActivate(index)
                                    }
                                    .accessibilityAction(named: String(localized: "Actions")) {
                                        files?.onActions(index)
                                    }
                                case .fallback(let app, _, let index):
                                    AppRow(
                                        app: app, selected: row.id == effectiveSelectedRowID,
                                        running: false, slot: digits[row.id]
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture { fallbacks?.onActivate(index) }
                                    .onRightClick { fallbacks?.onActions(index) }
                                    .selectionFrame(row.id == effectiveSelectedRowID)
                                    .accessibilityAction(named: String(localized: "Open")) {
                                        fallbacks?.onActivate(index)
                                    }
                                    .accessibilityAction(named: String(localized: "Actions")) {
                                        fallbacks?.onActions(index)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, metrics.spacing.md)
                        .padding(.top, metrics.spacing.xs)
                        .padding(.bottom, metrics.spacing.md)
                        .hideNativeScrollers()
                        .scrollOriginAnchor()
                    }
                    .edgeDissolve()
                    .thinScrollbar()
                    // Snap to the origin on the first row or widget focus so its header shows too.
                    .scrollFollowsSelection(
                        scroll, row: effectiveSelectedRowID,
                        atOrigin: firstRowSelected || palette.selectedWidgetIndex != nil, proxy: proxy)
                }
            }
        }
    }

    @ViewBuilder
    private func favoriteRow(
        _ favorite: FavoritesStore.Item, index: Int, selected: Bool
    ) -> some View {
        let slot = FavoriteSlots.digit(at: index)
        switch favorite {
        case .entry(let entry):
            AppRow(app: entry, selected: selected, running: runningApps.isRunning(entry), slot: slot)
        case .file(let file):
            FileSearchRow(result: file, selected: selected, showsLocation: true, slot: slot)
        }
    }

    private func drag(for favorite: FavoritesStore.Item) -> RowDrag? {
        switch favorite {
        case .entry(let entry): drag(for: entry)
        case .file(let file): file.rowDrag(dropped: onDropped)
        }
    }

    /// Cache-only icon: the row holds its own smaller bitmap, and a decode would stall the drag.
    private func drag(for app: AppEntry) -> RowDrag? {
        guard app.canDragOut else { return nil }
        return RowDrag(
            item: { .file(app.url, image: IconCache.cached(app.iconSource, fileURL: app.url)) },
            dropped: onDropped)
    }
}

/// Draws whichever card leads; each feature still owns how its own card looks.
private struct LeadCardView: View {
    let card: LauncherList.LeadCard
    let selected: Bool

    var body: some View {
        switch card {
        case .calc(let result):
            CalculatorCard(result: result, selected: selected)
        case .meeting(let meeting, let now):
            MeetingCard(meeting: meeting, now: now, selected: selected)
        case .color(let color):
            ColorCard(color: color, selected: selected)
        case .weather(let weather):
            WeatherCardView(weather: weather, selected: selected)
        case .travel(let travel):
            TravelCardView(travel: travel, selected: selected)
        case .flight(let flight):
            FlightCardView(flight: flight, selected: selected)
        }
    }
}

private struct AppRow: View {

    @Environment(\.metrics) private var metrics
    let app: AppEntry
    let selected: Bool
    let running: Bool
    /// This row's ⌘-digit, or nil for a row no chord launches.
    let slot: Character?
    /// Observed so a hotkey set/cleared in Settings re-renders the row's keycaps immediately.
    @Environment(HotKeyManager.self) private var hotKeys
    /// Observed for the same reason: an alias edit re-renders the row's badge at once.
    @Environment(AliasStore.self) private var aliases
    /// Observed here rather than up in the list, so a ⌘ press re-renders rows and not the palette.
    @Environment(PaletteState.self) private var palette
    @State private var hovered = false

    /// Selection wins over hover when a row is both; otherwise hover shows its fainter layer.
    private var fill: Color {
        if selected { return Theme.Colors.selection }
        if hovered { return Theme.Colors.rowHover }
        return .clear
    }

    private var shortcutCaps: [String]? {
        guard let action = app.hotKeyAction else { return nil }
        return hotKeys.binding(for: action)?.keycaps
    }

    var body: some View {
        HStack(spacing: metrics.spacing.lg) {
            AppIconView(app: app, pointSize: metrics.size.resultRowIcon)
                .frame(width: metrics.size.resultRowIcon, height: metrics.size.resultRowIcon)
                .overlay(alignment: .bottom) {
                    if running {
                        Circle()
                            .fill(.secondary)
                            .frame(width: 3, height: 3)
                            .offset(y: 3)
                            .accessibilityHidden(true)
                    }
                }
            if app.kind == .meeting {
                MeetingEntryContent(entryID: app.id) { meeting, _ in
                    CalendarBar(color: meeting.calendarColor)
                }
            }
            Text(app.name)
                .font(metrics.typography.rowTitle)
                .lineLimit(1)
                .layoutPriority(1)
            if let subtitle = app.subtitle {
                Text(subtitle)
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let alias = aliases.alias(for: app.preferenceKey) {
                Text(alias)
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, metrics.spacing.sm)
                    .padding(.vertical, metrics.spacing.xxs)
                    .background(
                        RoundedRectangle(cornerRadius: metrics.radius.menu, style: .continuous)
                            .fill(Theme.Colors.controlSurface))
            }
            if let caps = shortcutCaps {
                HStack(spacing: metrics.spacing.xxs) {
                    ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                        KeyCapChip(text: cap, style: .outline)
                    }
                }
            }
            Spacer()
            if let refresh = app.backgroundRefresh {
                ExtensionRefreshIndicator(state: refresh)
                    .font(metrics.typography.rowTrailing)
            }
            SlotChordReveal(slot: slot) {
                if app.kind == .meeting {
                    MeetingEntryContent(entryID: app.id) { MeetingTiming(meeting: $0, now: $1) }
                } else {
                    Text(app.kindLabel)
                        .font(metrics.typography.rowTrailing)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, metrics.spacing.md)
        .padding(.vertical, metrics.spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(fill)
        )
        .armedHover($hovered)
        .accessibilityElement(children: .combine)
        .accessibilityValue(running ? String(localized: "Running") : "")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
