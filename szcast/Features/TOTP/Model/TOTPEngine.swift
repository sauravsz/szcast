import CommonCrypto
import Foundation

enum TOTPEngine {
    struct TokenInfo: Sendable {
        let currentCode: String
        let currentFormatted: String
        let nextCode: String
        let nextFormatted: String
        let timeRemaining: Int
        let period: Int
        let progress: Double // 1.0 at start of period down to 0.0 at expiration
        let isCounterBased: Bool
        let counter: Int64

        init(
            currentCode: String,
            currentFormatted: String,
            nextCode: String,
            nextFormatted: String,
            timeRemaining: Int,
            period: Int,
            progress: Double,
            isCounterBased: Bool = false,
            counter: Int64 = 0
        ) {
            self.currentCode = currentCode
            self.currentFormatted = currentFormatted
            self.nextCode = nextCode
            self.nextFormatted = nextFormatted
            self.timeRemaining = timeRemaining
            self.period = period
            self.progress = progress
            self.isCounterBased = isCounterBased
            self.counter = counter
        }
    }

    private static let steamAlphabet = Array("23456789BCDFGHJKMNPQRTVWXY")
    private static let base32EncodingAlphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    /// Base32 character set mapping table.
    private static let base32Alphabet: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        let chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
        for (idx, char) in chars.enumerated() {
            map[char] = UInt8(idx)
        }
        return map
    }()

    /// Strips whitespace, hyphens, and trailing `=` padding into uppercase RFC 4648 Base32.
    static func normalizeBase32(_ string: String) -> String {
        string
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "=", with: "")
            .uppercased()
    }

    /// Decodes a RFC 4648 Base32 encoded string into raw key bytes.
    static func decodeBase32(_ string: String) -> Data? {
        let clean = string
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .uppercased()

        guard !clean.isEmpty else { return nil }

        var buffer: UInt64 = 0
        var bitsLeft = 0
        var result = Data()

        for char in clean {
            if char == "=" { break }
            guard let val = base32Alphabet[char] else {
                return nil
            }
            buffer = (buffer << 5) | UInt64(val)
            bitsLeft += 5

            if bitsLeft >= 8 {
                let byte = UInt8((buffer >> (bitsLeft - 8)) & 0xFF)
                result.append(byte)
                bitsLeft -= 8
            }
        }

        return result.isEmpty ? nil : result
    }

    /// Encodes raw secret bytes into unpadded uppercase RFC 4648 Base32.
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
                output.append(base32EncodingAlphabet[idx])
                bitsLeft -= 5
            }
        }
        if bitsLeft > 0 {
            let idx = (buffer << (5 - bitsLeft)) & 0x1F
            output.append(base32EncodingAlphabet[idx])
        }
        return output
    }

    /// Generates raw TOTP (or Steam Guard) digits for a given timestamp.
    static func generateCode(
        secret: String,
        timestamp: Date = Date(),
        period: Int = 30,
        digits: Int = 6,
        algorithm: TOTPAlgorithm = .sha1,
        kind: OTPEncodingKind = .totp
    ) -> String {
        guard let keyData = decodeBase32(secret) else {
            return String(repeating: "0", count: kind == .steam ? 5 : max(1, digits))
        }
        let p = period > 0 ? period : 30
        let interval = UInt64(max(0, timestamp.timeIntervalSince1970)) / UInt64(p)
        if kind == .steam {
            return generateSteamCode(keyData: keyData, counter: interval)
        }
        return generateHOTP(keyData: keyData, counter: interval, digits: digits, algorithm: algorithm)
    }

    /// Generates RFC 4226 counter-based HOTP digits.
    static func generateHOTPCode(
        secret: String,
        counter: Int64,
        digits: Int = 6,
        algorithm: TOTPAlgorithm = .sha1
    ) -> String {
        guard let keyData = decodeBase32(secret) else {
            return String(repeating: "0", count: max(1, digits))
        }
        return generateHOTP(
            keyData: keyData,
            counter: UInt64(max(0, counter)),
            digits: digits,
            algorithm: algorithm
        )
    }

    private static func generateHOTP(
        keyData: Data,
        counter: UInt64,
        digits: Int,
        algorithm: TOTPAlgorithm
    ) -> String {
        let d = max(4, min(10, digits > 0 ? digits : 6))
        let hash = hmacDigest(keyData: keyData, counter: counter, algorithm: algorithm)

        let offset = Int(hash[hash.count - 1] & 0x0F)
        let truncated = (UInt32(hash[offset] & 0x7F) << 24)
            | (UInt32(hash[offset + 1]) << 16)
            | (UInt32(hash[offset + 2]) << 8)
            | UInt32(hash[offset + 3])

        var divisor: UInt32 = 1
        for _ in 0..<d {
            divisor *= 10
        }
        let pin = truncated % divisor
        return String(format: "%0*u", d, pin)
    }

    private static func generateSteamCode(keyData: Data, counter: UInt64) -> String {
        let hash = hmacDigest(keyData: keyData, counter: counter, algorithm: .sha1)
        let offset = Int(hash[hash.count - 1] & 0x0F)
        var fullCode = (UInt32(hash[offset] & 0x7F) << 24)
            | (UInt32(hash[offset + 1]) << 16)
            | (UInt32(hash[offset + 2]) << 8)
            | UInt32(hash[offset + 3])
        var chars: [Character] = []
        chars.reserveCapacity(5)
        for _ in 0..<5 {
            chars.append(steamAlphabet[Int(fullCode % UInt32(steamAlphabet.count))])
            fullCode /= UInt32(steamAlphabet.count)
        }
        return String(chars)
    }

    private static func hmacDigest(
        keyData: Data,
        counter: UInt64,
        algorithm: TOTPAlgorithm
    ) -> [UInt8] {
        var bigEndianCounter = counter.bigEndian
        let (cchmacAlgorithm, digestLength): (CCHmacAlgorithm, Int) = switch algorithm {
        case .sha1:
            (CCHmacAlgorithm(kCCHmacAlgSHA1), Int(CC_SHA1_DIGEST_LENGTH))
        case .sha256:
            (CCHmacAlgorithm(kCCHmacAlgSHA256), Int(CC_SHA256_DIGEST_LENGTH))
        case .sha512:
            (CCHmacAlgorithm(kCCHmacAlgSHA512), Int(CC_SHA512_DIGEST_LENGTH))
        }

        var hash = [UInt8](repeating: 0, count: digestLength)
        keyData.withUnsafeBytes { keyBytes in
            withUnsafeBytes(of: &bigEndianCounter) { counterBytes in
                CCHmac(
                    cchmacAlgorithm,
                    keyBytes.baseAddress,
                    keyData.count,
                    counterBytes.baseAddress,
                    MemoryLayout<UInt64>.size,
                    &hash
                )
            }
        }
        return hash
    }

    /// Formats OTP string with a readability space gutter (e.g. "123 456", "BCDF2").
    static func formatCode(_ code: String, kind: OTPEncodingKind = .totp) -> String {
        guard kind != .steam else { return code }
        if code.count == 6 {
            let mid = code.index(code.startIndex, offsetBy: 3)
            return "\(code[..<mid]) \(code[mid...])"
        } else if code.count == 8 {
            let mid = code.index(code.startIndex, offsetBy: 4)
            return "\(code[..<mid]) \(code[mid...])"
        } else if code.count == 7 {
            let mid = code.index(code.startIndex, offsetBy: 3)
            return "\(code[..<mid]) \(code[mid...])"
        }
        return code
    }

    static func tokenInfo(for account: TOTPAccount, timestamp: Date = Date()) -> TokenInfo {
        if account.kind == .hotp {
            let current = generateHOTPCode(
                secret: account.secret,
                counter: account.counter,
                digits: account.digits,
                algorithm: account.algorithm
            )
            let next = generateHOTPCode(
                secret: account.secret,
                counter: account.counter + 1,
                digits: account.digits,
                algorithm: account.algorithm
            )
            return TokenInfo(
                currentCode: current,
                currentFormatted: formatCode(current, kind: .hotp),
                nextCode: next,
                nextFormatted: formatCode(next, kind: .hotp),
                timeRemaining: 0,
                period: 0,
                progress: 1.0,
                isCounterBased: true,
                counter: account.counter
            )
        }
        return tokenInfo(
            secret: account.secret,
            timestamp: timestamp,
            period: account.period,
            digits: account.digits,
            algorithm: account.algorithm,
            kind: account.kind
        )
    }

    /// Computes full token details including countdown time remaining and next code.
    static func tokenInfo(
        secret: String,
        timestamp: Date = Date(),
        period: Int = 30,
        digits: Int = 6,
        algorithm: TOTPAlgorithm = .sha1,
        kind: OTPEncodingKind = .totp
    ) -> TokenInfo {
        let p = period > 0 ? period : 30
        let currentSeconds = timestamp.timeIntervalSince1970
        let elapsedInPeriod = currentSeconds.truncatingRemainder(dividingBy: Double(p))
        var remaining = Int(ceil(Double(p) - elapsedInPeriod))
        if remaining <= 0 { remaining = p }

        let current = generateCode(
            secret: secret,
            timestamp: timestamp,
            period: p,
            digits: digits,
            algorithm: algorithm,
            kind: kind
        )

        let nextDate = timestamp.addingTimeInterval(Double(remaining + 1))
        let next = generateCode(
            secret: secret,
            timestamp: nextDate,
            period: p,
            digits: digits,
            algorithm: algorithm,
            kind: kind
        )

        let progress = max(0.0, min(1.0, Double(remaining) / Double(p)))

        return TokenInfo(
            currentCode: current,
            currentFormatted: formatCode(current, kind: kind),
            nextCode: next,
            nextFormatted: formatCode(next, kind: kind),
            timeRemaining: remaining,
            period: p,
            progress: progress,
            isCounterBased: false,
            counter: 0
        )
    }
}
