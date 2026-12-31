import Foundation

enum DictationTextFormatter {
    enum VoiceMetaCommand: Equatable, Sendable {
        case undoLast
        case selectAll
        case copyThat
        case newTab
    }

    struct Context: Sendable {
        let trailing: Character?
        let lastNonWhitespace: Character?
        let newParagraph: Bool
        let following: Character?
        let currentLinePrefix: String

        init(before: Substring, after: Substring) {
            trailing = before.last
            following = after.first
            var last: Character?
            var paragraph = false
            for character in before.reversed() {
                if !character.isWhitespace {
                    last = character
                    break
                }
                if character.isNewline { paragraph = true }
            }
            lastNonWhitespace = last
            newParagraph = paragraph
            if let lastNL = before.lastIndex(where: \.isNewline) {
                currentLinePrefix = String(before[before.index(after: lastNL)...])
            } else {
                currentLinePrefix = String(before)
            }
        }
    }

    // MARK: - Spoken Emoji

    private static let emojiDictionary: [(phrase: String, glyph: String)] = [
        ("thumbs up", "👍"),
        ("thumbs down", "👎"),
        ("red heart", "❤️"),
        ("sparkling heart", "💖"),
        ("heart", "❤️"),
        ("fire", "🔥"),
        ("smiling face", "😊"),
        ("happy face", "😊"),
        ("smile", "😊"),
        ("laughing face", "😂"),
        ("laugh", "😂"),
        ("crying face", "😭"),
        ("crying", "😭"),
        ("wink", "😉"),
        ("rocket", "🚀"),
        ("party", "🎉"),
        ("celebration", "🎉"),
        ("check mark", "✅"),
        ("cross mark", "❌"),
        ("eyes", "👀"),
        ("clapping", "👏"),
        ("clap", "👏"),
        ("muscle", "💪"),
        ("flex", "💪"),
        ("star", "⭐"),
        ("sparkles", "✨"),
        ("100", "💯"),
        ("hundred", "💯"),
        ("coffee", "☕"),
        ("beer", "🍺"),
        ("pizza", "🍕"),
        ("sun", "☀️"),
        ("moon", "🌙"),
        ("flag", "🚩"),
        ("thinking face", "🤔"),
        ("thinking", "🤔"),
        ("folded hands", "🙏"),
        ("pray", "🙏"),
        ("salute", "🫡"),
        ("skull", "💀"),
        ("shrug", "🤷"),
        ("facepalm", "🤦"),
        ("wave", "👋"),
        ("raised hand", "✋"),
        ("ok hand", "👌"),
        ("peace", "✌️")
    ]

