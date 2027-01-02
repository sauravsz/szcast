import AppKit
import Observation
import Synchronization

@main
@MainActor
struct LauncherRefreshTest {
    private static var failures = 0

    static func main() {
        Task {
            do {
                try await runTests()
                exit(failures == 0 ? 0 : 1)
            } catch {
                print("FAIL: \(error)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    private static func check(_ name: String, _ condition: Bool) {
        if !condition {
            failures += 1
            print("FAIL: \(name)")
        }
    }

    private static func makeAppEntry(
        path: String,
        name: String,
        bundleID: String,
        primaryInstallationID: String? = nil
    ) -> AppEntry {
        var entry = AppEntry(
            id: path,
            name: name,
            url: URL(fileURLWithPath: path),
            bundleID: bundleID,
            kind: .application,
            primaryInstallationID: primaryInstallationID
        )
        entry.buildSearchProfile()
        return entry
    }

    private static func makePaneEntry(path: String, name: String, bundleID: String) -> AppEntry {
        var entry = AppEntry(
            id: path,
            name: name,
            url: URL(fileURLWithPath: path),
            bundleID: bundleID,
            kind: .systemSettings
        )
        entry.buildSearchProfile()
        return entry
    }

    private static func makeHarness(
        root: URL,
        initialScopes: [String] = [],
        clock: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        languagesProvider: @escaping @MainActor () -> [String] = { ["en"] },
        scanner: @escaping @Sendable (
            [String], [String], BundleNameCache, SettingsPaneScanner.Cache?
        ) async -> AppIndex.ScanOutcome
    ) -> (
        index: AppIndex,
        settings: AppSettings,
        visibility: VisibilityStore,
        favorites: FavoritesStore,
        hotKeys: HotKeyManager,
        cleanup: () -> Void
    ) {
        let domain = "szcast.launcher-refresh-test.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        let aliases = AliasStore(defaults: defaults)
        let visibility = VisibilityStore(defaults: defaults)
        let favorites = FavoritesStore(defaults: defaults)
        let hotKeys = HotKeyManager()
        let ranking = LauncherRankingStore(fileURL: root.appendingPathComponent("ranking-\(UUID()).json"))
        let settings = AppSettings()
        settings.searchScopes = initialScopes
        let index = AppIndex(
            ranking: ranking,
            aliases: aliases,
            clock: clock,
            languagesProvider: languagesProvider,
            scanner: scanner
        )
        index.start(settings: settings)
        return (index, settings, visibility, favorites, hotKeys, {
            defaults.removePersistentDomain(forName: domain)
        })
    }

    private static func runTests() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-launcher-refresh-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        await testFreshnessTTLAndExplicitBypass(root)
        await testFailedAndUntrustedScansDoNotMarkFresh(root)
        await testCoalescingStaleDiscardAndImmediateScopeHiding(root)
        await testUnchangedCompletionAndPrimaryPruning(root)
        testLiveScanDistinguishesFailureFromEmpty(root)

        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    }

    private static func testFreshnessTTLAndExplicitBypass(_ root: URL) async {
        let t0 = ContinuousClock.now
        var fakeNow = t0
        let appA = makeAppEntry(path: "/Applications/Alpha.app", name: "Alpha", bundleID: "com.example.alpha")
        let scanCount = Mutex(0)

        let harness = makeHarness(
            root: root,
            initialScopes: ["/Applications"],
            clock: { fakeNow },
            languagesProvider: { ["en"] },
            scanner: { _, _, cache, _ in
                scanCount.withLock { $0 += 1 }
                return .succeeded(
                    entries: [appA],
                    nameCache: cache,
                    paneCache: SettingsPaneScanner.Cache(tag: "trusted"),
                    trustFreshness: true
                )
            }
        )
        defer { harness.cleanup() }
        let index = harness.index

        var onScanCount = 0
        index.onScan = { onScanCount += 1 }

        await index.requestRefresh(reason: .explicit)
        check("initial explicit scan runs once", scanCount.withLock { $0 } == 1)
        check("initial scan sets refreshStats.scanStarts", index.refreshStats.scanStarts == 1)
        check("initial scan notifies onScan", onScanCount == 1 && index.refreshStats.onScanCallbacks == 1)

        // 100 reopen requests spanning +1s..+29s must reuse the snapshot with zero new scan starts.
        for i in 0..<100 {
            let offsetSeconds = 1 + (i % 29)
            fakeNow = t0 + .seconds(offsetSeconds)
            await index.requestRefresh(reason: .reopen)
        }
        check(
            "100 reopens within <30s trigger zero additional scans",
            scanCount.withLock { $0 } == 1 && index.refreshStats.scanStarts == 1)
        check(
            "100 reopens within <30s record 100 freshness skips",
            index.refreshStats.freshnessSkips == 100)
        check(
            "freshness-skipped reopens do not emit redundant onScan callbacks",
            onScanCount == 1 && index.refreshStats.onScanCallbacks == 1)

        // At +30s exact boundary, reopen must rescan once.
        fakeNow = t0 + .seconds(30)
        await index.requestRefresh(reason: .reopen)
        check(
            "reopen at +30s triggers exactly one rescan",
            scanCount.withLock { $0 } == 2 && index.refreshStats.scanStarts == 2)
        check(
            "rescan at +30s fires onScan even when entries are unchanged",
            onScanCount == 2 && index.refreshStats.onScanCallbacks == 2)

        // Explicit, scopes, languages, and install all bypass the <30s freshness window.
        fakeNow = t0 + .seconds(31)
        await index.refresh()
        check("refresh() / .explicit bypasses freshness", index.refreshStats.scanStarts == 3)

        fakeNow = t0 + .seconds(32)
        await index.requestRefresh(reason: .scopes)
        check(".scopes bypasses freshness", index.refreshStats.scanStarts == 4)

        fakeNow = t0 + .seconds(33)
        await index.requestRefresh(reason: .languages)
        check(".languages bypasses freshness", index.refreshStats.scanStarts == 5)

        fakeNow = t0 + .seconds(34)
        await index.requestRefresh(reason: .install)
        check(".install bypasses freshness", index.refreshStats.scanStarts == 6)
        check(
            "explicit invalidations did not increment freshnessSkips",
            index.refreshStats.freshnessSkips == 100)
    }

    private static func testFailedAndUntrustedScansDoNotMarkFresh(_ root: URL) async {
        let t0 = ContinuousClock.now
        var fakeNow = t0
        let appA = makeAppEntry(path: "/Applications/Alpha.app", name: "Alpha", bundleID: "com.example.alpha")
        let nextOutcome = Mutex<AppIndex.ScanOutcome>(.failed)

        let harness = makeHarness(
            root: root,
            initialScopes: ["/Applications"],
            clock: { fakeNow },
            languagesProvider: { ["en"] },
            scanner: { _, _, _, _ in nextOutcome.withLock { $0 } }
        )
        defer { harness.cleanup() }
        let index = harness.index

        var onScanCount = 0
        index.onScan = { onScanCount += 1 }

        // Initial failed scan must not mark fresh; immediate reopen retries.
        await index.requestRefresh(reason: .explicit)
        check("initial failed scan records scanStart", index.refreshStats.scanStarts == 1)
        check("failed scan does not fire onScan", onScanCount == 0 && index.refreshStats.onScanCallbacks == 0)

        fakeNow = t0 + .seconds(1)
        nextOutcome.withLock {
            $0 = .succeeded(
                entries: [appA],
                nameCache: BundleNameCache(),
                paneCache: nil,
                trustFreshness: true
            )
        }
        await index.requestRefresh(reason: .reopen)
        check("reopen immediately retries after failed scan", index.refreshStats.scanStarts == 2)
        check("successful retry populates entries and fires onScan", index.apps == [appA] && onScanCount == 1)

        // Failed explicit scan preserves existing entries and clears freshness so next reopen retries.
        fakeNow = t0 + .seconds(2)
        nextOutcome.withLock { $0 = .failed }
        await index.requestRefresh(reason: .install)
        check("failed scan preserves prior discovered entries", index.apps == [appA])
        check("failed scan does not increment onScan", onScanCount == 1)

        fakeNow = t0 + .seconds(3)
        nextOutcome.withLock {
            $0 = .succeeded(
                entries: [appA],
                nameCache: BundleNameCache(),
                paneCache: nil,
                trustFreshness: false
            )
        }
        await index.requestRefresh(reason: .reopen)
        check("reopen immediately retries after failed explicit scan", index.refreshStats.scanStarts == 4)
        check("successful retry fires onScan", onScanCount == 2)

        // Untrusted scan (trustFreshness: false) must not mark fresh for <30s skip.
        fakeNow = t0 + .seconds(4)
        await index.requestRefresh(reason: .reopen)
        check(
            "trustFreshness=false prevents <30s freshness skip on next reopen",
            index.refreshStats.scanStarts == 5 && index.refreshStats.freshnessSkips == 0)
    }

    private static func testCoalescingStaleDiscardAndImmediateScopeHiding(_ root: URL) async {
        let scopeA = "/Applications/ScopeA"
        let scopeB = "/Applications/ScopeB"
        let appScopeC = "/Custom/Standalone.app"
        let hostScopeD = "/Custom/Host.app"

        let appA = makeAppEntry(path: "\(scopeA)/Alpha.app", name: "Alpha", bundleID: "com.example.alpha")
        let depth1AppB = makeAppEntry(path: "\(scopeB)/Tools/Beta.app", name: "Beta", bundleID: "com.example.beta")
        let depth2Out = makeAppEntry(path: "\(scopeA)/Sub1/Sub2/TooDeep.app", name: "TooDeep", bundleID: "com.example.deep")
        let standaloneC = makeAppEntry(path: appScopeC, name: "Standalone", bundleID: "com.example.standalone")
        let embeddedD = makeAppEntry(
            path: "\(hostScopeD)/Contents/Developer/Applications/Simulator.app",
            name: "Simulator",
            bundleID: "com.example.simulator"
        )
        let embeddedInA = makeAppEntry(
            path: "\(scopeA)/Suite.app/Contents/Applications/Helper.app",
            name: "Helper",
            bundleID: "com.example.helper"
        )
        let paneEntry = makePaneEntry(
            path: "/System/Library/ExtensionKit/Extensions/Battery.appex",
            name: "Battery",
            bundleID: "com.apple.Battery-Settings.extension"
        )
        let staleEntry = makeAppEntry(
            path: "\(scopeA)/StaleGhost.app",
            name: "StaleGhost",
            bundleID: "com.example.ghost"
        )

        var currentLanguages = ["en"]
        let gate = BlockedScanController()
        let initialEntries = [appA, depth1AppB, depth2Out, standaloneC, embeddedD, embeddedInA, paneEntry]

        let harness = makeHarness(
            root: root,
            initialScopes: [scopeA, scopeB, appScopeC, hostScopeD, "\(scopeA)/Sub1"],
            languagesProvider: { currentLanguages },
            scanner: { scopes, languages, cache, paneCache in
                await gate.perform(
                    scopes: scopes,
                    languages: languages,
                    cache: cache,
                    paneCache: paneCache
                )
            }
        )
        defer { harness.cleanup() }
        let index = harness.index
        let settings = harness.settings

        // Seed initial state cleanly.
        let seedTask = Task { await index.requestRefresh(reason: .explicit) }
        await gate.waitForStart(count: 1)
        await gate.resumeScan(
            index: 0,
            outcome: .succeeded(
                entries: initialEntries,
                nameCache: BundleNameCache(),
                paneCache: SettingsPaneScanner.Cache(tag: "baseline-pane"),
                trustFreshness: true
            )
        )
        await seedTask.value
        let publishesAfterSeed = index.refreshStats.publishes
        check("seed populated all 7 entries", index.apps.count == 7)

        // Start a blocked in-flight scan (scan #2).
        let inFlightTask = Task { await index.requestRefresh(reason: .explicit) }
        await gate.waitForStart(count: 2)

        // Remove scopeA, scopeA/Sub1, and appScopeC; keep scopeB and hostScopeD.
        settings.searchScopes = [scopeB, hostScopeD]
        await index.requestRefresh(reason: .scopes)

        // Immediate scope hiding must drop scopeA, embeddedInA, depth2Out, and standaloneC synchronously,
        // while keeping depth-1 scopeB, embedded hostScopeD, and systemSettings pane.
        let visibleIDs = Set(index.apps.map(\.id))
        check("immediate scope hiding drops direct dir-scope app", !visibleIDs.contains(appA.id))
        check("immediate scope hiding drops embedded app under removed dir scope", !visibleIDs.contains(embeddedInA.id))
        check("immediate scope hiding drops .app scope entry", !visibleIDs.contains(standaloneC.id))
        check("immediate scope hiding drops depth-2 app no longer covered", !visibleIDs.contains(depth2Out.id))
        check("immediate scope hiding preserves depth-1 dir-scope app", visibleIDs.contains(depth1AppB.id))
        check("immediate scope hiding preserves embedded app under .app scope", visibleIDs.contains(embeddedD.id))
        check("immediate scope hiding preserves System Settings panes", visibleIDs.contains(paneEntry.id))
        let orderedAfterPrune = index.orderedResults(
            query: "",
            visibility: harness.visibility,
            favorites: harness.favorites,
            hotKeys: harness.hotKeys
        )
        check(
            "orderedResults immediately excludes removed-scope apps",
            !orderedAfterPrune.entries.contains { $0.id == appA.id || $0.id == standaloneC.id })
        let publishesAfterImmediatePrune = index.refreshStats.publishes
        check("immediate scope prune increments publish count once", publishesAfterImmediatePrune == publishesAfterSeed + 1)

        // Fire 9 more scope/language mutations while scan #2 is still blocked (total 10 changes).
        for step in 0..<9 {
            if step.isMultiple(of: 2) {
                currentLanguages = step == 8 ? ["fr", "en"] : ["de", "en"]
                await index.requestRefresh(reason: .languages)
            } else {
                settings.searchScopes = step == 7 ? [scopeB] : [scopeB, hostScopeD]
                await index.requestRefresh(reason: .scopes)
            }
        }
        // Let any queued observeSearchScopes Task land while scan #2 is still blocked.
        await Task.yield()
        check(
            "10 mutations during blocked scan do not start a second scan prematurely",
            await gate.recordedCount == 2)

        // Unblock stale scan #2 with stale entries and a marker paneCache.
        let publishesBeforeResume = index.refreshStats.publishes
        await gate.resumeScan(
            index: 1,
            outcome: .succeeded(
                entries: [staleEntry, appA],
                nameCache: BundleNameCache(),
                paneCache: SettingsPaneScanner.Cache(tag: "stale-pane"),
                trustFreshness: true
            )
        )

        // Exactly 1 coalesced follow-up scan (#3) should start with the final scopes & languages.
        await gate.waitForStart(count: 3)
        check(
            "stale scan #2 never published StaleGhost",
            index.refreshStats.publishes == publishesBeforeResume
                && !index.apps.contains { $0.id == staleEntry.id })

        let followUpInput = await gate.input(at: 2)
        check("follow-up scan receives latest scopes", followUpInput?.scopes == [scopeB])
        check(
            "follow-up scan receives latest indexed languages",
            followUpInput?.languages == BundleLocalization.indexedLanguages(["fr", "en"]))
        check(
            "stale scan #2 did not overwrite paneCache",
            followUpInput?.paneCache?.tag == "baseline-pane")

        await gate.resumeScan(
            index: 2,
            outcome: .succeeded(
                entries: [depth1AppB, paneEntry],
                nameCache: BundleNameCache(),
                paneCache: SettingsPaneScanner.Cache(tag: "fresh-pane"),
                trustFreshness: true
            )
        )
        await inFlightTask.value

        check("10 mid-scan edits coalesce to 1 follow-up scan (total 3 scans)", index.refreshStats.scanStarts == 3)
        check("final apps match follow-up scan", Set(index.apps.map(\.id)) == [depth1AppB.id, paneEntry.id])
    }

    private static func testUnchangedCompletionAndPrimaryPruning(_ root: URL) async {
        let scope1 = "/Applications/Primary"
        let scope2 = "/Applications/Secondary"
        let bundleID = "com.example.multi"
        let copy1 = makeAppEntry(
            path: "\(scope1)/Multi.app",
            name: "Multi",
            bundleID: bundleID,
            primaryInstallationID: "\(scope1)/Multi.app"
        )
        let copy2 = makeAppEntry(
            path: "\(scope2)/Multi.app",
            name: "Multi",
            bundleID: bundleID,
            primaryInstallationID: "\(scope1)/Multi.app"
        )

        let gate = BlockedScanController()
        let harness = makeHarness(
            root: root,
            initialScopes: [scope1, scope2],
            scanner: { scopes, languages, cache, paneCache in
                await gate.perform(scopes: scopes, languages: languages, cache: cache, paneCache: paneCache)
            }
        )
        defer { harness.cleanup() }
        let index = harness.index

        var onScanCount = 0
        index.onScan = { onScanCount += 1 }

        // First scan sets [copy1, copy2].
        let t1 = Task { await index.requestRefresh(reason: .explicit) }
        await gate.waitForStart(count: 1)
        await gate.resumeScan(
            index: 0,
            outcome: .succeeded(entries: [copy1, copy2], nameCache: BundleNameCache(), paneCache: nil, trustFreshness: true)
        )
        await t1.value
        let publishesAfterFirst = index.refreshStats.publishes
        check("multi-copy seed exposes single primary in index.apps", index.apps.map(\.id) == [copy1.id])

        // Unchanged explicit scan must still fire onScan without publishing.
        let t2 = Task { await index.requestRefresh(reason: .explicit) }
        await gate.waitForStart(count: 2)
        await gate.resumeScan(
            index: 1,
            outcome: .succeeded(entries: [copy1, copy2], nameCache: BundleNameCache(), paneCache: nil, trustFreshness: true)
        )
        await t2.value
        check("unchanged scan does not republish", index.refreshStats.publishes == publishesAfterFirst)
        check("unchanged scan still invokes onScan", onScanCount == 2 && index.refreshStats.onScanCallbacks == 2)

        // Removing primary scope1 while scan is blocked synchronously promotes copy2 into index.apps.
        let t3 = Task { await index.requestRefresh(reason: .explicit) }
        await gate.waitForStart(count: 3)
        harness.settings.searchScopes = [scope2]
        await index.requestRefresh(reason: .scopes)
        await Task.yield()
        check(
            "removing primary installation scope immediately promotes surviving copy in index.apps",
            index.apps.map(\.id) == [copy2.id] && index.apps.first?.primaryInstallationID == nil)

        await gate.resumeScan(
            index: 2,
            outcome: .succeeded(entries: [copy1, copy2], nameCache: BundleNameCache(), paneCache: nil, trustFreshness: true)
        )
        await gate.waitForStart(count: 4)
        var finalCopy2 = copy2
        finalCopy2.primaryInstallationID = nil
        await gate.resumeScan(
            index: 3,
            outcome: .succeeded(entries: [finalCopy2], nameCache: BundleNameCache(), paneCache: nil, trustFreshness: true)
        )
        await t3.value
        check("final surviving copy stays primary", index.apps.map(\.id) == [copy2.id])
    }

    private static func testLiveScanDistinguishesFailureFromEmpty(_ root: URL) {
        let fm = FileManager.default
        let emptyDir = root.appendingPathComponent("LiveEmpty", isDirectory: true)
        let deniedDir = root.appendingPathComponent("LiveDenied", isDirectory: true)
        try? fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedDir.path)
            SettingsPaneScanner.nextSucceeded.withLock { $0 = true }
        }

        let emptyOutcome = AppIndex.liveScan(
            scopes: [emptyDir.path], languages: ["en"], cache: BundleNameCache(), paneCache: nil)
        if case .succeeded(let entries, _, _, let trustFreshness) = emptyOutcome {
            check("liveScan marks genuine empty scope as trusted for freshness", entries.isEmpty && trustFreshness)
        } else {
            check("liveScan marks genuine empty scope as trusted for freshness", false)
        }

        try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.path)
        let deniedOutcome = AppIndex.liveScan(
            scopes: [deniedDir.path], languages: ["en"], cache: BundleNameCache(), paneCache: nil)
        if case .failed = deniedOutcome {
            check("liveScan reports .failed when scope directory cannot be read", true)
        } else {
            check("liveScan reports .failed when scope directory cannot be read", false)
        }

