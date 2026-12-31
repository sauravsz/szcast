import Foundation

/// Hosting region or self-hosted Bitwarden/Vaultwarden server configuration.
enum BitwardenServerPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case us
    case eu
    case custom

    var id: String { rawValue }

    var shortDisplayName: String {
        switch self {
        case .us: String(localized: "US")
        case .eu: String(localized: "EU")
        case .custom: String(localized: "Self-hosted")
        }
    }

    var displayName: String {
        switch self {
        case .us: String(localized: "Bitwarden.com (US)")
        case .eu: String(localized: "Bitwarden.eu (EU)")
        case .custom: String(localized: "Self-Hosted / Vaultwarden")
        }
    }

    func endpoints(customBaseURL: String = "") -> BitwardenServerEndpoints? {
        switch self {
        case .us:
            return BitwardenServerEndpoints(
                apiBaseURL: URL(string: "https://api.bitwarden.com")!,
                identityBaseURL: URL(string: "https://identity.bitwarden.com")!,
                vaultBaseURL: URL(string: "https://vault.bitwarden.com")!)
        case .eu:
            return BitwardenServerEndpoints(
                apiBaseURL: URL(string: "https://api.bitwarden.eu")!,
                identityBaseURL: URL(string: "https://identity.bitwarden.eu")!,
                vaultBaseURL: URL(string: "https://vault.bitwarden.eu")!)
        case .custom:
            return BitwardenServerEndpoints.custom(from: customBaseURL)
        }
    }
}

struct BitwardenServerEndpoints: Equatable, Sendable {
    let apiBaseURL: URL
    let identityBaseURL: URL
    let vaultBaseURL: URL

    var hostLabel: String {
        guard let host = vaultBaseURL.host, !host.isEmpty else {
            return vaultBaseURL.absoluteString
        }
        if let port = vaultBaseURL.port {
            return "\(host):\(port)"
        }
        return host
    }

    var passwordPreloginURLs: [URL] {
        let legacy = "accounts/prelogin"
        var urls = [identityBaseURL.appending(path: "accounts/prelogin/password"),
                    identityBaseURL.appending(path: legacy)]
        if identityBaseURL.host == apiBaseURL.host && identityBaseURL.path.hasSuffix("/identity") {
            urls.append(apiBaseURL.appending(path: legacy))
        }
        return urls
    }

    private static let pastedLeafPaths = [
        "/accounts/prelogin/password",
        "/accounts/prelogin",
        "/identity",
        "/api",
        "/admin",
        "/login",
    ]

    static func custom(from raw: String) -> BitwardenServerEndpoints? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "https://\(trimmed)"
        }
        if let hashIndex = trimmed.firstIndex(of: "#") {
            trimmed = String(trimmed[..<hashIndex])
        }
        if let queryIndex = trimmed.firstIndex(of: "?") {
            trimmed = String(trimmed[..<queryIndex])
        }
        while trimmed.hasSuffix("/") && trimmed.count > 8 {
            trimmed.removeLast()
        }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil
        else { return nil }
        // Strip pasted Bitwarden/Vaultwarden leaf routes without touching reverse-proxy subpaths.
        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        let loweredPath = path.lowercased()
        for leaf in pastedLeafPaths where loweredPath.hasSuffix(leaf) {
            let cut = path.index(path.endIndex, offsetBy: -leaf.count)
            path = String(path[..<cut])
            break
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        guard let base = components.url else { return nil }
        let baseString = base.absoluteString.hasSuffix("/")
            ? String(base.absoluteString.dropLast())
            : base.absoluteString
        guard let api = URL(string: "\(baseString)/api"),
              let identity = URL(string: "\(baseString)/identity")
        else { return nil }
        return BitwardenServerEndpoints(apiBaseURL: api, identityBaseURL: identity, vaultBaseURL: base)
    }
}

enum BitwardenAuthMethod: String, CaseIterable, Identifiable, Sendable {
    case password
    case apiKey

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .password: String(localized: "Email & Master Password")
        case .apiKey: String(localized: "Personal API Key")
        }
    }
}

