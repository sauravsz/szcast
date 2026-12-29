import Foundation

/// Parses sectioned markdown summaries (`TITLE:`, `SUMMARY:`, `ACTION ITEMS:`, `DECISIONS:`, `OPEN QUESTIONS:`).
enum TranscriptSummaryParser {
    struct ParsedSections: Sendable, Equatable {
        var title: String
        var summary: String
        var actionItems: [String]
        var decisions: [String]
        var openQuestions: [String]
    }

    static func parse(
        _ raw: String,
        fallbackTitle: String,
        includeOpenQuestions: Bool = true,
        stripCheckboxBrackets: Bool = true
    ) -> ParsedSections {
        var title = fallbackTitle
        var summaryLines = [String]()
        var actions = [String]()
        var decisions = [String]()
        var openQuestions = [String]()
        enum Section { case none, summary, actions, decisions, questions }
        var section: Section = .none
        let bulletCharacters = CharacterSet(charactersIn: stripCheckboxBrackets ? "-*•[] " : "-*• ")

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let upper = trimmed.uppercased()
            if upper.hasPrefix("TITLE:") {
                let candidate = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { title = candidate }
                section = .none
            } else if upper.hasPrefix("SUMMARY:") {
                let rest = String(trimmed.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { summaryLines.append(rest) }
                section = .summary
            } else if upper.hasPrefix("ACTION ITEMS:") {
                section = .actions
            } else if upper.hasPrefix("DECISIONS:") {
                section = .decisions
            } else if includeOpenQuestions && upper.hasPrefix("OPEN QUESTIONS:") {
                section = .questions
            } else if !trimmed.isEmpty {
                let bullet = trimmed.trimmingCharacters(in: bulletCharacters)
                switch section {
                case .none, .summary:
                    summaryLines.append(trimmed)
                case .actions:
                    if bullet.lowercased() != "none", !bullet.isEmpty { actions.append(bullet) }
                case .decisions:
                    if bullet.lowercased() != "none", !bullet.isEmpty { decisions.append(bullet) }
                case .questions:
                    if bullet.lowercased() != "none", !bullet.isEmpty { openQuestions.append(bullet) }
                }
            }
        }

        return ParsedSections(
            title: title,
            summary: summaryLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
            actionItems: actions,
            decisions: decisions,
            openQuestions: openQuestions
        )
    }
}