    private static let compiledEmojiRules: [(regex: NSRegularExpression, template: String)] = {
        let sorted = emojiDictionary.sorted { $0.phrase.count > $1.phrase.count }
        var rules: [(regex: NSRegularExpression, template: String)] = []
        rules.reserveCapacity(sorted.count * 2)
        for (phrase, glyph) in sorted {
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
            let template = NSRegularExpression.escapedTemplate(for: glyph)
            let suffixPattern = #"\b"# + escaped + #"\s+(?:emoji|emoticon)\b"#
            let prefixPattern = #"\b(?:emoji|emoticon)\s+"# + escaped + #"\b"#
            for pattern in [suffixPattern, prefixPattern] {
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    rules.append((regex: regex, template: template))
                }
            }
        }
        return rules
    }()

    static func convertSpokenEmoji(_ text: String) -> String {
        guard text.localizedCaseInsensitiveContains("emoji") || text.localizedCaseInsensitiveContains("emoticon") else {
            return text
        }
        var result = text
        for rule in compiledEmojiRules {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = rule.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: rule.template)
        }
        return result
    }

    // MARK: - Auto-Lists & Trailing Submit Commands

    private static let trailingSubmitRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:[,.\s]+|^)(press\s+enter|hit\s+enter|hit\s+return|send\s+message)[.!?]*$"#,
        options: []
    )
    private static let negativeSubmitPrefixRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(?:don'?t|do\s+not|never|not\s+to)\s+$"#,
        options: []
    )

    /// Extracts trailing voice-submit command ("press enter" / "send message") safely.
    static func extractTrailingSubmitCommand(_ text: String) -> (text: String, shouldSubmit: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = trailingSubmitRegex,
            let match = regex.firstMatch(
                in: trimmed, options: [], range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
              let fullRange = Range(match.range, in: trimmed),
              let cmdRange = Range(match.range(at: 1), in: trimmed)
        else { return (text, false) }

        let prefix = String(trimmed[..<cmdRange.lowerBound])
        if let neg = negativeSubmitPrefixRegex,
           neg.firstMatch(in: prefix, options: [], range: NSRange(prefix.startIndex..<prefix.endIndex, in: prefix)) != nil {
            return (text, false)
        }
        let cleaned = String(trimmed[..<fullRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return (text, false) }
        return (cleaned, true)
    }

    private static let ordinalItemMarkers: [(regex: NSRegularExpression, index: Int)] = {
        let pairs: [(String, Int)] = [
            (#"(?i)(?:^|[.!?\n;:,]\s+)(\b(?:first(?:ly)?|number\s+one|step\s+one|point\s+one)\b[,:\s]+)"#, 1),
            (#"(?i)(?:^|[.!?\n;:,]\s+)(\b(?:second(?:ly)?|number\s+two|step\s+two|point\s+two)\b[,:\s]+)"#, 2),
            (#"(?i)(?:^|[.!?\n;:,]\s+)(\b(?:third(?:ly)?|number\s+three|step\s+three|point\s+three)\b[,:\s]+)"#, 3),
            (#"(?i)(?:^|[.!?\n;:,]\s+)(\b(?:fourth(?:ly)?|number\s+four|step\s+four|point\s+four)\b[,:\s]+)"#, 4),
            (#"(?i)(?:^|[.!?\n;:,]\s+)(\b(?:fifth(?:ly)?|number\s+five|step\s+five|point\s+five)\b[,:\s]+)"#, 5)
        ]
        return pairs.compactMap { pattern, idx in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
                assertionFailure("Invalid ordinal marker regex: \(pattern)")
                return nil
            }
            return (regex, idx)
        }
    }()

    /// Formats 2+ sequential spoken enumeration markers ("First ... Second ...") into numbered list lines.
    static func formatSpokenEnumerations(_ text: String) -> String {
        guard !text.isEmpty, !text.contains("\n- "), !text.contains("\n1. ") else { return text }
        var hits: [(index: Int, range: Range<String.Index>)] = []
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for (idx, item) in ordinalItemMarkers.enumerated() {
            if let m = item.regex.firstMatch(in: text, options: [], range: nsRange),
               let r = Range(m.range(at: 1), in: text) {
                if let last = hits.last, r.lowerBound <= last.range.upperBound { continue }
                if idx == 0 || !hits.isEmpty {
                    hits.append((item.index, r))
                }
            }
        }
        guard hits.count >= 2, hits[0].index == 1 else { return text }
        // Require strictly sequential indices (e.g. 1, 2 or 1, 2, 3)
        for offset in 1..<hits.count where hits[offset].index != hits[offset - 1].index + 1 {
            return text
        }

        var output = String(text[..<hits[0].range.lowerBound])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if !output.isEmpty && !output.hasSuffix("\n") {
            output += "\n"
        }

        for i in 0..<hits.count {
            let start = hits[i].range.upperBound
            let end = i + 1 < hits.count ? hits[i + 1].range.lowerBound : text.endIndex
            var body = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasSuffix(",") || body.hasSuffix(";") {
                body.removeLast()
            }
            if let firstLetter = body.firstIndex(where: \.isLetter) {
                body.replaceSubrange(firstLetter...firstLetter, with: String(body[firstLetter]).uppercased())
            }
            if !body.isEmpty {
                output += "\(hits[i].index). \(body)"
                if i + 1 < hits.count { output += "\n" }
            }
        }
        return output
    }

    // MARK: - Smart Caret Insertion

    /// Checks whether the text ends with a sentence-terminating punctuation.
    static func endsWithSentenceTerminator(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let sentenceClosures = [
            ".", ".\"", ".'", ".’", ".)", ".]", ".}", "…",
            "!", "!\"", "!'", "!’", "!)", "!]",
            "?", "?\"", "?'", "?’", "?)"
        ]
        return sentenceClosures.contains { trimmed.hasSuffix($0) }
    }

    static func format(_ transcription: String, context: Context?, adaptCapitalization: Bool = true) -> String {
        var text = transcription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return text }

        if adaptCapitalization {
            text = DictationS1Settings.normalizeSentenceCapitalization(text)
        }

        // List/checkbox continuation awareness: avoid duplicate "- " or "1. " when already on a list line.
        if let context {
            let prefixTrim = context.currentLinePrefix.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if prefixTrim == "-" || prefixTrim == "*" || prefixTrim == "- [ ]" || prefixTrim == "- [x]" {
                if text.hasPrefix("- ") {
                    text = String(text.dropFirst(2))
                }
            } else if let match = prefixTrim.range(of: #"^\d+\.$"#, options: .regularExpression),
                      let currentNum = Int(prefixTrim[match].dropLast()),
                      text.hasPrefix("1. ")
            {
                text = String(text.dropFirst(3))
                var nextNum = currentNum + 1
                var lineIndex = 2
                while text.contains("\n\(lineIndex). ") {
                    text = text.replacingOccurrences(of: "\n\(lineIndex). ", with: "\n\(nextNum). ")
                    nextNum += 1
                    lineIndex += 1
                }
            }
        }

        let afterDashListMarker = context.map { Self.isAfterDashListMarker($0.currentLinePrefix) } ?? false
        let lowercasedMidSentence = adaptCapitalization && !afterDashListMarker
            && shouldLowercaseMidSentence(text: text, context: context)
        if !afterDashListMarker, let first = text.firstIndex(where: \.isLetter) {
            let word = text[first...].prefix { $0.isLetter }
            // Keep the recovered spelling of iOS, GitHub and acronyms even at a caret after a comma.
            if !word.dropFirst().contains(where: \.isUppercase) {
                if lowercasedMidSentence, word != "I", text[first].isUppercase {
                    text.replaceSubrange(first...first, with: text[first].lowercased())
                } else if !lowercasedMidSentence, text[first].isLowercase {
                    text.replaceSubrange(first...first, with: text[first].uppercased())
                }
            }
        }

        let isSentenceEnding = endsWithSentenceTerminator(text)

        if let context {
            if let leading = context.following {
                // If following context already has whitespace or is closing punctuation, don't append space
                if !leading.isWhitespace && !".,!?;:)]}/\"'”".contains(leading) {
                    if isSentenceEnding || (text.last.map { !$0.isWhitespace } ?? false) {
                        text += " "
                    }
                }
            } else if isSentenceEnding {
                // End of document / caret at boundary: sentence full stop automatically gets a trailing space
                text += " "
            }
        } else if isSentenceEnding {
            // No context available (or external app): sentence full stop automatically gets a trailing space
            text += " "
        }

        return text
    }

    private static func shouldLowercaseMidSentence(text: String, context: Context?) -> Bool {
        guard let context, !context.newParagraph else { return false }
        let trimmedPrefix = context.currentLinePrefix
        if trimmedPrefix.hasSuffix("http://") || trimmedPrefix.hasSuffix("https://")
            || trimmedPrefix.hasSuffix("/") || trimmedPrefix.hasSuffix("@")
            || trimmedPrefix.hasSuffix("_") {
            return true
        }
        guard let last = context.lastNonWhitespace else { return false }
        if ".!?\n".contains(last) { return false }
        // Lowercase only after commas or semicolons to preserve caret insertion casing.
        return last == "," || last == ";"
    }

    /// True when the current line ends with a typed dash list marker (`- ` or indented `- `).
    static func isAfterDashListMarker(_ currentLinePrefix: String) -> Bool {
        let isGap: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        var index = currentLinePrefix.endIndex
        var sawGap = false
        while index > currentLinePrefix.startIndex,
              isGap(currentLinePrefix[currentLinePrefix.index(before: index)])
        {
            index = currentLinePrefix.index(before: index)
            sawGap = true
        }
        guard sawGap, index > currentLinePrefix.startIndex else { return false }
        index = currentLinePrefix.index(before: index)
        guard currentLinePrefix[index] == "-" else { return false }
        while index > currentLinePrefix.startIndex {
            index = currentLinePrefix.index(before: index)
            guard isGap(currentLinePrefix[index]) else { return false }
        }
        return true
    }

    // MARK: - Code, Obsidian Markdown & Standalone Voice Meta-Commands

    private static let metaCommands: [(aliases: Set<String>, command: VoiceMetaCommand)] = [
        (["undo", "undo that", "undo last", "undo dictation", "undo last dictation"], .undoLast),
        (["select all", "highlight all"], .selectAll),
        (["copy that", "copy this"], .copyThat),
        (["new tab", "open new tab"], .newTab)
    ]

    /// Matches explicit standalone meta-commands (<= 4 words) without interfering with normal prose.
    static func extractVoiceMetaCommand(_ text: String) -> VoiceMetaCommand? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: .punctuationCharacters)
            .lowercased()
        guard !trimmed.isEmpty, trimmed.split(whereSeparator: \.isWhitespace).count <= 4 else { return nil }
        for entry in metaCommands where entry.aliases.contains(trimmed) {
            return entry.command
        }
        return nil
    }

    private static let askAIPrefixRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"(?is)^(?:ask\s+ai|hey\s+ai|ask\s+assistant)(?:[:,\s]+(.+))$"#,
            options: []
        )
    }()

    /// Extracts an explicit "Ask AI ..." / "Hey AI ..." voice query when spoken at the start of a clip.
    static func extractAskAIQuery(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let askAIPrefixRegex else { return nil }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = askAIPrefixRegex.firstMatch(in: trimmed, options: [], range: range),
              let qRange = Range(match.range(at: 1), in: trimmed)
        else { return nil }
        let query = String(trimmed[qRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let wordCount = query.split(whereSeparator: \.isWhitespace).count
        guard query.count >= 6 || wordCount >= 2 else { return nil }
        return query
    }

    /// Strips the first `(|)` or `{cursor}` caret marker from expanded dictation text and returns offset from end.
    static func extractCursorMarker(from text: String) -> (text: String, cursorOffsetFromEnd: Int?) {
        let first = ["(|)", "{cursor}"].compactMap { text.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
        guard let first else { return (text, nil) }
        var stripped = text
        stripped.removeSubrange(first)
        let afterCount = text[first.upperBound...].count
        return (stripped, afterCount > 0 ? afterCount : nil)
    }

    /// Formats developer case conventions, Markdown/Obsidian syntax, and CLI path shorthands cleanly.
    static func formatSyntaxCommands(_ text: String, isCodeContext: Bool, isNotesContext: Bool) -> String {
        guard !text.isEmpty else { return text }
        var result = text

        if isNotesContext || isCodeContext {
            let mdPatterns: [(String, (NSTextCheckingResult, String) -> String?)] = [
                (#"(?im)^heading\s+(?:one|1)[:,\s]+([^\n]+)$"#, { m, s in
                    guard let r = Range(m.range(at: 1), in: s) else { return nil }
                    return "# " + String(s[r]).trimmingCharacters(in: .whitespaces)
                }),
                (#"(?im)^heading\s+(?:two|2)[:,\s]+([^\n]+)$"#, { m, s in
                    guard let r = Range(m.range(at: 1), in: s) else { return nil }
                    return "## " + String(s[r]).trimmingCharacters(in: .whitespaces)
                }),
                (#"(?im)^heading\s+(?:three|3)[:,\s]+([^\n]+)$"#, { m, s in
                    guard let r = Range(m.range(at: 1), in: s) else { return nil }
                    return "### " + String(s[r]).trimmingCharacters(in: .whitespaces)
                }),
                (#"(?i)\b(?:task\s+item|todo\s+item)[:,\s]+([^\n.!?]+)"#, { m, s in
                    guard let r = Range(m.range(at: 1), in: s) else { return nil }
                    return "- [ ] " + String(s[r]).trimmingCharacters(in: .whitespaces)
                }),
                (#"(?i)\bwiki\s*link\s+([A-Za-z0-9 _-]+?)(?=[.,!?\n]|$)"#, { m, s in
                    guard let r = Range(m.range(at: 1), in: s) else { return nil }
                    return "[[" + String(s[r]).trimmingCharacters(in: .whitespaces) + "]]"
                })
            ]
            for (pattern, builder) in mdPatterns {
                if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                    let matches = regex.matches(
                        in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
                    for match in matches.reversed() {
                        if let full = Range(match.range, in: result), let rep = builder(match, result) {
                            result.replaceSubrange(full, with: rep)
                        }
                    }
                }
            }
        }

        if isCodeContext {
            // 1. Convert operators, paths, and CLI flags before identifier casing so they act as natural boundaries.
            let codeSymbols: [(String, String)] = [
                (#"\b(?:fat\s+arrow|lambda\s+arrow)\b"#, "=>"),
                (#"\b(?:thin\s+arrow|return\s+arrow)\b"#, "->"),
                (#"\btriple\s+equals\b"#, "==="),
                (#"\bdouble\s+equals\b"#, "=="),
                (#"\bnot\s+equals\b"#, "!="),
                (#"\bdot\s+env\b"#, ".env"),
                (#"\btilde\s+slash\s*"#, "~/")
            ]
            for (pat, rep) in codeSymbols {
                result = result.replacingOccurrences(of: pat, with: rep, options: [.regularExpression, .caseInsensitive])
            }
            if let flagRegex = try? NSRegularExpression(pattern: #"(?i)\bdash\s+dash\s+([a-z0-9-]+)\b"#) {
                let matches = flagRegex.matches(
                    in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
                for m in matches.reversed() {
                    if let full = Range(m.range, in: result), let r1 = Range(m.range(at: 1), in: result) {
                        result.replaceSubrange(full, with: "--" + result[r1].lowercased())
                    }
                }
            }

            // 2. Format identifier casing without swallowing conjunctions, paths, or chained casing directives.
            let identifierTransform: (String, String) -> String = { kind, rawPhrase in
                let words = rawPhrase.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
                guard !words.isEmpty else { return rawPhrase }
                switch kind {
                case "camel":
                    return words.enumerated().map { idx, w in idx == 0 ? w : w.capitalized }.joined()
                case "pascal":
                    return words.map(\.capitalized).joined()
                case "snake":
                    return words.joined(separator: "_")
                case "kebab":
                    return words.joined(separator: "-")
                case "constant", "screaming snake":
                    return words.map { $0.uppercased() }.joined(separator: "_")
                default:
                    return rawPhrase
                }
            }
            let wordToken =
                #"""
                (?!(?:camel|pascal|snake|kebab|constant|screaming\s+snake)\s+case\b)(?!(?:and|or|then|while|when|where|\#
                because)\b)(?!in\s+(?:the|a|an|[~\./=<>!-]))[a-z0-9]+
                """#
            if let regex = try? NSRegularExpression(
                pattern: #"(?i)\b(camel|pascal|snake|kebab|constant|screaming\s+snake)\s+case\s+("# + wordToken
                    + #"(?:\s+"# + wordToken + #"){0,4})\b"#,
                options: []
            ) {
                let matches = regex.matches(
                    in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
                for match in matches.reversed() {
                    guard let full = Range(match.range, in: result),
                          let kindR = Range(match.range(at: 1), in: result),
                          let wordsR = Range(match.range(at: 2), in: result)
                    else { continue }
                    let kind = String(result[kindR]).lowercased().replacingOccurrences(
                        of: #"\s+"#, with: " ", options: .regularExpression)
                    result.replaceSubrange(full, with: identifierTransform(kind, String(result[wordsR])))
                }
            }
        }
        return result
    }
}
