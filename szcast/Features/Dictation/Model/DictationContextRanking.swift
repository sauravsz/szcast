import Foundation

/// Shadow-only comparison. The caller retains the uncached baseline and all insertion decisions.
enum DictationContextRanking {
    typealias Policy = DictationSourcePolicy
    typealias Extractor = DictationVocabularyExtractor
    static let tokenLimit = 64
    static let laneLimit = 128
    static let resultLimit = 400

    struct Request: Sendable, Equatable {
        let recording: UUID
        let target: UUID
        let query: UUID
        let policyRevision: UInt64
        let generation: Int64
    }

    enum Match: Int, CaseIterable, Sendable {
        case phonetic = 1, prefix, exact
    }

    // A link is counted once, after direct and ordinary same-project evidence.
    enum Proximity: Int, Sendable {
        case repository, linked, project, document
    }

    struct Hit: Sendable, Equatable {
        let spelling: String
        let match: Match
        let proximity: Proximity
    }

    struct Evidence: Sendable {
        let request: Request
        let document: Policy.DocumentID
        let project: Policy.ProjectID
        let hits: [Hit]
    }

    struct Candidate: Sendable, Equatable {
        let spelling: String
        var aliases: [String]
        var id: String { normalized(spelling) }

        init(_ spelling: String, aliases: [String] = []) {
            self.spelling = spelling
            self.aliases = aliases
        }
    }

    struct Comparison: Sendable {
        let request: Request
        let ordered: [Candidate]

        func accepted(for current: Request) -> [Candidate]? {
            request == current && !Task.isCancelled ? ordered : nil
        }
    }

    struct Inputs: Sendable {
        let request: Request
        // Already eligible, ordered output of the existing hint or recovery path, not raw entries.
        let baseline: [Candidate]
        let entries: [String: DictationWordEntry]
        let protectedKeys: Set<String>
        let blockedKeys: Set<String>
        let ambiguousKeys: Set<String>
        let activeBundleID: String?
        let now: Date
        let isCommonWord: @Sendable (String) -> Bool
        let phoneticKey: @Sendable (String) -> String
    }

    static func normalized(_ value: String) -> String {
        Extractor.sanitizeTerm(value).lowercased().precomposedStringWithCanonicalMapping
    }

    // Work backwards through a bounded suffix. Join adjacent words only within the same input.
    static func tokens(from text: String) -> [String] {
        let bytes = text.utf8.suffix(8192).drop(while: { $0 & 0xc0 == 0x80 })
        guard let suffix = String(bytes: bytes, encoding: .utf8) else { return [] }
        let words = suffix.lowercased().precomposedStringWithCanonicalMapping
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        var seen = Set<String>()
        var result: [String] = []
        for end in words.indices.reversed() {
            var word = ""
            for start in stride(from: end, through: max(0, end - 2), by: -1) {
                word = words[start] + word
                guard word.utf8.count <= 128 else { break }
                if seen.insert(word).inserted { result.append(word) }
                if result.count == tokenLimit { return result }
            }
        }
        return result
    }

    private struct Ranked {
        var candidate: Candidate
        var match: Match
        var proximity: Proximity
        var score: Double

        static func precedes(_ lhs: Ranked, _ rhs: Ranked) -> Bool {
            if lhs.match != rhs.match { return lhs.match.rawValue > rhs.match.rawValue }
            if lhs.proximity != rhs.proximity { return lhs.proximity.rawValue > rhs.proximity.rawValue }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.candidate.spelling != rhs.candidate.spelling { return lhs.candidate.spelling < rhs.candidate.spelling }
            return lhs.candidate.id < rhs.candidate.id
        }
    }

    private struct LexicalQuery {
        let exact: Set<String>
        let prefixes: Set<String>
        let phonetic: Set<String>
        let key: @Sendable (String) -> String

        init(_ tokens: [String], key: @escaping @Sendable (String) -> String) {
            exact = Set(tokens.prefix(tokenLimit))
            let words = exact.filter { $0.count >= 3 }
            prefixes = Set(words.map { String($0.prefix(3)) })
            phonetic = Set(words.map(key).filter { $0.count >= 2 })
            self.key = key
        }

        private static func wholeTerm(_ value: String) -> String {
            let clean = normalized(value)
            let joined = clean.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined()
            return joined.isEmpty ? clean : joined
        }

        func match(_ candidate: Candidate) -> Match? {
            var best: Match?
            for value in [candidate.spelling] + candidate.aliases {
                let target = Self.wholeTerm(value)
                for word in tokens(from: value) {
                    if exact.contains(word), word == target { return .exact }
                    guard word.count >= 3 else { continue }
                    if prefixes.contains(String(word.prefix(3))) { best = .prefix }
                    if best == nil && phonetic.contains(key(word)) { best = .phonetic }
                }
            }
            return best
        }
    }

