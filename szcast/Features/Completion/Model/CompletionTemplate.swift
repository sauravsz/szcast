import Foundation

/// Pure data record representing a snippet or URL template available to contextual completion.
struct CompletionSnippetRecord: Equatable, Sendable, Identifiable {
    enum ValidationError: Error, Equatable, Sendable {
        case missingKey
        case bothExpandAndURL
        case neitherExpandNorURL
        case emptyURL
        case unsafeURLScheme(String)
    }

    let id: String
    let key: String
    let label: String
    let expand: String?
    let url: String?
    let description: String?
    let source: CompletionSourceID
    let isBuiltIn: Bool
    let isStoredSnippet: Bool

    init(
        id: String,
        key: String,
        label: String,
        expand: String? = nil,
        url: String? = nil,
        description: String? = nil,
        source: CompletionSourceID = .manual,
        isBuiltIn: Bool = false,
        isStoredSnippet: Bool = false
    ) {
        self.id = id
        self.key = key
        self.label = label
        self.expand = expand
        self.url = url
        self.description = description
        self.source = source
        self.isBuiltIn = isBuiltIn
        self.isStoredSnippet = isStoredSnippet
    }

    var rawTemplate: String { expand ?? url ?? "" }

    var isURL: Bool { url != nil && expand == nil }

    private static let blockedURLSchemes: Set<String> = [
        "file",
        "javascript",
        "data",
        "vbscript"
    ]

    /// Validates key presence, exact `expand`/`url` XOR, and safe URL scheme.
    func validate() -> ValidationError? {
        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .missingKey
        }
        switch (expand, url) {
        case (.some, .some):
            return .bothExpandAndURL
        case (.none, .none):
            return .neitherExpandNorURL
        case (.some, .none):
            return nil
        case (.none, .some(let rawURL)):
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return .emptyURL
            }
            if !Self.isAllowedURLScheme(trimmed) {
                let scheme = URL(string: trimmed)?.scheme?.lowercased() ?? ""
                return .unsafeURLScheme(scheme)
            }
            return nil
        }
    }

    /// Requires a valid URL with a non-empty scheme outside the blocked executable/local schemes.
    static func isAllowedURLScheme(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let parsed = URL(string: trimmed),
            let scheme = parsed.scheme?.lowercased(),
            !scheme.isEmpty
        else { return false }
        return !blockedURLSchemes.contains(scheme)
    }

    /// Projects this record into a displayable completion row.
    func toCompletionItem() -> CompletionItem {
        if isURL {
            return CompletionItem(
                id: id,
                source: .url,
                kind: .url,
                key: key,
                label: label,
                expansion: nil,
                url: url,
                description: description,
                detail: rawTemplate
            )
        }
        return CompletionItem(
            id: id,
            source: source,
            kind: .text,
            key: key,
            label: label,
            expansion: expand,
            url: nil,
            description: description,
            detail: rawTemplate
        )
    }
}

/// Pure template engine for `{{...}}` variables, recursive snippet composition, and `$0` cursors.
enum CompletionTemplate {
    static let maxCompositionDepth = 10

    struct Context: Sendable {
        let now: Date
        let calendar: Calendar
        let locale: Locale
        let timeZone: TimeZone
        let clipboard: @Sendable () -> String?
        let makeUUID: @Sendable () -> String

        init(
            now: Date = Date(),
            calendar: Calendar = .current,
            locale: Locale = .current,
            timeZone: TimeZone = .current,
            clipboard: @escaping @Sendable () -> String? = { nil },
            makeUUID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
        ) {
            self.now = now
            self.calendar = calendar
            self.locale = locale
            self.timeZone = timeZone
            self.clipboard = clipboard
            self.makeUUID = makeUUID
        }
    }

    struct ExpansionResult: Equatable, Sendable {
        let text: String
        let cursorOffsetFromEnd: Int?
        let usedClipboard: Bool
        let unresolvedKeys: [String]
        let hitMaxDepth: Bool
    }

    static let builtInSnippets: [CompletionSnippetRecord] = [
        CompletionSnippetRecord(
            id: "starter:date",
            key: "date",
            label: "Date",
            expand: "{{date}}",
            description: "Current date (yyyy-MM-dd)",
            source: .manual,
            isBuiltIn: true
        ),
        CompletionSnippetRecord(
            id: "starter:now",
            key: "now",
            label: "Now",
            expand: "{{date}} {{time}}",
            description: "Current date and time",
            source: .manual,
            isBuiltIn: true
        ),
        CompletionSnippetRecord(
            id: "starter:uuid",
            key: "uuid",
            label: "UUID",
            expand: "{{uuid}}",
            description: "Random UUID v4",
            source: .manual,
            isBuiltIn: true
        ),
        CompletionSnippetRecord(
            id: "starter:paste",
            key: "paste",
            label: "Paste Clipboard",
            expand: "{{clipboard}}",
            description: "Current clipboard text",
            source: .manual,
            isBuiltIn: true
        ),
        CompletionSnippetRecord(
            id: "starter:shrug",
            key: "shrug",
            label: "Shrug",
            expand: #"¯\_(ツ)_/¯"#,
            description: "Insert shrug text",
            source: .manual,
            isBuiltIn: true
        )
    ]

