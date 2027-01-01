import Foundation

/// Ranked completion entry with Unicode-safe Character highlight ranges in `item.label`.
struct CompletionMatch: Equatable, Sendable {
    enum MatchedField: String, Equatable, Sendable {
        case label
        case key
        case description
        case none
    }

    let item: CompletionItem
    let score: Double
    let labelHighlights: [Range<Int>]
    let matchedField: MatchedField
}

/// Pure fuzzy ranker combining Unicode-safe lexical scoring with optional adaptive boosts.
enum CompletionFuzzyRanker {
    private struct FoldedChar {
        let scalar: Character
        let origIndex: Int
        let isSeparatorBoundary: Bool
        let isCamelBoundary: Bool
    }

    private struct FieldScore {
        let score: Double
        let ranges: [Range<Int>]
    }

    /// Ranks completion items against `query` using lexical relevance and optional learning boosts.
    static func rank(
        items: [CompletionItem],
        query: String,
        learningSnapshot: LearningScopeSnapshot? = nil,
        context: LearningContext? = nil,
        now: Double = Date().timeIntervalSinceReferenceDate,
        limit: Int = 100,
        caseSensitive: Bool = false
    ) -> [CompletionMatch] {
        guard limit > 0, !items.isEmpty else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return rankEmpty(
                items: items,
                learningSnapshot: learningSnapshot,
                context: context,
                now: now,
                limit: limit)
        }

        let needleRaw = Array(trimmed)
        let needleFolded = caseSensitive ? needleRaw : foldPlain(needleRaw)
        guard !needleFolded.isEmpty else {
            return rankEmpty(
                items: items,
                learningSnapshot: learningSnapshot,
                context: context,
                now: now,
                limit: limit)
        }

        let normQuery = SuffixQueryMatcher.normalize(trimmed)
        let precomputedMatches = learningSnapshot?.queryMatcher.match(normQuery)

        var matches: [CompletionMatch] = []
        matches.reserveCapacity(min(items.count, limit))