    private static func eligible(_ word: String, inputs: Inputs) -> Bool {
        let id = normalized(word)
        let parts = word.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !id.isEmpty, !parts.isEmpty, !inputs.blockedKeys.contains(id), !inputs.blockedKeys.contains("→" + id),
              !inputs.ambiguousKeys.contains(id), !Extractor.isSensitiveTextOrPath(word),
              !Extractor.looksLikeSecretValue(word),
              !parts.contains(where: { Extractor.looksLikeNoiseOrHashToken($0) }) else { return false }
        guard word.count >= 4 || (word.count == 3 && !word.contains(where: \.isLowercase)
            && word.filter(\.isUppercase).count >= 2) else { return false }
        return !parts.allSatisfy { Extractor.isGenericEnglishTerm($0, isCommonEnglishWord: inputs.isCommonWord) }
    }

    private static func clean(_ value: Candidate, inputs: Inputs) -> Candidate? {
        let id = value.id
        let blocked = inputs.blockedKeys
        guard !id.isEmpty, !blocked.contains(id), !blocked.contains("→" + id) else { return nil }
        var seen = Set<String>()
        let aliases = value.aliases.filter {
            let key = normalized($0)
            return !key.isEmpty && !blocked.contains(key) && !blocked.contains("→" + key)
                && !blocked.contains(key + "→" + id) && seen.insert(key).inserted
        }
        return Candidate(value.spelling, aliases: aliases)
    }

    static func compare(
        _ inputs: Inputs, tokens: [String], evidence: Evidence?, current: Request
    ) -> Comparison? {
        guard inputs.request == current, !Task.isCancelled else { return nil }
        let prior = inputs.baseline.prefix(resultLimit)
        let baseline = inputs.blockedKeys.isEmpty ? Array(prior) : prior.compactMap { clean($0, inputs: inputs) }
        let fallback = Comparison(request: inputs.request, ordered: baseline)
        guard let evidence else { return fallback }
        guard evidence.request == current else { return nil }
        guard !tokens.isEmpty, !evidence.hits.isEmpty else { return fallback }
        let query = LexicalQuery(tokens, key: inputs.phoneticKey)
        var protected = inputs.protectedKeys
        for value in baseline {
            if let entry = inputs.entries[value.id], entry.editLearnCount > 0 || entry.sources.contains(.learned)
                || entry.confirmationCount >= 2 || entry.sources.contains(.screen) {
                protected.insert(value.id)
            }
        }
        var ranked: [String: Ranked] = [:]
        for hit in evidence.hits.prefix(laneLimit * Match.allCases.count) {
            guard !Task.isCancelled else { return nil }
            let id = normalized(hit.spelling)
            guard !protected.contains(id), eligible(hit.spelling, inputs: inputs) else { continue }
            let entry = inputs.entries[id]
            let score = entry?.relevanceScore(activeBundleID: inputs.activeBundleID, now: inputs.now) ?? 0
            let candidate = Candidate(hit.spelling)
            guard let match = query.match(candidate) else { continue }
            let proposed = Ranked(candidate: candidate, match: match, proximity: hit.proximity, score: score)
            if let old = ranked[id], !Ranked.precedes(proposed, old) { continue }
            ranked[id] = proposed
        }
        guard !ranked.isEmpty else { return fallback }
        var priority: [Candidate] = []
        var untouched: [Candidate] = []
        for value in baseline {
            guard !Task.isCancelled else { return nil }
            let id = value.id
            if protected.contains(id) {
                priority.append(value)
                continue
            }
            if var hit = ranked[id] {
                let spelling = Extractor.preferredSpelling(existing: value.spelling, incoming: hit.candidate.spelling)
                hit.candidate = Candidate(spelling, aliases: hit.candidate.aliases + value.aliases)
                if let match = query.match(value), match.rawValue > hit.match.rawValue { hit.match = match }
                ranked[id] = hit
            } else if let match = query.match(value), eligible(value.spelling, inputs: inputs) {
                let score = inputs.entries[id]?.relevanceScore(activeBundleID: inputs.activeBundleID, now: inputs.now) ?? 0
                ranked[id] = Ranked(candidate: value, match: match, proximity: .repository, score: score)
            } else {
                untouched.append(value)
            }
        }
        let matches = ranked.values.sorted(by: Ranked.precedes).map(\.candidate)
        var seen = Set<String>()
        var ordered: [Candidate] = []
        for value in priority + matches + untouched {
            guard seen.insert(value.id).inserted, let candidate = clean(value, inputs: inputs) else { continue }
            ordered.append(candidate)
            if ordered.count == resultLimit { break }
        }
        return Comparison(request: inputs.request, ordered: ordered)
    }
}
