import Foundation

/// Test-only frozen full-sort reference copied from phase-start `LauncherOrder.swift`.
/// Never calls `LauncherOrder.ranked` or `LauncherOrder.byUsage`; used as the parity oracle
/// and benchmark-only stage-split instrumentation for Phase 4.
enum LauncherOrderReference {
    static let phaseStartCommit = "fa2001b925571d5818e76a0f240200627c7b1724"
    static let launcherOrderSourceSHA256 =
        "36ef3a60188398f639097b28a640257134f4cc7280d5c531e3ad043b8390261a"

    struct Query: Sendable {
        let latin: SearchText
        let typed: SearchText
        let term: String

        var isEmpty: Bool { typed.isEmpty }

        init(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            latin = SearchText(trimmed, transliterated: true)
            typed = SearchText(trimmed, transliterated: false)
            term = typed.string
        }

        init(_ query: LauncherOrder.Query) {
            latin = query.latin
            typed = query.typed
            term = query.term
        }
    }

    struct Signals: Sendable {
        var alias: SearchText?
        var usage: LauncherUsage
        var priority: Int
        var title: String
        var boostedTerms: Set<String> = []
        var acceptsArguments: Bool = false
        var adaptiveBoost: Double = 0
        var hasLearnedQueryMatch: Bool = false

        init(_ signals: LauncherOrder.Signals) {
            alias = signals.alias
            usage = signals.usage
            priority = signals.priority
            title = signals.title
            boostedTerms = signals.boostedTerms
            acceptsArguments = signals.acceptsArguments
            adaptiveBoost = signals.adaptiveBoost
            hasLearnedQueryMatch = signals.hasLearnedQueryMatch
        }
    }

    struct StageTimings: Sendable {
        let preparationMs: Double
        let matchingMs: Double
        let floorMs: Double
        let sortMs: Double
        let mapMs: Double

        var totalMs: Double {
            preparationMs + matchingMs + floorMs + sortMs + mapMs
        }
    }

    struct ProfiledResult<Item> {
        let items: [Item]
        let matchCount: Int
        let timings: StageTimings
    }

    static func ranked<Item>(
        _ items: [Item],
        rawQuery: String,
        sensitivity: SearchSensitivity,
        limit: Int,
        profile: (Item) -> SearchProfile,
        signals: (Item) -> LauncherOrder.Signals
    ) -> [Item] {
        ranked(
            items, query: Query(rawQuery), sensitivity: sensitivity, limit: limit,
            profile: profile, signals: signals)
    }

    static func ranked<Item>(
        _ items: [Item],
        query: LauncherOrder.Query,
        sensitivity: SearchSensitivity,
        limit: Int,
        profile: (Item) -> SearchProfile,
        signals: (Item) -> LauncherOrder.Signals
    ) -> [Item] {
        ranked(
            items, query: Query(query), sensitivity: sensitivity, limit: limit,
            profile: profile, signals: signals)
    }

    static func ranked<Item>(
        _ items: [Item],
        query: Query,
        sensitivity: SearchSensitivity,
        limit: Int,
        profile: (Item) -> SearchProfile,
        signals: (Item) -> LauncherOrder.Signals
    ) -> [Item] {
        guard !query.isEmpty, limit > 0 else { return [] }
        let scored = items.enumerated().compactMap { position, item -> (Item, Candidate)? in
            let refSignals = Signals(signals(item))
            guard
                let facts = Facts(
                    profile: profile(item), signals: refSignals, query: query,
                    sensitivity: sensitivity)
            else { return nil }
            return (item, Candidate(facts: facts, signals: refSignals, position: position))
        }
        let boostedFloor = scored.lazy
            .filter { $0.1.facts?.isBoosted == true }
            .map { max(1.0, finiteFrecency($0.1.signals.usage.frecency)) }
            .min()
        let length = query.latin.units.count
        return
            scored
            .sorted { orders($0.1, before: $1.1, length: length, boostedFloor: boostedFloor) }
            .prefix(limit)
            .map(\.0)
    }

