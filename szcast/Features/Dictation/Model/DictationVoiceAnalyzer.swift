import Foundation
import NaturalLanguage

enum DictationVoiceAnalyzer {
    private static let englishStopWords: Set<String> = [
        "a", "about", "above", "actually", "after", "again", "against", "all", "almost", "also",
        "always", "am", "an", "and", "another", "any", "anyone", "anything", "are", "aren't",
        "around", "as", "at", "basically", "be", "because", "been", "before", "being", "below",
        "between", "both", "but", "by", "can", "can't", "cannot", "could", "couldn't", "did",
        "didn't", "do", "does", "doesn't", "doing", "don't", "done", "down", "during", "each",
        "either", "else", "er", "even", "ever", "every", "everyone", "everything", "few", "first",
        "for", "from", "further", "get", "getting", "give", "go", "going", "good", "got", "great",
        "had", "has", "have", "having", "he", "hello", "help", "her", "here", "hers", "herself",
        "hey", "him", "himself", "his", "how", "however", "i", "i'd", "i'll", "i'm", "i've",
        "if", "in", "into", "is", "isn't", "it", "it's", "its", "itself", "just", "keep", "know",
        "last", "least", "let", "let's", "like", "literally", "little", "look", "looking", "made",
        "make", "making", "many", "may", "maybe", "me", "might", "more", "most", "much", "must",
        "my", "myself", "need", "never", "new", "next", "no", "not", "nothing", "now", "of", "off",
        "oh", "ok", "okay", "on", "once", "one", "only", "or", "other", "others", "our", "ours",
        "out", "over", "own", "please", "put", "quite", "rather", "really", "right", "said",
        "same", "say", "see", "seems", "she", "should", "shouldn't", "since", "so", "some",
        "someone", "something", "sometimes", "sorry", "still", "such", "sure", "take", "taking",
        "tell", "than", "thank", "thanks", "that", "that's", "the", "their", "theirs", "them",
        "themselves", "then", "there", "there's", "these", "they", "they're", "thing", "things",
        "think", "thinking", "this", "those", "though", "thought", "through", "time", "to",
        "today", "together", "tomorrow", "too", "try", "trying", "two", "uh", "um", "under",
        "until", "up", "us", "use", "used", "using", "very", "want", "wanted", "was", "wasn't",
        "way", "we", "we're", "well", "were", "what", "what's", "when", "where", "whether",
        "which", "while", "who", "whom", "why", "will", "with", "won't", "work", "working",
        "would", "wouldn't", "yeah", "yes", "yesterday", "yet", "you", "you'd", "you'll",
        "you're", "you've", "your", "yours", "yourself"
    ]

