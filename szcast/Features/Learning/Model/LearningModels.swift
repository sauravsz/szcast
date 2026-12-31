import Foundation

/// Searchable feature surface tracked by local adaptive ranking.
enum LearningScope: String, Codable, CaseIterable, Sendable {
    case launcher
    case file
    case menuSearch
    case snippet
    case quicklink
    case note
    case clipboard
    case emoji
    case window
    case actionMenu
    case contextualCompletion
}

/// Relative behavioral evidence weight of a user action.
enum LearningSignalKind: String, Codable, Sendable {
    case open
    case openWith
    case showInFinder
    case paste
    case pasteFile
    case dragOut
    case secondaryAction
    case copyFile
    case copyText
    case copyName
    case copyPath
    case quickLook
    case hotkey
    case passiveArrow

    var weight: Double {
        switch self {
        case .open, .openWith, .showInFinder, .paste: 1.0
        case .pasteFile, .dragOut: 0.9
        case .secondaryAction: 0.8
        case .copyFile, .copyText, .copyName, .copyPath: 0.6
        case .quickLook: 0.5
        case .hotkey: 0.35
        case .passiveArrow: 0.0
        }
    }
}

/// Lightweight local execution context captured at interaction time.
struct LearningContext: Hashable, Sendable {
    let frontmostBundleID: String?
    let hourBucket: Int
    let isWeekend: Bool

    init(frontmostBundleID: String? = nil, hourBucket: Int = 0, isWeekend: Bool = false) {
        let normalized = frontmostBundleID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.frontmostBundleID = normalized?.isEmpty == false ? normalized : nil
        self.hourBucket = min(max(hourBucket, 0), 5)
        self.isWeekend = isWeekend
    }

    static func capture(
        frontmostBundleID: String?,
        date: Date = Date(),
        calendar: Calendar = .current
    ) -> Self {
        let components = calendar.dateComponents([.hour, .weekday], from: date)
        let hour = min(max(components.hour ?? 12, 0), 23)
        let weekday = components.weekday ?? 2
        let isWeekend = weekday == 1 || weekday == 7
        return Self(
            frontmostBundleID: frontmostBundleID,
            hourBucket: hour / 4,
            isWeekend: isWeekend)
    }
}

/// Hard redaction and privacy gate keeping secrets, KeeSZ, and TOTP strictly out of learning.
enum LearningRedaction {
    private static let blockedExtensions: Set<String> = [
        "kdbx", "kdb", "2fas", "1pux"
    ]

    private static let blockedFileNames: Set<String> = [
        "accounts.json", ".secrets.sealed"
    ]

    private static let blockedSubstrings = [
        "keesz", "bitwarden", "totp", ".kdbx", ".kdb", ".2fas", ".1pux", ".secrets.sealed", "vault-cache.json"
    ]

    static func isExcluded(
        scope: LearningScope,
        itemKey: String,
        query: String? = nil,
        path: String? = nil,
        bundleID: String? = nil,
        excludedApps: Set<String> = [],
        excludedPathPrefixes: [String] = []
    ) -> Bool {
        let lowerItem = itemKey.lowercased()
        if containsSensitiveToken(lowerItem) { return true }
        if let query, containsSensitiveToken(query.lowercased()) { return true }
        if let bundleID {
            let lowerBundle = bundleID.lowercased()
            if containsSensitiveToken(lowerBundle) || excludedApps.contains(lowerBundle) {
                return true
            }
        }
        if let path {
            let expanded = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
            let lowerPath = expanded.lowercased()
            if containsSensitiveToken(lowerPath) { return true }
            let ext = (expanded as NSString).pathExtension.lowercased()
            if blockedExtensions.contains(ext) { return true }
            let fileName = (expanded as NSString).lastPathComponent.lowercased()
            if blockedFileNames.contains(fileName) { return true }
            for prefix in excludedPathPrefixes where !prefix.isEmpty {
                let rawPrefix = ((prefix as NSString).expandingTildeInPath as NSString)
                    .standardizingPath.lowercased()
                let cleanPrefix =
                    rawPrefix.count > 1 && rawPrefix.hasSuffix("/")
                    ? String(rawPrefix.dropLast()) : rawPrefix
                let boundary = cleanPrefix == "/" ? "/" : cleanPrefix + "/"
                if lowerPath == cleanPrefix || lowerPath.hasPrefix(boundary) {
                    return true
                }
            }
        }
        return false
    }

    private static func containsSensitiveToken(_ value: String) -> Bool {
        blockedSubstrings.contains { value.contains($0) }
    }
}

