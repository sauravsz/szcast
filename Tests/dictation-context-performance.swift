import Darwin
import Foundation
import Synchronization

// Scratch directory only; never touch real Application Support or workspace paths.
enum AppPaths {
    static let root: URL = {
        let base = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? NSTemporaryDirectory()
        let url = URL(filePath: base, directoryHint: .isDirectory)
            .appending(path: "szcast-context-perf-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        if let ptr = realpath(url.path, nil) {
            defer { free(ptr) }
            return URL(filePath: String(cString: ptr), directoryHint: .isDirectory)
        }
        return url
    }()

    static func applicationSupport() -> URL { root }
}

@main
@MainActor
struct DictationContextPerformance {
    typealias Policy = DictationSourcePolicy
    typealias Index = DictationContextIndex
    typealias Ranking = DictationContextRanking
    typealias Scanner = DictationSourceScanner
    typealias Candidate = (canonical: String, aliases: [String])

    enum PerfError: Error {
        case assertion(String)
        case defaultsUnavailable
    }

    private struct SeededRNG {
        private var state: UInt64

        init(seed: UInt64 = 0x535A_4358_0003_0601) {
            self.state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func nextInt(upperBound: Int) -> Int {
            guard upperBound > 0 else { return 0 }
            return Int(next() % UInt64(upperBound))
        }
    }

    private final class SeededClock: Sendable {
        private let epochSeconds: Mutex<TimeInterval>

        init(start: TimeInterval = 1_765_000_000) {
            self.epochSeconds = Mutex(start)
        }

        func now() -> Date {
            Date(timeIntervalSince1970: epochSeconds.withLock { $0 })
        }

        func advance(by seconds: TimeInterval) -> Date {
            epochSeconds.withLock { value in
                value += seconds
                return Date(timeIntervalSince1970: value)
            }
        }
    }

    private final class InMemoryScannerSource: Sendable {
        struct Document: Sendable {
            let descriptor: Policy.SourceDescriptor
            let body: Data
        }

        private let docs = Mutex<[Document]>([])

        init(_ initial: [Document]) {
            self.docs.withLock { $0 = initial }
        }

        func update(at index: Int, descriptor: Policy.SourceDescriptor, body: Data) {
            docs.withLock { list in
                guard list.indices.contains(index) else { return }
                list[index] = Document(descriptor: descriptor, body: body)
            }
        }

        func provider() -> Scanner.SourceProvider {
            Scanner.SourceProvider(
                enumerateRoot: { [self] _, _, pageSize, _, onPage in
                    let snapshot = docs.withLock { $0 }
                    var offset = 0
                    while offset < snapshot.count {
                        let end = min(snapshot.count, offset + max(1, pageSize))
                        let page = snapshot[offset..<end].map(\.descriptor)
                        try await onPage(Array(page), nil)
                        offset = end
                    }
                    return .completed
                },
                readDocument: { [self] descriptor, _, _, maxBytes in
                    let snapshot = docs.withLock { $0 }
                    guard let match = snapshot.first(where: {
                        $0.descriptor.relativeComponents == descriptor.relativeComponents
                    }) else {
                        return .unavailableOrRejected(descriptor)
                    }
                    if match.descriptor.relativeComponents.last?.lowercased().hasSuffix(".pdf") == true
                        || match.body.count > maxBytes {
                        return .exceedsLimit(verifiedDescriptor: match.descriptor)
                    }
                    return .content(match.body, verifiedDescriptor: match.descriptor)
                }
            )
        }
    }

    private static let sizes = [1_000, 5_000, 12_000, 12_001]
    private static let rootID = Policy.RootID(rawValue: "SyntheticPerfWorkspace")
    private static let recordingID = UUID(uuidString: "11111111-2222-3333-4444-555555555555") ?? UUID()
    private static let targetID = UUID(uuidString: "66666666-7777-8888-9999-AAAAAAAAAAAA") ?? UUID()
    private static let overflowTerm = "ZetaOverflowQuartz"
    private static let overflowQuery = "Please review zita overflow quartz today."
    private static let ambiguousQuery = "Please check cedar dusk tomorrow."

