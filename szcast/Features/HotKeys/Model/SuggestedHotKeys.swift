import Foundation

struct SuggestedHotKeyCandidate: Sendable, Equatable {
    let id: String
    let title: String
    let entryKey: String
    let action: HotKeyAction
}

struct SuggestedHotKey: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let action: HotKeyAction
    let frecency: Double
}

/// Ranks unbound launcher entries by real local frecency so Settings can suggest useful shortcuts.
enum SuggestedHotKeys {
    static func rank(
        candidates: [SuggestedHotKeyCandidate],
        visits: [String: LauncherVisit],
        boundActions: Set<HotKeyAction>,
        now: Date = Date(),
        limit: Int = 6
    ) -> [SuggestedHotKey] {
        guard limit > 0, !visits.isEmpty else { return [] }
        var ranked: [SuggestedHotKey] = []
        ranked.reserveCapacity(candidates.count)
        for candidate in candidates {
            guard !boundActions.contains(candidate.action),
                let visit = visits[candidate.entryKey]
            else { continue }
            let score = LauncherRankingStore.frecency(anchor: visit.anchor, at: now)
            guard score > 1.05 else { continue }
            ranked.append(
                SuggestedHotKey(
                    id: candidate.id,
                    title: candidate.title,
                    action: candidate.action,
                    frecency: score))
        }
        ranked.sort { lhs, rhs in
            if abs(lhs.frecency - rhs.frecency) > 0.001 {
                return lhs.frecency > rhs.frecency
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return Array(ranked.prefix(limit))
    }
}
