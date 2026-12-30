import CryptoKit
import Foundation

struct EncryptedBackup: Codable, Sendable, Equatable {
    let version: String
    let created: Date
    let configuration: Data
    let snippets: [String]
    /// Optional relative paths & folder metadata (added compatibly; absent in older archives).
    let snippetPaths: [String]?
    let snippetFolderMetadata: [String: Data]?

    init(
        version: String,
        created: Date,
        configuration: Data,
        snippets: [String],
        snippetPaths: [String]? = nil,
        snippetFolderMetadata: [String: Data]? = nil
    ) {
        self.version = version
        self.created = created
        self.configuration = configuration
        self.snippets = snippets
        self.snippetPaths = snippetPaths
        self.snippetFolderMetadata = snippetFolderMetadata
    }

    enum Failure: LocalizedError {
        case invalid, tooLarge, unavailable, incomplete

        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "Check the backup file and recovery code.")
            case .tooLarge: String(localized: "This backup exceeds the 64 MB limit.")
            case .unavailable: String(localized: "Reconnect the backup folder or choose another one.")
            case .incomplete: String(localized: "Couldn’t read all settings or snippets. No backup was saved.")
            }
        }
    }

    static let maximumSize = 64 * 1_024 * 1_024
    private static let maximumSnippets = 10_000
    private static let header = Data("szcast.encrypted.v1".utf8)
    private static let publicKeySize = 32
    private typealias Agreement = Curve25519.KeyAgreement

    static func newCode() -> String {
        Agreement.PrivateKey().rawRepresentation.base64EncodedString()
    }

    private static func privateKey(_ code: String) throws -> Agreement.PrivateKey {
        guard let data = Data(base64Encoded: code.trimmingCharacters(in: .whitespacesAndNewlines)),
            let key = try? Agreement.PrivateKey(rawRepresentation: data)
        else { throw Failure.invalid }
        return key
    }

    static func recipient(for code: String) throws -> Data {
        try privateKey(code).publicKey.rawRepresentation
    }

    func seal(to recipient: Data) throws -> Data {
        guard snippets.count <= Self.maximumSnippets else { throw Failure.incomplete }
        let key = try Agreement.PublicKey(rawRepresentation: recipient)
        var sender = try HPKE.Sender(
            recipientKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: Self.header)
        let bytes = try JSONEncoder().encode(self)
        let prefix = Self.header + sender.encapsulatedKey
        guard bytes.count <= Self.maximumSize - prefix.count - 16 else { throw Failure.tooLarge }
        return try prefix + sender.seal(bytes)
    }

    static func open(_ bytes: Data, code: String) throws -> Self {
        guard bytes.count <= maximumSize else { throw Failure.tooLarge }
        let length = header.count + publicKeySize
        guard bytes.starts(with: header), bytes.count > length + 16 else { throw Failure.invalid }
        do {
            var recipient = try HPKE.Recipient(
                privateKey: privateKey(code), ciphersuite: .Curve25519_SHA256_ChachaPoly,
                info: header, encapsulatedKey: Data(bytes.dropFirst(header.count).prefix(publicKeySize)))
            let data = try recipient.open(Data(bytes.dropFirst(length)))
            let backup = try JSONDecoder().decode(Self.self, from: data)
            guard backup.snippets.count <= maximumSnippets else { throw Failure.invalid }
            return backup
        } catch {
            throw Failure.invalid
        }
    }
}

struct BackupSchedule: Codable, Sendable, Equatable {
    enum Frequency: String, Codable, Sendable {
        case manual, daily, weekly
    }

    var frequency: Frequency = .manual
    var keep = 7
    var folder: URL
    var bookmark: Data
    let recipient: Data
    var lastSuccess: Date?
    var files: [UUID] = []

    func due(at now: Date) -> Bool {
        guard frequency != .manual else { return false }
        guard let lastSuccess else { return true }
        return now.timeIntervalSince(lastSuccess) >= (frequency == .daily ? 1 : 7) * 86_400
    }

    static func name(for id: UUID) -> String { "szcast-\(id.uuidString).szcast-encrypted" }

    mutating func record(_ id: UUID, at date: Date) -> [UUID] {
        lastSuccess = date
        files.append(id)
        let expired = max(0, files.count - max(1, min(keep, 30)))
        defer { files.removeFirst(expired) }
        return Array(files.prefix(expired))
    }
}