    static func main() async throws {
        defer { try? FileManager.default.removeItem(at: AppPaths.root) }

        let suite = "org.example.context-perf.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw PerfError.defaultsUnavailable }
        defaults.setVolatileDomain(["dictationEnabledVocabularyPacks": [String]()], forName: UserDefaults.argumentDomain)
        defer { defaults.removePersistentDomain(forName: suite) }

        DictationCommonEnglishLexicon.warmUp()

        let dictionary = try makeDictionaryStore(in: AppPaths.root, defaults: defaults)
        DictationAccuracyCases.run(using: dictionary)

        let baselineStoreDir = AppPaths.root.appending(path: "baseline-parity", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: baselineStoreDir, withIntermediateDirectories: true)
        try await verifyRankingParity(in: baselineStoreDir)

        print("size,stage,trial,n,p50_ms,p95_ms,max_ms,correct_count,reads,changes,bytes")

        var ttfaMs: Double = 0
        var lastBytes: UInt64 = 0

        for size in sizes {
            let sizeDir = AppPaths.root.appending(path: "size-\(size)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: sizeDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let metrics = try await runBenchmark(for: size, in: sizeDir, dictionary: dictionary)
            if size == sizes.first {
                ttfaMs = metrics.firstAnswerMs
            }
            lastBytes = metrics.dbBytes
        }

        try await runIncrementalityCheck(in: AppPaths.root)

        let footprint = currentFootprintBytes()
        let footprintStr = footprint > 0 ? String(footprint) : "pending"
        let cpu = cpuUsageMs()
        let userStr = cpu.map { formatDecimal($0.userMs) } ?? "pending"
        let sysStr = cpu.map { formatDecimal($0.sysMs) } ?? "pending"
        print(
            "# resource size=12001 db_bytes=\(lastBytes) ttfa_ms=\(formatDecimal(ttfaMs)) "
                + "phys_footprint_bytes=\(footprintStr) cpu_user_ms=\(userStr) cpu_sys_ms=\(sysStr)"
        )
        print(
            "# supported_formats extract=md,markdown,txt,text,rst,org,tex,bib "
                + "repo_opt_in=swift,py,ts,tsx,js,jsx,rs,go,java,kt,c,cpp,h,hpp,m,mm,sql,sh,zsh "
                + "metadata_only=pdf,doc,docx,xls,xlsx,ppt,pptx,rtf,pages,numbers,keynote,odt,ods,odp,"
                + "json,yaml,yml,toml,xml,plist,csv,tsv,ini,cfg,conf "
                + "rejected=sensitive,hidden,symlink,package,dataless,generated_index_map"
        )
    }

    private struct SizeSummary {
        let firstAnswerMs: Double
        let dbBytes: UInt64
    }

    private static func runBenchmark(
        for size: Int,
        in dir: URL,
        dictionary: DictationDictionaryStore
    ) async throws -> SizeSummary {
        let clock = SeededClock()
        let instant = clock.now()
        let root = Policy.ApprovedRoot(
            id: rootID,
            kind: .aiosWorkspace,
            rawPath: "/example/SyntheticPerfWorkspace",
            resolvedPath: "/example/SyntheticPerfWorkspace"
        )
        let environment = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 0x36, count: 32)),
            policyRevision: 1,
            roots: [root]
        )
        let settings = Policy.Settings()
        let dbURL = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let repoURL = dir.appending(path: "words-repo.json", directoryHint: .notDirectory)

        let terms = generateTerms(count: size)
        precondition(terms.count == size, "Expected exact \(size) distinct terms")
        let isOverflowSize = size == 12_001

        // Build repository entries preserving index order; index 12_000 stays outside the 12,000-entry cache.
        var wordEntries: [DictationWordEntry] = []
        wordEntries.reserveCapacity(size)
        for (idx, term) in terms.enumerated() {
            let aliases: [String] = term == "CedarDesk" ? ["Cedar Desk"] : []
            let seenCount = term == "CedarDesk" ? 4 : 2
            let confirmCount = term == "CedarDesk" ? 1 : 0
            let entryDate = idx == size - 1 ? instant.addingTimeInterval(-60) : instant
            wordEntries.append(
                DictationWordEntry(
                    id: term.lowercased(),
                    canonical: term,
                    sources: [.markdown],
                    aliases: aliases,
                    seenCount: seenCount,
                    confirmationCount: confirmCount,
                    editLearnCount: 0,
                    appBundleIDs: [],
                    lastSeenAt: entryDate,
                    isFocused: false
                )
            )
        }
        try JSONEncoder().encode(wordEntries).write(to: repoURL)

        let auroraDoc = makeDescriptor(
            components: ["AIOS — 1. Projects", "Aurora", "Plan.md"],
            fileNumber: 1,
            modifiedAt: instant
        )
        let borealisDoc = makeDescriptor(
            components: ["AIOS — 1. Projects", "Borealis", "Plan.md"],
            fileNumber: 2,
            modifiedAt: instant
        )
        let borealisContext = Policy.ActiveDocumentContext(
            documentURLString: root.rawPath + "/" + borealisDoc.relativeComponents.joined(separator: "/"),
            descriptor: borealisDoc
        )

