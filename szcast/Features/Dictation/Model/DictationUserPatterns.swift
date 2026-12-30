import Foundation
import os

/// Sanitized snapshot of a dictation session consumed off `@MainActor` by continuous pattern learning.
struct DictationPatternInput: Sendable {
    let recordID: UUID?
    let text: String
    let rawText: String
    let appBundleID: String?
    let appName: String?
    let createdAt: Date

    init(
        recordID: UUID? = nil,
        text: String,
        rawText: String = "",
        appBundleID: String? = nil,
        appName: String? = nil,
        createdAt: Date = Date()
    ) {
        self.recordID = recordID
        self.text = text
        self.rawText = rawText
        self.appBundleID = appBundleID
        self.appName = appName
        self.createdAt = createdAt
    }
}

/// Learned per-application style, structure, punctuation, and active vocabulary priors.
struct DictationAppPatternStats: Codable, Sendable, Equatable {
    var sessions: Int = 0
    var shortNoTrailingPeriodCount: Int = 0
    var shortWithTrailingPeriodCount: Int = 0
    var listCount: Int = 0
    var proseCount: Int = 0
    var casualScore: Int = 0
    var formalScore: Int = 0
    var recentTerms: [String: Int] = [:]
    var lastUpdatedAt: Date = .distantPast
}

/// Counts exact observed surfaces for a lowercase token or paired orthography variant.
struct DictationSpellingHabit: Codable, Sendable, Equatable {
    var variantCounts: [String: Int] = [:]
    var explicitPreferred: String?
    var lastUpdatedAt: Date = .distantPast
}

/// Learned 1-2 word substitution confirmed via repeated post-paste user corrections.
struct DictationPhrasePattern: Codable, Sendable, Equatable {
    var sourcePhrase: String
    var preferredPhrase: String
    var confirmations: Int
    var lastUpdatedAt: Date
}

/// Persistent container for continuous background pattern learning.
struct DictationPatternState: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = currentSchemaVersion
    var processedKeys: [String] = []
    var appStats: [String: DictationAppPatternStats] = [:]
    var spellingHabits: [String: DictationSpellingHabit] = [:]
    var phrasePatterns: [String: DictationPhrasePattern] = [:]
    var globalTerms: [String: Int] = [:]
    var cooccurrence: [String: [String: Int]] = [:]
    var lastUpdatedAt: Date = .distantPast
}

/// Pre-indexed read-only lookup tables rebuilt off `@MainActor` for sub-millisecond inference application.
struct DictationPatternRuntimeSnapshot: Sendable, Equatable {
    struct AppAdaptation: Sendable, Equatable {
        let dropShortTrailingPeriod: Bool
        let preferredStructure: S1Structure?
        let preferredTone: S1Tone?
        let rankedTerms: [String]
    }

    struct PhraseOverride: Sendable, Equatable {
        let sourceLower: String
        let target: String
    }

    let appAdaptations: [String: AppAdaptation]
    let variantOverrides: [String: String]
    let midSentenceCasing: [String: String]
    let phraseOverrides: [PhraseOverride]
    let rankedGlobalTerms: [String]
    let cooccurrenceByTrigger: [String: [String]]

    static let empty = DictationPatternRuntimeSnapshot(
        appAdaptations: [:],
        variantOverrides: [:],
        midSentenceCasing: [:],
        phraseOverrides: [],
        rankedGlobalTerms: [],
        cooccurrenceByTrigger: [:]
    )
}