    /// Merges overridable built-ins with user snippets in deterministic display and lookup order.
    static func mergedCatalog(
        userSnippets: [CompletionSnippetRecord]
    ) -> (ordered: [CompletionSnippetRecord], byKey: [String: CompletionSnippetRecord]) {
        var builtInSlots = builtInSnippets
        var builtInIndexByKey: [String: Int] = [:]
        for (index, record) in builtInSlots.enumerated() {
            builtInIndexByKey[normalizedKey(record.key)] = index
        }

        var extras: [CompletionSnippetRecord] = []
        for record in userSnippets {
            let normKey = normalizedKey(record.key)
            if let slotIndex = builtInIndexByKey[normKey] {
                builtInSlots[slotIndex] = record
            } else {
                extras.append(record)
            }
        }

        extras.sort { lhs, rhs in
            let labelOrder = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
            if labelOrder != .orderedSame {
                return labelOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        let ordered = builtInSlots + extras
        var byKey: [String: CompletionSnippetRecord] = [:]
        for record in ordered {
            let normKey = normalizedKey(record.key)
            if !normKey.isEmpty && byKey[normKey] == nil {
                byKey[normKey] = record
            }
        }
        return (ordered, byKey)
    }

    /// Returns true if `template` or any reachable snippet within `maxCompositionDepth` reads `{{clipboard}}`.
    static func referencesClipboard(
        _ template: String,
        snippets: [String: CompletionSnippetRecord],
        rootKey: String? = nil
    ) -> Bool {
        let initialVisited = rootKey.map { Set([normalizedKey($0)]) } ?? []
        return scanForClipboard(
            template,
            snippets: snippets,
            depth: 0,
            visited: initialVisited
        )
    }

    /// Expands built-in variables and nested snippet references, stripping only the first `$0` cursor marker.
    static func expand(
        _ template: String,
        snippets: [String: CompletionSnippetRecord] = [:],
        context: Context = .init(),
        rootKey: String? = nil
    ) -> ExpansionResult {
        var state = ExpansionState()
        let initialVisited = rootKey.map { Set([normalizedKey($0)]) } ?? []
        var expanded = ""
        expandRaw(
            template,
            snippets: snippets,
            context: context,
            depth: 0,
            visited: initialVisited,
            state: &state,
            output: &expanded
        )

        let cursorOffsetFromEnd = state.cursorIndex.map { expanded.count - $0 }

        return ExpansionResult(
            text: expanded,
            cursorOffsetFromEnd: cursorOffsetFromEnd,
            usedClipboard: state.usedClipboard,
            unresolvedKeys: state.unresolvedKeys,
            hitMaxDepth: state.hitMaxDepth
        )
    }

    /// Returns the trimmed URL when `snippetText` contains exactly one allowed URL with a `://` scheme.
    static func soleURLString(from snippetText: String) -> String? {
        let trimmed = snippetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.contains("://"),
            !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
            CompletionSnippetRecord.isAllowedURLScheme(trimmed)
        else { return nil }
        return trimmed
    }

    /// Projects enabled `StoredSnippet` records into completion records honoring folder policy and prefixes.
    static func bridgeStoredSnippets(
        _ records: [StoredSnippet],
        folders: [SnippetFolder] = []
    ) -> [CompletionSnippetRecord] {
        let foldersByPath = SnippetFolderPolicy.foldersByPath(from: folders)
        var bridged: [CompletionSnippetRecord] = []
        bridged.reserveCapacity(records.count)

        for record in records {
            guard SnippetFolderPolicy.isSnippetEffectivelyEnabled(
                record.snippet,
                foldersByPath: foldersByPath
            ) else { continue }

            let key = SnippetFolderPolicy.effectiveKeyword(
                for: record.snippet,
                foldersByPath: foldersByPath
            ) ?? normalizedSlug(from: record.snippet.name)

            if let urlString = soleURLString(from: record.snippet.text) {
                bridged.append(
                    CompletionSnippetRecord(
                        id: "stored:\(record.id)",
                        key: key,
                        label: record.snippet.name,
                        expand: nil,
                        url: urlString,
                        description: record.snippet.folder,
                        source: .url,
                        isBuiltIn: false,
                        isStoredSnippet: true
                    )
                )
            } else {
                bridged.append(
                    CompletionSnippetRecord(
                        id: "stored:\(record.id)",
                        key: key,
                        label: record.snippet.name,
                        expand: record.snippet.text,
                        url: nil,
                        description: record.snippet.folder,
                        source: .manual,
                        isBuiltIn: false,
                        isStoredSnippet: true
                    )
                )
            }
        }
        return bridged
    }

    // MARK: - Internal Scanning

    private struct ExpansionState {
        var usedClipboard = false
        var didReadClipboard = false
        var cachedClipboard: String?
        var unresolvedKeys: [String] = []
        var unresolvedSet: Set<String> = []
        var hitMaxDepth = false
        var cursorIndex: Int?

        mutating func readClipboard(from context: Context) -> String {
            usedClipboard = true
            if !didReadClipboard {
                didReadClipboard = true
                cachedClipboard = context.clipboard()
            }
            return cachedClipboard ?? ""
        }

        mutating func recordUnresolved(_ key: String) {
            if unresolvedSet.insert(key).inserted {
                unresolvedKeys.append(key)
            }
        }
    }

    private enum TokenStep {
        case literal(Substring)
        case token(raw: Substring, body: Substring)
    }

    private static func scanTokens(in source: String) -> [TokenStep] {
        var steps: [TokenStep] = []
        var position = source.startIndex

        while position < source.endIndex {
            guard let openRange = source[position...].range(of: "{{") else {
                steps.append(.literal(source[position...]))
                break
            }
            if position < openRange.lowerBound {
                steps.append(.literal(source[position..<openRange.lowerBound]))
            }
            guard let closeRange = source[openRange.upperBound...].range(of: "}}") else {
                steps.append(.literal(source[openRange.lowerBound...]))
                break
            }
            let raw = source[openRange.lowerBound..<closeRange.upperBound]
            let body = source[openRange.upperBound..<closeRange.lowerBound]
            steps.append(.token(raw: raw, body: body))
            position = closeRange.upperBound
        }

        return steps
    }

    private static func scanForClipboard(
        _ source: String,
        snippets: [String: CompletionSnippetRecord],
        depth: Int,
        visited: Set<String>
    ) -> Bool {
        for step in scanTokens(in: source) {
            guard case .token(_, let body) = step else { continue }
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if lower == "clipboard" {
                return true
            }
            if isBuiltInVariable(lower) {
                continue
            }
            guard depth < maxCompositionDepth,
                !visited.contains(lower),
                let record = snippets[lower]
            else { continue }
            if scanForClipboard(
                record.rawTemplate,
                snippets: snippets,
                depth: depth + 1,
                visited: visited.union([lower])
            ) {
                return true
            }
        }
        return false
    }

    private static func expandRaw(
        _ source: String,
        snippets: [String: CompletionSnippetRecord],
        context: Context,
        depth: Int,
        visited: Set<String>,
        state: inout ExpansionState,
        output: inout String
    ) {
        for step in scanTokens(in: source) {
            switch step {
            case .literal(let chunk):
                // Strip only the first template `$0`; expanded variables (e.g. clipboard) keep literal `$0`.
                if state.cursorIndex == nil, let markerRange = chunk.range(of: "$0") {
                    let prefix = chunk[..<markerRange.lowerBound]
                    let suffix = chunk[markerRange.upperBound...]
                    state.cursorIndex = output.count + prefix.count
                    output += prefix
                    output += suffix
                } else {
                    output += chunk
                }
            case .token(let raw, let body):
                let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    output += raw
                    continue
                }
                let lower = trimmed.lowercased()
                if lower == "date" {
                    output += formatDate(context.now, format: "yyyy-MM-dd", context: context)
                } else if lower.hasPrefix("date:") {
                    let formatStart = trimmed.index(trimmed.startIndex, offsetBy: 5)
                    let custom = trimmed[formatStart...].trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = custom.isEmpty ? "yyyy-MM-dd" : custom
                    output += formatDate(context.now, format: resolved, context: context)
                } else if lower == "time" {
                    output += formatDate(context.now, format: "HH:mm", context: context)
                } else if lower.hasPrefix("time:") {
                    let formatStart = trimmed.index(trimmed.startIndex, offsetBy: 5)
                    let custom = trimmed[formatStart...].trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = custom.isEmpty ? "HH:mm" : custom
                    output += formatDate(context.now, format: resolved, context: context)
                } else if lower == "clipboard" {
                    output += state.readClipboard(from: context)
                } else if lower == "uuid" {
                    output += context.makeUUID()
                } else if visited.contains(lower) {
                    output += raw
                } else if depth >= maxCompositionDepth {
                    state.hitMaxDepth = true
                    output += raw
                } else if let record = snippets[lower] {
                    expandRaw(
                        record.rawTemplate,
                        snippets: snippets,
                        context: context,
                        depth: depth + 1,
                        visited: visited.union([lower]),
                        state: &state,
                        output: &output
                    )
                } else {
                    state.recordUnresolved(trimmed)
                    output += raw
                }
            }
        }
    }

    private static func isBuiltInVariable(_ lowercasedToken: String) -> Bool {
        lowercasedToken == "date"
            || lowercasedToken.hasPrefix("date:")
            || lowercasedToken == "time"
            || lowercasedToken.hasPrefix("time:")
            || lowercasedToken == "clipboard"
            || lowercasedToken == "uuid"
    }

    private static func formatDate(_ date: Date, format: String, context: Context) -> String {
        let formatter = DateFormatter()
        var calendar = context.calendar
        calendar.timeZone = context.timeZone
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = context.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func normalizedKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedSlug(from name: String) -> String {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let collapsed = lower
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: "-")
        let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "snippet" : trimmed
    }
}