        // Partition synthetic terms into <= 128 terms per document and <= 64 docs per page.
        var scanItems: [Index.ScanItem] = [
            Index.ScanItem(descriptor: auroraDoc, terms: [Index.Term("CedarDesk", weight: 8)]),
            Index.ScanItem(descriptor: borealisDoc, terms: [Index.Term("CedarDisk", weight: 4), Index.Term("Pharos", weight: 4)])
        ]
        let shardTerms = Array(terms.dropFirst(2))
        var shardOffset = 0
        var shardDocIdx = 0
        while shardOffset < shardTerms.count {
            let end = min(shardTerms.count, shardOffset + 128)
            let chunk = shardTerms[shardOffset..<end].map { Index.Term($0, weight: 2) }
            let doc = makeDescriptor(
                components: ["AIOS — 1. Projects", "Borealis", String(format: "Shard%03d.md", shardDocIdx)],
                fileNumber: UInt64(10 + shardDocIdx),
                modifiedAt: instant
            )
            scanItems.append(Index.ScanItem(descriptor: doc, terms: chunk))
            shardOffset = end
            shardDocIdx += 1
        }
        if isOverflowSize {
            precondition(shardDocIdx >= 94, "12,001 terms must span >= 94 docs, got \(shardDocIdx)")
        }

