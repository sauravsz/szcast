import Foundation

/// Pure-Foundation normalizer and inline helper for Notetaker Markdown output.
///
/// Cleans messy and legacy LLM summaries (for example `**TITLE:**`, `**SUMMARY**`,
/// `- **Overview**`, `- *Current pain points*:`, and unbalanced `*`/`**` markers)
/// so views render clean structure with zero leaked syntax.
enum NotetakerMarkdownParser {
    struct NormalizedSummary: Equatable, Sendable {
        var title: String
        var summary: String
        var actionItems: [String]
        var decisions: [String]
        var openQuestions: [String]
    }

    private enum SectionKind {
        case none
        case summary
        case actions
        case decisions
        case questions
    }

    private static let placeholderItems: Set<String> = [
        "none", "none.", "n/a", "n/a.", "na", "nil", "tbd", "no items",
        "no action items", "no decisions", "no open questions", "nothing", "—"
    ]

    private static let safeLinkSchemes: Set<String> = ["http", "https", "mailto"]
    private static let timestampRegex = try? NSRegularExpression(pattern: #"\[(\d{1,2}:\d{2}(?::\d{2})?)\]"#)
    private static let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#)
    private static let boldPaddingRegex = try? NSRegularExpression(
        pattern: #"\*\*\s+([^*]+?)\s*\*\*|\*\*([^*]+?)\s+\*\*"#
    )

    // MARK: - Structured AI Output Parsing

    /// Parses structured LLM output while gracefully handling bold/heading section labels
    /// and legacy formats such as `**TITLE:**`, `**SUMMARY**`, and `## Action Items`.
    static func normalizeStructuredOutput(_ raw: String, fallbackTitle: String) -> NormalizedSummary {
        let unwrapped = unwrapOuterMarkdownFence(raw)
        var title = fallbackTitle
        var summaryLines: [String] = []
        var actions: [String] = []
        var decisions: [String] = []
        var openQuestions: [String] = []
        var section: SectionKind = .none
        var inCodeFence = false

        let lines = unwrapped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isFenceLine(trimmed) {
                inCodeFence.toggle()
                if section == .none || section == .summary {
                    summaryLines.append(line)
                }
                continue
            }

            if !inCodeFence, let header = matchTopLevelSection(trimmed) {
                switch header.kind {
                case .title:
                    let cleanTitle = stripOuterFormatting(header.remainder)
                    if !cleanTitle.isEmpty { title = cleanTitle }
                    section = .none
                case .summary:
                    section = .summary
                    if !header.remainder.isEmpty {
                        summaryLines.append(header.remainder)
                    }
                case .actions:
                    section = .actions
                    if !header.remainder.isEmpty {
                        appendStructuredItem(header.remainder, into: &actions)
                    }
                case .decisions:
                    section = .decisions
                    if !header.remainder.isEmpty {
                        appendStructuredItem(header.remainder, into: &decisions)
                    }
                case .questions:
                    section = .questions
                    if !header.remainder.isEmpty {
                        appendStructuredItem(header.remainder, into: &openQuestions)
                    }
                }
                continue
            }

            switch section {
            case .none, .summary:
                summaryLines.append(line)
            case .actions:
                if !trimmed.isEmpty { appendStructuredItem(trimmed, into: &actions) }
            case .decisions:
                if !trimmed.isEmpty { appendStructuredItem(trimmed, into: &decisions) }
            case .questions:
                if !trimmed.isEmpty { appendStructuredItem(trimmed, into: &openQuestions) }
            }
        }

        let cleanedSummary = normalizeForDisplay(summaryLines.joined(separator: "\n"))
        return NormalizedSummary(
            title: title,
            summary: cleanedSummary,
            actionItems: deduplicated(actions),
            decisions: deduplicated(decisions),
            openQuestions: deduplicated(openQuestions)
        )
    }

    // MARK: - Display Normalization (New & Legacy Saved Notes)

