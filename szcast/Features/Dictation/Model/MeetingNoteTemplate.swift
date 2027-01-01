import Foundation

enum MeetingAIAutonomy: String, Codable, CaseIterable, Identifiable, Sendable {
    case strictToNotes
    case balanced
    case comprehensive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .strictToNotes: "Strict (My Thoughts)"
        case .balanced: "Balanced"
        case .comprehensive: "Comprehensive"
        }
    }

    var summary: String {
        switch self {
        case .strictToNotes: "Expands only what you jotted down in My Thoughts using transcript facts."
        case .balanced: "Blends your My Thoughts priorities with key decisions and action items from the transcript."
        case .comprehensive: "Captures full topic-by-topic takeaways, decisions, owners, and open questions."
        }
    }

    var promptDirective: String {
        switch self {
        case .strictToNotes:
            return "Anchor strictly on the user's manual 'My Thoughts' notes; "
                + "clarify and fill missing details from the transcript without inventing extra topics."
        case .balanced:
            return "Treat the user's 'My Thoughts' as primary priorities, "
                + "then synthesize key decisions, takeaways, and action items from the full transcript."
        case .comprehensive:
            return "Produce a thorough, topic-organized synthesis of the entire transcript "
                + "while preserving and elevating any points from 'My Thoughts'."
        }
    }
}

enum NotetakerMaxDuration: Int, Codable, CaseIterable, Identifiable, Sendable {
    case thirtyMinutes = 30
    case oneHour = 60
    case twoHours = 120
    case threeHours = 180
    case unlimited = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .thirtyMinutes: "30 minutes"
        case .oneHour: "1 hour"
        case .twoHours: "2 hours"
        case .threeHours: "3 hours"
        case .unlimited: "Unlimited"
        }
    }

    var seconds: TimeInterval? {
        rawValue > 0 ? TimeInterval(rawValue * 60) : nil
    }
}

/// Hardcoded Executive Brief format — Notetaker no longer exposes selectable templates.
struct MeetingNoteTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var icon: String
    var summary: String
    var sections: [String]
    var guidance: String
    var isBuiltIn: Bool

    static let defaultTemplate = MeetingNoteTemplate(
        id: "default",
        name: "Executive Brief",
        icon: "doc.text",
        summary: "Topic-grouped summary, decisions, action items with owners, and open questions.",
        sections: ["Overview", "Key Takeaways", "Decisions", "Action Items", "Open Questions"],
        guidance: "Use clean ## section headings, crisp factual bullets, **bold** key terms and owners, "
            + "and never wrap labels in raw asterisks like **TITLE:** or **SUMMARY**.",
        isBuiltIn: true
    )
}