        let makeIndexConfig: @Sendable () -> Index.Configuration = {
            Index.Configuration(
                url: dbURL,
                environment: environment,
                settings: settings,
                extractionVersion: 1,
                phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) },
                clock: { clock.now() }
            )
        }

        // 1. OPEN (cold: create DB + enforceConsent + paged seed + snapshot + load repo; warm: reopen DB + consent + snapshot)
        let overallStart = ContinuousClock.now
        let coldOpenStart = ContinuousClock.now
        var index = Index(configuration: makeIndexConfig())
        try await index.enforceConsent(settings: settings, revision: 1, extractor: 1)
        var pageOffset = 0
        while pageOffset < scanItems.count {
            let pageEnd = min(scanItems.count, pageOffset + 64)
            let page = Array(scanItems[pageOffset..<pageEnd])
            _ = try await index.prepareScanPage(page.map(\.descriptor), scanID: 1)
            _ = try await index.commitExtractedPage(page, scanID: 1)
            pageOffset = pageEnd
        }
        let coldSnapshot = try await index.snapshot()
        var repo = DictationWordRepository(fileURL: repoURL, legacyURL: nil)
        let coldOpenMs = elapsedMs(since: coldOpenStart)

        let dbBytes = databaseFootprintBytes(at: dbURL)
        precondition(repo.entries.count == size, "Loaded repo entries mismatch: \(repo.entries.count) != \(size)")
        precondition(coldSnapshot.terms >= Int64(size), "Indexed terms mismatch: \(coldSnapshot.terms) < \(size)")
        printRow(
            size: size, stage: "open", trial: "cold", samples: [coldOpenMs],
            correctCount: 1, reads: 0, changes: scanItems.count, bytes: dbBytes
        )
        await index.close()

        var warmOpenTimes: [Double] = []
        for _ in 0..<5 {
            let t0 = ContinuousClock.now
            let reopened = Index(configuration: makeIndexConfig())
            try await reopened.enforceConsent(settings: settings, revision: 1, extractor: 1)
            let snap = try await reopened.snapshot()
            warmOpenTimes.append(elapsedMs(since: t0))
            precondition(snap.generation == coldSnapshot.generation, "Warm reopen preserved generation")
            await reopened.close()
        }
        printRow(
            size: size, stage: "open", trial: "warm", samples: warmOpenTimes,
            correctCount: warmOpenTimes.count, reads: 0, changes: 0, bytes: databaseFootprintBytes(at: dbURL)
        )

        // 2. PREWARM (cold: fresh repo prepareWords + index lookup; warm: incremental prewarm reuse + index lookup)
        index = Index(configuration: makeIndexConfig())
        repo = DictationWordRepository(fileURL: repoURL, legacyURL: nil)
        let coldPrewarmStart = ContinuousClock.now
        repo.prewarmRecoveryIndex()
        _ = await repo.rankedRecoveryCandidates(for: nil, screenTerms: [], transcript: "", maxCount: 1, now: instant)
        _ = try await index.lookup(["CedarDisk"], lane: .exact)
        let coldPrewarmMs = elapsedMs(since: coldPrewarmStart)
        printRow(
            size: size, stage: "prewarm", trial: "cold", samples: [coldPrewarmMs],
            correctCount: 1, reads: 1, changes: 0, bytes: databaseFootprintBytes(at: dbURL)
        )

        var warmPrewarmTimes: [Double] = []
        for step in 0..<10 {
            let probeContext = DictationScreenContext(
                appName: "Notes", bundleID: "com.example.notes", windowTitle: "Prewarm",
                documentURL: nil, selectedText: nil, surroundingText: nil, visibleScreenText: nil,
                terms: ["PrewarmMarker\(step)"], usedOCR: false
            )
            repo.ingestScreenContext(probeContext, now: clock.advance(by: 1))
            let t0 = ContinuousClock.now
            repo.prewarmRecoveryIndex()
            _ = await repo.rankedRecoveryCandidates(for: nil, screenTerms: [], transcript: "", maxCount: 1, now: clock.now())
            _ = try await index.lookup(["CedarDisk"], lane: .exact)
            warmPrewarmTimes.append(elapsedMs(since: t0))
        }
        repo.invalidatePendingWork()
        await repo.drainSnapshotWrites()
        // Reload clean repo so synthetic prewarm markers do not remain in entry list.
        repo = DictationWordRepository(fileURL: repoURL, legacyURL: nil)
        repo.prewarmRecoveryIndex()
        _ = await repo.rankedRecoveryCandidates(for: nil, screenTerms: [], transcript: "", maxCount: 1, now: instant)
        printRow(
            size: size, stage: "prewarm", trial: "warm", samples: warmPrewarmTimes,
            correctCount: warmPrewarmTimes.count, reads: warmPrewarmTimes.count, changes: 0,
            bytes: databaseFootprintBytes(at: dbURL)
        )

        // 3. LOOKUP (cold: fresh index shadowEvidence + fullText lookup; warm: 100 shadowEvidence calls)
        await index.close()
        index = Index(configuration: makeIndexConfig())
        let activeGen = try await index.snapshot().generation

        let cedarTokens = Ranking.tokens(from: "CedarDusk")
        let exactPhraseTokens = Ranking.tokens(from: "Cedar Disk")
        let phoneticTokens = Ranking.tokens(from: "Faros")
        let sampleTarget = isOverflowSize ? overflowTerm : terms[min(2, terms.count - 1)]
        let queryTokens4 = isOverflowSize ? Ranking.tokens(from: overflowQuery) : Ranking.tokens(from: sampleTarget)

        let lookupQueries: [(tokens: [String], expected: String)] = [
            (cedarTokens, "CedarDisk"),
            (exactPhraseTokens, "CedarDisk"),
            (phoneticTokens, "Pharos"),
            (queryTokens4, sampleTarget)
        ]

        let missingResult = try await index.shadowEvidence(
            for: nil, tokens: cedarTokens, request: makeRequest(generation: activeGen)
        )
        precondition(missingResult == nil, "Missing context must return nil evidence")

        var coldLookupHits = 0
        let coldLookupStart = ContinuousClock.now
        for q in lookupQueries {
            let ev = try await index.shadowEvidence(
                for: borealisContext, tokens: q.tokens, request: makeRequest(generation: activeGen)
            )
            if ev?.hits.contains(where: { $0.spelling == q.expected }) == true {
                coldLookupHits += 1
            }
        }
        let ftsHits = try await index.lookup(["CedarDisk"], lane: .fullText)
        let coldLookupMs = elapsedMs(since: coldLookupStart)
        precondition(coldLookupHits == lookupQueries.count && ftsHits == ["CedarDisk"], "Cold lookup parity failure")
        printRow(
            size: size, stage: "lookup", trial: "cold", samples: [coldLookupMs],
            correctCount: coldLookupHits + 1, reads: lookupQueries.count + 1, changes: 0,
            bytes: databaseFootprintBytes(at: dbURL)
        )

        for i in 0..<10 {
            let q = lookupQueries[i % lookupQueries.count]
            _ = try await index.shadowEvidence(
                for: borealisContext, tokens: q.tokens, request: makeRequest(generation: activeGen)
            )
        }
        var warmLookupTimes: [Double] = []
        var warmLookupHits = 0
        for i in 0..<100 {
            let q = lookupQueries[i % lookupQueries.count]
            let t0 = ContinuousClock.now
            let ev = try await index.shadowEvidence(
                for: borealisContext, tokens: q.tokens, request: makeRequest(generation: activeGen)
            )
            warmLookupTimes.append(elapsedMs(since: t0))
            if ev?.hits.contains(where: { $0.spelling == q.expected }) == true {
                warmLookupHits += 1
            }
        }
        precondition(warmLookupHits == 100, "Warm lookup parity failure: \(warmLookupHits)/100")
        printRow(
            size: size, stage: "lookup", trial: "warm", samples: warmLookupTimes,
            correctCount: warmLookupHits, reads: warmLookupTimes.count, changes: 0,
            bytes: databaseFootprintBytes(at: dbURL)
        )

        // 4. RANKING (DictationWordRepository.rankedRecoveryCandidates + DictationContextRanking.compare)
        let cedarEvidence = try await index.shadowEvidence(
            for: borealisContext, tokens: cedarTokens, request: makeRequest(generation: activeGen)
        )
        let query4Evidence = try await index.shadowEvidence(
            for: borealisContext, tokens: queryTokens4, request: makeRequest(generation: activeGen)
        )
        let entryMap = Dictionary(uniqueKeysWithValues: repo.entries.map { ($0.id, $0) })

        let rankingTranscript = isOverflowSize ? overflowQuery : ambiguousQuery
        let rankingTokens = isOverflowSize ? queryTokens4 : cedarTokens
        let rankingEvidence = isOverflowSize ? query4Evidence : cedarEvidence
        let expectedTop = isOverflowSize ? overflowTerm : "CedarDisk"

        let coldRankStart = ContinuousClock.now
        let coldCandidates = await repo.rankedRecoveryCandidates(
            for: nil, screenTerms: [], transcript: rankingTranscript,
            useRepository: true, maxCount: 400, now: instant
        )
        let rankReq = rankingEvidence?.request ?? makeRequest(generation: activeGen)
        let rankBaseline = coldCandidates.map { Ranking.Candidate($0.canonical, aliases: $0.aliases) }
        let rankInputs = Ranking.Inputs(
            request: rankReq, baseline: rankBaseline, entries: entryMap,
            protectedKeys: [], blockedKeys: [], ambiguousKeys: [],
            activeBundleID: nil, now: instant,
            isCommonWord: { DictationCommonEnglishLexicon.isCommonWord($0) },
            phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) }
        )
        let coldFallback = Ranking.compare(rankInputs, tokens: rankingTokens, evidence: nil, current: rankReq)
        precondition(coldFallback?.ordered == Array(rankBaseline.prefix(400)), "Missing context must preserve baseline order")
        let coldCompared = Ranking.compare(rankInputs, tokens: rankingTokens, evidence: rankingEvidence, current: rankReq)
        let coldRankMs = elapsedMs(since: coldRankStart)
        let firstAnswerMs = elapsedMs(since: overallStart)
        precondition(coldCompared?.ordered.first?.spelling == expectedTop, "Cold ranking expected \(expectedTop)")

        // Verify CedarDesk vs CedarDisk disambiguation on every size.
        if let cedarEvidence {
            let ambiguousBaseline = [
                Ranking.Candidate("CedarDesk", aliases: ["Cedar Desk"]),
                Ranking.Candidate("CedarDisk")
            ]
            let ambiguousInputs = Ranking.Inputs(
                request: cedarEvidence.request, baseline: ambiguousBaseline, entries: entryMap,
                protectedKeys: [], blockedKeys: [], ambiguousKeys: [],
                activeBundleID: nil, now: instant,
                isCommonWord: { DictationCommonEnglishLexicon.isCommonWord($0) },
                phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) }
            )
            let noCtx = Ranking.compare(ambiguousInputs, tokens: cedarTokens, evidence: nil, current: cedarEvidence.request)
            let withCtx = Ranking.compare(
                ambiguousInputs, tokens: cedarTokens, evidence: cedarEvidence, current: cedarEvidence.request
            )
            precondition(noCtx?.ordered == ambiguousBaseline, "No context retains CedarDesk first")
            precondition(withCtx?.ordered.map(\.id) == ["cedardisk", "cedardesk"], "Borealis context promotes CedarDisk")
        }

        printRow(
            size: size, stage: "ranking", trial: "cold", samples: [coldRankMs],
            correctCount: 1, reads: 0, changes: 0, bytes: databaseFootprintBytes(at: dbURL)
        )

        for _ in 0..<5 {
            let cands = await repo.rankedRecoveryCandidates(
                for: nil, screenTerms: [], transcript: rankingTranscript,
                useRepository: true, maxCount: 400, now: instant
            )
            let base = cands.map { Ranking.Candidate($0.canonical, aliases: $0.aliases) }
            let inp = Ranking.Inputs(
                request: rankReq, baseline: base, entries: entryMap,
                protectedKeys: [], blockedKeys: [], ambiguousKeys: [],
                activeBundleID: nil, now: instant,
                isCommonWord: { DictationCommonEnglishLexicon.isCommonWord($0) },
                phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) }
            )
            _ = Ranking.compare(inp, tokens: rankingTokens, evidence: rankingEvidence, current: rankReq)
        }

        var warmRankTimes: [Double] = []
        var warmRankHits = 0
        var finalRankedPairs: [Candidate] = []
        for _ in 0..<40 {
            let t0 = ContinuousClock.now
            let cands = await repo.rankedRecoveryCandidates(
                for: nil, screenTerms: [], transcript: rankingTranscript,
                useRepository: true, maxCount: 400, now: instant
            )
            let base = cands.map { Ranking.Candidate($0.canonical, aliases: $0.aliases) }
            let inp = Ranking.Inputs(
                request: rankReq, baseline: base, entries: entryMap,
                protectedKeys: [], blockedKeys: [], ambiguousKeys: [],
                activeBundleID: nil, now: instant,
                isCommonWord: { DictationCommonEnglishLexicon.isCommonWord($0) },
                phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) }
            )
            let compared = Ranking.compare(inp, tokens: rankingTokens, evidence: rankingEvidence, current: rankReq)
            warmRankTimes.append(elapsedMs(since: t0))
            if compared?.ordered.first?.spelling == expectedTop {
                warmRankHits += 1
            }
            if let ordered = compared?.ordered {
                finalRankedPairs = ordered.map { ($0.spelling, $0.aliases) }
            }
        }
        precondition(warmRankHits == 40, "Warm ranking expected \(expectedTop) on all trials")
        printRow(
            size: size, stage: "ranking", trial: "warm", samples: warmRankTimes,
            correctCount: warmRankHits, reads: 0, changes: 0, bytes: databaseFootprintBytes(at: dbURL)
        )

        // 5. CORRECTION (DictationDictionaryStore.applyRankedRecovery + DictationTextFormatter.format)
        let expectedCorrected = isOverflowSize
            ? "Please review ZetaOverflowQuartz today. "
            : "Please check CedarDisk tomorrow. "

        let coldCorrStart = ContinuousClock.now
        let coldRecovered = dictionary.applyRankedRecovery(to: rankingTranscript, candidates: finalRankedPairs)
        let coldFormatted = DictationTextFormatter.format(coldRecovered, context: nil)
        let coldCorrMs = elapsedMs(since: coldCorrStart)
        precondition(coldFormatted == expectedCorrected, "Unexpected correction: '\(coldFormatted)' != '\(expectedCorrected)'")
        printRow(
            size: size, stage: "correction", trial: "cold", samples: [coldCorrMs],
            correctCount: 1, reads: 0, changes: 0, bytes: databaseFootprintBytes(at: dbURL)
        )

        for _ in 0..<10 {
            let rec = dictionary.applyRankedRecovery(to: rankingTranscript, candidates: finalRankedPairs)
            _ = DictationTextFormatter.format(rec, context: nil)
        }
        var warmCorrTimes: [Double] = []
        var warmCorrHits = 0
        for _ in 0..<100 {
            let t0 = ContinuousClock.now
            let rec = dictionary.applyRankedRecovery(to: rankingTranscript, candidates: finalRankedPairs)
            let formatted = DictationTextFormatter.format(rec, context: nil)
            warmCorrTimes.append(elapsedMs(since: t0))
            if formatted == expectedCorrected { warmCorrHits += 1 }
        }
        precondition(warmCorrHits == 100, "Warm correction parity mismatch")
        printRow(
            size: size, stage: "correction", trial: "warm", samples: warmCorrTimes,
            correctCount: warmCorrHits, reads: 0, changes: 0, bytes: databaseFootprintBytes(at: dbURL)
        )

        repo.invalidatePendingWork()
        await repo.drainSnapshotWrites()
        await index.close()
        return SizeSummary(firstAnswerMs: firstAnswerMs, dbBytes: dbBytes)
    }

    private static func verifyRankingParity(in dir: URL) async throws {
        let clock = SeededClock()
        let instant = clock.now()
        let root = Policy.ApprovedRoot(
            id: rootID,
            kind: .aiosWorkspace,
            rawPath: "/example/SyntheticPerfWorkspace",
            resolvedPath: "/example/SyntheticPerfWorkspace"
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 0x36, count: 32)), policyRevision: 1, roots: [root]
        )
        let dbURL = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let index = Index(configuration: Index.Configuration(
            url: dbURL, environment: env, settings: .init(), extractionVersion: 1,
            phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) }, clock: { clock.now() }
        ))

        do {
            let auroraDoc = makeDescriptor(
                components: ["AIOS — 1. Projects", "Aurora", "Plan.md"], fileNumber: 1, modifiedAt: instant
            )
            let borealisDoc = makeDescriptor(
                components: ["AIOS — 1. Projects", "Borealis", "Plan.md"], fileNumber: 2, modifiedAt: instant
            )
            try await index.replace(auroraDoc, terms: [.init("CedarDesk", weight: 8)], scanID: 1)
            try await index.replace(borealisDoc, terms: [.init("CedarDisk", weight: 4)], scanID: 1)

            let gen = try await index.snapshot().generation
            let req = makeRequest(generation: gen)
            let tokens = Ranking.tokens(from: "CedarDusk")
            let borealisContext = Policy.ActiveDocumentContext(
                documentURLString: root.rawPath + "/" + borealisDoc.relativeComponents.joined(separator: "/"),
                descriptor: borealisDoc
            )
            let evidence = try await index.shadowEvidence(for: borealisContext, tokens: tokens, request: req)
            guard let evidence else { throw PerfError.assertion("Expected Borealis evidence") }

            let target = Ranking.Candidate("CedarDisk")
            for limit in [25, 400] {
                let baseline = (0..<limit).map { Ranking.Candidate("CedarFixture\($0)") } + [target]
                let inputs = Ranking.Inputs(
                    request: req, baseline: baseline, entries: [:],
                    protectedKeys: [], blockedKeys: [], ambiguousKeys: [],
                    activeBundleID: nil, now: instant,
                    isCommonWord: { DictationCommonEnglishLexicon.isCommonWord($0) },
                    phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) }
                )
                let noCtx = Ranking.compare(inputs, tokens: tokens, evidence: nil, current: req)
                precondition(noCtx?.ordered == Array(baseline.prefix(400)), "No-context baseline altered")
                let withCtx = Ranking.compare(inputs, tokens: tokens, evidence: evidence, current: req)
                precondition(withCtx?.ordered.first == target, "Inclusion@\(limit) failed to promote CedarDisk")
            }
        } catch {
            await index.close()
            throw error
        }
        await index.close()
    }

    private static func runIncrementalityCheck(in base: URL) async throws {
        let dir = base.appending(path: "incrementality", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let clock = SeededClock()
        let instant = clock.now()
        let root = Policy.ApprovedRoot(
            id: rootID,
            kind: .aiosWorkspace,
            rawPath: "/example/SyntheticPerfWorkspace",
            resolvedPath: "/example/SyntheticPerfWorkspace"
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 0x37, count: 32)), policyRevision: 1, roots: [root]
        )
        let settings = Policy.Settings()
        let dbURL = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let index = Index(configuration: Index.Configuration(
            url: dbURL, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) }, clock: { clock.now() }
        ))

        var initialDocs: [InMemoryScannerSource.Document] = []
        for idx in 0..<32 {
            let token = String(format: "IncrSignal%02d", idx)
            let body = Data("# \(token)\nSynthetix note body for \(token).".utf8)
            let desc = Policy.SourceDescriptor(
                sourceKind: .regularFile,
                rootID: rootID,
                relativeComponents: ["AIOS — 1. Projects", "Borealis", String(format: "Note%02d.md", idx)],
                fileIdentity: .init(volumeID: "SynthVol", fileNumber: UInt64(100 + idx)),
                size: Int64(body.count),
                modifiedAt: instant,
                policyRevision: 1,
                accessState: .readable,
                pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
            )
            initialDocs.append(InMemoryScannerSource.Document(descriptor: desc, body: body))
        }
        let pdfDesc = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: rootID,
            relativeComponents: ["AIOS — 1. Projects", "Borealis", "Deck.pdf"],
            fileIdentity: .init(volumeID: "SynthVol", fileNumber: 201),
            size: 64,
            modifiedAt: instant,
            policyRevision: 1,
            accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
        initialDocs.append(InMemoryScannerSource.Document(descriptor: pdfDesc, body: Data("%PDF-1.4\nIgnored".utf8)))

        let source = InMemoryScannerSource(initialDocs)
        let scanner = Scanner(configuration: Scanner.Configuration(
            index: index,
            environment: env,
            settings: settings,
            extractionVersion: 1,
            pageSize: 16,
            isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) },
            phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) },
            sourceProvider: source.provider()
        ))

        let r1 = try await scanner.scan(scanID: 1)
        precondition(r1.completedRoots == [rootID], "First scan must complete")
        precondition(r1.readCount == 32 && r1.deletedCount == 0, "Expected 32 markdown reads on pass 1")
        precondition(r1.coverageByContentClass[.pdf]?.metadataOnly == 1, "PDF stays metadataOnly")

        let r2 = try await scanner.scan(scanID: 2)
        precondition(r2.readCount == 0 && r2.changedCount == 0 && r2.unchangedCount == 33, "Unchanged scan reads 0 bodies")

        let editedBody = Data("# ModifiedScannerSignal\nUpdated body content.".utf8)
        let editedDesc = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: rootID,
            relativeComponents: ["AIOS — 1. Projects", "Borealis", "Note00.md"],
            fileIdentity: .init(volumeID: "SynthVol", fileNumber: 100),
            size: Int64(editedBody.count),
            modifiedAt: instant.addingTimeInterval(5),
            policyRevision: 1,
            accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
        source.update(at: 0, descriptor: editedDesc, body: editedBody)
        let r3 = try await scanner.scan(scanID: 3)
        precondition(r3.readCount == 1 && r3.changedCount == 1 && r3.deletedCount == 0, "Single edit reads 1 body")
        let lookupEdited = try await index.lookup(["ModifiedScannerSignal"], lane: .exact)
        precondition(lookupEdited == ["ModifiedScannerSignal"], "Updated body term indexed")

        print(
            "# incrementality pass1_reads=\(r1.readCount) pass2_reads=\(r2.readCount) "
                + "pass3_reads=\(r3.readCount) pass3_changes=\(r3.changedCount)"
        )
        await index.close()
    }

    private static func makeDictionaryStore(in root: URL, defaults: UserDefaults) throws -> DictationDictionaryStore {
        let store = DictationDictionaryStore(
            fileURL: root.appending(path: "dictation-words.json"),
            snippetsFileURL: root.appending(path: "dictation-snippets.json"),
            blockedWordsFileURL: root.appending(path: "dictation-blocked-words.json"),
            defaults: defaults
        )
        precondition(store.words.isEmpty && store.enabledPacks.isEmpty, "Expected clean synthetic dictionary store")
        return store
    }

    private static func makeDescriptor(
        components: [String],
        fileNumber: UInt64,
        modifiedAt: Date
    ) -> Policy.SourceDescriptor {
        Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: rootID,
            relativeComponents: components,
            fileIdentity: .init(volumeID: "SynthVol", fileNumber: fileNumber),
            size: 512,
            modifiedAt: modifiedAt,
            policyRevision: 1,
            accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
    }

    private static func makeRequest(generation: Int64) -> Ranking.Request {
        Ranking.Request(
            recording: recordingID,
            target: targetID,
            query: UUID(),
            policyRevision: 1,
            generation: generation
        )
    }

    private static func generateTerms(count: Int) -> [String] {
        var terms: [String] = []
        terms.reserveCapacity(count)
        if count >= 1 { terms.append("CedarDesk") }
        if count >= 2 { terms.append("CedarDisk") }

        let targetCount = count == 12_001 ? count - 1 : count
        let leadOnsets = ["f", "g", "h", "l", "m", "n"]
        let midOnsets = ["b", "c", "d", "f", "g", "h", "j", "k", "l", "m", "n", "p", "r", "s", "t", "v", "w", "z"]
        let vowels = ["a", "e", "i", "o", "u"]

        var rng = SeededRNG()
        var seen: Set<String> = ["cedardesk", "cedardisk", overflowTerm.lowercased()]
        var idx = 0
        while terms.count < targetCount {
            let s1 = leadOnsets[idx % leadOnsets.count].uppercased() + vowels[(idx / leadOnsets.count) % vowels.count]
            let c2 = idx / (leadOnsets.count * vowels.count)
            let s2 = midOnsets[c2 % midOnsets.count] + vowels[(c2 / midOnsets.count) % vowels.count]
            let c3 = c2 / (midOnsets.count * vowels.count)
            let jitter = rng.nextInt(upperBound: vowels.count)
            let s3 = midOnsets[c3 % midOnsets.count].uppercased()
                + vowels[((c3 / midOnsets.count) + jitter) % vowels.count]
                + midOnsets[(c3 + 3) % midOnsets.count]
                + vowels[(c3 + 1) % vowels.count]
            let candidate = s1 + s2 + s3
            idx += 1
            let key = candidate.lowercased()
            guard !DictationVocabularyExtractor.looksLikeNoiseOrHashToken(candidate),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(candidate),
                  !DictationVocabularyExtractor.looksLikeSecretValue(candidate),
                  seen.insert(key).inserted else { continue }
            terms.append(candidate)
        }
        if count == 12_001 {
            terms.append(overflowTerm)
        }
        return terms
    }

    private static func databaseFootprintBytes(at url: URL) -> UInt64 {
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        var total: UInt64 = 0
        for path in paths {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                total += size.uint64Value
            }
        }
        return total
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let c = start.duration(to: .now).components
        return Double(c.seconds) * 1_000.0 + Double(c.attoseconds) / 1e15
    }

    private static func formatDecimal(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func printRow(
        size: Int,
        stage: String,
        trial: String,
        samples: [Double],
        correctCount: Int,
        reads: Int,
        changes: Int,
        bytes: UInt64
    ) {
        let sorted = samples.sorted()
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let maxVal = sorted.last ?? 0
        print(
            "\(size),\(stage),\(trial),\(sorted.count),"
                + "\(formatDecimal(p50)),\(formatDecimal(p95)),\(formatDecimal(maxVal)),"
                + "\(correctCount),\(reads),\(changes),\(bytes)"
        )
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let idx = Int((Double(sorted.count - 1) * p).rounded(.toNearestOrAwayFromZero))
        return sorted[min(max(0, idx), sorted.count - 1)]
    }

    private static func currentFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return info.phys_footprint > 0 ? UInt64(info.phys_footprint) : 0
    }

    private static func cpuUsageMs() -> (userMs: Double, sysMs: Double)? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let userMs = Double(usage.ru_utime.tv_sec) * 1_000.0 + Double(usage.ru_utime.tv_usec) / 1_000.0
        let sysMs = Double(usage.ru_stime.tv_sec) * 1_000.0 + Double(usage.ru_stime.tv_usec) / 1_000.0
        return (userMs, sysMs)
    }
}
