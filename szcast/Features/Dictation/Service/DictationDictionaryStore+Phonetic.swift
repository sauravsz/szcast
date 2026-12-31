import Foundation

extension DictationDictionaryStore {
    // MARK: - Phonetic Recovery

    private static func makePhoneticTarget(
        canonical: String,
        normalized: String,
        isShortAcronym: Bool
    ) -> PhoneticTarget? {
        let skeleton = phoneticSkeleton(normalized)
        guard let initial = skeleton.first, !skeleton.isEmpty else { return nil }
        let skeletonChars = Array(skeleton)
        return PhoneticTarget(
            canonical: canonical,
            normalized: normalized,
            normalizedCount: normalized.count,
            foldedChars: acousticFold(normalized),
            skeleton: skeleton,
            skeletonChars: skeletonChars,
            skeletonCount: skeletonChars.count,
            initialGroup: initial,
            isShortAcronym: isShortAcronym
        )
    }

    private func phoneticTargets() -> [PhoneticTarget] {
        if let cachedPhoneticTargets { return cachedPhoneticTargets }
        var targets: [PhoneticTarget] = []
        targets.reserveCapacity(words.count)
        var seen = Set<String>()
        for word in words {
            let canon = word.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            let norm = Self.normalizedAlphaNumeric(canon)
            let hasLowercase = canon.unicodeScalars.contains { CharacterSet.lowercaseLetters.contains($0) }
            let upperAndDigitCount = canon.unicodeScalars.filter {
                CharacterSet.uppercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0)
            }.count
            let isShortAcronym = norm.count >= 2 && !Self.commonWords.contains(norm) && (
                (norm.count <= 3 && upperAndDigitCount >= 2) ||
                (!hasLowercase && upperAndDigitCount >= 2 && norm.count <= 6)
            )
            guard norm.count >= 4 || isShortAcronym, seen.insert(norm).inserted else { continue }
            if let target = Self.makePhoneticTarget(canonical: canon, normalized: norm, isShortAcronym: isShortAcronym) {
                targets.append(target)
            }
        }
        cachedPhoneticTargets = targets
        return targets
    }

    private func knownCanonicalTerms() -> (all: Set<String>, multiWordBlock: Set<String>) {
        if let cachedKnownCanonicalTerms { return cachedKnownCanonicalTerms }
        var all = Set(words.map { $0.canonical.lowercased() })
        var multiWordBlock = all
        for pack in enabledPacks {
            guard let dict = packTerms[pack] else { continue }
            for canonical in dict.keys {
                let lower = canonical.lowercased()
                all.insert(lower)
                // Ordinary Everyday English words should not block multi-word custom phrases like "Point of Sale".
                if pack != .common {
                    multiWordBlock.insert(lower)
                }
            }
        }
        let result = (all: all, multiWordBlock: multiWordBlock)
        cachedKnownCanonicalTerms = result
        return result
    }

    private func protectedNormalizedKeys() -> Set<String> {
        if let cachedProtectedNormalizedKeys { return cachedProtectedNormalizedKeys }
        var keys = Set<String>()
        keys.reserveCapacity(words.count + 256)
        for word in words {
            keys.insert(Self.normalizedAlphaNumeric(word.canonical))
        }
        for pack in enabledPacks {
            for canon in (packTerms[pack] ?? [:]).keys {
                keys.insert(Self.normalizedAlphaNumeric(canon))
            }
        }
        cachedProtectedNormalizedKeys = keys
        return keys
    }

    func applyPhoneticRecovery(to text: String, protectedSpans: [NSRange] = []) -> String {
        guard !text.isEmpty else { return text }
        let targets = phoneticTargets()
        guard !targets.isEmpty else { return text }
        let tokens = Self.wordTokens(in: text)
        guard !tokens.isEmpty else { return text }

        let known = knownCanonicalTerms()
        let source = text as NSString
        var replacements: [(range: NSRange, replacement: String)] = []
        var idx = 0

        while idx < tokens.count {
            var matched: (spanCount: Int, range: NSRange, canonical: String)?

            for span in [3, 2, 1] where idx + span <= tokens.count {
                let slice = tokens[idx..<(idx + span)]
                let combinedNSRange = NSUnionRange(slice[slice.startIndex].range, slice[slice.endIndex - 1].range)
                if protectedSpans.contains(where: { NSIntersectionRange($0, combinedNSRange).length > 0 }) {
                    continue
                }
                if span > 1, !((idx + 1)..<(idx + span)).allSatisfy({
                    Self.hasWhitespaceOrHyphenGap(in: source, from: tokens[$0 - 1].range, to: tokens[$0].range)
                }) { continue }
                let surface = source.substring(with: combinedNSRange)
                let lowerSurface = surface.lowercased()

                let normalizedLower = lowerSurface.replacingOccurrences(of: "’", with: "'")
                if span == 1 && (
                    isProtectedEnglishWord(lowerSurface, knownKeys: known.all)
                        || known.all.contains(lowerSurface)
                        || Self.possessiveStemKey(normalizedLower).map(known.all.contains) == true
                ) {
                    continue
                }
                if span > 1 {
                    let lowerTokens = slice.map { $0.surface.lowercased() }
                    let allCommon = lowerTokens.allSatisfy { Self.commonWords.contains($0) }
                    if allCommon || slice.contains(where: { known.multiWordBlock.contains($0.surface.lowercased()) }) {
                        continue
                    }
                    // Preserve legitimate ordinary phrases like "the house" while allowing phrases such as "Point of Sale".
                    let hasNonConnectorContent = lowerTokens.contains {
                        !Self.commonWords.contains($0) && !Self.connectorWords.contains($0)
                    }
                    guard hasNonConnectorContent else { continue }
                }

                let norm = Self.normalizedAlphaNumeric(surface)
                guard norm.count >= 2 else { continue }
                if let candidate = Self.bestPhoneticMatch(
                    normalizedSurface: norm,
                    isMultiWord: span > 1,
                    targets: targets
                ), !isBlockedPair(heard: surface, canonical: candidate) {
                    matched = (span, combinedNSRange, candidate)
                    break
                }
            }

            if let hit = matched {
                replacements.append((hit.range, hit.canonical))
                idx += hit.spanCount
            } else {
                idx += 1
            }
        }

        guard !replacements.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for item in replacements.reversed() {
            mutable.replaceCharacters(in: item.range, with: item.replacement)
        }
        return mutable as String
    }

    static func phoneticSkeleton(_ normalized: String) -> String {
        var s = normalized
        for (pair, repl) in [
            ("ph", "f"), ("gh", "g"), ("kn", "n"), ("wr", "r"), ("sh", "x"),
            ("ch", "x"), ("ti", "x"), ("ci", "x"), ("qu", "k")
        ] {
            s = s.replacingOccurrences(of: pair, with: repl)
        }
        let mapChar: (Character) -> Character = { ch in
            switch ch {
            case "c", "q": return "k"
            case "z": return "s"
            case "w": return "v"
            case "d": return "t"
            case "b": return "p"
            case "j": return "g"
            default: return ch
            }
        }
        var out = ""
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        for (index, rawChar) in s.enumerated() {
            let mapped = mapChar(rawChar)
            if index > 0 && vowels.contains(mapped) { continue }
            if out.last != mapped { out.append(mapped) }
        }
        return out
    }

    private static func bestPhoneticMatch(
        normalizedSurface: String,
        isMultiWord: Bool,
        targets: [PhoneticTarget],
        tightMultiWord: Bool = false
    ) -> String? {
        let surfaceSkel = phoneticSkeleton(normalizedSurface)
        guard let surfaceInit = surfaceSkel.first, !surfaceSkel.isEmpty else { return nil }
        let surfaceCount = normalizedSurface.count
        let surfaceFolded = acousticFold(normalizedSurface)
        let surfaceSkelChars = Array(surfaceSkel)
        let surfaceSkelCount = surfaceSkelChars.count
        var dpScratch: [Double] = []
        var skelRowScratch: [Int] = []
        var best: (canonical: String, score: Double)?

        for target in targets {
            if target.isShortAcronym {
                if !isMultiWord && surfaceCount == 3 {
                    guard target.normalizedCount == 3 else { continue }
                }
                // Require a tight match for single tokens so “app” never becomes “API”.
                let minLen = isMultiWord ? 2 : max(2, target.normalizedCount)
                guard surfaceCount >= minLen, abs(target.normalizedCount - surfaceCount) <= 3 else { continue }
                let skelMatch = target.skeleton == surfaceSkel
                let dist = acousticEditDistance(surfaceFolded, target.foldedChars, dpScratch: &dpScratch)
                if isMultiWord {
                    guard skelMatch || dist <= 0.6 else { continue }
                } else {
                    guard dist <= 0.45 else { continue }
                }
                guard target.initialGroup == surfaceInit || dist <= 0.45 else { continue }
                let score = 1.0 + (skelMatch ? 0.3 : 0.0) - dist * 0.25
                if best == nil || score > best!.score {
                    best = (target.canonical, score)
                }
                continue
            }

            guard surfaceCount >= 4, abs(target.normalizedCount - surfaceCount) <= 3 else { continue }
            let skelMatch = target.skeleton == surfaceSkel
            if !skelMatch {
                guard abs(surfaceSkelCount - target.skeletonCount) <= 1,
                      charEditDistance(surfaceSkelChars, target.skeletonChars, rowScratch: &skelRowScratch) <= 1
                else { continue }
            }

            let distance = acousticEditDistance(surfaceFolded, target.foldedChars, dpScratch: &dpScratch)
            let maxLen = max(surfaceCount, target.normalizedCount)
            let similarity = 1.0 - distance / Double(max(1, maxLen))
            let maxEdits: Double = isMultiWord
                ? (tightMultiWord ? 1.0 : (skelMatch ? 2.2 : 1.15))
                : (maxLen <= 5 ? 1.0 : (maxLen <= 9 ? 2.0 : 3.0))
            let minSimilarity = isMultiWord
                ? (tightMultiWord ? 0.85 : 0.78)
                : (skelMatch ? 0.58 : 0.72)

            if !isMultiWord && maxLen <= 5 && distance > 0.6 {
                guard target.initialGroup == surfaceInit else { continue }
            }
            guard target.initialGroup == surfaceInit || distance <= 1.0 else { continue }
            guard distance <= maxEdits, similarity >= minSimilarity else { continue }

            let score = similarity + (skelMatch ? 0.25 : 0.0)
            if best == nil || score > best!.score {
                best = (target.canonical, score)
            }
        }
        return best?.canonical
    }

    private static func candidateListsEqual(
        _ lhs: [(canonical: String, aliases: [String])],
        _ rhs: [(canonical: String, aliases: [String])]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for idx in lhs.indices {
            if lhs[idx].canonical != rhs[idx].canonical || lhs[idx].aliases != rhs[idx].aliases {
                return false
            }
        }
        return true
    }

    /// Recheck the current block list after background ranking, before applying any learned corrections.
    func applyRankedRecovery(to text: String, candidates: [(canonical: String, aliases: [String])]) -> String {
        guard !text.isEmpty, !candidates.isEmpty else { return text }
        guard !blockedWords.isEmpty else { return applyContextualPhoneticRecovery(to: text, candidates: candidates) }
        let blocks = blocksByCanonical()
        let lowerText = text.lowercased()
        let allowed = candidates.compactMap { candidate -> (canonical: String, aliases: [String])? in
            let key = Self.sanitizeTerm(candidate.canonical).lowercased()
            guard let heard = blocks[key] else { return candidate }
            guard !heard.contains(""), !heard.contains(where: { lowerText.contains($0) }) else { return nil }
            let aliases = candidate.aliases.filter { !heard.contains(Self.sanitizeTerm($0).lowercased()) }
            guard candidate.aliases.isEmpty || !aliases.isEmpty else { return nil }
            return (candidate.canonical, aliases)
        }
        return applyContextualPhoneticRecovery(to: text, candidates: allowed)
    }

    /// Applies screen-context and high-confidence Mac-repository phonetic/alias recovery without altering common English words.
    func applyContextualPhoneticRecovery(
        to text: String,
        candidates: [(canonical: String, aliases: [String])]
    ) -> String {
        guard !text.isEmpty, !candidates.isEmpty else { return text }

        let protectedKeys = protectedNormalizedKeys()
        let compiledAliases: CompiledRuleSet?
        let targets: [PhoneticTarget]
        let acronym3Keys: Set<String>
        let minTargetNormLen: Int
        let maxTargetNormLen: Int

        if let cached = cachedContextualRecovery,
           Self.candidateListsEqual(cached.candidates, candidates)
        {
            compiledAliases = cached.aliasRules
            targets = cached.targets
            acronym3Keys = cached.acronym3Keys
            minTargetNormLen = cached.minTargetNormLen
            maxTargetNormLen = cached.maxTargetNormLen
        } else {
            // Apply confirmed repo aliases first via trie, then phonetic recovery for near-miss transcriptions.
            var aliasRules: [ReplacementRule] = []
            // Only reuse the previous list's immutable targets. Rebuild aliases and preserve this request's order.
            var previous: [String: PhoneticTarget] = [:]
            if let cached = cachedContextualRecovery {
                for target in cached.targets.prefix(400) { previous[target.canonical] = target }
            }
            var builtTargets: [PhoneticTarget] = []
            builtTargets.reserveCapacity(candidates.count)
            var builtAcronym3Keys = Set<String>()
            var targetSeen = Set<String>()
            var minLen = Int.max
            var maxLen = 0

            func appendTarget(_ target: PhoneticTarget) {
                builtTargets.append(target)
                if target.isShortAcronym && target.normalizedCount == 3 {
                    builtAcronym3Keys.insert(target.normalized)
                }
                minLen = min(minLen, target.normalizedCount)
                maxLen = max(maxLen, target.normalizedCount)
            }

            for candidate in candidates {
                let clean = Self.sanitizeTerm(candidate.canonical)
                guard !clean.isEmpty else { continue }
                for alias in candidate.aliases {
                    let cleanAlias = Self.sanitizeTerm(alias)
                    if !cleanAlias.isEmpty, !isBlockedPair(heard: cleanAlias, canonical: clean) {
                        aliasRules.append(ReplacementRule(phrase: cleanAlias, canonical: clean))
                    }
                }
                guard !isBlockedWord(clean) else { continue }
                if let target = previous[clean] {
                    if targetSeen.insert(target.normalized).inserted { appendTarget(target) }
                    continue
                }
                let norm = Self.normalizedAlphaNumeric(clean)
                guard norm.count >= 3,
                      !protectedKeys.contains(norm),
                      !Self.commonWords.contains(norm),
                      !DictationCommonEnglishLexicon.isCommonWord(norm),
                      clean.contains(" ") || !DictationVocabularyExtractor.isGenericEnglishTerm(
                          clean,
                          isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
                      ),
                      targetSeen.insert(norm).inserted
                else { continue }
                let hasLowercase = clean.unicodeScalars.contains { CharacterSet.lowercaseLetters.contains($0) }
                let upperAndDigitCount = clean.unicodeScalars.filter {
                    CharacterSet.uppercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0)
                }.count
                let isAcronym = norm.count >= 2 && (
                    (norm.count <= 3 && upperAndDigitCount >= 2) ||
                    (!hasLowercase && upperAndDigitCount >= 2 && norm.count <= 6)
                )
                if let target = Self.makePhoneticTarget(
                    canonical: clean,
                    normalized: norm,
                    isShortAcronym: isAcronym
                ) {
                    appendTarget(target)
                }
            }

            compiledAliases = aliasRules.isEmpty
                ? nil
                : Self.compileRules(aliasRules, normalizeApostrophes: true, allowPossessiveStem: true)
            targets = builtTargets
            acronym3Keys = builtAcronym3Keys
            minTargetNormLen = minLen
            maxTargetNormLen = maxLen
            cachedContextualRecovery = (
                candidates,
                compiledAliases,
                targets,
                acronym3Keys,
                minTargetNormLen,
                maxTargetNormLen
            )
        }

        var result = text
        var confirmed = IndexSet()
        if let compiledAliases {
            let pass = Self.applyCompiled(compiledAliases, to: text, protectedSpans: [], recordWrittenSpans: true)
            result = pass.text
            for span in pass.protectedSpans { confirmed.insert(integersIn: span.location..<NSMaxRange(span)) }
        }
        guard !targets.isEmpty else { return result }

        let tokens = Self.wordTokens(in: result)
        guard !tokens.isEmpty else { return result }

        let nsResult = result as NSString
        func overlapsAlias(_ range: NSRange) -> Bool {
            !confirmed.isEmpty && confirmed.intersects(integersIn: range.location..<NSMaxRange(range))
        }
        var replacements: [(range: NSRange, canonical: String)] = []
        var idx = 0
        while idx < tokens.count {
            if overlapsAlias(tokens[idx].range) {
                idx += 1
                continue
            }
            if idx + 2 < tokens.count,
               !overlapsAlias(NSUnionRange(tokens[idx].range, tokens[idx + 2].range)),
               Self.hasWhitespaceOrHyphenGap(in: nsResult, from: tokens[idx].range, to: tokens[idx + 1].range),
               Self.hasWhitespaceOrHyphenGap(in: nsResult, from: tokens[idx + 1].range, to: tokens[idx + 2].range)
            {
                let n1 = tokens[idx].normalized
                let n2 = tokens[idx + 1].normalized
                let n3 = tokens[idx + 2].normalized
                // Spelled initials must match a known acronym exactly. Never guess a three-letter name.
                if !acronym3Keys.isEmpty, n1.count == 1, n2.count == 1, n3.count == 1,
                   tokens[idx...(idx + 2)].allSatisfy({ $0.surface.count == 1 && $0.surface.first?.isLetter == true }),
                   acronym3Keys.contains(n1 + n2 + n3),
                   let exact = targets.first(where: { $0.isShortAcronym && $0.normalized == n1 + n2 + n3 }) {
                    let range = NSUnionRange(tokens[idx].range, tokens[idx + 2].range)
                    if !isBlockedPair(heard: nsResult.substring(with: range), canonical: exact.canonical) {
                        replacements.append((range, exact.canonical))
                        idx += 3
                        continue
                    }
                }
                let n2Allowed = !Self.nonMergeFunctionWords.contains(n2) || Self.connectorWords.contains(n2)
                if !Self.nonMergeFunctionWords.contains(n1),
                   n2Allowed,
                   !Self.nonMergeFunctionWords.contains(n3)
                {
                    let combined = n1 + n2 + n3
                    let threeWordRange = NSUnionRange(tokens[idx].range, tokens[idx + 2].range)
                    let threeWordSurface = nsResult.substring(with: threeWordRange)
                    if combined.count >= 5,
                       combined.count >= minTargetNormLen - 3,
                       combined.count <= maxTargetNormLen + 3,
                       let match = Self.bestPhoneticMatch(
                           normalizedSurface: combined,
                           isMultiWord: true,
                           targets: targets,
                           tightMultiWord: true
                       ),
                       !isBlockedPair(heard: threeWordSurface, canonical: match),
                       !match.contains(" ")
                           || Self.normalizedAlphaNumeric(match) != combined
                           || match != threeWordSurface
                    {
                        replacements.append((threeWordRange, match))
                        idx += 3
                        continue
                    }
                }
            }

            if idx + 1 < tokens.count,
               !overlapsAlias(NSUnionRange(tokens[idx].range, tokens[idx + 1].range)),
               Self.hasWhitespaceOrHyphenGap(in: nsResult, from: tokens[idx].range, to: tokens[idx + 1].range)
            {
                let n1 = tokens[idx].normalized
                let n2 = tokens[idx + 1].normalized
                if !Self.nonMergeFunctionWords.contains(n1) && !Self.nonMergeFunctionWords.contains(n2) {
                    let combined = n1 + n2
                    let twoWordRange = NSUnionRange(tokens[idx].range, tokens[idx + 1].range)
                    let twoWordSurface = nsResult.substring(with: twoWordRange)
                    if combined.count >= 5,
                       combined.count >= minTargetNormLen - 3,
                       combined.count <= maxTargetNormLen + 3,
                       let match = Self.bestPhoneticMatch(
                           normalizedSurface: combined,
                           isMultiWord: true,
                           targets: targets,
                           tightMultiWord: true
                       ),
                       !isBlockedPair(heard: twoWordSurface, canonical: match),
                       !match.contains(" ")
                           || Self.normalizedAlphaNumeric(match) != combined
                           || match != twoWordSurface
                    {
                        replacements.append((twoWordRange, match))
                        idx += 2
                        continue
                    }
                }
            }

            let tok = tokens[idx]
            let allowThreeCharAcronym = tok.normalized.count == 3
                && (!isProtectedEnglishWord(tok.normalized, knownKeys: protectedKeys)
                    || acronym3Keys.contains(tok.normalized))
            let allowToken = tok.normalized.count >= 4
                ? !isProtectedEnglishWord(tok.normalized, knownKeys: protectedKeys)
                : allowThreeCharAcronym
            if allowToken,
               tok.normalized.count >= minTargetNormLen - 3,
               tok.normalized.count <= maxTargetNormLen + 3,
               !protectedKeys.contains(tok.normalized),
               let match = Self.bestPhoneticMatch(
                   normalizedSurface: tok.normalized,
                   isMultiWord: false,
                   targets: targets
               ),
               !isBlockedPair(heard: tok.surface, canonical: match),
               match != tok.surface
            {
                replacements.append((tok.range, match))
            }
            idx += 1
        }

        guard !replacements.isEmpty else { return result }
        let mutable = NSMutableString(string: result)
        for item in replacements.reversed() {
            mutable.replaceCharacters(in: item.range, with: item.canonical)
        }
        return mutable as String
    }

    /// Folds common phonetic digraphs (`ph->f`, `ck->k`) and geminate repeats in a single zero-intermediate-String pass.
    private static func acousticFold(_ input: String) -> [Character] {
        let chars = Array(input)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let mapped: Character
            if i + 1 < chars.count {
                if chars[i] == "p" && chars[i + 1] == "h" {
                    mapped = "f"
                    i += 2
                } else if chars[i] == "c" && chars[i + 1] == "k" {
                    mapped = "k"
                    i += 2
                } else {
                    mapped = chars[i]
                    i += 1
                }
            } else {
                mapped = chars[i]
                i += 1
            }
            if out.last != mapped {
                out.append(mapped)
            }
        }
        return out
    }

    /// Weighted Damerau-Levenshtein distance reusing a flat 1D scratch buffer to avoid inner-loop heap allocations.
    private static func acousticEditDistance(_ s: [Character], _ t: [Character], dpScratch: inout [Double]) -> Double {
        if s.isEmpty { return Double(t.count) }
        if t.isEmpty { return Double(s.count) }
        let m = s.count
        let n = t.count
        let stride = n + 1
        let needed = (m + 1) * stride
        if dpScratch.count < needed {
            dpScratch = [Double](repeating: 0.0, count: needed)
        }
        for i in 0...m { dpScratch[i * stride] = Double(i) }
        for j in 0...n { dpScratch[j] = Double(j) }

        for i in 1...m {
            let row = i * stride
            let prevRow = (i - 1) * stride
            for j in 1...n {
                let subCost = substitutionCost(s[i - 1], t[j - 1])
                var best = min(
                    dpScratch[prevRow + j] + 1.0,
                    dpScratch[row + j - 1] + 1.0,
                    dpScratch[prevRow + j - 1] + subCost
                )
                if i > 1, j > 1, s[i - 1] == t[j - 2], s[i - 2] == t[j - 1] {
                    best = min(best, dpScratch[(i - 2) * stride + (j - 2)] + 0.55)
                }
                dpScratch[row + j] = best
            }
        }
        return dpScratch[m * stride + n]
    }

    static func charEditDistance(_ s: [Character], _ t: [Character], rowScratch: inout [Int]) -> Int {
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        let n = t.count
        if rowScratch.count < n + 1 {
            rowScratch = [Int](repeating: 0, count: n + 1)
        }
        for j in 0...n { rowScratch[j] = j }
        for i in 1...s.count {
            var diagPrev = rowScratch[0]
            rowScratch[0] = i
            for j in 1...n {
                let upper = rowScratch[j]
                let left = rowScratch[j - 1]
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                rowScratch[j] = min(upper + 1, left + 1, diagPrev + cost)
                diagPrev = upper
            }
        }
        return rowScratch[n]
    }

    private static func substitutionCost(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0.0 }
        switch (a, b) {
        case ("p", "b"), ("b", "p"),
             ("t", "d"), ("d", "t"),
             ("f", "v"), ("v", "f"),
             ("w", "v"), ("v", "w"),
             ("s", "z"), ("z", "s"),
             ("m", "n"), ("n", "m"):
            return 0.45
        case ("k", _), ("c", _), ("q", _), ("g", _):
            return (b == "k" || b == "c" || b == "q" || b == "g") ? 0.45 : 1.0
        case ("a", _), ("e", _), ("i", _), ("o", _), ("u", _):
            return (b == "a" || b == "e" || b == "i" || b == "o" || b == "u") ? 0.45 : 1.0
        default:
            return 1.0
        }
    }

    /// Extracts code/domain symbols (CamelCase, UPPERCASE acronyms, filenames) from an active window title.
    static func extractContextVocabulary(fromWindowTitle title: String?, maxTerms: Int = 12) -> [String] {
        DictationVocabularyExtractor.extractContextSymbols(fromWindowTitle: title, maxTerms: maxTerms)
    }

}
