import AppKit

struct AppEntry: Identifiable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case application
        case systemSettings
        case command
        case quickAction
        case customCommand
        case snippet
        case systemAction
        case windowCommand
        case windowLayout
        case windowRoom
        case quicklink
        case appleShortcut
        case extensionCommand
        case meeting

        var descriptor: KindDescriptor {
            switch self {
            case .application:
                return KindDescriptor(
                    label: "Application", sectionTitle: "Applications",
                    openVerb: "Open Application", canHideFromSearch: true,
                    canRevealInFinder: true, canDragOut: true, isSymbolIcon: false, rankPriority: 4)
            case .systemSettings:
                return KindDescriptor(
                    label: "System Setting", sectionTitle: "System Settings",
                    openVerb: "Open System Setting", canHideFromSearch: true,
                    canRevealInFinder: true, canDragOut: false, isSymbolIcon: false, rankPriority: 1)
            case .command:
                return KindDescriptor(
                    label: "Command", sectionTitle: "Commands",
                    openVerb: "Run Command", canHideFromSearch: true,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .quickAction:
                return KindDescriptor(
                    label: "Quick Action", sectionTitle: "Quick Actions",
                    openVerb: "Run Quick Action", canHideFromSearch: true,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .customCommand:
                return KindDescriptor(
                    label: "Custom Command", sectionTitle: "Custom Commands",
                    openVerb: "Run Custom Command", canHideFromSearch: false,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .snippet:
                return KindDescriptor(
                    label: "Snippet", sectionTitle: "Snippets",
                    openVerb: "Paste Snippet", canHideFromSearch: false,
                    canRevealInFinder: true, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .systemAction:
                return KindDescriptor(
                    label: "System Action", sectionTitle: "System Actions",
                    openVerb: "Run System Action", canHideFromSearch: true,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .windowCommand:
                return KindDescriptor(
                    label: "Window Command", sectionTitle: "Window Management",
                    openVerb: "Move Window", canHideFromSearch: true,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .windowLayout:
                return KindDescriptor(
                    label: "Window Layout", sectionTitle: "Window Layouts",
                    openVerb: "Arrange Windows", canHideFromSearch: true,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .windowRoom:
                return KindDescriptor(
                    label: "Room", sectionTitle: "Rooms", openVerb: "Enter Room",
                    canHideFromSearch: true, canRevealInFinder: false, canDragOut: false,
                    isSymbolIcon: true, rankPriority: 3)
            case .quicklink:
                return KindDescriptor(
                    label: "Quicklink", sectionTitle: "Quicklinks",
                    openVerb: "Open Quicklink", canHideFromSearch: false,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 2)
            case .appleShortcut:
                // File-backed so every row draws the Shortcuts app's own icon.
                return KindDescriptor(
                    label: "Apple Shortcut", sectionTitle: "Apple Shortcuts",
                    openVerb: "Run Shortcut", canHideFromSearch: true,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: false, rankPriority: 3)
            case .extensionCommand:
                // The label is per-entry, the owning extension's title; this is the fallback.
                return KindDescriptor(
                    label: "Extension", sectionTitle: "Extensions",
                    openVerb: "Run Command", canHideFromSearch: true,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 3)
            case .meeting:
                return KindDescriptor(
                    label: "Meeting", sectionTitle: "Meetings",
                    openVerb: "Join Meeting", canHideFromSearch: false,
                    canRevealInFinder: false, canDragOut: false, isSymbolIcon: true, rankPriority: 1)
            }
        }
    }

    /// Fixed per kind: a new `Kind` case fails to build until it names every field.
    struct KindDescriptor: Sendable {
        let label: LocalizedStringResource
        let sectionTitle: LocalizedStringResource
        let openVerb: LocalizedStringResource
        /// Only where Settings lists a per-item checkbox to put it back: a hide is never one-way.
        let canHideFromSearch: Bool
        let canRevealInFinder: Bool
        /// Only an application: a pane or a shortcut dropped on another app opens nothing there.
        let canDragOut: Bool
        let isSymbolIcon: Bool
        /// Breaks a full tie, apps first.
        let rankPriority: Int
    }

    let id: String  // file path (or "command:…" id) — always unique
    let name: String  // clean display name, never includes ".app"
    let url: URL
    let bundleID: String?
    let kind: Kind
    var primaryInstallationID: String?
    /// Set when a feature pane, not this entry's category pane, lists its controls and gates it.
    var settingsOwner: SettingsTab?
    /// Secondary label beside the name, for an entry whose name alone can't say what it acts on.
    var subtitle: String?
    /// Background-refresh dot for a scheduled extension command; nil everywhere else.
    var backgroundRefresh: ExtensionRefreshState?
    /// Ranked like the name: a translation, a rename, `CFBundleAlternateNames`.
    var alternateTitles: [String] = []
    /// Per-item symbol, for the one kind whose glyph is the user's choice. Nil elsewhere.
    var symbolName: String?
    /// Found by, never ranked by: a declared name, an extension's keywords.
    var keywords: [String] = []
    /// Moves when the bundle's icon changes on disk, retiring the cached bitmap. Applications only.
    var iconStamp: Int = 0
    /// Set by the feature that produced the entry when its glyph isn't derivable from `kind`.
    var iconOverride: EntryIcon?
    /// What this entry comes from — an extension's title. Labels the row; ranks as a subtitle.
    var ownerName: String?
    /// When it landed on disk, so a fresh install can be suggested before its first open.
    var installedAt: Date?
    var search = SearchProfile.unnamed
    /// Whether this entry accepts trailing search bar arguments (e.g. `search files report`).
    var acceptsArguments: Bool = false

    /// Stable identity for learned ranking, favorites, and other per-entry preferences.
    var preferenceKey: String { bundleID ?? id }

    var isPrimaryInstallation: Bool { primaryInstallationID == nil || primaryInstallationID == id }

    var naming: EntryNaming.Sources {
        var sources = EntryNaming.Sources(name: name)
        sources.alternateTitles = alternateTitles
        // The subtitle a row prints wins; the owner it replaced still finds the entry.
        sources.subtitle = subtitle ?? ownerName
        sources.keywords = keywords + (subtitle == nil ? [] : [ownerName].compactMap { $0 })
        return sources
    }

    /// Built once per index change, never per keystroke; only `AppIndex.named` calls it.
    mutating func buildSearchProfile() { search = EntryNaming.profile(for: naming) }

    mutating func addAlternateTitle(_ candidate: String) {
        let existing = [name] + alternateTitles
        guard !candidate.isEmpty,
            !existing.contains(where: {
                FuzzyMatch.normalized($0) == FuzzyMatch.normalized(candidate)
            })
        else { return }
        alternateTitles.append(candidate)
    }

    var kindLabel: String { ownerName ?? kind.descriptor.label.resolved() }

    var hotKeyAction: HotKeyAction? {
        switch kind {
        case .application:
            return bundleID.map { .app(bundleID: $0) }
        case .systemSettings:
            return bundleID.map { .settingsPane(bundleID: $0) }
        case .command, .quickAction, .customCommand, .systemAction, .windowCommand, .windowLayout,
            .windowRoom, .quicklink, .appleShortcut, .snippet:
            return HotKeyAction(entryID: id)
        case .extensionCommand:
            return .extensionCommand(entryID: id)
        case .meeting:
            return nil
        }
    }

    /// Synthetic entries have no file to reveal; a destination is its record's own action.
    var canRevealInFinder: Bool { kind.descriptor.canRevealInFinder }

    var canHideFromSearch: Bool { kind.descriptor.canHideFromSearch }

    var canDragOut: Bool { kind.descriptor.canDragOut }

    /// What this row draws, and the only thing any icon path needs to ask.
    var iconSource: EntryIcon { iconOverride ?? defaultIcon }

    private var defaultIcon: EntryIcon {
        guard kind.descriptor.isSymbolIcon else { return .file(stamp: iconStamp) }
        return .symbol(symbolName ?? kindSymbol)
    }

    private var kindSymbol: String {
        switch kind {
        case .quicklink: return Quicklink.sfSymbol
        case .snippet: return "text.quote"
        case .customCommand: return CustomCommand.sfSymbol
        case .command: return CommandCatalog.command(for: self)?.sfSymbol ?? "questionmark"
        case .quickAction:
            return CommandCatalog.command(for: self)?.sfSymbol ?? CustomQuickAction.sfSymbol
        case .systemAction: return SystemActionCatalog.action(forEntryID: id)?.sfSymbol ?? "questionmark"
        case .windowCommand:
            return WindowCommandCatalog.command(forEntryID: id)?.sfSymbol
                ?? CustomWindowSize.sfSymbol
        case .windowLayout: return WindowLayout.sfSymbol
        case .windowRoom: return Room.sfSymbol
        case .meeting: return "video.fill"
        case .application, .systemSettings, .appleShortcut, .extensionCommand: return "questionmark"
        }
    }

    /// Main-actor because it subscribes the calling view; every caller is a `body`.
    @MainActor var icon: NSImage {
        IconCache.observeStyle()
        return IconCache.icon(for: iconSource, fileURL: url)
    }

    /// Icon identity for a row's async load: re-skinning changes the glyph while `id` stays put.
    var iconKey: String { "\(id)|\(iconSource)" }
}

extension AppEntry {
    init(_ layout: WindowLayout) {
        self.init(
            id: layout.entryID, name: layout.name,
            url: URL(string: "szcast://window-layout/" + layout.id.uuidString)!,
            bundleID: nil, kind: .windowLayout, symbolName: layout.iconSymbol)
    }

    init(_ room: Room) {
        self.init(
            id: room.entryID, name: room.name,
            url: URL(string: "szcast://window-room/" + room.id.uuidString)!,
            bundleID: nil, kind: .windowRoom)
    }

    init(_ command: WindowCommand) {
        self.init(
            id: command.entryID, name: command.name,
            url: URL(string: "szcast://window-command/" + command.id.rawValue)!,
            bundleID: nil, kind: .windowCommand, alternateTitles: [command.englishName])
    }

    /// A custom size shares the window commands' kind and section, as custom Quick Actions do.
    init(_ size: CustomWindowSize) {
        self.init(
            id: size.entryID, name: size.name,
            url: URL(string: "szcast://window-size/" + size.id.uuidString)!,
            bundleID: nil, kind: .windowCommand)
    }

    init(_ action: CustomQuickAction) {
        self.init(
            id: action.entryID, name: action.name,
            url: URL(string: "szcast://quick-action/" + action.id.uuidString)!,
            bundleID: nil, kind: .quickAction, symbolName: action.iconSymbol)
    }

    init(_ command: CustomCommand) {
        self.init(
            id: command.entryID, name: command.name,
            url: URL(string: "szcast://custom-command/" + command.id.uuidString)!,
            bundleID: nil, kind: .customCommand, symbolName: command.iconSymbol,
            acceptsArguments: !command.arguments.isEmpty)
    }

    init(_ quicklink: Quicklink) {
        let iconOverride: EntryIcon?
        if let iconPath = quicklink.iconPath, FileManager.default.fileExists(atPath: iconPath) {
            iconOverride = .artwork(path: iconPath, extent: IconCache.appIconExtent)
        } else {
            iconOverride = nil
        }
        self.init(
            id: quicklink.entryID, name: quicklink.name,
            url: URL(string: "szcast://quicklink/" + quicklink.id.uuidString)!,
            bundleID: nil, kind: .quicklink,
            symbolName: quicklink.iconSymbol
                ?? QuicklinkDestination.detect(quicklink.link)?.defaultSymbol,
            iconOverride: iconOverride,
            acceptsArguments: QuicklinkDestination.containsPlaceholder(quicklink.link))
    }

    /// No bundle id: that would key every shortcut's alias and ranking to the Shortcuts app.
    init(_ shortcut: AppleShortcut, applicationURL: URL) {
        self.init(
            id: shortcut.entryID, name: shortcut.name, url: applicationURL, bundleID: nil,
            kind: .appleShortcut)
    }
}

extension AppEntry.Kind {
    private static let byCategoryName: [String: AppEntry.Kind] = {
        func table(_ names: (AppEntry.Kind) -> [String]) -> [String: AppEntry.Kind] {
            allCases.reduce(into: [:]) { table, kind in
                for name in names(kind) { table[FuzzyMatch.normalized(name)] = kind }
            }
        }
        // English wins a clash, so a translation never takes a word English already answers.
        return table(\.localizedCategoryNames).merging(table(\.englishCategoryNames)) { $1 }
    }()

    private static let categoryNames = allCases.map { kind in
        let english = kind.englishCategoryNames
        let names = english + kind.localizedCategoryNames.filter { !english.contains($0) }
        return (kind, names.map(FuzzyMatch.Candidate.init))
    }

    private var englishCategoryNames: [String] { [descriptor.sectionTitle.key, descriptor.label.key] }

    private var localizedCategoryNames: [String] {
        [descriptor.sectionTitle, descriptor.label].map { $0.resolved() }
    }

    static func named(by query: LauncherOrder.CategoryQuery) -> AppEntry.Kind? {
        byCategoryName[query.name]
    }

    static func matching(by query: LauncherOrder.CategoryQuery) -> Set<AppEntry.Kind> {
        if let kind = named(by: query) { return [kind] }
        return Set(
            categoryNames.compactMap { kind, names in
                names.contains(where: query.matches) ? kind : nil
            })
    }
}

@MainActor
@Observable
final class AppIndex {
    private(set) var apps: [AppEntry] = []
    private var searchEntries: [AppEntry] = []

    private var snippetEntries: [AppEntry] = []

    /// The launcher's rows in order, with the size of each leading section at their head.
    struct Results: Equatable {
        var entries: [AppEntry] = []
        var favoriteCount = 0
        var meetingCount = 0
        var suggestionCount = 0
        var matchCount = 0
    }

    private struct MatchKey: Equatable {
        let query: String
        let limit: Int
        let entriesRevision: Int
        let rankingRevision: Int
        let aliasRevision: Int
        let learningRevision: UInt64
        let contextKey: String
        let sensitivity: SearchSensitivity
    }

    private struct ResultsKey: Equatable {
        let match: MatchKey
        let visibilityRevision: Int
        let favoritesRevision: Int
        let hotKeysRevision: Int
        let showsSuggestions: Bool
        /// Suggestions and usage order age with the clock, which no revision tracks.
        let minute: Int
    }

    enum RefreshReason: Sendable {
        case reopen
        case explicit
        case scopes
        case languages
        case install
    }

    enum ScanOutcome: Sendable {
        case succeeded(
            entries: [AppEntry],
            nameCache: BundleNameCache,
            paneCache: SettingsPaneScanner.Cache?,
            trustFreshness: Bool
        )
        case failed
    }

    struct RefreshStats: Equatable, Sendable {
        var scanStarts = 0
        var publishes = 0
        var onScanCallbacks = 0
        var freshnessSkips = 0
    }

    struct MemoStats: Equatable, Sendable {
        var matchEvaluations = 0
        var resultsEvaluations = 0
    }

    private struct FreshnessSnapshot: Sendable {
        let timestamp: ContinuousClock.Instant
        let epoch: UInt64
        let scopes: [String]
        let languages: [String]
    }

    private static let freshnessTTL: Duration = .seconds(30)

    /// Repeated renders for the same query reuse the ranking instead of re-matching every frame.
    @ObservationIgnored private var matchMemo = Memo<MatchKey, Results>()
    @ObservationIgnored private var resultsMemo = Memo<ResultsKey, Results>()
    @ObservationIgnored private(set) var refreshStats = RefreshStats()
    @ObservationIgnored private(set) var memoStats = MemoStats()
    @ObservationIgnored private var dirtyEpoch: UInt64 = 0
    @ObservationIgnored private var lastFreshSuccess: FreshnessSnapshot?
    @ObservationIgnored private let clock: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private let languagesProvider: @MainActor () -> [String]
    @ObservationIgnored private let scanner:
        @Sendable ([String], [String], BundleNameCache, SettingsPaneScanner.Cache?) async -> ScanOutcome
    private var entriesRevision = 0

    // Clean Keyboard is surfaced as CommandID.cleanKeyboard ("Clean Keyboard Mode") to avoid duplicates.
    private static let systemActionEntries: [AppEntry] = SystemActionCatalog.all
        .filter { $0.id != .cleanKeyboard }
        .map { command in
            AppEntry(
                id: command.entryID, name: command.name,
                url: URL(string: "szcast://system-action/" + command.id.rawValue)!,
                bundleID: nil, kind: .systemAction, alternateTitles: [command.englishName])
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    private static let allWindowCommandEntries: [AppEntry] = WindowCommandCatalog.all
        .map(AppEntry.init)
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    private var discoveredEntries: [AppEntry] = []
    private var customCommandEntries: [AppEntry] = []
    private var windowCommandEntries: [AppEntry] = []
    private var customWindowSizeEntries: [AppEntry] = []
    private var windowLayoutEntries: [AppEntry] = []
    private var windowRoomEntries: [AppEntry] = []
    private var quicklinkEntries: [AppEntry] = []
    private var appleShortcutEntries: [AppEntry] = []
    private var customQuickActionEntries: [AppEntry] = []
    private var extensionEntries: [AppEntry] = []
    private var meetingEntries: [AppEntry] = []
    /// The catalog's commands a disabled feature hides; the Commands slice is recomputed from it.
    private var hiddenCommands: Set<CommandID> = []
    /// Kept out of launcher search by a "Show in launcher" switch, yet still runnable by shortcut.
    private var unlistedCommands: Set<CommandID> = []
    private var nameCache = BundleNameCache()
    private var paneCache: SettingsPaneScanner.Cache?
    private var isRefreshing = false
    /// Set when a refresh lands mid-scan, so a scope edit is never silently dropped.
    private var refreshPending = false
    private let ranking: LauncherRankingStore
    private let aliases: AliasStore
    private var settings: AppSettings?
    @ObservationIgnored var learning: BehaviorLearningStore?
    @ObservationIgnored var contextProvider: (@MainActor () -> LearningContext?)?
    /// Fires after every scan, even unchanged: LaunchServices can trail a deletion by seconds.
    @ObservationIgnored var onScan: (() -> Void)?

    init(
        ranking: LauncherRankingStore,
        aliases: AliasStore,
        clock: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        languagesProvider: @escaping @MainActor () -> [String] = { SystemLanguages.preferred },
        scanner:
            @escaping @Sendable ([String], [String], BundleNameCache, SettingsPaneScanner.Cache?) async -> ScanOutcome =
            { scopes, languages, cache, paneCache in
            await Task.detached(priority: .utility) {
                AppIndex.liveScan(
                    scopes: scopes,
                    languages: languages,
                    cache: cache,
                    paneCache: paneCache
                )
            }.value
        }
    ) {
        self.ranking = ranking
        self.aliases = aliases
        self.clock = clock
        self.languagesProvider = languagesProvider
        self.scanner = scanner
    }

    private var commandEntries: [AppEntry] {
        visibleCatalogEntries.filter { $0.kind == .command }
    }

    private var quickActionEntries: [AppEntry] {
        visibleCatalogEntries.filter { $0.kind == .quickAction } + customQuickActionEntries
    }

    private var visibleCatalogEntries: [AppEntry] {
        CommandCatalog.all.filter {
            guard let command = CommandCatalog.command(for: $0) else { return true }
            return !hiddenCommands.contains(command) && !unlistedCommands.contains(command)
        }
    }

    func isCommandEnabled(_ command: CommandID) -> Bool {
        !hiddenCommands.contains(command)
    }

    func setCommandsVisible(_ commands: Set<CommandID>, _ visible: Bool) {
        let updated = visible ? hiddenCommands.subtracting(commands) : hiddenCommands.union(commands)
        guard updated != hiddenCommands else { return }
        hiddenCommands = updated
        publishEntries()
    }

    func setCommandsListed(_ commands: Set<CommandID>, _ listed: Bool) {
        let updated =
            listed ? unlistedCommands.subtracting(commands) : unlistedCommands.union(commands)
        guard updated != unlistedCommands else { return }
        unlistedCommands = updated
        publishEntries()
    }

    /// Replaces the command slice without rescanning, so Settings edits land at once.
    func setCustomCommands(_ commands: [CustomCommand]) {
        let entries = commands.filter { $0.isEnabled && $0.showsInRootSearch }.map(AppEntry.init)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        guard entries != customCommandEntries else { return }
        customCommandEntries = entries
        publishEntries()
    }

    /// Replaces the custom Quick Action slice, which shares its section with the shipped four.
    func setCustomQuickActions(_ actions: [CustomQuickAction]) {
        let entries = actions.sorted(by: CustomQuickAction.precedes).map(AppEntry.init)
        guard entries != customQuickActionEntries else { return }
        customQuickActionEntries = entries
        publishEntries()
    }

    /// Replaces the quicklink slice; a toggle can't split its entries from their section.
    func setQuicklinks(_ quicklinks: [Quicklink]) {
        let entries =
            quicklinks
            .filter { $0.isEnabled && $0.showsInRootSearch }
            .sorted(by: Quicklink.precedes)
            .map(AppEntry.init)
        guard entries != quicklinkEntries else { return }
        quicklinkEntries = entries
        publishEntries()
    }

    /// Discovered from the Shortcuts app, so it arrives already built and sorted.
    func setAppleShortcuts(_ entries: [AppEntry]) {
        guard entries != appleShortcutEntries else { return }
        appleShortcutEntries = entries
        publishEntries()
    }

    /// Events move on their own, so this comes from the store's change hook, not an edit.
    func setMeetings(_ entries: [AppEntry]) {
        guard entries != meetingEntries else { return }
        meetingEntries = entries
        publishEntries()
    }

    func setExtensionCommands(_ entries: [AppEntry]) {
        guard entries != extensionEntries else { return }
        extensionEntries = entries
        publishEntries()
    }

    func setWindowCommandsVisible(_ visible: Bool) {
        let entries = visible ? Self.allWindowCommandEntries : []
        guard entries != windowCommandEntries else { return }
        windowCommandEntries = entries
        publishEntries()
    }

    /// Replaces the custom-size slice, which shares its section with the window commands.
    func setCustomWindowSizes(_ sizes: [CustomWindowSize]) {
        let entries = sizes.sorted(by: CustomWindowSize.precedes).map(AppEntry.init)
        guard entries != customWindowSizeEntries else { return }
        customWindowSizeEntries = entries
        publishEntries()
    }

    /// Replaces the layout slice; a toggle can't split its entries from their section.
    func setWindowLayouts(_ layouts: [WindowLayout]) {
        let entries = layouts.sorted(by: WindowLayout.precedes).map(AppEntry.init)
        guard entries != windowLayoutEntries else { return }
        windowLayoutEntries = entries
        publishEntries()
    }

    /// Replaces the room slice, which publishes between the layouts and the window commands.
    func setWindowRooms(_ rooms: [Room]) {
        let entries = rooms.sorted(by: Room.precedes).map(AppEntry.init)
        guard entries != windowRoomEntries else { return }
        windowRoomEntries = entries
        publishEntries()
    }

    func updateSnippets(
        _ records: [StoredSnippet],
        effectiveKeywords: [String: String] = [:]
    ) {
        let entries: [AppEntry] =
            records
            .filter { $0.snippet.isEnabled }
            .map { (record: StoredSnippet) -> AppEntry in
                let effectiveKeyword = effectiveKeywords[record.entryID] ?? record.snippet.keyword
                var alternates: [String] = []
                if let effectiveKeyword, !effectiveKeyword.isEmpty {
                    alternates.append(effectiveKeyword)
                }
                if let rawKeyword = record.snippet.keyword, !rawKeyword.isEmpty,
                   rawKeyword != effectiveKeyword {
                    alternates.append(rawKeyword)
                }
                var entry = AppEntry(
                    id: record.entryID,
                    name: record.snippet.name,
                    url: record.fileURL,
                    bundleID: nil,
                    kind: .snippet,
                    alternateTitles: alternates,
                    iconOverride: SnippetFaviconService.resolveIcon(for: record.snippet))
                entry.subtitle = record.snippet.folder
                entry.keywords = Self.snippetKeywords(folder: record.snippet.folder, text: record.snippet.text)
                return entry
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        guard entries != snippetEntries else { return }
        snippetEntries = entries
        publishEntries()
    }

    static func snippetKeywords(folder: String?, text: String) -> [String] {
        var result: [String] = []
        if let folder = folder?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty {
            result.append(folder)
        }
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        for line in lines.prefix(30) {
            let cleanLine = line.replacingOccurrences(of: "\\{[^}]+\\}", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if !cleanLine.isEmpty && cleanLine.count <= 100 {
                result.append(cleanLine)
            }
        }

        var seen = Set<String>()
        let components = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
        for comp in components {
            let trimmed = comp.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 {
                let lower = trimmed.lowercased()
                if seen.insert(lower).inserted {
                    result.append(lower)
                    if seen.count >= 200 { break }
                }
            }
        }
        return result
    }

    /// Wires the scopes, re-indexing on edit rather than waiting for the next open.
    func start(settings: AppSettings) {
        self.settings = settings
        observeSearchScopes()
    }

    /// Fires synchronously on main before the write lands, so the task re-arms, then rescans.
    private func observeSearchScopes() {
        withObservationTracking {
            _ = settings?.searchScopes
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeSearchScopes()
                await self.requestRefresh(reason: .scopes)
            }
        }
    }

    /// Re-scan on explicit request; reopens reuse a recent trustworthy snapshot when eligible.
    func refresh() async {
        await requestRefresh(reason: .explicit)
    }

    func requestRefresh(reason: RefreshReason, now: ContinuousClock.Instant? = nil) async {
        let currentScopes = settings?.searchScopes ?? SearchScopes.defaults
        switch reason {
        case .reopen:
            let timestamp = now ?? clock()
            let currentLanguages = BundleLocalization.indexedLanguages(languagesProvider())
            if !isRefreshing,
               !refreshPending,
               let fresh = lastFreshSuccess,
               timestamp >= fresh.timestamp,
               timestamp - fresh.timestamp < Self.freshnessTTL,
               fresh.epoch == dirtyEpoch,
               fresh.scopes == currentScopes,
               fresh.languages == currentLanguages
            {
                refreshStats.freshnessSkips += 1
                return
            }
        case .scopes:
            dirtyEpoch &+= 1
            lastFreshSuccess = nil
            pruneDiscoveredApplications(for: currentScopes)
        case .explicit, .languages, .install:
            dirtyEpoch &+= 1
            lastFreshSuccess = nil
        }

        guard !isRefreshing else {
            refreshPending = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        var anySucceeded = false
        var iteration = 0
        repeat {
            refreshPending = false
            let capturedEpoch = dirtyEpoch
            let capturedScopes = settings?.searchScopes ?? SearchScopes.defaults
            let capturedLanguages = BundleLocalization.indexedLanguages(languagesProvider())
            let reusingPanes = paneCache
            let reusing = BundleNameCache(reusing: nameCache, languages: capturedLanguages)
            refreshStats.scanStarts += 1

            let outcome = await scanner(capturedScopes, capturedLanguages, reusing, reusingPanes)

            let latestScopes = settings?.searchScopes ?? SearchScopes.defaults
            let latestLanguages = BundleLocalization.indexedLanguages(languagesProvider())
            let isCurrent =
                capturedEpoch == dirtyEpoch
                && capturedScopes == latestScopes
                && capturedLanguages == latestLanguages

            guard isCurrent else {
                // Invalidation landed while scanning; discard stale results and run one follow-up.
                refreshPending = true
                iteration += 1
                continue
            }

            switch outcome {
            case .failed:
                lastFreshSuccess = nil
            case .succeeded(let entries, let updatedNameCache, let updatedPaneCache, let trustFreshness):
                anySucceeded = true
                nameCache = updatedNameCache
                paneCache = updatedPaneCache
                if trustFreshness && !refreshPending {
                    let completedAt = iteration == 0 ? (now ?? clock()) : clock()
                    lastFreshSuccess = FreshnessSnapshot(
                        timestamp: completedAt,
                        epoch: capturedEpoch,
                        scopes: capturedScopes,
                        languages: capturedLanguages
                    )
                } else {
                    lastFreshSuccess = nil
                }
                if entries != discoveredEntries {
                    discoveredEntries = entries
                    publishEntries()
                }
            }
            iteration += 1
        } while refreshPending

        // Unchanged scan completions still notify `onScan` (LaunchServices can trail deletions);
        // freshness-skipped reopens and failed scans do not.
        if anySucceeded {
            refreshStats.onScanCallbacks += 1
            onScan?()
        }
    }

    private func pruneDiscoveredApplications(for scopes: [String]) {
        let filtered = discoveredEntries.filter { entry in
            guard entry.kind == .application else { return true }
            return scopes.contains { Self.entryMatchesScope(entry.url, scope: $0) }
        }
        guard filtered.count != discoveredEntries.count else { return }

        var countsByBundleID: [String: Int] = [:]
        var firstIDByBundleID: [String: String] = [:]
        for entry in filtered where entry.kind == .application {
            guard let bundleID = entry.bundleID else { continue }
            countsByBundleID[bundleID, default: 0] += 1
            if firstIDByBundleID[bundleID] == nil {
                firstIDByBundleID[bundleID] = entry.id
            }
        }
        let survivingIDs = Set(filtered.map(\.id))
        let normalized = filtered.map { entry -> AppEntry in
            guard entry.kind == .application, let bundleID = entry.bundleID else { return entry }
            var updated = entry
            if countsByBundleID[bundleID, default: 0] <= 1 {
                updated.primaryInstallationID = nil
            } else if let primaryID = entry.primaryInstallationID, !survivingIDs.contains(primaryID) {
                updated.primaryInstallationID = firstIDByBundleID[bundleID]
            }
            return updated
        }
        discoveredEntries = normalized
        publishEntries()
    }

    private static func entryMatchesScope(_ entryURL: URL, scope: String) -> Bool {
        let expanded = SearchScopes.expand(scope)
        guard !expanded.isEmpty else { return false }
        let scopeURL = URL(fileURLWithPath: expanded).standardizedFileURL
        let scopeComponents = scopeURL.pathComponents
        let entryComponents = entryURL.standardizedFileURL.pathComponents
        guard entryComponents.starts(with: scopeComponents) else { return false }
        let relative = entryComponents.dropFirst(scopeComponents.count)

        if scopeURL.pathExtension == "app" {
            return isEmbeddedAppTail(relative)
        }
        guard let first = relative.first else { return false }
        if first.hasSuffix(".app") {
            return isEmbeddedAppTail(relative.dropFirst())
        }
        let secondSlice = relative.dropFirst()
        guard let second = secondSlice.first, second.hasSuffix(".app") else { return false }
        return isEmbeddedAppTail(secondSlice.dropFirst())
    }

    private static func isEmbeddedAppTail(_ tail: ArraySlice<String>) -> Bool {
        var remaining = tail
        while !remaining.isEmpty {
            if remaining.count >= 3,
               remaining[remaining.startIndex] == "Contents",
               remaining[remaining.index(remaining.startIndex, offsetBy: 1)] == "Applications",
               remaining[remaining.index(remaining.startIndex, offsetBy: 2)].hasSuffix(".app")
            {
                remaining = remaining.dropFirst(3)
            } else if remaining.count >= 4,
                      remaining[remaining.startIndex] == "Contents",
                      remaining[remaining.index(remaining.startIndex, offsetBy: 1)] == "Developer",
                      remaining[remaining.index(remaining.startIndex, offsetBy: 2)] == "Applications",
                      remaining[remaining.index(remaining.startIndex, offsetBy: 3)].hasSuffix(".app")
            {
                remaining = remaining.dropFirst(4)
            } else {
                return false
            }
        }
        return true
    }

    /// Out of the index *and* unknown to LaunchServices, so dropping a search scope isn't a delete.
    func isUninstalled(bundleID: String) -> Bool {
        !discoveredEntries.contains { $0.kind == .application && $0.bundleID == bundleID }
            && NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) == nil
    }

    /// Reports `.failed` whenever any scope or Settings pane read fails, so `<30 s` freshness
    /// only caches verified complete snapshots.
    nonisolated static func liveScan(
        scopes: [String], languages: [String], cache: BundleNameCache,
        paneCache: SettingsPaneScanner.Cache?
    ) -> ScanOutcome {
        scan(scopes: scopes, languages: languages, cache: cache, paneCache: paneCache)
    }

    nonisolated private static func scan(
        scopes: [String], languages: [String], cache: BundleNameCache,
        paneCache: SettingsPaneScanner.Cache?
    ) -> ScanOutcome {
        Signposts.interval("AppIndex.scan") {
            let scopeResult = SearchScopes.scanAppBundles(in: scopes)
            guard !scopeResult.hadReadFailure else { return .failed }
            var cache = cache
            var indexByBundleID: [String: Int] = [:]
            var paths = Set<String>()
            var result: [AppEntry] = []
            for url in scopeResult.urls {
                let path = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard paths.insert(path).inserted else { continue }
                let bundle = Bundle(url: url)
                let bundleID = bundle?.bundleIdentifier
                let fileName = EntryNaming.strippingAppExtension(url.lastPathComponent)
                // Finder's rule: LaunchServices ignores a display name the file name contradicts.
                let names = cache.names(
                    for: url, base: fileName, developmentRegion: bundle?.developmentLocalization)
                // Raw: a localized strings file can swap this array for a plain name.
                let alternates = bundle?.infoDictionary?["CFBundleAlternateNames"] as? [String] ?? []
                let declared = (bundle?.infoDictionary).flatMap(AppDisplayName.inInfo)
                var entry = AppEntry(
                    id: path, name: names.first ?? fileName, url: url, bundleID: bundleID,
                    kind: .application,
                    subtitle: AppDisplayName.named(bundle?.infoDictionary?["CFBundleShortVersionString"]),
                    alternateTitles: Array(names.dropFirst()) + alternates,
                    keywords: declared.map { [$0] } ?? [], iconStamp: FileIconStamp.value(for: url),
                    installedAt: try? url.resourceValues(forKeys: [.addedToDirectoryDateKey])
                        .addedToDirectoryDate)
                entry.addAlternateTitle(fileName)
                if let bundleID {
                    if let first = indexByBundleID[bundleID] {
                        entry.primaryInstallationID = result[first].id
                        result[first].primaryInstallationID = result[first].id
                    } else {
                        indexByBundleID[bundleID] = result.count
                    }
                }
                result.append(entry)
            }
            let byName = Dictionary(grouping: result.indices) { FuzzyMatch.normalized(result[$0].name) }
            for group in byName.values {
                let byVersion = Dictionary(grouping: group) { result[$0].subtitle ?? "" }
                for index in group {
                    guard group.count > 1 || result[index].primaryInstallationID != nil else {
                        result[index].subtitle = nil
                        continue
                    }
                    if result[index].subtitle == nil
                        || (byVersion[result[index].subtitle ?? ""]?.count ?? 0) > 1
                    {
                        let folder = SearchScopes.abbreviate(
                            result[index].url.deletingLastPathComponent().path)
                        result[index].subtitle = [result[index].subtitle, folder].compactMap { $0 }
                            .joined(separator: " · ")
                    }
                }
            }
            let apps = result.sorted {
                let byName = $0.name.localizedCaseInsensitiveCompare($1.name)
                if byName != .orderedSame { return byName == .orderedAscending }
                if $0.isPrimaryInstallation != $1.isPrimaryInstallation { return $0.isPrimaryInstallation }
                return $0.id < $1.id
            }
            // Settings panes are `.appex` bundles, which carry no Spotlight alternate names.
            let panesResult = SettingsPaneScanner.scan(languages: languages, cache: paneCache)
            guard panesResult.succeeded else { return .failed }
            // Named here, not at publish: romanizing a CJK index is ~50 ms of main-actor time.
            return .succeeded(
                entries: AppIndex.named(apps + panesResult.entries),
                nameCache: cache,
                paneCache: panesResult.cache,
                trustFreshness: true
            )
        }
    }

    nonisolated private static func named(_ entries: [AppEntry]) -> [AppEntry] {
        entries.map { entry in
            var entry = entry
            entry.buildSearchProfile()
            return entry
        }
    }

    private func publishEntries() {
        // Each slice arrives in its own display order; the slice order is the section order.
        let updated =
            Self.named(meetingEntries) + discoveredEntries
            + Self.named(
                extensionEntries + quicklinkEntries + appleShortcutEntries + snippetEntries
                    + Self.systemActionEntries + windowLayoutEntries + windowRoomEntries
                    + windowCommandEntries
                    + customWindowSizeEntries + customCommandEntries + quickActionEntries
                    + commandEntries)
        guard updated != searchEntries else { return }
        searchEntries = updated
        apps = updated.filter(\.isPrimaryInstallation)
        entriesRevision &+= 1
        refreshStats.publishes += 1
    }

    func matches(_ query: String, limit: Int = 200) -> [AppEntry] {
        let matched = searchResults(query, limit: limit).entries
        guard matched.contains(where: { !$0.isPrimaryInstallation }) else { return matched }
        let primary = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var seen = Set<String>()
        return matched.compactMap { entry in
            let representative = entry.primaryInstallationID.flatMap { primary[$0] } ?? entry
            return seen.insert(representative.id).inserted ? representative : nil
        }
    }

    /// Finds the entry matching an alias, if one exists.
    func entry(matchingAlias aliasCandidate: String) -> AppEntry? {
        guard let key = aliases.entryKey(forAlias: aliasCandidate) else { return nil }
        if let entry = searchEntries.first(where: { $0.preferenceKey == key }) {
            return entry
        }
        let ranked = matches(aliasCandidate, limit: 10)
        return ranked.first { entry in
            aliases.alias(for: entry.preferenceKey)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == aliasCandidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    /// Ranked matches lead so Return still opens the best one; a started category only appends.
    private func searchResults(_ query: String, limit: Int = 200) -> Results {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Results(entries: searchEntries) }
        return matchMemo.value(for: matchKey(q, limit: limit)) {
            memoStats.matchEvaluations += 1
            let category = LauncherOrder.CategoryQuery(q)
            if let kind = AppEntry.Kind.named(by: category) {
                return Results(entries: categoryListing(kind, query: category.name))
            }
            let ranked = rank(q, limit: limit)
            let listed = categoryRemainder(AppEntry.Kind.matching(by: category), excluding: ranked)
            return Results(entries: ranked + listed, matchCount: ranked.count)
        }
    }

    /// Slice order is section order, so filtering keeps sections and selection aligned.
    private func categoryListing(_ kind: AppEntry.Kind, query: String) -> [AppEntry] {
        let listed = searchEntries.filter {
            $0.kind == kind || FuzzyMatch.normalized($0.name) == query
        }
        return byUsage(listed, usage: ranking.snapshot())
    }

    private func categoryRemainder(
        _ kinds: Set<AppEntry.Kind>, excluding ranked: [AppEntry]
    ) -> [AppEntry] {
        guard !kinds.isEmpty else { return [] }
        let matched = Set(ranked.map(\.id))
        let listed = searchEntries.filter { kinds.contains($0.kind) && !matched.contains($0.id) }
        return byUsage(listed, usage: ranking.snapshot())
    }

    func orderedResults(
        query: String, visibility: VisibilityStore, favorites: FavoritesStore, hotKeys: HotKeyManager
    ) -> Results {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsSuggestions = settings?.launcherShowsSuggestions ?? true
        let usage = ranking.snapshot()
        let key = ResultsKey(
            match: matchKey(q, limit: 200), visibilityRevision: visibility.revision,
            favoritesRevision: favorites.revision, hotKeysRevision: hotKeys.revision,
            showsSuggestions: showsSuggestions, minute: Int(usage.now.timeIntervalSince1970 / 60))
        return resultsMemo.value(for: key) {
            memoStats.resultsEvaluations += 1
            // Filtering stays downstream of `matches` so that memo is never keyed on hidden state.
            let matched = searchResults(q)
            let visible = matched.entries.filter(visibility.isVisible)
            guard q.isEmpty else {
                let matchCount = matched.entries.prefix(matched.matchCount).count(where: visibility.isVisible)
                return Results(entries: visible, matchCount: matchCount)
            }
            let split = favorites.ordered(visible.filter(\.isPrimaryInstallation))
            let suggested =
                showsSuggestions ? suggestions(from: split.rest, usage: usage, hotKeys: hotKeys) : []
            let shown = Set((split.favorites + suggested).map(\.id))
            let rest = byUsage(visible.filter { !shown.contains($0.id) }, usage: usage)
            // Above Suggestions: a meeting is worth opening only until it ends.
            let meetings = rest.filter { $0.kind == .meeting }
            return Results(
                entries: split.favorites + meetings + suggested + rest.filter { $0.kind != .meeting },
                favoriteCount: split.favorites.count, meetingCount: meetings.count,
                suggestionCount: suggested.count)
        }
    }

    private var sensitivity: SearchSensitivity { settings?.rootSearchSensitivity ?? .default }

    private func matchKey(_ query: String, limit: Int) -> MatchKey {
        let ctx = contextProvider?()
        let contextKey = ctx.map { "\($0.frontmostBundleID ?? ""):\($0.hourBucket)" } ?? ""
        return MatchKey(
            query: query, limit: limit, entriesRevision: entriesRevision, rankingRevision: ranking.revision,
            aliasRevision: aliases.revision, learningRevision: learning?.revision ?? 0,
            contextKey: contextKey, sensitivity: sensitivity)
    }

    private struct PreparedLearningQuery {
        let snapshot: LearningScopeSnapshot
        let context: LearningContext?
        let now: Double
        let query: String
        let normalizedQuery: String
        let boostMatches: [SuffixQueryMatcher.Entry]
        let extraTermMatches: [SuffixQueryMatcher.Entry]

        init(snapshot: LearningScopeSnapshot, context: LearningContext?, query: String) {
            self.snapshot = snapshot
            self.context = context
            self.now = Date().timeIntervalSinceReferenceDate
            self.query = query
            let norm = SuffixQueryMatcher.normalize(query)
            self.normalizedQuery = norm
            if norm.isEmpty {
                self.boostMatches = []
                self.extraTermMatches = []
            } else {
                self.boostMatches = snapshot.queryMatcher.match(norm)
                self.extraTermMatches = snapshot.queryMatcher.match(norm, limit: 6)
            }
        }
    }

    private func rank(_ q: String, limit: Int) -> [AppEntry] {
        Signposts.interval("AppIndex.rank") {
            let usage = ranking.snapshot()
            let prepared = learning.map {
                PreparedLearningQuery(
                    snapshot: $0.snapshot(for: .launcher), context: contextProvider?(), query: q)
            }
            return LauncherOrder.ranked(
                searchEntries, query: LauncherOrder.Query(q), sensitivity: sensitivity, limit: limit,
                profile: \.search,
                signals: { self.signals(for: $0, usage: usage, prepared: prepared) })
        }
    }

    private func byUsage(_ entries: [AppEntry], usage: LauncherRankingStore.Snapshot) -> [AppEntry] {
        let prepared = learning.map {
            PreparedLearningQuery(
                snapshot: $0.snapshot(for: .launcher), context: contextProvider?(), query: "")
        }
        var ordered: [AppEntry] = []
        ordered.reserveCapacity(entries.count)
        var start = entries.startIndex
        while start < entries.endIndex {
            let kind = entries[start].kind
            let end = entries[start...].firstIndex { $0.kind != kind } ?? entries.endIndex
            if kind == .meeting {
                ordered.append(contentsOf: entries[start..<end])
            } else {
                ordered += LauncherOrder.byUsage(
                    Array(entries[start..<end]),
                    signals: { self.signals(for: $0, usage: usage, prepared: prepared) })
            }
            start = end
        }
        return ordered
    }

    func topPreferenceKeys(above selectedKey: String, for query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let matched = searchResults(q)
        guard let idx = matched.entries.firstIndex(where: { $0.preferenceKey == selectedKey }),
            idx > 0
        else { return [] }
        return Array(matched.entries.prefix(idx).prefix(2).map(\.preferenceKey))
    }

    /// Meetings keep their own card, AI is never pushed, and szcast opening itself goes nowhere.
    private func suggestions(
        from entries: [AppEntry], usage: LauncherRankingStore.Snapshot, hotKeys: HotKeyManager
    ) -> [AppEntry] {
        let eligible = entries.filter {
            $0.kind != .meeting
                && $0.id != CommandID.quickAI.rawValue
                && $0.id != CommandID.askAIAboutScreenArea.rawValue
                && !($0.bundleID?.hasPrefix(Self.ownBundlePrefix) ?? false)
        }
        let prepared = learning.map {
            PreparedLearningQuery(
                snapshot: $0.snapshot(for: .launcher), context: contextProvider?(), query: "")
        }
        return LauncherSuggestions.select(from: eligible, now: usage.now) { entry in
            // `hotKeyAction` is nil for an extension command, whose shortcut is keyed by entry ID.
            let action: HotKeyAction? =
                entry.kind == .extensionCommand ? .extensionCommand(entryID: entry.id) : entry.hotKeyAction
            return LauncherSuggestions.Traits(
                signals: signals(for: entry, usage: usage, prepared: prepared),
                installedAt: entry.installedAt,
                hasHotKey: action.flatMap(hotKeys.binding(for:)) != nil,
                priority: CommandCatalog.command(for: entry)?.suggestionPriority)
        }
    }

    private static let ownBundlePrefix = "com.sauravsz.szcast."

    private func signals(
        for entry: AppEntry,
        usage: LauncherRankingStore.Snapshot,
        prepared: PreparedLearningQuery? = nil
    ) -> LauncherOrder.Signals {
        var effectiveUsage = usage.usage(for: entry.preferenceKey)
        var adaptiveBoost = 0.0
        var hasLearnedQueryMatch = false
        if let prepared {
            let learningSnapshot = prepared.snapshot
            let now = prepared.now
            if let learned = learningSnapshot.items[entry.preferenceKey] {
                let learnedFrecency = 1.0 + learned.effectiveFrecency(at: now) * 100.0
                if learnedFrecency > effectiveUsage.frecency {
                    effectiveUsage = LauncherUsage(
                        frecency: learnedFrecency, searchTerms: effectiveUsage.searchTerms)
                }
            }
            let breakdown = AdaptiveRanker.boost(
                for: entry.preferenceKey, query: prepared.query, snapshot: learningSnapshot,
                context: prepared.context, now: now,
                normalizedQuery: prepared.normalizedQuery,
                precomputedMatches: prepared.boostMatches)
            adaptiveBoost = breakdown.total
            hasLearnedQueryMatch = breakdown.queryAffinity > 400
            if !prepared.extraTermMatches.isEmpty {
                let extraTerms = prepared.extraTermMatches
                    .filter { match in
                        learningSnapshot.queryPairs[match.query]?
                            .contains(where: { $0.itemKey == entry.preferenceKey }) == true
                    }
                    .map(\.query)
                if !extraTerms.isEmpty {
                    var combined = effectiveUsage.searchTerms
                    for t in extraTerms where !combined.contains(t) { combined.append(t) }
                    effectiveUsage = LauncherUsage(frecency: effectiveUsage.frecency, searchTerms: combined)
                }
            }
        }
        return LauncherOrder.Signals(
            alias: aliases.alias(for: entry.preferenceKey).map { SearchText($0, transliterated: false) },
            usage: effectiveUsage,
            priority: entry.kind.descriptor.rankPriority, title: entry.name,
            boostedTerms: CommandCatalog.command(for: entry)?.boostedTerms ?? [],
            acceptsArguments: entry.acceptsArguments,
            adaptiveBoost: adaptiveBoost,
            hasLearnedQueryMatch: hasLearnedQueryMatch)
    }
}
