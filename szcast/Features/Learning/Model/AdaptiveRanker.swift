import Foundation

/// Pure scoring combiner that merges lexical relevance, query habit, frecency, context, and skips.
enum AdaptiveRanker {
    struct ScoreBreakdown: Equatable, Sendable {
        let lexical: Double
        let queryAffinity: Double
        let frecency: Double
        let contextBoost: Double
        let skipPenalty: Double
        let total: Double
    }

    /// Computes a deterministic adaptive adjustment around any surface's base lexical score.
    static func boost(
        for itemKey: String,
        query: String,
        snapshot: LearningScopeSnapshot,
        context: LearningContext?,
        now: Double = Date().timeIntervalSinceReferenceDate,
        queryMatchBoost: Double = 2_400,
        frecencyScale: Double = 650,
        contextScale: Double = 320,
        skipScale: Double = 1_450
    ) -> ScoreBreakdown {
        let normQuery = SuffixQueryMatcher.normalize(query)
        let frecencyScore: Double
        if let item = snapshot.items[itemKey] {
            frecencyScore = log1p(item.effectiveFrecency(at: now)) * frecencyScale
        } else {
            frecencyScore = 0
        }

        var queryScore = 0.0
        var skipScore = 0.0
        if !normQuery.isEmpty {
            let matches = snapshot.queryMatcher.match(normQuery)
            for match in matches {
                if let pair = snapshot.queryPairs[match.query]?.first(where: { $0.itemKey == itemKey }) {
                    let strength = log1p(pair.effectiveAffinity(at: now)) * match.strength * queryMatchBoost
                    queryScore = max(queryScore, strength)
                }
            }
            if let exactPenalty = snapshot.skipPenalties[normQuery]?[itemKey] {
                skipScore = exactPenalty.activePenalty(at: now) * skipScale
            }
            for match in matches where match.query != normQuery && match.strength >= 0.72 {
                if let prefixPenalty = snapshot.skipPenalties[match.query]?[itemKey] {
                    skipScore = max(skipScore, prefixPenalty.activePenalty(at: now) * match.strength * skipScale * 0.65)
                }
            }
        }

        var contextScore = 0.0
        if let context, let aff = snapshot.contextAffinities[itemKey] {
            if let bundleID = context.frontmostBundleID, let bundleHits = aff.bundleHits[bundleID] {
                contextScore += min(1.0, log1p(bundleHits) / 3.0) * contextScale
            }
            if let hourHits = aff.hourBucketHits[context.hourBucket] {
                contextScore += min(0.5, log1p(hourHits) / 4.0) * contextScale * 0.5
            }
            let dayHits = context.isWeekend ? aff.weekendHits : aff.weekdayHits
            if dayHits > 0 {
                contextScore += min(0.3, log1p(dayHits) / 5.0) * contextScale * 0.3
            }
        }

        let total = queryScore + frecencyScore + contextScore - skipScore
        return ScoreBreakdown(
            lexical: 0,
            queryAffinity: queryScore,
            frecency: frecencyScore,
            contextBoost: contextScore,
            skipPenalty: skipScore,
            total: total)
    }

    /// Empty-state priority for surfaces that put recent/habitual items first without showing "Predictions".
    static func emptyStatePriority(
        for itemKey: String,
        snapshot: LearningScopeSnapshot,
        context: LearningContext?,
        now: Double = Date().timeIntervalSinceReferenceDate
    ) -> Double {
        guard let item = snapshot.items[itemKey] else { return 0 }
        let recencyAge = max(0, now - item.lastUsedAt)
        let recency = exp(-recencyAge / 172_800.0) * 1_000.0
        let frecency = log1p(item.effectiveFrecency(at: now)) * 420.0
        let ctx = boost(
            for: itemKey, query: "", snapshot: snapshot, context: context, now: now,
            frecencyScale: 0, contextScale: 240).contextBoost
        return recency + frecency + ctx
    }
}
