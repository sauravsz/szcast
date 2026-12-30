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

    /// AX returns `.empty` for a protected field or document. Never use OCR to fill that gap.
    var permitsOCR: Bool {
        self != .empty && (bundleID != nil || appName != nil)
            && !DictationVocabularyExtractor.isSensitiveApp(bundleID: bundleID, appName: appName)
            && !DictationVocabularyExtractor.isSensitiveTextOrPath(windowTitle)
            && !DictationVocabularyExtractor.isSensitiveTextOrPath(documentURL)
    }

    static let empty = DictationScreenContext(
        appName: nil, bundleID: nil, windowTitle: nil, documentURL: nil,
        selectedText: nil, surroundingText: nil, visibleScreenText: nil,
        terms: [], usedOCR: false
    )
}

enum DictationWordSource: String, Codable, CaseIterable, Sendable, Hashable {
    case app
    case folder
    case file
    case markdown
    case note
    case history
    case chat
    case screen
    case learned

    var displayTitle: String {
        switch self {
        case .app: return String(localized: "Apps")
        case .folder: return String(localized: "Folders")
        case .file: return String(localized: "Files")
        case .markdown: return String(localized: "Markdown")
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

enum DictationWordFolderFocus: String, Codable, Sendable, CaseIterable, Hashable {
    case include
    case focus
}

struct DictationWordRepoFolderScope: Codable, Sendable, Equatable, Hashable, Identifiable {
    var path: String
    var mode: DictationWordFolderFocus

    var id: String { path }

    static func isHiddenComponent(_ name: String) -> Bool {
        name.utf8.first == 0x2E
    }

    private static let sensitiveFileExtensions: Set<String> = [
        "kdbx", "kdb", "2fas", "1pux", "p12", "pfx", "pem", "key", "sealed",
        "p8", "mobileprovision", "keystore", "jks"
    ]

    private static let sensitiveFilePrefixes = [
        ".env", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"
    ]

    private static let sensitiveFileSubstrings = [
        "keesz", "keepass", "1password", "bitwarden", "keychain", "totp", ".secrets."
    ]

    static func isSensitiveFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "accounts.json" { return true }
        if sensitiveFilePrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        if sensitiveFileSubstrings.contains(where: { lower.contains($0) }) { return true }
        if let dot = lower.lastIndex(of: ".") {
            let ext = String(lower[lower.index(after: dot)...])
            if sensitiveFileExtensions.contains(ext) { return true }
        }
        return false
    }

    static func hasObsidianMarker(at vaultRoot: URL) -> Bool {
        let rawRoot = vaultRoot.path(percentEncoded: false)
        guard vaultRoot.isFileURL, !rawRoot.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: vaultRoot.appending(path: ".obsidian").path)
    }

    private static func isSymbolicLink(atPath path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        var end = path.endIndex
        while end > path.startIndex, path[path.index(before: end)] == "/" {
            let prev = path.index(before: end)
            if prev == path.startIndex { break }
            end = prev
        }
        return String(path[..<end])
    }

    static func allowsDirectVaultRoot(_ vaultRoot: URL) -> Bool {
        guard vaultRoot.isFileURL else { return false }
        let rawRoot = vaultRoot.path(percentEncoded: false)
        guard !rawRoot.isEmpty,
              !rawRoot.contains("\0"),
              !rawRoot.contains("\\")
        else { return false }
        let rawRootParts = rawRoot.split(separator: "/")
        guard !rawRootParts.contains(where: { $0 == "." || $0 == ".." }) else { return false }
        let stdRoot = trimTrailingSlashes(vaultRoot.standardizedFileURL.path(percentEncoded: false))
        let resolvedRoot = trimTrailingSlashes(
            vaultRoot.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        )
        guard stdRoot != "/",
              stdRoot == resolvedRoot,
              !isSymbolicLink(atPath: stdRoot),
              !DictationVocabularyExtractor.isSensitiveTextOrPath(stdRoot)
        else { return false }
        let name = URL(filePath: stdRoot).lastPathComponent
        return !isHiddenComponent(name)
            && !isSensitiveFileName(name)
            && !DictationVocabularyExtractor.isIgnoredVocabularyDirectoryName(name)
    }

    static func allowsDirectVaultMarkdown(_ url: URL, in vaultRoot: URL) -> Bool {
        guard url.isFileURL, vaultRoot.isFileURL else { return false }
        let rawRoot = vaultRoot.path(percentEncoded: false)
        let rawPath = url.path(percentEncoded: false)
        guard !rawRoot.isEmpty, !rawPath.isEmpty,
              !rawRoot.contains("\0"), !rawPath.contains("\0"),
              !rawRoot.contains("\\"), !rawPath.contains("\\")
        else { return false }
        let rawRootParts = rawRoot.split(separator: "/")
        let rawPathParts = rawPath.split(separator: "/")
        guard !rawRootParts.contains(where: { $0 == "." || $0 == ".." }),
              !rawPathParts.contains(where: { $0 == "." || $0 == ".." })
        else { return false }

        let stdRoot = trimTrailingSlashes(vaultRoot.standardizedFileURL.path(percentEncoded: false))
        let resolvedRoot = trimTrailingSlashes(
            vaultRoot.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        )
        let stdPath = trimTrailingSlashes(url.standardizedFileURL.path(percentEncoded: false))
        let resolvedPath = trimTrailingSlashes(
            url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        )
        guard stdRoot != "/",
              stdRoot == resolvedRoot,
              stdPath == resolvedPath,
              stdPath.hasPrefix(stdRoot + "/"),
              !isSymbolicLink(atPath: stdRoot),
              !isSymbolicLink(atPath: stdPath),
              !DictationVocabularyExtractor.isSensitiveTextOrPath(stdPath)
        else { return false }

        let relative = stdPath.dropFirst(stdRoot.count + 1).split(separator: "/")
        guard !relative.isEmpty else { return false }
        var currentPath = stdRoot
        for (idx, segment) in relative.enumerated() {
            let name = String(segment)
            if isHiddenComponent(name) || isSensitiveFileName(name) { return false }
            if idx < relative.count - 1,
               DictationVocabularyExtractor.isIgnoredVocabularyDirectoryName(name)
            {
                return false
            }
            currentPath += "/" + name
            if isSymbolicLink(atPath: currentPath) { return false }
        }
        return true
    }

    static func mirror(in workspace: URL) -> URL {
        workspace.appending(path: "AIOS — 3. Resources/Vault", directoryHint: .isDirectory)
    }

    /// Call for both the requested and resolved URL before opening a Markdown source.
    static func allowsMarkdown(_ url: URL, in workspace: URL, includeMirror: Bool) -> Bool {
        let root = workspace.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path == root || path.hasPrefix(root + "/"),
              !DictationVocabularyExtractor.isSensitiveTextOrPath(path) else { return false }
        let relative = path.dropFirst(root.count).split(separator: "/")
        guard !relative.contains(where: { DictationVocabularyExtractor.isIgnoredVocabularyDirectoryName(String($0)) })
        else { return false }
        let mirrorPath = mirror(in: workspace).standardizedFileURL.path.lowercased()
        let lower = path.lowercased()
        return includeMirror || (lower != mirrorPath && !lower.hasPrefix(mirrorPath + "/"))
    }

    static func abbreviate(
        _ rawPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let home = homeDirectory.standardizedFileURL.path
        let clean = expand(rawPath, homeDirectory: homeDirectory).standardizedFileURL.path
        if clean == home { return "~" }
        if clean.hasPrefix(home + "/") {
            return "~" + clean.dropFirst(home.count)
        }
        return clean
    }

    static func normalizePaths(
        _ rawPaths: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        var seen = Set<String>()
        return rawPaths.compactMap { raw in
            let abbr = abbreviate(raw, homeDirectory: homeDirectory)
            guard !abbr.isEmpty, seen.insert(abbr).inserted else { return nil }
            return abbr
        }
    }

    static func expand(
        _ storedPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        guard storedPath.hasPrefix("~") else {
            return URL(filePath: storedPath, directoryHint: .isDirectory).standardizedFileURL
        }
        let rest = String(storedPath.dropFirst().drop(while: { $0 == "/" }))
        if rest.isEmpty { return homeDirectory.standardizedFileURL }
        return homeDirectory.appending(path: rest, directoryHint: .isDirectory).standardizedFileURL
    }

    static func normalized(
        _ scopes: [DictationWordRepoFolderScope],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [DictationWordRepoFolderScope] {
        var seen: [String: Int] = [:]
        var result: [DictationWordRepoFolderScope] = []
        for scope in scopes {
            let abbr = abbreviate(scope.path, homeDirectory: homeDirectory)
            guard !abbr.isEmpty else { continue }
            if let existingIdx = seen[abbr] {
                if scope.mode == .focus {
                    result[existingIdx].mode = .focus
                }
            } else {
                seen[abbr] = result.count
                result.append(DictationWordRepoFolderScope(path: abbr, mode: scope.mode))
            }
        }
        return result
    }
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
    var isFocused: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, canonical, sources, aliases, seenCount, confirmationCount, editLearnCount, appBundleIDs, lastSeenAt, isFocused
    }

    init(
        id: String,
        canonical: String,
        sources: Set<DictationWordSource>,
        aliases: [String],
        seenCount: Int,
        confirmationCount: Int,
        editLearnCount: Int,
        appBundleIDs: [String],
        lastSeenAt: Date,
        isFocused: Bool = false
    ) {
        self.id = id
        self.canonical = canonical
        self.sources = sources
        self.aliases = aliases
        self.seenCount = seenCount
        self.confirmationCount = confirmationCount
        self.editLearnCount = editLearnCount
        self.appBundleIDs = appBundleIDs
        self.lastSeenAt = lastSeenAt
        self.isFocused = isFocused
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        canonical = try container.decode(String.self, forKey: .canonical)
        sources = try container.decode(Set<DictationWordSource>.self, forKey: .sources)
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        seenCount = try container.decode(Int.self, forKey: .seenCount)
        confirmationCount = try container.decode(Int.self, forKey: .confirmationCount)
        editLearnCount = try container.decode(Int.self, forKey: .editLearnCount)
        appBundleIDs = try container.decodeIfPresent([String].self, forKey: .appBundleIDs) ?? []
        lastSeenAt = try container.decode(Date.self, forKey: .lastSeenAt)
        isFocused = try container.decodeIfPresent(Bool.self, forKey: .isFocused) ?? false
    }

    func relevanceScore(activeBundleID: String?, now: Date = Date()) -> Double {
        let sourceWeight = sources.map { source -> Double in
            switch source {
            case .learned: return 4.5
            case .screen: return 3.4
            case .markdown: return 2.4
            case .history, .note: return 2.2
            case .app: return 1.8
            case .chat: return 1.6
            case .folder: return 1.5
            case .file: return 1.1
            }
        }.max() ?? 1.0

        let focusBoost = isFocused ? 4.0 : 0.0
        let affinityBoost = (activeBundleID.map { appBundleIDs.contains($0) } ?? false) ? 3.5 : 0.0
        let confirmBoost = min(5.0, Double(confirmationCount) * 0.8 + Double(editLearnCount) * 1.6)
        let frequencyBoost = log2(1.0 + Double(max(1, seenCount))) * 0.9
        let ageDays = max(0.0, now.timeIntervalSince(lastSeenAt) / 86_400.0)
        let recency = 1.0 / (1.0 + ageDays / 14.0)
        return (sourceWeight + focusBoost + affinityBoost + confirmBoost + frequencyBoost) * recency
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
        ".env", ".pem", ".p12", ".pfx", ".p8", ".mobileprovision", ".keystore", ".jks",
        "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", "totp", "recovery key",
        "master password", "private key", "secret key", "api_key", "apikey",
        "passcode", "credential"
    ]

    private static let ignoredExtensions: Set<String> = [
        "app", "pdf", "png", "jpg", "jpeg", "webp", "heic", "gif", "svg",
        "mp3", "mp4", "mov", "m4a", "wav", "zip", "tar", "gz", "dmg", "pkg",
        "txt", "md", "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv",
        "json", "yaml", "yml", "xml", "plist", "html", "css", "js", "ts", "jsx",
        "tsx", "py", "swift", "rs", "go", "java", "kt", "c", "cpp", "h", "hpp",
        "sh", "zsh", "sql", "sqlite", "sqlite3", "log", "tmp", "ds_store",
        "frag", "initfrag", "m3u8", "part", "crdownload", "download", "bak", "swp",
        "localized", "xcodeproj", "xcworkspace", "framework", "bundle", "plugin",
        "kext", "appex", "xpc", "photoslibrary", "sdr", "epub", "azw3", "mobi"
    ]

    private static let noisyChunkExtensions: Set<String> = [
        "frag", "initfrag", "m3u8", "part", "crdownload", "download", "tmp", "swp", "ds_store"
    ]

    private static let ignoredVocabularyDirs: Set<String> = [
        "node_modules", ".git", ".build", "build", "dist", "target", "DerivedData", "Pods",
        ".next", ".venv", "__pycache__", "site-packages", "AudioRecordings", "Caches",
        "Cache", "Logs", "CrashReporter", "Trash", ".Trash", "CoreSimulator"
    ]

    private static let uppercaseStopWords: Set<String> = [
        "ABOUT", "ACCEPT", "ACROSS", "ACTUALLY", "ADD", "ADMIT", "AFTER", "AGAIN", "ALL", "ALLOW",
        "ALMOST", "ALONE", "ALONG", "ALREADY", "ALSO", "ALWAYS", "AMONG", "AND", "ANOTHER", "ANY",
        "ARE", "AROUND", "ASK", "AWAY", "BACK", "BAD", "BECAUSE", "BEEN", "BEFORE", "BEING",
        "BELOW", "BEST", "BETWEEN", "BIG", "BOTH", "BOX", "BUT", "BUY", "CALL", "CAME", "CAN",
        "COPY", "COULD", "CUT", "DATA", "DAY", "DESCRIPTION", "DID", "DOES", "DONE", "DOWN",
        "DURING", "EACH", "EARLY", "EDIT", "ELSE", "END", "EVEN", "EVER", "EVERY", "EXIT",
        "FAIL", "FALSE", "FAR", "FEW", "FILE", "FIND", "FIRST", "FIXED", "FOR", "FREE", "FROM",
        "FULL", "GET", "GIVEN", "GOD", "GOING", "GOOD", "GOT", "GREAT", "HAD", "HAS", "HAVE",
        "HELP", "HER", "HERE", "HIGH", "HIM", "HIS", "HOME", "HOT", "HOW", "INFO", "INTO", "ITEM",
        "ITS", "JOB", "JUST", "KEEP", "KNOW", "LARGE", "LAST", "LATER", "LEFT", "LESS", "LET",
        "LIKE", "LINE", "LIST", "LONG", "LOOK", "LOT", "LOW", "MADE", "MAIN", "MAKE", "MAN",
        "MANY", "MAY", "MEN", "MODE", "MORE", "MOST", "MUCH", "MUST", "NAME", "NEAR", "NEED",
        "NEVER", "NEW", "NEXT", "NON", "NONE", "NOR", "NOT", "NOTE", "NOTES", "NOW", "NULL",
        "OFF", "OFTEN", "OLD", "ONCE", "ONE", "ONLY", "OPEN", "ORDER", "OTHER", "OUR", "OUT",
        "OVER", "OWN", "PAGE", "PART", "PASS", "PAST", "PASTE", "PAY", "PLACE", "PLAN", "PLEASE",
        "POINT", "PUT", "QUIT", "READ", "REAL", "RED", "REDO", "RIGHT", "ROW", "RUN", "SAID",
        "SAME", "SAVE", "SAW", "SAY", "SEE", "SEEN", "SEND", "SET", "SHALL", "SHE", "SHOULD",
        "SHOW", "SINCE", "SIT", "SIX", "SMALL", "SOME", "SOON", "STEP", "STILL", "STOP", "SUCH",
        "SURE", "TAKE", "TASK", "TELL", "TEN", "TEST", "TEXT", "THAN", "THAT", "THE", "THEIR",
        "THEM", "THEN", "THERE", "THESE", "THEY", "THING", "THINK", "THIS", "THOSE", "THOUGH",
        "THREE", "THROUGH", "TIME", "TODAY", "TODO", "TOO", "TOP", "TRUE", "TRY", "TURN", "TWO",
        "TYPE", "UNDER", "UNDO", "UNTIL", "UPON", "USE", "USED", "USER", "USING", "VERY", "VIA",
        "VIEW", "VOID", "WAIT", "WANT", "WARN", "WAS", "WAY", "WELL", "WERE", "WHAT", "WHEN",
        "WHERE", "WHICH", "WHILE", "WHO", "WHY", "WILL", "WIN", "WITH", "WORD", "WORDS", "WORK",
        "WOULD", "YEAR", "YES", "YET", "YOU", "YOUR"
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
        "morning", "move", "moving", "much", "nah", "name", "names", "nearly", "never", "new", "next",
        "night", "none", "nope", "notes", "nothing", "now", "number", "numbers", "often", "ok", "okay", "only",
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
        "such", "sum", "summary", "support", "sure", "system", "table", "tabs", "take", "taking", "test", "text",
        "thanks", "their", "theirs", "there", "these", "thing", "things", "think", "third", "those",
        "though", "thought", "three", "through", "time", "title", "today", "together", "tomorrow",
        "tonight", "total", "trying", "under", "untitled", "until", "update", "updated", "using",
        "usually", "value", "values", "version", "video", "view", "voice", "waiting", "want",
        "wanted", "week", "weeks", "welcome", "where", "whether", "which", "while", "window",
        "windows", "within", "without", "word", "words", "work", "working", "works", "world",
        "would", "write", "wrong", "yeah", "year", "years", "yep", "yes", "yesterday", "monday", "tuesday", "wednesday",
        "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april",
        "june", "july", "august", "september", "october", "november", "december"
    ]

    private static let windowSymbolRegex = try? NSRegularExpression(
        pattern: #"\b(?:[A-Za-z0-9_]+\.[a-z]{1,6}|[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*|[A-Z]{2,}[0-9]*)\b"#
    )

    private static let identifierRegex = try? NSRegularExpression(
        pattern: #"\b(?:[A-Za-z][A-Za-z0-9]*_[A-Za-z0-9_]+|[A-Za-z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)+|"#
            + #"[A-Za-z]{2,}[0-9]+(?:\.[0-9]+)+|[A-Z][0-9]+[A-Z][A-Za-z0-9]*|"#
            + #"[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*|[A-Z]{2,}[0-9]*|[A-Za-z0-9_]+\.[A-Za-z]{1,6})\b"#
    )

    private static let capitalizedWordRegex = try? NSRegularExpression(
        pattern: #"\b[A-Z][a-zA-Z0-9]{2,31}\b"#
    )

    private static let properPhraseRegex = try? NSRegularExpression(
        pattern: #"\b([A-Z][a-zA-Z0-9]{1,20}(?:\s+[A-Z][a-zA-Z0-9]{1,20}){1,2})\b"#
    )

    static func isStopWord(_ lower: String) -> Bool {
        stopWords.contains(lower)
    }

    static func stripControlCharacters(_ text: String, preserveNewlinesAndTabs: Bool = true) -> String {
        let hasDisallowed = text.unicodeScalars.contains { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return false }
            if preserveNewlinesAndTabs, scalar == "\n" || scalar == "\r" || scalar == "\t" {
                return false
            }
            return true
        }
        guard hasDisallowed else { return text }
        let filtered = text.unicodeScalars.filter { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return true }
            return preserveNewlinesAndTabs && (scalar == "\n" || scalar == "\r" || scalar == "\t")
        }
        return String(String.UnicodeScalarView(filtered))
    }

    static func sanitizeTerm(_ raw: String) -> String {
        stripControlCharacters(raw, preserveNewlinesAndTabs: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isIgnoredVocabularyDirectoryName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix(".") else { return true }
        let lower = name.lowercased()
        if lower.contains("keesz") ||
            lower.contains("keepass") ||
            lower.contains("1password") ||
            lower.contains("bitwarden") ||
            lower.contains("keychain") ||
            lower.contains("totp") ||
            lower.contains(".secrets.") {
            return true
        }
        return ignoredVocabularyDirs.contains(name)
    }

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
    static func extractScreenContextTerms(
        from text: String,
        maxTerms: Int = 28,
        isCommonEnglishWord: (@Sendable (String) -> Bool)? = nil
    ) -> [String] {
        extractTerms(from: text, includePhrases: true, maxTerms: maxTerms, isCommonEnglishWord: isCommonEnglishWord)
    }

    /// Extracts distinctive domain vocabulary from notes, history, or chats without English stopwords.
    static func extractDistinctiveTerms(
        from text: String,
        maxTerms: Int = 48,
        isCommonEnglishWord: (@Sendable (String) -> Bool)? = nil
    ) -> [String] {
        extractTerms(from: text, includePhrases: false, maxTerms: maxTerms, isCommonEnglishWord: isCommonEnglishWord)
    }

    private static let wikiLinkRegex = try? NSRegularExpression(pattern: #"\[\[([^\[\]]+)\]\]"#)
    private static let fencedCodeRegex = try? NSRegularExpression(
        pattern: #"```[\s\S]*?```"#, options: []
    )
    private static let urlRegex = try? NSRegularExpression(pattern: #"https?://\S+"#, options: [.caseInsensitive])
    private static let markdownHeadingRegex = try? NSRegularExpression(
        pattern: #"(?m)^#{1,4}\s+(.+)$"#
    )

    /// Extracts wikilinks, headings, aliases, and domain terms from Obsidian/Markdown notes while skipping secrets.
    static func extractMarkdownTerms(
        from content: String,
        maxTerms: Int = 40,
        isCommonEnglishWord: (@Sendable (String) -> Bool)? = nil
    ) -> [String] {
        guard !content.isEmpty, maxTerms > 0 else { return [] }

        var results: [String] = []
        var seen = Set<String>()

        func appendTerm(_ raw: String) {
            let clean = raw.trimmingCharacters(in: trimCharset)
            let key = clean.lowercased()
            guard clean.count >= 2, clean.count <= 42,
                  results.count < maxTerms,
                  clean.rangeOfCharacter(from: .letters) != nil,
                  !isSensitiveTextOrPath(clean),
                  !looksLikeSecretValue(clean)
            else { return }
            let words = clean.split(whereSeparator: \.isWhitespace)
            if words.count > 1 {
                guard words.count <= 3,
                      words.allSatisfy({ !looksLikeNoiseOrHashToken(String($0)) }),
                      words.contains(where: { !isGenericEnglishTerm(String($0), isCommonEnglishWord: isCommonEnglishWord) })
                else { return }
            } else {
                guard !looksLikeNoiseOrHashToken(clean),
                      !isGenericEnglishTerm(clean, isCommonEnglishWord: isCommonEnglishWord)
                else { return }
            }
            guard seen.insert(key).inserted else { return }
            results.append(clean)
        }

        // Strip optional YAML frontmatter (harvesting safe aliases/tags) and drop sensitive body lines.
        var bodyLines: [String] = []
        let allLines = content.components(separatedBy: .newlines)
        var startBodyIndex = 0
        if content.hasPrefix("---\n") || content.hasPrefix("---\r\n"),
           let endIdx = allLines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        {
            var inAliasOrTagList = false
            for line in allLines[1..<endIdx] {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let lower = trimmed.lowercased()
                if isSensitiveTextOrPath(lower) || looksLikeSecretValue(trimmed) {
                    inAliasOrTagList = false
                    continue
                }
                if lower.hasPrefix("aliases:") || lower.hasPrefix("tags:") {
                    inAliasOrTagList = true
                    let remainder = trimmed.drop { $0 != ":" }.dropFirst()
                        .trimmingCharacters(in: CharacterSet(charactersIn: " []\"'"))
                    for part in remainder.split(separator: ",") {
                        appendTerm(String(part))
                    }
                } else if inAliasOrTagList && trimmed.hasPrefix("- ") {
                    appendTerm(String(trimmed.dropFirst(2)))
                } else if trimmed.contains(":") {
                    inAliasOrTagList = false
                }
            }
            startBodyIndex = endIdx + 1
        }
        for line in allLines[startBodyIndex...] where !isSensitiveTextOrPath(line) {
            bodyLines.append(line)
        }
        let body = bodyLines.joined(separator: "\n")

        // Strip fenced code blocks and URLs to avoid noisy code syntax or tokens.
        var cleaned = body
        if let fencedCodeRegex {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = fencedCodeRegex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
        }
        if let urlRegex {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = urlRegex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
        }

        let nsCleaned = cleaned as NSString
        if let wikiLinkRegex {
            let matches = wikiLinkRegex.matches(in: cleaned, range: NSRange(location: 0, length: nsCleaned.length))
            for match in matches where results.count < maxTerms {
                let inner = nsCleaned.substring(with: match.range(at: 1))
                for pipePart in inner.split(separator: "|") {
                    let target = String(pipePart.split(separator: "#").first ?? pipePart)
                    let words = target.split(whereSeparator: \.isWhitespace)
                    if words.count >= 2 && words.count <= 3 {
                        let hasDistinctive = words.contains {
                            !isGenericEnglishTerm(String($0), isCommonEnglishWord: isCommonEnglishWord)
                        }
                        if hasDistinctive {
                            appendTerm(words.joined(separator: " "))
                        }
                    }
                    for word in words {
                        appendTerm(String(word))
                    }
                }
            }
        }

        if let markdownHeadingRegex {
            let matches = markdownHeadingRegex.matches(in: cleaned, range: NSRange(location: 0, length: nsCleaned.length))
            for match in matches where results.count < maxTerms {
                let heading = nsCleaned.substring(with: match.range(at: 1))
                let headingWords = heading.split(whereSeparator: \.isWhitespace)
                if headingWords.count >= 2 && headingWords.count <= 3,
                   headingWords.allSatisfy({ $0.first?.isUppercase == true }) {
                    appendTerm(headingWords.joined(separator: " "))
                }
                for term in extractScreenContextTerms(
                    from: heading, maxTerms: 6, isCommonEnglishWord: isCommonEnglishWord
                ) {
                    appendTerm(term)
                }
            }
        }

        let remaining = maxTerms - results.count
        if remaining > 0 {
            for term in extractDistinctiveTerms(
                from: cleaned, maxTerms: remaining, isCommonEnglishWord: isCommonEnglishWord
            ) {
                appendTerm(term)
            }
        }

        return results
    }

    /// Rejects hex hashes, YouTube-style random IDs, bracket/route tokens, and digit-heavy filenames.
    static func looksLikeNoiseOrHashToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: trimCharset)
        guard trimmed.count >= 2, let first = trimmed.first, first.isLetter else { return true }
        let noisyPunct = CharacterSet(charactersIn: "()[]{}@$=+~`#%^&*<>\\|/\"'")
        guard trimmed.rangeOfCharacter(from: noisyPunct) == nil else { return true }
        guard !trimmed.hasPrefix("."), !trimmed.hasSuffix("."), !trimmed.contains("..") else { return true }
        let dotCount = trimmed.filter { $0 == "." }.count
        guard dotCount <= 2 else { return true }
        guard trimmed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
            return true
        }

        let digits = trimmed.filter(\.isNumber).count
        let letters = trimmed.filter(\.isLetter)
        guard letters.count >= 2, digits <= 2, digits < letters.count else { return true }
        if trimmed.count >= 4, digits > 0, trimmed.allSatisfy(\.isHexDigit) { return true }
        if trimmed.count >= 6, trimmed.allSatisfy(\.isHexDigit) { return true }

        if digits > 0 {
            var lowerToUpperCount = 0
            var prevChar: Character?
            for ch in trimmed {
                if let prev = prevChar, prev.isLowercase, ch.isUppercase {
                    lowerToUpperCount += 1
                }
                prevChar = ch
            }
            let lastLetterIndex = trimmed.lastIndex(where: \.isLetter)
            let nonTrailingDigits = lastLetterIndex.map { lastIdx in
                trimmed[..<lastIdx].filter(\.isNumber).count
            } ?? 0
            if lowerToUpperCount >= 2 { return true }
            if nonTrailingDigits >= 2,
               letters.contains(where: \.isUppercase),
               letters.contains(where: \.isLowercase)
            {
                return true
            }
        }

        let vowels = letters.filter { "aeiouyAEIOUY".contains($0) }.count
        if letters.count >= 6 && vowels == 0 { return true }
        if letters.count >= 9 && Double(vowels) / Double(letters.count) < 0.15 { return true }
        return false
    }

    static func isGenericEnglishTerm(
        _ token: String,
        isCommonEnglishWord: (@Sendable (String) -> Bool)?
    ) -> Bool {
        let lower = token.lowercased()
        if stopWords.contains(lower) { return true }

        let isAllCaps = token.count >= 2
            && !token.contains(where: \.isLowercase)
            && token.contains(where: \.isUppercase)
            && token.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "-" || $0 == "_" }
        if isAllCaps {
            if uppercaseStopWords.contains(token.uppercased()) { return true }
            if token.count >= 4 {
                return isCommonEnglishWord?(lower) ?? false
            }
            return false
        }

        let hasInteriorUpper = token.contains(where: \.isLowercase)
            && token.dropFirst().contains(where: \.isUppercase)
        if hasInteriorUpper { return false }

        return isCommonEnglishWord?(lower) ?? false
    }

    /// Distills clean project/topic words from a Mac folder name or file name.
    static func extractFilenameTerms(
        from fileName: String,
        isDirectory: Bool = false,
        isCommonEnglishWord: (@Sendable (String) -> Bool)? = nil
    ) -> [String] {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("."),
              !trimmed.hasPrefix("$"),
              !isSensitiveTextOrPath(trimmed),
              !looksLikeSecretValue(trimmed)
        else { return [] }

        let stem: String = {
            guard !isDirectory, let dot = trimmed.lastIndex(of: "."), dot > trimmed.startIndex else {
                if isDirectory, let dot = trimmed.lastIndex(of: "."), dot > trimmed.startIndex {
                    let ext = String(trimmed[trimmed.index(after: dot)...]).lowercased()
                    return ignoredExtensions.contains(ext) ? String(trimmed[..<dot]) : trimmed
                }
                return trimmed
            }
            let ext = String(trimmed[trimmed.index(after: dot)...]).lowercased()
            if noisyChunkExtensions.contains(ext) { return "" }
            if ignoredExtensions.contains(ext) || (ext.count <= 5 && ext.allSatisfy(\.isLetter)) {
                return String(trimmed[..<dot])
            }
            return trimmed
        }()
        guard !stem.isEmpty, stem.count <= 80 else { return [] }

        var results: [String] = []
        var seen = Set<String>()
        func appendIfValid(_ raw: String) {
            let clean = raw.trimmingCharacters(in: trimCharset)
            let key = clean.lowercased()
            guard clean.count >= 3, clean.count <= 36,
                  !looksLikeNoiseOrHashToken(clean),
                  !isGenericEnglishTerm(clean, isCommonEnglishWord: isCommonEnglishWord),
                  !isSensitiveTextOrPath(clean),
                  !looksLikeSecretValue(clean),
                  seen.insert(key).inserted
            else { return }
            results.append(clean)
        }

        if !stem.contains(" ") {
            appendIfValid(stem)
        }

        let parts = stem.split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" || $0 == "." })
        var cleanWords: [String] = []
        for rawPart in parts {
            let str = String(rawPart).trimmingCharacters(in: trimCharset)
            guard !str.isEmpty else { continue }
            cleanWords.append(str)
            if str.rangeOfCharacter(from: .uppercaseLetters) != nil
                || (str.count >= 3 && !isGenericEnglishTerm(str, isCommonEnglishWord: isCommonEnglishWord))
            {
                appendIfValid(str)
            }
        }

        // Preserve short 2-3 word capitalized folder/project titles containing at least one distinctive term.
        if isDirectory, stem.contains(" "), (2...3).contains(cleanWords.count) {
            let joined = cleanWords.joined(separator: " ")
            if joined.count <= 36,
               cleanWords.allSatisfy({ $0.count >= 2 && $0.allSatisfy({ $0.isLetter || $0.isNumber }) }),
               cleanWords.contains(where: { !$0.isEmpty && $0.first?.isUppercase == true }),
               cleanWords.contains(where: { !isGenericEnglishTerm($0, isCommonEnglishWord: isCommonEnglishWord) }),
               !isSensitiveTextOrPath(joined),
               seen.insert(joined.lowercased()).inserted
            {
                results.append(joined)
            }
        }
        return results
    }

    private static func extractTerms(
        from text: String,
        includePhrases: Bool,
        maxTerms: Int,
        isCommonEnglishWord: (@Sendable (String) -> Bool)? = nil
    ) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxTerms > 0 else { return [] }

        let bounded = trimmed.count > 12_000 ? String(trimmed.prefix(12_000)) : trimmed
        let ns = bounded as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        var out: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ candidate: String, allowCommon: Bool = false) -> Bool {
            let clean = candidate.trimmingCharacters(in: trimCharset)
            let key = clean.lowercased()
            guard clean.count >= 2, clean.count <= 48,
                  clean.rangeOfCharacter(from: .letters) != nil,
                  !stopWords.contains(key),
                  !isSensitiveTextOrPath(clean),
                  !looksLikeSecretValue(clean)
            else { return out.count < maxTerms }
            if !allowCommon, !clean.contains(" "),
               isGenericEnglishTerm(clean, isCommonEnglishWord: isCommonEnglishWord)
            {
                return out.count < maxTerms
            }
            guard seen.insert(key).inserted else { return out.count < maxTerms }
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
                let parts = phrase.split(separator: " ").map { String($0) }
                if parts.allSatisfy({ isGenericEnglishTerm($0, isCommonEnglishWord: isCommonEnglishWord) }) {
                    continue
                }
                if !appendCandidate(phrase, allowCommon: true) { return out }
            }
        }

        // Priority 3: Capitalized proper nouns / brand names (skipping sentence-opening common words).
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
        guard original.count <= 4_000, edited.count <= 4_000 else { return [] }
        let origWords = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let newWords = edited.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !origWords.isEmpty, !newWords.isEmpty,
              origWords.count <= 250, newWords.count <= 250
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

    private static let leadingListPrefixRegex = try? NSRegularExpression(
        pattern: #"^\d+[.)]"#,
        options: []
    )

    static func isPlausibleLearnedCorrection(
        original: String,
        corrected: String,
        allowSpacesInOrig: Bool = false,
        allowSpacesInCorr: Bool = false
    ) -> Bool {
        validatedPair(
            original: original,
            corrected: corrected,
            allowSpacesInOrig: allowSpacesInOrig || original.contains(" "),
            allowSpacesInCorr: allowSpacesInCorr || corrected.contains(" ")
        ) != nil
    }

    static func introducesDisallowedPunctuation(original: String, edited: String) -> Bool {
        if let leadingListPrefixRegex {
            let range = NSRange(edited.startIndex..<edited.endIndex, in: edited)
            if leadingListPrefixRegex.firstMatch(in: edited, options: [], range: range) != nil {
                return true
            }
        }
        let origHasDigits = original.contains(where: \.isNumber)
        if !origHasDigits && edited.contains(where: \.isNumber) {
            return true
        }
        if !original.contains("...") && !original.contains("…")
            && (edited.contains("...") || edited.contains("…"))
        {
            return true
        }
        for sep in [".", "/", "\\", ";", ":"] {
            if !original.contains(sep) && edited.contains(sep) {
                return true
            }
        }
        if edited.hasSuffix("-") && !original.hasSuffix("-") {
            return true
        }
        return false
    }

    private static let contractionHosts: Set<String> = [
        "he", "she", "it", "that", "there", "here", "what", "when", "where", "who", "how", "why",
        "let", "someone", "anyone", "everyone", "nobody", "something", "nothing", "everything"
    ]

    /// Returns the bare proper-noun stem for a possessive like `"Quentin's"` / `"Qwen’s"`, or `nil`.
    static func possessiveStem(_ word: String) -> String? {
        guard word.hasSuffix("'s") || word.hasSuffix("’s") else { return nil }
        let stem = String(word.dropLast(2))
        guard stem.count >= 2,
              stem.first?.isUppercase == true,
              !stem.contains(" "),
              !stem.contains("'"),
              !stem.contains("’"),
              !contractionHosts.contains(stem.lowercased()),
              stem.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" })
        else { return nil }
        return stem
    }

    /// `optional_data_string_conversion`-clean helper for `DictationDictionaryStore` + extractors.
    private static func validatedPair(
        original: String,
        corrected: String,
        allowSpacesInOrig: Bool = false,
        allowSpacesInCorr: Bool = false
    ) -> LearnedWordCandidate? {
        var oWord = stripControlCharacters(original, preserveNewlinesAndTabs: false)
            .trimmingCharacters(in: trimCharset)
        var nWord = stripControlCharacters(corrected, preserveNewlinesAndTabs: false)
            .trimmingCharacters(in: trimCharset)
        // Learn bare proper nouns when both sides carry possessive `'s`/`’s` (`"Quentin's"` -> `"Qwen's"`).
        if let oStem = possessiveStem(oWord), let nStem = possessiveStem(nWord) {
            oWord = oStem
            nWord = nStem
        }
        guard oWord != nWord,
              oWord.rangeOfCharacter(from: .letters) != nil,
              nWord.rangeOfCharacter(from: .letters) != nil,
              !introducesDisallowedPunctuation(original: oWord, edited: nWord),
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

        if oCompact == nCompact {
            return LearnedWordCandidate(original: oWord, corrected: nWord)
        }

        // Never auto-rewrite common stop-words into unrelated words on a single observation.
        if !allowSpacesInOrig && !allowSpacesInCorr,
           stopWords.contains(oCompact) || uppercaseStopWords.contains(oCompact.uppercased())
        {
            return nil
        }

        let minLen = min(oCompact.count, nCompact.count)
        let maxLen = max(oCompact.count, nCompact.count)
        guard maxLen <= minLen * 2,
              maxLen - minLen <= max(4, minLen / 3)
        else { return nil }

        let sameInitial = oCompact.first == nCompact.first
        let dist = editDistance(oCompact, nCompact)
        let isTransposition = minLen >= 4 && oCompact.sorted() == nCompact.sorted()
        if sameInitial {
            let maxSameInitialDist = minLen <= 4 ? 1 : max(2, minLen / 2)
            guard dist <= maxSameInitialDist || isTransposition else { return nil }
        } else {
            let maxDiffInitialDist = max(1, minLen / 3)
            guard minLen >= 4, dist <= maxDiffInitialDist || isTransposition else { return nil }
        }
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
