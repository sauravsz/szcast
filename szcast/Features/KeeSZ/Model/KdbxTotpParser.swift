import CommonCrypto
import Foundation

/// Extracts and generates TOTP and Steam Guard codes across all KeePass entry conventions.
enum KdbxTotpParser {
    enum Algorithm: String, Sendable, Hashable, CaseIterable {
        case sha1 = "SHA1"
        case sha256 = "SHA256"
        case sha512 = "SHA512"
        case steam = "STEAM"
    }

    struct Config: Hashable, Sendable {
        var secret: Data
        var period: Int
        var digits: Int
        var algorithm: Algorithm

        var base32Secret: String {
            KdbxTotpParser.encodeBase32(secret)
        }

        func otpAuthURI(issuer: String = "", account: String = "") -> String {
            let labelIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
            let labelAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
            let label: String
            if !labelIssuer.isEmpty && !labelAccount.isEmpty {
                label = "\(labelIssuer):\(labelAccount)"
            } else if !labelIssuer.isEmpty {
                label = labelIssuer
            } else {
                label = labelAccount.isEmpty ? "Account" : labelAccount
            }
            var comps = URLComponents()
            comps.scheme = "otpauth"
            comps.host = "totp"
            comps.path = "/\(label)"
            var query: [URLQueryItem] = [
                URLQueryItem(name: "secret", value: base32Secret)
            ]
            if !labelIssuer.isEmpty {
                query.append(URLQueryItem(name: "issuer", value: labelIssuer))
            }
            if algorithm == .steam {
                query.append(URLQueryItem(name: "encoder", value: "steam"))
                query.append(URLQueryItem(name: "digits", value: "5"))
            } else {
                query.append(URLQueryItem(name: "algorithm", value: algorithm.rawValue))
                query.append(URLQueryItem(name: "digits", value: String(digits)))
            }
            query.append(URLQueryItem(name: "period", value: String(period)))
            comps.queryItems = query
            return comps.string ?? "otpauth://totp/Account?secret=\(base32Secret)"
        }
    }

    static let totpCustomFieldKeys: Set<String> = [
        "otp",
        "TOTP Seed",
        "TOTP Settings",
        "TimeOtp-Secret",
        "TimeOtp-Secret-Hex",
        "TimeOtp-Secret-Base32",
        "TimeOtp-Secret-Base64",
        "TimeOtp-Length",
        "TimeOtp-Period",
        "TimeOtp-Algorithm"
    ]

    private static let steamAlphabet = Array("23456789BCDFGHJKMNPQRTVWXY")
    private static let base32Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func extractConfig(from entry: KdbxVault.Entry) -> Config? {
        // 1. Password field storing an otpauth:// URI directly
        if let uriConfig = parseOtpAuthURI(entry.password) {
            return uriConfig
        }
        // 2. "otp" custom field (otpauth URI, query string, or raw base32)
        if let otpRaw = entry.fields.first(where: { $0.key == "otp" })?.value {
            if let uriConfig = parseOtpAuthURI(otpRaw) {
                return uriConfig
            }
            if let keeOtp = parseKeeOtpQuery(otpRaw) {
                return keeOtp
            }
            let trimmed = otpRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != "30;6", let secret = TOTPEngine.decodeBase32(trimmed) {
                return Config(secret: secret, period: 30, digits: 6, algorithm: .sha1)
            }
        }
        // 3. Native KeePass 2.x TimeOtp-* fields
        if let timeOtp = parseWindowsTimeOtp(fields: entry.fields) {
            return timeOtp
        }
        // 4. Legacy TOTP Seed + TOTP Settings fields
        if let legacy = parseLegacySeedAndSettings(fields: entry.fields) {
            return legacy
        }
        // 5. Fallback scan inside Notes
        if let notesMatch = extractFirstOtpAuthInText(entry.notes),
           let notesConfig = parseOtpAuthURI(notesMatch) {
            return notesConfig
        }
        return nil
    }

