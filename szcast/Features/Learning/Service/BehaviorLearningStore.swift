import Foundation
import OSLog
import SQLite3
import os

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thread-safe, permanently-retentive local SQLite store + sub-millisecond in-memory snapshots.
final class BehaviorLearningStore: @unchecked Sendable {
    struct State {
        var isEnabled: Bool = true
        var usesContext: Bool = true
        var excludedApps: Set<String> = []
        var excludedPaths: [String] = []
        var revision: UInt64 = 0
        var items: [LearningScope: [String: LearnedItemRecord]] = [:]
        var queryPairs: [LearningScope: [String: [LearnedQueryPairRecord]]] = [:]
        var skipPenalties: [LearningScope: [String: [String: LearnedSkipPenaltyRecord]]] = [:]
        var contextAffinities: [LearningScope: [String: LearnedContextAffinityRecord]] = [:]
        var snapshots: [LearningScope: LearningScopeSnapshot] = [:]
    }

    private let dbURL: URL
    private let logger = Logger(subsystem: "com.sauravsz.szcast", category: "learning")
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let ioQueue = DispatchQueue(label: "com.sauravsz.szcast.learning.io", qos: .utility)
    private var db: OpaquePointer?
    private var isStarted = false
    private let maxQueriesPerItem = 64
    private let maxBundlesPerItem = 24
    private static let busyTimeoutMs: Int32 = 5_000

    init(databaseURL: URL? = nil) {
        self.dbURL = databaseURL ?? Self.defaultDatabaseURL()
        var empty: [LearningScope: LearningScopeSnapshot] = [:]
        for scope in LearningScope.allCases {
            empty[scope] = LearningScopeSnapshot.empty(scope: scope)
        }
        let initialSnapshots = empty
        state.withLock { $0.snapshots = initialSnapshots }
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
    }

    static func defaultDatabaseURL() -> URL {
        AppPaths.applicationSupport().appendingPathComponent("learning.sqlite", isDirectory: false)
    }

    struct LegacyEmojiSeed: Sendable {
        let glyph: String
        let count: Int
        let lastUsed: Date
    }

    private struct LegacyLauncherVisit: Decodable {
        let anchor: Date
        let openedAt: Date
        let searchTerms: [String]
    }

    /// Loads persisted habits off the main thread so startup latency stays negligible on 8GB RAM Macs.
    func start(
        migratingLauncherURL: URL? = nil,
        migratingEmojiRecords: [LegacyEmojiSeed] = []
    ) {
        ioQueue.async { [weak self] in
            self?.openAndLoad(
                migratingLauncherURL: migratingLauncherURL,
                migratingEmojiRecords: migratingEmojiRecords)
        }
    }

    /// Synchronous variant used by tests to populate in-memory state cleanly without race conditions.
    func startSync(
        migratingLauncherURL: URL? = nil,
        migratingEmojiRecords: [LegacyEmojiSeed] = []
    ) {
        ioQueue.sync {
            self.openAndLoad(
                migratingLauncherURL: migratingLauncherURL,
                migratingEmojiRecords: migratingEmojiRecords)
        }
    }

    func flush() {
        ioQueue.sync {}
    }