    /// Benchmark-only stage-split measurement preserving exact `ranked` semantics.
    static func rankedProfiled<Item>(
        _ items: [Item],
        rawQuery: String,
        sensitivity: SearchSensitivity,
        limit: Int,
        profile: (Item) -> SearchProfile,
        signals: (Item) -> LauncherOrder.Signals
    ) -> ProfiledResult<Item> {
        let prepStart = ContinuousClock.now
        let query = Query(rawQuery)
        guard !query.isEmpty, limit > 0 else {
            let prepMs = milliseconds(from: prepStart, to: .now)
            return ProfiledResult(
                items: [],
                matchCount: 0,
                timings: StageTimings(
                    preparationMs: prepMs, matchingMs: 0, floorMs: 0, sortMs: 0, mapMs: 0))
        }
        var prepared: [(item: Item, profile: SearchProfile, signals: Signals)] = []
        prepared.reserveCapacity(items.count)
        for item in items {
            prepared.append((item, profile(item), Signals(signals(item))))
        }
        let prepMs = milliseconds(from: prepStart, to: .now)

        let matchStart = ContinuousClock.now
        var scored: [(Item, Candidate)] = []
        scored.reserveCapacity(prepared.count)
        for (position, entry) in prepared.enumerated() {
            guard
                let facts = Facts(
                    profile: entry.profile, signals: entry.signals, query: query,
                    sensitivity: sensitivity)
            else { continue }
            scored.append(
                (entry.item, Candidate(facts: facts, signals: entry.signals, position: position)))
        }
        let matchMs = milliseconds(from: matchStart, to: .now)

        let floorStart = ContinuousClock.now
        let boostedFloor = scored.lazy
            .filter { $0.1.facts?.isBoosted == true }
            .map { max(1.0, finiteFrecency($0.1.signals.usage.frecency)) }
            .min()
        let floorMs = milliseconds(from: floorStart, to: .now)

        let sortStart = ContinuousClock.now
        let length = query.latin.units.count
        let ordered = scored.sorted {
            orders($0.1, before: $1.1, length: length, boostedFloor: boostedFloor)
        }
        let sortMs = milliseconds(from: sortStart, to: .now)

        let mapStart = ContinuousClock.now
        let result = Array(ordered.prefix(limit).map(\.0))
        let mapMs = milliseconds(from: mapStart, to: .now)

        return ProfiledResult(
            items: result,
            matchCount: scored.count,
            timings: StageTimings(
                preparationMs: prepMs, matchingMs: matchMs, floorMs: floorMs,
                sortMs: sortMs, mapMs: mapMs))
    }

    static func byUsage<Item>(_ items: [Item], signals: (Item) -> LauncherOrder.Signals) -> [Item] {
        items.enumerated()
            .map {
                (
                    $0.element,
                    Candidate(facts: nil, signals: Signals(signals($0.element)), position: $0.offset)
                )
            }
            .sorted {
                let order = tiebreak($0.1, $1.1)
                return order != 0 ? order < 0 : $0.1.position < $1.1.position
            }
            .map(\.0)
    }

