import Foundation

/// Source-located syntax or semantic error produced by `CompletionTOMLParser`.
struct CompletionTOMLParseError: Error, Equatable, Sendable, LocalizedError {
    let line: Int
    let column: Int
    let message: String

    var errorDescription: String? {
        "Line \(line), column \(column): \(message)"
    }
}

/// Typed value representation emitted by `CompletionTOMLParser`.
indirect enum CompletionTOMLValue: Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([CompletionTOMLValue])
    case table([String: CompletionTOMLValue])

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        if case .double(let value) = self { return value }
        return nil
    }

    var numericValue: Double? {
        switch self {
        case .double(let value): value
        case .int(let value): Double(value)
        default: nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var arrayValue: [CompletionTOMLValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var tableValue: [String: CompletionTOMLValue]? {
        if case .table(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> CompletionTOMLValue? {
        guard case .table(let dict) = self else { return nil }
        return dict[key]
    }
}

/// Strict, zero-dependency pure-Swift parser for the TOML configuration subset.
enum CompletionTOMLParser {
    static let maxDepth = 64

    static func parse(_ input: String) throws -> [String: CompletionTOMLValue] {
        var parser = Parser(input)
        return try parser.parseDocument()
    }

    // MARK: - Internal Table Graph

    private enum TableOrigin {
        case root
        case explicit
        case implicit
        case dotted
        case inline
    }

    private final class TableNode {
        var origin: TableOrigin
        var entries: [String: Node] = [:]

        init(origin: TableOrigin) {
            self.origin = origin
        }

        func toValue() -> CompletionTOMLValue {
            var dict: [String: CompletionTOMLValue] = [:]
            dict.reserveCapacity(entries.count)
            for (key, node) in entries {
                dict[key] = node.toValue()
            }
            return .table(dict)
        }
    }

    private enum Node {
        case value(CompletionTOMLValue)
        case table(TableNode)
        case tableArray([TableNode])

        func toValue() -> CompletionTOMLValue {
            switch self {
            case .value(let val): val
            case .table(let node): node.toValue()
            case .tableArray(let nodes): .array(nodes.map { $0.toValue() })
            }
        }
    }

    // MARK: - Recursive-Descent Parser

    private struct Parser {
        private let scalars: [Unicode.Scalar]
        private var index = 0
        private var line = 1
        private var column = 1

        init(_ input: String) {
            let stripped = input.hasPrefix("\u{FEFF}") ? String(input.dropFirst()) : input
            self.scalars = Array(stripped.unicodeScalars)
        }

        mutating func parseDocument() throws -> [String: CompletionTOMLValue] {
            let root = TableNode(origin: .root)
            var currentTable = root

            while true {
                skipWhitespaceAndComments(allowNewlines: true)
                if isAtEnd { break }

                if peek() == "[" {
                    if peek(offset: 1) == "[" {
                        currentTable = try parseArrayOfTablesHeader(root: root)
                    } else {
                        currentTable = try parseStandardTableHeader(root: root)
                    }
                    try consumeEndOfStatement()
                } else {
                    try parseKeyValuePair(into: currentTable, depth: 0)
                    try consumeEndOfStatement()
                }
            }

            if case .table(let dict) = root.toValue() {
                return dict
            }
            return [:]
        }

        // MARK: Headers & Key Paths

        private mutating func parseStandardTableHeader(root: TableNode) throws -> TableNode {
            let startLine = line
            let startCol = column
            advance() // '['
            skipHorizontalWhitespace()
            let segments = try parseKeyPath(allowDots: true, depth: 0)
            skipHorizontalWhitespace()
            guard consumeIf("]") else {
                throw error("Expected ']' to close table header", line: line, column: column)
            }
            guard segments.count <= maxDepth else {
                throw error("Table nesting exceeds maximum depth of \(maxDepth)", line: startLine, column: startCol)
            }
            return try descendForHeader(root: root, segments: segments, isArray: false, line: startLine, col: startCol)
        }

        private mutating func parseArrayOfTablesHeader(root: TableNode) throws -> TableNode {
            let startLine = line
            let startCol = column
            advance() // '['
            advance() // '['
            skipHorizontalWhitespace()
            let segments = try parseKeyPath(allowDots: true, depth: 0)
            skipHorizontalWhitespace()
            guard consumeIf("]"), consumeIf("]") else {
                throw error("Expected ']]' to close array-of-tables header", line: line, column: column)
            }
            guard segments.count <= maxDepth else {
                throw error("Table nesting exceeds maximum depth of \(maxDepth)", line: startLine, column: startCol)
            }
            return try descendForHeader(root: root, segments: segments, isArray: true, line: startLine, col: startCol)
        }

        private func descendForHeader(
            root: TableNode,
            segments: [String],
            isArray: Bool,
            line: Int,
            col: Int
        ) throws -> TableNode {
            guard let last = segments.last else {
                throw error("Empty table header", line: line, column: col)
            }
            var cursor = root
            for segment in segments.dropLast() {
                if let existing = cursor.entries[segment] {
                    switch existing {
                    case .table(let sub):
                        if sub.origin == .inline {
                            throw error("Cannot reopen inline table '\(segment)'", line: line, column: col)
                        }
                        cursor = sub
                    case .tableArray(let arr):
                        guard let tail = arr.last else {
                            throw error("Array of tables '\(segment)' is empty", line: line, column: col)
                        }
                        cursor = tail
                    case .value:
                        throw error("Key '\(segment)' is already defined as a non-table value", line: line, column: col)
                    }
                } else {
                    let implicit = TableNode(origin: .implicit)
                    cursor.entries[segment] = .table(implicit)
                    cursor = implicit
                }
            }

            if isArray {
                let fresh = TableNode(origin: .explicit)
                if let existing = cursor.entries[last] {
                    switch existing {
                    case .tableArray(var arr):
                        arr.append(fresh)
                        cursor.entries[last] = .tableArray(arr)
                        return fresh
                    case .table:
                        throw error("Cannot redefine table '\(last)' as an array of tables", line: line, column: col)
                    case .value:
                        throw error("Cannot redefine key '\(last)' as an array of tables", line: line, column: col)
                    }
                } else {
                    cursor.entries[last] = .tableArray([fresh])
                    return fresh
                }
            } else {
                if let existing = cursor.entries[last] {
                    switch existing {
                    case .table(let sub):
                        switch sub.origin {
                        case .implicit:
                            sub.origin = .explicit
                            return sub
                        case .explicit, .root:
                            throw error("Table '\(segments.joined(separator: "."))' is already defined", line: line, column: col)
                        case .dotted:
                            throw error("Cannot reopen table '\(last)' defined via dotted keys", line: line, column: col)
                        case .inline:
                            throw error("Cannot reopen inline table '\(last)'", line: line, column: col)
                        }
                    case .tableArray:
                        throw error("Cannot redefine array of tables '\(last)' as a standard table", line: line, column: col)
                    case .value:
                        throw error("Key '\(last)' is already defined as a value", line: line, column: col)
                    }
                } else {
                    let explicit = TableNode(origin: .explicit)
                    cursor.entries[last] = .table(explicit)
                    return explicit
                }
            }
        }

        private mutating func parseKeyValuePair(into table: TableNode, depth: Int) throws {
            let startLine = line
            let startCol = column
            let segments = try parseKeyPath(allowDots: true, depth: depth)
            skipHorizontalWhitespace()
            guard consumeIf("=") else {
                throw error("Expected '=' after key '\(segments.joined(separator: "."))'", line: line, column: column)
            }
            skipHorizontalWhitespace()
            let value = try parseValue(depth: depth + segments.count - 1)
            try assign(value: value, at: segments, in: table, line: startLine, col: startCol)
        }

        private func assign(
            value: CompletionTOMLValue,
            at segments: [String],
            in table: TableNode,
            line: Int,
            col: Int
        ) throws {
            guard let leaf = segments.last else {
                throw error("Empty key", line: line, column: col)
            }
            var cursor = table
            for segment in segments.dropLast() {
                if let existing = cursor.entries[segment] {
                    switch existing {
                    case .table(let sub):
                        if sub.origin == .inline {
                            throw error("Cannot extend inline table '\(segment)'", line: line, column: col)
                        }
                        if sub.origin == .explicit {
                            throw error(
                                "Cannot extend explicitly defined table '\(segment)' via dotted key",
                                line: line,
                                column: col)
                        }
                        cursor = sub
                    case .tableArray:
                        throw error("Cannot extend array of tables '\(segment)' via dotted key", line: line, column: col)
                    case .value:
                        throw error("Key '\(segment)' is already defined as a non-table value", line: line, column: col)
                    }
                } else {
                    let dotted = TableNode(origin: .dotted)
                    cursor.entries[segment] = .table(dotted)
                    cursor = dotted
                }
            }

            if cursor.entries[leaf] != nil {
                throw error("Duplicate key '\(leaf)'", line: line, column: col)
            }
            cursor.entries[leaf] = .value(value)
        }

        private mutating func parseKeyPath(allowDots: Bool, depth: Int) throws -> [String] {
            var segments: [String] = []
            segments.append(try parseSingleKey())
            while allowDots {
                skipHorizontalWhitespace()
                if peek() == "." {
                    advance()
                    skipHorizontalWhitespace()
                    segments.append(try parseSingleKey())
                    if depth + segments.count > maxDepth {
                        throw error("Key nesting exceeds maximum depth of \(maxDepth)", line: line, column: column)
                    }
                } else {
                    break
                }
            }
            return segments
        }

        private mutating func parseSingleKey() throws -> String {
            guard let ch = peek() else {
                throw error("Expected key", line: line, column: column)
            }
            if ch == "\"" {
                if peek(offset: 1) == "\"" && peek(offset: 2) == "\"" {
                    throw error("Multiline basic strings are not allowed as keys", line: line, column: column)
                }
                return try parseBasicString()
            }
            if ch == "'" {
                if peek(offset: 1) == "'" && peek(offset: 2) == "'" {
                    throw error("Multiline literal strings are not allowed as keys", line: line, column: column)
                }
                return try parseLiteralString()
            }
            var scalarsOut: [Unicode.Scalar] = []
            while let next = peek(), Self.isBareKeyScalar(next) {
                scalarsOut.append(next)
                advance()
            }
            guard !scalarsOut.isEmpty else {
                throw error("Invalid key character '\(ch)'", line: line, column: column)
            }
            return String(String.UnicodeScalarView(scalarsOut))
        }

        // MARK: Values

        private mutating func parseValue(depth: Int) throws -> CompletionTOMLValue {
            guard depth <= maxDepth else {
                throw error("Nesting exceeds maximum depth of \(maxDepth)", line: line, column: column)
            }
            guard let ch = peek() else {
                throw error("Expected value", line: line, column: column)
            }
            switch ch {
            case "\"":
                if peek(offset: 1) == "\"" && peek(offset: 2) == "\"" {
                    return .string(try parseMultilineBasicString())
                }
                return .string(try parseBasicString())
            case "'":
                if peek(offset: 1) == "'" && peek(offset: 2) == "'" {
                    return .string(try parseMultilineLiteralString())
                }
                return .string(try parseLiteralString())
            case "[":
                return .array(try parseArray(depth: depth + 1))
            case "{":
                return .table(try parseInlineTable(depth: depth + 1))
            case "t", "f":
                return .bool(try parseBoolean())
            case "i":
                if matchWord("inf") { return .double(.infinity) }
                throw error("Unexpected character 'i' in value", line: line, column: column)
            case "n":
                if matchWord("nan") { return .double(.nan) }
                throw error("Unexpected character 'n' in value", line: line, column: column)
            case "+", "-", "0"..."9":
                return try parseNumberOrDateTime()
            default:
                throw error("Unexpected character '\(ch)' in value", line: line, column: column)
            }
        }

        private mutating func parseArray(depth: Int) throws -> [CompletionTOMLValue] {
            guard depth <= maxDepth else {
                throw error("Array nesting exceeds maximum depth of \(maxDepth)", line: line, column: column)
            }
            let openLine = line
            let openCol = column
            advance() // '['
            var items: [CompletionTOMLValue] = []

            while true {
                skipWhitespaceAndComments(allowNewlines: true)
                guard !isAtEnd else {
                    throw error("Unclosed array", line: openLine, column: openCol)
                }
                if peek() == "]" {
                    advance()
                    return items
                }
                let item = try parseValue(depth: depth)
                items.append(item)

                skipWhitespaceAndComments(allowNewlines: true)
                guard !isAtEnd else {
                    throw error("Unclosed array", line: openLine, column: openCol)
                }
                if peek() == "," {
                    advance()
                    skipWhitespaceAndComments(allowNewlines: true)
                    if peek() == "]" {
                        advance()
                        return items
                    }
                    continue
                }
                if peek() == "]" {
                    advance()
                    return items
                }
                throw error("Expected ',' or ']' in array", line: line, column: column)
            }
        }

        private mutating func parseInlineTable(depth: Int) throws -> [String: CompletionTOMLValue] {
            guard depth <= maxDepth else {
                throw error("Inline table nesting exceeds maximum depth of \(maxDepth)", line: line, column: column)
            }
            let openLine = line
            let openCol = column
            advance() // '{'
            let table = TableNode(origin: .inline)

            skipHorizontalWhitespace()
            if consumeIf("}") {
                return [:]
            }

            while true {
                skipHorizontalWhitespace()
                guard !isAtEnd else {
                    throw error("Unclosed inline table", line: openLine, column: openCol)
                }
                if peek() == "\n" || peek() == "\r" {
                    throw error("Newlines are not allowed inside inline tables", line: line, column: column)
                }
                try parseKeyValuePair(into: table, depth: depth)
                skipHorizontalWhitespace()
                guard !isAtEnd else {
                    throw error("Unclosed inline table", line: openLine, column: openCol)
                }
                if consumeIf(",") {
                    skipHorizontalWhitespace()
                    if peek() == "}" {
                        throw error("Trailing comma is not allowed in inline table", line: line, column: column)
                    }
                    continue
                }
                if consumeIf("}") {
                    if case .table(let dict) = table.toValue() {
                        return dict
                    }
                    return [:]
                }
                throw error("Expected ',' or '}' in inline table", line: line, column: column)
            }
        }

        private mutating func parseBoolean() throws -> Bool {
            let startLine = line
            let startCol = column
            if matchWord("true") { return true }
            if matchWord("false") { return false }
            throw error("Invalid boolean literal", line: startLine, column: startCol)
        }

        private mutating func parseNumberOrDateTime() throws -> CompletionTOMLValue {
            let startLine = line
            let startCol = column
            if peek() == "+" || peek() == "-" {
                let sign = peek()!
                let savedIndex = index
                let savedLine = line
                let savedCol = column
                advance()
                if matchWord("inf") { return .double(sign == "-" ? -.infinity : .infinity) }
                if matchWord("nan") { return .double(.nan) }
                index = savedIndex
                line = savedLine
                column = savedCol
            }
            var tokenScalars: [Unicode.Scalar] = []
            while let ch = peek(), Self.isNumberTokenScalar(ch) {
                tokenScalars.append(ch)
                advance()
            }
            let token = String(String.UnicodeScalarView(tokenScalars))
            guard !token.isEmpty else {
                throw error("Expected number", line: startLine, column: startCol)
            }

            // Tolerate TOML 1.0 local/offset date-time literals so unrelated metadata keys don't abort loading.
            if Self.looksLikeDateOrTime(token) {
                var full = token
                // Consume immediate `:MM:SS...Z` tail (e.g. `2026-12-31T12:00:00Z` or `09:00:00`).
                var tailScalars: [Unicode.Scalar] = []
                while let ch = peek(), Self.isDateTimeTailScalar(ch) {
                    tailScalars.append(ch)
                    advance()
                }
                full += String(String.UnicodeScalarView(tailScalars))
                if peek() == " ", let next = peek(offset: 1), next >= "0" && next <= "9" {
                    let savedIndex = index
                    let savedLine = line
                    let savedCol = column
                    advance()
                    var timeScalars: [Unicode.Scalar] = []
                    while let ch = peek(), Self.isDateTimeTailScalar(ch) {
                        timeScalars.append(ch)
                        advance()
                    }
                    let timePart = String(String.UnicodeScalarView(timeScalars))
                    if timePart.contains(":") {
                        full += " " + timePart
                    } else {
                        index = savedIndex
                        line = savedLine
                        column = savedCol
                    }
                }
                return .string(full)
            }

            if token.hasPrefix("0x") || token.hasPrefix("0o") || token.hasPrefix("0b") {
                return .int(try parsePrefixedInt(token, line: startLine, col: startCol))
            }
            if token.hasPrefix("+0x") || token.hasPrefix("-0x")
                || token.hasPrefix("+0o") || token.hasPrefix("-0o")
                || token.hasPrefix("+0b") || token.hasPrefix("-0b")
            {
                throw error("Signs are not allowed on prefixed integer '\(token)'", line: startLine, column: startCol)
            }

            let isFloat = token.contains(".") || token.contains("e") || token.contains("E")
            if isFloat {
                return .double(try parseFloat(token, line: startLine, col: startCol))
            }
            return .int(try parseDecimalInt(token, line: startLine, col: startCol))
        }

        private static func looksLikeDateOrTime(_ token: String) -> Bool {
            let bytes = Array(token.utf8)
            // YYYY-MM-DD (optionally followed by T/t/Z/offset/time)
            if bytes.count >= 10,
                bytes[4] == UInt8(ascii: "-"),
                bytes[7] == UInt8(ascii: "-"),
                bytes[0...3].allSatisfy({ (0x30...0x39).contains($0) }),
                bytes[5...6].allSatisfy({ (0x30...0x39).contains($0) }),
                bytes[8...9].allSatisfy({ (0x30...0x39).contains($0) })
            {
                return true
            }
            // HH:MM:SS
            if bytes.count >= 5,
                bytes[2] == UInt8(ascii: ":"),
                bytes[0...1].allSatisfy({ (0x30...0x39).contains($0) }),
                bytes[3...4].allSatisfy({ (0x30...0x39).contains($0) })
            {
                return true
            }
            return false
        }

        private static func isDateTimeTailScalar(_ ch: Unicode.Scalar) -> Bool {
            (ch >= "0" && ch <= "9")
                || ch == ":" || ch == "." || ch == "+" || ch == "-"
                || ch == "Z" || ch == "z"
        }

        private func parsePrefixedInt(_ token: String, line: Int, col: Int) throws -> Int {
            let prefix = token.prefix(2)
            let body = String(token.dropFirst(2))
            guard !body.isEmpty else {
                throw error("Missing digits after '\(prefix)'", line: line, column: col)
            }
            let radix: Int
            let isValidDigit: (Character) -> Bool
            switch prefix {
            case "0x":
                radix = 16
                isValidDigit = { $0.isHexDigit }
            case "0o":
                radix = 8
                isValidDigit = { $0 >= "0" && $0 <= "7" }
            default:
                radix = 2
                isValidDigit = { $0 == "0" || $0 == "1" }
            }
            let cleaned = try stripValidatedUnderscores(body, allowDigit: isValidDigit, line: line, col: col)
            guard let value = Int(cleaned, radix: radix) else {
                throw error("Integer '\(token)' out of range", line: line, column: col)
            }
            return value
        }

        private func parseDecimalInt(_ token: String, line: Int, col: Int) throws -> Int {
            var body = token
            var sign = ""
            if body.hasPrefix("+") || body.hasPrefix("-") {
                sign = String(body.removeFirst())
            }
            let cleaned = try stripValidatedUnderscores(
                body,
                allowDigit: { $0 >= "0" && $0 <= "9" },
                line: line,
                col: col)
            if cleaned.count > 1 && cleaned.hasPrefix("0") {
                throw error("Leading zeros are not allowed in integer '\(token)'", line: line, column: col)
            }
            guard let value = Int(sign + cleaned) else {
                throw error("Integer '\(token)' out of range", line: line, column: col)
            }
            return value
        }

        private func parseFloat(_ token: String, line: Int, col: Int) throws -> Double {
            var body = token
            var sign = ""
            if body.hasPrefix("+") || body.hasPrefix("-") {
                sign = String(body.removeFirst())
            }
            guard !body.isEmpty else {
                throw error("Invalid float '\(token)'", line: line, column: col)
            }

            let expSplit = body.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "e" || $0 == "E" })
            guard expSplit.count == 1 || expSplit.count == 2 else {
                throw error("Multiple exponents in float '\(token)'", line: line, column: col)
            }

            let mantissa = String(expSplit[0])
            let dotSplit = mantissa.split(separator: ".", omittingEmptySubsequences: false)
            guard dotSplit.count == 1 || dotSplit.count == 2 else {
                throw error("Multiple decimal points in float '\(token)'", line: line, column: col)
            }

            let intPart = try stripValidatedUnderscores(
                String(dotSplit[0]),
                allowDigit: { $0 >= "0" && $0 <= "9" },
                line: line,
                col: col)
            if intPart.count > 1 && intPart.hasPrefix("0") {
                throw error("Leading zeros are not allowed in float '\(token)'", line: line, column: col)
            }

            var rebuilt = sign + intPart
            if dotSplit.count == 2 {
                let fracPart = try stripValidatedUnderscores(
                    String(dotSplit[1]),
                    allowDigit: { $0 >= "0" && $0 <= "9" },
                    line: line,
                    col: col)
                rebuilt += ".\(fracPart)"
            }

            if expSplit.count == 2 {
                var expBody = String(expSplit[1])
                var expSign = ""
                if expBody.hasPrefix("+") || expBody.hasPrefix("-") {
                    expSign = String(expBody.removeFirst())
                }
                let expDigits = try stripValidatedUnderscores(
                    expBody,
                    allowDigit: { $0 >= "0" && $0 <= "9" },
                    line: line,
                    col: col)
                rebuilt += "e\(expSign)\(expDigits)"
            }

            guard let value = Double(rebuilt), value.isFinite else {
                throw error("Invalid float '\(token)'", line: line, column: col)
            }
            return value
        }

        private func stripValidatedUnderscores(
            _ raw: String,
            allowDigit: (Character) -> Bool,
            line: Int,
            col: Int
        ) throws -> String {
            guard !raw.isEmpty else {
                throw error("Missing digits in numeric literal", line: line, column: col)
            }
            var result = ""
            var previousWasUnderscore = true
            let chars = Array(raw)
            for (idx, ch) in chars.enumerated() {
                if ch == "_" {
                    if previousWasUnderscore || idx == chars.count - 1 {
                        throw error("Invalid underscore placement in numeric literal '\(raw)'", line: line, column: col)
                    }
                    previousWasUnderscore = true
                } else if allowDigit(ch) {
                    result.append(ch)
                    previousWasUnderscore = false
                } else {
                    throw error("Invalid character '\(ch)' in numeric literal '\(raw)'", line: line, column: col)
                }
            }
            return result
        }

        // MARK: Strings

        private mutating func parseBasicString() throws -> String {
            let startLine = line
            let startCol = column
            advance() // '"'
            var output: [Unicode.Scalar] = []
            while let ch = peek() {
                if ch == "\"" {
                    advance()
                    return String(String.UnicodeScalarView(output))
                }
                if ch == "\\" {
                    output.append(try parseEscapeSequence())
                    continue
                }
                if ch == "\n" || ch == "\r" {
                    throw error("Unescaped newline in basic string", line: line, column: column)
                }
                if Self.isDisallowedControl(ch, allowNewline: false) {
                    throw error("Unescaped control character in basic string", line: line, column: column)
                }
                output.append(ch)
                advance()
            }
            throw error("Unclosed basic string", line: startLine, column: startCol)
        }

        private mutating func parseMultilineBasicString() throws -> String {
            let startLine = line
            let startCol = column
            advance(); advance(); advance() // '"""'
            consumeImmediateNewline()

            var output: [Unicode.Scalar] = []
            while let ch = peek() {
                if ch == "\"" {
                    var quoteCount = 0
                    while peek(offset: quoteCount) == "\"" {
                        quoteCount += 1
                    }
                    if quoteCount < 3 {
                        for _ in 0..<quoteCount {
                            output.append("\"")
                            advance()
                        }
                        continue
                    }
                    if quoteCount > 5 {
                        throw error("Too many consecutive quotes in multiline basic string", line: line, column: column)
                    }
                    for _ in 0..<(quoteCount - 3) {
                        output.append("\"")
                        advance()
                    }
                    advance(); advance(); advance()
                    return String(String.UnicodeScalarView(output))
                }
                if ch == "\\" {
                    if isLineEndingBackslash() {
                        skipLineEndingBackslash()
                        continue
                    }
                    output.append(try parseEscapeSequence())
                    continue
                }
                if ch == "\r" {
                    if peek(offset: 1) == "\n" {
                        advance(); advance()
                        output.append("\n")
                        continue
                    }
                    throw error("Bare carriage return in multiline basic string", line: line, column: column)
                }
                if Self.isDisallowedControl(ch, allowNewline: true) {
                    throw error("Unescaped control character in multiline basic string", line: line, column: column)
                }
                output.append(ch)
                advance()
            }
            throw error("Unclosed multiline basic string", line: startLine, column: startCol)
        }

        private mutating func parseLiteralString() throws -> String {
            let startLine = line
            let startCol = column
            advance() // '\''
            var output: [Unicode.Scalar] = []
            while let ch = peek() {
                if ch == "'" {
                    advance()
                    return String(String.UnicodeScalarView(output))
                }
                if ch == "\n" || ch == "\r" {
                    throw error("Unescaped newline in literal string", line: line, column: column)
                }
                if Self.isDisallowedControl(ch, allowNewline: false) {
                    throw error("Unescaped control character in literal string", line: line, column: column)
                }
                output.append(ch)
                advance()
            }
            throw error("Unclosed literal string", line: startLine, column: startCol)
        }

        private mutating func parseMultilineLiteralString() throws -> String {
            let startLine = line
            let startCol = column
            advance(); advance(); advance() // "'''"
            consumeImmediateNewline()

            var output: [Unicode.Scalar] = []
            while let ch = peek() {
                if ch == "'" {
                    var quoteCount = 0
                    while peek(offset: quoteCount) == "'" {
                        quoteCount += 1
                    }
                    if quoteCount < 3 {
                        for _ in 0..<quoteCount {
                            output.append("'")
                            advance()
                        }
                        continue
                    }
                    if quoteCount > 5 {
                        throw error("Too many consecutive quotes in multiline literal string", line: line, column: column)
                    }
                    for _ in 0..<(quoteCount - 3) {
                        output.append("'")
                        advance()
                    }
                    advance(); advance(); advance()
                    return String(String.UnicodeScalarView(output))
                }
                if ch == "\r" {
                    if peek(offset: 1) == "\n" {
                        advance(); advance()
                        output.append("\n")
                        continue
                    }
                    throw error("Bare carriage return in multiline literal string", line: line, column: column)
                }
                if Self.isDisallowedControl(ch, allowNewline: true) {
                    throw error("Unescaped control character in multiline literal string", line: line, column: column)
                }
                output.append(ch)
                advance()
            }
            throw error("Unclosed multiline literal string", line: startLine, column: startCol)
        }

        private mutating func parseEscapeSequence() throws -> Unicode.Scalar {
            let escLine = line
            let escCol = column
            advance() // '\\'
            guard let code = peek() else {
                throw error("Unterminated escape sequence", line: escLine, column: escCol)
            }
            advance()
            switch code {
            case "b": return "\u{08}"
            case "t": return "\t"
            case "n": return "\n"
            case "f": return "\u{0C}"
            case "r": return "\r"
            case "\"": return "\""
            case "\\": return "\\"
            case "u": return try parseUnicodeEscape(digits: 4, line: escLine, col: escCol)
            case "U": return try parseUnicodeEscape(digits: 8, line: escLine, col: escCol)
            default:
                throw error("Invalid escape sequence '\\\(code)'", line: escLine, column: escCol)
            }
        }

        private mutating func parseUnicodeEscape(digits: Int, line: Int, col: Int) throws -> Unicode.Scalar {
            var hexScalars: [Unicode.Scalar] = []
            hexScalars.reserveCapacity(digits)
            for _ in 0..<digits {
                guard let ch = peek(), Self.isHexDigit(ch) else {
                    throw error("Expected \(digits) hex digits in Unicode escape", line: line, column: col)
                }
                hexScalars.append(ch)
                advance()
            }
            let hex = String(String.UnicodeScalarView(hexScalars))
            guard let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else {
                throw error("Invalid Unicode scalar value '\\u\(hex)'", line: line, column: col)
            }
            return scalar
        }

        private mutating func consumeImmediateNewline() {
            if peek() == "\n" {
                advance()
            } else if peek() == "\r" && peek(offset: 1) == "\n" {
                advance(); advance()
            }
        }

        private func isLineEndingBackslash() -> Bool {
            var offset = 1
            while let ch = peek(offset: offset), ch == " " || ch == "\t" {
                offset += 1
            }
            guard let next = peek(offset: offset) else { return false }
            return next == "\n" || (next == "\r" && peek(offset: offset + 1) == "\n")
        }

        private mutating func skipLineEndingBackslash() {
            advance() // '\\'
            while let ch = peek(), ch == " " || ch == "\t" || ch == "\n" || ch == "\r" {
                if ch == "\r" && peek(offset: 1) != "\n" {
                    break
                }
                advance()
            }
        }

        // MARK: Whitespace & Comments

        private mutating func consumeEndOfStatement() throws {
            skipHorizontalWhitespace()
            if peek() == "#" {
                skipComment()
            }
            guard !isAtEnd else { return }
            if peek() == "\n" {
                advance()
                return
            }
            if peek() == "\r" && peek(offset: 1) == "\n" {
                advance(); advance()
                return
            }
            throw error("Unexpected trailing content", line: line, column: column)
        }

        private mutating func skipHorizontalWhitespace() {
            while let ch = peek(), ch == " " || ch == "\t" {
                advance()
            }
        }

        private mutating func skipWhitespaceAndComments(allowNewlines: Bool) {
            while let ch = peek() {
                if ch == " " || ch == "\t" {
                    advance()
                } else if allowNewlines && ch == "\n" {
                    advance()
                } else if allowNewlines && ch == "\r" && peek(offset: 1) == "\n" {
                    advance(); advance()
                } else if ch == "#" {
                    skipComment()
                } else {
                    break
                }
            }
        }

        private mutating func skipComment() {
            while let ch = peek() {
                if ch == "\n" || ch == "\r" { break }
                advance()
            }
        }

        // MARK: Low-Level Scalar Cursor

        private var isAtEnd: Bool {
            index >= scalars.count
        }

        private func peek(offset: Int = 0) -> Unicode.Scalar? {
            let target = index + offset
            guard target >= 0, target < scalars.count else { return nil }
            return scalars[target]
        }

        @discardableResult
        private mutating func advance() -> Unicode.Scalar? {
            guard index < scalars.count else { return nil }
            let ch = scalars[index]
            index += 1
            if ch == "\n" {
                line += 1
                column = 1
            } else if ch == "\r" {
                if index < scalars.count && scalars[index] == "\n" {
                    // '\r\n' advances line on '\n'.
                } else {
                    line += 1
                    column = 1
                }
            } else {
                column += 1
            }
            return ch
        }

        private mutating func consumeIf(_ expected: Unicode.Scalar) -> Bool {
            guard peek() == expected else { return false }
            advance()
            return true
        }

        private mutating func matchWord(_ word: String) -> Bool {
            let target = Array(word.unicodeScalars)
            for (offset, expected) in target.enumerated() where peek(offset: offset) != expected {
                return false
            }
            if let after = peek(offset: target.count), Self.isBareKeyScalar(after) || after == "." {
                return false
            }
            for _ in target {
                advance()
            }
            return true
        }

        private func error(_ message: String, line: Int, column: Int) -> CompletionTOMLParseError {
            CompletionTOMLParseError(line: line, column: column, message: message)
        }

        private static func isBareKeyScalar(_ scalar: Unicode.Scalar) -> Bool {
            let val = scalar.value
            return (val >= 0x41 && val <= 0x5A) // A-Z
                || (val >= 0x61 && val <= 0x7A) // a-z
                || (val >= 0x30 && val <= 0x39) // 0-9
                || scalar == "_"
                || scalar == "-"
        }

        private static func isNumberTokenScalar(_ scalar: Unicode.Scalar) -> Bool {
            let val = scalar.value
            return (val >= 0x30 && val <= 0x39)
                || (val >= 0x41 && val <= 0x5A)
                || (val >= 0x61 && val <= 0x7A)
                || scalar == "_"
                || scalar == "+"
                || scalar == "-"
                || scalar == "."
        }

        private static func isHexDigit(_ scalar: Unicode.Scalar) -> Bool {
            let val = scalar.value
            return (val >= 0x30 && val <= 0x39)
                || (val >= 0x41 && val <= 0x46)
                || (val >= 0x61 && val <= 0x66)
        }

        private static func isDisallowedControl(_ scalar: Unicode.Scalar, allowNewline: Bool) -> Bool {
            let val = scalar.value
            if scalar == "\t" { return false }
            if allowNewline && scalar == "\n" { return false }
            return val <= 0x1F || val == 0x7F
        }
    }
}
