import Foundation

/// Per-chat workspace configuration for native Agent Mode.
struct ChatAgentConfiguration: Codable, Equatable, Hashable, Sendable {
    var isEnabled: Bool = false
    var workDirectoryPath: String?
    /// Nil inherits `AISettingsStore.agentMemoryEnabled` (opt-in false by default).
    var memoryEnabled: Bool?
    var webSearchEnabled: Bool = false

    var workDirectoryURL: URL? {
        guard let workDirectoryPath, !workDirectoryPath.isEmpty else { return nil }
        return URL(fileURLWithPath: workDirectoryPath, isDirectory: true)
    }

    init(
        isEnabled: Bool = false,
        workDirectoryPath: String? = nil,
        memoryEnabled: Bool? = nil,
        webSearchEnabled: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.workDirectoryPath = workDirectoryPath
        self.memoryEnabled = memoryEnabled
        self.webSearchEnabled = webSearchEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        workDirectoryPath = try container.decodeIfPresent(String.self, forKey: .workDirectoryPath)
        memoryEnabled = try container.decodeIfPresent(Bool.self, forKey: .memoryEnabled)
        webSearchEnabled = try container.decodeIfPresent(Bool.self, forKey: .webSearchEnabled) ?? false
    }
}

/// Interactive clarification prompt surfaced when Agent Mode invokes `AskUserQuestion`.
struct AgentQuestionPrompt: Identifiable, Equatable, Sendable {
    struct Option: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let description: String?
    }

    let id: UUID
    let chatID: UUID
    let question: String
    let options: [Option]
    let allowMultiple: Bool
    let allowCustomText: Bool
}

enum AgentSubagentMode: String, Codable, Equatable, Sendable {
    case explore
    case generalPurpose = "general-purpose"

    init(parsing raw: String?) {
        let normalized = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if normalized == "explore" || normalized == "readonly" || normalized == "read-only" {
            self = .explore
        } else {
            self = .generalPurpose
        }
    }
}
