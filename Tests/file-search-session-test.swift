import Foundation

actor FileSearchProbe {
    private var active = 0
    private var calls: [String] = []
    private var maximumActive = 0
    private let pausedQuery: String?
    private var pauseEnabled: Bool
    private var pausedContinuation: CheckedContinuation<Void, Never>?

    init(pausing query: String? = nil) {
        pausedQuery = query
        pauseEnabled = query != nil
    }

    func search(query: String, filter: FileSearchFilter) async -> [FileSearchResult] {
        active += 1
        calls.append(filter == .all ? query : "\(query) [\(filter.title)]")
        maximumActive = max(maximumActive, active)
        if pauseEnabled, query == pausedQuery {
            await withCheckedContinuation { continuation in
                pausedContinuation = continuation
            }
        } else {
            try? await Task.sleep(for: .milliseconds(80))
        }
        active -= 1
        let home = URL(fileURLWithPath: "/Users/test")
        return [FileSearchResult(url: home.appending(path: query), isDirectory: false, homeDirectory: home)]
    }

    func snapshot() -> (calls: [String], maximumActive: Int) {
        (calls, maximumActive)
    }

    func waitUntilPaused() async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while pausedContinuation == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        guard pausedContinuation != nil else {
            pauseEnabled = false
            return false
        }
        return true
    }

    func resumePausedSearch() {
        pauseEnabled = false
        pausedContinuation?.resume()
        pausedContinuation = nil
    }
}

@main
@MainActor
struct FileSearchSessionTests {
    nonisolated(unsafe) static var failures = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        await coalescesQueuedQueries()
        await serializesRunningQueries()
        await changedQueryRetiresPreviousRows()
        await reopenWhileDrainingKeepsOneWorker()
        await cancellationPreventsPendingWork()
        await idleCancellationKeepsTheSessionUsable()
        await refreshRerunsThePublishedQuery()
        await accessChangeClearsVisibleAndCachedRows()
        await blankScreenOpensOnKeptRecents()
        await recentRefreshLeavesTheOpenListAlone()
        await blankQueryLoadsRecents()
        await exactRootWorksWithoutASnapshot()
        await filterChangeRerunsTheQuery()
        await staleCompletionsNeverSurfaceForWrongQueryOrFilter()
        await emptyToLateResultsTransition()
        await cancelAndReopenWithFilterIsolation()
        await rapid109TransitionsZeroStaleRows()

        print(failures == 0 ? "File search session tests passed" : "\(failures) tests failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func exactRootWorksWithoutASnapshot() async {
        let index = FileIndex()
        let policy = FileSearchPolicy(
            scopes: [], ignorePatterns: [], includesHiddenFiles: false,
            homeDirectory: URL(filePath: "/"))
        index.replace(with: nil, policy: policy)
        let session = FileSearchSession(index: index)
        session.search("/")
        await waitUntil { session.state == .ready }
        expect(session.results.map(\.id) == ["/"], "a root search publishes the folder without a snapshot")
    }

    static func coalescesQueuedQueries() async {
        let probe = FileSearchProbe(pausing: "a")
        let session = makeSession(probe: probe)
        session.search("a")
        guard await probe.waitUntilPaused() else { return expect(false, "the first query starts") }
        session.search("an")
        session.search("annual")
        await probe.resumePausedSearch()
        await waitUntil { session.state == .ready && session.results.first?.name == "annual" }

        let snapshot = await probe.snapshot()
        expect(snapshot.calls == ["a", "annual"], "keystrokes queued behind a search collapse")
    }

    static func serializesRunningQueries() async {
        let probe = FileSearchProbe(pausing: "first")
        let session = makeSession(probe: probe)
        session.search("first")
        let firstStarted = await probe.waitUntilPaused()
        expect(firstStarted, "the first query starts")
        guard firstStarted else { return }
        session.search("second")
        await probe.resumePausedSearch()
        await waitUntil { session.state == .ready && session.results.first?.name == "second" }

        let snapshot = await probe.snapshot()
        expect(snapshot.calls == ["first", "second"], "the superseding query still runs")
        expect(snapshot.maximumActive == 1, "searches never overlap")
    }

