import Foundation

extension DictationTextFormatter {
    // MARK: - Filler Words Removal

    private static let fillerRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern:
                #"""
                (?:^|\s*)((?:\b(?:um|umm|uh|uhh|hmm|mhm|mmm|er)\b)|(?:(?<![0-9])(?<![0-9] )(?<![0-9]-)\b(?:mm|ah)\b))\#
                [-.,!?…:;—]*(?=\s|$)
                """#,
            options: [.caseInsensitive]
        )
    }()
    private static let phraseFillerRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"(?:(?:^|,\s*)\b(?:you\s+know)\b\s*,\s*|,\s*\b(?:you\s+know)\b(?=[.!?\s]|$))"#,
            options: [.caseInsensitive]
        )
    }()

    // MARK: - Backtracking & Speech Repair (Clause / Sentence Scoped)

    private static let inlineBacktrackCueAlternation =
        #"actually[,;\s]+make\s+that|actually[,;\s]+wait|actually[,;\s]+no|actually[,;\s]+never\s+mind"#
        + #"|no[,;\s]+wait|wait[,;\s]+no|wait[,;\s]+actually|wait[,;\s]+sorry|sorry[,;\s]+no|sorry[,;\s]+wait"#
        + #"|sorry[,;\s]+I\s+mean|I\s+meant\s+to\s+say"#
    private static let clauseBacktrackCueAlternation =
        #"scratch\s+that|strike\s+that|let\s+me\s+rephrase"#
    private static let allBacktrackCueAlternation =
        inlineBacktrackCueAlternation + "|" + clauseBacktrackCueAlternation

    private static let backtrackSegmentRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"(?:[^\n.!?]|\.(?!\s|$))+(?:(?:\.(?=\s|$)|[!?])+|$)|\n+"#,
            options: []
        )
    }()

    private static let backtrackCueRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: "(?i)(?:[,;]\\s*|\\s+)(" + allBacktrackCueAlternation + ")[,;\\s]+(.+)$",
            options: []
        )
    }()

    private static let leadingBacktrackCueRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: "(?i)^(" + allBacktrackCueAlternation + ")[,;\\s]+(.+)$",
            options: []
        )
    }()

    private static let inlineCueCheckRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: "(?i)^(?:" + inlineBacktrackCueAlternation + ")$",
            options: []
        )
    }()

    private static let clauseSeparatorRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"(?:;\s+|,\s+(?:(?:and|but|so|or|then|yet|while)\s+)?)"#,
            options: [.caseInsensitive]
        )
    }()

    private static let wordTokenRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"[A-Za-z0-9'$€£¥₹][A-Za-z0-9'.:_-]*"#, options: [])
    }()

    private static let backtrackWeekdays: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun",
        "today", "tomorrow", "yesterday", "tonight"
    ]
    private static let backtrackMonths: Set<String> = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"
    ]
    private static let backtrackNumberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
        "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "hundred", "thousand", "million"
    ]
    private static let articleWords: Set<String> = ["a", "an", "the"]
    private static let prepositionalAnchors: Set<String> = [
        "at", "by", "for", "from", "in", "on", "to", "with", "about", "around", "before", "after"
    ]
    private static let nonEntityCapitals: Set<String> = [
        "the", "this", "that", "these", "those", "it", "we", "you", "he", "she", "they",
        "there", "here", "please", "no", "yes", "if", "when", "after", "before", "well", "now", "then", "okay", "sure"
    ]
    private static let finiteAuxiliaryVerbs: Set<String> = [
        "is", "are", "was", "were", "will", "would", "can", "could", "should", "shall", "has", "have", "had", "did", "does"
    ]

    /// Returns true when the text contains an explicit self-correction cue with replacement words.
    static func hasExplicitBacktrackCue(_ text: String) -> Bool {
        guard !text.isEmpty, let cueRegex = backtrackCueRegex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return cueRegex.firstMatch(in: text, options: [], range: range) != nil
    }

    /// Resolves mid-sentence corrections locally inside each sentence/clause without wiping lead-ins.
    static func resolveBacktracks(_ text: String) -> String {
        guard !text.isEmpty, let segmentRegex = backtrackSegmentRegex else { return text }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let segments = segmentRegex.matches(in: text, options: [], range: nsRange)
        guard !segments.isEmpty else { return text }

        var resolvedSegments: [String] = []
        resolvedSegments.reserveCapacity(segments.count)
        for segMatch in segments {
            guard let range = Range(segMatch.range, in: text) else { continue }
            let piece = String(text[range])
            let leadingWS = String(piece.prefix(while: { $0 == " " || $0 == "\t" }))
            var trimmedPiece = piece.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if !trimmedPiece.isEmpty && !trimmedPiece.hasPrefix("\n") {
                // ASR often inserts `. ` before a restart cue ("Meet Tuesday. Sorry, I mean Wednesday.").
                if let last = resolvedSegments.last,
                   !last.trimmingCharacters(in: .whitespaces).hasPrefix("\n"),
                   Self.startsWithUnprotectedBacktrackCue(trimmedPiece)
                {
                    let prevLeading = String(last.prefix(while: { $0 == " " || $0 == "\t" }))
                    var prevBody = last.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                    while let tail = prevBody.last, ".!?".contains(tail) {
                        prevBody.removeLast()
                    }
                    if !prevBody.isEmpty {
                        resolvedSegments.removeLast()
                        var merged = prevBody + " " + trimmedPiece
                        for _ in 0..<4 {
                            guard let repaired = resolveSingleBacktrack(in: merged) else { break }
                            merged = repaired
                        }
                        resolvedSegments.append(prevLeading + merged.trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
                        continue
                    }
                }
                for _ in 0..<4 {
                    guard let repaired = resolveSingleBacktrack(in: trimmedPiece) else { break }
                    trimmedPiece = repaired
                }
                resolvedSegments.append(leadingWS + trimmedPiece.trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
            } else {
                resolvedSegments.append(piece)
            }
        }
        return resolvedSegments.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func startsWithUnprotectedBacktrackCue(_ segment: String) -> Bool {
        guard let regex = leadingBacktrackCueRegex else { return false }
        let nsRange = NSRange(segment.startIndex..<segment.endIndex, in: segment)
        guard let match = regex.firstMatch(in: segment, options: [], range: nsRange),
              let cueRange = Range(match.range(at: 1), in: segment)
        else { return false }
        return !isProtectedMetaOrQuotedSpan(in: segment, cueRange: cueRange)
    }

    private static func resolveSingleBacktrack(in segment: String) -> String? {
        guard let cueRegex = backtrackCueRegex else { return nil }
        let nsRange = NSRange(segment.startIndex..<segment.endIndex, in: segment)
        guard let match = cueRegex.firstMatch(in: segment, options: [], range: nsRange),
              let fullRange = Range(match.range, in: segment),
              let cueRange = Range(match.range(at: 1), in: segment),
              let afterRange = Range(match.range(at: 2), in: segment)
        else { return nil }

        let before = String(segment[..<fullRange.lowerBound])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t,;:-"))
        let after = String(segment[afterRange])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t,;:-"))
        if Self.isProtectedMetaOrQuotedSpan(in: segment, cueRange: cueRange) {
            return nil
        }
        guard !before.isEmpty, !after.isEmpty,
              before.contains(where: { $0.isLetter || $0.isNumber }),
              after.contains(where: { $0.isLetter || $0.isNumber })
        else { return nil }

        let cue = String(segment[cueRange])
        let isInline: Bool = {
            guard let inlineCueCheckRegex else { return true }
            let r = NSRange(cue.startIndex..<cue.endIndex, in: cue)
            return inlineCueCheckRegex.firstMatch(in: cue, options: [], range: r) != nil
        }()

        // Keep any preceding clause separator intact if the cue targets an outer clause.
        let (lockedPrefix, localClause) = splitLastClause(in: before)
        if let spliced = spliceBacktrackReplacement(
            into: before,
            replacement: after,
            allowIndexZeroCapitalized: false
        ) {
            return spliced
        }
        if let localSpliced = spliceBacktrackReplacement(
            into: localClause,
            replacement: after,
            allowIndexZeroCapitalized: lockedPrefix.isEmpty && isInline
        ) {
            return lockedPrefix + localSpliced
        }

        // Preserve earlier comma/conjunction clauses when no token anchor matches inside localClause.
        var formattedAfter = after
        if lockedPrefix.isEmpty,
           let origFirst = localClause.first, origFirst.isUppercase,
           let firstLetter = formattedAfter.firstIndex(where: \.isLetter),
           formattedAfter[firstLetter].isLowercase
        {
            formattedAfter.replaceSubrange(
                firstLetter...firstLetter,
                with: String(formattedAfter[firstLetter]).uppercased()
            )
        }
        return lockedPrefix + formattedAfter
    }

    private static func splitLastClause(in text: String) -> (prefix: String, tail: String) {
        guard let regex = clauseSeparatorRegex else { return ("", text) }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        guard let last = matches.last,
              let sepRange = Range(last.range, in: text),
              sepRange.upperBound < text.endIndex
        else { return ("", text) }
        return (String(text[..<sepRange.upperBound]), String(text[sepRange.upperBound...]))
    }

    private static func wordTokens(in text: String) -> [(text: String, range: Range<String.Index>)] {
        guard let regex = wordTokenRegex else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            return (String(text[r]), r)
        }
    }

    private static func spliceBacktrackReplacement(
        into source: String,
        replacement after: String,
        allowIndexZeroCapitalized: Bool
    ) -> String? {
        let sourceTokens = wordTokens(in: source)
        let afterTokens = wordTokens(in: after)
        guard !sourceTokens.isEmpty, let firstAfter = afterTokens.first else { return nil }

        let firstAfterLower = firstAfter.text
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:"))
            .lowercased()
        let isAfterPreposition = prepositionalAnchors.contains(firstAfterLower)

        // 1. Anchor on repeated starter phrase or clause verb/preposition so lead-in survives.
        if !articleWords.contains(firstAfterLower) {
            if afterTokens.count >= 2 {
                let secondAfterLower = afterTokens[1].text.lowercased()
                for idx in stride(from: sourceTokens.count - 2, through: 0, by: -1) {
                    if sourceTokens[idx].text.lowercased() == firstAfterLower,
                       sourceTokens[idx + 1].text.lowercased() == secondAfterLower
                    {
                        return splicedString(source: source, at: sourceTokens[idx].range.lowerBound, replacement: after)
                    }
                }
            }
            if !isAfterPreposition || afterTokens.count <= 3 {
                for idx in stride(from: sourceTokens.count - 1, through: 0, by: -1) {
                    guard sourceTokens[idx].text.lowercased() == firstAfterLower else { continue }
                    let distanceFromEnd = sourceTokens.count - idx
                    let eligible = idx <= 1 || distanceFromEnd <= 5 || isAfterPreposition
                    if eligible {
                        return splicedString(source: source, at: sourceTokens[idx].range.lowerBound, replacement: after)
                    }
                }
            }
        }

        // 2. Semantic slot matching for numbers, weekdays, months, and proper names/entities.
        if isNumericLike(firstAfter.text),
           let idx = sourceTokens.lastIndex(where: { isNumericLike($0.text) })
        {
            return splicedString(source: source, at: sourceTokens[idx].range.lowerBound, replacement: after)
        }
        if backtrackWeekdays.contains(firstAfterLower),
           let idx = sourceTokens.lastIndex(where: { Self.isWeekdayOrCloseTypo($0.text) })
        {
            return splicedString(source: source, at: sourceTokens[idx].range.lowerBound, replacement: after)
        }
        if backtrackMonths.contains(firstAfterLower),
           let idx = sourceTokens.lastIndex(where: {
               backtrackMonths.contains(
                   $0.text.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:")).lowercased()
               )
           })
        {
            return splicedString(source: source, at: sourceTokens[idx].range.lowerBound, replacement: after)
        }
        let allowEntityContinuation = afterTokens.count <= 2
            || !finiteAuxiliaryVerbs.contains(afterTokens[1].text.lowercased())
        if allowEntityContinuation, isCapitalizedEntity(firstAfter.text) {
            if let idx = sourceTokens.indices.reversed().first(where: { idx in
                idx > 0 && isCapitalizedEntity(sourceTokens[idx].text)
            }) {
                return splicedString(source: source, at: sourceTokens[idx].range.lowerBound, replacement: after)
            }
            if allowIndexZeroCapitalized, afterTokens.count <= 2, isCapitalizedEntity(sourceTokens[0].text) {
                return splicedString(source: source, at: sourceTokens[0].range.lowerBound, replacement: after)
            }
        }
        return nil
    }

    private static func splicedString(
        source: String,
        at cutIndex: String.Index,
        replacement after: String
    ) -> String {
        let prefix = String(source[..<cutIndex])
        var adjusted = after
        if cutIndex == source.startIndex,
           let srcFirst = source.first, srcFirst.isUppercase,
           let repFirst = adjusted.firstIndex(where: \.isLetter),
           adjusted[repFirst].isLowercase
        {
            adjusted.replaceSubrange(repFirst...repFirst, with: String(adjusted[repFirst]).uppercased())
        }
        return prefix + adjusted
    }

    private static let fuzzyWeekdayTargets: [String] = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "today", "tomorrow", "yesterday", "tonight"
    ]

    /// Matches exact weekdays or close ASR misspellings (e.g. `"Twesday"`) only inside repair cues.
    private static func isWeekdayOrCloseTypo(_ token: String) -> Bool {
        let lower = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:")).lowercased()
        if backtrackWeekdays.contains(lower) { return true }
        guard lower.count >= 5, lower.allSatisfy(\.isLetter) else { return false }
        let maxDistance = lower.count >= 7 ? 2 : 1
        return fuzzyWeekdayTargets.contains { target in
            guard abs(target.count - lower.count) <= maxDistance else { return false }
            return levenshteinDistance(lower, target) <= maxDistance
        }
    }

    private static func levenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var curr = [Int](repeating: 0, count: b.count + 1)
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = curr
        }
        return prev[b.count]
    }

    private static func isNumericLike(_ token: String) -> Bool {
        token.contains(where: \.isNumber) || backtrackNumberWords.contains(token.lowercased())
    }

    private static func isCapitalizedEntity(_ token: String) -> Bool {
        guard let first = token.first, first.isUppercase, token.count >= 2 else { return false }
        let lower = token.lowercased()
        return !backtrackWeekdays.contains(lower)
            && !backtrackMonths.contains(lower)
            && !nonEntityCapitals.contains(lower)
    }

    private static let literalSuffixRegex = try? NSRegularExpression(
        pattern: #"^(?:as\s+(?:a\s+)?(?:literal|phrase|words?)|in\s+quotes|literally)\b"#,
        options: [.caseInsensitive]
    )
    private static let metaMentionPrefixRegex = try? NSRegularExpression(
        pattern: #"\b(?:mention(?:ed|s)?|literal(?:ly)?|phrase|words?|quoted?|typed?)\b"#,
        options: [.caseInsensitive]
    )

    private static func isInsideQuotesOrBackticks(in text: String, at index: String.Index) -> Bool {
        var inDoubleQuote = false
        var inBacktick = false
        var cursor = text.startIndex
        while cursor < index {
            let ch = text[cursor]
            if ch == "\"" { inDoubleQuote.toggle() }
            if ch == "`" { inBacktick.toggle() }
            cursor = text.index(after: cursor)
        }
        return inDoubleQuote || inBacktick
    }

    private static func isProtectedMetaOrQuotedSpan(in segment: String, cueRange: Range<String.Index>) -> Bool {
        if isInsideQuotesOrBackticks(in: segment, at: cueRange.lowerBound) {
            return true
        }
        let trailing = String(segment[cueRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        if let literalSuffixRegex {
            let r = NSRange(trailing.startIndex..<trailing.endIndex, in: trailing)
            if literalSuffixRegex.firstMatch(in: trailing, options: [], range: r) != nil {
                return true
            }
        }
        let leading = String(segment[..<cueRange.lowerBound])
        if let metaMentionPrefixRegex {
            let windowStart = leading.index(
                leading.endIndex,
                offsetBy: -min(48, leading.count)
            )
            let window = String(leading[windowStart...])
            let r = NSRange(window.startIndex..<window.endIndex, in: window)
            if metaMentionPrefixRegex.firstMatch(in: window, options: [], range: r) != nil {
                return true
            }
        }
        return false
    }

    static func removeFillerWords(_ text: String) -> String {
        func replaceOutsideQuotes(_ input: String, regex: NSRegularExpression, template: String) -> String {
            let nsRange = NSRange(input.startIndex..<input.endIndex, in: input)
            let matches = regex.matches(in: input, options: [], range: nsRange)
            guard !matches.isEmpty else { return input }
            let mutable = NSMutableString(string: input)
            for match in matches.reversed() {
                guard let range = Range(match.range, in: input),
                      !isInsideQuotesOrBackticks(in: input, at: range.lowerBound)
                else { continue }
                let replacement = regex.replacementString(for: match, in: input, offset: 0, template: template)
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
            return String(mutable)
        }
        var working = text
        if let phraseFillerRegex {
            working = replaceOutsideQuotes(working, regex: phraseFillerRegex, template: " ")
        }
        guard let regex = fillerRegex else { return working }
        let cleaned = replaceOutsideQuotes(working, regex: regex, template: "")
        // Normalize any collapsed double spaces
        return cleaned.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Repetition & Stutter Collapse

    private static let repetitionRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            // Keep number sequences, spelled initials, grammatical repeats and common emphatic doubles.
            pattern: #"\b(?!(?:had|that|very|really|so|no|bye|bar|kabhi|dheere|jaldi|aste)\b)([a-zA-Z']{2,})[ \t]+\1\b"#,
            options: [.caseInsensitive]
        )
    }()
    private static let phraseRepeatRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"\b([a-zA-Z']{2,}(?:[ \t]+[a-zA-Z']{2,}){1,2})(?:[, \t]+)\1\b"#,
            options: [.caseInsensitive]
        )
    }()
    private static let stutterPrefixRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"\b([a-zA-Z]{1,2})-(?=\1[a-zA-Z])"#,
            options: [.caseInsensitive]
        )
    }()

    static func collapseRepetitions(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        if let stutterPrefixRegex {
            for _ in 0..<3 {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                guard stutterPrefixRegex.firstMatch(in: result, options: [], range: range) != nil else { break }
                result = stutterPrefixRegex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
            }
        }
        if let phraseRepeatRegex {
            for _ in 0..<2 {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                guard phraseRepeatRegex.firstMatch(in: result, options: [], range: range) != nil else { break }
                result = phraseRepeatRegex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
            }
        }
        guard let regex = repetitionRegex else { return result }
        var iterations = 0
        while iterations < 3 {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let matches = regex.matches(in: result, options: [], range: range)
            guard !matches.isEmpty else { break }
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
            iterations += 1
        }
        return result
    }

    struct SelfRepairStats: Equatable, Sendable {
        var hallucinationsStripped = 0
        var backtracksResolved = 0
        var repetitionsCollapsed = 0
        var fillersRemoved = 0
    }

    static func applySelfRepairs(
        _ rawText: String,
        removeFillers: Bool = true
    ) -> (text: String, stats: SelfRepairStats) {
        var stats = SelfRepairStats()
        var current = stripHallucinations(rawText)
        if current != rawText { stats.hallucinationsStripped += 1 }
        let afterBacktrack = resolveBacktracks(current)
        if afterBacktrack != current { stats.backtracksResolved += 1 }
        current = afterBacktrack
        let afterRepetition = collapseRepetitions(current)
        if afterRepetition != current { stats.repetitionsCollapsed += 1 }
        current = afterRepetition
        if removeFillers {
            let afterFiller = removeFillerWords(current)
            if afterFiller != current { stats.fillersRemoved += 1 }
            current = afterFiller
        }
        return (current, stats)
    }

    // MARK: - ASR Hallucination & Loop Suppression

    private static let phantomCaptions: [String] = [
        "thank you for watching",
        "thanks for watching",
        "please subscribe",
        "like and subscribe",
        "subscribe to my channel",
        "subtitles by amara.org",
        "subtitles by the amara.org community",
        "subtitles by",
        "captioned by",
        "amara.org"
    ]

    // Only split on sentence endings, not periods inside version numbers, host names or decimals.
    private static let loopBoundary = try? NSRegularExpression(pattern: #"[.!?।॥]+(?=\s|$)"#)

    /// Cut the repeated suffix in place instead of reconstructing every sentence with new punctuation.
    static func stripHallucinations(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        var endings = loopBoundary?.matches(in: trimmed, range: range).compactMap { Range($0.range, in: trimmed) } ?? []
        if endings.count >= 2 {
            if endings.last?.upperBound != trimmed.endIndex { endings.append(trimmed.endIndex..<trimmed.endIndex) }
            var last: String?
            var repeats = 0
            var keepThrough = trimmed.endIndex
            for i in endings.indices.reversed() {
                let start = i == 0 ? trimmed.startIndex : endings[i - 1].upperBound
                let part = trimmed[start..<endings[i].lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !part.isEmpty, last == nil || part == last else { break }
                last = part
                repeats += 1
                keepThrough = endings[i].upperBound
            }
            if repeats >= 3 { trimmed = String(trimmed[..<keepThrough]) }
        }

        // A caption must occupy an entire sentence or line. A request to write those words is real speech.
        guard let end = trimmed.lastIndex(where: { !".!?…।॥".contains($0) }) else { return trimmed }
        let body = trimmed[...end]
        let lower = body.lowercased()
        for caption in phantomCaptions where lower.hasSuffix(caption) {
            let prefix = body.dropLast(caption.count)
            if prefix.isEmpty { return "" }
            guard prefix.last?.isWhitespace == true else { continue }
            let before = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            let newLine = prefix.reversed().prefix(while: \.isWhitespace).contains(where: \.isNewline)
            if newLine || before.last.map({ ".!?।॥".contains($0) }) == true {
                return before
            }
        }
        return trimmed
    }

    // MARK: - Echo Stripping

    static func stripEcho(_ text: String, after previous: String) -> String {
        guard !text.isEmpty, !previous.isEmpty else { return text }
        let tail = Array(previous.split(separator: " ").suffix(8))
        let head = Array(text.split(separator: " "))
        let plain = { (word: Substring) in
            word.lowercased()
                .replacingOccurrences(of: "’", with: "'")
                .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        }
        var drop = 0
        for skip in 0..<min(3, head.count) {
            let minimum = skip == 0 ? 1 : skip + 1
            var run = min(tail.count, head.count - skip)
            while run >= minimum {
                guard
                    (0..<run).allSatisfy({ plain(head[skip + $0]) == plain(tail[tail.count - run + $0]) })
                else {
                    run -= 1
                    continue
                }
                drop = max(drop, skip + run)
                break
            }
        }
        guard drop > 0 else { return text }
        var index = text.startIndex
        for _ in 0..<drop {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            while index < text.endIndex, !text[index].isWhitespace {
                index = text.index(after: index)
            }
        }
        let rest = String(text[index...])
        return rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : rest
    }
}
