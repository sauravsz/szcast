import Foundation

struct DictationScreenContext: Sendable, Equatable {
    let appName: String?
    let bundleID: String?
    let windowTitle: String?
    let documentURL: String?
    let selectedText: String?
    let surroundingText: String?
    let visibleScreenText: String?
    let terms: [String]
    let usedOCR: Bool

    static let empty = DictationScreenContext(
        appName: nil, bundleID: nil, windowTitle: nil, documentURL: nil,
        selectedText: nil, surroundingText: nil, visibleScreenText: nil,
        terms: [], usedOCR: false
    )
}

enum DictationWordSource: String, Codable, CaseIterable, Sendable, Hashable {
    case app
    case file
    case note
    case history
    case chat
    case screen
    case learned

    var displayTitle: String {
        switch self {
        case .app: return String(localized: "Apps")
        case .file: return String(localized: "Files")
        case .note: return String(localized: "Notes")
        case .history: return String(localized: "Dictation")
        case .chat: return String(localized: "AI Chats")
        case .screen: return String(localized: "Screen")
        case .learned: return String(localized: "Learned")
        }
    }
}

struct LearnedWordCandidate: Sendable, Equatable, Hashable {
    let original: String
    let corrected: String
}

struct DictationWordEntry: Codable, Identifiable, Sendable, Hashable {
    var id: String
    var canonical: String
    var sources: Set<DictationWordSource>
    var aliases: [String]
    var seenCount: Int
    var confirmationCount: Int
    var editLearnCount: Int
    var appBundleIDs: [String]
    var lastSeenAt: Date

    func relevanceScore(activeBundleID: String?, now: Date = Date()) -> Double {
        let sourceWeight = sources.map { source -> Double in
            switch source {
            case .learned: return 4.5
            case .screen: return 3.4
            case .history, .note: return 2.2
            case .app: return 1.8
            case .chat: return 1.6
            case .file: return 1.0
            }
        }.max() ?? 1.0

        let affinityBoost = (activeBundleID.map { appBundleIDs.contains($0) } ?? false) ? 3.5 : 0.0
        let confirmBoost = min(5.0, Double(confirmationCount) * 0.8 + Double(editLearnCount) * 1.6)
        let frequencyBoost = log2(1.0 + Double(max(1, seenCount))) * 0.9
        let ageDays = max(0.0, now.timeIntervalSince(lastSeenAt) / 86_400.0)
        let recency = 1.0 / (1.0 + ageDays / 14.0)
        return (sourceWeight + affinityBoost + confirmBoost + frequencyBoost) * recency
    }
}

