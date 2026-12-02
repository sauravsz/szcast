import Foundation

enum OTPEncodingKind: String, Codable, Sendable, CaseIterable {
    case totp
    case hotp
    case steam

    var label: String {
        switch self {
        case .totp: "TOTP"
        case .hotp: "HOTP"
        case .steam: "Steam"
        }
    }
}

enum TOTPAlgorithm: String, Codable, Sendable, CaseIterable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha512 = "SHA512"
}

struct TOTPAccount: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var issuer: String
    var username: String
    var secret: String
    var kind: OTPEncodingKind
    var algorithm: TOTPAlgorithm
    var digits: Int
    var period: Int
    var counter: Int64
    var tags: [String]
    var notes: String?
    var isFavorite: Bool
    var useCount: Int
    var lastUsedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, issuer, username, secret, kind, algorithm, digits, period, counter, tags, notes, isFavorite, useCount, lastUsedAt
    }

    init(
        id: UUID = UUID(),
        issuer: String,
        username: String = "",
        secret: String,
        kind: OTPEncodingKind = .totp,
        algorithm: TOTPAlgorithm = .sha1,
        digits: Int = 6,
        period: Int = 30,
        counter: Int64 = 0,
        tags: [String] = [],
        notes: String? = nil,
        isFavorite: Bool = false,
        useCount: Int = 0,
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.issuer = issuer
        self.username = username
        self.secret = TOTPEngine.normalizeBase32(secret)
        self.kind = kind
        self.algorithm = kind == .steam ? .sha1 : algorithm
        let clampedDigits = digits <= 0 ? 6 : min(max(digits, 4), 10)
        self.digits = kind == .steam ? 5 : clampedDigits
        self.period = period <= 0 ? 30 : period
        self.counter = max(0, counter)
        self.tags = tags
        self.notes = notes
        self.isFavorite = isFavorite
        self.useCount = useCount
        self.lastUsedAt = lastUsedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        issuer = try container.decodeIfPresent(String.self, forKey: .issuer) ?? ""
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        let rawSecret = try container.decode(String.self, forKey: .secret)
        secret = TOTPEngine.normalizeBase32(rawSecret)
        kind = try container.decodeIfPresent(OTPEncodingKind.self, forKey: .kind) ?? .totp
        let rawAlgo = try container.decodeIfPresent(TOTPAlgorithm.self, forKey: .algorithm) ?? .sha1
        algorithm = kind == .steam ? .sha1 : rawAlgo
        let rawDigits = try container.decodeIfPresent(Int.self, forKey: .digits) ?? (kind == .steam ? 5 : 6)
        digits = kind == .steam ? 5 : (rawDigits <= 0 ? 6 : min(max(rawDigits, 4), 10))
        let rawPeriod = try container.decodeIfPresent(Int.self, forKey: .period) ?? 30
        period = rawPeriod <= 0 ? 30 : rawPeriod
        counter = max(0, try container.decodeIfPresent(Int64.self, forKey: .counter) ?? 0)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        useCount = try container.decodeIfPresent(Int.self, forKey: .useCount) ?? 0
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }

    var displayTitle: String {
        let trimmedIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUser.isEmpty {
            return trimmedIssuer.isEmpty ? "Account" : trimmedIssuer
        }
        return trimmedIssuer.isEmpty ? trimmedUser : "\(trimmedIssuer) (\(trimmedUser))"
    }

    /// Standard `otpauth://` serialization for portable export or QR regeneration.
    func otpAuthURI() -> String {
        let labelIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let labelUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let label: String
        if !labelIssuer.isEmpty && !labelUser.isEmpty {
            label = "\(labelIssuer):\(labelUser)"
        } else if !labelIssuer.isEmpty {
            label = labelIssuer
        } else {
            label = labelUser.isEmpty ? "Account" : labelUser
        }

        var comps = URLComponents()
        comps.scheme = "otpauth"
        comps.host = kind == .hotp ? "hotp" : "totp"
        comps.path = "/\(label)"

        var query: [URLQueryItem] = [
            URLQueryItem(name: "secret", value: secret)
        ]
        if !labelIssuer.isEmpty {
            query.append(URLQueryItem(name: "issuer", value: labelIssuer))
        }
        if kind == .steam {
            query.append(URLQueryItem(name: "encoder", value: "steam"))
            query.append(URLQueryItem(name: "digits", value: "5"))
            query.append(URLQueryItem(name: "period", value: String(period)))
        } else if kind == .hotp {
            query.append(URLQueryItem(name: "algorithm", value: algorithm.rawValue))
            query.append(URLQueryItem(name: "digits", value: String(digits)))
            query.append(URLQueryItem(name: "counter", value: String(counter)))
        } else {
            query.append(URLQueryItem(name: "algorithm", value: algorithm.rawValue))
            query.append(URLQueryItem(name: "digits", value: String(digits)))
            query.append(URLQueryItem(name: "period", value: String(period)))
        }
        comps.queryItems = query
        return comps.string ?? "otpauth://\(kind == .hotp ? "hotp" : "totp")/Account?secret=\(secret)"
    }
}
