import CryptoKit
import Foundation
import Observation

/// Synthetic component timings, not input-to-display latency. Run via Scripts/benchmark-latency.sh.
/// Launcher section covers the pure `Launcher/Model` layer (`LauncherOrder`, `EntryNaming`).
/// `AppIndex.matchMemo`, `AppIndex.orderedResults`, and bundle scanning are excluded.
@main
@MainActor
struct LatencyPerformance {
    private struct Command {
        let id: String
        let sources: EntryNaming.Sources
        let profile: SearchProfile
        let signals: LauncherOrder.Signals
    }

    private static let topics = [
        "Atlas", "Cedar", "Delta", "Echo", "Harbor", "Maple", "Quartz", "River", "Solace", "Violet"
    ]
    private static let queries = [
        "a", "at", "atlas", "ce", "cedar", "ma", "maple", "qu", "river", "violet"
    ]
    private static let backspaceChain = ["cedar", "ceda", "ced", "ce", "c"]
    private static let editor = "org.example.editor"
    private static let screen = ["QuartzBoard", "MapleDesk", "CedarLabs"]
    private static let transcript = "Please review river craft and atlas sync before the meeting"

    static func main() async throws {
        let launcherOnly = CommandLine.arguments.contains("--launcher-only")
        let fm = FileManager.default
        let root = URL(filePath: fm.currentDirectoryPath)
            .appending(path: "build/latency/\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        #if !PRE_RELIABILITY && !PHASE_ONE
        if CommandLine.arguments.contains("--compare-prefix") {
            print("stage,entries,n,median_ms,p95_ms,max_ms,total_hits")
            for size in [100, 1_000, 5_000] { await comparePrefix(size) }
            return
        }
        #endif
        print("# launcher_coverage=model-only (LauncherOrder.ranked + EntryNaming; AppIndex excluded)")
        print("stage,entries,n,median_ms,p95_ms,max_ms,total_hits")
        for size in [1_000, 5_000] { await launcher(size) }
        if launcherOnly { return }

        try await files(in: root, size: 100_000)
        DictationCommonEnglishLexicon.warmUp()
        for size in [1_000, 5_000] { try await vocabulary(in: root, size: size) }
        #if PHASE_ONE
        await measure("atlas.instant_recovery", 0) { _ in
            await DictationWordRepository.rankRecoveryCandidates(
                entries: [], for: editor, screenTerms: screen, transcript: transcript).count
        }
        #elseif !PRE_RELIABILITY
        let empty = DictationWordRepository(fileURL: root.appending(path: "empty.json"))
        await measure("atlas.instant_recovery", 0) { _ in
            await empty.rankedRecoveryCandidates(
                for: editor, screenTerms: screen, transcript: transcript, useRepository: false).count
        }
        #endif
    }

    private static func measure(
        _ name: String,
        _ size: Int,
        allowZeroHits: Bool = false,
        run: @MainActor (Int) async -> Int
    ) async {
        var samples: [Double] = []
        samples.reserveCapacity(100)
        var hits = 0
        for i in 0..<110 {
            let start = ContinuousClock.now
            let count = await run(i % queries.count)
            let elapsed = start.duration(to: .now).components
            if !allowZeroHits {
                precondition(count > 0, "\(name) returned no hits for fixture \(i)")
            }
            if i < 10 { continue }
            hits += count
            samples.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
        }
        if name == "launcher.rank" {
            for i in queries.indices {
                let times = stride(from: i, to: samples.count, by: queries.count)
                    .map { samples[$0] }
                    .sorted()
                let middle = times.count / 2
                let median = (times[middle - 1] + times[middle]) / 2
                print(
                    "# launcher \(size) query=\(queries[i]) n=\(times.count) "
                        + "median_ms=\(formatMs(median))")
            }
        }
        printSummaryRow(name, size: size, samples: samples, hits: hits)
    }

    private static func printSummaryRow(
        _ name: String, size: Int, samples: [Double], hits: Int
    ) {
        let sorted = samples.sorted()
        let count = sorted.count
        let median: Double = if count.isMultiple(of: 2) {
            (sorted[count / 2 - 1] + sorted[count / 2]) / 2
        } else {
            sorted[count / 2]
        }
        let p95Index = max(0, min(count - 1, Int(ceil(0.95 * Double(count))) - 1))
        let p95 = sorted[p95Index]
        let maxVal = sorted[count - 1]
        let formatted = [median, p95, maxVal].map(formatMs).joined(separator: ",")
        print("\(name),\(size),\(count),\(formatted),\(hits)")
    }

    private static func formatMs(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func makeLauncherItems(size: Int) -> [Command] {
        (0..<size).map { index -> Command in
            let title = "\(topics[index % topics.count]) Project \(index)"
            var sources = EntryNaming.Sources(name: title)
            sources.subtitle = index.isMultiple(of: 2) ? "Open workspace" : "Find documents"
            sources.keywords = ["research", "notes"]
            let signals = LauncherOrder.Signals(
                alias: nil,
                usage: LauncherUsage(frecency: Double(1 + index % 31), searchTerms: []),
                priority: index % 4,
                title: title)
            return Command(
                id: "cmd-\(index)",
                sources: sources,
                profile: EntryNaming.profile(for: sources),
                signals: signals)
        }
    }

    private static func launcher(_ size: Int) async {
        // Measure cold profile construction + first query separately before warm fixtures.
        let coldStart = ContinuousClock.now
        let coldItems = makeLauncherItems(size: size)
        let coldReady = ContinuousClock.now
        let coldCe = LauncherOrder.ranked(
            coldItems, query: .init("ce"), sensitivity: .default, limit: 200,
            profile: \.profile, signals: \.signals)
        let coldEnd = ContinuousClock.now
        let coldBuildMs = elapsedMs(from: coldStart, to: coldReady)
        let coldQueryMs = elapsedMs(from: coldReady, to: coldEnd)
        let coldTotalMs = elapsedMs(from: coldStart, to: coldEnd)
        print(
            "# launcher.cold_first entries=\(size) query=ce "
                + "profile_build_ms=\(formatMs(coldBuildMs)) "
                + "query_ms=\(formatMs(coldQueryMs)) "
                + "total_ms=\(formatMs(coldTotalMs)) hits=\(coldCe.count)")

        let items = coldItems
        #if !PRE_RELIABILITY && !PHASE_ONE
        verifyLauncherOracle(items: items, size: size)
        #endif

        func rank(_ query: String, limit: Int = 200) -> Int {
            LauncherOrder.ranked(
                items, query: .init(query), sensitivity: .default, limit: limit,
                profile: \.profile, signals: \.signals
            ).count
        }

        // Uninstrumented whole-stage measurements (no internal timers inside LauncherOrder.ranked).
        await measure("launcher.rank", size) { i in rank(queries[i]) }
        await measure("launcher.broad", size) { _ in rank("a") }
        await measure("launcher.specific", size) { _ in rank("atlas") }
        await measure("launcher.q_ce", size) { _ in rank("ce") }
        await measure("launcher.q_cedar", size) { _ in rank("cedar") }
        await measure("launcher.backspace_chain", size) { _ in
            var total = 0
            for step in backspaceChain { total += rank(step) }
            return total
        }
        for step in backspaceChain {
            await measure("launcher.backspace_\(step)", size) { _ in rank(step) }
        }
        await measure("launcher.limit_1", size) { _ in rank("ce", limit: 1) }
        await measure("launcher.limit_10", size) { _ in rank("ce", limit: 10) }
        await measure("launcher.limit_all", size) { _ in rank("ce", limit: size + 1) }

        let prefoldedCe = LauncherOrder.Query("ce")
        await measure("launcher.query_prebuilt_ce", size) { _ in
            LauncherOrder.ranked(
                items, query: prefoldedCe, sensitivity: .default, limit: 200,
                profile: \.profile, signals: \.signals
            ).count
        }
        await measure("launcher.unbuilt_profiles_ce", size) { _ in
            LauncherOrder.ranked(
                items, query: .init("ce"), sensitivity: .default, limit: 200,
                profile: { EntryNaming.profile(for: $0.sources) }, signals: \.signals
            ).count
        }

        #if !PRE_RELIABILITY && !PHASE_ONE
        let profiledLimit = 200
        let distinctTimedQueries = distinctQueries(queries + backspaceChain)
        verifyProfiledStageParity(
            items: items, size: size, queries: distinctTimedQueries, limit: profiledLimit)
        // Benchmark-only stage split via LauncherOrderReference (separate from uninstrumented timings).
        measureStages("launcher.stage.mixed", items: items, size: size, limit: profiledLimit) { i in
            queries[i % queries.count]
        }
        measureStages("launcher.stage.a", items: items, size: size, limit: profiledLimit) { _ in "a" }
        measureStages("launcher.stage.ce", items: items, size: size, limit: profiledLimit) { _ in "ce" }
        measureStages("launcher.stage.cedar", items: items, size: size, limit: profiledLimit) { _ in
            "cedar"
        }
        measureStages(
            "launcher.stage.backspace_c", items: items, size: size, limit: profiledLimit
        ) { _ in "c" }
        #endif
    }

    #if !PRE_RELIABILITY && !PHASE_ONE
    private static func comparePrefix(_ size: Int) async {
        let items = makeLauncherItems(size: size)
        let reverse = CommandLine.arguments.contains("--reverse")
        let ceMatches = LauncherOrderReference.ranked(
            items, rawQuery: "ce", sensitivity: .default, limit: size, profile: \.profile, signals: \.signals).count
        let workloads: [(String, [String], Int)] = [
            ("mixed", queries, 200), ("a", ["a"], 200), ("ce", ["ce"], 200), ("cedar", ["cedar"], 200),
            ("ce_1", ["ce"], 1), ("ce_10", ["ce"], 10), ("ce_all", ["ce"], size + 1),
            ("ce_half", ["ce"], ceMatches / 2), ("ce_near", ["ce"], ceMatches * 95 / 100)
        ]
        func rank(_ query: String, _ limit: Int, bounded: Bool) -> [Command] {
            LauncherOrder.ranked(
                items, query: .init(query), sensitivity: .default, limit: limit,
                useBoundedPrefix: bounded, profile: \.profile, signals: \.signals)
        }
        for (name, inputs, limit) in workloads {
            var selectedCount = 0
            for query in inputs {
                let expected = LauncherOrderReference.ranked(
                    items, rawQuery: query, sensitivity: .default, limit: limit,
                    profile: \.profile, signals: \.signals).map(\.id)
                precondition(rank(query, limit, bounded: false).map(\.id) == expected, "Full sort mismatch: \(query)")
                let selected = LauncherOrder.ranked(
                    items, query: .init(query), sensitivity: .default, limit: limit, useBoundedPrefix: true,
                    observeSelection: { count, bounded in
                        precondition(count > 0 && bounded == (limit < count), "Unexpected selection: \(query)")
                        if bounded { selectedCount += 1 }
                        let ratio = Double(limit) / Double(count)
                        print("# prefix.route n=\(size) q=\(query) matches=\(count) k=\(limit) ratio=\(ratio) heap=\(bounded)")
                    }, profile: \.profile, signals: \.signals)
                precondition(selected.map(\.id) == expected, "Prefix mismatch size=\(size) query=\(query) k=\(limit)")
            }
            let strategy = selectedCount == 0 ? "fallback" : (selectedCount == inputs.count ? "bounded" : "mixed")
            for bounded in [reverse, !reverse] {
                let method = bounded ? strategy : "full"
                await measure("prefix.\(method).\(name)", size) { i in
                    rank(inputs[i % inputs.count], limit, bounded: bounded).count
                }
            }
        }
        print("# prefix.parity entries=\(size) status=ok reverse=\(reverse)")
    }

    private static func distinctQueries(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        return raw.filter { seen.insert($0).inserted }
    }

    private static func verifyProfiledStageParity(
        items: [Command],
        size: Int,
        queries: [String],
        limit: Int
    ) {
        for query in queries {
            let profiled = LauncherOrderReference.rankedProfiled(
                items,
                rawQuery: query,
                sensitivity: .default,
                limit: limit,
                profile: \.profile,
                signals: \.signals
            ).items.map(\.id)
            let reference = LauncherOrderReference.ranked(
                items,
                rawQuery: query,
                sensitivity: .default,
                limit: limit,
                profile: \.profile,
                signals: \.signals
            ).map(\.id)
            let production = LauncherOrder.ranked(
                items,
                query: .init(query),
                sensitivity: .default,
                limit: limit,
                profile: \.profile,
                signals: \.signals
            ).map(\.id)
            precondition(
                profiled == reference && profiled == production,
                "Stage-split parity mismatch size=\(size) query='\(query)' limit=\(limit)")
        }
    }

    private static func verifyLauncherOracle(items: [Command], size: Int) {
        let checkQueries = ["", "   ", "zzzznomatch", "a", "ce", "cedar"]
        let checkLimits = [0, 1, 10, 200, size + 1]
        for query in checkQueries {
            for limit in checkLimits {
                let actual = LauncherOrder.ranked(
                    items, query: .init(query), sensitivity: .default, limit: limit,
                    profile: \.profile, signals: \.signals
                ).map(\.id)
                let expected = LauncherOrderReference.ranked(
                    items, rawQuery: query, sensitivity: .default, limit: limit,
                    profile: \.profile, signals: \.signals
                ).map(\.id)
                if actual != expected {
                    let shared = min(actual.count, expected.count)
                    let idx = (0..<shared).first { actual[$0] != expected[$0] }
                    let detail = idx.map {
                        "idx=\($0) expected=\(expected[$0]) actual=\(actual[$0])"
                    } ?? "len expected=\(expected.count) actual=\(actual.count)"
                    preconditionFailure(
                        "Launcher oracle mismatch size=\(size) query='\(query)' "
                            + "limit=\(limit) \(detail)")
                }
            }
        }
        let actualUsage = LauncherOrder.byUsage(items, signals: \.signals).map(\.id)
        let expectedUsage = LauncherOrderReference.byUsage(items, signals: \.signals).map(\.id)
        precondition(actualUsage == expectedUsage, "Launcher byUsage oracle mismatch size=\(size)")
        print("# launcher.parity entries=\(size) status=ok oracle=\(LauncherOrderReference.launcherOrderSourceSHA256.prefix(12))")
    }

    private static func measureStages(
        _ name: String,
        items: [Command],
        size: Int,
        limit: Int,
        queryForIteration: (Int) -> String
    ) {
        var prepSamples: [Double] = []
        var matchSamples: [Double] = []
        var floorSamples: [Double] = []
        var sortSamples: [Double] = []
        var mapSamples: [Double] = []
        var totalSamples: [Double] = []
        var hits = 0
        var matchedTotal = 0

        for i in 0..<110 {
            let result = LauncherOrderReference.rankedProfiled(
                items,
                rawQuery: queryForIteration(i),
                sensitivity: .default,
                limit: limit,
                profile: \.profile,
                signals: \.signals)
            if i < 10 { continue }
            hits += result.items.count
            matchedTotal += result.matchCount
            prepSamples.append(result.timings.preparationMs)
            matchSamples.append(result.timings.matchingMs)
            floorSamples.append(result.timings.floorMs)
            sortSamples.append(result.timings.sortMs)
            mapSamples.append(result.timings.mapMs)
            totalSamples.append(result.timings.totalMs)
        }

        printSummaryRow("\(name).preparation", size: size, samples: prepSamples, hits: hits)
        printSummaryRow("\(name).matching", size: size, samples: matchSamples, hits: hits)
        printSummaryRow("\(name).floor", size: size, samples: floorSamples, hits: hits)
        printSummaryRow("\(name).sort", size: size, samples: sortSamples, hits: hits)
        printSummaryRow("\(name).map", size: size, samples: mapSamples, hits: hits)
        printSummaryRow("\(name).sum", size: size, samples: totalSamples, hits: hits)

        let prepMed = medianOf(prepSamples)
        let matchMed = medianOf(matchSamples)
        let floorMed = medianOf(floorSamples)
        let sortMed = medianOf(sortSamples)
        let mapMed = medianOf(mapSamples)
        let denom = max(prepMed + matchMed + floorMed + sortMed + mapMed, 1e-9)
        let shares = [prepMed, matchMed, floorMed, sortMed, mapMed]
            .map { String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), ($0 / denom) * 100) }
        print(
            "# stage_share \(name) entries=\(size) matched_avg=\(matchedTotal / 100) "
                + "prep=\(shares[0]) match=\(shares[1]) floor=\(shares[2]) "
                + "sort=\(shares[3]) map=\(shares[4])")
    }

