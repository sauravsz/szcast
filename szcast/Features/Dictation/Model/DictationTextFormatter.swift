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

    // MARK: - Spoken Punctuation & Wispr-Style Formatting

    private static let quoteOpenMarker = "\u{E001}"
    private static let quoteCloseMarker = "\u{E002}"
    private static let singleQuoteOpenMarker = "\u{E003}"
    private static let singleQuoteCloseMarker = "\u{E004}"
    private static let slashMarker = "\u{E005}"
    private static let backslashMarker = "\u{E006}"
    private static let underscoreMarker = "\u{E007}"
    private static let bulletMarker = "\u{E008}"

    private static let punctuationCommands: [(pattern: String, replacement: String)] = [
        // Structural breaks & lists (longest multi-word matches first)
        (#"\b(?:new paragraph|paragraph break|next paragraph)\b"#, "\n\n"),
        (#"\b(?:new line|line break|next line)\b"#, "\n"),
        (#"\b(?:bullet point|new bullet|bullet item)\b"#, bulletMarker),
        (#"\b(?:tab key)\b"#, "\t"),

        // Specific bracket families BEFORE generic parentheses ("bracket")
        (
            #"""
            \b(?:(?:a|an|the)\s+)?(?:(?:open(?:ing)?|start|begin)\s+square\s+bracket(?:s)?|square\s+bracket\s+(?:start|\#
            begin|open(?:s)?))\b
            """#,
            "["
        ),
        (
            #"""
            \b(?:the\s+)?(?:(?:clos(?:e|ing)|end(?:ing)?)\s+square\s+bracket(?:s)?|square\s+bracket\s+(?:clos(?:e|ed|\#
            es)|end(?:s)?|finish))\b
            """#,
            "]"
        ),
        (
            #"""
            \b(?:(?:a|an|the)\s+)?(?:(?:open(?:ing)?|start|begin)\s+(?:curly\s+bracket|curly\s+brace|brace)(?:s)?|\#
            (?:curly\s+bracket|curly\s+brace|brace)\s+(?:start|begin|open(?:s)?))\b
            """#,
            "{"
        ),
        (
            #"""
            \b(?:the\s+)?(?:(?:clos(?:e|ing)|end(?:ing)?)\s+(?:curly\s+bracket|curly\s+brace|brace)(?:s)?|\#
            (?:curly\s+bracket|curly\s+brace|brace)\s+(?:clos(?:e|ed|es)|end(?:s)?|finish))\b
            """#,
            "}"
        ),
        (
            #"""
            \b(?:(?:a|an|the)\s+)?(?:(?:open(?:ing)?|start|begin)\s+angle\s+bracket(?:s)?|angle\s+bracket\s+(?:start|\#
            begin|open(?:s)?))\b
            """#,
            "<"
        ),
        (
            #"""
            \b(?:the\s+)?(?:(?:clos(?:e|ing)|end(?:ing)?)\s+angle\s+bracket(?:s)?|angle\s+bracket\s+(?:clos(?:e|ed|es)|\#
            end(?:s)?|finish))\b
            """#,
            ">"
        ),

        // Parentheses & everyday "(a) bracket start ... bracket close"
        (
            #"""
            \b(?:(?:a|an|the)\s+)?(?:(?:open(?:ing)?|start|begin)\s+(?:parenthesis|parentheses|paren|parens|bracket|\#
            brackets)|(?:parenthesis|parentheses|paren|parens|bracket|brackets)\s+(?:start|starts|begin|begins|open|\#
            opens))\b
            """#,
            "("
        ),
        (
            #"""
            \b(?:the\s+)?(?:(?:clos(?:e|ing)|end(?:ing)?|stop)\s+(?:parenthesis|parentheses|paren|parens|bracket|\#
            brackets)|(?:parenthesis|parentheses|paren|parens|bracket|brackets)\s+(?:close|closed|closes|end|ends|\#
            finish|stop))\b
            """#,
            ")"
        ),

        // Quotes (single before double, or distinct multi-word phrases)
        (
            #"\b(?:open(?:ing)?\s+single\s+quote|single\s+quote\s+start|begin\s+single\s+quote|start\s+single\s+quote)\b"#,
            singleQuoteOpenMarker
        ),
        (#"\b(?:clos(?:e|ing)\s+single\s+quote|end\s+single\s+quote|single\s+quote\s+(?:close|end))\b"#, singleQuoteCloseMarker),
        (
            #"""
            \b(?:open(?:ing)?\s+(?:double\s+)?(?:quote|quotation\s+mark)|(?:double\s+)?quote\s+start|\#
            start\s+(?:double\s+)?quote|begin\s+(?:double\s+)?quote)\b
            """#,
            quoteOpenMarker
        ),
        (
            #"""
            \b(?:clos(?:e|ing)\s+(?:double\s+)?(?:quote|quotation\s+mark)|end\s+(?:double\s+)?quote|(?:double\s+)\#
            ?quote\s+(?:close|end))\b
            """#,
            quoteCloseMarker
        ),
        (#"\b(?:apostrophe)\b"#, "'"),

        // Standard punctuation
        (#"\b(?:question\s+mark)\b"#, "?"),
        (#"\b(?:exclamation\s+(?:mark|point))\b"#, "!"),
        (#"\b(?:ellipsis|dot\s+dot\s+dot)\b"#, "…"),
        (#"\b(?:semicolon|semi\s+colon)\b"#, ";"),
        (#"\b(?:colon\s+sign|colon)\b"#, ":"),
        (#"\b(?:comma)\b"#, ","),
        (#"\b(?:period|full\s+stop)\b"#, "."),

        // Slashes, dashes & symbols
        (#"\b(?:backslash|back\s+slash)\b"#, backslashMarker),
        (#"\b(?:forward\s+slash|front\s+slash|slash)\b"#, slashMarker),
        (#"\b(?:em\s+dash)\b"#, "—"),
        (#"\b(?:en\s+dash)\b"#, "–"),
        (#"\b(?:hyphen|dash\s+mark)\b"#, "-"),
        (#"\b(?:at\s+the\s+rate|at\s+sign)\b"#, "@"),
        (#"\b(?:underscore(?:\s+sign)?)\b"#, underscoreMarker),
        (#"\b(?:ampersand|and\s+sign)\b"#, "&"),
        (#"\b(?:plus\s+sign)\b"#, "+"),
        (#"\b(?:equals\s+sign|equal\s+sign)\b"#, "="),
        (#"\b(?:asterisk|star\s+sign)\b"#, "*"),
        (#"\b(?:hashtag(?:\s+sign)?|hash\s+sign|pound\s+sign)\b"#, "#"),
        (#"\b(?:percent\s+sign|percentage\s+sign)\b"#, "%"),
        (#"\b(?:indian\s+rupee\s+sign|rupee\s+sign)\b"#, "₹"),
        (#"\b(?:dollar\s+sign)\b"#, "$"),
        (#"\b(?:euro\s+sign)\b"#, "€"),
        (#"\b(?:pound\s+sterling\s+sign)\b"#, "£"),
        (#"\b(?:copyright\s+(?:sign|symbol))\b"#, "©"),
        (#"\b(?:registered\s+(?:trademark|sign|symbol))\b"#, "®"),
        (#"\b(?:trademark\s+(?:sign|symbol))\b"#, "™"),
        (#"\b(?:section\s+(?:sign|symbol))\b"#, "§"),
        (#"\b(?:division\s+(?:sign|symbol)|divided\s+by\s+(?:sign|symbol))\b"#, "÷"),
        (#"\b(?:multiplication\s+(?:sign|symbol))\b"#, "×"),
        (#"\b(?:plus\s+(?:or\s+)?minus\s+(?:sign|symbol))\b"#, "±"),
        (#"\b(?:greater\s+than\s+sign)\b"#, ">"),
        (#"\b(?:less\s+than\s+sign)\b"#, "<"),
        (#"\b(?:vertical\s+bar|pipe\s+(?:symbol|sign))\b"#, "|"),
        (#"\b(?:caret\s+sign)\b"#, "^"),
        (#"\b(?:degrees?\s+sign)\b"#, "°"),
        (#"\b(?:tilde)\b"#, "~")
    ]

    private static let articleGuardedReplacements: Set<String> = [
        ",", ".", ":", ";", "?", "!", "'", "…", "-", "~"
    ]

    private static let literalPunctuationArticles: Set<String> = [
        "an", "the", "another", "every"
    ]

    private static let labelPrefixWords: Set<String> = [
        "option", "part", "section", "item", "step", "column", "row",
        "plan", "grade", "type", "group", "tier", "list", "set", "class", "series"
    ]

    private static let compiledPunctuationRules: [(regex: NSRegularExpression, template: String, guardPrecedingArticle: Bool)] = {
        punctuationCommands.compactMap { pattern, replacement in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            else { return nil }
            return (
                regex: regex,
                template: NSRegularExpression.escapedTemplate(for: replacement),
                guardPrecedingArticle: articleGuardedReplacements.contains(replacement)
            )
        }
    }()

    private static let numberWords: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20
    ]

    private static let romanHomophones: [String: Int] = [
        "won": 1, "to": 2, "too": 2, "for": 4, "fore": 4, "ate": 8
    ]

    private static let romanValues: [String: Int] = [
        "i": 1, "ii": 2, "iii": 3, "iv": 4, "v": 5,
        "vi": 6, "vii": 7, "viii": 8, "ix": 9, "x": 10,
        "xi": 11, "xii": 12, "xiii": 13, "xiv": 14, "xv": 15,
        "xvi": 16, "xvii": 17, "xviii": 18, "xix": 19, "xx": 20
    ]

    private static let romanNumerals = [
        "", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X",
        "XI", "XII", "XIII", "XIV", "XV", "XVI", "XVII", "XVIII", "XIX", "XX"
    ]

    private static let romanCommandRegex = try? NSRegularExpression(
        pattern: #"\broman\s+numerals?\s+([a-z0-9]+)\b"#,
        options: [.caseInsensitive]
    )
    private static let columnCommandRegex = try? NSRegularExpression(
        pattern: #"\bcolumn\s+(?:number\s+)?([a-z0-9]+)\b"#,
        options: [.caseInsensitive]
    )
    private static let arabicNumeralCommandRegex = try? NSRegularExpression(
        pattern: #"\bnumeral\s+([a-z0-9]+)\b"#,
        options: [.caseInsensitive]
    )
    private static let allCapsWordRegex = try? NSRegularExpression(
        pattern: #"\ball\s+caps\s+([a-zA-Z0-9_-]+)\b"#,
        options: [.caseInsensitive]
    )

    private static let spaceBeforePunctRegex = try? NSRegularExpression(
        pattern: #"[ \t]+([,:;?!…\)\]\}])"#, options: []
    )
    /// Keep the space between a word and a leading-dot decimal ("is .567"); tighten every other
    /// space before a period ("20 .5", "1 .2 .3", "$ .50", "hello .").
    private static let spaceBeforePeriodRegex = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\s])[ \t]+(?=\.)|[ \t]+(?=\.(?!\d))"#, options: []
    )
    private static let spaceAfterBracketRegex = try? NSRegularExpression(
        pattern: #"([\(\[\{])[ \t]+"#, options: []
    )
    private static let commaInsideBracketRegex = try? NSRegularExpression(
        pattern: #"([\(\[\{]),[ \t]*"#, options: []
    )
    private static let commaBeforeClosingBracketRegex = try? NSRegularExpression(
        pattern: #",[ \t]*([\)\]\}])"#, options: []
    )
    private static let missingSpaceAfterSentenceRegex = try? NSRegularExpression(
        pattern: #"(?<=[a-z0-9"'\)\]\}])[.?!](?=[A-Z\p{Lu}])"#, options: []
    )
    private static let inlineSlashSpacingRegex = try? NSRegularExpression(
        pattern: #"(?<=[\p{L}\p{N}\)\]])[ \t]+/[ \t]+(?=[\p{L}\p{N}\(\[])"#, options: []
    )
    private static let prefixSymbolSpaceRegex = try? NSRegularExpression(
        pattern: #"(?:(?<=^)|(?<=[\s\(\[\{]))([$€£₹#@])[ \t]+(?=[\p{L}\p{N}])"#, options: []
    )
    private static let percentSpaceRegex = try? NSRegularExpression(
        pattern: #"(?<=\d)[ \t]+%"#, options: []
    )

    static func convertSpokenPunctuation(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = applyRomanAndNumberCommands(text)

        if let allCapsWordRegex {
            let matches = allCapsWordRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let wordRange = Range(match.range(at: 1), in: result)
                else { continue }
                result.replaceSubrange(full, with: result[wordRange].uppercased())
            }
        }

        for rule in compiledPunctuationRules {
            if !rule.guardPrecedingArticle {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                result = rule.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: rule.template)
                continue
            }
            let nsResult = result as NSString
            let matches = rule.regex.matches(in: result, options: [], range: NSRange(location: 0, length: nsResult.length))
            guard !matches.isEmpty else { continue }
            let mutable = NSMutableString(string: result)
            for match in matches.reversed() {
                if hasPrecedingArticle(in: nsResult, beforeLocation: match.range.location) {
                    continue
                }
                let replacement = rule.regex.replacementString(for: match, in: result, offset: 0, template: rule.template)
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
            result = mutable as String
        }

        // Collapse spaces around explicit spoken quotes, slashes, backslashes, underscores, and bullets
        result = result.replacingOccurrences(of: "\(quoteOpenMarker)[ \t]*", with: "\"", options: .regularExpression)
        result = result.replacingOccurrences(of: "[ \t]*\(quoteCloseMarker)", with: "\"", options: .regularExpression)
        result = result.replacingOccurrences(of: "\(singleQuoteOpenMarker)[ \t]*", with: "'", options: .regularExpression)
        result = result.replacingOccurrences(of: "[ \t]*\(singleQuoteCloseMarker)", with: "'", options: .regularExpression)
        result = result.replacingOccurrences(of: "[ \t]*\(slashMarker)[ \t]*", with: "/", options: .regularExpression)
        result = result.replacingOccurrences(of: "[ \t]*\(backslashMarker)[ \t]*", with: "\\\\", options: .regularExpression)
        result = result.replacingOccurrences(of: "[ \t]*\(underscoreMarker)[ \t]*", with: "_", options: .regularExpression)
        if result.contains(bulletMarker) {
            result = result.replacingOccurrences(
                of: #"(?<=[^\n])[ \t]*"# + bulletMarker + #"[ \t]*"#, with: "\n- ", options: .regularExpression)
            result = result.replacingOccurrences(of: bulletMarker + #"[ \t]*"#, with: "- ", options: .regularExpression)
        }

        result = applyDeterministicITN(result)
        return normalizePostPolishSymbols(result)
    }

    private static func hasPrecedingArticle(in text: NSString, beforeLocation location: Int) -> Bool {
        guard location > 0 else { return false }
        var idx = location - 1
        var sawSpace = false
        while idx >= 0 {
            let code = text.character(at: idx)
            if code == 0x20 || code == 0x09 {
                sawSpace = true
                idx -= 1
                continue
            }
            break
        }
        guard sawSpace, idx >= 0 else { return false }
        let wordEnd = idx + 1
        while idx >= 0 {
            let code = text.character(at: idx)
            guard let scalar = UnicodeScalar(code), CharacterSet.alphanumerics.contains(scalar) else {
                break
            }
            idx -= 1
        }
        let wordStart = idx + 1
        guard wordStart < wordEnd else { return false }
        // Ensure a space/boundary precedes this token rather than mid-symbol syntax (e.g. "-a").
        if wordStart > 0 {
            let beforeWord = text.character(at: wordStart - 1)
            if let scalar = UnicodeScalar(beforeWord),
                !(CharacterSet.whitespacesAndNewlines.contains(scalar)
                    || "\"'(\u{201C}\u{2018}[{".unicodeScalars.contains(scalar))
            {
                return false
            }
        }
        let rawToken = text.substring(with: NSRange(location: wordStart, length: wordEnd - wordStart))
        let lowerToken = rawToken.lowercased()
        if literalPunctuationArticles.contains(lowerToken) {
            return true
        }
        guard lowerToken == "a" else { return false }

        // Look one word further back to distinguish article "a"/"A" from letter labels ("Option A, Option B").
        var prevEnd = wordStart - 1
        while prevEnd >= 0 {
            let code = text.character(at: prevEnd)
            if code == 0x20 || code == 0x09 {
                prevEnd -= 1
                continue
            }
            break
        }
        if prevEnd < 0 {
            return true
        }
        let prevChar = text.character(at: prevEnd)
        if prevChar == 0x0A || prevChar == 0x0D || prevChar == 0x2E || prevChar == 0x21 || prevChar == 0x3F {
            return true
        }
        if rawToken == "A" {
            return false
        }
        var prevStart = prevEnd
        while prevStart >= 0 {
            let code = text.character(at: prevStart)
            guard let scalar = UnicodeScalar(code), CharacterSet.alphanumerics.contains(scalar) else {
                break
            }
            prevStart -= 1
        }
        let prevWord = text.substring(with: NSRange(location: prevStart + 1, length: prevEnd - prevStart)).lowercased()
        return !labelPrefixWords.contains(prevWord)
    }

    // MARK: - Deterministic ITN (Times, Versions, Percentages, Emails, Ratios)

    private static let percentWordRegex = try? NSRegularExpression(
        pattern: #"\b([a-zA-Z]+(?:\s+[a-zA-Z]+)?|\d+(?:\.\d+)?)\s+percent\b"#,
        options: [.caseInsensitive]
    )
    private static let versionRegex = try? NSRegularExpression(
        pattern: #"\bversion\s+([a-z0-9]+)\s+point\s+([a-z0-9]+)(?:\s+point\s+([a-z0-9]+))?\b"#,
        options: [.caseInsensitive]
    )
    private static let pointOhRegex = try? NSRegularExpression(
        pattern: #"\b(\d+|[a-z]+)\s+point\s+oh\b"#,
        options: [.caseInsensitive]
    )
    private static let timeAMPMRegex = try? NSRegularExpression(
        pattern:
            #"""
            \b(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+(oh\s+(?:one|two|three|four|\#
            five|six|seven|eight|nine|\d)|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|\#
            nineteen|twenty|thirty|forty|fifty|o[’']?clock|[0-5]\d)(?:\s+(five))?\s+(a\.?\s*m\.?|p\.?\s*m\.?)\b
            """#,
        options: [.caseInsensitive]
    )
    private static let spelledOClockRegex = try? NSRegularExpression(
        pattern: #"\b(one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+o[’']?clock\b"#,
        options: [.caseInsensitive]
    )
    private static let spokenDigitWords: [String: String] = [
        "zero": "0", "oh": "0", "o": "0",
        "one": "1", "two": "2", "three": "3", "four": "4",
        "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9"
    ]
    /// Digits or single-digit words including spoken "o"/"oh"/"zero", never splitting "o'clock" or "O'Neil".
    private static let digitZeroRunRegex = try? NSRegularExpression(
        pattern:
            #"""
            (?:\b(?:zero|oh|o|one|two|three|four|five|six|seven|eight|nine)\b(?!(?<=\bo)['’]\p{L})|\b\d{1,4}\b)\#
            (?:[ \t]+(?:\b(?:zero|oh|o|one|two|three|four|five|six|seven|eight|nine)\b(?!(?<=\bo)['’]\p{L})|\#
            \b\d{1,4}\b))+
            """#,
        options: [.caseInsensitive]
    )
    private static let spokenEmailRegex = try? NSRegularExpression(
        pattern:
            #"""
            \b([a-z0-9._%+-]+(?:\s+dot\s+[a-z0-9._%+-]+)*)\s+at\s+([a-z0-9-]+(?:\s+dot\s+[a-z0-9-]+)*\s+dot\s+(?:com|\#
            org|net|io|dev|ai|edu|in|co|uk))\b
            """#,
        options: [.caseInsensitive]
    )
    private static let spokenTens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "hundred": 100
    ]

    static func applyDeterministicITN(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text

        // 1. Software versions: "version two point oh" / "version 1 point 2 point 3" -> "v2.0" / "v1.2.3"
        if let versionRegex {
            let matches = versionRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let r1 = Range(match.range(at: 1), in: result),
                      let r2 = Range(match.range(at: 2), in: result),
                      let v1 = parseSpokenSmallInt(String(result[r1])),
                      let v2 = parseSpokenVersionPart(String(result[r2]))
                else { continue }
                var formatted = "v\(v1).\(v2)"
                if match.range(at: 3).location != NSNotFound,
                   let r3 = Range(match.range(at: 3), in: result),
                   let v3 = parseSpokenVersionPart(String(result[r3])) {
                    formatted += ".\(v3)"
                }
                result.replaceSubrange(full, with: formatted)
            }
        }

        // 2. Ambiguous "point oh" -> ".0" (e.g. "three point oh" -> "3.0")
        if let pointOhRegex {
            let matches = pointOhRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let r1 = Range(match.range(at: 1), in: result),
                      let val = parseSpokenSmallInt(String(result[r1]))
                else { continue }
                result.replaceSubrange(full, with: "\(val).0")
            }
        }

        // 3. Spoken clock times: "three fifteen pm" -> "3:15 PM"
        if let timeAMPMRegex {
            let matches = timeAMPMRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let hrRange = Range(match.range(at: 1), in: result),
                      let minRange = Range(match.range(at: 2), in: result),
                      let ampmRange = Range(match.range(at: 4), in: result),
                      let hour = parseSpokenSmallInt(String(result[hrRange])), (1...12).contains(hour)
                else { continue }
                let minuteStr = String(result[minRange]).lowercased().trimmingCharacters(in: .whitespaces)
                let minutes: Int?
                if minuteStr == "o'clock" || minuteStr == "o\u{2019}clock" || minuteStr == "oclock" {
                    minutes = 0
                } else if minuteStr.hasPrefix("oh ") {
                    let tail = String(minuteStr.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    minutes = parseSpokenSmallInt(tail)
                } else if let mVal = parseSpokenSmallInt(minuteStr) {
                    if match.range(at: 3).location != NSNotFound,
                       let onesRange = Range(match.range(at: 3), in: result),
                       let ones = parseSpokenSmallInt(String(result[onesRange])) {
                        minutes = mVal + ones
                    } else {
                        minutes = mVal
                    }
                } else {
                    minutes = Int(minuteStr)
                }
                guard let m = minutes, (0...59).contains(m) else { continue }
                let mer = String(result[ampmRange]).lowercased().contains("p") ? "PM" : "AM"
                result.replaceSubrange(full, with: String(format: "%d:%02d %@", hour, m, mer))
            }
        }

        // 3b. Standalone spelled-out hours before o'clock ("three o'clock" -> "3:00"), preserving digit hours ("3 o'clock").
        if let spelledOClockRegex {
            let matches = spelledOClockRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let hrRange = Range(match.range(at: 1), in: result),
                      let hour = numberWords[String(result[hrRange]).lowercased()],
                      (1...12).contains(hour)
                else { continue }
                result.replaceSubrange(full, with: "\(hour):00")
            }
        }

        // 3c. Spoken zero digit-read runs ("two o five" -> "205", "room 3 o 5" -> "room 305", keeping "3 o'clock" and "O'Neil").
        if let digitZeroRunRegex {
            let matches = digitZeroRunRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result) else { continue }
                let tokens = result[full].split(whereSeparator: \.isWhitespace).map(String.init)
                guard tokens.count >= 2 else { continue }
                let hasWordZero = tokens.contains { ["zero", "oh", "o"].contains($0.lowercased()) }
                let hasDigitWord = tokens.contains { spokenDigitWords[$0.lowercased()] != nil }
                guard hasWordZero, hasDigitWord else { continue }
                var digits = ""
                var valid = true
                for token in tokens {
                    if let mapped = spokenDigitWords[token.lowercased()] {
                        digits += mapped
                    } else if token.allSatisfy(\.isASCII) && token.allSatisfy(\.isNumber) && (1...4).contains(token.count) {
                        digits += token
                    } else {
                        valid = false
                        break
                    }
                }
                guard valid, digits.count <= 6 else { continue }
                result.replaceSubrange(full, with: digits)
            }
        }

        // 4. Spoken percentages: "forty five percent" -> "45%"
        if let percentWordRegex {
            let matches = percentWordRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let numRange = Range(match.range(at: 1), in: result)
                else { continue }
                let rawNum = String(result[numRange])
                if Double(rawNum) != nil {
                    result.replaceSubrange(full, with: "\(rawNum)%")
                } else if let n = parseCompoundNumber(rawNum) {
                    result.replaceSubrange(full, with: "\(n)%")
                }
            }
        }

        // 5. Spoken email addresses: "john dot doe at gmail dot com" -> "john.doe@gmail.com"
        if let spokenEmailRegex {
            let matches = spokenEmailRegex.matches(
                in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let localR = Range(match.range(at: 1), in: result),
                      let domR = Range(match.range(at: 2), in: result)
                else { continue }
                let local = String(result[localR])
                    .replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: " ", with: "")
                    .lowercased()
                let dom = String(result[domR])
                    .replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: " ", with: "")
                    .lowercased()
                result.replaceSubrange(full, with: "\(local)@\(dom)")
            }
        }

        return result
    }

    private static func parseSpokenVersionPart(_ token: String) -> Int? {
        let lower = token.lowercased()
        if lower == "oh" || lower == "zero" { return 0 }
        return parseSpokenSmallInt(lower)
    }

    private static func parseSpokenSmallInt(_ token: String) -> Int? {
        let lower = token.lowercased().trimmingCharacters(in: .whitespaces)
        if let v = numberWords[lower] { return v }
        if let t = spokenTens[lower] { return t }
        return Int(lower)
    }

    private static func parseCompoundNumber(_ raw: String) -> Int? {
        let parts = raw.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 { return parseSpokenSmallInt(parts[0]) }
        if parts.count == 2, let tens = spokenTens[parts[0]], let ones = numberWords[parts[1]], (0...9).contains(ones) {
            return tens + ones
        }
        return nil
    }

    /// Cleans bracket/slash/punctuation spacing deterministically before or after LLM cleanup.
    static func normalizePostPolishSymbols(_ text: String) -> String {
        var result = text
        if let regex = commaInsideBracketRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
        }
        if let regex = commaBeforeClosingBracketRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
        }
        if let regex = spaceBeforePunctRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
        }
        if let regex = spaceBeforePeriodRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
        }
        if let regex = spaceAfterBracketRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
        }
        if let regex = inlineSlashSpacingRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "/")
        }
        if let regex = prefixSymbolSpaceRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1")
        }
        if let regex = percentSpaceRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "%")
        }
        if let regex = missingSpaceAfterSentenceRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$0 ")
        }
        return result
    }

    private static func applyRomanAndNumberCommands(_ text: String) -> String {
        var result = text
        if let regex = romanCommandRegex {
            let matches = regex.matches(in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let tokenRange = Range(match.range(at: 1), in: result),
                      let value = parseNumeralValue(String(result[tokenRange]), allowHomophones: true),
                      value >= 1, value < romanNumerals.count
                else { continue }
                result.replaceSubrange(full, with: romanNumerals[value])
            }
        }
        if let regex = columnCommandRegex {
            let matches = regex.matches(in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let tokenRange = Range(match.range(at: 1), in: result),
                      let value = parseNumeralValue(String(result[tokenRange]), allowHomophones: false),
                      value >= 1, value <= 12
                else { continue }
                result.replaceSubrange(full, with: "Column \(romanNumerals[value])")
            }
        }
        if let regex = arabicNumeralCommandRegex {
            let matches = regex.matches(in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result),
                      let tokenRange = Range(match.range(at: 1), in: result),
                      let value = numberWords[String(result[tokenRange]).lowercased()] ?? Int(String(result[tokenRange]))
                else { continue }
                result.replaceSubrange(full, with: String(value))
            }
        }
        return result
    }

    private static func parseNumeralValue(_ rawToken: String, allowHomophones: Bool) -> Int? {
        let lower = rawToken.lowercased()
        if let n = numberWords[lower], n >= 1 { return n }
        if let r = romanValues[lower] { return r }
        if allowHomophones, let h = romanHomophones[lower] { return h }
        if let d = Int(lower), d >= 1, d < romanNumerals.count { return d }
        return nil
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
