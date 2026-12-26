import Foundation

extension DictationCoordinator {
    @concurrent
    static func conditionedHistoryAudio(from url: URL, whisperMode: Bool) async -> [Float]? {
        guard !Task.isCancelled, let samples = DictationHistoryStore.loadAudioSamples(from: url),
              !samples.isEmpty, !Task.isCancelled else { return nil }
        return DictationAudioChunks.conditionForTranscription(samples, whisperMode: whisperMode)
    }

    func processHistoryTranscript(_ transcript: String, bundleID: String?, settings: AppSettings) -> String {
        var processed = DictationInsertionContext.stripControlCharacters(transcript)
        processed = DictationTextFormatter.stripHallucinations(processed)
        if settings.dictationS1Enabled || settings.dictationDeterministicBacktracks {
            processed = DictationTextFormatter.resolveBacktracks(processed)
        }
        processed = DictationTextFormatter.collapseRepetitions(processed)
        if settings.dictationConvertSpokenEmoji {
            processed = DictationTextFormatter.convertSpokenEmoji(processed)
        }
        if settings.dictationSpokenPunctuation {
            processed = DictationTextFormatter.convertSpokenPunctuation(processed)
        }
        if settings.dictationRemoveFillerWords {
            processed = DictationTextFormatter.removeFillerWords(processed)
        }
        processed = dictionaryStore.applyDictionaryAndPacks(processed)
        processed = dictionaryStore.applySnippets(processed)
        let appCategory = AppStyleRouter.category(for: bundleID)
        if settings.dictationCodeAndMarkdownSyntax {
            processed = DictationTextFormatter.formatSyntaxCommands(
                processed,
                isCodeContext: appCategory == .code,
                isNotesContext: appCategory == .notes
            )
        }
        processed = DictationTextFormatter.formatSpokenEnumerations(processed)
        var text = DictationTextFormatter.format(
            processed, context: nil,
            adaptCapitalization: settings.dictationAdaptsCapitalization)
        if settings.dictationAutoAppRouting {
            text = AppStyleRouter.applyCategoryFormatting(text, bundleID: bundleID)
        }
        return DictationInsertionContext.stripControlCharacters(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func rankContextCandidates(
        baseline: [(canonical: String, aliases: [String])], transcript: String, bundleID: String?,
        contextEnv: ContextEnvironment, evidence: DictationContextRanking.Evidence, gate: DictationContextGate
    ) -> [(canonical: String, aliases: [String])] {
        var blockedKeys = Set<String>()
        for blocked in dictionaryStore.blockedWords {
            let heard = DictationContextRanking.normalized(blocked.heard)
            let canonical = DictationContextRanking.normalized(blocked.canonical)
            guard !canonical.isEmpty else { continue }
            if heard.isEmpty {
                blockedKeys.insert("→" + canonical)
            } else {
                blockedKeys.insert("\(heard)→\(canonical)")
            }
        }
        var entriesByID: [String: DictationWordEntry] = [:]
        entriesByID.reserveCapacity(wordRepository.entries.count)
        for entry in wordRepository.entries where entriesByID[entry.id] == nil {
            entriesByID[entry.id] = entry
        }
        let inputs = DictationContextRanking.Inputs(
            request: gate.request,
            baseline: baseline.map { DictationContextRanking.Candidate($0.canonical, aliases: $0.aliases) },
            entries: entriesByID,
            protectedKeys: [],
            blockedKeys: blockedKeys,
            ambiguousKeys: [],
            activeBundleID: bundleID,
            now: contextEnv.dateNow(),
            isCommonWord: contextEnv.isCommonWord,
            phoneticKey: contextEnv.phoneticKey
        )
        guard let comparison = DictationContextRanking.compare(
            inputs,
            tokens: DictationContextRanking.tokens(from: transcript),
            evidence: evidence,
            current: gate.request
        ), let ordered = comparison.accepted(for: gate.request) else {
            return baseline
        }
        return ordered.map { ($0.spelling, $0.aliases) }
    }

    func combineVocabularyHints(
        customTerms: [String], screenTerms: [String], learnedPatternTerms: [String], repoTerms: [String]
    ) -> [String] {
        var merged: [String] = []
        merged.reserveCapacity(48)
        var seen = Set<String>()
        var leftoverCustom: [String] = []
        var leftoverRepo: [String] = []
        let totalCap = 48

        func takeUnique(from terms: [String], upTo limit: Int, overflow: inout [String]) {
            var added = 0
            for raw in terms {
                let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !term.isEmpty,
                      !dictionaryStore.isBlockedPair(heard: "", canonical: term)
                else { continue }
                let key = term.lowercased()
                guard !seen.contains(key) else { continue }
                if added < limit && merged.count < totalCap {
                    seen.insert(key)
                    merged.append(term)
                    added += 1
                } else {
                    overflow.append(term)
                }
            }
        }

        var unusedScreen: [String] = []
        var unusedPatterns: [String] = []
        // All four sources get a turn even when the recognizer keeps only 25 terms.
        takeUnique(from: customTerms, upTo: 8, overflow: &leftoverCustom)
        takeUnique(from: screenTerms, upTo: 7, overflow: &unusedScreen)
        takeUnique(from: learnedPatternTerms, upTo: 4, overflow: &unusedPatterns)
        takeUnique(from: repoTerms, upTo: 6, overflow: &leftoverRepo)
        var discarded: [String] = []
        takeUnique(from: leftoverCustom, upTo: 8, overflow: &discarded)
        takeUnique(from: unusedScreen, upTo: 5, overflow: &discarded)
        takeUnique(from: unusedPatterns, upTo: 4, overflow: &discarded)
        takeUnique(from: leftoverRepo, upTo: 6, overflow: &discarded)

        if merged.count < totalCap {
            var ignored: [String] = []
            takeUnique(from: leftoverCustom, upTo: totalCap - merged.count, overflow: &ignored)
        }
        if merged.count < totalCap {
            var ignored: [String] = []
            takeUnique(from: leftoverRepo, upTo: totalCap - merged.count, overflow: &ignored)
        }
        return merged
    }
}

extension TranscriptWord {
    func shiftedForDictation(by offset: Double) -> Self {
        Self(text: text, start: start + offset, end: end + offset, confidence: confidence)
    }
}

extension TranscriptSegment {
    func shiftedForDictation(by offset: Double) -> Self {
        Self(
            id: id, speaker: speaker, text: text, start: start + offset, end: end + offset,
            words: words.map { $0.shiftedForDictation(by: offset) }
        )
    }
}