    private static func medianOf(_ samples: [Double]) -> Double {
        let sorted = samples.sorted()
        let count = sorted.count
        if count.isMultiple(of: 2) {
            return (sorted[count / 2 - 1] + sorted[count / 2]) / 2
        }
        return sorted[count / 2]
    }
    #endif

    private static func elapsedMs(
        from start: ContinuousClock.Instant, to end: ContinuousClock.Instant
    ) -> Double {
        let components = start.duration(to: end).components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }

    private static func files(in root: URL, size: Int) async throws {
        // One mapped snapshot, no crawl and no individual fixture files.
        let policy = FileSearchPolicy(
            scopes: [root.path], ignorePatterns: [], includesHiddenFiles: false, homeDirectory: root)
        var listing = FileIndexCrawler.Listing()
        for i in 0..<size {
            let name = "\(topics[i % topics.count])-report-\(i).pdf"
            listing.entries.append(.init(
                nameStart: UInt32(listing.names.count), nameLength: UInt16(name.utf8.count),
                isDirectory: false, prior: 1, mtime: UInt32(1_750_000_000 + i),
                child: FileIndexCrawler.none))
            listing.names.append(contentsOf: name.utf8)
        }
        let url = root.appending(path: "synthetic.bin")
        try FileIndexSnapshot.write(
            [listing], roots: [(root.path, 1)], eventID: 0, fingerprint: policy.fingerprint, to: url)
        guard let snapshot = FileIndexSnapshot(contentsOf: url) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let index = FileIndex()
        index.replace(with: snapshot, policy: policy)
        precondition(index.itemCount == size)
        let session = FileSearchSession(index: index)
        var stale = 0
        await measure("files.request_to_ready", size) { i in
            let query = queries[i]
            session.search(query)
            if !session.results.isEmpty { stale += 1 }
            while session.state == .searching {
                await withCheckedContinuation { continuation in
                    withObservationTracking { _ = session.state } onChange: { continuation.resume() }
                }
            }
            precondition(session.activeQuery == query && session.state == .ready)
            return session.results.count
        }
        print("# previous rows retained immediately after query change (excluding first request): \(stale)/109")
    }

