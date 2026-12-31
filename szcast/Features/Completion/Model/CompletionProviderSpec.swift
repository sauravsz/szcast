import Foundation

/// Execution mode for a custom shell completion provider.
enum CompletionProviderMode: String, Codable, Equatable, Sendable {
    case scan
    case live

    /// Parses a provider mode string, defaulting omitted or blank values to `.scan`.
    static func parse(_ raw: String?) -> CompletionProviderMode? {
        guard let raw else { return .scan }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return .scan }
        return CompletionProviderMode(rawValue: normalized)
    }
}

/// Validation error describing why a custom provider definition was rejected.
struct CompletionProviderValidationError: Error, Equatable, Sendable {
    let message: String
}

/// Result returned when validating a block or merged list of custom provider configs.
struct CompletionProviderValidationResult: Equatable, Sendable {
    let providers: [CompletionProviderSpec]
    let warnings: [String]
}

/// Validated custom shell provider specification and TSV/JSON output parser.
struct CompletionProviderSpec: Equatable, Sendable, Identifiable {
    static let defaultTTL: TimeInterval = 30
    static let defaultDebounceMS: Double = 150
    static let maxOutputBytes: Int = 2 * 1024 * 1024
    static let maxItems: Int = 500
    static let maxIdentifierLength: Int = 64

    let id: String
    let label: String
    let command: String
    let mode: CompletionProviderMode
    let ttl: TimeInterval
    let debounceMS: Double
    let scope: String
    let badge: String
    let description: String?
    let emptyHint: String?

    var sourceID: CompletionSourceID { .custom(id) }
    var debounceInterval: TimeInterval { debounceMS / 1000.0 }
    var debounceDuration: Duration { .milliseconds(Int64(debounceMS.rounded())) }

    private static let reservedBuiltInNames: Set<String> = {
        var names: Set<String> = []
        let builtIns = CompletionSourceID.builtInScopes + [.recent]
        for source in builtIns {
            names.insert(source.id.lowercased())
            names.insert(source.scopeName.lowercased())
            for alias in source.aliases {
                names.insert(alias.lowercased())
            }
        }
        return names
    }()

