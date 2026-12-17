import Foundation

@main
struct RankingTest {
    private struct SplitMix64: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct OracleItem {
        let id: String
        let name: String
        let profile: SearchProfile
        let signals: LauncherOrder.Signals

        init(
            id: String,
            name: String,
            alternates: [String] = [],
            subtitle: String? = nil,
            keywords: [String] = [],
            alias: String? = nil,
            frecency: Double = 1,
            terms: [String] = [],
            priority: Int = 3,
            boostedTerms: Set<String> = [],
            acceptsArguments: Bool = false,
            adaptiveBoost: Double = 0,
            hasLearnedQueryMatch: Bool = false
        ) {
            self.id = id
            self.name = name
            var sources = EntryNaming.Sources(name: name)
            sources.alternateTitles = alternates
            sources.subtitle = subtitle
            sources.keywords = keywords
            self.profile = EntryNaming.profile(for: sources)
            self.signals = LauncherOrder.Signals(
                alias: alias.map { SearchText($0, transliterated: false) },
                usage: LauncherUsage(frecency: frecency, searchTerms: terms),
                priority: priority,
                title: name,
                boostedTerms: boostedTerms,
                acceptsArguments: acceptsArguments,
                adaptiveBoost: adaptiveBoost,
                hasLearnedQueryMatch: hasLearnedQueryMatch)
        }
    }

    @MainActor
    static func main() async {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ranking-\(UUID().uuidString).json")

        var clock = Date(timeIntervalSince1970: 2_000_000_000)
        let store = LauncherRankingStore(fileURL: fileURL) { clock }
        var failures = 0

        func check(_ description: String, _ condition: @autoclosure () -> Bool) {
            if condition() {
                print("PASS  \(description)")
            } else {
                print("FAIL  \(description)")
                failures += 1
            }
        }

        func usage(_ key: String) -> LauncherUsage { store.snapshot().usage(for: key) }
        func near(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) < 0.001 }
        let day: TimeInterval = 86_400

        // MARK: - The query fold

        check("a term trims surrounding whitespace", LauncherRankingStore.normalize(" wha \n") == "wha")
        check("a term folds case", LauncherRankingStore.normalize("WhA") == "wha")
        check("a term folds diacritics", LauncherRankingStore.normalize("Café") == "cafe")
        // Matching folds width, so learning must too, or an IME's picks land in an unread bucket.
        check("a term folds full-width input", LauncherRankingStore.normalize("ｃａｆｅ") == "cafe")
        check("a term is stored as the ranking reads it", LauncherRankingStore.normalize("微信") == "wei xin")
        check(
            "a term folds without a locale",
            LauncherRankingStore.normalize("I") == "i"
                && LauncherRankingStore.normalize("I")
                    != "I".folding(options: [.caseInsensitive], locale: Locale(identifier: "tr_TR"))
        )

        // MARK: - Frecency

        let safari = "com.apple.Safari"
        check("an unvisited entry reads as never used", usage(safari) == .unused)
        check("an empty store says so", store.isEmpty)
        store.visit(itemKey: safari, query: "saf")
        check("one visit scores 101", near(usage(safari).frecency, 101))
        check("…and is remembered", store.hasRanking(for: safari) && !store.isEmpty)
        clock += 10 * day
        check("ten days halve it", near(usage(safari).frecency, 50.5))
        store.visit(itemKey: safari, query: nil)
        check("a visit adds 100 to what is left", near(usage(safari).frecency, 150.5))
        clock += 200 * day
        check("a long silence floors it at 1", usage(safari).frecency == 1)

        let order = [0.0, 3, 30].map { offset -> Bool in
            let early = LauncherVisit(anchor: clock + 5 * day, openedAt: clock, searchTerms: [])
            let late = LauncherVisit(anchor: clock + 6 * day, openedAt: clock, searchTerms: [])
            let at = clock + offset * day
            let a = LauncherRankingStore.usage(of: early, at: at).frecency
            let b = LauncherRankingStore.usage(of: late, at: at).frecency
            return offset < 5 ? b > a : a == b
        }
        check("a later anchor stays ahead until both floor", order.allSatisfy { $0 })

