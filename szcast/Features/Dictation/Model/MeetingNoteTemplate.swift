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

struct MeetingNoteTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var icon: String
    var summary: String
    var sections: [String]
    var guidance: String
    var isBuiltIn: Bool

    static let builtIn: [MeetingNoteTemplate] = [
        MeetingNoteTemplate(
            id: "default",
            name: "Executive Brief",
            icon: "doc.text",
            summary: "Topic-grouped summary, decisions, action items with owners, and open questions.",
            sections: ["Overview", "Key Takeaways", "Decisions", "Action Items", "Open Questions"],
            guidance: "Group takeaways by topic with crisp, factual bullets and clear ownership.",
            isBuiltIn: true
        ),
        MeetingNoteTemplate(
            id: "one-on-one",
            name: "1-on-1 Check-in",
            icon: "person.2",
            summary: "Wins, blockers, feedback, growth topics, and mutual commitments.",
            sections: ["Wins & Updates", "Blockers & Feedback", "Growth & Priorities", "Action Items"],
            guidance: "Highlight sentiment, coaching points, blockers needing unblock, and explicit commitments.",
            isBuiltIn: true
        ),
        MeetingNoteTemplate(
            id: "standup",
            name: "Daily Standup",
            icon: "checklist",
            summary: "Fast scan of completed work, today's focus, and blockers per speaker.",
            sections: ["Completed", "In Progress", "Blockers", "Follow-ups"],
            guidance: "Keep ultra-concise by participant or workstream; call out blockers immediately.",
            isBuiltIn: true
        ),
        MeetingNoteTemplate(
            id: "discovery",
            name: "Sales & Discovery",
            icon: "briefcase",
            summary: "Pain points, requirements, budget/timeline signals, objections, and next steps.",
            sections: ["Context & Pain Points", "Requirements", "Objections & Risks", "Next Steps"],
            guidance: "Capture exact customer quotes/needs, stakeholders, timeline, and agreed next step.",
            isBuiltIn: true
        ),
        MeetingNoteTemplate(
            id: "design-review",
            name: "Engineering & Design Review",
            icon: "hammer",
            summary: "Architecture options, trade-offs, technical decisions, and implementation tasks.",
            sections: ["Proposal & Scope", "Trade-offs & Risks", "Decisions", "Action Items", "Open Questions"],
            guidance: "Preserve exact system names, constraints, metrics, and rejected alternatives.",
            isBuiltIn: true
        ),
        MeetingNoteTemplate(
            id: "interview",
            name: "Candidate Interview",
            icon: "person.crop.rectangle",
            summary: "Role signals, strengths, gaps, notable examples, and hiring questions.",
            sections: ["Background & Strengths", "Role Signals", "Concerns & Gaps", "Open Questions"],
            guidance: "Stick strictly to observed evidence from answers; avoid unsupported judgments.",
            isBuiltIn: true
        ),
        MeetingNoteTemplate(
            id: "lecture",
            name: "Podcast, Video & Lecture",
            icon: "book.closed",
            summary: "Core thesis, mental models, frameworks, quotes, and practical takeaways.",
            sections: ["Core Thesis", "Key Concepts", "Notable Quotes", "Takeaways"],
            guidance: "Distill frameworks, step-by-step arguments, and actionable insights cleanly.",
            isBuiltIn: true
        )
    ]

    static var defaultTemplate: MeetingNoteTemplate { builtIn[0] }

    static func resolve(id: String?, custom: [MeetingNoteTemplate]) -> MeetingNoteTemplate {
        if let id, let match = (builtIn + custom).first(where: { $0.id == id }) {
            return match
        }
        return defaultTemplate
    }
}

@MainActor
@Observable
final class MeetingTemplateStore {
    let storageURL: URL
    private(set) var customTemplates: [MeetingNoteTemplate] = []

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? AppPaths.applicationSupport().appendingPathComponent("notetaker-templates.json")
        load()
    }

    var allTemplates: [MeetingNoteTemplate] {
        MeetingNoteTemplate.builtIn + customTemplates
    }

    func template(id: String?) -> MeetingNoteTemplate {
        MeetingNoteTemplate.resolve(id: id, custom: customTemplates)
    }

    func saveCustom(_ template: MeetingNoteTemplate) {
        var copy = template
        copy.isBuiltIn = false
        if let index = customTemplates.firstIndex(where: { $0.id == copy.id }) {
            customTemplates[index] = copy
        } else {
            customTemplates.append(copy)
        }
        persist()
    }

    func deleteCustom(id: String) {
        customTemplates.removeAll { $0.id == id }
        persist()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
            let decoded = try? JSONDecoder().decode([MeetingNoteTemplate].self, from: data)
        else { return }
        customTemplates = decoded
    }

    private func persist() {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(customTemplates) else { return }
        try? data.write(to: storageURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
    }
}