        for item in items {
            let labelHit = scoreField(
                text: item.label, needleRaw: needleRaw, needleFolded: needleFolded,
                caseSensitive: caseSensitive)
            let keyHit = scoreField(
                text: item.key, needleRaw: needleRaw, needleFolded: needleFolded,
                caseSensitive: caseSensitive)
            let descHit = item.description.flatMap {
                scoreField(
                    text: $0, needleRaw: needleRaw, needleFolded: needleFolded,
                    caseSensitive: caseSensitive)
            }

            let labelWeighted = labelHit.map { $0.score * 1.0 } ?? -Double.infinity
            let keyWeighted = keyHit.map { $0.score * 0.97 } ?? -Double.infinity
            let descWeighted = descHit.map { $0.score * 0.60 } ?? -Double.infinity

            let bestScore = max(labelWeighted, max(keyWeighted, descWeighted))
            guard bestScore.isFinite else { continue }

            let field: CompletionMatch.MatchedField
            if labelWeighted >= keyWeighted && labelWeighted >= descWeighted {
                field = .label
            } else if keyWeighted >= descWeighted {
                field = .key
            } else {
                field = .description
            }

            var totalScore = bestScore
            if item.isRecordableInLearning, let snapshot = learningSnapshot {
                let adaptive = AdaptiveRanker.boost(
                    for: item.id,
                    query: trimmed,
                    snapshot: snapshot,
                    context: context,
                    now: now,
                    normalizedQuery: normQuery,
                    precomputedMatches: precomputedMatches
                ).total
                if adaptive.isFinite {
                    totalScore += adaptive
                }
            }

            matches.append(
                CompletionMatch(
                    item: item,
                    score: totalScore,
                    labelHighlights: labelHit?.ranges ?? [],
                    matchedField: field))
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let cmp = lhs.item.label.localizedCaseInsensitiveCompare(rhs.item.label)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.item.id < rhs.item.id
        }
        return Array(matches.prefix(limit))
    }

    /// Matches `"@" + literalQuery` literally as a substring (case-sensitive when requested).
    static func filterLiteralAt(
        items: [CompletionItem],
        literalQuery: String,
        caseSensitive: Bool = false
    ) -> [CompletionMatch] {
        let rawNeedle = Array("@" + literalQuery)
        let needleFolded = caseSensitive ? rawNeedle : foldPlain(rawNeedle)
        guard !needleFolded.isEmpty else { return [] }

        var matches: [CompletionMatch] = []
        for item in items {
            let keyStart = substringStart(
                in: item.key, needleFolded: needleFolded, caseSensitive: caseSensitive)
            let labelHit = substringRanges(
                in: item.label, needleFolded: needleFolded, caseSensitive: caseSensitive)
            let expansionStart = item.expansion.flatMap {
                substringStart(in: $0, needleFolded: needleFolded, caseSensitive: caseSensitive)
            }
            let descStart = item.description.flatMap {
                substringStart(in: $0, needleFolded: needleFolded, caseSensitive: caseSensitive)
            }

            let score: Double
            let field: CompletionMatch.MatchedField
            if let start = keyStart {
                score = 4_000 - min(300, Double(start) * 2)
                field = .key
            } else if let hit = labelHit {
                score = 3_500 - min(300, Double(hit.start) * 2)
                field = .label
            } else if let start = expansionStart {
                score = 2_500 - min(300, Double(start) * 2)
                field = .none
            } else if let start = descStart {
                score = 1_500 - min(300, Double(start) * 2)
                field = .description
            } else {
                continue
            }

            matches.append(
                CompletionMatch(
                    item: item,
                    score: score,
                    labelHighlights: labelHit?.ranges ?? [],
                    matchedField: field))
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let cmp = lhs.item.label.localizedCaseInsensitiveCompare(rhs.item.label)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.item.id < rhs.item.id
        }
        return matches
    }

    private static func rankEmpty(
        items: [CompletionItem],
        learningSnapshot: LearningScopeSnapshot?,
        context: LearningContext?,
        now: Double,
        limit: Int
    ) -> [CompletionMatch] {
        var ranked: [(index: Int, match: CompletionMatch)] = []
        ranked.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            let score: Double
            if item.isRecordableInLearning, let snapshot = learningSnapshot {
                score = AdaptiveRanker.emptyStatePriority(
                    for: item.id, snapshot: snapshot, context: context, now: now)
            } else {
                score = 0
            }
            ranked.append((
                index: index,
                match: CompletionMatch(
                    item: item, score: score, labelHighlights: [], matchedField: .none)
            ))
        }
        ranked.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
            return lhs.index < rhs.index
        }
        return ranked.prefix(limit).map(\.match)
    }

    private static func scoreField(
        text: String,
        needleRaw: [Character],
        needleFolded: [Character],
        caseSensitive: Bool
    ) -> FieldScore? {
        guard !text.isEmpty else { return nil }
        let hayRaw = Array(text)
        let hayFolded = caseSensitive ? rawWithOrigins(hayRaw) : foldWithOrigins(hayRaw)
        let needleCount = needleFolded.count
        let hayCount = hayFolded.count
        guard hayCount >= needleCount, needleCount > 0 else { return nil }

        // 1. Exact match: [10_000, 10_020]
        if hayCount == needleCount && matchesAt(hayFolded, start: 0, needle: needleFolded) {
            let exactCaseBonus = hayRaw == needleRaw ? 20.0 : 0.0
            let ranges = mergeIndices(hayFolded.map(\.origIndex))
            return FieldScore(score: 10_000 + exactCaseBonus, ranges: ranges)
        }

        // 2. Prefix match: [8_000, 8_500]
        if matchesAt(hayFolded, start: 0, needle: needleFolded) {
            let coverage = Double(needleCount) / Double(max(hayCount, 1))
            let ranges = mergeIndices((0..<needleCount).map { hayFolded[$0].origIndex })
            return FieldScore(score: 8_000 + coverage * 500, ranges: ranges)
        }

        // 3. Contiguous matches ranked strictly: word-boundary > camelCase > substring
        var bestSeparatorStart: Int?
        var bestCamelStart: Int?
        var bestSubstringStart: Int?

        let maxStart = hayCount - needleCount
        if maxStart >= 1 {
            for start in 1...maxStart where matchesAt(hayFolded, start: start, needle: needleFolded) {
                let first = hayFolded[start]
                if first.isSeparatorBoundary && bestSeparatorStart == nil {
                    bestSeparatorStart = start
                    break
                } else if first.isCamelBoundary && bestCamelStart == nil {
                    bestCamelStart = start
                } else if bestSubstringStart == nil {
                    bestSubstringStart = start
                }
            }
        }

        let coverage = Double(needleCount) / Double(max(hayCount, 1))
        if let start = bestSeparatorStart {
            let score = 6_500 + coverage * 400 - min(200, Double(start) * 2)
            let ranges = mergeIndices((start..<(start + needleCount)).map { hayFolded[$0].origIndex })
            return FieldScore(score: score, ranges: ranges)
        }
        if let start = bestCamelStart {
            let score = 5_800 + coverage * 400 - min(200, Double(start) * 2)
            let ranges = mergeIndices((start..<(start + needleCount)).map { hayFolded[$0].origIndex })
            return FieldScore(score: score, ranges: ranges)
        }
        if let start = bestSubstringStart {
            let score = 4_800 + coverage * 400 - min(200, Double(start) * 2)
            let ranges = mergeIndices((start..<(start + needleCount)).map { hayFolded[$0].origIndex })
            return FieldScore(score: score, ranges: ranges)
        }

        // 4. Ordered subsequence match: strictly bounded within [500, 4_000]
        guard let positions = bestSubsequence(in: hayFolded, needle: needleFolded) else {
            return nil
        }
        var separatorHits = 0
        var camelHits = 0
        var consecutiveHits = 0
        var totalGap = 0
        for idx in positions.indices {
            let pos = positions[idx]
            if hayFolded[pos].isSeparatorBoundary {
                separatorHits += 1
            } else if hayFolded[pos].isCamelBoundary {
                camelHits += 1
            }
            if idx > 0 {
                let gap = pos - positions[idx - 1] - 1
                if gap == 0 {
                    consecutiveHits += 1
                } else {
                    totalGap += gap
                }
            }
        }
        let denom = Double(needleCount)
        let boundaryRatio = Double(separatorHits) / denom
        let camelRatio = Double(camelHits) / denom
        let consecutiveRatio = needleCount > 1 ? Double(consecutiveHits) / Double(needleCount - 1) : 0
        let gapRatio = Double(totalGap) / Double(max(hayCount, 1))
        let startRatio = Double(positions[0]) / Double(max(hayCount, 1))
        let rawSub = 1_000
            + boundaryRatio * 1_200
            + camelRatio * 800
            + consecutiveRatio * 600
            + coverage * 400
            - min(500, gapRatio * 200 + startRatio * 150)
        let clampedSub = min(4_000, max(500, rawSub))
        let ranges = mergeIndices(positions.map { hayFolded[$0].origIndex })
        return FieldScore(score: clampedSub, ranges: ranges)
    }

    /// Greedy boundary-preferring subsequence matcher returning indices into `hay`.
    private static func bestSubsequence(
        in hay: [FoldedChar],
        needle: [Character]
    ) -> [Int]? {
        var positions: [Int] = []
        positions.reserveCapacity(needle.count)
        var searchStart = 0

        for nIdx in needle.indices {
            let target = needle[nIdx]
            let remainingNeeded = needle.count - nIdx - 1
            let searchEnd = hay.count - remainingNeeded
            guard searchStart < searchEnd else { return nil }

            var chosen: Int?
            var chosenRank = -1
            for hIdx in searchStart..<searchEnd where hay[hIdx].scalar == target {
                let rank: Int
                if nIdx > 0 && hIdx == positions[nIdx - 1] + 1 {
                    rank = 4
                } else if hay[hIdx].isSeparatorBoundary {
                    rank = 3
                } else if hay[hIdx].isCamelBoundary {
                    rank = 2
                } else {
                    rank = 1
                }
                if rank > chosenRank {
                    chosenRank = rank
                    chosen = hIdx
                    if rank == 4 { break }
                }
            }
            guard let picked = chosen else { return nil }
            positions.append(picked)
            searchStart = picked + 1
        }
        return positions
    }

    private static func substringStart(
        in text: String,
        needleFolded: [Character],
        caseSensitive: Bool
    ) -> Int? {
        substringRanges(in: text, needleFolded: needleFolded, caseSensitive: caseSensitive)?.start
    }

    private static func substringRanges(
        in text: String,
        needleFolded: [Character],
        caseSensitive: Bool
    ) -> (start: Int, ranges: [Range<Int>])? {
        guard !text.isEmpty, !needleFolded.isEmpty else { return nil }
        let hayRaw = Array(text)
        let hayFolded = caseSensitive ? rawWithOrigins(hayRaw) : foldWithOrigins(hayRaw)
        guard hayFolded.count >= needleFolded.count else { return nil }
        let maxStart = hayFolded.count - needleFolded.count
        for start in 0...maxStart where matchesAt(hayFolded, start: start, needle: needleFolded) {
            let ranges = mergeIndices(
                (start..<(start + needleFolded.count)).map { hayFolded[$0].origIndex })
            return (start: start, ranges: ranges)
        }
        return nil
    }

    private static func matchesAt(
        _ hay: [FoldedChar],
        start: Int,
        needle: [Character]
    ) -> Bool {
        for offset in needle.indices where hay[start + offset].scalar != needle[offset] {
            return false
        }
        return true
    }

    private static func foldPlain(_ chars: [Character]) -> [Character] {
        var result: [Character] = []
        result.reserveCapacity(chars.count)
        for ch in chars {
            let folded = String(ch).folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            result.append(contentsOf: folded)
        }
        return result
    }

    private static func rawWithOrigins(_ chars: [Character]) -> [FoldedChar] {
        var result: [FoldedChar] = []
        result.reserveCapacity(chars.count)
        for (idx, ch) in chars.enumerated() {
            let isSep: Bool
            let isCamel: Bool
            if idx == 0 {
                isSep = true
                isCamel = false
            } else {
                let prev = chars[idx - 1]
                isSep = isSeparator(prev)
                isCamel = !isSep && isUppercaseChar(ch) && isLowerOrDigitChar(prev)
            }
            result.append(
                FoldedChar(
                    scalar: ch,
                    origIndex: idx,
                    isSeparatorBoundary: isSep,
                    isCamelBoundary: isCamel))
        }
        return result
    }

    private static func foldWithOrigins(_ chars: [Character]) -> [FoldedChar] {
        var result: [FoldedChar] = []
        result.reserveCapacity(chars.count)
        for (idx, ch) in chars.enumerated() {
            let isSep: Bool
            let isCamel: Bool
            if idx == 0 {
                isSep = true
                isCamel = false
            } else {
                let prev = chars[idx - 1]
                isSep = isSeparator(prev)
                isCamel = !isSep && isUppercaseChar(ch) && isLowerOrDigitChar(prev)
            }
            let folded = String(ch).folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            for (subIdx, foldedChar) in folded.enumerated() {
                result.append(
                    FoldedChar(
                        scalar: foldedChar,
                        origIndex: idx,
                        isSeparatorBoundary: subIdx == 0 && isSep,
                        isCamelBoundary: subIdx == 0 && isCamel))
            }
        }
        return result
    }

    private static func isSeparator(_ ch: Character) -> Bool {
        ch == "/" || ch == "\\" || ch == "-" || ch == "_"
            || ch == "." || ch == ":" || ch == " " || ch == "\t"
    }

    private static func isUppercaseChar(_ ch: Character) -> Bool {
        ch.unicodeScalars.first.map { CharacterSet.uppercaseLetters.contains($0) } ?? false
    }

    private static func isLowerOrDigitChar(_ ch: Character) -> Bool {
        ch.unicodeScalars.first.map {
            CharacterSet.lowercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0)
        } ?? false
    }

    private static func mergeIndices(_ indices: [Int]) -> [Range<Int>] {
        guard let first = indices.first else { return [] }
        var sorted = indices
        if sorted.count > 1 { sorted.sort() }
        var ranges: [Range<Int>] = []
        var start = sorted.first ?? first
        var end = start + 1
        for idx in sorted.dropFirst() {
            if idx < end {
                continue
            } else if idx == end {
                end += 1
            } else {
                ranges.append(start..<end)
                start = idx
                end = idx + 1
            }
        }
        ranges.append(start..<end)
        return ranges
    }
}