    func applyConfiguration(
        isEnabled: Bool,
        usesContext: Bool,
        excludedApps: [String],
        excludedPaths: [String]
    ) {
        let appSet = Set(excludedApps.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        let paths = excludedPaths.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        state.withLock { s in
            s.isEnabled = isEnabled
            s.usesContext = usesContext
            s.excludedApps = appSet
            s.excludedPaths = paths
        }
    }

    var revision: UInt64 {
        state.withLock { $0.revision }
    }

    func snapshot(for scope: LearningScope) -> LearningScopeSnapshot {
        state.withLock { s in
            guard s.isEnabled else { return LearningScopeSnapshot.empty(scope: scope) }
            return s.snapshots[scope] ?? LearningScopeSnapshot.empty(scope: scope)
        }
    }

    func isContextEnabled() -> Bool {
        state.withLock { $0.isEnabled && $0.usesContext }
    }

    /// Records a positive interaction immediately in RAM and persists asynchronously to SQLite.
    func recordInteraction(
        scope: LearningScope,
        itemKey: String,
        query: String?,
        signal: LearningSignalKind,
        path: String? = nil,
        context: LearningContext? = nil,
        at date: Date = Date()
    ) {
        let weight = signal.weight
        guard weight > 0, !itemKey.isEmpty else { return }
        let now = date.timeIntervalSinceReferenceDate
        let normQuery = query.map(SuffixQueryMatcher.normalize) ?? ""

        let outcome: (
            item: LearnedItemRecord,
            pair: LearnedQueryPairRecord?,
            clearedSkip: Bool,
            effectiveContext: LearningContext?,
            prunedQuery: String?
        )? = state.withLock { s in
            guard s.isEnabled else { return nil }
            if LearningRedaction.isExcluded(
                scope: scope, itemKey: itemKey, query: normQuery, path: path,
                bundleID: context?.frontmostBundleID,
                excludedApps: s.excludedApps, excludedPathPrefixes: s.excludedPaths)
            {
                return nil
            }
            var item = s.items[scope]?[itemKey] ?? LearnedItemRecord(
                scope: scope, itemKey: itemKey, totalWeight: 0, interactionCount: 0,
                lastUsedAt: now, decayedFrecency: 0, frecencyAnchor: now)
            item.record(weight: weight, at: now)
            s.items[scope, default: [:]][itemKey] = item

            var savedPair: LearnedQueryPairRecord?
            var prunedOldestQuery: String?
            var clearedSkip = false
            if !normQuery.isEmpty {
                var pairsForQuery = s.queryPairs[scope]?[normQuery] ?? []
                if let idx = pairsForQuery.firstIndex(where: { $0.itemKey == itemKey }) {
                    var existing = pairsForQuery[idx]
                    existing.score = existing.effectiveAffinity(at: now) + weight
                    existing.count += 1
                    existing.lastUsedAt = now
                    pairsForQuery[idx] = existing
                    savedPair = existing
                } else {
                    let created = LearnedQueryPairRecord(
                        scope: scope, normalizedQuery: normQuery, itemKey: itemKey,
                        score: weight, count: 1, lastUsedAt: now)
                    pairsForQuery.append(created)
                    savedPair = created
                }
                s.queryPairs[scope, default: [:]][normQuery] = pairsForQuery
                prunedOldestQuery = Self.pruneExcessQueries(
                    for: itemKey, in: &s.queryPairs[scope]!, maxPerItem: maxQueriesPerItem)

                if s.skipPenalties[scope]?[normQuery]?[itemKey] != nil {
                    s.skipPenalties[scope]?[normQuery]?.removeValue(forKey: itemKey)
                    clearedSkip = true
                }
            }

            let effectiveContext: LearningContext? = s.usesContext ? context : nil
            if let ctx = effectiveContext {
                var aff = s.contextAffinities[scope]?[itemKey] ?? LearnedContextAffinityRecord()
                if let bundle = ctx.frontmostBundleID,
                    !LearningRedaction.isExcluded(
                        scope: scope, itemKey: itemKey, bundleID: bundle,
                        excludedApps: s.excludedApps)
                {
                    aff.bundleHits[bundle, default: 0] += weight
                    if aff.bundleHits.count > maxBundlesPerItem,
                        let dropKey = aff.bundleHits.min(by: { lhs, rhs in
                            if lhs.value != rhs.value { return lhs.value < rhs.value }
                            return lhs.key < rhs.key
                        })?.key
                    {
                        aff.bundleHits.removeValue(forKey: dropKey)
                    }
                }
                aff.hourBucketHits[ctx.hourBucket, default: 0] += weight
                if ctx.isWeekend {
                    aff.weekendHits += weight
                } else {
                    aff.weekdayHits += weight
                }
                s.contextAffinities[scope, default: [:]][itemKey] = aff
            }

            s.snapshots[scope] = Self.buildSnapshot(scope: scope, from: s)
            s.revision &+= 1
            return (item, savedPair, clearedSkip, effectiveContext, prunedOldestQuery)
        }

        guard let outcome else { return }
        ioQueue.async { [weak self] in
            self?.persistInteraction(
                scope: scope, item: outcome.item, pair: outcome.pair,
                clearedSkipQuery: outcome.clearedSkip ? normQuery : nil,
                prunedQuery: outcome.prunedQuery, context: outcome.effectiveContext, weight: weight)
        }
    }

    /// Demotes items that sat above the chosen result for a non-empty query so mismatches flip quickly.
    func recordSkip(
        scope: LearningScope,
        query: String,
        skippedItemKeys: [String],
        chosenItemKey: String,
        at date: Date = Date()
    ) {
        let normQuery = SuffixQueryMatcher.normalize(query)
        guard !normQuery.isEmpty, !skippedItemKeys.isEmpty else { return }
        let now = date.timeIntervalSinceReferenceDate

        let updated: [LearnedSkipPenaltyRecord] = state.withLock { s in
            guard s.isEnabled else { return [] }
            if LearningRedaction.isExcluded(
                scope: scope, itemKey: chosenItemKey, query: normQuery,
                excludedApps: s.excludedApps, excludedPathPrefixes: s.excludedPaths)
            {
                return []
            }
            var saved: [LearnedSkipPenaltyRecord] = []
            for skipped in skippedItemKeys.prefix(3) where skipped != chosenItemKey {
                guard !LearningRedaction.isExcluded(
                    scope: scope, itemKey: skipped, query: normQuery,
                    excludedApps: s.excludedApps, excludedPathPrefixes: s.excludedPaths)
                else { continue }
                var record = s.skipPenalties[scope]?[normQuery]?[skipped] ?? LearnedSkipPenaltyRecord(
                    scope: scope, normalizedQuery: normQuery, skippedItemKey: skipped,
                    skipCount: 0, lastSkippedAt: now)
                record.skipCount = record.activePenalty(at: now) + 1.0
                record.lastSkippedAt = now
                s.skipPenalties[scope, default: [:]][normQuery, default: [:]][skipped] = record
                saved.append(record)
            }
            if !saved.isEmpty {
                s.snapshots[scope] = Self.buildSnapshot(scope: scope, from: s)
                s.revision &+= 1
            }
            return saved
        }
        guard !updated.isEmpty else { return }
        ioQueue.async { [weak self] in
            self?.persistSkips(updated)
        }
    }

    /// Removes missing or deleted file entries immediately without stalling disk search.
    func pruneItem(scope: LearningScope, itemKey: String) {
        let removed = state.withLock { s -> Bool in
            let hadItem = s.items[scope]?.removeValue(forKey: itemKey) != nil
            s.contextAffinities[scope]?.removeValue(forKey: itemKey)
            var mutatedPairs = false
            if var queryMap = s.queryPairs[scope] {
                for (q, list) in queryMap {
                    let filtered = list.filter { $0.itemKey != itemKey }
                    if filtered.count != list.count {
                        mutatedPairs = true
                        queryMap[q] = filtered.isEmpty ? nil : filtered
                    }
                }
                s.queryPairs[scope] = queryMap
            }
            if var skipMap = s.skipPenalties[scope] {
                for (q, var map) in skipMap where map.removeValue(forKey: itemKey) != nil {
                    mutatedPairs = true
                    skipMap[q] = map.isEmpty ? nil : map
                }
                s.skipPenalties[scope] = skipMap
            }
            guard hadItem || mutatedPairs else { return false }
            s.snapshots[scope] = Self.buildSnapshot(scope: scope, from: s)
            s.revision &+= 1
            return true
        }
        guard removed else { return }
        ioQueue.async { [weak self] in
            self?.deleteItemRows(scope: scope, itemKey: itemKey)
        }
    }

    func recentItemKeys(scope: LearningScope, limit: Int = 20) -> [String] {
        guard limit > 0 else { return [] }
        return state.withLock { s in
            guard s.isEnabled, let items = s.items[scope] else { return [] }
            return items.values
                .sorted { lhs, rhs in
                    let lUsed = lhs.lastUsedAt.isFinite ? lhs.lastUsedAt : -.greatestFiniteMagnitude
                    let rUsed = rhs.lastUsedAt.isFinite ? rhs.lastUsedAt : -.greatestFiniteMagnitude
                    if lUsed != rUsed { return lUsed > rUsed }
                    let lWeight = lhs.totalWeight.isFinite ? lhs.totalWeight : -.greatestFiniteMagnitude
                    let rWeight = rhs.totalWeight.isFinite ? rhs.totalWeight : -.greatestFiniteMagnitude
                    if lWeight != rWeight { return lWeight > rWeight }
                    return lhs.itemKey < rhs.itemKey
                }
                .prefix(limit)
                .map(\.itemKey)
        }
    }

    func reset(scope: LearningScope? = nil) {
        state.withLock { s in
            if let scope {
                s.items.removeValue(forKey: scope)
                s.queryPairs.removeValue(forKey: scope)
                s.skipPenalties.removeValue(forKey: scope)
                s.contextAffinities.removeValue(forKey: scope)
                s.snapshots[scope] = LearningScopeSnapshot.empty(scope: scope)
            } else {
                s.items.removeAll()
                s.queryPairs.removeAll()
                s.skipPenalties.removeAll()
                s.contextAffinities.removeAll()
                for sc in LearningScope.allCases {
                    s.snapshots[sc] = LearningScopeSnapshot.empty(scope: sc)
                }
            }
            s.revision &+= 1
        }
        ioQueue.async { [weak self] in
            self?.deleteScopeRows(scope)
        }
    }

    // MARK: - Snapshot & Cache Helpers

    private static func buildSnapshot(scope: LearningScope, from state: State) -> LearningScopeSnapshot {
        let items = state.items[scope] ?? [:]
        let pairs = state.queryPairs[scope] ?? [:]
        let skips = state.skipPenalties[scope] ?? [:]
        let ctx = state.contextAffinities[scope] ?? [:]
        let matcher = SuffixQueryMatcher(queries: Array(pairs.keys))
        return LearningScopeSnapshot(
            scope: scope, items: items, queryPairs: pairs, skipPenalties: skips,
            contextAffinities: ctx, queryMatcher: matcher)
    }

    private static func pruneExcessQueries(
        for itemKey: String,
        in queryMap: inout [String: [LearnedQueryPairRecord]],
        maxPerItem: Int
    ) -> String? {
        var occurrences: [(query: String, score: Double, lastUsed: Double)] = []
        for (q, list) in queryMap {
            for entry in list where entry.itemKey == itemKey {
                occurrences.append((q, entry.score, entry.lastUsedAt))
            }
        }
        guard occurrences.count > maxPerItem,
            let victim = occurrences.min(by: { lhs, rhs in
                let lScore = lhs.score.isFinite ? lhs.score : -.greatestFiniteMagnitude
                let rScore = rhs.score.isFinite ? rhs.score : -.greatestFiniteMagnitude
                if lScore != rScore { return lScore < rScore }
                let lUsed = lhs.lastUsed.isFinite ? lhs.lastUsed : -.greatestFiniteMagnitude
                let rUsed = rhs.lastUsed.isFinite ? rhs.lastUsed : -.greatestFiniteMagnitude
                if lUsed != rUsed { return lUsed < rUsed }
                return lhs.query < rhs.query
            })
        else { return nil }
        if var list = queryMap[victim.query] {
            list.removeAll { $0.itemKey == itemKey }
            queryMap[victim.query] = list.isEmpty ? nil : list
        }
        return victim.query
    }

    // MARK: - SQLite Lifecycle & Persistence

    private func openAndLoad(
        migratingLauncherURL: URL?,
        migratingEmojiRecords: [LegacyEmojiSeed]
    ) {
        guard !isStarted else { return }
        if db == nil {
            db = openDatabase(allowRecovery: true)
        }

        var loadedItems: [LearningScope: [String: LearnedItemRecord]] = [:]
        var loadedPairs: [LearningScope: [String: [LearnedQueryPairRecord]]] = [:]
        var loadedSkips: [LearningScope: [String: [String: LearnedSkipPenaltyRecord]]] = [:]
        var loadedContext: [LearningScope: [String: LearnedContextAffinityRecord]] = [:]

        if db != nil {
            let loadCodes = [
                loadItems(into: &loadedItems),
                loadPairs(into: &loadedPairs),
                loadSkips(into: &loadedSkips),
                loadContext(into: &loadedContext)
            ]
            if loadCodes.contains(where: Self.isCorruptionCode) {
                logger.error("Corrupt learning database detected during load; quarantining and resetting store.")
                closeDatabase()
                quarantineDatabaseFiles()
                loadedItems.removeAll()
                loadedPairs.removeAll()
                loadedSkips.removeAll()
                loadedContext.removeAll()
                db = openDatabase(allowRecovery: false)
            }
        }

        if loadedItems.isEmpty {
            seedLegacyData(
                launcherURL: migratingLauncherURL,
                emojiRecords: migratingEmojiRecords,
                items: &loadedItems,
                pairs: &loadedPairs)
        }

        let itemsCopy = loadedItems
        let pairsCopy = loadedPairs
        let skipsCopy = loadedSkips
        let contextCopy = loadedContext
        state.withLock { s in
            for (scope, dict) in itemsCopy {
                s.items[scope, default: [:]].merge(dict) { existing, _ in existing }
            }
            for (scope, qDict) in pairsCopy {
                s.queryPairs[scope, default: [:]].merge(qDict) { existing, _ in existing }
            }
            for (scope, sDict) in skipsCopy {
                s.skipPenalties[scope, default: [:]].merge(sDict) { existing, _ in existing }
            }
            for (scope, cDict) in contextCopy {
                s.contextAffinities[scope, default: [:]].merge(cDict) { existing, _ in existing }
            }
            for scope in LearningScope.allCases {
                s.snapshots[scope] = Self.buildSnapshot(scope: scope, from: s)
            }
            s.revision &+= 1
        }
        isStarted = true
    }

    private func openDatabase(allowRecovery: Bool) -> OpaquePointer? {
        let folder = dbURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openRC = sqlite3_open_v2(dbURL.path, &handle, flags, nil)
        guard openRC == SQLITE_OK, let opened = handle else {
            if let handle {
                let message = String(cString: sqlite3_errmsg(handle))
                logger.error("Failed opening learning SQLite (\(openRC)): \(message)")
                sqlite3_close_v2(handle)
            } else {
                logger.error("Failed opening learning SQLite (\(openRC))")
            }
            if allowRecovery && Self.isCorruptionCode(openRC) {
                quarantineDatabaseFiles()
                return openDatabase(allowRecovery: false)
            }
            return nil
        }

        sqlite3_busy_timeout(opened, Self.busyTimeoutMs)
        chmod(dbURL.path, 0o600)

        let schemaSQL = """
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS items(
                scope TEXT NOT NULL,
                item_key TEXT NOT NULL,
                total_weight REAL NOT NULL,
                interaction_count INTEGER NOT NULL,
                last_used_at REAL NOT NULL,
                decayed_frecency REAL NOT NULL,
                frecency_anchor REAL NOT NULL,
                PRIMARY KEY(scope, item_key)
            );
            CREATE TABLE IF NOT EXISTS query_pairs(
                scope TEXT NOT NULL,
                normalized_query TEXT NOT NULL,
                item_key TEXT NOT NULL,
                score REAL NOT NULL,
                count INTEGER NOT NULL,
                last_used_at REAL NOT NULL,
                PRIMARY KEY(scope, normalized_query, item_key)
            );
            CREATE TABLE IF NOT EXISTS skip_penalties(
                scope TEXT NOT NULL,
                normalized_query TEXT NOT NULL,
                skipped_item_key TEXT NOT NULL,
                skip_count REAL NOT NULL,
                last_skipped_at REAL NOT NULL,
                PRIMARY KEY(scope, normalized_query, skipped_item_key)
            );
            CREATE TABLE IF NOT EXISTS context_affinity(
                scope TEXT NOT NULL,
                item_key TEXT NOT NULL,
                ctx_type TEXT NOT NULL,
                ctx_key TEXT NOT NULL,
                weight REAL NOT NULL,
                PRIMARY KEY(scope, item_key, ctx_type, ctx_key)
            );
            """
        let setupRC = exec(schemaSQL, on: opened)
        if setupRC != SQLITE_OK {
            let message = String(cString: sqlite3_errmsg(opened))
            logger.error("Failed initializing learning SQLite schema (\(setupRC)): \(message)")
            sqlite3_close_v2(opened)
            if allowRecovery && Self.isCorruptionCode(setupRC) {
                quarantineDatabaseFiles()
                return openDatabase(allowRecovery: false)
            }
            return nil
        }
        return opened
    }

    private func closeDatabase() {
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    private func quarantineDatabaseFiles() {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        var suffixIndex = 0
        var quarantineBase: String
        repeat {
            let tag = suffixIndex == 0 ? "\(stamp)" : "\(stamp)-\(suffixIndex)"
            quarantineBase = "\(dbURL.path).corrupt-\(tag)"
            suffixIndex += 1
        } while ["", "-wal", "-shm"].contains(where: { fm.fileExists(atPath: quarantineBase + $0) })

        for ext in ["", "-wal", "-shm"] {
            let sourcePath = dbURL.path + ext
            guard fm.fileExists(atPath: sourcePath) else { continue }
            let destinationPath = quarantineBase + ext
            do {
                try fm.moveItem(atPath: sourcePath, toPath: destinationPath)
            } catch {
                logger.error("Failed quarantining learning database file \(sourcePath): \(error.localizedDescription)")
            }
        }
    }

    private static func isCorruptionCode(_ code: Int32) -> Bool {
        code == SQLITE_CORRUPT || code == SQLITE_NOTADB
    }

    private func seedLegacyData(
        launcherURL: URL?,
        emojiRecords: [LegacyEmojiSeed],
        items: inout [LearningScope: [String: LearnedItemRecord]],
        pairs: inout [LearningScope: [String: [LearnedQueryPairRecord]]]
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        let decay = log(2.0) / (10.0 * 86_400.0)
        var pendingItems: [LearnedItemRecord] = []
        var pendingPairs: [LearnedQueryPairRecord] = []

        if let launcherURL, let data = try? Data(contentsOf: launcherURL),
            let decoded = try? JSONDecoder().decode([String: LegacyLauncherVisit].self, from: data)
        {
            for (itemKey, visit) in decoded
            where !itemKey.isEmpty && !LearningRedaction.isExcluded(scope: .launcher, itemKey: itemKey) {
                let ts = visit.openedAt.timeIntervalSinceReferenceDate
                let delta = visit.anchor.timeIntervalSince(visit.openedAt)
                guard ts.isFinite, delta.isFinite else { continue }
                let raw = max(1.0, exp(min(decay * delta, 709.78)))
                let estCount = max(1, Int((raw / 100.0).rounded()))
                let decayed = max(1.0, raw / 100.0)
                let record = LearnedItemRecord(
                    scope: .launcher, itemKey: itemKey, totalWeight: Double(estCount),
                    interactionCount: estCount, lastUsedAt: ts,
                    decayedFrecency: decayed, frecencyAnchor: ts)
                items[.launcher, default: [:]][itemKey] = record
                pendingItems.append(record)
                for (offset, term) in visit.searchTerms.enumerated() {
                    let norm = SuffixQueryMatcher.normalize(term)
                    guard !norm.isEmpty,
                        !LearningRedaction.isExcluded(scope: .launcher, itemKey: itemKey, query: norm)
                    else { continue }
                    let pair = LearnedQueryPairRecord(
                        scope: .launcher, normalizedQuery: norm, itemKey: itemKey,
                        score: 1.0 + Double(offset) * 0.25, count: 1, lastUsedAt: ts)
                    pairs[.launcher, default: [:]][norm, default: []].append(pair)
                    pendingPairs.append(pair)
                }
            }
        }
        for emoji in emojiRecords where !emoji.glyph.isEmpty && emoji.count > 0 {
            let ts = emoji.lastUsed.timeIntervalSinceReferenceDate
            guard ts.isFinite else { continue }
            let record = LearnedItemRecord(
                scope: .emoji, itemKey: emoji.glyph, totalWeight: Double(emoji.count),
                interactionCount: emoji.count, lastUsedAt: ts,
                decayedFrecency: Double(emoji.count), frecencyAnchor: min(now, ts))
            items[.emoji, default: [:]][emoji.glyph] = record
            pendingItems.append(record)
        }

        guard !pendingItems.isEmpty || !pendingPairs.isEmpty else { return }
        runInTransaction {
            for record in pendingItems where !persistItem(record) { return false }
            for pair in pendingPairs where !persistPair(pair) { return false }
            return true
        }
    }

    private func loadItems(into target: inout [LearningScope: [String: LearnedItemRecord]]) -> Int32 {
        guard let db else { return SQLITE_ERROR }
        var stmt: OpaquePointer?
        let sql =
            "SELECT scope, item_key, total_weight, interaction_count, "
            + "last_used_at, decayed_frecency, frecency_anchor FROM items;"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else { return prepRC }
        defer { sqlite3_finalize(stmt) }
        var stepRC = sqlite3_step(stmt)
        while stepRC == SQLITE_ROW {
            if let rawScope = columnText(stmt, 0), let scope = LearningScope(rawValue: rawScope),
                let key = columnText(stmt, 1), !key.isEmpty,
                !LearningRedaction.isExcluded(scope: scope, itemKey: key)
            {
                let totalWeight = sqlite3_column_double(stmt, 2)
                let count = Int(sqlite3_column_int64(stmt, 3))
                let lastUsedAt = sqlite3_column_double(stmt, 4)
                let decayedFrecency = sqlite3_column_double(stmt, 5)
                let frecencyAnchor = sqlite3_column_double(stmt, 6)
                if totalWeight.isFinite, totalWeight >= 0, count >= 0,
                    lastUsedAt.isFinite, decayedFrecency.isFinite, decayedFrecency >= 0,
                    frecencyAnchor.isFinite
                {
                    target[scope, default: [:]][key] = LearnedItemRecord(
                        scope: scope, itemKey: key,
                        totalWeight: totalWeight, interactionCount: count,
                        lastUsedAt: lastUsedAt, decayedFrecency: decayedFrecency,
                        frecencyAnchor: frecencyAnchor)
                }
            }
            stepRC = sqlite3_step(stmt)
        }
        return stepRC
    }

    private func loadPairs(
        into target: inout [LearningScope: [String: [LearnedQueryPairRecord]]]
    ) -> Int32 {
        guard let db else { return SQLITE_ERROR }
        var stmt: OpaquePointer?
        let sql =
            "SELECT scope, normalized_query, item_key, score, count, last_used_at FROM query_pairs;"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else { return prepRC }
        defer { sqlite3_finalize(stmt) }
        var stepRC = sqlite3_step(stmt)
        while stepRC == SQLITE_ROW {
            if let rawScope = columnText(stmt, 0), let scope = LearningScope(rawValue: rawScope),
                let query = columnText(stmt, 1), !query.isEmpty,
                let key = columnText(stmt, 2), !key.isEmpty,
                !LearningRedaction.isExcluded(scope: scope, itemKey: key, query: query)
            {
                let score = sqlite3_column_double(stmt, 3)
                let count = Int(sqlite3_column_int64(stmt, 4))
                let lastUsedAt = sqlite3_column_double(stmt, 5)
                if score.isFinite, score >= 0, count >= 0, lastUsedAt.isFinite {
                    let rec = LearnedQueryPairRecord(
                        scope: scope, normalizedQuery: query, itemKey: key,
                        score: score, count: count, lastUsedAt: lastUsedAt)
                    target[scope, default: [:]][query, default: []].append(rec)
                }
            }
            stepRC = sqlite3_step(stmt)
        }
        return stepRC
    }

    private func loadSkips(
        into target: inout [LearningScope: [String: [String: LearnedSkipPenaltyRecord]]]
    ) -> Int32 {
        guard let db else { return SQLITE_ERROR }
        var stmt: OpaquePointer?
        let sql =
            "SELECT scope, normalized_query, skipped_item_key, skip_count, "
            + "last_skipped_at FROM skip_penalties;"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else { return prepRC }
        defer { sqlite3_finalize(stmt) }
        var stepRC = sqlite3_step(stmt)
        while stepRC == SQLITE_ROW {
            if let rawScope = columnText(stmt, 0), let scope = LearningScope(rawValue: rawScope),
                let query = columnText(stmt, 1), !query.isEmpty,
                let key = columnText(stmt, 2), !key.isEmpty,
                !LearningRedaction.isExcluded(scope: scope, itemKey: key, query: query)
            {
                let skipCount = sqlite3_column_double(stmt, 3)
                let lastSkippedAt = sqlite3_column_double(stmt, 4)
                if skipCount.isFinite, skipCount >= 0, lastSkippedAt.isFinite {
                    target[scope, default: [:]][query, default: [:]][key] =
                        LearnedSkipPenaltyRecord(
                            scope: scope, normalizedQuery: query, skippedItemKey: key,
                            skipCount: skipCount, lastSkippedAt: lastSkippedAt)
                }
            }
            stepRC = sqlite3_step(stmt)
        }
        return stepRC
    }

    private func loadContext(
        into target: inout [LearningScope: [String: LearnedContextAffinityRecord]]
    ) -> Int32 {
        guard let db else { return SQLITE_ERROR }
        var stmt: OpaquePointer?
        let sql = "SELECT scope, item_key, ctx_type, ctx_key, weight FROM context_affinity;"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else { return prepRC }
        defer { sqlite3_finalize(stmt) }
        var stepRC = sqlite3_step(stmt)
        while stepRC == SQLITE_ROW {
            if let rawScope = columnText(stmt, 0), let scope = LearningScope(rawValue: rawScope),
                let itemKey = columnText(stmt, 1), !itemKey.isEmpty,
                let ctype = columnText(stmt, 2), let ckey = columnText(stmt, 3),
                !LearningRedaction.isExcluded(
                    scope: scope, itemKey: itemKey, bundleID: ctype == "bundle" ? ckey : nil)
            {
                let weight = sqlite3_column_double(stmt, 4)
                if weight.isFinite, weight > 0 {
                    var aff = target[scope]?[itemKey] ?? LearnedContextAffinityRecord()
                    switch ctype {
                    case "bundle":
                        if !ckey.isEmpty { aff.bundleHits[ckey] = weight }
                    case "hour":
                        if let h = Int(ckey), (0...5).contains(h) { aff.hourBucketHits[h] = weight }
                    case "day":
                        if ckey == "weekend" {
                            aff.weekendHits = weight
                        } else if ckey == "weekday" {
                            aff.weekdayHits = weight
                        }
                    default: break
                    }
                    target[scope, default: [:]][itemKey] = aff
                }
            }
            stepRC = sqlite3_step(stmt)
        }
        return stepRC
    }

    private func persistInteraction(
        scope: LearningScope,
        item: LearnedItemRecord,
        pair: LearnedQueryPairRecord?,
        clearedSkipQuery: String?,
        prunedQuery: String?,
        context: LearningContext?,
        weight: Double
    ) {
        guard db != nil else { return }
        runInTransaction {
            guard persistItem(item) else { return false }
            if let pair, !persistPair(pair) { return false }
            if let clearedSkipQuery,
                !deleteSkip(scope: scope, query: clearedSkipQuery, itemKey: item.itemKey)
            {
                return false
            }
            if let prunedQuery,
                !deletePair(scope: scope, query: prunedQuery, itemKey: item.itemKey)
            {
                return false
            }
            if let context {
                if let bundle = context.frontmostBundleID,
                    !upsertContext(
                        scope: scope, itemKey: item.itemKey,
                        type: "bundle", key: bundle, delta: weight)
                {
                    return false
                }
                guard upsertContext(
                    scope: scope, itemKey: item.itemKey,
                    type: "hour", key: String(context.hourBucket), delta: weight)
                else { return false }
                guard upsertContext(
                    scope: scope, itemKey: item.itemKey, type: "day",
                    key: context.isWeekend ? "weekend" : "weekday", delta: weight)
                else { return false }
            }
            return true
        }
    }

    @discardableResult
    private func persistItem(_ item: LearnedItemRecord) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = """
            INSERT INTO items(scope, item_key, total_weight, interaction_count, last_used_at, decayed_frecency, frecency_anchor)
            VALUES(?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(scope, item_key) DO UPDATE SET
                total_weight=excluded.total_weight,
                interaction_count=excluded.interaction_count,
                last_used_at=excluded.last_used_at,
                decayed_frecency=excluded.decayed_frecency,
                frecency_anchor=excluded.frecency_anchor;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        guard bindText(stmt, 1, item.scope.rawValue),
            bindText(stmt, 2, item.itemKey),
            sqlite3_bind_double(stmt, 3, item.totalWeight) == SQLITE_OK,
            sqlite3_bind_int64(stmt, 4, Int64(item.interactionCount)) == SQLITE_OK,
            sqlite3_bind_double(stmt, 5, item.lastUsedAt) == SQLITE_OK,
            sqlite3_bind_double(stmt, 6, item.decayedFrecency) == SQLITE_OK,
            sqlite3_bind_double(stmt, 7, item.frecencyAnchor) == SQLITE_OK
        else { return false }
        return stepDone(stmt)
    }

    @discardableResult
    private func persistPair(_ pair: LearnedQueryPairRecord) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = """
            INSERT INTO query_pairs(scope, normalized_query, item_key, score, count, last_used_at)
            VALUES(?, ?, ?, ?, ?, ?)
            ON CONFLICT(scope, normalized_query, item_key) DO UPDATE SET
                score=excluded.score,
                count=excluded.count,
                last_used_at=excluded.last_used_at;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        guard bindText(stmt, 1, pair.scope.rawValue),
            bindText(stmt, 2, pair.normalizedQuery),
            bindText(stmt, 3, pair.itemKey),
            sqlite3_bind_double(stmt, 4, pair.score) == SQLITE_OK,
            sqlite3_bind_int64(stmt, 5, Int64(pair.count)) == SQLITE_OK,
            sqlite3_bind_double(stmt, 6, pair.lastUsedAt) == SQLITE_OK
        else { return false }
        return stepDone(stmt)
    }

    private func persistSkips(_ skips: [LearnedSkipPenaltyRecord]) {
        guard let db else { return }
        let sql = """
            INSERT INTO skip_penalties(scope, normalized_query, skipped_item_key, skip_count, last_skipped_at)
            VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(scope, normalized_query, skipped_item_key) DO UPDATE SET
                skip_count=excluded.skip_count,
                last_skipped_at=excluded.last_skipped_at;
            """
        runInTransaction {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return false
            }
            defer { sqlite3_finalize(stmt) }
            for rec in skips {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                guard bindText(stmt, 1, rec.scope.rawValue),
                    bindText(stmt, 2, rec.normalizedQuery),
                    bindText(stmt, 3, rec.skippedItemKey),
                    sqlite3_bind_double(stmt, 4, rec.skipCount) == SQLITE_OK,
                    sqlite3_bind_double(stmt, 5, rec.lastSkippedAt) == SQLITE_OK,
                    stepDone(stmt)
                else { return false }
            }
            return true
        }
    }