struct BitwardenKdfConfig: Equatable, Sendable, Codable {
    /// 0 = PBKDF2-SHA256, 1 = Argon2id
    var kdf: Int
    var kdfIterations: Int
    var kdfMemory: Int?
    var kdfParallelism: Int?
    var salt: String?

    var isSupported: Bool {
        switch kdf {
        case 0: return (1...2_500_000).contains(kdfIterations)
        case 1:
            guard let kdfMemory, let kdfParallelism else { return false }
            return (1...10).contains(kdfIterations) && (1...1024).contains(kdfMemory)
                && (1...16).contains(kdfParallelism)
        default: return false
        }
    }

    static let defaultPBKDF2 = BitwardenKdfConfig(
        kdf: 0, kdfIterations: 600_000, kdfMemory: nil, kdfParallelism: nil)

    var displayName: String {
        switch kdf {
        case 0: "PBKDF2-SHA256 (\(kdfIterations) iterations)"
        case 1: "Argon2id (\(kdfMemory ?? 64) MiB · \(kdfIterations) it)"
        default: "KDF \(kdf)"
        }
    }
}

enum BitwardenTwoFactorMethod: Int, CaseIterable, Identifiable, Sendable, Hashable {
    case authenticator = 0
    case email = 1
    case duo = 2
    case yubikey = 3
    case u2f = 4
    case remember = 5
    case organizationDuo = 6
    case webAuthn = 7
    case recoveryCode = 8
    case newDeviceOtp = 100

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .authenticator: String(localized: "Authenticator App")
        case .email: String(localized: "Email Code")
        case .duo: String(localized: "Duo")
        case .yubikey: String(localized: "YubiKey OTP")
        case .u2f: String(localized: "Security Key")
        case .remember: String(localized: "Remember")
        case .organizationDuo: String(localized: "Organization Duo")
        case .webAuthn: String(localized: "Passkey / WebAuthn")
        case .recoveryCode: String(localized: "Recovery Code")
        case .newDeviceOtp: String(localized: "New Device Email Code")
        }
    }

    var isCodeSupported: Bool {
        switch self {
        case .authenticator, .email, .yubikey, .recoveryCode, .newDeviceOtp: true
        default: false
        }
    }

    var challengeTitle: String {
        switch self {
        case .authenticator: String(localized: "Enter your 6-digit code")
        case .email: String(localized: "Check your email for a code")
        case .newDeviceOtp: String(localized: "Verify this new Mac")
        case .yubikey: String(localized: "Tap your YubiKey")
        case .recoveryCode: String(localized: "Enter a recovery code")
        default: String(localized: "Finish two-step sign-in")
        }
    }

    var challengeHint: String {
        switch self {
        case .authenticator:
            String(localized: "Open your authenticator app and enter the code for Bitwarden.")
        case .email:
            String(localized: "Your server sent a verification code to your email address.")
        case .newDeviceOtp:
            String(localized: "Check your email for the new device verification code.")
        case .yubikey:
            String(localized: "Click the box below, then tap your YubiKey.")
        case .recoveryCode:
            String(localized: "Enter one of the backup recovery codes saved for your account.")
        default:
            String(localized: "Choose another method above, or sign in with a Personal API Key.")
        }
    }

    var codePlaceholder: String {
        switch self {
        case .authenticator: "123 456"
        case .email, .newDeviceOtp: String(localized: "Verification code")
        case .yubikey: String(localized: "YubiKey code")
        case .recoveryCode: String(localized: "Recovery code")
        default: ""
        }
    }

    func sanitizeCode(_ raw: String) -> String {
        switch self {
        case .authenticator, .email, .newDeviceOtp, .recoveryCode:
            return String(raw.filter { !$0.isWhitespace && $0 != "-" })
        default:
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func isValidCode(_ raw: String) -> Bool {
        let cleaned = sanitizeCode(raw)
        switch self {
        case .authenticator:
            return cleaned.count >= 6 && cleaned.allSatisfy(\.isNumber)
        case .email, .newDeviceOtp, .yubikey, .recoveryCode:
            return !cleaned.isEmpty
        default:
            return false
        }
    }
}

struct BitwardenTwoFactorChallenge: Equatable, Sendable {
    let providers: [BitwardenTwoFactorMethod]
    let selectedProvider: BitwardenTwoFactorMethod
    let emailHint: String?
    let isNewDeviceVerification: Bool
}

struct BitwardenFolder: Identifiable, Hashable, Sendable, Codable {
    let id: String
    var name: String
}

struct BitwardenCollection: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let organizationId: String
    var name: String
    var readOnly: Bool = false

    init(id: String, organizationId: String, name: String, readOnly: Bool = false) {
        self.id = id
        self.organizationId = organizationId
        self.name = name
        self.readOnly = readOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        organizationId = try container.decode(String.self, forKey: .organizationId)
        name = try container.decode(String.self, forKey: .name)
        readOnly = try container.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
    }
}