    static func parseUserInput(_ input: String) -> Config? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let uri = parseOtpAuthURI(trimmed) {
            return uri
        }
        if let secret = TOTPEngine.decodeBase32(trimmed) {
            return Config(secret: secret, period: 30, digits: 6, algorithm: .sha1)
        }
        return nil
    }

    static func tokenInfo(for config: Config, at date: Date = Date()) -> TOTPEngine.TokenInfo {
        if config.algorithm == .steam {
            return steamTokenInfo(secret: config.secret, period: config.period, at: date)
        }
        let algo: TOTPAlgorithm = switch config.algorithm {
        case .sha1, .steam: .sha1
        case .sha256: .sha256
        case .sha512: .sha512
        }
        return TOTPEngine.tokenInfo(
            secret: config.base32Secret,
            timestamp: date,
            period: config.period,
            digits: config.digits,
            algorithm: algo)
    }

    static func parseOtpAuthURI(_ raw: String) -> Config? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("otpauth://"),
              let comps = URLComponents(string: trimmed)
        else { return nil }
        let items = comps.queryItems ?? []
        func param(_ name: String) -> String? {
            items.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value
        }
        guard let secretRaw = param("secret"), let secret = TOTPEngine.decodeBase32(secretRaw) else {
            return nil
        }
        let period = max(1, Int(param("period") ?? "") ?? 30)
        var digits = max(4, min(10, Int(param("digits") ?? "") ?? 6))
        var algorithm: Algorithm = .sha1
        if param("encoder")?.lowercased() == "steam" {
            algorithm = .steam
            digits = 5
        } else if let algoParam = param("algorithm")?.uppercased() {
            switch algoParam {
            case "SHA256": algorithm = .sha256
            case "SHA512": algorithm = .sha512
            default: algorithm = .sha1
            }
        }
        return Config(secret: secret, period: period, digits: digits, algorithm: algorithm)
    }

    private static func parseKeeOtpQuery(_ raw: String) -> Config? {
        var comps = URLComponents()
        comps.query = raw
        guard let items = comps.queryItems,
              var secretStr = items.first(where: { $0.name == "key" })?.value,
              !secretStr.isEmpty
        else { return nil }
        if secretStr.contains("%") {
            secretStr = secretStr.removingPercentEncoding ?? secretStr
        }
        guard let secret = TOTPEngine.decodeBase32(secretStr) else { return nil }
        let step = Int(items.first(where: { $0.name == "step" })?.value ?? "") ?? 30
        let size = Int(items.first(where: { $0.name == "size" })?.value ?? "") ?? 6
        return Config(secret: secret, period: max(1, step), digits: max(4, size), algorithm: .sha1)
    }

    private static func parseWindowsTimeOtp(fields: [KdbxVault.StringField]) -> Config? {
        func val(_ key: String) -> String? {
            fields.first(where: { $0.key == key })?.value
        }
        let secret: Data?
        if let b32 = val("TimeOtp-Secret-Base32"), !b32.isEmpty {
            secret = TOTPEngine.decodeBase32(b32)
        } else if let utf8 = val("TimeOtp-Secret"), !utf8.isEmpty {
            secret = Data(utf8.utf8)
        } else if let hex = val("TimeOtp-Secret-Hex"), !hex.isEmpty {
            secret = KdbxKeyFile.decodeHex(hex)
        } else if let b64 = val("TimeOtp-Secret-Base64"), !b64.isEmpty {
            secret = Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
        } else {
            return nil
        }
        guard let secret, !secret.isEmpty else { return nil }
        let period = max(1, Int(val("TimeOtp-Period") ?? "") ?? 30)
        let digits = max(4, min(10, Int(val("TimeOtp-Length") ?? "") ?? 6))
        let algorithm: Algorithm = switch val("TimeOtp-Algorithm") {
        case "HMAC-SHA-256": .sha256
        case "HMAC-SHA-512": .sha512
        default: .sha1
        }
        return Config(secret: secret, period: period, digits: digits, algorithm: algorithm)
    }

    private static func parseLegacySeedAndSettings(fields: [KdbxVault.StringField]) -> Config? {
        guard let seed = fields.first(where: { $0.key == "TOTP Seed" })?.value,
              let secret = TOTPEngine.decodeBase32(seed)
        else { return nil }
        var period = 30
        var digits = 6
        var algorithm: Algorithm = .sha1
        if let settings = fields.first(where: { $0.key == "TOTP Settings" })?.value {
            let parts = settings.split(separator: ";").map(String.init)
            if let p = parts.first.flatMap(Int.init), p > 0 {
                period = p
            }
            if parts.count > 1 {
                if parts[1].uppercased() == "S" {
                    digits = 5
                    algorithm = .steam
                } else if let d = Int(parts[1]), d > 0 {
                    digits = d
                }
            }
        }
        return Config(secret: secret, period: period, digits: digits, algorithm: algorithm)
    }

    private static func extractFirstOtpAuthInText(_ text: String) -> String? {
        guard let range = text.range(of: #"otpauth://\S+"#, options: [.regularExpression, .caseInsensitive])
        else { return nil }
        return String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: "[]().,"))
    }

    private static func steamTokenInfo(secret: Data, period: Int, at date: Date) -> TOTPEngine.TokenInfo {
        let p = period > 0 ? period : 30
        let nowSec = date.timeIntervalSince1970
        let elapsed = nowSec.truncatingRemainder(dividingBy: Double(p))
        var remaining = Int(ceil(Double(p) - elapsed))
        if remaining <= 0 { remaining = p }
        let current = steamCode(secret: secret, timestamp: date, period: p)
        let next = steamCode(
            secret: secret, timestamp: date.addingTimeInterval(Double(remaining + 1)), period: p)
        let progress = max(0.0, min(1.0, Double(remaining) / Double(p)))
        return TOTPEngine.TokenInfo(
            currentCode: current,
            currentFormatted: current,
            nextCode: next,
            nextFormatted: next,
            timeRemaining: remaining,
            period: p,
            progress: progress)
    }

    private static func steamCode(secret: Data, timestamp: Date, period: Int) -> String {
        var counter = (UInt64(timestamp.timeIntervalSince1970) / UInt64(period)).bigEndian
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        secret.withUnsafeBytes { keyBytes in
            withUnsafeBytes(of: &counter) { counterBytes in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA1),
                    keyBytes.baseAddress, secret.count,
                    counterBytes.baseAddress, MemoryLayout<UInt64>.size,
                    &hash)
            }
        }
        let offset = Int(hash[hash.count - 1] & 0x0F)
        var fullCode = (UInt32(hash[offset] & 0x7F) << 24)
            | (UInt32(hash[offset + 1]) << 16)
            | (UInt32(hash[offset + 2]) << 8)
            | UInt32(hash[offset + 3])
        var chars = [Character]()
        chars.reserveCapacity(5)
        for _ in 0..<5 {
            chars.append(steamAlphabet[Int(fullCode % UInt32(steamAlphabet.count))])
            fullCode /= UInt32(steamAlphabet.count)
        }
        return String(chars)
    }

    static func encodeBase32(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        var output = ""
        var buffer = 0
        var bitsLeft = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bitsLeft += 8
            while bitsLeft >= 5 {
                let idx = (buffer >> (bitsLeft - 5)) & 0x1F
                output.append(base32Alphabet[idx])
                bitsLeft -= 5
            }
        }
        if bitsLeft > 0 {
            let idx = (buffer << (5 - bitsLeft)) & 0x1F
            output.append(base32Alphabet[idx])
        }
        return output
    }
}