        // MARK: - Search terms

        let slack = "com.tinyspeck.slackmacgap"
        store.visit(itemKey: slack, query: " Sa ")
        check("a visit keeps its folded term", usage(slack).searchTerms == ["sa"])
        for term in ["sl", "slack", "sa", "s"] { store.visit(itemKey: slack, query: term) }
        check("only the newest three distinct terms stay", usage(slack).searchTerms == ["slack", "sa", "s"])
        store.visit(itemKey: slack, query: "")
        store.visit(itemKey: slack, query: String(repeating: "x", count: 65))
        check(
            "an empty or pasted query leaves the terms alone",
            usage(slack).searchTerms == ["slack", "sa", "s"])
        clock += 18 * day
        check("terms stop counting after seventeen days", usage(slack).searchTerms.isEmpty)
        check("…while the score still does", usage(slack).frecency > 1)
        store.visit(itemKey: slack, query: "sl")
        check("a fresh open brings the terms back", usage(slack).searchTerms == ["sa", "s", "sl"])

        // MARK: - Persistence

        await store.flush()
        let reloaded = LauncherRankingStore(fileURL: fileURL) { clock }
        check("a visit survives a relaunch", reloaded.visits[slack] == store.visits[slack])
        check("an entry whose score has floored is pruned on load", !reloaded.hasRanking(for: safari))
        check("…the live one stays", reloaded.hasRanking(for: slack))

        let revision = store.revision
        store.reset(itemKey: slack)
        check("a reset forgets one entry", !store.hasRanking(for: slack))
        check("…and moves the revision", store.revision != revision)
        let unchanged = store.revision
        store.reset(itemKey: "missing")
        check("resetting nothing leaves the revision", store.revision == unchanged)
        store.visit(itemKey: "a", query: nil)
        store.visit(itemKey: "b", query: nil)
        store.resetAll()
        check("reset all empties the table", store.isEmpty)

        store.replace([
            "kept": LauncherVisit(anchor: clock + day, openedAt: clock, searchTerms: ["k"]),
            "stale": LauncherVisit(anchor: clock - day, openedAt: clock - 90 * day, searchTerms: []),
            "": LauncherVisit(anchor: clock + day, openedAt: clock, searchTerms: [])
        ])
        check("an import keeps only live, keyed entries", Array(store.visits.keys) == ["kept"])

        await store.flush()
        try? FileManager.default.removeItem(at: fileURL)

        // MARK: - Batch 4.1 Model-Only Ordering Oracle Parity (Seed 4101)