    /// Returns true when `raw` is a lowercase `[a-z0-9-]+` token starting and ending with alphanumeric.
    static func isValidIdentifier(_ raw: String) -> Bool {
        let scalars = Array(raw.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= maxIdentifierLength else { return false }
        for (index, scalar) in scalars.enumerated() {
            let value = scalar.value
            let isLower = (0x61...0x7A).contains(value)
            let isDigit = (0x30...0x39).contains(value)
            let isHyphen = value == 0x2D
            if index == 0 || index == scalars.count - 1 {
                guard isLower || isDigit else { return false }
            } else {
                guard isLower || isDigit || isHyphen else { return false }
            }
        }
        return true
    }

    /// Returns true if `name` collides with any built-in scope ID, scope name, or alias.
    static func isReservedBuiltInName(_ name: String) -> Bool {
        reservedBuiltInNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Validates a single raw provider record without checking cross-provider uniqueness.
    static func validate(
        _ raw: CompletionRawProviderConfig
    ) -> Result<CompletionProviderSpec, CompletionProviderValidationError> {
        let id = raw.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidIdentifier(id) else {
            return .failure(.init(message: "invalid provider id '\(id)' (must match lowercase [a-z0-9-]+)"))
        }
        guard !isReservedBuiltInName(id) else {
            return .failure(.init(message: "provider id '\(id)' shadows a built-in scope or alias"))
        }

        let command = raw.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !command.isEmpty else {
            return .failure(.init(message: "provider '\(id)' has an empty command"))
        }

        guard let mode = CompletionProviderMode.parse(raw.mode) else {
            let badMode = raw.mode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failure(.init(message: "provider '\(id)' has invalid mode '\(badMode)' (expected 'scan' or 'live')"))
        }

        let trimmedScope = raw.scope?.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = (trimmedScope?.isEmpty == false) ? (trimmedScope ?? id) : id
        guard isValidIdentifier(scope) else {
            return .failure(.init(message: "provider '\(id)' has invalid scope '\(scope)' (must match lowercase [a-z0-9-]+)"))
        }
        guard !isReservedBuiltInName(scope) else {
            return .failure(.init(message: "provider '\(id)' scope '\(scope)' shadows a built-in scope or alias"))
        }

        let trimmedLabel = raw.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmedLabel?.isEmpty == false) ? (trimmedLabel ?? id) : id

        let ttl: TimeInterval
        if let rawTTL = raw.ttl, rawTTL.isFinite {
            ttl = max(0, rawTTL)
        } else {
            ttl = defaultTTL
        }

        let debounceMS: Double
        if let rawDebounce = raw.debounce, rawDebounce.isFinite {
            debounceMS = max(0, rawDebounce)
        } else {
            debounceMS = defaultDebounceMS
        }

        let badge = resolveBadge(explicit: raw.badge, id: id, label: label)
        let description = nonEmptyTrimmed(raw.description)
        let emptyHint = nonEmptyTrimmed(raw.emptyHint)

        return .success(
            CompletionProviderSpec(
                id: id,
                label: label,
                command: command,
                mode: mode,
                ttl: ttl,
                debounceMS: debounceMS,
                scope: scope,
                badge: badge,
                description: description,
                emptyHint: emptyHint))
    }

    /// Validates a single file/block atomically; any invalid entry skips the entire block.
    static func validateBlock(
        _ raw: [CompletionRawProviderConfig],
        sourceLabel: String
    ) -> CompletionProviderValidationResult {
        guard !raw.isEmpty else {
            return CompletionProviderValidationResult(providers: [], warnings: [])
        }

        var validated: [CompletionProviderSpec] = []
        validated.reserveCapacity(raw.count)
        var seenIDs: Set<String> = []
        var seenScopes: Set<String> = []
        var tokenOwner: [String: String] = [:]

        for entry in raw {
            let spec: CompletionProviderSpec
            switch validate(entry) {
            case .success(let parsed):
                spec = parsed
            case .failure(let error):
                return CompletionProviderValidationResult(
                    providers: [],
                    warnings: ["Skipped custom_providers block in \(sourceLabel): \(error.message)"])
            }

            if !seenIDs.insert(spec.id).inserted {
                return CompletionProviderValidationResult(
                    providers: [],
                    warnings: ["Skipped custom_providers block in \(sourceLabel): duplicate provider id '\(spec.id)'"])
            }
            if !seenScopes.insert(spec.scope).inserted {
                return CompletionProviderValidationResult(
                    providers: [],
                    warnings: ["Skipped custom_providers block in \(sourceLabel): duplicate scope '\(spec.scope)'"])
            }
            if let existing = tokenOwner[spec.id], existing != spec.id {
                return CompletionProviderValidationResult(
                    providers: [],
                    warnings: [
                        "Skipped custom_providers block in \(sourceLabel): "
                            + "provider id '\(spec.id)' collides with scope of '\(existing)'"
                    ])
            }
            if let existing = tokenOwner[spec.scope], existing != spec.id {
                return CompletionProviderValidationResult(
                    providers: [],
                    warnings: [
                        "Skipped custom_providers block in \(sourceLabel): "
                            + "scope '\(spec.scope)' collides with provider '\(existing)'"
                    ])
            }
            tokenOwner[spec.id] = spec.id
            tokenOwner[spec.scope] = spec.id
            validated.append(spec)
        }

        return CompletionProviderValidationResult(providers: validated, warnings: [])
    }

    /// Validates an already-merged provider list, skipping invalid or conflicting entries in order.
    static func validateMerged(
        _ raw: [CompletionRawProviderConfig]
    ) -> CompletionProviderValidationResult {
        guard !raw.isEmpty else {
            return CompletionProviderValidationResult(providers: [], warnings: [])
        }

        var validated: [CompletionProviderSpec] = []
        var warnings: [String] = []
        var seenIDs: Set<String> = []
        var seenScopes: Set<String> = []
        var tokenOwner: [String: String] = [:]

        for entry in raw {
            let spec: CompletionProviderSpec
            switch validate(entry) {
            case .success(let parsed):
                spec = parsed
            case .failure(let error):
                warnings.append("Skipped custom provider: \(error.message)")
                continue
            }

            if seenIDs.contains(spec.id) {
                warnings.append("Skipped duplicate custom provider id '\(spec.id)'")
                continue
            }
            if seenScopes.contains(spec.scope) {
                warnings.append("Skipped custom provider '\(spec.id)': duplicate scope '\(spec.scope)'")
                continue
            }
            if let existing = tokenOwner[spec.id], existing != spec.id {
                warnings.append(
                    "Skipped custom provider '\(spec.id)': id collides with scope of '\(existing)'")
                continue
            }
            if let existing = tokenOwner[spec.scope], existing != spec.id {
                warnings.append(
                    "Skipped custom provider '\(spec.id)': scope '\(spec.scope)' collides with '\(existing)'")
                continue
            }

            seenIDs.insert(spec.id)
            seenScopes.insert(spec.scope)
            tokenOwner[spec.id] = spec.id
            tokenOwner[spec.scope] = spec.id
            validated.append(spec)
        }

        return CompletionProviderValidationResult(providers: validated, warnings: warnings)
    }

    // MARK: - Output Parsing (JSON & TSV)

    /// Parses provider stdout as JSON (`[...]` or `{"items":[...]}`) or 1–4 column TSV.
    ///
    /// TSV column mapping:
    /// - 1 column: `label` (`key` = `label`, `expansion` = `label`)
    /// - 2 columns: `label`, `expansion` (`key` = `label`)
    /// - 3 columns: `label`, `expansion`, `description` (`key` = `label`)
    /// - 4 columns: `key`, `label`, `expansion`, `description`
    static func parseOutput(
        _ data: Data,
        provider: CompletionProviderSpec,
        maxOutputBytes: Int = CompletionProviderSpec.maxOutputBytes,
        maxItems: Int = CompletionProviderSpec.maxItems
    ) -> (items: [CompletionItem], warning: String?) {
        let byteCap = max(1, maxOutputBytes)
        let itemCap = max(1, maxItems)
        let wasByteTruncated = data.count > byteCap

        if isLikelyJSONPrefix(data) {
            if wasByteTruncated {
                return ([], "Provider '\(provider.id)' output exceeded \(byteCap / 1024) KB limit.")
            }
            return parseJSONOutput(data, provider: provider, maxItems: itemCap)
        }

        var workingData = data
        if wasByteTruncated {
            let prefix = data.prefix(byteCap)
            if let lastNewline = prefix.lastIndex(of: 0x0A) {
                workingData = Data(prefix[..<lastNewline])
            } else {
                workingData = Data(prefix)
            }
        }

        guard let text = decodeUTF8Safely(workingData, allowTrailingTrim: wasByteTruncated) else {
            return ([], "Provider '\(provider.id)' returned invalid UTF-8 output.")
        }

        let trimmedText = stripLeadingBOM(text)
        if trimmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let truncWarning = wasByteTruncated
                ? "Provider '\(provider.id)' output exceeded \(byteCap / 1024) KB limit."
                : nil
            return ([], truncWarning)
        }

        var parsed = parseTSVOutput(trimmedText, provider: provider, maxItems: itemCap)
        if wasByteTruncated {
            let msg = "output exceeded \(byteCap / 1024) KB limit and was truncated"
            parsed.warning = combineWarnings(providerID: provider.id, existing: parsed.warning, extra: msg)
        }
        return parsed
    }

