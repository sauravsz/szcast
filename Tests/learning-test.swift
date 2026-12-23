import Foundation

@main
@MainActor
struct LearningTests {
    private static var failures = 0

    static func main() throws {
        try testPersistenceAndPermissions()
        testSuffixAndTypoMatching()
        testPermanentRetentionWithRecencyLead()
        testSkipCorrectionAndRecovery()
        testContextAndActionWeights()
        testPrivacyRedactionAndExclusions()
        testEdgeCasesAndCorruptSQLiteRecovery()
        try testFileIndexSideChannelExactAndPrune()

        print(failures == 0 ? "Learning tests passed" : "\(failures) tests failed")
        exit(failures == 0 ? 0 : 1)
    }

    private static func check(_ description: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            print("PASS  \(description)")
        } else {
            print("FAIL  \(description)")
            failures += 1
        }
    }

    private static func makeTempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-learning-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func testPersistenceAndPermissions() throws {
        let dir = makeTempDir("perms")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("learning.sqlite")
        let store = BehaviorLearningStore(databaseURL: dbURL)
        store.startSync()
        store.recordInteraction(
            scope: .launcher, itemKey: "com.apple.Safari", query: "saf", signal: .open)
        store.flush()

        let attrs = try FileManager.default.attributesOfItem(atPath: dbURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        check("learning.sqlite enforces 0600 permissions", (perms & 0o777) == 0o600)

        let reopened = BehaviorLearningStore(databaseURL: dbURL)
        reopened.startSync()
        let snap = reopened.snapshot(for: .launcher)
        check("recorded interaction persists across relaunch",
            snap.items["com.apple.Safari"]?.interactionCount == 1)
    }

    private static func testSuffixAndTypoMatching() {
        let matcher = SuffixQueryMatcher(queries: ["supply_chain_2026", "quarterly_report"])
        let suffixHits = matcher.match("chain")
        check("suffix matcher finds middle substring 'chain'",
            suffixHits.contains { $0.query == "supply_chain_2026" })

        let prefixHits = matcher.match("sup")
        check("prefix matcher scores prefix above empty", prefixHits.first?.query == "supply_chain_2026")

        let typoHits = matcher.match("sply")
        check("bounded edit distance recovers short typo query",
            !typoHits.isEmpty || matcher.match("suppy").contains { $0.query == "supply_chain_2026" })
    }

    private static func testPermanentRetentionWithRecencyLead() {
        let dir = makeTempDir("retention")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BehaviorLearningStore(databaseURL: dir.appendingPathComponent("learning.sqlite"))
        store.startSync()

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let oldDate = now.addingTimeInterval(-60 * 86_400) // 60 days old (> 17-day old window)
        store.recordInteraction(
            scope: .launcher, itemKey: "old.tool", query: "tool", signal: .open, at: oldDate)
        store.recordInteraction(
            scope: .launcher, itemKey: "fresh.tool", query: "tool", signal: .open, at: now)

        let snap = store.snapshot(for: .launcher)
        let oldScore = AdaptiveRanker.boost(
            for: "old.tool", query: "tool", snapshot: snap, context: nil,
            now: now.timeIntervalSinceReferenceDate)
        let freshScore = AdaptiveRanker.boost(
            for: "fresh.tool", query: "tool", snapshot: snap, context: nil,
            now: now.timeIntervalSinceReferenceDate)
        check("60-day old habit is permanently retained above zero", oldScore.total > 0 && oldScore.queryAffinity > 0)
        check("recent habit outranks stale habit cleanly", freshScore.total > oldScore.total)
    }

    private static func testSkipCorrectionAndRecovery() {
        let dir = makeTempDir("skips")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BehaviorLearningStore(databaseURL: dir.appendingPathComponent("learning.sqlite"))
        store.startSync()

        let now = Date()
        store.recordInteraction(scope: .launcher, itemKey: "item.a", query: "doc", signal: .open, at: now)
        store.recordInteraction(scope: .launcher, itemKey: "item.b", query: "doc", signal: .open, at: now)
        store.recordSkip(
            scope: .launcher, query: "doc", skippedItemKeys: ["item.a"], chosenItemKey: "item.b", at: now)

        let snap = store.snapshot(for: .launcher)
        let aBoost = AdaptiveRanker.boost(
            for: "item.a", query: "doc", snapshot: snap, context: nil,
            now: now.timeIntervalSinceReferenceDate).total
        let bBoost = AdaptiveRanker.boost(
            for: "item.b", query: "doc", snapshot: snap, context: nil,
            now: now.timeIntervalSinceReferenceDate).total
        check("skipping item A for item B flips rank immediately on close ties", bBoost > aBoost)

        store.recordInteraction(scope: .launcher, itemKey: "item.a", query: "doc", signal: .open, at: now)
        let recovered = store.snapshot(for: .launcher)
        let aAfter = AdaptiveRanker.boost(
            for: "item.a", query: "doc", snapshot: recovered, context: nil,
            now: now.timeIntervalSinceReferenceDate)
        check("choosing item A again clears its skip penalty", aAfter.skipPenalty == 0)
    }

    private static func testContextAndActionWeights() {
        check("action weights respect hierarchy and passive arrowing is 0",
            LearningSignalKind.open.weight == 1.0
                && LearningSignalKind.pasteFile.weight == 0.9
                && LearningSignalKind.copyFile.weight == 0.6
                && LearningSignalKind.quickLook.weight == 0.5
                && LearningSignalKind.hotkey.weight == 0.35
                && LearningSignalKind.passiveArrow.weight == 0.0)

        let dir = makeTempDir("context")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BehaviorLearningStore(databaseURL: dir.appendingPathComponent("learning.sqlite"))
        store.startSync()

        let xcodeCtx = LearningContext(frontmostBundleID: "com.apple.dt.Xcode", hourBucket: 3, isWeekend: false)
        let safariCtx = LearningContext(frontmostBundleID: "com.apple.Safari", hourBucket: 5, isWeekend: true)
        store.recordInteraction(
            scope: .launcher, itemKey: "com.googlecode.iterm2", query: nil,
            signal: .open, context: xcodeCtx)
        store.recordInteraction(
            scope: .launcher, itemKey: "com.tinyspeck.slackmacgap", query: nil,
            signal: .passiveArrow, context: xcodeCtx)

        let snap = store.snapshot(for: .launcher)
        check("passive arrowing teaches nothing", snap.items["com.tinyspeck.slackmacgap"] == nil)
        let xcodeBoost = AdaptiveRanker.boost(
            for: "com.googlecode.iterm2", query: "", snapshot: snap, context: xcodeCtx).contextBoost
        let safariBoost = AdaptiveRanker.boost(
            for: "com.googlecode.iterm2", query: "", snapshot: snap, context: safariCtx).contextBoost
        check("matching frontmost app + hour context boosts score cleanly", xcodeBoost > safariBoost)
    }

    private static func testPrivacyRedactionAndExclusions() {
        let dir = makeTempDir("privacy")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BehaviorLearningStore(databaseURL: dir.appendingPathComponent("learning.sqlite"))
        store.applyConfiguration(
            isEnabled: true, usesContext: true,
            excludedApps: ["com.1password.1password"],
            excludedPaths: ["~/Private/Vault"])
        store.startSync()

        store.recordInteraction(scope: .launcher, itemKey: "command:keesz", query: "pass", signal: .open)
        store.recordInteraction(scope: .launcher, itemKey: "command:totp", query: "2fa", signal: .open)
        store.recordInteraction(
            scope: .file, itemKey: "/Users/test/secrets.kdbx", query: "sec",
            signal: .open, path: "/Users/test/secrets.kdbx")
        store.recordInteraction(
            scope: .file, itemKey: "/Users/test/backup.2fas", query: "tok",
            signal: .open, path: "/Users/test/backup.2fas")
        store.recordInteraction(
            scope: .file, itemKey: "/Users/test/.secrets.sealed", query: "seal",
            signal: .open, path: "/Users/test/.secrets.sealed")
        store.recordInteraction(
            scope: .launcher, itemKey: "com.apple.Notes", query: "n",
            signal: .open, context: LearningContext(frontmostBundleID: "com.1password.1password"))
        store.recordInteraction(
            scope: .file, itemKey: ("~/Private/Vault/notes.md" as NSString).expandingTildeInPath,
            query: "notes", signal: .open, path: ("~/Private/Vault/notes.md" as NSString).expandingTildeInPath)

        check("KeeSZ and TOTP launcher commands are never stored",
            store.snapshot(for: .launcher).items.isEmpty)
        check(".kdbx, .2fas, .secrets.sealed, and excluded folders are never stored",
            store.snapshot(for: .file).items.isEmpty)
    }

    private static func testFileIndexSideChannelExactAndPrune() throws {
        let dir = makeTempDir("fileindex")
        let scratch = makeTempDir("fileindex-scratch")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: scratch)
        }

        let targetPDF = dir.appendingPathComponent("MBA_Supply_Chain_Case_Study_2026_Final_Deck.pdf")
        let exactTxt = dir.appendingPathComponent("sup.txt")
        let deletedFile = dir.appendingPathComponent("Deleted_Report_sup.pdf")
        try Data("pdf".utf8).write(to: targetPDF)
        try Data("exact".utf8).write(to: exactTxt)
        try Data("del".utf8).write(to: deletedFile)

        // Create 230 shorter `"sup"` files so static TopHits(200) drops the longer PDF completely.
        for i in 0..<230 {
            let short = dir.appendingPathComponent("sup_\(i).txt")
            try Data("x".utf8).write(to: short)
        }

        let policy = FileSearchPolicy(
            scopes: [dir.path], ignorePatterns: [], includesHiddenFiles: false, homeDirectory: dir)
        guard let (roots, listings) = FileIndexCrawler.Crawl(policy: policy).run(workers: 4) else {
            return check("crawl runs", false)
        }
        let snapURL = scratch.appendingPathComponent("index.bin")
        try FileIndexSnapshot.write(
            listings, roots: roots, eventID: 1, fingerprint: policy.fingerprint, to: snapURL)
        guard let snapshot = FileIndexSnapshot(contentsOf: snapURL) else {
            return check("snapshot loads", false)
        }

        let learning = BehaviorLearningStore(databaseURL: scratch.appendingPathComponent("learning.sqlite"))
        learning.startSync()
        let index = FileIndex()
        index.learning = learning
        index.replace(with: snapshot, policy: policy)

        guard let prepared = FileSearchQuery.prepare("sup") else {
            return check("query prepares", false)
        }
        let baseline = index.search(prepared, filter: .all)
        check("without learning, exact sup.txt leads baseline search", baseline.first?.name == "sup.txt")

        // Open the long PDF once for `"sup"` while exact sup.txt stays un-skipped.
        learning.recordInteraction(scope: .file, itemKey: targetPDF.path, query: "sup", signal: .open, path: targetPDF.path)
        let withExactStillTop = index.search(prepared, filter: .all)
        check("learned PDF enters results past 200-item cutoff while exact sup.txt still leads until skipped",
            withExactStillTop.first?.name == "sup.txt"
                && withExactStillTop.contains(where: { $0.id == targetPDF.path }))

        // Now skip `sup.txt` in favor of `targetPDF` -> PDF flips to #1 cleanly.
        learning.recordSkip(scope: .file, query: "sup", skippedItemKeys: [exactTxt.path], chosenItemKey: targetPDF.path)
        learning.recordInteraction(scope: .file, itemKey: targetPDF.path, query: "sup", signal: .open, path: targetPDF.path)
        let afterSkip = index.search(prepared, filter: .all)
        check("after skipping sup.txt, learned long PDF rises to #1 on partial 'sup'",
            afterSkip.first?.id == targetPDF.path)

        // Delete a learned file on disk -> search/recent prunes it automatically.
        learning.recordInteraction(scope: .file, itemKey: deletedFile.path, query: "sup", signal: .open, path: deletedFile.path)
        try FileManager.default.removeItem(at: deletedFile)
        _ = index.search(prepared, filter: .all)
        learning.flush()
        check("deleted learned file is automatically pruned on access",
            learning.snapshot(for: .file).items[deletedFile.path] == nil)

        // Recent list puts szcast-opened PDF first before generic mtime files.
        let recents = index.recent(filter: .all)
        check("empty File Search puts szcast-opened file at top of Recent", recents.first?.id == targetPDF.path)
    }

    private static func testEdgeCasesAndCorruptSQLiteRecovery() {
        let matcher = SuffixQueryMatcher(queries: ["Safari", "😀emoji", ""])
        check("empty query yields empty matches", matcher.match("   ").isEmpty)
        check("zero or negative limit yields empty matches", matcher.match("saf", limit: 0).isEmpty)
        check(
            "prefix == query returns strength 1.0 even for mixed-case queries",
            matcher.match("safari").first?.strength == 1.0)
        check(
            "emoji surrogate queries match cleanly without crashing",
            matcher.match("😀").first?.query == "😀emoji")

        var badRecord = LearnedItemRecord(
            scope: .launcher, itemKey: "bad", totalWeight: -5, interactionCount: -3,
            lastUsedAt: .nan, decayedFrecency: -.infinity, frecencyAnchor: .infinity)
        let badEff = badRecord.effectiveFrecency(at: .nan)
        check("effectiveFrecency stays finite on NaN/negative inputs", badEff.isFinite && badEff >= 0)
        badRecord.record(weight: .nan, at: 100)
        check("record ignores NaN weight", badRecord.interactionCount == -3)

        let badSnap = LearningScopeSnapshot(
            scope: .launcher,
            items: ["bad": badRecord],
            queryPairs: [
                "q": [
                    LearnedQueryPairRecord(
                        scope: .launcher, normalizedQuery: "q", itemKey: "bad",
                        score: -.infinity, count: 1, lastUsedAt: .nan)
                ]
            ],
            skipPenalties: [:],
            contextAffinities: [
                "bad": LearnedContextAffinityRecord(
                    bundleHits: ["com.test": -2.0], hourBucketHits: [0: .nan],
                    weekendHits: -1, weekdayHits: .infinity)
            ],
            queryMatcher: SuffixQueryMatcher(queries: ["q"]))
        let breakdown = AdaptiveRanker.boost(
            for: "bad", query: "q", snapshot: badSnap,
            context: LearningContext(frontmostBundleID: "com.test", hourBucket: 99, isWeekend: false),
            now: .nan)
        check("AdaptiveRanker.boost never emits NaN or Infinity", breakdown.total.isFinite)
        check(
            "emptyStatePriority stays finite on NaN inputs",
            AdaptiveRanker.emptyStatePriority(
                for: "bad", snapshot: badSnap, context: nil, now: .nan).isFinite)

        let dir = makeTempDir("corrupt-db")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("learning.sqlite")
        try? Data("not a sqlite database at all".utf8).write(to: dbURL)

        let store = BehaviorLearningStore(databaseURL: dbURL)
        store.startSync()
        store.recordInteraction(
            scope: .launcher, itemKey: "com.apple.TextEdit", query: "text", signal: .open)
        store.flush()
        check(
            "corrupt learning.sqlite resets cleanly and persists new records",
            store.snapshot(for: .launcher).items["com.apple.TextEdit"]?.interactionCount == 1)
        check(
            "recentItemKeys guards non-positive limits safely",
            store.recentItemKeys(scope: .launcher, limit: 0).isEmpty
                && store.recentItemKeys(scope: .launcher, limit: -1).isEmpty)
    }
}
