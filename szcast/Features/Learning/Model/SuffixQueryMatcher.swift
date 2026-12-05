import Foundation

/// Cotypist/TabType-inspired compact suffix & bounded-typo matcher over learned query history.
struct SuffixQueryMatcher: Sendable {
    struct Entry: Equatable, Sendable {
        let query: String
        let strength: Double
    }

    private struct SuffixPointer: Sendable {
        let queryIndex: Int
        let offset: Int
    }

    private let queries: [String]
    private let entries: [SuffixPointer]

    init(queries: [String]) {
        self.queries = queries
        var built: [SuffixPointer] = []
        built.reserveCapacity(queries.count * 4)
        for (index, q) in queries.enumerated() where !q.isEmpty {
            let units = Array(q.utf16)
            for offset in units.indices {
                built.append(SuffixPointer(queryIndex: index, offset: offset))
            }
        }
        built.sort { lhs, rhs in
            Self.compareSuffix(
                lhs: queries[lhs.queryIndex], lhsOffset: lhs.offset,
                rhs: queries[rhs.queryIndex], rhsOffset: rhs.offset)
        }
        self.entries = built
    }

    /// Returns learned queries matching `rawQuery` via prefix, suffix substring, or small typo distance.
    func match(_ rawQuery: String, limit: Int = 24) -> [Entry] {
        let needle = Self.normalize(rawQuery)
        guard !needle.isEmpty, !queries.isEmpty else { return [] }
        let needleUnits = Array(needle.utf16)
        var scoresByQuery: [Int: Double] = [:]

        // Binary search the suffix array for exact prefix / substring matches in O(log M).
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            let ptr = entries[mid]
            if Self.comparePrefix(query: queries[ptr.queryIndex], offset: ptr.offset, needle: needleUnits) < 0 {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var cursor = low
        while cursor < entries.count {
            let ptr = entries[cursor]
            guard Self.comparePrefix(query: queries[ptr.queryIndex], offset: ptr.offset, needle: needleUnits) == 0 else {
                break
            }
            let stored = queries[ptr.queryIndex]
            let strength: Double
            if stored == needle {
                strength = 1.0
            } else if ptr.offset == 0 {
                let coverage = Double(needle.count) / Double(max(stored.count, 1))
                strength = 0.72 + 0.25 * coverage
            } else {
                strength = 0.52
            }
            scoresByQuery[ptr.queryIndex] = max(scoresByQuery[ptr.queryIndex] ?? 0, strength)
            cursor += 1
        }

        // Bounded edit-distance fallback for typos on queries >= 3 chars (checks full query and prefixes).
        if needleUnits.count >= 3 && scoresByQuery.count < limit {
            let maxDistance = needleUnits.count >= 6 ? 2 : 1
            for (qIndex, candidate) in queries.enumerated() where scoresByQuery[qIndex] == nil {
                let candUnits = Array(candidate.utf16)
                if candUnits.first != needleUnits.first && candUnits.count > 4 { continue }
                if let dist = Self.boundedPrefixEditDistance(needleUnits, candUnits, limit: maxDistance) {
                    let isFull = abs(candUnits.count - needleUnits.count) <= maxDistance
                    let base = dist == 1 ? 0.58 : 0.42
                    scoresByQuery[qIndex] = isFull ? base : base - 0.06
                }
            }
        }

        return scoresByQuery
            .map { Entry(query: queries[$0.key], strength: $0.value) }
            .sorted { $0.strength > $1.strength }
            .prefix(limit)
            .map { $0 }
    }

    static func normalize(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compareSuffix(lhs: String, lhsOffset: Int, rhs: String, rhsOffset: Int) -> Bool {
        let a = Array(lhs.utf16)
        let b = Array(rhs.utf16)
        var i = lhsOffset
        var j = rhsOffset
        while i < a.count, j < b.count {
            if a[i] != b[j] { return a[i] < b[j] }
            i += 1
            j += 1
        }
        return (a.count - lhsOffset) < (b.count - rhsOffset)
    }

    private static func comparePrefix(query: String, offset: Int, needle: [UInt16]) -> Int {
        let units = Array(query.utf16)
        var i = offset
        var j = 0
        while j < needle.count {
            if i >= units.count { return -1 }
            if units[i] != needle[j] { return units[i] < needle[j] ? -1 : 1 }
            i += 1
            j += 1
        }
        return 0
    }

    private static func boundedPrefixEditDistance(_ a: [UInt16], _ b: [UInt16], limit: Int) -> Int? {
        let m = a.count
        let n = min(b.count, m + limit)
        guard m >= 1, n >= max(1, m - limit) else { return nil }
        var prevPrev = Array(0...n)
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            var minRow = curr[0]
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    curr[j] = min(curr[j], prevPrev[j - 2] + 1)
                }
                minRow = min(minRow, curr[j])
            }
            if minRow > limit { return nil }
            prevPrev = prev
            prev = curr
        }
        if abs(b.count - m) <= limit && prev[n] <= limit {
            return prev[n]
        }
        let startK = max(1, m - limit)
        let bestPrefix = (startK...n).map { prev[$0] }.min() ?? Int.max
        return bestPrefix <= limit ? bestPrefix : nil
    }
}
