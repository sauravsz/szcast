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
        skipScale: Double = 1_450,
        normalizedQuery: String? = nil,
        precomputedMatches: [SuffixQueryMatcher.Entry]? = nil
    ) -> ScoreBreakdown {
        let safeNow = now.isFinite ? now : Date().timeIntervalSinceReferenceDate
        let safeQueryBoost = queryMatchBoost.isFinite ? queryMatchBoost : 0
        let safeFrecencyScale = frecencyScale.isFinite ? frecencyScale : 0
        let safeContextScale = contextScale.isFinite ? contextScale : 0
        let safeSkipScale = skipScale.isFinite ? skipScale : 0

        let normQuery = normalizedQuery ?? SuffixQueryMatcher.normalize(query)
        let frecencyScore: Double
        if let item = snapshot.items[itemKey] {
            let eff = item.effectiveFrecency(at: safeNow)
            let raw = (eff.isFinite && eff > 0) ? log1p(eff) * safeFrecencyScale : 0
            frecencyScore = raw.isFinite ? raw : 0
        } else {
            frecencyScore = 0
        }

        var queryScore = 0.0
        var skipScore = 0.0
        if !normQuery.isEmpty {
            let matches = precomputedMatches ?? snapshot.queryMatcher.match(normQuery)
            for match in matches where match.strength.isFinite && match.strength > 0 {
                for pair in snapshot.queryPairs[match.query] ?? [] where pair.itemKey == itemKey {
                    let aff = pair.effectiveAffinity(at: safeNow)
                    guard aff.isFinite, aff > 0 else { continue }
                    let strength = log1p(aff) * match.strength * safeQueryBoost
                    if strength.isFinite {
                        queryScore = max(queryScore, strength)
                    }
                }
            }
            if let exactPenalty = snapshot.skipPenalties[normQuery]?[itemKey] {
                let penalty = exactPenalty.activePenalty(at: safeNow) * safeSkipScale
                if penalty.isFinite, penalty > 0 { skipScore = penalty }
            }
            for match in matches
            where match.query != normQuery && match.strength.isFinite && match.strength >= 0.72 {
                if let prefixPenalty = snapshot.skipPenalties[match.query]?[itemKey] {
                    let penalty =
                        prefixPenalty.activePenalty(at: safeNow) * match.strength * safeSkipScale
                        * 0.65
                    if penalty.isFinite {
                        skipScore = max(skipScore, penalty)
                    }
                }
            }
        }

        var contextScore = 0.0
        if let context, let aff = snapshot.contextAffinities[itemKey] {
            if let bundleID = context.frontmostBundleID,
                let bundleHits = aff.bundleHits[bundleID],
                bundleHits.isFinite, bundleHits > 0
            {
                let delta = min(1.0, log1p(bundleHits) / 3.0) * safeContextScale
                if delta.isFinite { contextScore += delta }
            }
            if let hourHits = aff.hourBucketHits[context.hourBucket],
                hourHits.isFinite, hourHits > 0
            {
                let delta = min(0.5, log1p(hourHits) / 4.0) * safeContextScale * 0.5
                if delta.isFinite { contextScore += delta }
            }
            let dayHits = context.isWeekend ? aff.weekendHits : aff.weekdayHits
            if dayHits.isFinite, dayHits > 0 {
                let delta = min(0.3, log1p(dayHits) / 5.0) * safeContextScale * 0.3
                if delta.isFinite { contextScore += delta }
            }
        }

        let rawTotal = queryScore + frecencyScore + contextScore - skipScore
        let total = rawTotal.isFinite ? rawTotal : 0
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
        let safeNow = now.isFinite ? now : Date().timeIntervalSinceReferenceDate
        let recency: Double
        if item.lastUsedAt.isFinite {
            let recencyAge = max(0, safeNow - item.lastUsedAt)
            recency = exp(-recencyAge / 172_800.0) * 1_000.0
        } else {
            recency = 0
        }
        let eff = item.effectiveFrecency(at: safeNow)
        let frecency = (eff.isFinite && eff > 0) ? log1p(eff) * 420.0 : 0
        let ctx = boost(
            for: itemKey, query: "", snapshot: snapshot, context: context, now: safeNow,
            frecencyScale: 0, contextScale: 240).contextBoost
        let total = recency + frecency + ctx
        return total.isFinite ? total : 0
    }
}
