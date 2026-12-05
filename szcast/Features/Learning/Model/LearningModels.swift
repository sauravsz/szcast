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
        self.frontmostBundleID = frontmostBundleID
        self.hourBucket = min(max(hourBucket, 0), 5)
        self.isWeekend = isWeekend
    }

    static func capture(frontmostBundleID: String?, date: Date = Date(), calendar: Calendar = .current) -> Self {
        let components = calendar.dateComponents([.hour, .weekday], from: date)
        let hour = components.hour ?? 12
        let weekday = components.weekday ?? 2
        let isWeekend = weekday == 1 || weekday == 7
        return Self(
            frontmostBundleID: frontmostBundleID?.lowercased(),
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
        "keesz", "totp", ".kdbx", ".kdb", ".2fas", ".1pux", ".secrets.sealed"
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
            let expanded = (path as NSString).expandingTildeInPath
            let lowerPath = expanded.lowercased()
            if containsSensitiveToken(lowerPath) { return true }
            let ext = (expanded as NSString).pathExtension.lowercased()
            if blockedExtensions.contains(ext) { return true }
            let fileName = (expanded as NSString).lastPathComponent.lowercased()
            if blockedFileNames.contains(fileName) { return true }
            for prefix in excludedPathPrefixes where !prefix.isEmpty {
                let normPrefix = (prefix as NSString).expandingTildeInPath.lowercased()
                if lowerPath == normPrefix || lowerPath.hasPrefix(normPrefix.hasSuffix("/") ? normPrefix : normPrefix + "/") {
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
        let elapsed = max(0, now - frecencyAnchor)
        let recentDecay = exp(-elapsed / 604_800.0)
        let decayed = decayedFrecency * recentDecay
        let lifetimeFloor = log1p(Double(interactionCount)) * 0.35
        return max(decayed, lifetimeFloor)
    }

    mutating func record(weight: Double, at now: Double) {
        let elapsed = max(0, now - frecencyAnchor)
        let recentDecay = exp(-elapsed / 604_800.0)
        decayedFrecency = decayedFrecency * recentDecay + weight
        frecencyAnchor = now
        totalWeight += weight
        interactionCount += 1
        lastUsedAt = max(lastUsedAt, now)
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
        let elapsed = max(0, now - lastUsedAt)
        let recencyMultiplier = 0.55 + 0.45 * exp(-elapsed / 1_209_600.0)
        return score * recencyMultiplier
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
        let elapsed = max(0, now - lastSkippedAt)
        let decay = exp(-elapsed / 2_592_000.0)
        return skipCount * decay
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
