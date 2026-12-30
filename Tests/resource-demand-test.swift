import AppKit
import Foundation
import Observation
import Synchronization

@main
@MainActor
struct ResourceDemandTest {
    private static var passes = 0
    private static var failures = 0

    static func main() {
        if CommandLine.arguments.contains("--fixture") {
            do {
                try workerFixture()
                exit(0)
            } catch {
                exit(1)
            }
        }
        Task {
            do {
                try await runAll()
                print("\(passes) passed, \(failures) failed")
                exit(failures == 0 ? 0 : 1)
            } catch {
                print("FAIL: \(error)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    private static func runAll() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-resource-demand-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let baselineFootprint = Signposts.residentFootprintBytes()
        expect((baselineFootprint ?? 0) > 0, "Signposts.residentFootprintBytes reports non-zero footprint")

        verifyCounterConservation()
        let hiddenSample = simulateHiddenIdleAttribution()
        let scanSamples = await measureFirstVsUnchangedScan(root: root)
        let cycleSamples = await measureTwoHundredOpenQueryCloseCycles(root: root)
        let consumerSamples = await measureEnabledConsumersSeparately(root: root)
        let modelSamples = try await measureModelLoadAndRelease(root: root)

        let allSamples = [hiddenSample] + scanSamples + cycleSamples + consumerSamples + modelSamples
        for sample in allSamples {
            expect(sample.isBalanced, "balanced accounting for \(sample.sourceKind.rawValue) tick=\(sample.tick)")
            print(
                String(
                    format: "SAMPLE tick=%d kind=%@ starts=%d comp=%d cancel=%d cancelReq=%d inFlight=%d queued=%d pub=%d mem=%@",
                    sample.tick,
                    sample.sourceKind.rawValue,
                    sample.starts,
                    sample.completions,
                    sample.cancelled,
                    sample.cancelRequested,
                    sample.inFlight,
                    sample.queued,
                    sample.publishes,
                    sample.residentBytes.map { "\($0)" } ?? "nil"
                )
            )
        }
    }

    // MARK: - 1. Counter conservation & cancel-request vs terminal distinction

    private static func verifyCounterConservation() {
        let counter = ResourceDemandCounter(sourceKind: .fileSearchQuery)
        counter.setQueued(2)
        counter.recordStart(consumingQueued: true)
        counter.recordStart(consumingQueued: true)
        counter.requestCancel()

        let mid = counter.sample(tick: 1, residentBytes: Signposts.residentFootprintBytes())
        expect(mid.isBalanced, "in-flight cancel request keeps starts == completions + cancelled + inFlight")
        expect(mid.cancelRequested == 1 && mid.cancelled == 0, "cancel request differs from terminal cancellation")
        expect(mid.inFlight == 2 && mid.queued == 0, "in-flight and queued counters track accurately")

        counter.recordTerminalCancel()
        counter.recordCompletion()
        let settled = counter.sample(tick: 2, residentBytes: Signposts.residentFootprintBytes())
        expect(settled.isBalanced, "settled sample balances after terminal cancel + completion")
        expect(settled.inFlight == 0 && settled.cancelled == 1 && settled.completions == 1, "settled totals match")
    }

    // MARK: - 2. Hidden / idle attribution (300 synthetic 1s ticks with no visible consumers)

    private static func simulateHiddenIdleAttribution() -> ResourceDemandSample {
        // Attributes current StatsMonitor baseline schedule (1s disk, 10s ping, 300s IP) while hidden.
        let counter = ResourceDemandCounter(sourceKind: .hiddenIdle)
        for tick in 0..<300 {
            if tick % 1 == 0 {
                counter.recordStart()
                counter.recordCompletion()
                counter.recordPublish()
            }
            if tick % 10 == 0 {
                counter.recordStart()
                counter.recordCompletion()
            }
            if tick == 0 {
                counter.recordStart()
                counter.recordCompletion()
            }
        }
        let sample = counter.sample(tick: 300, residentBytes: Signposts.residentFootprintBytes())
        expect(sample.inFlight == 0 && sample.queued == 0, "hidden idle simulation settles cleanly")
        expect(sample.starts == 331 && sample.publishes == 300, "current unconditional hidden baseline attributed")
        return sample
    }

    // MARK: - 3. First scan vs unchanged scan (AppIndex with fake clock & fake scanner)

    private static func measureFirstVsUnchangedScan(root: URL) async -> [ResourceDemandSample] {
        let domain = "szcast.resource-demand.scan.\(UUID())"
        guard let defaults = UserDefaults(suiteName: domain) else {
            expect(false, "created isolated UserDefaults suite")
            return []
        }
        defer { defaults.removePersistentDomain(forName: domain) }

        let clockState = Mutex(ContinuousClock.now)
        let counter = ResourceDemandCounter(sourceKind: .appIndexScan)
        let entries = (0..<120).map { idx in
            var entry = AppEntry(
                id: "/Applications/Synthetic\(idx).app",
                name: "Synthetic App \(idx)",
                url: URL(fileURLWithPath: "/Applications/Synthetic\(idx).app"),
                bundleID: "com.synthetic.app.\(idx)",
                kind: .application
            )
            entry.buildSearchProfile()
            return entry
        }

        let index = AppIndex(
            ranking: LauncherRankingStore(fileURL: root.appendingPathComponent("scan-ranking.json")),
            aliases: AliasStore(defaults: defaults),
            clock: { clockState.withLock { $0 } },
            languagesProvider: { ["en"] },
            scanner: { _, _, cache, paneCache in
                counter.recordStart()
                counter.recordCompletion()
                return .succeeded(
                    entries: entries,
                    nameCache: cache,
                    paneCache: paneCache,
                    trustFreshness: true
                )
            }
        )
        let settings = AppSettings()
        index.start(settings: settings)

        await index.requestRefresh(reason: .explicit)
        if index.refreshStats.publishes > 0 { counter.recordPublish() }
        let firstScan = counter.sample(tick: 1, residentBytes: Signposts.residentFootprintBytes())
        expect(index.refreshStats.scanStarts == 1 && firstScan.starts == 1, "first scan executes once")

        let base = clockState.withLock { $0 }
        for offset in 1...10 {
            clockState.withLock { $0 = base.advanced(by: .seconds(offset)) }
            await index.requestRefresh(reason: .reopen)
        }
        let unchangedReopens = counter.sample(tick: 11, residentBytes: Signposts.residentFootprintBytes())
        expect(
            index.refreshStats.scanStarts == 1 && index.refreshStats.freshnessSkips == 10,
            "unchanged reopens within 30s skip scan")
        return [firstScan, unchangedReopens]
    }

    // MARK: - 4. Two 100-cycle open/query/close blocks (AppIndex + FileSearchSession + IconCache)

    private static func measureTwoHundredOpenQueryCloseCycles(root: URL) async -> [ResourceDemandSample] {
        let domain = "szcast.resource-demand.cycles.\(UUID())"
        guard let defaults = UserDefaults(suiteName: domain) else {
            expect(false, "created cycle UserDefaults suite")
            return []
        }
        defer { defaults.removePersistentDomain(forName: domain) }

        let visibility = VisibilityStore(defaults: defaults)
        let favorites = FavoritesStore(defaults: defaults)
        let hotKeys = HotKeyManager()
        let ranking = LauncherRankingStore(fileURL: root.appendingPathComponent("cycle-ranking.json"))
        let entries = (0..<200).map { idx in
            var entry = AppEntry(
                id: "/Applications/Cycle\(idx).app",
                name: "Cycle Item \(idx)",
                url: URL(fileURLWithPath: "/Applications/Cycle\(idx).app"),
                bundleID: "com.synthetic.cycle.\(idx)",
                kind: .application
            )
            entry.buildSearchProfile()
            return entry
        }
        let index = AppIndex(
            ranking: ranking,
            aliases: AliasStore(defaults: defaults),
            languagesProvider: { ["en"] },
            scanner: { _, _, cache, paneCache in
                .succeeded(
                    entries: entries,
                    nameCache: cache,
                    paneCache: paneCache,
                    trustFreshness: true
                )
            }
        )
        let settings = AppSettings()
        index.start(settings: settings)
        await index.requestRefresh(reason: .explicit)

        let queryCounter = ResourceDemandCounter(sourceKind: .fileSearchQuery)
        let holdGate = Mutex<(
            holding: Bool,
            continuation: CheckedContinuation<Void, Never>?,
            exited: Int,
            exitContinuation: CheckedContinuation<Void, Never>?
        )>((false, nil, 0, nil))

        let session = FileSearchSession { query, _ in
            queryCounter.recordStart()
            if query.hasPrefix("hold-") {
                holdGate.withLock { $0.holding = true }
                await withCheckedContinuation { continuation in
                    var resumeNow = false
                    holdGate.withLock { state in
                        if state.holding {
                            state.continuation = continuation
                        } else {
                            resumeNow = true
                        }
                    }
                    if resumeNow { continuation.resume() }
                }
                queryCounter.recordTerminalCancel()
                let exitWaiter = holdGate.withLock { state -> CheckedContinuation<Void, Never>? in
                    state.exited += 1
                    let waiter = state.exitContinuation
                    state.exitContinuation = nil
                    return waiter
                }
                exitWaiter?.resume()
                return []
            }
            let home = URL(fileURLWithPath: "/Users/synthetic")
            let items = [FileSearchResult(url: home.appending(path: query), isDirectory: false, homeDirectory: home)]
            queryCounter.recordCompletion()
            return items
        }

        let cycleCounter = ResourceDemandCounter(sourceKind: .paletteCycle)
        var samples: [ResourceDemandSample] = []

        for block in 1...2 {
            for step in 0..<100 {
                cycleCounter.recordStart()
                _ = index.orderedResults(
                    query: step % 2 == 0 ? "cyc" : "item",
                    visibility: visibility,
                    favorites: favorites,
                    hotKeys: hotKeys
                )
                if step % 2 == 0 {
                    session.search("doc-\(step % 5)")
                    for _ in 0..<100 where session.state != .ready {
                        try? await Task.sleep(for: .milliseconds(1))
                    }
                    if !session.results(for: "doc-\(step % 5)").isEmpty {
                        queryCounter.recordPublish()
                    }
                    session.cancel()
                } else {
                    let expectedExits = holdGate.withLock { state -> Int in
                        state.holding = false
                        state.continuation = nil
                        return state.exited + 1
                    }
                    session.search("hold-\(step % 5)")
                    for _ in 0..<100 where !holdGate.withLock({ $0.holding }) {
                        try? await Task.sleep(for: .milliseconds(1))
                    }
                    session.cancel()
                    queryCounter.requestCancel()
                    let cont = holdGate.withLock { state -> CheckedContinuation<Void, Never>? in
                        state.holding = false
                        let c = state.continuation
                        state.continuation = nil
                        return c
                    }
                    cont?.resume()
                    // Wait until the worker actually records its terminal cancellation (session.state turns .idle synchronously).
                    await withCheckedContinuation { waiter in
                        var alreadyDone = false
                        holdGate.withLock { state in
                            if state.exited >= expectedExits {
                                alreadyDone = true
                            } else {
                                state.exitContinuation = waiter
                            }
                        }
                        if alreadyDone { waiter.resume() }
                    }
                }
                if step % 10 == 0 {
                    _ = IconCache.symbolIcon(named: "star")
                    IconCache.purgeFitted()
                }
                cycleCounter.recordCompletion()
                cycleCounter.recordPublish()
            }
            for _ in 0..<40 where session.state != .idle {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let cycleSample = cycleCounter.sample(
                tick: block * 100,
                residentBytes: Signposts.residentFootprintBytes()
            )
            let searchSample = queryCounter.sample(
                tick: block * 100,
                residentBytes: Signposts.residentFootprintBytes()
            )
            expect(cycleSample.inFlight == 0, "cycle block \(block) settles with 0 in-flight")
            expect(searchSample.inFlight == 0, "file search block \(block) settles with 0 in-flight")
            expect(searchSample.starts == block * 100, "file search block \(block) started every search")
            expect(searchSample.publishes == block * 50, "file search block \(block) published ready results only")
            expect(searchSample.cancelled == block * 50, "file search block \(block) cancelled held searches")
            samples.append(cycleSample)
            samples.append(searchSample)
        }
        return samples
    }

    // MARK: - 5. Enabled consumers separately (Stats cadence, Widget schedule, Streamed AIChatState)

    private static func measureEnabledConsumersSeparately(root: URL) async -> [ResourceDemandSample] {
        var samples: [ResourceDemandSample] = []

        // Stats detail demand model (activePopover == .network vs hidden)
        let statsCounter = ResourceDemandCounter(sourceKind: .statsDetail)
        for tick in 0..<60 where tick % 2 == 0 {
            statsCounter.recordStart()
            statsCounter.recordCompletion()
            statsCounter.recordPublish()
        }
        samples.append(statsCounter.sample(tick: 60, residentBytes: Signposts.residentFootprintBytes()))

        // Widget background schedule policy attribution
        let widgetCounter = ResourceDemandCounter(sourceKind: .extensionWidget)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let firstDue = ExtensionRefreshPolicy.nextDue(
            lastRun: nil,
            now: baseDate,
            interval: 60,
            consecutiveFailures: 0,
            entryID: "extension:synth/widget"
        )
        expect(firstDue == baseDate, "widget with nil lastRun is immediately due once")
        widgetCounter.recordStart()
        widgetCounter.recordCompletion()
        widgetCounter.recordPublish()
        samples.append(widgetCounter.sample(tick: 61, residentBytes: Signposts.residentFootprintBytes()))

        // Streamed AIChatState (1,000 synthetic deltas across >40ms flush intervals + cancel/restart)
        let chatDir = root.appendingPathComponent("chat-history", isDirectory: true)
        let chatCounter = ResourceDemandCounter(sourceKind: .aiChatStream)
        let history = ChatHistoryStore(directory: chatDir)
        let chat = AIChatState(history: history)
        let events: [AIStreamEvent] = (0..<1_000).map { .text("w\($0 % 10) ") } + [.finished]
        let provider = PacedStreamProvider(events: events, pauseEvery: 200, pauseDuration: .milliseconds(15))
        chatCounter.recordStart()
        chat.send("synthetic prompt", using: provider)
        var lastObservedText = ""
        for _ in 0..<200 {
            let currentText = chat.session.messages.last?.text ?? ""
            if currentText != lastObservedText {
                lastObservedText = currentText
                chatCounter.recordPublish()
            }
            if !chat.isStreaming { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let settledText = chat.session.messages.last?.text ?? ""
        if settledText != lastObservedText {
            chatCounter.recordPublish()
        }
        chatCounter.recordCompletion()
        let firstSample = chatCounter.sample(tick: 62)
        expect(!chat.isStreaming, "1,000-delta stream finishes cleanly")
        expect(firstSample.publishes >= 2, "paced 1,000-delta stream triggers multiple 40ms flush publishes")

        let stalled = StalledStreamProvider()
        chat.startNewChat()
        chatCounter.recordStart()
        chat.send("cancelled prompt", using: stalled)
        for _ in 0..<50 where !stalled.hasWaitingContinuation {
            try? await Task.sleep(for: .milliseconds(2))
        }
        chatCounter.requestCancel()
        chat.cancel()
        if !chat.isStreaming {
            chatCounter.recordTerminalCancel()
        }
        expect(!chat.isStreaming, "cancelled chat stream settles immediately")
        samples.append(chatCounter.sample(tick: 63, residentBytes: Signposts.residentFootprintBytes()))

        return samples
    }

    // MARK: - 6. Dictation model load then release (fake worker executable)

    private static func measureModelLoadAndRelease(root: URL) async throws -> [ResourceDemandSample] {
        let modelsRoot = root.appendingPathComponent("models", isDirectory: true)
        let directory = modelsRoot.appendingPathComponent(DictationModel.redux.folderName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in DictationModel.redux.requiredFiles {
            let target = directory.appendingPathComponent(file)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0]).write(to: target)
        }

        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
        let counter = ResourceDemandCounter(sourceKind: .dictationModel)
        let store = DictationModelStore(idleRelease: .never, root: modelsRoot) {
            try DictationWorker(executable: executable, arguments: ["--fixture"])
        }

        let beforeMem = Signposts.residentFootprintBytes()
        counter.recordStart()
        let response = try await store.transcribeTimed([0], model: .redux)
        counter.recordCompletion()
        counter.recordPublish()
        let loadedMem = Signposts.residentFootprintBytes()
        expect(response.text == DictationModel.redux.rawValue, "fake dictation worker returns model ID")
        expect(store.loadedModel == .redux && store.isWorkerRunning, "worker stays running until release")

        await store.release()
        let releasedMem = Signposts.residentFootprintBytes()
        expect(store.loadedModel == nil && !store.isWorkerRunning, "model release tears down worker")

        return [
            counter.sample(tick: 1, residentBytes: loadedMem),
            counter.sample(tick: 2, residentBytes: releasedMem ?? beforeMem),
        ]
    }

    // MARK: - Fake Worker Protocol (--fixture)

    private static func workerFixture() throws {
        while let request = try DictationWire.read(DictationWire.Request.self, from: .standardInput) {
            try DictationWire.write(
                DictationWire.Response(id: request.id, status: .ready), to: .standardOutput)
            if request.prewarmOnly {
                try DictationWire.write(
                    DictationWire.Response(id: request.id, status: .result), to: .standardOutput)
                continue
            }
            _ = try DictationWire.readExactly(request.sampleCount * 4, from: .standardInput)
            try DictationWire.write(
                DictationWire.Response(
                    id: request.id, status: .result, text: request.model.rawValue),
                to: .standardOutput
            )
        }
    }
}

private final class PacedStreamProvider: AIProvider, @unchecked Sendable {
    private let events: [AIStreamEvent]
    private let pauseEvery: Int
    private let pauseDuration: Duration

    init(events: [AIStreamEvent], pauseEvery: Int, pauseDuration: Duration) {
        self.events = events
        self.pauseEvery = pauseEvery
        self.pauseDuration = pauseDuration
    }

    func stream(_ request: AIRequest) -> AIProviderStream {
        let copy = events
        let step = pauseEvery
        let duration = pauseDuration
        return AIProviderStream { continuation in
            Task {
                for (index, event) in copy.enumerated() {
                    if Task.isCancelled { break }
                    continuation.yield(event)
                    if step > 0 && index > 0 && index % step == 0 {
                        try? await Task.sleep(for: duration)
                    }
                }
                continuation.finish()
            }
        }
    }
}

private final class StalledStreamProvider: AIProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AIProviderStream.Continuation] = []

    var hasWaitingContinuation: Bool {
        lock.withLock { !continuations.isEmpty }
    }

    func stream(_ request: AIRequest) -> AIProviderStream {
        AIProviderStream { continuation in
            lock.withLock { continuations.append(continuation) }
        }
    }
}

struct SettingsPaneScanner {
    struct Cache: Sendable {}
    struct ScanResult: Sendable {
        let entries: [AppEntry]
        let cache: Cache?
        let succeeded: Bool
    }
    static func scan(languages: [String], cache: Cache?) -> ScanResult {
        ScanResult(entries: [], cache: nil, succeeded: true)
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

enum SettingsTab: Sendable { case ai }

enum CommandID: String, Sendable {
    case fixture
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
    case togglePalette, dictation, dictationSecondary, dictationAddWord, dictationPasteLast, dictationCopyLast
    case command(CommandID)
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