    @discardableResult
    private func upsertContext(
        scope: LearningScope, itemKey: String, type: String, key: String, delta: Double
    ) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = """
            INSERT INTO context_affinity(scope, item_key, ctx_type, ctx_key, weight)
            VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(scope, item_key, ctx_type, ctx_key) DO UPDATE SET
                weight=weight + excluded.weight;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        guard bindText(stmt, 1, scope.rawValue),
            bindText(stmt, 2, itemKey),
            bindText(stmt, 3, type),
            bindText(stmt, 4, key),
            sqlite3_bind_double(stmt, 5, delta) == SQLITE_OK
        else { return false }
        return stepDone(stmt)
    }

    @discardableResult
    private func deletePair(scope: LearningScope, query: String, itemKey: String) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = "DELETE FROM query_pairs WHERE scope=? AND normalized_query=? AND item_key=?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        guard bindText(stmt, 1, scope.rawValue),
            bindText(stmt, 2, query),
            bindText(stmt, 3, itemKey)
        else { return false }
        return stepDone(stmt)
    }

    @discardableResult
    private func deleteSkip(scope: LearningScope, query: String, itemKey: String) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql =
            "DELETE FROM skip_penalties WHERE scope=? AND normalized_query=? AND skipped_item_key=?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        guard bindText(stmt, 1, scope.rawValue),
            bindText(stmt, 2, query),
            bindText(stmt, 3, itemKey)
        else { return false }
        return stepDone(stmt)
    }

    private func deleteItemRows(scope: LearningScope, itemKey: String) {
        guard let db else { return }
        runInTransaction {
            for table in ["items", "query_pairs", "context_affinity"] {
                var stmt: OpaquePointer?
                let sql = "DELETE FROM \(table) WHERE scope=? AND item_key=?;"
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    return false
                }
                defer { sqlite3_finalize(stmt) }
                guard bindText(stmt, 1, scope.rawValue),
                    bindText(stmt, 2, itemKey),
                    stepDone(stmt)
                else { return false }
            }
            let delSQL = "DELETE FROM skip_penalties WHERE scope=? AND skipped_item_key=?;"
            var skipStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, delSQL, -1, &skipStmt, nil) == SQLITE_OK,
                let skipStmt
            else { return false }
            defer { sqlite3_finalize(skipStmt) }
            guard bindText(skipStmt, 1, scope.rawValue),
                bindText(skipStmt, 2, itemKey),
                stepDone(skipStmt)
            else { return false }
            return true
        }
    }

    private func deleteScopeRows(_ scope: LearningScope?) {
        guard let db else { return }
        let tables = ["items", "query_pairs", "skip_penalties", "context_affinity"]
        runInTransaction {
            for table in tables {
                if let scope {
                    var stmt: OpaquePointer?
                    let sql = "DELETE FROM \(table) WHERE scope=?;"
                    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                        let stmt
                    else { return false }
                    defer { sqlite3_finalize(stmt) }
                    guard bindText(stmt, 1, scope.rawValue), stepDone(stmt) else { return false }
                } else {
                    guard exec("DELETE FROM \(table);") == SQLITE_OK else { return false }
                }
            }
            return true
        }
    }

    @discardableResult
    private func runInTransaction(_ operations: () -> Bool) -> Bool {
        guard db != nil else { return false }
        guard exec("BEGIN IMMEDIATE;") == SQLITE_OK else { return false }
        if operations() {
            if exec("COMMIT;") == SQLITE_OK { return true }
            _ = exec("ROLLBACK;")
            return false
        }
        _ = exec("ROLLBACK;")
        return false
    }

    @discardableResult
    private func exec(_ sql: String) -> Int32 {
        guard let db else { return SQLITE_ERROR }
        return exec(sql, on: db)
    }

    private func exec(_ sql: String, on handle: OpaquePointer) -> Int32 {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let detail = errorMessage.map { String(cString: $0) } ?? "SQLite error \(rc)"
            logger.error("Learning SQLite exec failed (\(rc)): \(detail)")
            if let errorMessage { sqlite3_free(errorMessage) }
        }
        return rc
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) -> Bool {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT) == SQLITE_OK
    }

    private func stepDone(_ stmt: OpaquePointer) -> Bool {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE, let db {
            let detail = String(cString: sqlite3_errmsg(db))
            logger.error("Learning SQLite step failed (\(rc)): \(detail)")
        }
        return rc == SQLITE_DONE
    }

    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: cString)
    }
}
