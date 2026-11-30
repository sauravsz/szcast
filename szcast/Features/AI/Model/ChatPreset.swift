import Foundation

/// A saved way to start a chat: its own instructions, and optionally its own model and tools.
struct ChatPreset: Codable, Hashable, Identifiable, Sendable {
    static let sfSymbol = "text.bubble"

    /// What a started chat keeps of its preset, and the tools it last sent with.
    struct Stamp: Codable, Equatable, Sendable {
        let presetID: UUID
        let name: String
        let symbol: String
        let instructions: String
        var userContext: String?
        var toolScope: ChatToolScope
        var model: AIModelSelection?
        var webSearchEnabled: Bool?
        var artifactsEnabled: Bool
        var agentModeEnabled: Bool
        var preferredWorkDirectoryPath: String?

        init(
            presetID: UUID,
            name: String,
            symbol: String,
            instructions: String,
            userContext: String? = nil,
            toolScope: ChatToolScope = ChatToolScope(),
            model: AIModelSelection? = nil,
            webSearchEnabled: Bool? = nil,
            artifactsEnabled: Bool = false,
            agentModeEnabled: Bool = false,
            preferredWorkDirectoryPath: String? = nil
        ) {
            self.presetID = presetID
            self.name = name
            self.symbol = symbol
            self.instructions = instructions
            self.userContext = userContext
            self.toolScope = toolScope
            self.model = model
            self.webSearchEnabled = webSearchEnabled
            self.artifactsEnabled = artifactsEnabled
            self.agentModeEnabled = agentModeEnabled
            self.preferredWorkDirectoryPath = preferredWorkDirectoryPath
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            presetID = try container.decode(UUID.self, forKey: .presetID)
            name = try container.decode(String.self, forKey: .name)
            symbol = try container.decode(String.self, forKey: .symbol)
            instructions = try container.decode(String.self, forKey: .instructions)
            userContext = try container.decodeIfPresent(String.self, forKey: .userContext)
            toolScope = try container.decodeIfPresent(ChatToolScope.self, forKey: .toolScope) ?? ChatToolScope()
            model = try container.decodeIfPresent(AIModelSelection.self, forKey: .model)
            webSearchEnabled = try container.decodeIfPresent(Bool.self, forKey: .webSearchEnabled)
            artifactsEnabled = try container.decodeIfPresent(Bool.self, forKey: .artifactsEnabled) ?? false
            agentModeEnabled = try container.decodeIfPresent(Bool.self, forKey: .agentModeEnabled) ?? false
            preferredWorkDirectoryPath = try container.decodeIfPresent(String.self, forKey: .preferredWorkDirectoryPath)
        }

        var effectiveInstructions: String {
            guard let ctx = userContext?.trimmingCharacters(in: .whitespacesAndNewlines), !ctx.isEmpty else {
                return instructions
            }
            return """
            \(instructions)

            ## User Context & Guidelines:
            \(ctx)
            """
        }
    }

    let id: UUID
    var name: String
    var slug: String?
    var iconSymbol: String?
    var instructions: String
    var userContext: String?
    /// Nil follows AI Chat's default model.
    var model: AIModelSelection?
    var toolScope: ChatToolScope
    var webSearchEnabled: Bool?
    var artifactsEnabled: Bool
    var agentModeEnabled: Bool
    var preferredWorkDirectoryPath: String?
    var createdAt: Date

    var resolvedSlug: String {
        let trimmed = slug?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ChatPrompt.normalizedSlug(trimmed.isEmpty ? name : trimmed)
    }

    init(
        id: UUID = UUID(),
        name: String,
        slug: String? = nil,
        iconSymbol: String? = nil,
        instructions: String,
        userContext: String? = nil,
        model: AIModelSelection? = nil,
        toolScope: ChatToolScope = ChatToolScope(),
        webSearchEnabled: Bool? = nil,
        artifactsEnabled: Bool = false,
        agentModeEnabled: Bool = false,
        preferredWorkDirectoryPath: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.iconSymbol = iconSymbol
        self.instructions = instructions
        self.userContext = userContext
        self.model = model
        self.toolScope = toolScope
        self.webSearchEnabled = webSearchEnabled
        self.artifactsEnabled = artifactsEnabled
        self.agentModeEnabled = agentModeEnabled
        self.preferredWorkDirectoryPath = preferredWorkDirectoryPath
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        slug = try container.decodeIfPresent(String.self, forKey: .slug)
        iconSymbol = try container.decodeIfPresent(String.self, forKey: .iconSymbol)
        instructions = try container.decode(String.self, forKey: .instructions)
        userContext = try container.decodeIfPresent(String.self, forKey: .userContext)
        model = try container.decodeIfPresent(AIModelSelection.self, forKey: .model)
        toolScope = try container.decodeIfPresent(ChatToolScope.self, forKey: .toolScope) ?? ChatToolScope()
        webSearchEnabled = try container.decodeIfPresent(Bool.self, forKey: .webSearchEnabled)
        artifactsEnabled = try container.decodeIfPresent(Bool.self, forKey: .artifactsEnabled) ?? false
        agentModeEnabled = try container.decodeIfPresent(Bool.self, forKey: .agentModeEnabled) ?? false
        preferredWorkDirectoryPath = try container.decodeIfPresent(String.self, forKey: .preferredWorkDirectoryPath)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    var symbol: String { iconSymbol ?? Self.sfSymbol }

    var fullInstructions: String {
        guard let ctx = userContext?.trimmingCharacters(in: .whitespacesAndNewlines), !ctx.isEmpty else {
            return instructions
        }
        return """
        \(instructions)

        ## User Context & Guidelines:
        \(ctx)
        """
    }

    var stamp: Stamp {
        Stamp(
            presetID: id,
            name: name,
            symbol: symbol,
            instructions: instructions,
            userContext: userContext,
            toolScope: toolScope,
            model: model,
            webSearchEnabled: webSearchEnabled,
            artifactsEnabled: artifactsEnabled,
            agentModeEnabled: agentModeEnabled,
            preferredWorkDirectoryPath: preferredWorkDirectoryPath
        )
    }

    static func precedes(_ lhs: ChatPreset, _ rhs: ChatPreset) -> Bool {
        lhs.createdAt != rhs.createdAt
            ? lhs.createdAt < rhs.createdAt
            : lhs.id.uuidString < rhs.id.uuidString
    }
}

enum ChatPresetError: Error, LocalizedError, Equatable {
    case emptyName
    case emptyInstructions
    case invalidCharacter
    case storageUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyName: return String(localized: "Give the preset a name.")
        case .emptyInstructions: return String(localized: "Tell the model what these chats are for.")
        case .invalidCharacter:
            return String(localized: "The name contains a character szcast can't store.")
        case .storageUnavailable: return String(localized: "szcast couldn't save to its presets file.")
        }
    }
}