struct BitwardenOrganization: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct BitwardenAttachment: Identifiable, Hashable, Sendable {
    let id: String
    var fileName: String
    var size: Int64?
    var sizeName: String
    var key: String?
    var url: String?
}

/// Validates attachment filenames, sizes, download URLs, auth header scoping, and 0600 file writes.
enum BitwardenAttachmentPolicy {
    static let maxAttachmentBytes: Int64 = 100 * 1024 * 1024

    static func isWithinSizeLimit(_ byteCount: Int64, maxBytes: Int64 = maxAttachmentBytes) -> Bool {
        byteCount >= 0 && byteCount <= maxBytes
    }

    static func sanitizedFileName(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              raw != ".",
              !raw.contains(".."),
              !raw.contains("/"),
              !raw.contains("\\"),
              raw.utf8.count <= 255
        else { return nil }
        let hasControl = raw.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }
        return hasControl ? nil : raw
    }

    static func validatedDownloadURL(_ rawURL: String, apiBaseURL: URL) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil,
              components.password == nil,
              let url = components.url
        else { return nil }
        if scheme == "https" {
            return url
        }
        if scheme == "http",
           apiBaseURL.scheme?.lowercased() == "http",
           sameOrigin(url, apiBaseURL)
        {
            return url
        }
        return nil
    }

    static func shouldSendAuthorizationHeader(to downloadURL: URL, apiBaseURL: URL) -> Bool {
        sameOrigin(downloadURL, apiBaseURL)
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsScheme = lhs.scheme?.lowercased(),
              let rhsScheme = rhs.scheme?.lowercased(),
              lhsScheme == rhsScheme,
              let lhsHost = lhs.host?.lowercased(),
              let rhsHost = rhs.host?.lowercased(),
              lhsHost == rhsHost
        else { return false }
        let defaultPort = lhsScheme == "https" ? 443 : 80
        return (lhs.port ?? defaultPort) == (rhs.port ?? defaultPort)
    }

    static func displaySize(size: Int64?, sizeName: String) -> String {
        let trimmed = sizeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let size, size >= 0 {
            return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        }
        return String(localized: "Unknown size")
    }

    /// Writes bytes to a sibling `0600` temp file before replacing `destinationURL` atomically,
    /// removing the temp file on any error.
    static func writeSecureFile(_ data: Data, to destinationURL: URL) throws {
        let directory = destinationURL.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".szcast-bw-\(UUID().uuidString).tmp")
        let fm = FileManager.default
        let tempPath = tempURL.path
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw BitwardenError.serverError(String(localized: "Could not create temporary file for attachment."))
        }
        var closed = false
        var renamed = false
        defer {
            if !closed { close(fd) }
            if !renamed { try? fm.removeItem(at: tempURL) }
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress, !rawBuffer.isEmpty else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw BitwardenError.serverError(String(localized: "Could not write attachment data to disk."))
                }
                written += count
            }
        }
        _ = fchmod(fd, S_IRUSR | S_IWUSR)
        _ = fsync(fd)
        close(fd)
        closed = true
        guard Darwin.rename(tempPath, destinationURL.path) == 0 else {
            throw BitwardenError.serverError(String(localized: "Could not move attachment into place."))
        }
        renamed = true
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
    }
}