    static func changedQueryRetiresPreviousRows() async {
        let probe = FileSearchProbe(pausing: "second")
        let session = makeSession(probe: probe)
        session.search("first")
        await waitUntil { session.state == .ready }
        expect(session.results(for: " first ").first?.name == "first", "the field uses trimmed queries")
        expect(session.results(for: "second").isEmpty, "changed text rejects old rows before enqueue")
        session.search("second")
        expect(session.results.isEmpty, "Return cannot open the previous query's file")
        guard await probe.waitUntilPaused() else { return expect(false, "the second query starts") }
        expect(session.results(for: "second").isEmpty, "a pending query has no old hits")
        await probe.resumePausedSearch()
        await waitUntil { session.state == .ready }
        expect(session.results(for: "second").first?.name == "second", "the matching rows become available")
    }

    static func reopenWhileDrainingKeepsOneWorker() async {
        let probe = FileSearchProbe(pausing: "closing")
        let session = makeSession(probe: probe)
        session.search("closing")
        guard await probe.waitUntilPaused() else { return expect(false, "the closing query starts") }
        session.cancel()
        session.search("reopened")
        session.search("latest")
        await probe.resumePausedSearch()
        await waitUntil { session.state == .ready }
        let snapshot = await probe.snapshot()
        expect(snapshot.calls == ["closing", "latest"], "reopening coalesces pending requests")
        expect(snapshot.maximumActive == 1, "the old worker cannot overlap a reopened search")
        expect(session.results.first?.name == "latest", "only the reopened query publishes")
    }

    static func cancellationPreventsPendingWork() async {
        let probe = FileSearchProbe(pausing: "running")
        let session = makeSession(probe: probe)
        session.search("running")
        guard await probe.waitUntilPaused() else { return expect(false, "the query starts") }
        session.search("queued")
        session.cancel()
        await probe.resumePausedSearch()
        try? await Task.sleep(for: .milliseconds(60))

        let snapshot = await probe.snapshot()
        expect(snapshot.calls == ["running"], "cancelling drops the queued search")
        expect(session.state == .idle && session.results.isEmpty, "cancellation clears the session")
    }

    static func idleCancellationKeepsTheSessionUsable() async {
        let probe = FileSearchProbe()
        let session = makeSession(probe: probe)
        session.cancel()
        expect(session.state == .idle && session.results.isEmpty, "an idle cancel changes nothing")
        session.search("report")
        await waitUntil { session.state == .ready && session.results.first?.name == "report" }
        session.cancel()
        session.cancel()
        expect(session.state == .idle && session.results.isEmpty, "a repeated cancel stays idle")
        session.search("report")
        await waitUntil { session.state == .ready && session.results.first?.name == "report" }

        let snapshot = await probe.snapshot()
        expect(snapshot.calls == ["report", "report"], "a cancelled query runs again when retyped")
    }

    static func refreshRerunsThePublishedQuery() async {
        let probe = FileSearchProbe()
        let session = makeSession(probe: probe)
        session.refresh()
        session.search("report")
        await waitUntil { session.state == .ready }
        session.refresh()
        expect(!session.results(for: "report").isEmpty, "refreshing the same request keeps its rows")
        await waitUntil { session.state == .ready }
        try? await Task.sleep(for: .milliseconds(20))

        let snapshot = await probe.snapshot()
        expect(
            snapshot.calls == ["", "report", "report", ""],
            "an idle session prepares recents, and an open one re-asks its query and refreshes them")
    }

    static func accessChangeClearsVisibleAndCachedRows() async {
        actor RecentLog {
            var count = 0
            func next() -> [FileSearchResult] {
                count += 1
                let home = URL(fileURLWithPath: "/Users/test")
                return [
                    FileSearchResult(
                        url: home.appending(path: "recent \(count)"),
                        isDirectory: false, homeDirectory: home)
                ]
            }
        }
        let log = RecentLog()
        let session = FileSearchSession { _, _ in await log.next() }
        session.search("")
        await waitUntil { session.state == .ready }
        expect(!session.results.isEmpty, "initial recents populate results")
        let refresh = session.refresh(clearResults: true)
        expect(session.results.isEmpty, "clearResults immediately drops visible rows")
        session.cancel()
        session.search("")
        expect(session.results.isEmpty, "clearResults also drops cached recents")
        await waitUntil { session.state == .ready }
        await refresh.value
        expect(
            session.results.first?.name == "recent 2",
            "the post-clear recent search populates fresh rows")
    }

    static func blankScreenOpensOnKeptRecents() async {
        let probe = FileSearchProbe()
        let session = makeSession(probe: probe)
        session.refresh()
        try? await Task.sleep(for: .milliseconds(150))
        session.search("")
        expect(
            session.state == .ready && !session.results.isEmpty,
            "prepared recents show before any search returns")
        await waitUntil { session.state == .ready }
        session.cancel()
        session.search("")
        expect(!session.results.isEmpty, "recents survive the palette closing")
        session.search("report")
        expect(session.results.isEmpty, "typing retires the cached Recent rows immediately")
    }