    private static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant)
        -> Double
    {
        let components = start.duration(to: end).components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }

    // MARK: - Frozen phase-start comparator & facts

    private struct Candidate {
        let facts: Facts?
        let signals: Signals
        let position: Int
    }

    private enum AliasHit: Equatable {
        case none
        case prefix
        case exact
    }

    private enum TermHit: Equatable {
        case none
        case exact(length: Int)
        case prefix(length: Int)
        case overbounds(length: Int)

        var strength: Int {
            switch self {
            case .none: 0
            case .overbounds: 1
            case .prefix: 2
            case .exact: 3
            }
        }

        var isExact: Bool { if case .exact = self { true } else { false } }
        var isPrefix: Bool { if case .prefix = self { true } else { false } }

        var isLongOverbounds: Bool {
            if case .overbounds(let length) = self {
                length >= LauncherOrderReference.overboundsFloor
            } else {
                false
            }
        }
    }

    private struct Facts {
        let alias: AliasHit
        let isBoosted: Bool
        let titleExact: Bool
        let title: Int
        let titlePrefix: Bool
        let subtitleExact: Bool
        let subtitle: Int
        let term: TermHit

        init?(profile: SearchProfile, signals: Signals, query: Query, sensitivity: SearchSensitivity) {
            let latinLength = query.latin.units.count
            let typedLength = query.typed.units.count
            alias = signals.alias.map { Self.aliasHit($0, query.typed) } ?? .none
            isBoosted = signals.boostedTerms.contains(query.term)
            let titleMatch = LauncherMatch.match(query.latin, in: profile.title)
            var alternateTitles = profile.alternateTitles
            if alias == .none, let text = signals.alias { alternateTitles.append(text) }
            let alternates = alternateTitles.map { LauncherMatch.match(query.typed, in: $0) }
            let subtitleMatch = profile.subtitle.flatMap { LauncherMatch.match(query.latin, in: $0) }

            func passes(_ outcome: LauncherMatch.Outcome?, _ length: Int) -> Bool {
                outcome.map { sensitivity.accepts($0, queryLength: length) } ?? false
            }
            let isPrefixWithArgument: Bool = {
                guard signals.acceptsArguments else { return false }
                if !profile.title.units.isEmpty && query.latin.units.count > profile.title.units.count {
                    if query.latin.units.starts(with: profile.title.units + [LauncherMatch.space]) {
                        return true
                    }
                }
                for alt in alternateTitles
                where !alt.units.isEmpty && query.typed.units.count > alt.units.count {
                    if query.typed.units.starts(with: alt.units + [LauncherMatch.space]) {
                        return true
                    }
                }
                return false
            }()

            let isMatching =
                alias != .none || passes(titleMatch, latinLength)
                || alternates.contains { passes($0, typedLength) } || passes(subtitleMatch, latinLength)
                || profile.keywords.contains {
                    passes(LauncherMatch.match(query.latin, in: $0), latinLength)
                }
                || isPrefixWithArgument
                || signals.hasLearnedQueryMatch
            guard isMatching else { return nil }

            titleExact = titleMatch == .exact || alternates.contains { $0 == .exact }
            let baseTitle = alternates.reduce(Self.value(titleMatch)) { max($0, Self.value($1)) }
            title = isPrefixWithArgument ? max(baseTitle, 1000) : baseTitle
            titlePrefix =
                profile.title.units.starts(with: query.latin.units)
                || alternateTitles.contains { $0.units.starts(with: query.typed.units) }
                || isPrefixWithArgument
            subtitleExact = subtitleMatch == .exact
            subtitle = Self.value(subtitleMatch)
            term = Self.termHit(signals.usage.searchTerms, query.latin.units)
        }

        private static func value(_ outcome: LauncherMatch.Outcome?) -> Int {
            outcome?.value ?? .min
        }

        private static func aliasHit(_ alias: SearchText, _ query: SearchText) -> AliasHit {
            let a = alias.units
            let q = query.units
            if a.count > q.count { return a.starts(with: q) ? .prefix : .none }
            return a == q ? .exact : .none
        }

        private static func termHit(_ terms: [String], _ query: [UInt16]) -> TermHit {
            var best = TermHit.none
            for term in terms.reversed() {
                let stored = Array(term.utf16)
                guard !stored.isEmpty else { continue }
                if stored.count > query.count {
                    guard stored.starts(with: query) else { continue }
                    if !best.isPrefix { best = .prefix(length: stored.count) }
                } else if stored.count == query.count {
                    if stored == query { return .exact(length: stored.count) }
                } else if query.starts(with: stored) {
                    let extra = query.count - stored.count
                    guard extra <= LauncherOrderReference.overboundsReach else { continue }
                    switch best {
                    case .none: best = .overbounds(length: stored.count)
                    case .overbounds(let length) where stored.count > length:
                        best = .overbounds(length: stored.count)
                    default: break
                    }
                }
            }
            return best
        }
    }

    private static let overboundsReach = 3
    private static let overboundsFloor = 3

    private static func orders(
        _ a: Candidate, before b: Candidate, length: Int, boostedFloor: Double?
    ) -> Bool {
        let order = compare(a, b, length: length, boostedFloor: boostedFloor)
        return order != 0 ? order < 0 : a.position < b.position
    }

    private static func compare(
        _ a: Candidate, _ b: Candidate, length: Int, boostedFloor: Double?
    ) -> Int {
        guard let x = a.facts, let y = b.facts else { return tiebreak(a, b) }
        if x.alias != y.alias, x.alias == .exact || y.alias == .exact {
            return x.alias == .exact ? -1 : 1
        }
        let aDemoted = finiteBoost(a.signals.adaptiveBoost) < -900
        let bDemoted = finiteBoost(b.signals.adaptiveBoost) < -900
        if aDemoted != bDemoted { return aDemoted ? 1 : -1 }
        if let boostedFloor {
            let aFrec = finiteFrecency(a.signals.usage.frecency)
            let bFrec = finiteFrecency(b.signals.usage.frecency)
            let aTier = x.isBoosted || (aFrec > 1 && aFrec > boostedFloor)
            let bTier = y.isBoosted || (bFrec > 1 && bFrec > boostedFloor)
            if aTier != bTier { return aTier ? -1 : 1 }
            if aTier && aFrec != bFrec { return descending(aFrec, bFrec) }
        }
        if length > 3, x.titleExact || y.titleExact {
            guard x.titleExact, y.titleExact else { return x.titleExact ? -1 : 1 }
            return first(termStrength(x.term, y.term), adaptiveOrFrecency(a, b)) ?? tiebreak(a, b)
        }
        if x.term.isExact || y.term.isExact {
            guard x.term.isExact, y.term.isExact else { return x.term.isExact ? -1 : 1 }
            return first(adaptiveOrFrecency(a, b)) ?? tiebreak(a, b)
        }
        if x.subtitleExact || y.subtitleExact {
            guard x.subtitleExact, y.subtitleExact else { return x.subtitleExact ? -1 : 1 }
            return first(adaptiveOrFrecency(a, b), descending(x.title, y.title)) ?? tiebreak(a, b)
        }
        if (x.alias == .prefix) != (y.alias == .prefix) { return x.alias == .prefix ? -1 : 1 }
        if x.term.isPrefix != y.term.isPrefix { return x.term.isPrefix ? -1 : 1 }
        if x.term.isPrefix, y.term.isPrefix, let order = first(adaptiveOrFrecency(a, b)) {
            return order
        }
        if x.term.isLongOverbounds != y.term.isLongOverbounds {
            return x.term.isLongOverbounds ? -1 : 1
        }
        if case .overbounds(let left) = x.term, case .overbounds(let right) = y.term,
            x.term.isLongOverbounds, left != right
        {
            return descending(left, right)
        }
        let order = first(
            descending(
                finiteBoost(a.signals.adaptiveBoost) >= 1_200,
                finiteBoost(b.signals.adaptiveBoost) >= 1_200),
            descending(max(x.title, x.subtitle), max(y.title, y.subtitle)), adaptiveOrFrecency(a, b),
            descending(x.title, y.title), descending(x.titlePrefix, y.titlePrefix),
            descending(a.signals.priority, b.signals.priority))
        return order ?? collate(a, b)
    }

    private static func tiebreak(_ a: Candidate, _ b: Candidate) -> Int {
        let aliased = descending(a.signals.alias != nil, b.signals.alias != nil)
        return first(
            adaptiveOrFrecency(a, b), aliased, descending(a.signals.priority, b.signals.priority))
            ?? collate(a, b)
    }

    private static func adaptiveOrFrecency(_ a: Candidate, _ b: Candidate) -> Int {
        let aBoost = finiteBoost(a.signals.adaptiveBoost)
        let bBoost = finiteBoost(b.signals.adaptiveBoost)
        if aBoost != 0 || bBoost != 0 {
            let aScore = finiteFrecency(a.signals.usage.frecency) + aBoost
            let bScore = finiteFrecency(b.signals.usage.frecency) + bBoost
            if aScore.isFinite, bScore.isFinite, aScore != bScore {
                return descending(aScore, bScore)
            }
        }
        return frecency(a, b)
    }

    private static func termStrength(_ x: TermHit, _ y: TermHit) -> Int {
        if x.strength != y.strength { return descending(x.strength, y.strength) }
        if case .overbounds(let left) = x, case .overbounds(let right) = y {
            return descending(left, right)
        }
        return 0
    }

    private static func frecency(_ a: Candidate, _ b: Candidate) -> Int {
        descending(finiteFrecency(a.signals.usage.frecency), finiteFrecency(b.signals.usage.frecency))
    }

    private static func finiteFrecency(_ value: Double) -> Double {
        value.isFinite ? value : 1
    }

    private static func finiteBoost(_ value: Double) -> Double {
        value.isFinite ? value : 0
    }

    private static func collate(_ a: Candidate, _ b: Candidate) -> Int {
        switch a.signals.title.localizedStandardCompare(b.signals.title) {
        case .orderedAscending: -1
        case .orderedDescending: 1
        case .orderedSame: 0
        }
    }

    private static func descending<Value: Comparable>(_ left: Value, _ right: Value) -> Int {
        left == right ? 0 : (left > right ? -1 : 1)
    }

    private static func descending(_ left: Bool, _ right: Bool) -> Int {
        left == right ? 0 : (left ? -1 : 1)
    }

    private static func first(_ orders: Int...) -> Int? {
        orders.first { $0 != 0 }
    }
}