    /// Rewrites legacy raw-markdown quirks into clean CommonMark ready for `MarkdownBlock.parse`.
    static func normalizeForDisplay(_ raw: String) -> String {
        let unwrapped = unwrapOuterMarkdownFence(raw)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")

        let rawLines = unwrapped.components(separatedBy: "\n")
        var output: [String] = []
        var inCodeFence = false
        var seenContent = false
        var promotedChildDedent = 0

        for (index, rawLine) in rawLines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if isFenceLine(trimmed) {
                inCodeFence.toggle()
                promotedChildDedent = 0
                output.append(rawLine)
                seenContent = true
                continue
            }

            if inCodeFence {
                output.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                promotedChildDedent = 0
                if let last = output.last, !last.isEmpty {
                    output.append("")
                }
                continue
            }

            // Drop leading metadata banners like `**TITLE:** ...` and `**SUMMARY**`.
            if !seenContent, let top = matchTopLevelSection(trimmed) {
                if top.kind == .title {
                    continue
                }
                if top.kind == .summary {
                    if !top.remainder.isEmpty {
                        output.append(normalizeInline(top.remainder))
                        seenContent = true
                    }
                    continue
                }
            }

            if let header = matchTopLevelSection(trimmed), header.kind == .summary, header.remainder.isEmpty {
                promotedChildDedent = 0
                continue
            }

            let rawIndent = leadingSpaceCount(rawLine)
            let effectiveLine: String
            if promotedChildDedent > 0 {
                if rawIndent >= promotedChildDedent {
                    effectiveLine = String(rawLine.dropFirst(promotedChildDedent))
                } else {
                    promotedChildDedent = 0
                    effectiveLine = rawLine
                }
            } else {
                effectiveLine = rawLine
            }

            // Keep tables and horizontal rules intact while cleaning inline quirks in table cells.
            if isHorizontalRule(trimmed) {
                promotedChildDedent = 0
                output.append("---")
                seenContent = true
                continue
            }
            if trimmed.contains("|"), isLikelyTableLine(trimmed, index: index, lines: rawLines) {
                promotedChildDedent = 0
                output.append(normalizeTableLine(effectiveLine))
                seenContent = true
                continue
            }

            // Preserve explicit ATX headings and normalize their inline content.
            if let heading = parseATXHeading(trimmed) {
                promotedChildDedent = 0
                appendBlankLineIfNeeded(&output)
                let hashes = String(repeating: "#", count: heading.level)
                output.append("\(hashes) \(normalizeInline(heading.text))")
                seenContent = true
                continue
            }

            // Preserve blockquotes while normalizing the quoted text.
            if trimmed.hasPrefix(">") {
                let indent = leadingSpaceCount(effectiveLine)
                let rest = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                let prefix = String(repeating: " ", count: indent)
                output.append(rest.isEmpty ? "\(prefix)>" : "\(prefix)> \(normalizeInline(rest))")
                seenContent = true
                continue
            }

            // Normalize bullet-wrapped bold-only section headers such as `- **Overview**`.
            let nextLine = nextNonBlank(after: index, in: rawLines)
            if rawIndent == 0, let promoted = promotedHeadingFromBoldBullet(trimmed, nextLine: nextLine) {
                appendBlankLineIfNeeded(&output)
                output.append("### \(promoted)")
                if let nextLine {
                    let childIndent = leadingSpaceCount(nextLine)
                    promotedChildDedent = childIndent >= 2 ? childIndent : 0
                } else {
                    promotedChildDedent = 0
                }
                seenContent = true
                continue
            }

            // Normalize standalone bold-only lines such as `**Overview**` or `**Current pain points:**`.
            if rawIndent == 0, let promoted = promotedHeadingFromBoldLine(trimmed) {
                promotedChildDedent = 0
                appendBlankLineIfNeeded(&output)
                output.append("## \(promoted)")
                seenContent = true
                continue
            }

            // Normalize list items (including Unicode bullets and task checkboxes).
            if let listLine = normalizeListLine(effectiveLine) {
                output.append(listLine)
                seenContent = true
                continue
            }

            output.append(normalizeInline(trimmed))
            seenContent = true
        }

