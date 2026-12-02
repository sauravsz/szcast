import Foundation

/// Represents one KeeSZ vault entry for browsing, searching, and live inspector rendering.
struct KeeSZEntry: Identifiable, Hashable, Sendable {
    struct CustomField: Hashable, Sendable {
        var key: String
        var value: String
        var isProtected: Bool
    }

    struct AttachmentSummary: Hashable, Sendable {
        var filename: String
        var byteCount: Int
    }

    var id: String { uuid ?? path }
    let path: String
    var title: String
    var username: String
    var password: String
    var url: String
    var notes: String
    var uuid: String?
    var group: String?
    var groupUUID: UUID?
    var customFields: [CustomField]
    var attachments: [AttachmentSummary]
    var tags: [String]
    var isFavorite: Bool
    var isInRecycleBin: Bool
    var totpConfig: KdbxTotpParser.Config?
    var historyCount: Int
    var creationTime: Date?
    var lastModificationTime: Date?

    init(
        path: String,
        title: String = "",
        username: String = "",
        password: String = "",
        url: String = "",
        notes: String = "",
        uuid: String? = nil,
        group: String? = nil,
        groupUUID: UUID? = nil,
        customFields: [CustomField] = [],
        attachments: [AttachmentSummary] = [],
        tags: [String] = [],
        isFavorite: Bool = false,
        isInRecycleBin: Bool = false,
        totpConfig: KdbxTotpParser.Config? = nil,
        historyCount: Int = 0,
        creationTime: Date? = nil,
        lastModificationTime: Date? = nil
    ) {
        self.path = path
        self.title = title.isEmpty ? (path.components(separatedBy: "/").last ?? path) : title
        self.username = username
        self.password = password
        self.url = url
        self.notes = notes
        self.uuid = uuid
        self.group = group
        self.groupUUID = groupUUID
        self.customFields = customFields
        self.attachments = attachments
        self.tags = tags
        self.isFavorite = isFavorite
        self.isInRecycleBin = isInRecycleBin
        self.totpConfig = totpConfig
        self.historyCount = historyCount
        self.creationTime = creationTime
        self.lastModificationTime = lastModificationTime
    }
}