        SettingsPaneScanner.nextSucceeded.withLock { $0 = false }
        let paneFailedOutcome = AppIndex.liveScan(
            scopes: [emptyDir.path], languages: ["en"], cache: BundleNameCache(), paneCache: nil)
        if case .failed = paneFailedOutcome {
            check("liveScan reports .failed when SettingsPaneScanner fails", true)
        } else {
            check("liveScan reports .failed when SettingsPaneScanner fails", false)
        }
    }
}

private actor BlockedScanController {
    struct RecordedInput: Sendable {
        let scopes: [String]
        let languages: [String]
        let cache: BundleNameCache
        let paneCache: SettingsPaneScanner.Cache?
    }

    private var inputs: [RecordedInput] = []
    private var continuations: [Int: CheckedContinuation<AppIndex.ScanOutcome, Never>] = [:]
    private var startWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var recordedCount: Int { inputs.count }

    func input(at index: Int) -> RecordedInput? {
        guard inputs.indices.contains(index) else { return nil }
        return inputs[index]
    }

    func perform(
        scopes: [String],
        languages: [String],
        cache: BundleNameCache,
        paneCache: SettingsPaneScanner.Cache?
    ) async -> AppIndex.ScanOutcome {
        let idx = inputs.count
        inputs.append(RecordedInput(scopes: scopes, languages: languages, cache: cache, paneCache: paneCache))
        let count = inputs.count
        var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in startWaiters {
            if waiter.target <= count {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        startWaiters = remaining

        return await withCheckedContinuation { continuation in
            continuations[idx] = continuation
        }
    }

    func waitForStart(count: Int) async {
        if inputs.count >= count { return }
        await withCheckedContinuation { continuation in
            startWaiters.append((count, continuation))
        }
    }

    func resumeScan(index: Int, outcome: AppIndex.ScanOutcome) {
        if let continuation = continuations.removeValue(forKey: index) {
            continuation.resume(returning: outcome)
        }
    }
}

// Minimal feature catalog stubs matching app-installation-test so AppIndex compiles standalone.
enum SettingsTab: Sendable { case ai }
enum ExtensionRefreshState: Hashable, Sendable { case idle }
enum EntryIcon: Hashable, Sendable {
    case file(stamp: Int)
    case symbol(String)
    case artwork(path: String, extent: CGFloat)
}
enum IconCache {
    static let appIconExtent: CGFloat = 0.83
    static func observeStyle() {}
    static func icon(for source: EntryIcon, fileURL: URL) -> NSImage { NSImage() }
}
enum CommandID: String, Sendable {
    case fixture
    case quickAI = "command:ai-chat"
    case askAIAboutScreenArea = "command:ask-ai-about-screen-area"
    var sfSymbol: String { "" }
    var hotKeyAction: HotKeyAction? { nil }
    var isQueryDriven: Bool { false }
    var suggestionPriority: Int? { nil }
    var boostedTerms: Set<String> { [] }
    var owner: SettingsTab? { nil }
}
enum CommandCatalog {
    static let all: [AppEntry] = []
    static func command(for entry: AppEntry) -> CommandID? { nil }
}
enum HotKeyAction: Hashable, Sendable {
    case togglePalette, dictation, dictationSecondary, dictationAddWord, dictationPasteLast, dictationCopyLast, command(CommandID)
    case app(bundleID: String), settingsPane(bundleID: String), quickAction(id: UUID)
    case customCommand(id: UUID), systemAction(id: SystemAction.ID), windowCommand(id: WindowCommand.ID)
    case customWindowSize(id: UUID), windowLayout(id: UUID), windowRoom(id: UUID), quicklink(id: UUID)
    case appleShortcut(id: UUID), snippet(id: UUID), extensionCommand(entryID: String)
    init?(entryID: String) { nil }
}
struct OtherEntry<Tag: Sendable>: Sendable {
    var id = UUID()
    var entryID: String { id.uuidString }
    var name = ""
    var iconSymbol: String?
    var iconPath: String?
    var isEnabled = true
    var showsInRootSearch = true
    var link = ""
    var arguments: [String] = []
    static var sfSymbol: String { "" }
    static func id(fromEntryID id: String) -> UUID? { nil }
    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool { lhs.name < rhs.name }
}
enum LayoutTag: Sendable {}
enum RoomTag: Sendable {}
enum SizeTag: Sendable {}
enum QuickActionTag: Sendable {}
enum CommandTag: Sendable {}
enum QuicklinkTag: Sendable {}
enum ShortcutTag: Sendable {}
typealias WindowLayout = OtherEntry<LayoutTag>
typealias Room = OtherEntry<RoomTag>
typealias CustomWindowSize = OtherEntry<SizeTag>
typealias CustomQuickAction = OtherEntry<QuickActionTag>
typealias CustomCommand = OtherEntry<CommandTag>
typealias Quicklink = OtherEntry<QuicklinkTag>
typealias AppleShortcut = OtherEntry<ShortcutTag>
struct SystemAction: Sendable {
    enum ID: String, Sendable { case fixture, cleanKeyboard }
    var id = ID.fixture
    var entryID = ""
    var name = ""
    var englishName = ""
    var sfSymbol = ""
}
enum SystemActionCatalog {
    static let all: [SystemAction] = []
    static func action(forEntryID id: String) -> SystemAction? { nil }
}
struct WindowCommand: Sendable {
    enum ID: String, Sendable { case fixture }
    var id = ID.fixture
    var entryID = ""
    var name = ""
    var englishName = ""
    var sfSymbol = ""
}
enum WindowCommandCatalog {
    static let all: [WindowCommand] = []
    static func command(forEntryID id: String) -> WindowCommand? { nil }
}
enum QuicklinkDestination {
    static func detect(_ link: String) -> Self? { nil }
    static func containsPlaceholder(_ link: String) -> Bool { false }
    var defaultSymbol: String { "" }
}
enum SnippetFaviconService {
    static func resolveIcon(for snippet: StoredSnippet.Snippet) -> EntryIcon? { nil }
}
struct StoredSnippet: Sendable {
    struct Snippet: Sendable {
        var isEnabled = true
        var name = ""
        var keyword: String?
        var folder: String?
        var text = ""
    }
    var snippet = Snippet()
    var entryID = ""
    var fileURL = URL(fileURLWithPath: "/")
    static let sfSymbol = ""
    static func id(fromEntryID id: String) -> UUID? { nil }
}
enum SettingsPaneScanner {
    struct Cache: Sendable, Equatable {
        var tag: String = ""
    }
    struct ScanResult: Sendable {
        let entries: [AppEntry]
        let cache: Cache?
        let succeeded: Bool
    }
    static let nextSucceeded = Mutex(true)
    static func scan(languages: [String], cache: Cache?) -> ScanResult {
        ScanResult(entries: [], cache: nil, succeeded: nextSucceeded.withLock { $0 })
    }
}
@MainActor
@Observable
final class AppSettings {
    var searchScopes: [String] = []
    var launcherShowsSuggestions = true
    var rootSearchSensitivity = SearchSensitivity.default
}
@MainActor
final class HotKeyManager {
    var revision = 0
    func binding(for action: HotKeyAction) -> Int? { nil }
}