        runOracleChecks(check: check)

        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    private static func runOracleChecks(check: (String, @autoclosure () -> Bool) -> Void) {
        let fixedClock = Date(timeIntervalSince1970: 2_000_000_000)
        var rng = SplitMix64(seed: 4101)
        let corpus = makeSeededCorpus(clock: fixedClock, rng: &rng)
        let limits = [0, 1, 10, 200, corpus.count + 1]
        let queries = [
            "",
            "   \n\t ",
            "zzzznomatch",
            "a",
            "ce",
            "cedar",
            "cafe",
            "ｃａｆｅ",
            "weixin",
            "telegram",
            "sig",
            "search files report",
            "item"
        ]

        check(
            "oracle records frozen LauncherOrder digest",
            LauncherOrderReference.launcherOrderSourceSHA256.count == 64
                && !LauncherOrderReference.phaseStartCommit.isEmpty)
        check(
            "empty item list returns empty for ranked and byUsage",
            LauncherOrder.ranked(
                [OracleItem](), query: LauncherOrder.Query("ce"), sensitivity: .medium,
                limit: 10, profile: \.profile, signals: \.signals
            ).isEmpty
                && LauncherOrder.byUsage([OracleItem](), signals: \.signals).isEmpty)

        var firstMismatch: String?
        var comparisons = 0
        for sensitivity in SearchSensitivity.allCases {
            for rawQuery in queries {
                for limit in limits {
                    comparisons += 1
                    let actual = LauncherOrder.ranked(
                        corpus,
                        query: LauncherOrder.Query(rawQuery),
                        sensitivity: sensitivity,
                        limit: limit,
                        profile: \.profile,
                        signals: \.signals
                    ).map(\.id)
                    let expected = LauncherOrderReference.ranked(
                        corpus,
                        rawQuery: rawQuery,
                        sensitivity: sensitivity,
                        limit: limit,
                        profile: \.profile,
                        signals: \.signals
                    ).map(\.id)
                    if actual != expected, firstMismatch == nil {
                        firstMismatch = mismatchSummary(
                            query: rawQuery, sensitivity: sensitivity, limit: limit,
                            expected: expected, actual: actual)
                    }
                }
            }
        }
        check(
            "model-only ranked parity across \(comparisons) query/limit/sensitivity passes (\(firstMismatch ?? "0 mismatches"))",
            firstMismatch == nil)

        // Verify full-corpus parity with and without `late-boosted-floor` across limits.
        let withoutLateBoost = corpus.filter { $0.id != "late-boosted-floor" }
        var floorMismatch: String?
        for limit in [1, 2, 10, 200, corpus.count + 1] {
            let withLateActual = LauncherOrder.ranked(
                corpus, query: LauncherOrder.Query("ce"), sensitivity: .medium, limit: limit,
                profile: \.profile, signals: \.signals
            ).map(\.id)
            let withLateExpected = LauncherOrderReference.ranked(
                corpus, rawQuery: "ce", sensitivity: .medium, limit: limit,
                profile: \.profile, signals: \.signals
            ).map(\.id)
            let withoutActual = LauncherOrder.ranked(
                withoutLateBoost, query: LauncherOrder.Query("ce"), sensitivity: .medium,
                limit: limit, profile: \.profile, signals: \.signals
            ).map(\.id)
            let withoutExpected = LauncherOrderReference.ranked(
                withoutLateBoost, rawQuery: "ce", sensitivity: .medium, limit: limit,
                profile: \.profile, signals: \.signals
            ).map(\.id)
            if withLateActual != withLateExpected, floorMismatch == nil {
                floorMismatch = mismatchSummary(
                    query: "ce(with-late-boost)", sensitivity: .medium, limit: limit,
                    expected: withLateExpected, actual: withLateActual)
            } else if withoutActual != withoutExpected, floorMismatch == nil {
                floorMismatch = mismatchSummary(
                    query: "ce(without-late-boost)", sensitivity: .medium, limit: limit,
                    expected: withoutExpected, actual: withoutActual)
            }
        }
        check(
            "late boosted entry preserves full-corpus parity (\(floorMismatch ?? "matched"))",
            floorMismatch == nil)

        func ceMediumIDs(_ items: [OracleItem], limit: Int) -> (prod: [String], ref: [String]) {
            (
                LauncherOrder.ranked(
                    items, query: LauncherOrder.Query("ce"), sensitivity: .medium, limit: limit,
                    profile: \.profile, signals: \.signals
                ).map(\.id),
                LauncherOrderReference.ranked(
                    items, rawQuery: "ce", sensitivity: .medium, limit: limit,
                    profile: \.profile, signals: \.signals
                ).map(\.id)
            )
        }

        // Dedicated 4-entry fixture so seeded entries >100 cannot mask the `boostedFloor` shift.
        let floorShiftIDs = [
            "floor-boosted-head", "floor-exact-ce", "floor-high-frecency", "late-boosted-floor"
        ]
        let itemsByID = Dictionary(uniqueKeysWithValues: corpus.map { ($0.id, $0) })
        let floorWithLate = floorShiftIDs.compactMap { itemsByID[$0] }
        let floorWithoutLate = floorWithLate.filter { $0.id != "late-boosted-floor" }
        let expectedWithoutLate = ["floor-boosted-head", "floor-exact-ce", "floor-high-frecency"]
        let expectedWithLate = ["floor-boosted-head", "floor-high-frecency", "floor-exact-ce"]
        let expectedFullWithLate = expectedWithLate + ["late-boosted-floor"]
        let topWithoutLate = ceMediumIDs(floorWithoutLate, limit: 3)
        let topWithLate = ceMediumIDs(floorWithLate, limit: 3)
        let fullWithLate = ceMediumIDs(floorWithLate, limit: floorWithLate.count)
        check(
            "late boosted entry shifts boostedFloor inside top-3",
            floorWithLate.map(\.id) == floorShiftIDs
                && topWithoutLate.prod == expectedWithoutLate
                && topWithoutLate.ref == expectedWithoutLate
                && topWithLate.prod == expectedWithLate
                && topWithLate.ref == expectedWithLate)
        check(
            "late boosted entry lands fourth in full four-item result",
            fullWithLate.prod == expectedFullWithLate
                && fullWithLate.ref == expectedFullWithLate)

        let actualUsage = LauncherOrder.byUsage(corpus, signals: \.signals).map(\.id)
        let expectedUsage = LauncherOrderReference.byUsage(corpus, signals: \.signals).map(\.id)
        check("byUsage model baseline matches frozen reference", actualUsage == expectedUsage)

        let windowQuery = LauncherOrder.CategoryQuery("  \tWINDOW\n ")
        check(
            "CategoryQuery normalizes whitespace and case",
            windowQuery.name == "window"
                && windowQuery.matches(FuzzyMatch.Candidate("Window Management"))
                && !LauncherOrder.CategoryQuery("w").matches(FuzzyMatch.Candidate("Window Management")))
    }