    static func recentRefreshLeavesTheOpenListAlone() async {
        let probe = FileSearchProbe()
        let session = makeSession(probe: probe)
        session.search("report")
        await waitUntil { session.state == .ready }
        session.refreshRecent()
        try? await Task.sleep(for: .milliseconds(150))
        expect(session.results.first?.name == "report", "a Recent refresh leaves the open list alone")
        session.cancel()
        session.search("")
        expect(!session.results.isEmpty, "the next blank screen opens on the refreshed rows")
    }

    static func blankQueryLoadsRecents() async {
        let probe = FileSearchProbe()
        let session = makeSession(probe: probe)
        session.search("")
        await waitUntil { session.state == .ready }
        session.search("report")
        await waitUntil { session.state == .ready && session.results.first?.name == "report" }

        let snapshot = await probe.snapshot()
        expect(
            snapshot.calls == ["", "report"],
            "the blank screen is a request of its own, not the absence of one")
    }

    static func filterChangeRerunsTheQuery() async {
        let probe = FileSearchProbe()
        let session = makeSession(probe: probe)
        session.search("report")
        await waitUntil { session.state == .ready }
        expect(session.results(for: "report", filter: .images).isEmpty, "a new filter rejects old rows")
        session.search("report", filter: .images)
        expect(session.results.isEmpty, "narrowing retires unfiltered rows immediately")
        await waitUntil { session.state == .ready }
        expect(session.results(for: "report").isEmpty, "the launcher cannot borrow filtered rows")
        session.search("report", filter: .images)
        expect(!session.results(for: "report", filter: .images).isEmpty, "restoring keeps matching rows")
        try? await Task.sleep(for: .milliseconds(40))

        let snapshot = await probe.snapshot()
        expect(
            snapshot.calls == ["report", "report [Images]"],
            "narrowing the filter re-runs the same words, and re-stating it runs nothing")
    }

    nonisolated static func filterTag(_ filter: FileSearchFilter) -> String {
        switch filter {
        case .all: return "all"
        case .folders: return "folders"
        case .documents: return "documents"
        case .images: return "images"
        case .audio: return "audio"
        case .video: return "video"
        case .archives: return "archives"
        }
    }

    nonisolated static func taggedResult(query: String, filter: FileSearchFilter) -> FileSearchResult {
        let home = URL(fileURLWithPath: "/Users/test")
        let label = query.isEmpty ? "recent" : query
        let tag = filterTag(filter)
        return FileSearchResult(
            url: home.appending(path: "\(tag)--\(label)"),
            isDirectory: filter == .folders,
            homeDirectory: home)
    }

    static func staleCompletionsNeverSurfaceForWrongQueryOrFilter() async {
        let probe = FileSearchProbe(pausing: "ce")
        let session = makeSession(probe: probe)
        session.search("ce")
        guard await probe.waitUntilPaused() else { return expect(false, "ce query starts") }

        // While "ce" is still in flight, advance to "cedar" and verify "ce" never surfaces for "cedar".
        session.search("cedar")
        expect(session.results(for: "ce").isEmpty, "in-flight ce returns no rows after advancing to cedar")
        expect(session.results(for: "cedar").isEmpty, "pending cedar has no stale rows")

        await probe.resumePausedSearch()
        await waitUntil { session.state == .ready }
        expect(session.results(for: "cedar").first?.name == "cedar", "only cedar publishes after stale ce finishes")
        expect(session.results(for: "ce").isEmpty, "old ce query cannot read cedar rows")
        expect(session.results(for: "cedar", filter: .documents).isEmpty, "wrong filter cannot read all rows")

        // Backspace back to "ce" retires "cedar" immediately before new "ce" completes.
        session.search("ce")
        expect(session.results.isEmpty, "backspace immediately clears cedar rows")
        expect(session.results(for: "cedar").isEmpty, "backspace retires cedar from results(for:)")
        await waitUntil { session.state == .ready }
        expect(session.results(for: "ce").first?.name == "ce", "settled backspace query publishes ce")
    }