        while output.last == "" { output.removeLast() }
        while output.first == "" { output.removeFirst() }
        return output.joined(separator: "\n")
    }

    // MARK: - Inline Normalization & Helpers

    /// Repairs padded emphasis (`**foo **`) and removes genuinely unpaired `*`/`**` markers
    /// outside code spans so raw markdown asterisks never leak into rendered text.
    static func normalizeInline(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        let segments = splitCodeSpans(input)
        return segments.map { segment in
            guard !segment.isCode else { return segment.text }
            var text = trimEmphasisInnerPadding(segment.text)
            text = removeUnpairedMarkers(text, marker: "**")
            text = removeUnpairedSingleAsterisks(text)
            return text
        }.joined()
    }

    /// Parses normalized inline Markdown into an `AttributedString` with safe links only.
    static func inlineAttributedString(_ text: String) -> AttributedString {
        let normalized = normalizeInline(text)
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        options.failurePolicy = .returnPartiallyParsedIfPossible
        guard var attributed = try? AttributedString(markdown: normalized, options: options) else {
            return AttributedString(stripInlineSyntax(normalized))
        }
        // Strip unsafe URL schemes (match ChatMarkdownRenderer security rule).
        let runsToSanitize = attributed.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let link = run.link else { return nil }
            let scheme = link.scheme?.lowercased() ?? ""
            return safeLinkSchemes.contains(scheme) ? nil : run.range
        }
        for range in runsToSanitize {
            attributed[range].link = nil
        }
        return attributed
    }

    /// Single-line plain-text preview for Past Notes rows with all Markdown syntax stripped.
    static func plainTextPreview(_ markdown: String, maxLength: Int = 160) -> String {
        let normalized = normalizeForDisplay(markdown)
        var parts: [String] = []
        var inCodeFence = false
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isFenceLine(trimmed) {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence || trimmed.isEmpty || isHorizontalRule(trimmed) { continue }
            var clean = trimmed
            if let heading = parseATXHeading(clean) {
                clean = heading.text
            }
            clean = stripListPrefix(clean)
            if clean.hasPrefix(">") {
                clean = String(clean.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if clean.hasPrefix("|"), clean.hasSuffix("|") {
                if clean.contains("---") { continue }
                clean = clean.replacingOccurrences(of: "|", with: " ")
            }
            clean = stripInlineSyntax(clean)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { parts.append(clean) }
            if parts.joined(separator: " ").count >= maxLength + 40 { break }
        }
        let collapsed = parts
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > maxLength else { return collapsed }
        let idx = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        return String(collapsed[..<idx]).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Splits `**Alice**: Send pricing sheet` or `Alice: Send pricing sheet` into owner and task body.
    static func splitOwnerAndBody(_ text: String) -> (owner: String?, body: String) {
        let cleaned = normalizeInline(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return (nil, "") }

        // Pattern 1: **Owner**: body or **Owner:** body
        if cleaned.hasPrefix("**"),
           let close = cleaned.range(
               of: "**",
               range: cleaned.index(cleaned.startIndex, offsetBy: 2)..<cleaned.endIndex
           )
        {
            let inner = String(cleaned[cleaned.index(cleaned.startIndex, offsetBy: 2)..<close.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let after = String(cleaned[close.upperBound...]).trimmingCharacters(in: .whitespaces)
            if inner.hasSuffix(":"), !after.isEmpty {
                let owner = String(inner.dropLast()).trimmingCharacters(in: .whitespaces)
                if isPlausibleOwner(owner) { return (owner, after) }
            }
            if after.hasPrefix(":") {
                let body = String(after.dropFirst()).trimmingCharacters(in: .whitespaces)
                if isPlausibleOwner(inner), !body.isEmpty { return (inner, body) }
            }
        }

        // Pattern 2: Plain Owner: body (skip URLs like https://...)
        if let colon = cleaned.range(of: ":") {
            let candidate = String(cleaned[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            let after = String(cleaned[colon.upperBound...])
            if !after.hasPrefix("//"), !after.hasPrefix("/"),
               isPlausibleOwner(candidate)
            {
                let body = after.trimmingCharacters(in: .whitespaces)
                if !body.isEmpty { return (candidate, body) }
            }
        }

        return (nil, cleaned)
    }

    /// Extracts unique `[MM:SS]` or `[H:MM:SS]` timestamp citations in appearance order.
    static func extractTimestamps(from text: String, limit: Int = 6) -> [String] {
        guard let regex = timestampRegex else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var seen = Set<String>()
        var result: [String] = []
        for match in matches where match.numberOfRanges > 1 {
            let group = match.range(at: 1)
            guard group.location != NSNotFound else { continue }
            let stamp = nsText.substring(with: group)
            if seen.insert(stamp).inserted {
                result.append(stamp)
                if result.count >= limit { break }
            }
        }
        return result
    }

    /// Counts whitespace-delimited words for My Thoughts and header metadata.
    static func wordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    // MARK: - Private Line Classifiers

    private enum TopSection {
        case title, summary, actions, decisions, questions
    }

    private static func matchTopLevelSection(_ trimmed: String) -> (kind: TopSection, remainder: String)? {
        // Strip leading hashes, bullet marker, and wrapping bold/italic asterisks.
        var candidate = trimmed
        while candidate.hasPrefix("#") { candidate.removeFirst() }
        candidate = candidate.trimmingCharacters(in: .whitespaces)

        var unwrapped = candidate
        // Handle `**LABEL:** remainder` and `**LABEL**: remainder`.
        if unwrapped.hasPrefix("**"),
           let close = unwrapped.range(of: "**", range: unwrapped.index(unwrapped.startIndex, offsetBy: 2)..<unwrapped.endIndex)
        {
            let head = String(unwrapped[unwrapped.index(unwrapped.startIndex, offsetBy: 2)..<close.lowerBound])
            let tail = String(unwrapped[close.upperBound...])
            unwrapped = head + tail
        }
        let trimmedLabel = unwrapped.trimmingCharacters(in: .whitespaces)
        let upper = trimmedLabel.uppercased()

        let mappings: [(prefixes: [String], kind: TopSection)] = [
            (["TITLE:", "TITLE :"], .title),
            (["SUMMARY:", "SUMMARY :"], .summary),
            (["ACTION ITEMS:", "ACTION ITEMS :", "NEXT STEPS:", "NEXT STEPS :"], .actions),
            (["DECISIONS:", "DECISIONS :", "KEY DECISIONS:", "KEY DECISIONS :"], .decisions),
            (["OPEN QUESTIONS:", "OPEN QUESTIONS :"], .questions)
        ]
        for mapping in mappings {
            for prefix in mapping.prefixes where upper.hasPrefix(prefix) {
                let remainder = String(trimmedLabel.dropFirst(prefix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " *"))
                return (mapping.kind, remainder)
            }
        }

        // Exact bare header labels like `**SUMMARY**`, `## Summary`, `ACTION ITEMS`.
        let bare = stripOuterFormatting(trimmedLabel).uppercased()
        switch bare {
        case "SUMMARY", "EXECUTIVE SUMMARY": return (.summary, "")
        case "ACTION ITEMS", "NEXT STEPS": return (.actions, "")
        case "DECISIONS", "KEY DECISIONS": return (.decisions, "")
        case "OPEN QUESTIONS": return (.questions, "")
        default: return nil
        }
    }

    private static func appendStructuredItem(_ line: String, into list: inout [String]) {
        var clean = stripListPrefix(line)
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        clean = normalizeInline(clean)
        guard !clean.isEmpty else { return }
        let lowered = stripInlineSyntax(clean).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !placeholderItems.contains(lowered) else { return }
        list.append(clean)
    }

    private static func deduplicated(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            let key = item.lowercased()
            if seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }

    private static func unwrapOuterMarkdownFence(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return raw }
        let lines = trimmed.components(separatedBy: "\n")
        guard lines.count >= 3 else { return raw }
        let opener = lines[0].trimmingCharacters(in: .whitespaces).lowercased()
        let closer = lines[lines.count - 1].trimmingCharacters(in: .whitespaces)
        guard opener == "```markdown" || opener == "```md" || opener == "```",
              closer == "```"
        else { return raw }
        return lines.dropFirst().dropLast().joined(separator: "\n")
    }

    private static func isFenceLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { !$0.isWhitespace }
        guard compact.count >= 3, let ch = compact.first, "-*_".contains(ch) else { return false }
        return compact.allSatisfy { $0 == ch }
    }

    private static func isLikelyTableLine(_ trimmed: String, index: Int, lines: [String]) -> Bool {
        if index + 1 < lines.count, isTableDelimiter(lines[index + 1]) { return true }
        if index > 0, isTableDelimiter(lines[index - 1]) { return true }
        if isTableDelimiter(trimmed) { return true }
        return trimmed.hasPrefix("|") && trimmed.filter { $0 == "|" }.count >= 2
    }

    private static func isTableDelimiter(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return false }
        let cells = trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return !core.isEmpty && core.allSatisfy { $0 == "-" }
        }
    }

    private static func normalizeTableLine(_ line: String) -> String {
        guard !isTableDelimiter(line) else { return line.trimmingCharacters(in: .whitespaces) }
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map { part in
            let text = String(part).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? "" : " \(normalizeInline(text)) "
        }
        return parts.joined(separator: "|").trimmingCharacters(in: .whitespaces)
    }

    private static func parseATXHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let level = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let after = trimmed.dropFirst(level)
        guard after.first == " " else { return nil }
        let body = after.trimmingCharacters(in: .whitespaces)
        return body.isEmpty ? nil : (level, stripOuterClosingHashes(body))
    }

    private static func stripOuterClosingHashes(_ text: String) -> String {
        let trailing = text.reversed().prefix { $0 == "#" }.count
        guard trailing > 0, trailing < text.count else { return text }
        let checkIdx = text.index(text.endIndex, offsetBy: -trailing - 1)
        guard text[checkIdx] == " " else { return text }
        return text.dropLast(trailing).trimmingCharacters(in: .whitespaces)
    }

    private static func promotedHeadingFromBoldBullet(_ trimmed: String, nextLine: String?) -> String? {
        guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") else {
            return nil
        }
        let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        guard let title = exactBoldLabel(body) else { return nil }
        guard title.count <= 64 else { return nil }
        // Only promote if followed by an indented sub-bullet or a non-list line (not another bold header).
        if let nextLine {
            let nextIndent = leadingSpaceCount(nextLine)
            let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
            if nextIndent >= 2 { return title }
            if nextTrimmed.hasPrefix("- ") || nextTrimmed.hasPrefix("* ") { return nil }
        }
        return title
    }

    private static func promotedHeadingFromBoldLine(_ trimmed: String) -> String? {
        guard let title = exactBoldLabel(trimmed), title.count <= 72 else { return nil }
        return title
    }

    /// Matches `**Heading**` or `**Heading:**` or `**Heading**:` with no trailing prose.
    private static func exactBoldLabel(_ text: String) -> String? {
        guard text.hasPrefix("**"), text.count > 4 else { return nil }
        let innerStart = text.index(text.startIndex, offsetBy: 2)
        guard let close = text.range(of: "**", range: innerStart..<text.endIndex) else { return nil }
        let after = String(text[close.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard after.isEmpty || after == ":" else { return nil }
        var title = String(text[innerStart..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
        if title.hasSuffix(":") {
            title = String(title.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return title.isEmpty ? nil : title
    }

    private static func normalizeListLine(_ rawLine: String) -> String? {
        let indent = leadingSpaceCount(rawLine)
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        let normalizedIndent = String(repeating: " ", count: indent)

        let unicodeBullets = ["• ", "◦ ", "▪ ", "– ", "— "]
        for bullet in unicodeBullets where trimmed.hasPrefix(bullet) {
            let body = String(trimmed.dropFirst(bullet.count))
            return "\(normalizedIndent)- \(normalizeInline(body))"
        }

        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            let body = String(trimmed.dropFirst(2))
            if body.hasPrefix("[ ] ") || body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
                let mark = body.prefix(4).lowercased()
                let rest = String(body.dropFirst(4))
                return "\(normalizedIndent)- \(mark)\(normalizeInline(rest))"
            }
            return "\(normalizedIndent)- \(normalizeInline(body))"
        }

        let digits = trimmed.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 4 {
            let rest = trimmed.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                let delim = rest.first ?? "."
                let body = String(rest.dropFirst(2))
                return "\(normalizedIndent)\(digits)\(delim) \(normalizeInline(body))"
            }
        }
        return nil
    }

    private static func stripListPrefix(_ line: String) -> String {
        var result = line.trimmingCharacters(in: .whitespaces)
        let prefixes = ["- [ ] ", "- [x] ", "- [X] ", "[ ] ", "[x] ", "[X] ", "- ", "* ", "• ", "◦ ", "▪ ", "+ "]
        for prefix in prefixes where result.hasPrefix(prefix) {
            result = String(result.dropFirst(prefix.count))
            break
        }
        let digits = result.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 4 {
            let rest = result.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                result = String(rest.dropFirst(2))
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    private static func stripOuterFormatting(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        while value.hasPrefix("**") && value.hasSuffix("**") && value.count > 4 {
            value = String(value.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        while value.hasPrefix("*") && value.hasSuffix("*") && value.count > 2 {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if value.hasSuffix(":") {
            value = String(value.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    private static func stripInlineSyntax(_ text: String) -> String {
        var result = text
        // Convert [label](url) -> label.
        if let regex = linkRegex {
            let ns = result as NSString
            let range = NSRange(location: 0, length: ns.length)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1")
        }
        result = result.replacingOccurrences(of: "`", with: "")
        result = result.replacingOccurrences(of: "***", with: "")
        result = result.replacingOccurrences(of: "**", with: "")
        result = result.replacingOccurrences(of: "*", with: "")
        result = result.replacingOccurrences(of: "~~", with: "")
        return result
    }

    private static func isPlausibleOwner(_ candidate: String) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return false }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        guard words.count <= 4 else { return false }
        let lowered = trimmed.lowercased()
        let nonOwners = ["http", "https", "note", "context", "summary", "overview", "reason", "status", "update", "goal"]
        return !nonOwners.contains(lowered)
    }

    private static func leadingSpaceCount(_ line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private static func nextNonBlank(after index: Int, in lines: [String]) -> String? {
        guard index + 1 < lines.count else { return nil }
        for line in lines[(index + 1)...] where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            return line
        }
        return nil
    }

    private static func appendBlankLineIfNeeded(_ output: inout [String]) {
        if let last = output.last, !last.isEmpty {
            output.append("")
        }
    }

    private static func splitCodeSpans(_ text: String) -> [(isCode: Bool, text: String)] {
        var result: [(Bool, String)] = []
        var buffer = ""
        var inCode = false
        for ch in text {
            if ch == "`" {
                if inCode {
                    buffer.append(ch)
                    result.append((true, buffer))
                    buffer = ""
                    inCode = false
                } else {
                    if !buffer.isEmpty { result.append((false, buffer)) }
                    buffer = "`"
                    inCode = true
                }
            } else {
                buffer.append(ch)
            }
        }
        if !buffer.isEmpty { result.append((inCode, buffer)) }
        return result
    }

    private static func trimEmphasisInnerPadding(_ text: String) -> String {
        guard let regex = boldPaddingRegex else { return text }
        let mutable = NSMutableString(string: text)
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: mutable.length))
        for match in matches.reversed() {
            let first = match.range(at: 1)
            let second = match.range(at: 2)
            let innerRange = first.location != NSNotFound ? first : second
            guard innerRange.location != NSNotFound else { continue }
            let inner = mutable.substring(with: innerRange).trimmingCharacters(in: .whitespaces)
            mutable.replaceCharacters(in: match.range, with: "**\(inner)**")
        }
        return mutable as String
    }

    private static func removeUnpairedMarkers(_ text: String, marker: String) -> String {
        var positions: [String.Index] = []
        var searchStart = text.startIndex
        while let range = text.range(of: marker, range: searchStart..<text.endIndex) {
            positions.append(range.lowerBound)
            searchStart = range.upperBound
        }
        guard positions.count % 2 == 1, let last = positions.last else { return text }
        var result = text
        let end = result.index(last, offsetBy: marker.count)
        result.removeSubrange(last..<end)
        return result
    }

    private static func removeUnpairedSingleAsterisks(_ text: String) -> String {
        var singles: [String.Index] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "*" {
                let next = text.index(after: idx)
                let isDouble = next < text.endIndex && text[next] == "*"
                let prevIsStar = idx > text.startIndex && text[text.index(before: idx)] == "*"
                if !isDouble && !prevIsStar {
                    singles.append(idx)
                }
            }
            idx = text.index(after: idx)
        }
        guard singles.count % 2 == 1, let stray = singles.last else { return text }
        var result = text
        result.remove(at: stray)
        return result
    }
}
