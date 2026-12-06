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
    private let queryUnits: [[UInt16]]
    private let entries: [SuffixPointer]

    init(queries: [String]) {
        self.queries = queries
        let unitTable = queries.map { Array(Self.normalize($0).utf16) }
        self.queryUnits = unitTable
        var built: [SuffixPointer] = []
        built.reserveCapacity(queries.count * 4)
        for (index, units) in unitTable.enumerated() where !units.isEmpty {
            for offset in units.indices where !UTF16.isTrailSurrogate(units[offset]) {
                built.append(SuffixPointer(queryIndex: index, offset: offset))
            }
        }
        built.sort { lhs, rhs in
            Self.compareSuffix(
                lhs: unitTable[lhs.queryIndex], lhsOffset: lhs.offset,
                rhs: unitTable[rhs.queryIndex], rhsOffset: rhs.offset)
        }
        self.entries = built
    }

    /// Returns learned queries matching `rawQuery` via prefix, suffix substring, or small typo distance.
    func match(_ rawQuery: String, limit: Int = 24) -> [Entry] {
        guard limit > 0 else { return [] }
        let needle = Self.normalize(rawQuery)
        guard !needle.isEmpty, !entries.isEmpty else { return [] }
        let needleUnits = Array(needle.utf16)
        guard !needleUnits.isEmpty else { return [] }
        var scoresByQuery: [Int: Double] = [:]

        // Binary search the suffix array for exact prefix / substring matches in O(log M).
        var low = 0
        var high = entries.count
        while low < high {
            let mid = low + (high - low) / 2
            let ptr = entries[mid]
            if Self.comparePrefix(
                units: queryUnits[ptr.queryIndex], offset: ptr.offset, needle: needleUnits) < 0
            {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var cursor = low
        while cursor < entries.count {
            let ptr = entries[cursor]
            let storedUnits = queryUnits[ptr.queryIndex]
            guard Self.comparePrefix(
                units: storedUnits, offset: ptr.offset, needle: needleUnits) == 0
            else {
                break
            }
            let strength: Double
            if ptr.offset == 0 && storedUnits == needleUnits {
                strength = 1.0
            } else if ptr.offset == 0 {
                let coverage = min(
                    1.0, max(0.0, Double(needleUnits.count) / Double(max(storedUnits.count, 1))))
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
            for (qIndex, candUnits) in queryUnits.enumerated()
            where scoresByQuery[qIndex] == nil && !candUnits.isEmpty {
                if candUnits.first != needleUnits.first && candUnits.count > 4 { continue }
                if let dist = Self.boundedPrefixEditDistance(
                    needleUnits, candUnits, limit: maxDistance)
                {
                    let isFull = abs(candUnits.count - needleUnits.count) <= maxDistance
                    let base = dist == 1 ? 0.58 : 0.42
                    scoresByQuery[qIndex] = isFull ? base : base - 0.06
                }
            }
        }

        return scoresByQuery
            .map { Entry(query: queries[$0.key], strength: $0.value) }
            .sorted { lhs, rhs in
                if lhs.strength != rhs.strength { return lhs.strength > rhs.strength }
                return lhs.query < rhs.query
            }
            .prefix(limit)
            .map { $0 }
    }

    static func normalize(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compareSuffix(
        lhs: [UInt16], lhsOffset: Int, rhs: [UInt16], rhsOffset: Int
    ) -> Bool {
        var i = lhsOffset
        var j = rhsOffset
        while i < lhs.count, j < rhs.count {
            if lhs[i] != rhs[j] { return lhs[i] < rhs[j] }
            i += 1
            j += 1
        }
        return (lhs.count - lhsOffset) < (rhs.count - rhsOffset)
    }

    private static func comparePrefix(units: [UInt16], offset: Int, needle: [UInt16]) -> Int {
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
        guard limit >= 0, m >= 1, n >= max(1, m - limit) else { return nil }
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
