import Foundation

struct CustomWord: Codable, Identifiable, Sendable, Hashable {
    var id: UUID
    var canonical: String
    var aliases: [String]
    var category: String
    var isAutoLearned: Bool
    var createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case canonical
        case aliases
        case category
        case isAutoLearned
        case createdAt
    }

    init(
        id: UUID = UUID(),
        canonical: String,
        aliases: [String] = [],
        category: String = "general",
        isAutoLearned: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.canonical = canonical
        self.aliases = aliases
        self.category = category
        self.isAutoLearned = isAutoLearned
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.canonical = try container.decode(String.self, forKey: .canonical)
        self.aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.category = try container.decodeIfPresent(String.self, forKey: .category) ?? "general"
        self.isAutoLearned = try container.decodeIfPresent(Bool.self, forKey: .isAutoLearned) ?? false
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}