/// Aggregated item stats stored permanently in SQLite and cached for sub-millisecond scoring.
struct LearnedItemRecord: Equatable, Sendable {
    let scope: LearningScope
    let itemKey: String
    var totalWeight: Double
    var interactionCount: Int
    var lastUsedAt: Double
    var decayedFrecency: Double
    var frecencyAnchor: Double

    /// Projects decayed frecency forward to `now` using dual short/long half-lives without erasing lifetime hits.
    func effectiveFrecency(at now: Double) -> Double {
        let safeDecayed = (decayedFrecency.isFinite && decayedFrecency >= 0) ? decayedFrecency : 0
        let safeCount = max(0, interactionCount)
        let elapsed = (now.isFinite && frecencyAnchor.isFinite) ? max(0, now - frecencyAnchor) : 0
        let recentDecay = exp(-elapsed / 604_800.0)
        let decayed = safeDecayed * recentDecay
        let lifetimeFloor = log1p(Double(safeCount)) * 0.35
        let result = max(decayed, lifetimeFloor)
        return result.isFinite ? result : 0
    }

    mutating func record(weight: Double, at now: Double) {
        guard weight.isFinite, weight > 0, now.isFinite else { return }
        let safeDecayed = (decayedFrecency.isFinite && decayedFrecency >= 0) ? decayedFrecency : 0
        let elapsed = frecencyAnchor.isFinite ? max(0, now - frecencyAnchor) : 0
        let recentDecay = exp(-elapsed / 604_800.0)
        decayedFrecency = safeDecayed * recentDecay + weight
        frecencyAnchor = frecencyAnchor.isFinite ? max(frecencyAnchor, now) : now
        let safeTotal = (totalWeight.isFinite && totalWeight >= 0) ? totalWeight : 0
        totalWeight = safeTotal + weight
        interactionCount = max(0, interactionCount) + 1
        lastUsedAt = lastUsedAt.isFinite ? max(lastUsedAt, now) : now
    }
}

/// Query-to-item pairing score kept permanently so repeat shortcuts never vanish after 17 days.
struct LearnedQueryPairRecord: Equatable, Sendable {
    let scope: LearningScope
    let normalizedQuery: String
    let itemKey: String
    var score: Double
    var count: Int
    var lastUsedAt: Double

    func effectiveAffinity(at now: Double) -> Double {
        guard score.isFinite, score > 0 else { return 0 }
        let elapsed = (now.isFinite && lastUsedAt.isFinite) ? max(0, now - lastUsedAt) : 0
        let recencyMultiplier = 0.55 + 0.45 * exp(-elapsed / 1_209_600.0)
        let result = score * recencyMultiplier
        return result.isFinite ? result : 0
    }
}

/// Tracks repeated predictive mismatches where `chosenKey` beat `skippedKey` for a query.
struct LearnedSkipPenaltyRecord: Equatable, Sendable {
    let scope: LearningScope
    let normalizedQuery: String
    let skippedItemKey: String
    var skipCount: Double
    var lastSkippedAt: Double

    func activePenalty(at now: Double) -> Double {
        guard skipCount.isFinite, skipCount > 0 else { return 0 }
        let elapsed = (now.isFinite && lastSkippedAt.isFinite) ? max(0, now - lastSkippedAt) : 0
        let decay = exp(-elapsed / 2_592_000.0)
        let result = skipCount * decay
        return result.isFinite ? result : 0
    }
}

/// In-memory context weights per item (frontmost app bundle ID + time-of-day/weekend).
struct LearnedContextAffinityRecord: Equatable, Sendable {
    var bundleHits: [String: Double] = [:]
    var hourBucketHits: [Int: Double] = [:]
    var weekendHits: Double = 0
    var weekdayHits: Double = 0
}

/// Compact snapshot read off main/cache during search ranking passes without SQLite I/O on keystrokes.
struct LearningScopeSnapshot: Sendable {
    let scope: LearningScope
    let items: [String: LearnedItemRecord]
    let queryPairs: [String: [LearnedQueryPairRecord]]
    let skipPenalties: [String: [String: LearnedSkipPenaltyRecord]]
    let contextAffinities: [String: LearnedContextAffinityRecord]
    let queryMatcher: SuffixQueryMatcher

    static func empty(scope: LearningScope) -> Self {
        LearningScopeSnapshot(
            scope: scope, items: [:], queryPairs: [:], skipPenalties: [:],
            contextAffinities: [:], queryMatcher: SuffixQueryMatcher(queries: []))
    }
}
