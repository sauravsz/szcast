import Foundation

/// Hosting region or self-hosted Bitwarden/Vaultwarden server configuration.
enum BitwardenServerPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case us
    case eu
    case custom

    var id: String { rawValue }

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
        guard let base = URL(string: trimmed),
              let scheme = base.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              base.host?.isEmpty == false,
              let api = URL(string: "\(trimmed)/api"),
              let identity = URL(string: "\(trimmed)/identity")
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
}

/// Decrypted Bitwarden vault item (Login, Secure Note, Card, or Identity).
struct BitwardenItem: Identifiable, Hashable, Sendable {
    enum ItemType: Int, CaseIterable, Identifiable, Sendable, Codable {
        case login = 1
        case secureNote = 2
        case card = 3
        case identity = 4

        var id: Int { rawValue }

        var displayName: String {
            switch self {
            case .login: String(localized: "Login")
            case .secureNote: String(localized: "Secure Note")
            case .card: String(localized: "Card")
            case .identity: String(localized: "Identity")
            }
        }

        var symbolName: String {
            switch self {
            case .login: "key.fill"
            case .secureNote: "note.text"
            case .card: "creditcard.fill"
            case .identity: "person.text.rectangle.fill"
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
    var preservedRawData: Data? = nil

    var hasPasskey = false
    var serverRevision: String?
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
    var fields: [CustomFieldDraft] = []
    var favorite: Bool = false
    var reprompt: Bool = false
    var preservedRawData: Data? = nil
}

enum BitwardenFilter: Hashable, Sendable {
    case all
    case favorites
    case totp
    case logins
    case notes
    case cards
    case identities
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
        case .folder(_, let name), .collection(_, let name), .organization(_, let name): name
        case .trash: String(localized: "Trash")
        }
    }
}

enum BitwardenError: LocalizedError, Equatable {
    case notConfigured
    case invalidServerURL
    case missingCredentials
    case invalidMasterPassword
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
        case .invalidMasterPassword:
            return String(localized: "Incorrect Bitwarden master password.")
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