    private static func makeSeededCorpus(clock: Date, rng: inout SplitMix64) -> [OracleItem] {
        let storeTerms = ["ce", "ced", "cedar", "sig", "item", "cafe", "wx"]
        var items: [OracleItem] = [
            OracleItem(
                id: "floor-boosted-head", name: "CedarBoost", frecency: 100, priority: 3,
                boostedTerms: ["ce"]),
            OracleItem(id: "floor-exact-ce", name: "ce", frecency: 50, priority: 4),
            OracleItem(
                id: "floor-high-frecency", name: "Cedar High", frecency: 80, priority: 1),
            OracleItem(id: "tie-cedar-first", name: "Cedar Alpha", frecency: 42, priority: 4),
            OracleItem(id: "tie-cedar-second", name: "Cedar Alpha", frecency: 42, priority: 4),
            OracleItem(
                id: "item-num-10", name: "Item 10", frecency: 1, priority: 3),
            OracleItem(
                id: "item-num-2", name: "Item 2", frecency: 1, priority: 3),
            OracleItem(
                id: "alias-sig", name: "Signature Block", alternates: ["sig"],
                alias: "sig", frecency: 15, priority: 2),
            OracleItem(
                id: "demoted-exact", name: "Cedar", frecency: 900, priority: 4,
                adaptiveBoost: -1_000),
            OracleItem(
                id: "learned-boosted", name: "Cedar Studio", frecency: 20, priority: 3,
                adaptiveBoost: 1_500, hasLearnedQueryMatch: true),
            OracleItem(
                id: "nonfinite-nan", name: "Cedar NaN", frecency: .nan, priority: 3,
                adaptiveBoost: .nan),
            OracleItem(
                id: "nonfinite-inf", name: "Cedar Inf", frecency: .infinity, priority: 3,
                adaptiveBoost: -.infinity),
            OracleItem(
                id: "unicode-han", name: "微信", alternates: ["WeChat"], frecency: 60, priority: 4),
            OracleItem(
                id: "unicode-cyrillic", name: "Телеграм", frecency: 35, priority: 4),
            OracleItem(
                id: "unicode-cafe", name: "Café Noir", alternates: ["Cafe Noir"], frecency: 30,
                priority: 4),
            OracleItem(
                id: "unicode-kana", name: "メモ帳", frecency: 20, priority: 3),
            OracleItem(
                id: "args-search", name: "Search Files", frecency: 45, priority: 3,
                acceptsArguments: true),
            OracleItem(
                id: "no-args-search", name: "Search Files Plain", frecency: 90, priority: 4,
                acceptsArguments: false),
            OracleItem(
                id: "variant-settings", name: "System Settings",
                alternates: ["Preferences", "Settings", "系统设置"],
                keywords: ["Preferences"], frecency: 75, priority: 4)
        ]

        let prefixes = ["Cedar", "Atlas", "Maple", "Quartz", "Harbor", "Delta", "Echo", "Solace"]
        let suffixes = ["App", "Tool", "Runner", "Workspace", "Helper", "Console", "Note", "Link"]
        for index in 0..<235 {
            let prefix = prefixes[Int(rng.next() % UInt64(prefixes.count))]
            let suffix = suffixes[Int(rng.next() % UInt64(suffixes.count))]
            let name = "\(prefix) \(suffix) \(index % 17)"
            let frecency = Double(1 + Int(rng.next() % 180))
            let priority = 1 + Int(rng.next() % 4)
            let hasAlias = rng.next().isMultiple(of: 11)
            let alias = hasAlias ? "\(prefix.prefix(2).lowercased())\(index % 9)" : nil
            let hasTerm = rng.next().isMultiple(of: 7)
            let term = storeTerms[Int(rng.next() % UInt64(storeTerms.count))]
            let usedAt = clock.addingTimeInterval(-Double((index % 10) * 3_600))
            let visit = LauncherVisit(
                anchor: LauncherRankingStore.anchor(visitedWith: frecency, at: usedAt),
                openedAt: usedAt,
                searchTerms: hasTerm ? [term] : [])
            let computed = LauncherRankingStore.usage(of: visit, at: clock)
            let boostChoice = Int(rng.next() % 23)
            let adaptiveBoost: Double = switch boostChoice {
            case 0: -950
            case 1: 1_250
            case 2: 240
            default: 0
            }
            items.append(
                OracleItem(
                    id: "seeded-\(index)",
                    name: name,
                    alternates: index.isMultiple(of: 5) ? ["\(prefix) Alt \(index)"] : [],
                    subtitle: index.isMultiple(of: 3) ? "Cedar Suite" : "Workspace",
                    keywords: ["research", "notes"],
                    alias: alias,
                    frecency: computed.frecency,
                    terms: computed.searchTerms,
                    priority: priority,
                    acceptsArguments: index.isMultiple(of: 19),
                    adaptiveBoost: adaptiveBoost,
                    hasLearnedQueryMatch: boostChoice == 1))
        }

        // Appended at tail so corpus exercises input-order independence for low-frecency boostedFloor (25).
        items.append(
            OracleItem(
                id: "late-boosted-floor", name: "Cedar Floor Anchor", frecency: 25, priority: 1,
                boostedTerms: ["ce"]))
        return items
    }

    private static func mismatchSummary(
        query: String,
        sensitivity: SearchSensitivity,
        limit: Int,
        expected: [String],
        actual: [String]
    ) -> String {
        let count = min(expected.count, actual.count)
        for index in 0..<count where expected[index] != actual[index] {
            return "query='\(query)' sens=\(sensitivity.rawValue) limit=\(limit) "
                + "idx=\(index) expected=\(expected[index]) actual=\(actual[index])"
        }
        return "query='\(query)' sens=\(sensitivity.rawValue) limit=\(limit) "
            + "len expected=\(expected.count) actual=\(actual.count)"
    }
}