/// Stateless, pure Swift analyzer deriving style, formatting, spelling, and vocabulary priors from dictation history and edits.
nonisolated enum DictationPatternAnalyzer {
    private static let maxProcessedKeys = 600
    private static let maxApps = 80
    private static let maxSpellingEntries = 450
    private static let maxPhrasePatterns = 120
    private static let maxGlobalTerms = 240
    private static let maxCooccurrenceKeys = 220

    private static let orthographicVariantGroups: [[String]] = [
        ["color", "colour"], ["colors", "colours"], ["colored", "coloured"], ["coloring", "colouring"],
        ["behavior", "behaviour"], ["behaviors", "behaviours"], ["behavioral", "behavioural"],
        ["favor", "favour"], ["favorite", "favourite"], ["favorites", "favourites"],
        ["honor", "honour"], ["humor", "humour"], ["labor", "labour"], ["neighbor", "neighbour"],
        ["analyze", "analyse"], ["analyzed", "analysed"], ["analyzing", "analysing"],
        ["organize", "organise"], ["organized", "organised"], ["organization", "organisation"],
        ["realize", "realise"], ["realized", "realised"], ["realizing", "realising"],
        ["optimize", "optimise"], ["optimized", "optimised"], ["optimizing", "optimising"],
        ["customize", "customise"], ["customized", "customised"], ["prioritize", "prioritise"],
        ["center", "centre"], ["centers", "centres"], ["meter", "metre"], ["theater", "theatre"],
        ["canceled", "cancelled"], ["canceling", "cancelling"], ["traveling", "travelling"],
        ["traveled", "travelled"], ["modeling", "modelling"], ["labeled", "labelled"],
        ["gray", "grey"], ["defense", "defence"], ["license", "licence"], ["practice", "practise"],
        ["catalog", "catalogue"], ["dialog", "dialogue"], ["program", "programme"],
        ["judgment", "judgement"], ["acknowledgment", "acknowledgement"],
        ["fulfill", "fulfil"], ["skillful", "skilful"], ["installment", "instalment"],
        ["email", "e-mail"], ["okay", "OK"]
    ]

    private static let variantGroupByLower: [String: String] = {
        var map: [String: String] = [:]
        for group in orthographicVariantGroups {
            guard let canonicalKey = group.first?.lowercased() else { continue }
            for word in group {
                map[word.lowercased()] = canonicalKey
            }
        }
        return map
    }()

    private static let casualMarkers: Set<String> = [
        "yeah", "yep", "nah", "gonna", "wanna", "gotta", "kinda", "sorta",
        "btw", "fyi", "imo", "imho", "tbh", "lmk", "idk", "ok", "hey", "hi"
    ]

    private static let formalMarkers: Set<String> = [
        "regards", "sincerely", "dear", "respectfully", "furthermore", "however",
        "regarding", "please", "thank", "appreciate", "schedule", "attached", "confirm"
    ]

    private static let tokenRegex = try? NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9'’-]*"#)

    /// Deterministic FNV-1a fingerprint so processed history entries never double-count across launches.
    static func fingerprint(for input: DictationPatternInput) -> String {
        if let id = input.recordID {
            return "id:\(id.uuidString)"
        }
        let sec = Int(input.createdAt.timeIntervalSince1970)
        return "ts:\(sec):\(fnv1a64(input.text))"
    }

    static func ingestHistoryBatch(_ inputs: [DictationPatternInput], into state: inout DictationPatternState) -> Bool {
        var seenSet = Set(state.processedKeys)
        var changed = false

        // Sort oldest -> newest so recency weighting naturally strengthens latest habits.
        let ordered = inputs.sorted { $0.createdAt < $1.createdAt }
        for input in ordered {
            guard isSafeToLearn(text: input.text, bundleID: input.appBundleID, appName: input.appName) else {
                continue
            }
            let key = fingerprint(for: input)
            guard seenSet.insert(key).inserted else { continue }
            recordKey(key, into: &state)
            ingestSingleSafe(input, into: &state)
            changed = true
        }
        if changed {
            pruneState(&state)
        }
        return changed
    }

    static func ingestDictation(_ input: DictationPatternInput, into state: inout DictationPatternState) -> Bool {
        guard isSafeToLearn(text: input.text, bundleID: input.appBundleID, appName: input.appName) else {
            return false
        }
        let key = fingerprint(for: input)
        if state.processedKeys.contains(key) {
            return false
        }
        recordKey(key, into: &state)
        ingestSingleSafe(input, into: &state)
        pruneState(&state)
        return true
    }

    static func ingestPostPasteEdit(
        pasted: String,
        edited: String,
        appBundleID: String?,
        appName: String?,
        date: Date = Date(),
        into state: inout DictationPatternState
    ) -> Bool {
        let cleanPasted = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEdited = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPasted.isEmpty, !cleanEdited.isEmpty, cleanPasted != cleanEdited else { return false }
        guard isSafeToLearn(text: cleanEdited, bundleID: appBundleID, appName: appName) else { return false }

        var changed = false
        let bundleKey = normalizedBundleKey(appBundleID)

        // 1. Trailing-period deletion/addition on short single-sentence pastes.
        let pastedWords = cleanPasted.split(whereSeparator: \.isWhitespace)
        if pastedWords.count <= 12 && !cleanPasted.contains("\n") && !cleanEdited.contains("\n") {
            if cleanPasted.hasSuffix("."), !cleanPasted.hasSuffix("..."), !cleanPasted.hasSuffix("…"),
               String(cleanPasted.dropLast()) == cleanEdited
            {
                var stats = state.appStats[bundleKey] ?? DictationAppPatternStats()
                stats.shortNoTrailingPeriodCount += 3
                stats.casualScore += 1
                stats.lastUpdatedAt = max(stats.lastUpdatedAt, date)
                state.appStats[bundleKey] = stats
                changed = true
            } else if !cleanPasted.hasSuffix("."), cleanEdited == cleanPasted + "." {
                var stats = state.appStats[bundleKey] ?? DictationAppPatternStats()
                stats.shortWithTrailingPeriodCount += 3
                stats.formalScore += 1
                stats.lastUpdatedAt = max(stats.lastUpdatedAt, date)
                state.appStats[bundleKey] = stats
                changed = true
            }
        }

        // 2. Paragraph converted manually to list structure.
        if !isBulletStructured(cleanPasted) && isBulletStructured(cleanEdited) {
            var stats = state.appStats[bundleKey] ?? DictationAppPatternStats()
            stats.listCount += 3
            stats.lastUpdatedAt = max(stats.lastUpdatedAt, date)
            state.appStats[bundleKey] = stats
            changed = true
        }

        // 3. Explicit word/phrase edit pairs -> strengthen spelling variants, casing habits, or recurring substitutions.
        let pairs = extractEditSpans(original: cleanPasted, edited: cleanEdited)
        for pair in pairs {
            guard isSafeToLearn(text: pair.edited, bundleID: appBundleID, appName: appName) else { continue }
            let origTrim = pair.original.trimmingCharacters(in: .whitespacesAndNewlines)
            let editTrim = pair.edited.trimmingCharacters(in: .whitespacesAndNewlines)
            let origLower = origTrim.lowercased()
            let editLower = editTrim.lowercased()
            guard !origTrim.isEmpty, !editTrim.isEmpty, origTrim != editTrim else { continue }

            // Orthographic variant pair or pure casing change reinforces spelling habit strongly.
            if origLower == editLower, origTrim.count >= 2, !origTrim.contains(" ") {
                recordSpellingObservation(
                    surface: editTrim,
                    explicitWeight: 4,
                    isExplicit: true,
                    date: date,
                    into: &state
                )
                changed = true
                continue
            }
            if let groupA = variantGroupByLower[origLower],
               let groupB = variantGroupByLower[editLower],
               groupA == groupB
            {
                recordSpellingObservation(
                    surface: editTrim,
                    explicitWeight: 4,
                    isExplicit: true,
                    date: date,
                    into: &state
                )
                changed = true
                continue
            }

            // Record concise 1-2 word substitution if lengths match realistic correction bounds.
            let origWordCount = origTrim.split(whereSeparator: \.isWhitespace).count
            let editWordCount = editTrim.split(whereSeparator: \.isWhitespace).count
            guard origWordCount <= 2, editWordCount <= 2,
                  origTrim.count >= 3, editTrim.count <= 32,
                  isPlausiblePhrasePattern(source: origTrim, preferred: editTrim)
            else { continue }

            let key = origLower
            if var existing = state.phrasePatterns[key] {
                if existing.preferredPhrase == editTrim {
                    existing.confirmations += 1
                    existing.lastUpdatedAt = max(existing.lastUpdatedAt, date)
                    state.phrasePatterns[key] = existing
                } else if existing.confirmations <= 1 {
                    state.phrasePatterns[key] = DictationPhrasePattern(
                        sourcePhrase: origTrim,
                        preferredPhrase: editTrim,
                        confirmations: 1,
                        lastUpdatedAt: date
                    )
                } else {
                    existing.confirmations -= 1
                    state.phrasePatterns[key] = existing
                }
            } else {
                state.phrasePatterns[key] = DictationPhrasePattern(
                    sourcePhrase: origTrim,
                    preferredPhrase: editTrim,
                    confirmations: 1,
                    lastUpdatedAt: date
                )
            }
            // Cancel out stale reverse pattern if user just reversed it.
            state.phrasePatterns.removeValue(forKey: editLower)
            changed = true
        }

        if changed {
            state.lastUpdatedAt = max(state.lastUpdatedAt, date)
            pruneState(&state)
        }
        return changed
    }

    static func buildRuntimeSnapshot(from state: DictationPatternState) -> DictationPatternRuntimeSnapshot {
        var adaptations: [String: DictationPatternRuntimeSnapshot.AppAdaptation] = [:]
        for (bundleKey, stats) in state.appStats {
            let periodTotal = stats.shortNoTrailingPeriodCount + stats.shortWithTrailingPeriodCount
            let dropPeriod = stats.shortNoTrailingPeriodCount >= 5
                && Double(stats.shortNoTrailingPeriodCount) / Double(max(1, periodTotal)) >= 0.80

            let structTotal = stats.listCount + stats.proseCount
            let preferredStructure: S1Structure?
            if stats.listCount >= 4 && Double(stats.listCount) / Double(max(1, structTotal)) >= 0.65 {
                preferredStructure = .lists
            } else if stats.proseCount >= 6 && Double(stats.proseCount) / Double(max(1, structTotal)) >= 0.85 {
                preferredStructure = .prose
            } else {
                preferredStructure = nil
            }

            let toneTotal = stats.casualScore + stats.formalScore
            let preferredTone: S1Tone?
            if stats.sessions >= 6 && toneTotal >= 6 {
                let formalRatio = Double(stats.formalScore) / Double(toneTotal)
                let casualRatio = Double(stats.casualScore) / Double(toneTotal)
                if formalRatio >= 0.78 {
                    preferredTone = stats.formalScore >= 14 ? .formal : .semiFormal
                } else if casualRatio >= 0.78 {
                    preferredTone = stats.casualScore >= 14 ? .casual : .semiCasual
                } else {
                    preferredTone = nil
                }
            } else {
                preferredTone = nil
            }

            let rankedTerms = stats.recentTerms
                .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(24)
                .map(\.key)

            adaptations[bundleKey] = DictationPatternRuntimeSnapshot.AppAdaptation(
                dropShortTrailingPeriod: dropPeriod,
                preferredStructure: preferredStructure,
                preferredTone: preferredTone,
                rankedTerms: rankedTerms
            )
        }

        var variantOverrides: [String: String] = [:]
        var midSentenceCasing: [String: String] = [:]

        for (habitKey, habit) in state.spellingHabits {
            let total = habit.variantCounts.values.reduce(0, +)
            guard total > 0,
                  let best = habit.variantCounts.max(by: { lhs, rhs in
                      lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
                  })
            else { continue }

            let ratio = Double(best.value) / Double(total)
            let isVariantGroup = habitKey.hasPrefix("var:")
            if isVariantGroup {
                guard best.value >= 3, ratio >= 0.82 else { continue }
                let groupKey = String(habitKey.dropFirst(4))
                let preferredLower = best.key.lowercased()
                for (wordLower, grp) in variantGroupByLower where grp == groupKey && wordLower != preferredLower {
                    variantOverrides[wordLower] = best.key
                }
            } else {
                let isMixedOrSpecial = best.key.dropFirst().contains(where: \.isUppercase)
                    || (best.key == best.key.lowercased() && best.key.count >= 4)
                    || (best.key == best.key.uppercased() && best.key.count >= 2 && best.key.count <= 6)
                let minScore = habit.explicitPreferred != nil ? 4 : 5
                guard best.value >= minScore, ratio >= 0.88, isMixedOrSpecial else { continue }
                if best.key.count >= 3 || best.key == "OK" {
                    midSentenceCasing[habitKey] = best.key
                }
            }
        }

        let phraseOverrides: [DictationPatternRuntimeSnapshot.PhraseOverride] = state.phrasePatterns.values
            .filter { $0.confirmations >= 2 }
            .sorted { $0.sourcePhrase.count > $1.sourcePhrase.count }
            .prefix(80)
            .map {
                DictationPatternRuntimeSnapshot.PhraseOverride(
                    sourceLower: $0.sourcePhrase.lowercased(),
                    target: $0.preferredPhrase
                )
            }

        let rankedGlobalTerms = state.globalTerms
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(80)
            .map(\.key)

        var cooccurrenceByTrigger: [String: [String]] = [:]
        for (trigger, relatedMap) in state.cooccurrence {
            let ranked = relatedMap
                .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(8)
                .map(\.key)
            if !ranked.isEmpty {
                cooccurrenceByTrigger[trigger] = ranked
            }
        }

        return DictationPatternRuntimeSnapshot(
            appAdaptations: adaptations,
            variantOverrides: variantOverrides,
            midSentenceCasing: midSentenceCasing,
            phraseOverrides: phraseOverrides,
            rankedGlobalTerms: rankedGlobalTerms,
            cooccurrenceByTrigger: cooccurrenceByTrigger
        )
    }

    static func contextualVocabularyHints(
        from snapshot: DictationPatternRuntimeSnapshot,
        transcript: String?,
        bundleID: String?,
        maxTerms: Int
    ) -> [String] {
        guard maxTerms > 0 else { return [] }
        var out: [String] = []
        var seen = Set<String>()

        func append(_ term: String) -> Bool {
            let key = term.lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { return out.count < maxTerms }
            out.append(term)
            return out.count < maxTerms
        }

        // 1. Terms previously co-occurring with words spoken in this transcript.
        if let transcript, !transcript.isEmpty, !snapshot.cooccurrenceByTrigger.isEmpty {
            let tokens = Set(
                transcript.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 3 }
            )
            for token in tokens {
                if let neighbors = snapshot.cooccurrenceByTrigger[token] {
                    for term in neighbors where !append(term) {
                        return out
                    }
                }
            }
        }

        // 2. Active application's recurring domain/signature terms.
        let bundleKey = normalizedBundleKey(bundleID)
        if let appTerms = snapshot.appAdaptations[bundleKey]?.rankedTerms {
            for term in appTerms where !append(term) {
                return out
            }
        }

        // 3. Global frequent personal terms.
        for term in snapshot.rankedGlobalTerms where !append(term) {
            return out
        }
        return out
    }

    static func adaptedS1Settings(
        from snapshot: DictationPatternRuntimeSnapshot,
        base: DictationS1Settings,
        bundleID: String?,
        transcript: String
    ) -> DictationS1Settings {
        let bundleKey = normalizedBundleKey(bundleID)
        guard let adaptation = snapshot.appAdaptations[bundleKey] else { return base }
        var updated = base
        let wordCount = transcript.split(whereSeparator: \.isWhitespace).count
        if wordCount >= 12, let preferredStructure = adaptation.preferredStructure {
            updated.structure = preferredStructure
        }
        if let preferredTone = adaptation.preferredTone {
            updated.tone = preferredTone
        }
        return updated
    }

    private static let phraseRegexCache = OSAllocatedUnfairLock<[String: NSRegularExpression]>(initialState: [:])

    private static func phraseRegex(for sourceLower: String) -> NSRegularExpression? {
        if let cached = phraseRegexCache.withLock({ $0[sourceLower] }) { return cached }
        let escaped = NSRegularExpression.escapedPattern(for: sourceLower)
        guard let compiled = try? NSRegularExpression(
            pattern: #"\b"# + escaped + #"\b"#, options: [.caseInsensitive]
        ) else { return nil }
        phraseRegexCache.withLock { cache in
            if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
            cache[sourceLower] = compiled
        }
        return compiled
    }

    static func applyLearnedFormatting(
        _ text: String,
        snapshot: DictationPatternRuntimeSnapshot,
        bundleID: String?,
        isRawMode: Bool,
        isCodeOrNotes: Bool
    ) -> String {
        guard !text.isEmpty, !isRawMode else { return text }
        var result = text

        // 1. Confirmed post-paste phrase corrections.
        if !snapshot.phraseOverrides.isEmpty {
            let lower = result.lowercased()
            for rule in snapshot.phraseOverrides where lower.contains(rule.sourceLower) {
                if let regex = phraseRegex(for: rule.sourceLower) {
                    let nsRange = NSRange(result.startIndex..<result.endIndex, in: result)
                    result = regex.stringByReplacingMatches(
                        in: result,
                        options: [],
                        range: nsRange,
                        withTemplate: NSRegularExpression.escapedTemplate(for: rule.target)
                    )
                }
            }
        }

        // 2. Learned spelling variant & mid-sentence capitalization preferences.
        let hasLexicalOverrides = !snapshot.variantOverrides.isEmpty || !snapshot.midSentenceCasing.isEmpty
        if hasLexicalOverrides, !isCodeOrNotes, let tokenRegex {
            let nsText = result as NSString
            let matches = tokenRegex.matches(in: result, options: [], range: NSRange(location: 0, length: nsText.length))
            if !matches.isEmpty {
                var replacements: [(NSRange, String)] = []
                for idx in matches.indices {
                    let range = matches[idx].range
                    let surface = nsText.substring(with: range)
                    let lower = surface.lowercased()
                    let isSentenceStart = isTokenAtSentenceStart(nsText: nsText, tokenLocation: range.location)

                    if let variant = snapshot.variantOverrides[lower] {
                        let cased = matchLeadCase(of: variant, toMatch: surface, isSentenceStart: isSentenceStart)
                        if cased != surface {
                            replacements.append((range, cased))
                        }
                        continue
                    }

                    if let preferredCase = snapshot.midSentenceCasing[lower], preferredCase != surface {
                        let hasInteriorUpper = preferredCase.dropFirst().contains(where: \.isUppercase)
                        if !isSentenceStart || hasInteriorUpper || preferredCase == "OK" {
                            replacements.append((range, preferredCase))
                        }
                    }
                }
                if !replacements.isEmpty {
                    let mutable = NSMutableString(string: result)
                    for (range, repl) in replacements.reversed() {
                        mutable.replaceCharacters(in: range, with: repl)
                    }
                    result = mutable as String
                }
            }
        }

        // 3. Learned short single-line trailing-period drop per app.
        let bundleKey = normalizedBundleKey(bundleID)
        if !isCodeOrNotes, snapshot.appAdaptations[bundleKey]?.dropShortTrailingPeriod == true {
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.contains("\n"),
               trimmed.hasSuffix("."),
               !trimmed.hasSuffix("..."),
               !trimmed.hasSuffix("…")
            {
                let periods = trimmed.filter { $0 == "." }.count
                let words = trimmed.split(whereSeparator: \.isWhitespace).count
                if periods == 1 && words <= 10 {
                    result = String(trimmed.dropLast())
                }
            }
        }

        return result
    }

    // MARK: - Internal Extraction Helpers

    private static func ingestSingleSafe(_ input: DictationPatternInput, into state: inout DictationPatternState) {
        let trimmed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let bundleKey = normalizedBundleKey(input.appBundleID)
        var stats = state.appStats[bundleKey] ?? DictationAppPatternStats()
        stats.sessions += 1
        stats.lastUpdatedAt = max(stats.lastUpdatedAt, input.createdAt)

        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        let hasMultipleLines = trimmed.contains("\n")

        if !hasMultipleLines && words.count >= 2 && words.count <= 10 {
            let periodCount = trimmed.filter { $0 == "." }.count
            if trimmed.hasSuffix("."), periodCount == 1, !trimmed.hasSuffix("...") {
                stats.shortWithTrailingPeriodCount += 1
            } else if let last = trimmed.last, last.isLetter || last.isNumber {
                stats.shortNoTrailingPeriodCount += 1
            }
        }

        if words.count >= 12 {
            if isBulletStructured(trimmed) {
                stats.listCount += 1
            } else {
                stats.proseCount += 1
            }
        }

        let lowerTokens = words.map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased() }
        let isCasual = lowerTokens.contains(where: { casualMarkers.contains($0) })
            || (words.count <= 8 && trimmed.first?.isLowercase == true)
        if isCasual {
            stats.casualScore += 1
        }
        if lowerTokens.contains(where: { formalMarkers.contains($0) }) || (words.count >= 20 && !trimmed.contains("!")) {
            stats.formalScore += 1
        }

        // Observe mid-sentence capitalization & orthographic variants from finalized text.
        if let tokenRegex {
            let nsText = trimmed as NSString
            let matches = tokenRegex.matches(in: trimmed, options: [], range: NSRange(location: 0, length: nsText.length))
            for match in matches {
                let surface = nsText.substring(with: match.range)
                let lower = surface.lowercased()
                let atSentenceStart = isTokenAtSentenceStart(nsText: nsText, tokenLocation: match.range.location)

                if variantGroupByLower[lower] != nil {
                    recordSpellingObservation(
                        surface: surface,
                        explicitWeight: 1,
                        isExplicit: false,
                        date: input.createdAt,
                        into: &state
                    )
                } else if !atSentenceStart {
                    let isSpecialCasing = surface.dropFirst().contains(where: \.isUppercase)
                        || (surface == surface.lowercased() && surface.count >= 4
                            && !DictationCommonEnglishLexicon.isCommonWord(lower))
                        || (surface == surface.uppercased() && surface.count >= 2 && surface.count <= 6
                            && !DictationCommonEnglishLexicon.isCommonWord(lower))
                    if isSpecialCasing {
                        recordSpellingObservation(
                            surface: surface,
                            explicitWeight: 1,
                            isExplicit: false,
                            date: input.createdAt,
                            into: &state
                        )
                    }
                }
            }
        }

        // Extract distinctive personal domain terms for per-app frequency & co-occurrence.
        let terms = DictationVocabularyExtractor.extractDistinctiveTerms(
            from: trimmed,
            maxTerms: 16,
            isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
        )
        for term in terms {
            stats.recentTerms[term, default: 0] += 1
            state.globalTerms[term, default: 0] += 1
        }
        if terms.count >= 2 {
            let capped = Array(terms.prefix(10))
            for i in capped.indices {
                let trigger = capped[i].lowercased()
                var related = state.cooccurrence[trigger] ?? [:]
                for j in capped.indices where i != j {
                    related[capped[j], default: 0] += 1
                }
                state.cooccurrence[trigger] = related
            }
        }

        if stats.recentTerms.count > 60 {
            let top = stats.recentTerms.sorted { $0.value > $1.value }.prefix(40)
            stats.recentTerms = Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) })
        }

        state.appStats[bundleKey] = stats
        state.lastUpdatedAt = max(state.lastUpdatedAt, input.createdAt)
    }

    private static func recordSpellingObservation(
        surface: String,
        explicitWeight: Int,
        isExplicit: Bool,
        date: Date,
        into state: inout DictationPatternState
    ) {
        let lower = surface.lowercased()
        let key: String
        let storedSurface: String
        if let group = variantGroupByLower[lower] {
            key = "var:\(group)"
            storedSurface = lower == "ok" ? surface : lower
        } else {
            key = lower
            storedSurface = surface
        }

        var habit = state.spellingHabits[key] ?? DictationSpellingHabit()
        habit.variantCounts[storedSurface, default: 0] += explicitWeight
        if isExplicit {
            habit.explicitPreferred = storedSurface
        }
        habit.lastUpdatedAt = max(habit.lastUpdatedAt, date)
        state.spellingHabits[key] = habit
    }

    private static func recordKey(_ key: String, into state: inout DictationPatternState) {
        state.processedKeys.append(key)
        if state.processedKeys.count > maxProcessedKeys {
            state.processedKeys.removeFirst(state.processedKeys.count - maxProcessedKeys)
        }
    }

    private static func pruneState(_ state: inout DictationPatternState) {
        if state.appStats.count > maxApps {
            let kept = state.appStats.sorted { $0.value.lastUpdatedAt > $1.value.lastUpdatedAt }.prefix(maxApps)
            state.appStats = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if state.spellingHabits.count > maxSpellingEntries {
            let kept = state.spellingHabits.sorted {
                let s0 = $0.value.variantCounts.values.reduce(0, +)
                let s1 = $1.value.variantCounts.values.reduce(0, +)
                if s0 != s1 { return s0 > s1 }
                return $0.value.lastUpdatedAt > $1.value.lastUpdatedAt
            }.prefix(maxSpellingEntries)
            state.spellingHabits = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if state.phrasePatterns.count > maxPhrasePatterns {
            let kept = state.phrasePatterns.sorted {
                if $0.value.confirmations != $1.value.confirmations {
                    return $0.value.confirmations > $1.value.confirmations
                }
                return $0.value.lastUpdatedAt > $1.value.lastUpdatedAt
            }.prefix(maxPhrasePatterns)
            state.phrasePatterns = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if state.globalTerms.count > maxGlobalTerms {
            let kept = state.globalTerms.sorted { $0.value > $1.value }.prefix(maxGlobalTerms)
            state.globalTerms = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if state.cooccurrence.count > maxCooccurrenceKeys {
            let kept = state.cooccurrence.sorted { lhs, rhs in
                let lSum = lhs.value.values.reduce(0, +)
                let rSum = rhs.value.values.reduce(0, +)
                return lSum > rSum
            }.prefix(maxCooccurrenceKeys)
            state.cooccurrence = Dictionary(uniqueKeysWithValues: kept.map { key, map in
                let topNeighbors = map.sorted { $0.value > $1.value }.prefix(12)
                return (key, Dictionary(uniqueKeysWithValues: topNeighbors.map { ($0.key, $0.value) }))
            })
        }
    }

    private static func isSafeToLearn(text: String, bundleID: String?, appName: String?) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !DictationVocabularyExtractor.isSensitiveApp(bundleID: bundleID, appName: appName),
              !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed),
              !DictationVocabularyExtractor.looksLikeSecretValue(trimmed)
        else { return false }
        return true
    }

    private static func normalizedBundleKey(_ bundleID: String?) -> String {
        let trimmed = (bundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "_global" : trimmed
    }

    private static func isBulletStructured(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return false }
        let bulletCount = lines.filter { line in
            line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
                || (line.first?.isNumber == true && (line.contains(". ") || line.contains(") ")))
        }.count
        return bulletCount >= 2
    }

    private static func isTokenAtSentenceStart(nsText: NSString, tokenLocation: Int) -> Bool {
        var idx = tokenLocation - 1
        while idx >= 0 {
            let scalar = UnicodeScalar(nsText.character(at: idx))
            if let scalar {
                if CharacterSet.whitespaces.contains(scalar) {
                    idx -= 1
                    continue
                }
                if scalar == "\n" || scalar == "\r" || scalar == "." || scalar == "!" || scalar == "?" {
                    return true
                }
                return false
            }
            return false
        }
        return true
    }

    private static func matchLeadCase(of replacement: String, toMatch original: String, isSentenceStart: Bool) -> String {
        if replacement == "OK" { return replacement }
        guard let origFirst = original.first else { return replacement }
        if original == original.uppercased() && original.count >= 2 {
            return replacement.uppercased()
        }
        let shouldUpperLead = origFirst.isUppercase || isSentenceStart
        if shouldUpperLead, let repFirst = replacement.first, repFirst.isLowercase {
            return repFirst.uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    private static func extractEditSpans(original: String, edited: String) -> [(original: String, edited: String)] {
        let origWords = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let editWords = edited.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !origWords.isEmpty, !editWords.isEmpty else { return [] }

        var prefix = 0
        let maxPrefix = min(origWords.count, editWords.count)
        while prefix < maxPrefix, origWords[prefix] == editWords[prefix] {
            prefix += 1
        }
        var suffix = 0
        let maxSuffix = min(origWords.count - prefix, editWords.count - prefix)
        while suffix < maxSuffix,
              origWords[origWords.count - 1 - suffix] == editWords[editWords.count - 1 - suffix]
        {
            suffix += 1
        }
        let origMid = Array(origWords[prefix..<(origWords.count - suffix)])
        let editMid = Array(editWords[prefix..<(editWords.count - suffix)])
        guard !origMid.isEmpty, !editMid.isEmpty, origMid.count <= 3, editMid.count <= 3 else {
            return []
        }

        if origMid.count == editMid.count {
            return zip(origMid, editMid).compactMap { lhs, rhs in
                lhs == rhs ? nil : (lhs, rhs)
            }
        }
        return [(origMid.joined(separator: " "), editMid.joined(separator: " "))]
    }

    static func isPlausiblePhrasePattern(source: String, preferred: String) -> Bool {
        let origTrim = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let editTrim = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !origTrim.isEmpty, !editTrim.isEmpty, origTrim != editTrim else { return false }
        guard origTrim.first?.isNumber != true, editTrim.first?.isNumber != true else { return false }
        guard !origTrim.contains("..."), !editTrim.contains("..."),
              !origTrim.contains("…"), !editTrim.contains("…")
        else { return false }
        guard !DictationVocabularyExtractor.introducesDisallowedPunctuation(original: origTrim, edited: editTrim)
        else { return false }

        let origWordCount = origTrim.split(whereSeparator: \.isWhitespace).count
        let editWordCount = editTrim.split(whereSeparator: \.isWhitespace).count
        guard origWordCount <= 2, editWordCount <= 2,
              origTrim.count >= 3, editTrim.count <= 32
        else { return false }

        let oLower = origTrim.lowercased()
        let oCompact = oLower.filter { $0.isLetter || $0.isNumber }
        let eCompact = editTrim.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !oCompact.isEmpty, !eCompact.isEmpty else { return false }
        if oCompact == eCompact {
            return true
        }
        if origWordCount == 1 && editWordCount == 1 && DictationVocabularyExtractor.isStopWord(oLower) {
            return false
        }
        let minLen = min(oCompact.count, eCompact.count)
        let maxLen = max(oCompact.count, eCompact.count)
        guard maxLen <= minLen * 2,
              maxLen - minLen <= max(4, minLen / 3)
        else { return false }
        let dist = DictationVocabularyExtractor.editDistance(oCompact, eCompact)
        let isTransposition = oCompact.count >= 3 && oCompact.sorted() == eCompact.sorted()
        let maxDist = minLen <= 4 ? 1 : max(2, minLen / 2)
        return dist <= maxDist || isTransposition
    }

    private static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}
