import Foundation

/// Pure RFC-4180 CSV encoder and parser for Custom Words spreadsheet round-trips.
enum CustomWordsCSV {
    struct ParsedWordRow: Equatable, Sendable {
        let canonical: String
        let aliases: [String]
        let category: String
    }

    enum CSVError: Error, Equatable, LocalizedError {
        case malformedQuote(line: Int)
        case hiddenSemicolonColumns(line: Int)
        case unknownColumn(String)
        case repeatedHeader(line: Int)

        var errorDescription: String? {
            switch self {
            case .malformedQuote(let line):
                return String(localized: "Malformed CSV quote on line \(line).")
            case .hiddenSemicolonColumns(let line):
                return String(localized: "Line \(line) contains ';' without a 'word;replacement' header.")
            case .unknownColumn(let column):
                let clipped = String(column.prefix(40))
                return String(localized: "Unrecognized CSV column header '\(clipped)'.")
            case .repeatedHeader(let line):
                return String(localized: "Repeated CSV header on line \(line).")
            }
        }
    }

    private struct ScannedField {
        let value: String
        let wasQuoted: Bool
    }

    private struct ScannedRecord {
        let lineNumber: Int
        let fields: [ScannedField]
    }

    private static let allowedWordHeaders: Set<String> = [
        "word", "alias", "aliases", "heard", "spoken", "phrase", "from", "wrong"
    ]
    private static let allowedReplacementHeaders: Set<String> = [
        "replacement", "canonical", "spelling", "to", "corrected", "target"
    ]
    private static let allowedCategoryHeaders: Set<String> = [
        "category", "tag", "group"
    ]

    /// Encodes custom words as an RFC-4180 spreadsheet (`word,replacement,category`).
    /// Words with aliases emit one row per spoken alias; words without aliases emit a canonical-only row.
    static func encode(words: [CustomWord]) -> String {
        var rows: [String] = ["word,replacement,category"]
        rows.reserveCapacity(words.count + 4)

        for word in words {
            let cleanCanonical = word.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanCanonical.isEmpty else { continue }
            let cleanCategory = word.category.trimmingCharacters(in: .whitespacesAndNewlines)
            let aliases = word.aliases
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            if aliases.isEmpty {
                rows.append("\(quote(cleanCanonical)),,\(quote(cleanCategory))")
            } else {
                for alias in aliases {
                    rows.append("\(quote(alias)),\(quote(cleanCanonical)),\(quote(cleanCategory))")
                }
            }
        }

        return rows.joined(separator: "\r\n") + "\r\n"
    }

    /// Detects `,` vs `;` strictly from a first header record, scans records on scalar boundaries,
    /// validates malformed quotes / semicolon layouts / repeated headers, and coalesces duplicates in O(N).
    static func parse(_ rawContent: String) throws -> [ParsedWordRow] {
        let content = stripUTF8BOM(rawContent)
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let delim = delimiter(of: content)
        let records = try scanRecords(in: content, delimiter: delim)
        guard let first = records.first else { return [] }

        let headerMapping = try parseHeaderIfPresent(first.fields)
        let dataRecords = headerMapping != nil ? Array(records.dropFirst()) : records

        var collected: [ParsedWordRow] = []
        collected.reserveCapacity(dataRecords.count)

        for record in dataRecords {
            if record.fields.count == 1 && record.fields[0].value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }

            if let headerMapping, isRepeatedHeader(record.fields, mapping: headerMapping) {
                throw CSVError.repeatedHeader(line: record.lineNumber)
            }

            if delim == ",",
               record.fields.count == 1,
               !record.fields[0].wasQuoted,
               record.fields[0].value.unicodeScalars.contains(";")
            {
                throw CSVError.hiddenSemicolonColumns(line: record.lineNumber)
            }

            let wordCol = headerMapping?.wordIndex ?? 0
            let repCol = headerMapping?.replacementIndex ?? 1
            let catCol = headerMapping?.categoryIndex ?? 2

            let rawWord = wordCol < record.fields.count
                ? record.fields[wordCol].value.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let rawReplacement = repCol < record.fields.count
                ? record.fields[repCol].value.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let rawCategory = catCol < record.fields.count
                ? record.fields[catCol].value.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let category = rawCategory.isEmpty ? "general" : rawCategory

            if headerMapping == nil && delim == "," && record.fields.count > 2 && rawReplacement.isEmpty {
                continue
            }

            if !rawWord.isEmpty && !rawReplacement.isEmpty {
                if rawWord.caseInsensitiveCompare(rawReplacement) == .orderedSame {
                    collected.append(ParsedWordRow(canonical: rawReplacement, aliases: [], category: category))
                } else {
                    collected.append(ParsedWordRow(canonical: rawReplacement, aliases: [rawWord], category: category))
                }
            } else if !rawWord.isEmpty {
                let extraAliases = (headerMapping == nil && record.fields.count > 2)
                    ? record.fields.dropFirst(1).map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    : []
                collected.append(ParsedWordRow(canonical: rawWord, aliases: extraAliases, category: category))
            } else if !rawReplacement.isEmpty {
                collected.append(ParsedWordRow(canonical: rawReplacement, aliases: [], category: category))
            }
        }

