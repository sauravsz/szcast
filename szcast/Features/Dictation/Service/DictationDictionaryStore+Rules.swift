import AppKit
import Foundation

extension DictationDictionaryStore {
    // MARK: - Word Replacement / Post-Processing

    static let connectorWords: Set<String> = [
        "a", "an", "and", "at", "by", "for", "from", "in", "into", "of", "off", "on", "or", "per",
        "the", "to", "with"
    ]

    static let nonMergeFunctionWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "can", "did", "do", "for", "from",
        "had", "has", "have", "he", "her", "his", "i", "if", "in", "into", "is", "it", "its",
        "me", "my", "no", "not", "of", "off", "on", "or", "our", "out", "over", "per", "she",
        "so", "than", "that", "the", "them", "then", "they", "this", "to", "up", "us", "was",
        "we", "were", "what", "when", "who", "why", "will", "with", "you", "your"
    ]

    func isProtectedEnglishWord(_ lowerWord: String, knownKeys: Set<String>) -> Bool {
        guard !lowerWord.isEmpty else { return false }
        if Self.commonWords.contains(lowerWord) || DictationCommonEnglishLexicon.isCommonWord(lowerWord) {
            return true
        }
        if knownKeys.contains(lowerWord) {
            return false
        }
        if let cached = englishWordCache[lowerWord] {
            return cached
        }
        let known = NSSpellChecker.shared.checkSpelling(
            of: lowerWord,
            startingAt: 0,
            language: "en",
            wrap: false,
            inSpellDocumentWithTag: spellDocumentTag,
            wordCount: nil
        ).location == NSNotFound
        if englishWordCache.count > 4_000 {
            englishWordCache.removeAll(keepingCapacity: true)
        }
        englishWordCache[lowerWord] = known
        return known
    }

    static let commonWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "do", "for", "from", "go", "he", "her",
        "him", "his", "how", "i", "if", "in", "into", "is", "it", "its", "me", "my", "no", "not",
        "of", "off", "on", "one", "or", "our", "out", "over", "per", "say", "she", "so", "some",
        "than", "that", "the", "them", "then", "they", "this", "to", "two", "up", "us", "use",
        "very", "was", "we", "were", "what", "when", "who", "why", "will", "with", "you", "your",
        "about", "after", "again", "against", "almost", "along", "already", "also", "always", "among",
        "another", "answer", "anyone", "anything", "around", "because", "become", "before", "begin",
        "behind", "being", "below", "between", "better", "black", "bring", "build", "business", "cannot",
        "change", "check", "child", "children", "clean", "clear", "close", "color", "could", "country",
        "course", "create", "doing", "during", "early", "either", "enough", "every", "example", "family",
        "father", "feeling", "first", "follow", "found", "friend", "getting", "given", "going", "great",
        "group", "hand", "happy", "having", "heard", "heart", "helps", "higher", "house", "however",
        "important", "including", "inside", "instead", "interest", "issues", "keep", "keeping", "known",
        "large", "later", "learn", "least", "leave", "letter", "level", "light", "likely", "little",
        "local", "longer", "looking", "making", "maybe", "meaning", "might", "minute", "moment", "money",
        "month", "morning", "mother", "moving", "music", "myself", "name", "nearly", "never", "night",
        "nothing", "number", "often", "order", "other", "others", "outside", "paper", "parts", "party",
        "people", "person", "place", "please", "point", "power", "present", "pretty", "price", "print",
        "problem", "public", "quick", "quiet", "quite", "rather", "really", "reason", "record", "return",
        "right", "running", "school", "second", "seems", "sending", "sense", "several", "should", "shown",
        "shows", "simple", "since", "single", "small", "someone", "something", "sometimes", "sorry", "sound",
        "space", "speak", "special", "start", "state", "still", "story", "study", "stuff", "system",
        "taking", "thanks", "their", "theirs", "there", "these", "thing", "things", "think", "third",
        "those", "though", "thought", "three", "through", "today", "together", "tomorrow", "tonight",
        "total", "trying", "under", "until", "using", "usually", "value", "version", "video", "voice",
        "waiting", "wanted", "water", "where", "whether", "which", "while", "white", "whole", "whose",
        "within", "without", "woman", "women", "words", "working", "works", "world", "would", "write",
        "wrong", "years", "yesterday", "young", "yours", "yourself"
    ]

    private static let possessiveContractionHosts: Set<String> = [
        "he", "she", "it", "that", "there", "here", "what", "when", "where", "who", "how", "why",
        "let", "someone", "anyone", "everyone", "nobody", "something", "nothing", "everything"
    ]

    static func possessiveStemKey(_ lowerToken: String) -> String? {
        guard lowerToken.hasSuffix("'s") else { return nil }
        let stem = String(lowerToken.dropLast(2))
        guard stem.count >= 2,
              !stem.contains("'"),
              !possessiveContractionHosts.contains(stem)
        else { return nil }
        return stem
    }

    static func compileRules(
        _ rules: [ReplacementRule],
        normalizeApostrophes: Bool,
        allowPossessiveStem: Bool = false
    ) -> CompiledRuleSet {
        // Build O(n) longest-match prefix trie for word phrases + regex fallback for symbol/non-word phrases.
        let sorted = rules.sorted { $0.phrase.count > $1.phrase.count }
        let root = HotwordTrieNode()
        var maxWords = 1
        var fallback: [CompiledReplacementRule] = []
        let phraseTokenRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9'’]+(?:\s+[A-Za-z0-9'’]+)*$"#)

        for rule in sorted {
            let trimmed = rule.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if phraseTokenRegex?.firstMatch(in: trimmed, range: fullRange) != nil {
                let norm = normalizeApostrophes
                    ? trimmed.replacingOccurrences(of: "’", with: "'").lowercased()
                    : trimmed.lowercased()
                let parts = norm.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !parts.isEmpty else { continue }
                maxWords = max(maxWords, parts.count)
                var node = root
                for part in parts {
                    if let existing = node.children[part] {
                        node = existing
                    } else {
                        let next = HotwordTrieNode()
                        node.children[part] = next
                        node = next
                    }
                }
                if node.canonical == nil {
                    node.canonical = rule.canonical
                }
            } else {
                let escaped = NSRegularExpression.escapedPattern(for: trimmed)
                let body = normalizeApostrophes ? escaped.replacingOccurrences(of: "'", with: "['’]") : escaped
                let pattern = #"\b"# + body + #"\b"#
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let trigger: String? = (!normalizeApostrophes || (!trimmed.contains("'") && !trimmed.contains("’")))
                        ? trimmed.lowercased()
                        : nil
                    fallback.append(
                        CompiledReplacementRule(
                            regex: regex,
                            template: NSRegularExpression.escapedTemplate(for: rule.canonical),
                            lowercaseTrigger: trigger,
                            isIdentity: trimmed.caseInsensitiveCompare(rule.canonical) == .orderedSame
                        )
                    )
                }
            }
        }
        return CompiledRuleSet(
            trieRoot: root,
            maxPhraseWords: maxWords,
            normalizeApostrophes: normalizeApostrophes,
            allowPossessiveStem: allowPossessiveStem,
            regexFallback: fallback
        )
    }

    static func applyCompiled(_ ruleSet: CompiledRuleSet, to text: String) -> String {
        applyCompiled(ruleSet, to: text, protectedSpans: [], recordWrittenSpans: false).text
    }

    static func applyCompiled(
        _ ruleSet: CompiledRuleSet,
        to text: String,
        protectedSpans: [NSRange],
        recordWrittenSpans: Bool
    ) -> (text: String, protectedSpans: [NSRange]) {
        guard !text.isEmpty else { return (text, protectedSpans) }
        var result = text
        var trackedProtected = protectedSpans

        var identitySpans: [NSRange] = []
        if !ruleSet.regexFallback.isEmpty {
            let lowerResult = result.lowercased()
            let fullNSRange = NSRange(result.startIndex..<result.endIndex, in: result)
            for rule in ruleSet.regexFallback where rule.isIdentity {
                if let trigger = rule.lowercaseTrigger, !lowerResult.contains(trigger) {
                    continue
                }
                for match in rule.regex.matches(in: result, options: [], range: fullNSRange) {
                    identitySpans.append(match.range)
                }
            }
        }

        // Fast O(tokens * maxPhraseWords) trie scan across word boundaries.
        let tokens = ruleSet.trieRoot.children.isEmpty ? [] : wordTokens(in: result)
        if !tokens.isEmpty {
            let source = result as NSString
            var replacements: [(range: NSRange, replacement: String)] = []
            var idx = 0
            while idx < tokens.count {
                var node: HotwordTrieNode? = ruleSet.trieRoot
                var bestMatch: (endIdx: Int, canonical: String, trimSuffix: Int)?
                var probe = idx
                while probe < tokens.count && (probe - idx) < ruleSet.maxPhraseWords {
                    // ASCII tokenization can skip an entire phrase in another script. Never erase that gap.
                    if probe > idx, !hasWhitespaceOrHyphenGap(
                        in: source, from: tokens[probe - 1].range, to: tokens[probe].range
                    ) { break }
                    let rawTok = tokens[probe].surface
                    let key = ruleSet.normalizeApostrophes
                        ? rawTok.replacingOccurrences(of: "’", with: "'").lowercased()
                        : rawTok.lowercased()
                    if let next = node?.children[key] {
                        node = next
                        if let canon = next.canonical {
                            bestMatch = (probe, canon, 0)
                        }
                        probe += 1
                    } else if ruleSet.allowPossessiveStem,
                              let stemKey = Self.possessiveStemKey(key),
                              let stemNode = node?.children[stemKey],
                              let canon = stemNode.canonical
                    {
                        // Match `"Quentin's"` / `"Quentin’s"` against `"Quentin"` while keeping `'s`/`’s`.
                        bestMatch = (probe, canon, 2)
                        break
                    } else {
                        break
                    }
                }
                if let hit = bestMatch {
                    let rawCombined = NSUnionRange(tokens[idx].range, tokens[hit.endIdx].range)
                    guard rawCombined.length > hit.trimSuffix else {
                        idx += 1
                        continue
                    }
                    let combined = NSRange(
                        location: rawCombined.location,
                        length: rawCombined.length - hit.trimSuffix)
                    let intersectsProtected = trackedProtected.contains {
                        NSIntersectionRange($0, combined).length > 0
                    }
                    let isCoveredByIdentity = identitySpans.contains {
                        NSIntersectionRange($0, combined).length == combined.length
                    }
                    if intersectsProtected || isCoveredByIdentity {
                        idx += 1
                    } else {
                        replacements.append((combined, hit.canonical))
                        idx = hit.endIdx + 1
                    }
                } else {
                    idx += 1
                }
            }
            if !replacements.isEmpty {
                applyTrackedReplacements(
                    replacements,
                    to: &result,
                    protectedSpans: &trackedProtected,
                    recordWrittenSpans: recordWrittenSpans
                )
            }
        }

        if !ruleSet.regexFallback.isEmpty {
            var lowerResult = result.lowercased()
            for rule in ruleSet.regexFallback {
                if let trigger = rule.lowercaseTrigger, !lowerResult.contains(trigger) {
                    continue
                }
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                let matches = rule.regex.matches(in: result, options: [], range: range)
                guard !matches.isEmpty else { continue }
                var ruleReplacements: [(range: NSRange, replacement: String)] = []
                for match in matches {
                    if trackedProtected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                        continue
                    }
                    let replacement = rule.regex.replacementString(
                        for: match, in: result, offset: 0, template: rule.template
                    )
                    ruleReplacements.append((match.range, replacement))
                }
                if !ruleReplacements.isEmpty {
                    applyTrackedReplacements(
                        ruleReplacements,
                        to: &result,
                        protectedSpans: &trackedProtected,
                        recordWrittenSpans: recordWrittenSpans
                    )
                    lowerResult = result.lowercased()
                }
            }
        }
        return (result, trackedProtected)
    }

    private static func applyTrackedReplacements(
        _ replacements: [(range: NSRange, replacement: String)],
        to text: inout String,
        protectedSpans: inout [NSRange],
        recordWrittenSpans: Bool
    ) {
        let mutable = NSMutableString(string: text)
        for rep in replacements.reversed() {
            let replacementLen = (rep.replacement as NSString).length
            let delta = replacementLen - rep.range.length
            let repEnd = NSMaxRange(rep.range)
            if delta != 0 {
                for index in protectedSpans.indices where protectedSpans[index].location >= repEnd {
                    protectedSpans[index].location += delta
                }
            }
            mutable.replaceCharacters(in: rep.range, with: rep.replacement)
            if recordWrittenSpans && replacementLen > 0 {
                protectedSpans.append(NSRange(location: rep.range.location, length: replacementLen))
            }
        }
        text = mutable as String
    }

    private static func compileWordRules(_ entries: [CustomWord]) -> CompiledRuleSet {
        var rules: [ReplacementRule] = []
        for word in entries {
            let canon = word.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !canon.isEmpty else { continue }
            for alias in word.aliases {
                let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    rules.append(ReplacementRule(phrase: clean, canonical: canon))
                }
            }
            rules.append(ReplacementRule(phrase: canon, canonical: canon))
        }
        return compileRules(rules, normalizeApostrophes: true, allowPossessiveStem: true)
    }

    private func manualCustomRules() -> CompiledRuleSet {
        if let cachedManualCustomRules { return cachedManualCustomRules }
        let compiled = Self.compileWordRules(words.filter { !$0.isAutoLearned })
        cachedManualCustomRules = compiled
        return compiled
    }

    private func learnedCustomRules() -> CompiledRuleSet {
        if let cachedLearnedCustomRules { return cachedLearnedCustomRules }
        let compiled = Self.compileWordRules(words.filter { $0.isAutoLearned })
        cachedLearnedCustomRules = compiled
        return compiled
    }

    private func packRules() -> CompiledRuleSet {
        if let cachedPackRules { return cachedPackRules }
        var rules: [ReplacementRule] = []
        for pack in enabledPacks {
            guard let dict = packTerms[pack] else { continue }
            for (canonical, aliases) in dict {
                let canon = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !canon.isEmpty else { continue }
                for alias in aliases {
                    let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        rules.append(ReplacementRule(phrase: clean, canonical: canon))
                    }
                }
                if pack == .brands || canon != canon.lowercased() {
                    rules.append(ReplacementRule(phrase: canon, canonical: canon))
                }
            }
        }
        let compiled = Self.compileRules(rules, normalizeApostrophes: true, allowPossessiveStem: true)
        cachedPackRules = compiled
        return compiled
    }

    func snippetRules() -> CompiledRuleSet {
        if let cachedSnippetRules { return cachedSnippetRules }
        let rules = snippets.compactMap { snippet -> ReplacementRule? in
            let kw = snippet.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kw.isEmpty else { return nil }
            return ReplacementRule(phrase: kw, canonical: snippet.expansion)
        }
        let compiled = Self.compileRules(rules, normalizeApostrophes: false)
        cachedSnippetRules = compiled
        return compiled
    }

    func applyDictionaryAndPacks(_ text: String) -> String {
        let manualPass = Self.applyCompiled(
            manualCustomRules(),
            to: text,
            protectedSpans: [],
            recordWrittenSpans: true
        )
        let learnedPass = Self.applyCompiled(
            learnedCustomRules(),
            to: manualPass.text,
            protectedSpans: manualPass.protectedSpans,
            recordWrittenSpans: true
        )
        let packPass = Self.applyCompiled(
            packRules(),
            to: learnedPass.text,
            protectedSpans: learnedPass.protectedSpans,
            recordWrittenSpans: false
        )
        return applyPhoneticRecovery(to: packPass.text, protectedSpans: packPass.protectedSpans)
    }

    func promptVocabularyHint(for transcript: String? = nil, maxTerms: Int = 40) -> [String] {
        guard maxTerms > 0 else { return [] }
        let sortedCustom = words.sorted { !$0.isAutoLearned && $1.isAutoLearned }
        var seen = Set<String>()
        var selected: [String] = []
        var totalChars = 0

        func appendTerm(_ raw: String) -> Bool {
            let clean = Self.sanitizeTerm(raw)
            let key = clean.lowercased()
            guard !clean.isEmpty, !seen.contains(key) else { return true }
            guard selected.count < maxTerms, totalChars + clean.count <= 450 else { return false }
            seen.insert(key)
            selected.append(clean)
            totalChars += clean.count + 2
            return true
        }

        let trimmedTranscript = transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedTranscript.isEmpty {
            for word in sortedCustom where !appendTerm(word.canonical) {
                return selected
            }
            return selected
        }

        let transcriptLower = trimmedTranscript.lowercased()
        let tokens = Self.wordTokens(in: trimmedTranscript)
        let tokenNorms = Set(tokens.map(\.normalized).filter { $0.count >= 2 })
        let tokenSkeletons = Set(tokens.map { Self.phoneticSkeleton($0.normalized) }.filter { !$0.isEmpty })
        let tokenSkelChars = tokenSkeletons.filter { $0.count >= 3 }.map { Array($0) }

        func matchesTranscript(_ word: CustomWord) -> Bool {
            var scratch: [Int] = []
            for candidate in [word.canonical] + word.aliases {
                let clean = Self.sanitizeTerm(candidate)
                guard !clean.isEmpty else { continue }
                if clean.count >= 4 && transcriptLower.contains(clean.lowercased()) {
                    return true
                }
                let candNorm = Self.normalizedAlphaNumeric(clean)
                if candNorm.count >= 2 {
                    if tokenNorms.contains(candNorm) { return true }
                    let candSkel = Self.phoneticSkeleton(candNorm)
                    if !candSkel.isEmpty && tokenSkeletons.contains(candSkel) { return true }
                }
                let candTokens = Self.wordTokens(in: clean)
                let singleWord = candTokens.count == 1
                if candTokens.contains(where: { tok in
                    guard !Self.nonMergeFunctionWords.contains(tok.normalized),
                          tok.normalized.count >= 3 || (singleWord && tok.normalized.count >= 2)
                    else { return false }
                    if tokenNorms.contains(tok.normalized) { return true }
                    let skel = Self.phoneticSkeleton(tok.normalized)
                    if !skel.isEmpty && tokenSkeletons.contains(skel) { return true }
                    if skel.count >= 3 {
                        let chars = Array(skel)
                        return tokenSkelChars.contains {
                            abs($0.count - chars.count) <= 1
                                && Self.charEditDistance(chars, $0, rowScratch: &scratch) <= 1
                        }
                    }
                    return false
                }) {
                    return true
                }
            }
            return false
        }

        var transcriptMatching: [CustomWord] = []
        var otherCustom: [CustomWord] = []
        transcriptMatching.reserveCapacity(min(sortedCustom.count, maxTerms))
        otherCustom.reserveCapacity(sortedCustom.count)
        for word in sortedCustom {
            if matchesTranscript(word) {
                transcriptMatching.append(word)
            } else {
                otherCustom.append(word)
            }
        }

        for word in transcriptMatching where !appendTerm(word.canonical) {
            return selected
        }

        for pack in enabledPacks {
            guard let dict = packTerms[pack] else { continue }
            for canonical in dict.keys.sorted() {
                let norm = Self.normalizedAlphaNumeric(canonical)
                guard norm.count >= 4 else { continue }
                let skeleton = Self.phoneticSkeleton(norm)
                if transcriptLower.contains(canonical.lowercased()) || tokenSkeletons.contains(skeleton) {
                    if !appendTerm(canonical) { return selected }
                }
            }
        }

        for word in otherCustom where !appendTerm(word.canonical) {
            return selected
        }
        return selected
    }

    // A Latin fragment inside a mixed-script word or identifier is not a standalone correction.
    private static let tokenRegex = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{M}\p{N}_'’])[A-Za-z0-9'’]+(?![\p{L}\p{M}\p{N}_'’])"#)

    static func wordTokens(in text: String) -> [(range: NSRange, surface: String, normalized: String)] {
        guard let tokenRegex else { return [] }
        let nsText = text as NSString
        let matches = tokenRegex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        return matches.map { match in
            let surface = nsText.substring(with: match.range)
            return (match.range, surface, normalizedAlphaNumeric(surface))
        }
    }

    static func normalizedAlphaNumeric(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func hasWhitespaceOrHyphenGap(
        in text: NSString,
        from firstRange: NSRange,
        to secondRange: NSRange
    ) -> Bool {
        let gapStart = firstRange.location + firstRange.length
        let gapLen = secondRange.location - gapStart
        guard gapLen > 0, gapStart >= 0, gapStart + gapLen <= text.length else { return false }
        let gap = text.substring(with: NSRange(location: gapStart, length: gapLen))
        return gap.unicodeScalars.allSatisfy { $0 == " " || $0 == "\t" || $0 == "-" }
    }

}
