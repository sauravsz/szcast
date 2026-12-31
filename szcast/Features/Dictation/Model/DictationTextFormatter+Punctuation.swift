import Foundation

extension DictationTextFormatter {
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
}