    private static func isLikelyJSONPrefix(_ data: Data) -> Bool {
        var idx = data.startIndex
        // Skip UTF-8 BOM (EF BB BF) if present.
        if data.count >= 3,
            data[idx] == 0xEF,
            data[data.index(idx, offsetBy: 1)] == 0xBB,
            data[data.index(idx, offsetBy: 2)] == 0xBF
        {
            idx = data.index(idx, offsetBy: 3)
        }
        while idx < data.endIndex {
            let byte = data[idx]
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                idx = data.index(after: idx)
                continue
            }
            return byte == 0x5B || byte == 0x7B // '[' or '{'
        }
        return false
    }

    private static func decodeUTF8Safely(_ data: Data, allowTrailingTrim: Bool) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        guard allowTrailingTrim else { return nil }
        for drop in 1...min(3, data.count) {
            let sliced = data.dropLast(drop)
            if let text = String(data: sliced, encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    private static func stripLeadingBOM(_ text: String) -> String {
        if text.hasPrefix("\u{FEFF}") {
            return String(text.dropFirst())
        }
        return text
    }

    private static func parseJSONOutput(
        _ data: Data,
        provider: CompletionProviderSpec,
        maxItems: Int
    ) -> (items: [CompletionItem], warning: String?) {
        let jsonData: Data
        if data.count >= 3,
            data[data.startIndex] == 0xEF,
            data[data.index(data.startIndex, offsetBy: 1)] == 0xBB,
            data[data.index(data.startIndex, offsetBy: 2)] == 0xBF
        {
            jsonData = data.dropFirst(3)
        } else {
            jsonData = data
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: jsonData, options: [])
        } catch {
            return ([], "Provider '\(provider.id)' returned invalid JSON: \(error.localizedDescription)")
        }

        let rawRows: [Any]
        if let array = object as? [Any] {
            rawRows = array
        } else if let dict = object as? [String: Any], let array = dict["items"] as? [Any] {
            rawRows = array
        } else if object is [String: Any] {
            return ([], "Provider '\(provider.id)' JSON object must contain an 'items' array.")
        } else {
            return ([], "Provider '\(provider.id)' JSON output must be an array or an object with 'items'.")
        }

        var items: [CompletionItem] = []
        items.reserveCapacity(min(rawRows.count, maxItems))
        var seenIDs: Set<String> = []
        var warnings: [String] = []
        var hitCap = false

        for (index, element) in rawRows.enumerated() {
            if items.count >= maxItems {
                hitCap = true
                break
            }
            guard let row = element as? [String: Any] else {
                warnings.append("row \(index) is not an object")
                continue
            }

            let rawLabel = stringField(row["label"])
                ?? stringField(row["key"])
                ?? stringField(row["title"])
            let rawKey = stringField(row["key"]) ?? rawLabel
            let label = nonEmptyTrimmed(rawLabel) ?? ""
            let key = nonEmptyTrimmed(rawKey) ?? label
            guard !label.isEmpty, !key.isEmpty else {
                warnings.append("row \(index) is missing label/key")
                continue
            }

            let expandField = extractOptionalString(row, key: "expand")
            let expansionField = extractOptionalString(row, key: "expansion")
            let urlField = extractOptionalString(row, key: "url")
            let descField = extractOptionalString(row, key: "description")

            if expandField.isInvalidType || expansionField.isInvalidType || urlField.isInvalidType {
                warnings.append("row \(index) has non-string payload field")
                continue
            }

            if expandField.value != nil && expansionField.value != nil {
                warnings.append("row \(index) specifies both 'expand' and 'expansion'; using 'expand'")
            }

            let expandValue = expandField.value ?? expansionField.value
            let urlValue = urlField.value
            let description = nonEmptyTrimmed(descField.value)

            let baseID = "custom:\(provider.id):\(key)"
            let uniqueID = seenIDs.insert(baseID).inserted ? baseID : "\(baseID):\(index)"

            switch (expandValue, urlValue) {
            case (.some, .some):
                warnings.append("row \(index) specifies both expand and url")
                continue
            case (.none, .none):
                warnings.append("row \(index) must specify either expand or url")
                continue
            case (.some(let expansion), .none):
                items.append(
                    CompletionItem(
                        id: uniqueID,
                        source: provider.sourceID,
                        kind: .text,
                        key: key,
                        label: label,
                        expansion: expansion,
                        url: nil,
                        description: description,
                        detail: expansion,
                        badge: provider.badge))
            case (.none, .some(let rawURL)):
                let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard CompletionSnippetRecord.isAllowedURLScheme(trimmedURL) else {
                    warnings.append("row \(index) has blocked or invalid URL")
                    continue
                }
                items.append(
                    CompletionItem(
                        id: uniqueID,
                        source: provider.sourceID,
                        kind: .url,
                        key: key,
                        label: label,
                        expansion: nil,
                        url: trimmedURL,
                        description: description,
                        detail: trimmedURL,
                        badge: provider.badge))
            }
        }

        if hitCap {
            warnings.append("truncated to \(maxItems) items")
        }
        return (items, summarizeWarnings(providerID: provider.id, warnings: warnings))
    }

    private static func parseTSVOutput(
        _ text: String,
        provider: CompletionProviderSpec,
        maxItems: Int
    ) -> (items: [CompletionItem], warning: String?) {
        // Normalize CRLF before splitting because Swift treats "\r\n" as one grapheme cluster.
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var items: [CompletionItem] = []
        items.reserveCapacity(min(lines.count, maxItems))
        var seenIDs: Set<String> = []
        var warnings: [String] = []
        var hitCap = false

        for (lineIndex, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }
            if items.count >= maxItems {
                hitCap = true
                break
            }

            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let key: String
            let label: String
            let expansion: String
            let description: String?

            switch columns.count {
            case 1:
                let value = columns[0].trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty else { continue }
                key = value
                label = value
                expansion = value
                description = nil
            case 2:
                let colLabel = columns[0].trimmingCharacters(in: .whitespaces)
                let colExpansion = columns[1]
                guard !colLabel.isEmpty, !colExpansion.isEmpty else {
                    warnings.append("line \(lineIndex + 1) has empty label or expansion")
                    continue
                }
                key = colLabel
                label = colLabel
                expansion = colExpansion
                description = nil
            case 3:
                let colLabel = columns[0].trimmingCharacters(in: .whitespaces)
                let colExpansion = columns[1]
                guard !colLabel.isEmpty, !colExpansion.isEmpty else {
                    warnings.append("line \(lineIndex + 1) has empty label or expansion")
                    continue
                }
                key = colLabel
                label = colLabel
                expansion = colExpansion
                description = nonEmptyTrimmed(columns[2])
            case 4:
                let colKey = columns[0].trimmingCharacters(in: .whitespaces)
                let colLabelRaw = columns[1].trimmingCharacters(in: .whitespaces)
                let colExpansion = columns[2]
                guard !colKey.isEmpty, !colExpansion.isEmpty else {
                    warnings.append("line \(lineIndex + 1) has empty key or expansion")
                    continue
                }
                key = colKey
                label = colLabelRaw.isEmpty ? colKey : colLabelRaw
                expansion = colExpansion
                description = nonEmptyTrimmed(columns[3])
            default:
                warnings.append("line \(lineIndex + 1) has \(columns.count) columns (max 4)")
                continue
            }

            let baseID = "custom:\(provider.id):\(key)"
            let uniqueID = seenIDs.insert(baseID).inserted ? baseID : "\(baseID):\(lineIndex)"
            items.append(
                CompletionItem(
                    id: uniqueID,
                    source: provider.sourceID,
                    kind: .text,
                    key: key,
                    label: label,
                    expansion: expansion,
                    url: nil,
                    description: description,
                    detail: expansion,
                    badge: provider.badge))
        }

        if hitCap {
            warnings.append("truncated to \(maxItems) items")
        }
        return (items, summarizeWarnings(providerID: provider.id, warnings: warnings))
    }

    // MARK: - Helpers

    private struct OptionalStringField {
        let value: String?
        let isInvalidType: Bool
    }

    private static func extractOptionalString(_ row: [String: Any], key: String) -> OptionalStringField {
        guard let raw = row[key], !(raw is NSNull) else {
            return OptionalStringField(value: nil, isInvalidType: false)
        }
        guard let str = raw as? String else {
            return OptionalStringField(value: nil, isInvalidType: true)
        }
        return OptionalStringField(value: str, isInvalidType: false)
    }

    private static func stringField(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        return raw as? String
    }

    private static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func resolveBadge(explicit: String?, id: String, label: String) -> String {
        if let explicitTrimmed = nonEmptyTrimmed(explicit) {
            return String(explicitTrimmed.prefix(4)).uppercased()
        }
        let idLetters = id.filter { $0.isLetter || $0.isNumber }
        if !idLetters.isEmpty {
            return String(idLetters.prefix(4)).uppercased()
        }
        let labelLetters = label.filter { $0.isLetter || $0.isNumber }
        if !labelLetters.isEmpty {
            return String(labelLetters.prefix(4)).uppercased()
        }
        return "CUST"
    }

    private static func summarizeWarnings(providerID: String, warnings: [String]) -> String? {
        guard let first = warnings.first else { return nil }
        if warnings.count == 1 {
            return "Provider '\(providerID)': \(first)."
        }
        return "Provider '\(providerID)': \(warnings.count) warning(s) — first: \(first)."
    }

    private static func combineWarnings(providerID: String, existing: String?, extra: String) -> String {
        if let existing, !existing.isEmpty {
            return "\(existing) (\(extra))"
        }
        return "Provider '\(providerID)': \(extra)."
    }
}