    static func emptyToLateResultsTransition() async {
        let probe = FileSearchProbe(pausing: "late-query")
        let session = FileSearchSession { query, filter in
            query == "no-match" ? [] : await probe.search(query: query, filter: filter)
        }

        // Start a search that returns no immediate hits while pending, then lands late.
        session.search("late-query")
        expect(session.results.isEmpty, "pending query starts with empty results")
        guard await probe.waitUntilPaused() else { return expect(false, "late-query starts") }
        expect(session.results(for: "late-query").isEmpty, "still empty before late completion")

        await probe.resumePausedSearch()
        await waitUntil { session.state == .ready }
        expect(
            session.results(for: "late-query").map(\.name) == ["late-query"],
            "late completion publishes matching row for active query")
        expect(
            session.results(for: "late-query", filter: .documents).isEmpty,
            "late completion stays isolated to requested filter")

        // A subsequent empty result set on the same session clears the previous rows cleanly.
        session.search("no-match")
        await waitUntil { session.state == .ready }
        expect(
            session.results.isEmpty && session.results(for: "no-match").isEmpty,
            "empty completion on same session clears previous rows")
    }

    static func cancelAndReopenWithFilterIsolation() async {
        let probe = FileSearchProbe(pausing: "cedar")
        let session = makeSession(probe: probe)
        session.search("cedar", filter: .documents)
        guard await probe.waitUntilPaused() else { return expect(false, "cedar documents query starts") }

        session.cancel()
        expect(session.state == .idle && session.results.isEmpty, "cancel clears state and results")
        expect(session.results(for: "cedar", filter: .documents).isEmpty, "cancelled query exposes no rows")

        session.search("ce", filter: .all)
        expect(session.results(for: "cedar", filter: .documents).isEmpty, "reopen keeps cancelled query empty")
        await probe.resumePausedSearch()
        await waitUntil { session.state == .ready }

        expect(session.results.first?.name == "ce", "reopened ce publishes cleanly after paused cedar drains")
        expect(session.results(for: "ce", filter: .all).first?.name == "ce", "matching query+filter succeeds")
        expect(session.results(for: "ce", filter: .images).isEmpty, "wrong filter returns zero rows")
        expect(session.results(for: "cedar", filter: .documents).isEmpty, "stale cedar never surfaces")
    }

    static func rapid109TransitionsZeroStaleRows() async {
        let queries = ["", "ce", "cedar", "ced", "ce", "alpha", "beta"]
        let filters: [FileSearchFilter] = [.all, .documents, .images, .folders]

        let session = FileSearchSession { query, filter in
            let delayMs = query == "cedar" ? 18 : (query == "ce" ? 6 : 10)
            try? await Task.sleep(for: .milliseconds(delayMs))
            return [taggedResult(query: query, filter: filter)]
        }

        var staleRows = 0
        for step in 0..<109 {
            let query = queries[step % queries.count]
            let filter = filters[(step / 3) % filters.count]
            let wrongQuery = queries[(step + 1) % queries.count]
            let wrongFilter = filters[(step / 3 + 1) % filters.count]

            if step % 17 == 16 {
                session.cancel()
                if !session.results.isEmpty || !session.results(for: query, filter: filter).isEmpty {
                    staleRows += 1
                }
                continue
            }

            session.search(query, filter: filter)
            let expectedTag = "\(filterTag(filter))--\(query.isEmpty ? "recent" : query)"

            // Wrong query or wrong filter must always surface zero rows.
            if wrongQuery != query, !session.results(for: wrongQuery, filter: filter).isEmpty {
                staleRows += 1
            }
            if wrongFilter != filter, !session.results(for: query, filter: wrongFilter).isEmpty {
                staleRows += 1
            }
            // Any rows surfaced for the active query+filter must carry its exact tag (or be empty while searching).
            let currentRows = session.results(for: query, filter: filter)
            if currentRows.contains(where: { $0.name != expectedTag }) {
                staleRows += 1
            }

            if step % 11 == 0 {
                try? await Task.sleep(for: .milliseconds(4))
            }
        }

        session.search("cedar", filter: .documents)
        await waitUntil { session.state == .ready }
        expect(staleRows == 0, "0 stale rows across 109 rapid query/filter/cancel/reopen transitions")
        expect(
            session.results(for: "cedar", filter: .documents).map(\.name) == ["documents--cedar"],
            "final settled search publishes exact matching query and filter")
        expect(session.results(for: "ce", filter: .all).isEmpty, "settled session rejects prior query")
        expect(session.results(for: "cedar", filter: .all).isEmpty, "settled session rejects prior filter")
    }

    static func makeSession(probe: FileSearchProbe) -> FileSearchSession {
        FileSearchSession { query, filter in
            await probe.search(query: query, filter: filter)
        }
    }

    static func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        expect(condition(), "the async operation completed before the timeout")
    }
}