        return coalesceDuplicates(collected)
    }

    /// True if raw text begins with a recognized header or quoted RFC-4180 CSV rows.
    static func looksLikeStructuredCSV(_ rawContent: String) -> Bool {
        let stripped = stripUTF8BOM(rawContent)
        guard let firstLine = stripped.split(whereSeparator: \.isNewline).first else { return false }
        let line = String(firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("{"), !line.hasPrefix("[") else { return false }
        if line.contains("->") || line.contains(":") { return false }
        let commaFields =
            (try? scanRecords(in: line, delimiter: ","))?.first?.fields.map {
                $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            } ?? []
        let semiFields =
            (try? scanRecords(in: line, delimiter: ";"))?.first?.fields.map {
                $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            } ?? []
        return isRecognizedHeaderCells(commaFields) || isRecognizedHeaderCells(semiFields)
    }

    // MARK: - Internals

    private struct HeaderMapping {
        let wordIndex: Int?
        let replacementIndex: Int?
        let categoryIndex: Int?
        let expectedCells: [String]
        var hasReplacement: Bool { replacementIndex != nil }
    }

    private static func isRecognizedHeaderCells(_ normalizedCells: [String]) -> Bool {
        guard !normalizedCells.isEmpty else { return false }
        return normalizedCells.contains(where: { allowedWordHeaders.contains($0) || allowedReplacementHeaders.contains($0) })
            && normalizedCells.allSatisfy {
                allowedWordHeaders.contains($0)
                    || allowedReplacementHeaders.contains($0)
                    || allowedCategoryHeaders.contains($0)
            }
    }

    private static func parseHeaderIfPresent(_ fields: [ScannedField]) throws -> HeaderMapping? {
        let normalized = fields.map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard normalized.contains(where: { allowedWordHeaders.contains($0) || allowedReplacementHeaders.contains($0) }) else {
            return nil
        }

        var wordIndex: Int?
        var replacementIndex: Int?
        var categoryIndex: Int?
        for (idx, cell) in normalized.enumerated() {
            if wordIndex == nil && allowedWordHeaders.contains(cell) {
                wordIndex = idx
            } else if replacementIndex == nil && allowedReplacementHeaders.contains(cell) {
                replacementIndex = idx
            } else if categoryIndex == nil && allowedCategoryHeaders.contains(cell) {
                categoryIndex = idx
            } else if !cell.isEmpty {
                throw CSVError.unknownColumn(cell)
            }
        }
        return HeaderMapping(
            wordIndex: wordIndex,
            replacementIndex: replacementIndex,
            categoryIndex: categoryIndex,
            expectedCells: normalized
        )
    }

    private static func isRepeatedHeader(_ fields: [ScannedField], mapping: HeaderMapping) -> Bool {
        let normalized = fields.map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return normalized == mapping.expectedCells
    }

    /// Uses `;` strictly when the first record parsed with `;` forms a recognized column header.
    private static func delimiter(of content: String) -> Character {
        if let semiFirst = (try? scanRecords(in: content, delimiter: ";", maxRecords: 1))?.first {
            let cells = semiFirst.fields.map {
                $0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            if isRecognizedHeaderCells(cells), cells.count >= 2 {
                return ";"
            }
        }
        return ","
    }

    private static func coalesceDuplicates(_ rows: [ParsedWordRow]) -> [ParsedWordRow] {
        var orderedKeys: [String] = []
        var seenKeys: Set<String> = []
        var byKey: [String: (canonical: String, category: String, aliases: [String], aliasKeys: Set<String>)] = [:]

        for row in rows {
            let canonical = row.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !canonical.isEmpty else { continue }
            let key = canonical.lowercased()

            var entry = byKey.removeValue(forKey: key) ?? (canonical, row.category, [], [])
            if entry.category == "general" && row.category != "general" {
                entry.category = row.category
            }
            for alias in row.aliases {
                let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                // Keep case twins (e.g. "twist" and "Twist"); drop only exact trimmed repeats.
                if !clean.isEmpty, clean != entry.canonical, entry.aliasKeys.insert(clean).inserted {
                    entry.aliases.append(clean)
                }
            }
            if seenKeys.insert(key).inserted {
                orderedKeys.append(key)
            }
            byKey[key] = entry
        }

        var result: [ParsedWordRow] = []
        result.reserveCapacity(orderedKeys.count)
        for key in orderedKeys {
            if let entry = byKey[key] {
                result.append(ParsedWordRow(canonical: entry.canonical, aliases: entry.aliases, category: entry.category))
            }
        }
        return result
    }

    /// Escapes strictly on UnicodeScalar boundaries so combining marks remain intact.
    private static func quote(_ text: String) -> String {
        let needsQuotes = text.unicodeScalars.contains { scalar in
            scalar == "," || scalar == ";" || scalar == "\"" || scalar == "\n" || scalar == "\r"
        }
        guard needsQuotes else { return text }

        var escaped = String.UnicodeScalarView()
        escaped.append("\"")
        for scalar in text.unicodeScalars {
            if scalar == "\"" {
                escaped.append("\"")
            }
            escaped.append(scalar)
        }
        escaped.append("\"")
        return String(escaped)
    }

    private static func stripUTF8BOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private static func scanRecords(
        in content: String,
        delimiter: Character,
        maxRecords: Int = Int.max
    ) throws -> [ScannedRecord] {
        let delimScalar = delimiter.unicodeScalars.first!
        var records: [ScannedRecord] = []
        var fields: [ScannedField] = []
        var current = String.UnicodeScalarView()
        var lineNumber = 1
        var recordStartLine = 1
        var atFieldStart = true
        var inQuotes = false
        var wasQuoted = false
        var endedQuotes = false

        let scalars = Array(content.unicodeScalars)
        var i = 0

        func commitField() {
            fields.append(ScannedField(value: String(current), wasQuoted: wasQuoted))
            current.removeAll(keepingCapacity: true)
            atFieldStart = true
            wasQuoted = false
            endedQuotes = false
        }

        func commitRecord() {
            commitField()
            records.append(ScannedRecord(lineNumber: recordStartLine, fields: fields))
            fields.removeAll(keepingCapacity: true)
            recordStartLine = lineNumber
        }

        while i < scalars.count {
            let ch = scalars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\"" {
                        current.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                        endedQuotes = true
                        i += 1
                        continue
                    }
                }
                if ch == "\n" { lineNumber += 1 }
                current.append(ch)
                i += 1
                continue
            }

            if ch == "\"" {
                if atFieldStart && current.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    if !current.isEmpty {
                        throw CSVError.malformedQuote(line: recordStartLine)
                    }
                    inQuotes = true
                    wasQuoted = true
                    atFieldStart = false
                    i += 1
                    continue
                }
                throw CSVError.malformedQuote(line: recordStartLine)
            }

            if endedQuotes && ch != delimScalar && ch != "\n" && ch != "\r" {
                if ch != " " && ch != "\t" {
                    throw CSVError.malformedQuote(line: recordStartLine)
                }
                i += 1
                continue
            }

            if ch == delimScalar {
                commitField()
                i += 1
                continue
            }

            if ch == "\r" {
                lineNumber += 1
                if i + 1 < scalars.count && scalars[i + 1] == "\n" {
                    i += 2
                } else {
                    i += 1
                }
                commitRecord()
                if records.count >= maxRecords { return records }
                continue
            }

            if ch == "\n" {
                lineNumber += 1
                i += 1
                commitRecord()
                if records.count >= maxRecords { return records }
                continue
            }

            atFieldStart = false
            current.append(ch)
            i += 1
        }

        if inQuotes {
            throw CSVError.malformedQuote(line: recordStartLine)
        }
        if !current.isEmpty || !fields.isEmpty {
            commitRecord()
        }
        return records
    }
}