    private static let weakBoundaryWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "for", "from", "in", "into",
        "is", "it", "of", "on", "or", "so", "that", "the", "this", "to", "with"
    ]

    private static let ignoredHallucinationPhrases: Set<String> = [
        "thank you for watching", "thanks for watching", "subscribe to my channel",
        "see you next time", "thank you very much"
    ]

    private static let weekdayLabels = [
        1: "Sunday",
        2: "Monday",
        3: "Tuesday",
        4: "Wednesday",
        5: "Thursday",
        6: "Friday",
        7: "Saturday"
    ]

    static func analyze(
        samples: [DictationAnalyticsSample],
        totalWordCountOverride: Int? = nil,
        correctionHitCounts: [String: Int] = [:],
        learnedRepoEntries: [DictationWordEntry] = [],
        currentArchetype: DictationVoiceArchetype? = nil,
        calendar: Calendar = .current
    ) -> DictationVoiceSignals {
        let safeSamples = samples.filter { sample in
            !DictationVocabularyExtractor.isSensitiveApp(bundleID: sample.appBundleID, appName: sample.appName)
                && !DictationVocabularyExtractor.isSensitiveTextOrPath(sample.text)
        }
        let totalWords = max(
            totalWordCountOverride ?? 0,
            safeSamples.reduce(0) { $0 + max(0, $1.wordCount) }
        )

        let wpm = computeAverageWPM(from: safeSamples)
        let (mostUsedWord, mostUsedCount) = extractMostUsedWord(from: safeSamples)
        let (catchphrase, catchphraseCount) = extractCatchphrase(from: safeSamples, calendar: calendar)
        let correction = extractMostCorrectedWord(
            samples: safeSamples,
            correctionHitCounts: correctionHitCounts,
            learnedRepoEntries: learnedRepoEntries
        )
        let peak = computePeakTimeAndPlace(from: safeSamples, calendar: calendar)
        let topApps = rankedAppNames(from: safeSamples)
        let archetype = classifyArchetype(
            samples: safeSamples,
            wpm: wpm,
            peakHour: peak.hour,
            totalWords: totalWords,
            currentArchetype: currentArchetype,
            calendar: calendar
        )
        let topics = extractSafeTopicPhrases(from: safeSamples, maxTopics: 4)

        return DictationVoiceSignals(
            totalWords: totalWords,
            totalSessions: safeSamples.count,
            averageWPM: wpm,
            archetype: archetype,
            catchphrase: catchphrase,
            catchphraseCount: catchphraseCount,
            mostUsedWord: mostUsedWord,
            mostUsedWordCount: mostUsedCount,
            mostCorrectedWord: correction.word,
            mostCorrectedFrom: correction.original,
            mostCorrectedCount: correction.count,
            peakWeekdayIndex: peak.weekday,
            peakHour: peak.hour,
            peakTimeDisplay: peak.display,
            peakAppName: peak.appName,
            peakAppBundleID: peak.appBundleID,
            topicPhrases: topics,
            topApps: topApps
        )
    }

    // MARK: - Word & Catchphrase Mining

    private static func extractMostUsedWord(from samples: [DictationAnalyticsSample]) -> (String?, Int) {
        var counts: [String: Int] = [:]
        var canonicalDisplay: [String: String] = [:]

        for sample in samples {
            let tokens = sample.text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            for raw in tokens {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = trimmed.lowercased()
                let isAcronym = trimmed.count >= 2 && trimmed.count <= 6 && trimmed.allSatisfy(\.isUppercase)
                guard trimmed.count >= 3 || isAcronym,
                      trimmed.rangeOfCharacter(from: .letters) != nil,
                      !trimmed.allSatisfy(\.isNumber),
                      !englishStopWords.contains(key),
                      !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed),
                      !DictationVocabularyExtractor.looksLikeSecretValue(trimmed)
                else { continue }

                counts[key, default: 0] += 1
                if let existing = canonicalDisplay[key] {
                    canonicalDisplay[key] = DictationVocabularyExtractor.preferredSpelling(
                        existing: existing,
                        incoming: trimmed
                    )
                } else {
                    canonicalDisplay[key] = trimmed
                }
            }
        }

        let minThreshold = samples.count >= 12 ? 3 : 2
        let winner = counts
            .filter { $0.value >= minThreshold }
            .max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key.count < rhs.key.count
            }
        guard let winner else { return (nil, 0) }
        return (canonicalDisplay[winner.key] ?? winner.key, winner.value)
    }

    private static func extractCatchphrase(
        from samples: [DictationAnalyticsSample],
        calendar: Calendar
    ) -> (String?, Int) {
        struct PhraseStats {
            var display: String
            var sessionIDs: Set<UUID>
            var days: Set<Date>
            var starterHits: Int
            var wordCount: Int
        }

        var map: [String: PhraseStats] = [:]
        let separators = CharacterSet(charactersIn: ".!?\n;")

        for sample in samples {
            let day = calendar.startOfDay(for: sample.createdAt)
            let clauses = sample.text.components(separatedBy: separators)
            for (clauseIdx, clause) in clauses.enumerated() {
                let cleanWords = clause
                    .split(whereSeparator: \.isWhitespace)
                    .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                    .filter { !$0.isEmpty }
                guard cleanWords.count >= 2 else { continue }
                let maxWindow = min(cleanWords.count, 18)

                for start in 0..<maxWindow {
                    for length in 2...5 where start + length <= maxWindow {
                        let slice = cleanWords[start..<(start + length)]
                        let lowerWords = slice.map { $0.lowercased() }
                        guard let first = lowerWords.first, let last = lowerWords.last else { continue }
                        if weakBoundaryWords.contains(first) || weakBoundaryWords.contains(last) {
                            continue
                        }
                        if lowerWords.allSatisfy({ englishStopWords.contains($0) }) { continue }
                        let key = lowerWords.joined(separator: " ")
                        if ignoredHallucinationPhrases.contains(key) { continue }
                        if DictationVocabularyExtractor.isSensitiveTextOrPath(key) { continue }

                        let rawPhrase = slice.joined(separator: " ")
                        var entry = map[key] ?? PhraseStats(
                            display: rawPhrase,
                            sessionIDs: [],
                            days: [],
                            starterHits: 0,
                            wordCount: length
                        )
                        entry.sessionIDs.insert(sample.id)
                        entry.days.insert(day)
                        if clauseIdx == 0 && start == 0 {
                            entry.starterHits += 1
                        }
                        map[key] = entry
                    }
                }
            }
        }

        let minSessions = samples.count >= 12 ? 3 : 2
        let minDays = samples.count >= 12 ? 2 : 1
        let best = map.values
            .filter { $0.sessionIDs.count >= minSessions && $0.days.count >= minDays }
            .max { lhs, rhs in
                let scoreL = lhs.sessionIDs.count * 4 + lhs.starterHits * 2 + lhs.wordCount
                let scoreR = rhs.sessionIDs.count * 4 + rhs.starterHits * 2 + rhs.wordCount
                if scoreL != scoreR { return scoreL < scoreR }
                return lhs.wordCount < rhs.wordCount
            }

        guard let best else { return (nil, 0) }
        return (best.display, best.sessionIDs.count)
    }

    // MARK: - Most Corrected Word

    private static func extractMostCorrectedWord(
        samples: [DictationAnalyticsSample],
        correctionHitCounts: [String: Int],
        learnedRepoEntries: [DictationWordEntry]
    ) -> (word: String?, original: String?, count: Int) {
        struct CorrectionTally {
            var display: String
            var topOriginal: String?
            var count: Int
            var score: Int
        }

        var tallies: [String: CorrectionTally] = [:]

        func record(original: String?, corrected: String, count: Int, weightPerHit: Int) {
            let clean = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty,
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(clean),
                  !DictationVocabularyExtractor.looksLikeSecretValue(clean)
            else { return }
            let key = clean.lowercased()
            var entry = tallies[key] ?? CorrectionTally(
                display: clean,
                topOriginal: original,
                count: 0,
                score: 0
            )
            entry.display = DictationVocabularyExtractor.preferredSpelling(existing: entry.display, incoming: clean)
            if entry.topOriginal == nil, let original, !original.isEmpty {
                entry.topOriginal = original
            }
            entry.count += count
            entry.score += count * weightPerHit
            tallies[key] = entry
        }

        for (rawKey, hits) in correctionHitCounts where hits > 0 {
            let parts = rawKey.components(separatedBy: "→")
            if parts.count == 2 {
                record(original: parts[0], corrected: parts[1], count: hits, weightPerHit: 4)
            }
        }

        for entry in learnedRepoEntries where entry.editLearnCount > 0 {
            record(
                original: entry.aliases.first,
                corrected: entry.canonical,
                count: entry.editLearnCount,
                weightPerHit: 3
            )
        }

        for sample in samples {
            let raw = sample.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            let final = sample.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, !final.isEmpty, raw != final else { continue }
            for pair in DictationVocabularyExtractor.detectEditedWordPairs(original: raw, edited: final) {
                record(original: pair.original, corrected: pair.corrected, count: 1, weightPerHit: 1)
            }
        }

        guard let top = tallies.values.max(by: { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.count < rhs.count
        }) else {
            return (nil, nil, 0)
        }
        return (top.display, top.topOriginal, top.count)
    }

    // MARK: - Peak Time & Place

    private static func computePeakTimeAndPlace(
        from samples: [DictationAnalyticsSample],
        calendar: Calendar
    ) -> (weekday: Int, hour: Int, display: String, appName: String?, appBundleID: String?) {
        guard !samples.isEmpty else {
            return (4, 10, "Wednesday at 10am", nil, nil)
        }

        var slotScore = [Int: Int]() // key = weekday * 24 + hour
        var slotApps = [Int: [String: (bundleID: String?, words: Int)]]()
        var overallApps = [String: (bundleID: String?, words: Int)]()

        for sample in samples {
            let weekday = calendar.component(.weekday, from: sample.createdAt)
            let hour = calendar.component(.hour, from: sample.createdAt)
            let slot = weekday * 24 + hour
            let weight = max(1, sample.wordCount) + 5
            slotScore[slot, default: 0] += weight

            if let appName = cleanAppName(sample.appName) {
                var bySlot = slotApps[slot] ?? [:]
                let curSlot = bySlot[appName] ?? (sample.appBundleID, 0)
                bySlot[appName] = (curSlot.bundleID ?? sample.appBundleID, curSlot.words + weight)
                slotApps[slot] = bySlot

                let curOverall = overallApps[appName] ?? (sample.appBundleID, 0)
                overallApps[appName] = (curOverall.bundleID ?? sample.appBundleID, curOverall.words + weight)
            }
        }

        let peakSlot = slotScore.max { $0.value < $1.value }?.key ?? (4 * 24 + 10)
        let weekday = peakSlot / 24
        let hour = peakSlot % 24
        let weekdayTitle = weekdayLabels[weekday] ?? "Wednesday"
        let hourDisplay = formatHour12(hour)
        let display = "\(weekdayTitle) at \(hourDisplay)"

        let peakAppEntry = (slotApps[peakSlot] ?? overallApps).max { $0.value.words < $1.value.words }
        return (weekday, hour, display, peakAppEntry?.key, peakAppEntry?.value.bundleID)
    }

    static func formatHour12(_ hour: Int) -> String {
        let clamped = ((hour % 24) + 24) % 24
        if clamped == 0 { return "12am" }
        if clamped < 12 { return "\(clamped)am" }
        if clamped == 12 { return "12pm" }
        return "\(clamped - 12)pm"
    }

    // MARK: - Behavioral Classification (8 Archetypes)

    private enum AppCategory {
        case codeTerminal, notesTasks, aiChat, communication, other
    }

    private static func classifyArchetype(
        samples: [DictationAnalyticsSample],
        wpm: Int,
        peakHour: Int,
        totalWords: Int,
        currentArchetype: DictationVoiceArchetype?,
        calendar: Calendar
    ) -> DictationVoiceArchetype {
        guard !samples.isEmpty else { return .taskJuggler }

        var distinctApps = Set<String>()
        var categoryWords: [AppCategory: Int] = [:]
        var sampledWords = 0
        var sessionWordCounts: [Int] = []
        var editedSessions = 0
        var questionSessions = 0
        var planningSessions = 0
        var lateNightWords = 0
        var earlyMorningWords = 0

        let taskVerbs = ["plan", "todo", "task", "schedule", "organize", "prioritize", "manage", "remind"]

        for sample in samples {
            let wc = max(1, sample.wordCount)
            sampledWords += wc
            sessionWordCounts.append(wc)

            let cat = appCategory(bundleID: sample.appBundleID, appName: sample.appName)
            categoryWords[cat, default: 0] += wc
            if let app = cleanAppName(sample.appName) {
                distinctApps.insert(app.lowercased())
            }

            let raw = sample.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            let final = sample.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty && raw != final {
                editedSessions += 1
            }
            if final.contains("?") || final.lowercased().hasPrefix("how ") || final.lowercased().hasPrefix("why ") {
                questionSessions += 1
            }
            let lower = final.lowercased()
            if taskVerbs.contains(where: { lower.contains($0) }) || final.contains("\n- ") || final.contains("\n1.") {
                planningSessions += 1
            }

            let hour = calendar.component(.hour, from: sample.createdAt)
            if hour >= 22 || hour <= 3 { lateNightWords += wc }
            if hour >= 5 && hour <= 8 { earlyMorningWords += wc }
        }

        let sortedCounts = sessionWordCounts.sorted()
        let medianWords = sortedCounts[sortedCounts.count / 2]
        let wordTotal = max(1, sampledWords)
        let sessionTotal = Double(max(1, samples.count))

        let codeShare = Double(categoryWords[.codeTerminal] ?? 0) / Double(wordTotal)
        let notesShare = Double(categoryWords[.notesTasks] ?? 0) / Double(wordTotal)
        let aiShare = Double(categoryWords[.aiChat] ?? 0) / Double(wordTotal)
        let lateShare = Double(lateNightWords) / Double(wordTotal)
        let earlyShare = Double(earlyMorningWords) / Double(wordTotal)
        let editRate = Double(editedSessions) / sessionTotal
        let planRate = Double(planningSessions) / sessionTotal
        let questionRate = Double(questionSessions) / sessionTotal

        let candidates: [(DictationVoiceArchetype, Double)] = [
            (.taskJuggler, (distinctApps.count >= 3 ? 0.45 : 0.20) + notesShare * 0.7 + planRate * 0.8),
            (.architect, codeShare * 1.45 + (distinctApps.count >= 2 ? 0.1 : 0.0)),
            (.rewriteSpecialist, editRate * 1.1 + (medianWords >= 15 ? 0.2 : 0.0)),
            (.ideaMachine, aiShare * 1.3 + questionRate * 0.9),
            (.speedDemon, (wpm >= 145 ? 0.75 : Double(wpm) / 220.0) + (medianWords <= 28 ? 0.45 : 0.0)),
            (.wordsmith, min(1.0, Double(medianWords) / 55.0) * 1.15),
            (.nightOwl, lateShare * 1.65 + (peakHour >= 22 || peakHour <= 3 ? 0.25 : 0.0)),
            (.earlyBird, earlyShare * 1.65 + (peakHour >= 5 && peakHour <= 8 ? 0.25 : 0.0))
        ]

        guard let best = candidates.max(by: { lhs, rhs in
            if abs(lhs.1 - rhs.1) > 0.001 { return lhs.1 < rhs.1 }
            return lhs.0.rawValue > rhs.0.rawValue
        }) else { return .taskJuggler }

        // Prevent personality flip-flopping once past 500 words unless a challenger leads clearly.
        if totalWords >= DictationVoiceMilestones.stableWords,
           let currentArchetype,
           currentArchetype != best.0,
           let currentScore = candidates.first(where: { $0.0 == currentArchetype })?.1,
           best.1 - currentScore < DictationVoiceMilestones.hysteresisMargin
        {
            return currentArchetype
        }
        return best.0
    }

    private static func appCategory(bundleID: String?, appName: String?) -> AppCategory {
        let joined = [bundleID, appName].compactMap { $0?.lowercased() }.joined(separator: " ")
        if ["xcode", "vscode", "visual studio", "iterm", "terminal", "ghostty", "warp", "alacritty", "cursor", "zed"]
            .contains(where: { joined.contains($0) })
        {
            return .codeTerminal
        }
        if ["obsidian", "notion", "notes", "bear", "things", "todoist", "linear", "pages", "craft"]
            .contains(where: { joined.contains($0) })
        {
            return .notesTasks
        }
        if ["chatgpt", "claude", "perplexity", "szcast", "lmstudio", "ollama"]
            .contains(where: { joined.contains($0) })
        {
            return .aiChat
        }
        if ["slack", "messages", "mail", "spark", "discord", "teams", "telegram", "whatsapp", "zoom"]
            .contains(where: { joined.contains($0) })
        {
            return .communication
        }
        return .other
    }

    // MARK: - Safe NLTagger Topic Phrase Extractor

    static func extractSafeTopicPhrases(
        from samples: [DictationAnalyticsSample],
        maxTopics: Int = 4
    ) -> [String] {
        var counts: [String: Int] = [:]
        var displayByKey: [String: String] = [:]

        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        for sample in samples.prefix(250) {
            let text = sample.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 12,
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(text)
            else { continue }

            let snippet = text.count > 400 ? String(text.prefix(400)) : text
            tagger.string = snippet

            var taggedTokens: [(word: String, tag: NLTag)] = []
            tagger.enumerateTags(
                in: snippet.startIndex..<snippet.endIndex,
                unit: .word,
                scheme: .lexicalClass,
                options: [.omitWhitespace, .omitPunctuation, .omitOther]
            ) { tag, range in
                if let tag {
                    let token = String(snippet[range])
                    taggedTokens.append((token, tag))
                }
                return true
            }

            // Collect 1) gerund verb + noun phrase ("managing Obsidian vaults"), 2) noun/adj + noun ("SQL courses").
            for idx in taggedTokens.indices {
                let first = taggedTokens[idx]
                if first.tag == .verb && first.word.lowercased().hasSuffix("ing") && idx + 1 < taggedTokens.count {
                    let second = taggedTokens[idx + 1]
                    if second.tag == .noun || second.tag == .adjective || second.tag == .otherWord {
                        var parts = [first.word.lowercased(), second.word]
                        if idx + 2 < taggedTokens.count,
                           taggedTokens[idx + 2].tag == .noun || taggedTokens[idx + 2].tag == .otherWord
                        {
                            parts.append(taggedTokens[idx + 2].word)
                        }
                        recordTopicCandidate(parts.joined(separator: " "), counts: &counts, displayByKey: &displayByKey)
                    }
                } else if (first.tag == .noun || first.tag == .adjective) && idx + 1 < taggedTokens.count {
                    let second = taggedTokens[idx + 1]
                    if second.tag == .noun {
                        let candidate = "\(first.word) \(second.word)"
                        recordTopicCandidate(candidate, counts: &counts, displayByKey: &displayByKey)
                    }
                }
            }
        }

        let sorted = counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key.count > rhs.key.count
        }
        return sorted.prefix(maxTopics).compactMap { displayByKey[$0.key] }
    }

    private static func recordTopicCandidate(
        _ rawPhrase: String,
        counts: inout [String: Int],
        displayByKey: inout [String: String]
    ) {
        let words = rawPhrase.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (2...3).contains(words.count),
              let first = words.first?.lowercased(),
              let last = words.last?.lowercased(),
              !weakBoundaryWords.contains(first),
              !weakBoundaryWords.contains(last),
              !words.allSatisfy({ englishStopWords.contains($0.lowercased()) }),
              !DictationVocabularyExtractor.isSensitiveTextOrPath(rawPhrase),
              !DictationVocabularyExtractor.looksLikeSecretValue(rawPhrase)
        else { return }

        let key = rawPhrase.lowercased()
        counts[key, default: 0] += 1
        if displayByKey[key] == nil {
            displayByKey[key] = rawPhrase
        }
    }

    private static func computeAverageWPM(from samples: [DictationAnalyticsSample]) -> Int {
        let valid = samples.filter { $0.duration >= 0.5 && $0.wordCount > 0 }
        let words = valid.reduce(0) { $0 + $1.wordCount }
        let secs = valid.reduce(0.0) { $0 + $1.duration }
        guard secs > 1.0 && words > 0 else { return 0 }
        return max(10, min(300, Int(round((Double(words) / secs) * 60.0))))
    }

    private static func rankedAppNames(from samples: [DictationAnalyticsSample]) -> [String] {
        var counts: [String: Int] = [:]
        for sample in samples {
            guard let app = cleanAppName(sample.appName) else { continue }
            counts[app, default: 0] += max(1, sample.wordCount)
        }
        return counts.sorted { $0.value > $1.value }.prefix(4).map(\.key)
    }

    private static func cleanAppName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "System Input",
              !DictationVocabularyExtractor.isSensitiveApp(bundleID: nil, appName: trimmed)
        else { return nil }
        return trimmed
    }
}