struct BitwardenSSHKey: Equatable, Hashable, Sendable {
    var privateKey: String = ""
    var publicKey: String = ""
    var keyFingerprint: String = ""

    var isEmpty: Bool {
        privateKey.isEmpty && publicKey.isEmpty && keyFingerprint.isEmpty
    }
}

/// Non-secret FIDO2/Passkey metadata for read-only inspection.
/// Private key material (`keyValue`) is intentionally never stored on this model or logged.
struct BitwardenPasskeyMetadata: Identifiable, Hashable, Sendable {
    let id: String
    let credentialId: String
    let rpId: String
    let rpName: String
    let userName: String
    let userDisplayName: String
    let creationDate: Date?
    let discoverable: Bool?
}

/// Decrypted Bitwarden vault item (Login, Secure Note, Card, Identity, or SSH Key).
struct BitwardenItem: Identifiable, Hashable, Sendable {
    enum ItemType: Int, CaseIterable, Identifiable, Sendable, Codable {
        case login = 1
        case secureNote = 2
        case card = 3
        case identity = 4
        case sshKey = 5

        static let creatableCases: [ItemType] = [.login, .secureNote, .card, .identity]

        var id: Int { rawValue }

        var displayName: String {
            switch self {
            case .login: String(localized: "Login")
            case .secureNote: String(localized: "Secure Note")
            case .card: String(localized: "Card")
            case .identity: String(localized: "Identity")
            case .sshKey: String(localized: "SSH Key")
            }
        }

        var symbolName: String {
            switch self {
            case .login: "key.fill"
            case .secureNote: "note.text"
            case .card: "creditcard.fill"
            case .identity: "person.text.rectangle.fill"
            case .sshKey: "terminal.fill"
            }
        }
    }

    enum FieldType: Int, Hashable, Sendable, Codable {
        case text = 0
        case hidden = 1
        case boolean = 2
        case linked = 3
    }

    struct CustomField: Hashable, Sendable {
        var name: String
        var value: String
        var type: FieldType

        var isProtected: Bool { type == .hidden }
    }

    struct URIItem: Hashable, Sendable {
        var uri: String
        var match: Int?
    }

    struct CardData: Hashable, Sendable {
        var cardholderName: String = ""
        var brand: String = ""
        var number: String = ""
        var expMonth: String = ""
        var expYear: String = ""
        var code: String = ""
    }

    struct IdentityData: Hashable, Sendable {
        var title: String = ""
        var firstName: String = ""
        var middleName: String = ""
        var lastName: String = ""
        var username: String = ""
        var company: String = ""
        var email: String = ""
        var phone: String = ""
        var address1: String = ""
        var address2: String = ""
        var city: String = ""
        var state: String = ""
        var postalCode: String = ""
        var country: String = ""
        var ssn: String = ""
        var passportNumber: String = ""
        var licenseNumber: String = ""

        var fullName: String {
            [title, firstName, middleName, lastName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
    }

    let id: String
    var organizationId: String?
    var folderId: String?
    var folderName: String?
    var collectionIds: [String]
    var type: ItemType
    var name: String
    var username: String
    var password: String
    var uris: [URIItem]
    var totpRaw: String
    var totpConfig: KdbxTotpParser.Config?
    var notes: String
    var card: CardData?
    var identity: IdentityData?
    var fields: [CustomField]
    var favorite: Bool
    var reprompt: Bool
    var deletedDate: Date?
    var revisionDate: Date?
    var creationDate: Date?
    var preservedRawData: Data?

    var hasPasskey = false
    var serverRevision: String?
    var sshKey: BitwardenSSHKey?
    var attachments: [BitwardenAttachment] = []
    var passkeys: [BitwardenPasskeyMetadata] = []
    var encryptedKey: String?
    var isInTrash: Bool { deletedDate != nil }
    var primaryURI: String { uris.first?.uri ?? "" }

    var subtitle: String {
        switch type {
        case .login:
            if !username.isEmpty { return username }
            if !primaryURI.isEmpty { return primaryURI }
            return folderName ?? String(localized: "Login")
        case .secureNote:
            return folderName ?? String(localized: "Secure Note")
        case .card:
            let last4 = card?.number.suffix(4) ?? ""
            if !last4.isEmpty {
                let brand = card?.brand ?? ""
                return brand.isEmpty ? "•••• \(last4)" : "\(brand) •••• \(last4)"
            }
            return card?.cardholderName ?? folderName ?? String(localized: "Card")
        case .identity:
            let full = identity?.fullName ?? ""
            if !full.isEmpty { return full }
            return identity?.email ?? folderName ?? String(localized: "Identity")
        case .sshKey:
            let fingerprint = sshKey?.keyFingerprint ?? ""
            if !fingerprint.isEmpty { return fingerprint }
            return folderName ?? String(localized: "SSH Key")
        }
    }
}

struct BitwardenItemDraft: Equatable, Sendable {
    struct CustomFieldDraft: Identifiable, Equatable, Sendable {
        var id: UUID = UUID()
        var name: String
        var value: String
        var type: BitwardenItem.FieldType
    }