enum DictationVocabularyExtractor {
    private static let trimCharset = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)

    private static let sensitiveAppMarkers = [
        "keesz", "keepass", "ente", "1password", "bitwarden", "keychain",
        "lastpass", "dashlane", "authenticator", "com.apple.passwords"
    ]

    private static let sensitivePathOrPhraseMarkers = [
        ".kdbx", ".kdb", ".2fas", ".1pux", ".secrets.sealed", "accounts.json",
        ".env", ".pem", ".p12", "id_rsa", "id_ed25519", "totp", "recovery key",
        "master password", "private key", "secret key", "api_key", "apikey",
        "passcode", "credential"
    ]

    private static let ignoredExtensions: Set<String> = [
        "app", "pdf", "png", "jpg", "jpeg", "webp", "heic", "gif", "svg",
        "mp3", "mp4", "mov", "m4a", "wav", "zip", "tar", "gz", "dmg", "pkg",
        "txt", "md", "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv",
        "json", "yaml", "yml", "xml", "plist", "html", "css", "js", "ts", "jsx",
        "tsx", "py", "swift", "rs", "go", "java", "kt", "c", "cpp", "h", "hpp",
        "sh", "zsh", "sql", "sqlite", "sqlite3", "log", "tmp", "ds_store"
    ]

    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "do", "for", "from", "go", "he", "her",
        "him", "his", "how", "i", "if", "in", "into", "is", "it", "its", "me", "my", "no", "not",
        "of", "off", "on", "one", "or", "our", "out", "over", "per", "say", "she", "so", "some",
        "than", "that", "the", "them", "then", "they", "this", "to", "two", "up", "us", "use",
        "very", "was", "we", "were", "what", "when", "who", "why", "will", "with", "you", "your",
        "about", "after", "again", "against", "almost", "along", "already", "also", "always",
        "among", "another", "answer", "anyone", "anything", "around", "because", "become",
        "before", "begin", "behind", "being", "below", "between", "better", "bring", "build",
        "business", "cancel", "cannot", "change", "check", "clean", "clear", "close", "closed",
        "color", "confirm", "continue", "copy", "could", "create", "current", "custom", "default",
        "delete", "desktop", "details", "document", "documents", "done", "download", "downloads",
        "during", "early", "edit", "either", "enable", "enabled", "end", "enough", "enter", "error",
        "every", "example", "export", "file", "files", "filter", "find", "first", "folder",
        "folders", "follow", "found", "general", "getting", "given", "going", "great", "group",
        "hand", "having", "hello", "help", "helps", "here", "higher", "history", "home", "hours",
        "house", "however", "image", "images", "import", "important", "including", "index",
        "inside", "install", "installed", "instead", "interest", "issues", "item", "items", "keep",
        "keeping", "known", "large", "last", "later", "learn", "least", "leave", "left", "level",
        "light", "like", "likely", "line", "list", "little", "load", "local", "longer", "looking",
        "main", "make", "making", "maybe", "menu", "message", "messages", "might", "minute",
        "minutes", "mode", "model", "models", "moment", "money", "month", "months", "more",
        "morning", "move", "moving", "much", "name", "names", "nearly", "never", "new", "next",
        "night", "none", "notes", "nothing", "now", "number", "numbers", "often", "okay", "only",
        "open", "option", "options", "order", "other", "others", "output", "outside", "page",
        "pages", "panel", "paper", "part", "parts", "paste", "people", "person", "place", "please",
        "point", "power", "present", "pretty", "preview", "previous", "price", "print", "problem",
        "project", "public", "quick", "quite", "rather", "readme", "really", "reason", "recent",
        "record", "remove", "reset", "result", "results", "return", "review", "right", "running",
        "same", "save", "saved", "screen", "screenshot", "screenshots", "search", "second",
        "seconds", "section", "select", "selected", "sending", "sense", "settings", "several",
        "share", "short", "should", "show", "shown", "shows", "simple", "since", "single", "small",
        "someone", "something", "sometimes", "sorry", "source", "space", "speak", "special",
        "start", "started", "state", "status", "still", "stop", "story", "study", "stuff",
        "submit", "summary", "support", "system", "table", "tabs", "take", "taking", "test", "text",
        "thanks", "their", "theirs", "there", "these", "thing", "things", "think", "third", "those",
        "though", "thought", "three", "through", "time", "title", "today", "together", "tomorrow",
        "tonight", "total", "trying", "under", "untitled", "until", "update", "updated", "using",
        "usually", "value", "values", "version", "video", "view", "voice", "waiting", "want",
        "wanted", "week", "weeks", "welcome", "where", "whether", "which", "while", "window",
        "windows", "within", "without", "word", "words", "work", "working", "works", "world",
        "would", "write", "wrong", "year", "years", "yesterday", "monday", "tuesday", "wednesday",
        "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april",
        "june", "july", "august", "september", "october", "november", "december"
    ]

    private static let windowSymbolRegex = try? NSRegularExpression(
        pattern: #"\b(?:[A-Za-z0-9_]+\.[a-z]{1,6}|[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*|[A-Z]{2,}[0-9]*)\b"#
    )

    private static let identifierRegex = try? NSRegularExpression(
        pattern: #"\b(?:[A-Za-z][A-Za-z0-9]*_[A-Za-z0-9_]+|[A-Za-z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)+|"#
            + #"[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*|[A-Z]{2,}[0-9]*|[A-Za-z0-9_]+\.[A-Za-z]{1,6})\b"#
    )

    private static let capitalizedWordRegex = try? NSRegularExpression(
        pattern: #"\b[A-Z][a-zA-Z0-9]{2,31}\b"#
    )

    private static let properPhraseRegex = try? NSRegularExpression(
        pattern: #"\b([A-Z][a-zA-Z0-9]{1,20}(?:\s+[A-Z][a-zA-Z0-9]{1,20}){1,2})\b"#
    )

    static func isSensitiveApp(bundleID: String?, appName: String?) -> Bool {
        let fields = [bundleID, appName].compactMap { $0?.lowercased() }
        return fields.contains { value in
            sensitiveAppMarkers.contains { value.contains($0) }
        }
    }

    static func isSensitiveTextOrPath(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return false
        }
        let lower = value.lowercased()
        return sensitivePathOrPhraseMarkers.contains { lower.contains($0) }
    }

    static func looksLikeSecretValue(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: trimCharset)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        let secretPrefixes = ["sk-", "gsk_", "ghp_", "gho_", "ghu_", "aiza", "akia", "xox", "eyj"]
        if secretPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }

        // Reject UUIDs and long hex hashes.
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
        if trimmed.count >= 12,
           trimmed.unicodeScalars.allSatisfy({ hexChars.contains($0) }),
           trimmed.contains(where: \.isNumber)
        {
            return true
        }

        // Reject long mixed-alphanumeric entropy strings lacking natural vowel cadence.
        if trimmed.count >= 20, !trimmed.contains(" "), !trimmed.contains(".") {
            let digits = trimmed.filter(\.isNumber).count
            let letters = trimmed.filter(\.isLetter)
            let vowels = letters.filter { "aeiouyAEIOUY".contains($0) }.count
            if digits >= 4 && (letters.isEmpty || Double(vowels) / Double(letters.count) < 0.16) {
                return true
            }
        }
        return false
    }

    /// Preserves exact window-title extraction semantics for filenames, CamelCase, and acronyms.
    static func extractContextSymbols(fromWindowTitle title: String?, maxTerms: Int = 12) -> [String] {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty,
              !isSensitiveTextOrPath(title),
              maxTerms > 0,
              let windowSymbolRegex
        else { return [] }

        let ns = title as NSString
        var out: [String] = []
        var seen = Set<String>()
        for match in windowSymbolRegex.matches(in: title, range: NSRange(location: 0, length: ns.length)) {
            let tok = ns.substring(with: match.range)
            let key = tok.lowercased()
            guard !seen.contains(key), !stopWords.contains(key), !looksLikeSecretValue(tok) else {
                continue
            }
            seen.insert(key)
            out.append(tok)
            if out.count >= maxTerms { break }
        }
        return out
    }

    /// Extracts distinctive proper nouns, acronyms, identifiers, and phrases from screen/editor text.
    static func extractScreenContextTerms(from text: String, maxTerms: Int = 28) -> [String] {
        extractTerms(from: text, includePhrases: true, maxTerms: maxTerms)
    }

    /// Extracts distinctive domain vocabulary from notes, history, or chats without English stopwords.
    static func extractDistinctiveTerms(from text: String, maxTerms: Int = 48) -> [String] {
        extractTerms(from: text, includePhrases: false, maxTerms: maxTerms)
    }

    /// Distills clean project/topic words from a filename or folder name.
    static func extractFilenameTerms(from fileName: String) -> [String] {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("."),
              !isSensitiveTextOrPath(trimmed),
              !looksLikeSecretValue(trimmed)
        else { return [] }

        let stem: String = {
            guard let dot = trimmed.lastIndex(of: "."), dot > trimmed.startIndex else { return trimmed }
            let ext = String(trimmed[trimmed.index(after: dot)...]).lowercased()
            return ignoredExtensions.contains(ext) ? String(trimmed[..<dot]) : trimmed
        }()
        guard !stem.isEmpty, stem.count <= 64 else { return [] }

        var results: [String] = []
        var seen = Set<String>()
        func appendIfValid(_ raw: String) {
            let clean = raw.trimmingCharacters(in: trimCharset)
            let key = clean.lowercased()
            guard clean.count >= 3, clean.count <= 40,
                  clean.rangeOfCharacter(from: .letters) != nil,
                  !clean.allSatisfy(\.isNumber),
                  !stopWords.contains(key),
                  !isSensitiveTextOrPath(clean),
                  !looksLikeSecretValue(clean),
                  seen.insert(key).inserted
            else { return }
            results.append(clean)
        }

        if stem.contains(where: { $0.isUppercase || $0 == "_" || $0 == "-" }) || stem.count >= 4 {
            // Preserve hyphenated project names ("llama-server") and single clean stems ("szcast").
            if !stem.contains(" ") { appendIfValid(stem) }
        }
        for part in stem.split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" || $0 == "." }) {
            let str = String(part)
            if str.rangeOfCharacter(from: .uppercaseLetters) != nil || str.count >= 5 {
                appendIfValid(str)
            }
        }
        return results
    }

    private static func extractTerms(from text: String, includePhrases: Bool, maxTerms: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxTerms > 0 else { return [] }

        let bounded = trimmed.count > 12_000 ? String(trimmed.prefix(12_000)) : trimmed
        let ns = bounded as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        var out: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ candidate: String) -> Bool {
            let clean = candidate.trimmingCharacters(in: trimCharset)
            let key = clean.lowercased()
            guard clean.count >= 2, clean.count <= 48,
                  clean.rangeOfCharacter(from: .letters) != nil,
                  !stopWords.contains(key),
                  !isSensitiveTextOrPath(clean),
                  !looksLikeSecretValue(clean),
                  seen.insert(key).inserted
            else { return out.count < maxTerms }
            out.append(clean)
            return out.count < maxTerms
        }

        // Priority 1: Code identifiers, filenames, snake_case, kebab-case, and acronyms.
        if let identifierRegex {
            for match in identifierRegex.matches(in: bounded, range: fullRange) {
                let tok = ns.substring(with: match.range)
                if tok.count == 2 && !tok.allSatisfy(\.isUppercase) { continue }
                if !appendCandidate(tok) { return out }
            }
        }

        // Priority 2: Multi-word capitalized entity names (e.g., "Liquid AI", "Google DeepMind").
        if includePhrases, let properPhraseRegex {
            for match in properPhraseRegex.matches(in: bounded, range: fullRange) {
                let phrase = ns.substring(with: match.range)
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: " ")
                let parts = phrase.split(separator: " ").map { String($0).lowercased() }
                if parts.allSatisfy({ stopWords.contains($0) }) { continue }
                if !appendCandidate(phrase) { return out }
            }
        }

        // Priority 3: Capitalized proper nouns / brand names (skipped at start if generic stopword).
        if let capitalizedWordRegex {
            for match in capitalizedWordRegex.matches(in: bounded, range: fullRange) {
                let tok = ns.substring(with: match.range)
                if !appendCandidate(tok) { return out }
            }
        }

        return out
    }

    /// Prefers stylized technical casing (`PostgreSQL`, `macOS`, `SDK`) over flat casing.
    static func preferredSpelling(existing: String, incoming: String) -> String {
        casingRank(incoming) > casingRank(existing) ? incoming : existing
    }

    private static func casingRank(_ word: String) -> Int {
        let uppers = word.filter(\.isUppercase).count
        let lowers = word.filter(\.isLowercase).count
        let hasInteriorUpper = word.dropFirst().contains(where: \.isUppercase)
        if uppers > 0 && lowers > 0 && hasInteriorUpper { return 4 } // CamelCase / PascalCase / iOS
        if uppers >= 2 && lowers == 0 && word.count <= 8 { return 3 } // Acronyms (SDK, TOTP)
        if word.first?.isUppercase == true && lowers > 0 { return 2 } // Proper Noun
        return 1
    }

    /// Extracts high-confidence spelling/casing/compound fixes between pasted text and user edits.
    static func detectEditedWordPairs(original: String, edited: String) -> [LearnedWordCandidate] {
        let origWords = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let newWords = edited.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !origWords.isEmpty, !newWords.isEmpty,
              origWords.count <= 45, newWords.count <= 45
        else { return [] }

        var prefix = 0
        let maxPrefix = min(origWords.count, newWords.count)
        while prefix < maxPrefix, origWords[prefix] == newWords[prefix] { prefix += 1 }
        var suffix = 0
        let maxSuffix = min(origWords.count - prefix, newWords.count - prefix)
        while suffix < maxSuffix,
              origWords[origWords.count - 1 - suffix] == newWords[newWords.count - 1 - suffix]
        {
            suffix += 1
        }

        let origMid = Array(origWords[prefix..<(origWords.count - suffix)])
        let newMid = Array(newWords[prefix..<(newWords.count - suffix)])
        guard !origMid.isEmpty, !newMid.isEmpty else { return [] }

        // Case 1: One-to-one alignment across a short edited span (up to 3 words fixed).
        if origMid.count == newMid.count, origMid.count <= 4 {
            return zip(origMid, newMid).compactMap { oRaw, nRaw in
                validatedPair(original: oRaw, corrected: nRaw)
            }
        }

        // Case 2: User merged split words into one canonical token ("anti gravity" -> "Antigravity").
        if origMid.count == 2, newMid.count == 1 {
            let joinedOrig = origMid.map { $0.trimmingCharacters(in: trimCharset) }.joined(separator: " ")
            if let pair = validatedPair(original: joinedOrig, corrected: newMid[0], allowSpacesInOrig: true) {
                return [pair]
            }
        }

        // Case 3: User split a merged token into two canonical words ("appstore" -> "App Store").
        if origMid.count == 1, newMid.count == 2 {
            let joinedNew = newMid.map { $0.trimmingCharacters(in: trimCharset) }.joined(separator: " ")
            if let pair = validatedPair(original: origMid[0], corrected: joinedNew, allowSpacesInCorr: true) {
                return [pair]
            }
        }

        // Case 4: Surrounding words were inserted/deleted cleanly alongside a 1-word spelling fix.
        guard origMid.count <= 25, newMid.count <= 25 else { return [] }
        return alignSingleWordFixes(origMid, newMid)
    }

    private static func alignSingleWordFixes(_ orig: [String], _ edited: [String]) -> [LearnedWordCandidate] {
        let m = orig.count
        let n = edited.count
        var lcs = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                if orig[i] == edited[j] {
                    lcs[i][j] = lcs[i + 1][j + 1] + 1
                } else {
                    lcs[i][j] = max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
        }

        var pairs: [LearnedWordCandidate] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if orig[i] == edited[j] {
                i += 1
                j += 1
            } else if i + 1 < m && j + 1 < n && orig[i + 1] == edited[j + 1] {
                if let pair = validatedPair(original: orig[i], corrected: edited[j]) {
                    pairs.append(pair)
                }
                i += 1
                j += 1
            } else if lcs[i + 1][j] >= lcs[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs.count <= 3 ? pairs : []
    }

    /// `optional_data_string_conversion`-clean helper for `DictationDictionaryStore` + extractors.
    private static func validatedPair(
        original: String,
        corrected: String,
        allowSpacesInOrig: Bool = false,
        allowSpacesInCorr: Bool = false
    ) -> LearnedWordCandidate? {
        let oWord = original.trimmingCharacters(in: trimCharset)
        let nWord = corrected.trimmingCharacters(in: trimCharset)
        guard oWord != nWord,
              oWord.rangeOfCharacter(from: .letters) != nil,
              nWord.rangeOfCharacter(from: .letters) != nil,
              !isSensitiveTextOrPath(nWord),
              !looksLikeSecretValue(nWord)
        else { return nil }

        let isAcronymFix = nWord.count >= 2 && nWord.count <= 8 && nWord.allSatisfy(\.isUppercase)
        guard isAcronymFix ? nWord.count >= 2 : nWord.count >= 3,
              oWord.count >= 3
        else { return nil }

        let oCompact = oWord.lowercased().filter { !$0.isWhitespace }
        let nCompact = nWord.lowercased().filter { !$0.isWhitespace }
        guard !oCompact.isEmpty, !nCompact.isEmpty else { return nil }

        // Avoid learning unrelated common-word synonym substitutions unless case-only fix.
        if !allowSpacesInOrig && !allowSpacesInCorr,
           oCompact != nCompact,
           stopWords.contains(oCompact), stopWords.contains(nCompact)
        {
            return nil
        }

        if oCompact == nCompact {
            return LearnedWordCandidate(original: oWord, corrected: nWord)
        }
        let sameInitial = oCompact.first == nCompact.first
        let dist = editDistance(oCompact, nCompact)
        let maxDelta = max(3, oCompact.count / 2)
        guard sameInitial || dist <= maxDelta else { return nil }
        if !sameInitial && dist > max(2, min(oCompact.count, nCompact.count) / 2) { return nil }
        return LearnedWordCandidate(original: oWord, corrected: nWord)
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let s = Array(a)
        let t = Array(b)
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        var prev = Array(0...t.count)
        var curr = [Int](repeating: 0, count: t.count + 1)
        for i in 1...s.count {
            curr[0] = i
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = curr
        }
        return prev[t.count]
    }
}