    private static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Int64(info.phys_footprint)
    }

    private static func vocabulary(in root: URL, size: Int) async throws {
        let now = Date()
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        let words = (0..<size).map { index -> DictationWordEntry in
            let group = index / topics.count
            let suffix = String([alphabet[group / alphabet.count], alphabet[group % alphabet.count]])
            let term = topics[index % topics.count] + "Craft" + suffix
            return DictationWordEntry(
                id: term.lowercased(), canonical: term, sources: [.markdown], aliases: [],
                seenCount: 1 + index % 13, confirmationCount: 0, editLearnCount: 0,
                appBundleIDs: index.isMultiple(of: 7) ? [editor] : [],
                lastSeenAt: now.addingTimeInterval(-Double(index * 600)),
                isFocused: index.isMultiple(of: 31))
        }
        let file = root.appending(path: "atlas-\(size).json")
        try JSONEncoder().encode(words).write(to: file)
        let repo = DictationWordRepository(fileURL: file)
        precondition(
            repo.entries.count == size,
            "Expected \(size) fixture entries, loaded \(repo.entries.count)")
        #if !PRE_RELIABILITY
        let before = footprint()
        let coldStart = ContinuousClock.now
        #if PHASE_ONE
        let cold = await DictationWordRepository.rankRecoveryCandidates(
            entries: repo.entries, for: editor, screenTerms: screen, transcript: transcript)
        #else
        let cold = await repo.rankedRecoveryCandidates(
            for: editor, screenTerms: screen, transcript: transcript, now: now)
        #endif
        let coldTime = coldStart.duration(to: .now).components
        let delta = footprint() - before
        let coldMS = Double(coldTime.seconds) * 1_000 + Double(coldTime.attoseconds) / 1e15
        print(
            "# atlas first rank entries=\(size) ms=\(String(format: "%.3f", coldMS)) "
                + "footprint_delta_bytes=\(delta)")
        let hints = repo.relevantTerms(
            forTranscript: transcript, activeBundleID: editor, maxTerms: 28, now: now)
        let ordered = cold.map { [$0.canonical] + $0.aliases } + [hints]
        let encoded = try JSONEncoder().encode(ordered)
        let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        print("# atlas ordered candidates + hints entries=\(size) sha256=\(digest)")
        #if !PHASE_ONE
        let reference = repo.acousticRecoveryCandidates(
            for: editor, screenTerms: screen, transcript: transcript, now: now)
        precondition(
            cold.elementsEqual(
                reference, by: { $0.canonical == $1.canonical && $0.aliases == $1.aliases }))
        #endif
        #endif
        await measure("atlas.prompt", size) { _ in
            repo.relevantTerms(activeBundleID: editor, maxTerms: 28, now: now).count
        }
        await measure("atlas.transcript_hints", size) { _ in
            repo.relevantTerms(
                forTranscript: transcript, activeBundleID: editor, maxTerms: 28, now: now).count
        }
        // Hold the executor and data constant to isolate transcript matching from the actor hop.
        await measure("atlas.control_no_text", size) { _ in
            repo.acousticRecoveryCandidates(for: editor, screenTerms: screen).count
        }
        await measure("atlas.control_with_text", size) { _ in
            repo.acousticRecoveryCandidates(
                for: editor, screenTerms: screen, transcript: transcript).count
        }
        await measure("atlas.accurate_recovery", size) { _ in
            #if PRE_RELIABILITY
            repo.acousticRecoveryCandidates(for: editor, screenTerms: screen).count
            #elseif PHASE_ONE
            await DictationWordRepository.rankRecoveryCandidates(
                entries: repo.entries, for: editor, screenTerms: screen, transcript: transcript).count
            #else
            await repo.rankedRecoveryCandidates(
                for: editor, screenTerms: screen, transcript: transcript).count
            #endif
        }
    }
}