    var itemID: String?
    var serverRevision: String?
    var organizationId: String?
    var folderId: String?
    var collectionIds: [String] = []
    var type: BitwardenItem.ItemType = .login
    var name: String = ""
    var username: String = ""
    var password: String = ""
    var urisText: String = ""
    var uriMatches: [String: Int] = [:]
    var totpInput: String = ""
    var notes: String = ""
    var card: BitwardenItem.CardData = .init()
    var identity: BitwardenItem.IdentityData = .init()
    var sshKey: BitwardenSSHKey = .init()
    var fields: [CustomFieldDraft] = []
    var favorite: Bool = false
    var reprompt: Bool = false
    var preservedRawData: Data?
}

enum BitwardenFilter: Hashable, Sendable {
    case all
    case favorites
    case totp
    case logins
    case notes
    case cards
    case identities
    case sshKeys
    case folder(String, String)
    case collection(String, String)
    case organization(String, String)
    case trash

    var title: String {
        switch self {
        case .all: String(localized: "All Items")
        case .favorites: String(localized: "Favorites")
        case .totp: String(localized: "2FA Codes")
        case .logins: String(localized: "Logins")
        case .notes: String(localized: "Secure Notes")
        case .cards: String(localized: "Cards")
        case .identities: String(localized: "Identities")
        case .sshKeys: String(localized: "SSH Keys")
        case .folder(_, let name), .collection(_, let name), .organization(_, let name): name
        case .trash: String(localized: "Trash")
        }
    }
}

enum BitwardenError: LocalizedError, Equatable {
    case notConfigured
    case invalidServerURL
    case missingCredentials
    case invalidVaultPassword
    case preloginNotFound
    case invalidPrelogin
    case sessionExpired
    case twoFactorRequired(BitwardenTwoFactorChallenge)
    case offlineCacheMissing
    case cryptoFailed(String)
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return String(localized: "Bitwarden account is not configured.")
        case .invalidServerURL:
            return String(localized: "Enter a valid Bitwarden or Vaultwarden server URL.")
        case .missingCredentials:
            return String(localized: "Email and Master Password (or API Key) are required.")
        case .preloginNotFound:
            return String(localized: "Couldn't find Bitwarden sign-in on that server. Double-check the server address.")
        case .invalidPrelogin:
            return String(localized: "That server didn't respond like a Bitwarden or Vaultwarden server.")
        case .invalidVaultPassword:
            return String(localized: "Incorrect email or master password.")
        case .sessionExpired:
            return String(localized: "Bitwarden session expired. Sign in again to sync.")
        case .twoFactorRequired(let challenge):
            if challenge.isNewDeviceVerification {
                return String(localized: "Check your email for Bitwarden's New Device Verification code.")
            }
            return String(localized: "Two-step login verification code required.")
        case .offlineCacheMissing:
            return String(localized: "No cached Bitwarden vault found. Connect to sync your vault.")
        case .cryptoFailed(let message):
            return message
        case .serverError(let message):
            return message
        }
    }
}
