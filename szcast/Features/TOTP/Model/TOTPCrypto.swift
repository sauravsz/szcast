import CommonCrypto
import CryptoKit
import Foundation

enum TOTPCryptoError: Error, Equatable {
    case invalidCiphertext
    case authenticationFailed
    case invalidParameters
    case unsupportedZipEntry
    case payloadTooLarge
}

/// Pure Swift cryptographic primitives for universal password-protected 2FA backup imports.
enum TOTPCrypto {
    // MARK: - Key Derivation

    static func pbkdf2SHA1(
        password: [UInt8], salt: [UInt8], iterations: Int, keyLength: Int = 32
    ) throws -> [UInt8] {
        try pbkdf2(
            password: password, salt: salt, iterations: iterations, keyLength: keyLength,
            prf: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
        )
    }

    static func pbkdf2SHA256(
        password: [UInt8], salt: [UInt8], iterations: Int, keyLength: Int = 32
    ) throws -> [UInt8] {
        try pbkdf2(
            password: password, salt: salt, iterations: iterations, keyLength: keyLength,
            prf: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)
        )
    }

    private static func pbkdf2(
        password: [UInt8],
        salt: [UInt8],
        iterations: Int,
        keyLength: Int,
        prf: CCPseudoRandomAlgorithm
    ) throws -> [UInt8] {
        guard iterations > 0, keyLength > 0 else {
            throw TOTPCryptoError.invalidParameters
        }
        var derived = [UInt8](repeating: 0, count: keyLength)
        let status: Int32 = password.withUnsafeBytes { passBuf in
            salt.withUnsafeBytes { saltBuf in
                let passPtr = passBuf.bindMemory(to: Int8.self).baseAddress
                let saltPtr = saltBuf.bindMemory(to: UInt8.self).baseAddress
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passPtr,
                    password.count,
                    saltPtr,
                    salt.count,
                    prf,
                    UInt32(iterations),
                    &derived,
                    keyLength
                )
            }
        }
        guard status == kCCSuccess else {
            throw TOTPCryptoError.invalidParameters
        }
        return derived
    }

    // MARK: - AES-GCM & AES-CBC

    static func decryptAESGCM(key: Data, nonce: Data, ciphertextAndTag: Data, aad: Data = Data()) throws -> Data {
        guard key.count == 32, nonce.count == 12, ciphertextAndTag.count >= 16 else {
            throw TOTPCryptoError.invalidCiphertext
        }
        let splitIndex = ciphertextAndTag.index(ciphertextAndTag.endIndex, offsetBy: -16)
        let ciphertext = ciphertextAndTag[..<splitIndex]
        let tag = ciphertextAndTag[splitIndex...]
        do {
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            let sealedBox = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(sealedBox, using: SymmetricKey(data: key), authenticating: aad)
        } catch {
            throw TOTPCryptoError.authenticationFailed
        }
    }

    static func decryptAES256CBC(key: Data, iv: Data, ciphertext: Data) throws -> Data {
        guard key.count == 32, iv.count == kCCBlockSizeAES128 else {
            throw TOTPCryptoError.invalidParameters
        }
        var output = [UInt8](repeating: 0, count: ciphertext.count + kCCBlockSizeAES128)
        var outLength = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                ciphertext.withUnsafeBytes { cipherBytes in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress,
                        key.count,
                        ivBytes.baseAddress,
                        cipherBytes.baseAddress,
                        ciphertext.count,
                        &output,
                        output.count,
                        &outLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw TOTPCryptoError.authenticationFailed
        }
        return Data(output.prefix(outLength))
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }

    // MARK: - HChaCha20 & ChaCha20

    private static let chachaConstants: (UInt32, UInt32, UInt32, UInt32) = (
        0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574
    )

    static func hChaCha20(key: Data, nonce16: Data) throws -> Data {
        guard key.count == 32, nonce16.count == 16 else {
            throw TOTPCryptoError.invalidParameters
        }
        let k = [UInt8](key)
        let n = [UInt8](nonce16)
        var x: [UInt32] = [
            chachaConstants.0, chachaConstants.1, chachaConstants.2, chachaConstants.3,
            loadLE32(k, 0), loadLE32(k, 4), loadLE32(k, 8), loadLE32(k, 12),
            loadLE32(k, 16), loadLE32(k, 20), loadLE32(k, 24), loadLE32(k, 28),
            loadLE32(n, 0), loadLE32(n, 4), loadLE32(n, 8), loadLE32(n, 12)
        ]
        for _ in 0..<10 {
            quarterRound(&x, 0, 4, 8, 12)
            quarterRound(&x, 1, 5, 9, 13)
            quarterRound(&x, 2, 6, 10, 14)
            quarterRound(&x, 3, 7, 11, 15)
            quarterRound(&x, 0, 5, 10, 15)
            quarterRound(&x, 1, 6, 11, 12)
            quarterRound(&x, 2, 7, 8, 13)
            quarterRound(&x, 3, 4, 9, 14)
        }
        let words = [x[0], x[1], x[2], x[3], x[12], x[13], x[14], x[15]]
        var out = [UInt8]()
        out.reserveCapacity(32)
        for word in words {
            out.append(UInt8(truncatingIfNeeded: word))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        return Data(out)
    }

    static func chaCha20Block(key: Data, nonce12: Data, counter: UInt32) -> [UInt8] {
        var cipher = KdbxChaCha20(key: key, nonce: nonce12, initialCounter: counter)
        let zeros = Data(repeating: 0, count: 64)
        let block = cipher?.process(zeros) ?? zeros
        return [UInt8](block)
    }

    // MARK: - Libsodium secretstream_xchacha20poly1305 (Single Message Pull)

    static func decryptSecretStreamSingleMessage(
        ciphertext: Data,
        header: Data,
        key: Data
    ) throws -> Data {
        guard header.count == 24, key.count == 32, ciphertext.count >= 17 else {
            throw TOTPCryptoError.invalidCiphertext
        }
        let subkey = try hChaCha20(key: key, nonce16: header.prefix(16))
        var stateNonce = [UInt8](repeating: 0, count: 12)
        stateNonce[0] = 1
        let inonceBytes = [UInt8](header.suffix(8))
        for i in 0..<8 {
            stateNonce[4 + i] = inonceBytes[i]
        }
        let nonce12 = Data(stateNonce)

        let bytes = [UInt8](ciphertext)
        let mlen = bytes.count - 17
        let storedMAC = Data(bytes.suffix(16))

        let polyKey = Data(chaCha20Block(key: subkey, nonce12: nonce12, counter: 0).prefix(32))
        var poly = Poly1305(key: polyKey)

        // Chunk tag block: `block` has 64 bytes XORed with ChaCha20 block at counter 1, with `block[0] = in[0]` restored.
        var block1 = chaCha20Block(key: subkey, nonce12: nonce12, counter: 1)
        block1[0] = bytes[0]
        poly.update(block1)

        // Payload ciphertext followed by libsodium's exact padding byte count `(0x10 - 64 + mlen) & 0xf == mlen & 0xf`.
        let payloadSlice = bytes[1..<(1 + mlen)]
        poly.update(Array(payloadSlice))
        let padLen = mlen & 0x0F
        if padLen > 0 {
            poly.update([UInt8](repeating: 0, count: padLen))
        }

        // Little-endian 64-bit lengths: aadLen (0) then (64 + mlen).
        poly.update(le64Bytes(0))
        poly.update(le64Bytes(UInt64(64 + mlen)))

        let computedMAC = poly.finalize()
        guard constantTimeEqual(computedMAC, storedMAC) else {
            throw TOTPCryptoError.authenticationFailed
        }

        guard var decryptCipher = KdbxChaCha20(key: subkey, nonce: nonce12, initialCounter: 2) else {
            throw TOTPCryptoError.invalidParameters
        }
        return decryptCipher.process(Data(payloadSlice))
    }

    // MARK: - Poly1305 (RFC 8439, 5x26-bit limbs)

    struct Poly1305 {
        private var r0: UInt64
        private var r1: UInt64
        private var r2: UInt64
        private var r3: UInt64
        private var r4: UInt64

        private var s1: UInt64
        private var s2: UInt64
        private var s3: UInt64
        private var s4: UInt64

        private var h0: UInt64 = 0
        private var h1: UInt64 = 0
        private var h2: UInt64 = 0
        private var h3: UInt64 = 0
        private var h4: UInt64 = 0

        private let pad0: UInt32
        private let pad1: UInt32
        private let pad2: UInt32
        private let pad3: UInt32

        private var buffer = [UInt8]()

        init(key: Data) {
            let k = key.count >= 32 ? [UInt8](key) : ([UInt8](key) + [UInt8](repeating: 0, count: 32 - key.count))
            r0 = UInt64(TOTPCrypto.loadLE32(k, 0)) & 0x03FF_FFFF
            r1 = (UInt64(TOTPCrypto.loadLE32(k, 3)) >> 2) & 0x03FF_FF03
            r2 = (UInt64(TOTPCrypto.loadLE32(k, 6)) >> 4) & 0x03FF_C0FF
            r3 = (UInt64(TOTPCrypto.loadLE32(k, 9)) >> 6) & 0x03F0_3FFF
            r4 = (UInt64(TOTPCrypto.loadLE32(k, 12)) >> 8) & 0x000F_FFFF

            s1 = r1 * 5
            s2 = r2 * 5
            s3 = r3 * 5
            s4 = r4 * 5

            pad0 = TOTPCrypto.loadLE32(k, 16)
            pad1 = TOTPCrypto.loadLE32(k, 20)
            pad2 = TOTPCrypto.loadLE32(k, 24)
            pad3 = TOTPCrypto.loadLE32(k, 28)
        }

        mutating func update(_ data: [UInt8]) {
            guard !data.isEmpty else { return }
            buffer.append(contentsOf: data)
            var offset = 0
            while buffer.count - offset >= 16 {
                let block = Array(buffer[offset..<(offset + 16)])
                processBlock(block, isFinalPartial: false)
                offset += 16
            }
            if offset > 0 {
                buffer.removeFirst(offset)
            }
        }

        mutating func finalize() -> Data {
            if !buffer.isEmpty {
                var padded = buffer
                padded.append(0x01)
                while padded.count < 16 {
                    padded.append(0x00)
                }
                processBlock(padded, isFinalPartial: true)
                buffer.removeAll()
            }

            // Full carry + conditional subtraction mod 2^130 - 5
            var c: UInt64
            c = h1 >> 26; h1 &= 0x03FF_FFFF; h2 &+= c
            c = h2 >> 26; h2 &= 0x03FF_FFFF; h3 &+= c
            c = h3 >> 26; h3 &= 0x03FF_FFFF; h4 &+= c
            c = h4 >> 26; h4 &= 0x03FF_FFFF; h0 &+= c * 5
            c = h0 >> 26; h0 &= 0x03FF_FFFF; h1 &+= c

            var g0 = h0 &+ 5; c = g0 >> 26; g0 &= 0x03FF_FFFF
            var g1 = h1 &+ c; c = g1 >> 26; g1 &= 0x03FF_FFFF
            var g2 = h2 &+ c; c = g2 >> 26; g2 &= 0x03FF_FFFF
            var g3 = h3 &+ c; c = g3 >> 26; g3 &= 0x03FF_FFFF
            var g4 = h4 &+ c &- (1 << 26)

            let mask = (g4 >> 63) &- 1
            g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask; g4 &= mask
            let invMask = ~mask
            h0 = (h0 & invMask) | g0
            h1 = (h1 & invMask) | g1
            h2 = (h2 & invMask) | g2
            h3 = (h3 & invMask) | g3
            h4 = (h4 & invMask) | g4

            let w0 = UInt64(truncatingIfNeeded: h0 | (h1 << 26)) & 0xFFFF_FFFF
            let w1 = UInt64(truncatingIfNeeded: (h1 >> 6) | (h2 << 20)) & 0xFFFF_FFFF
            let w2 = UInt64(truncatingIfNeeded: (h2 >> 12) | (h3 << 14)) & 0xFFFF_FFFF
            let w3 = UInt64(truncatingIfNeeded: (h3 >> 18) | (h4 << 8)) & 0xFFFF_FFFF

            var f = w0 + UInt64(pad0)
            let out0 = UInt32(truncatingIfNeeded: f)
            f = w1 + UInt64(pad1) + (f >> 32)
            let out1 = UInt32(truncatingIfNeeded: f)
            f = w2 + UInt64(pad2) + (f >> 32)
            let out2 = UInt32(truncatingIfNeeded: f)
            f = w3 + UInt64(pad3) + (f >> 32)
            let out3 = UInt32(truncatingIfNeeded: f)

            var out = [UInt8]()
            out.reserveCapacity(16)
            for w in [out0, out1, out2, out3] {
                out.append(UInt8(truncatingIfNeeded: w))
                out.append(UInt8(truncatingIfNeeded: w >> 8))
                out.append(UInt8(truncatingIfNeeded: w >> 16))
                out.append(UInt8(truncatingIfNeeded: w >> 24))
            }
            return Data(out)
        }

        private mutating func processBlock(_ b: [UInt8], isFinalPartial: Bool) {
            let hibit: UInt64 = isFinalPartial ? 0 : (1 << 24)
            h0 &+= UInt64(TOTPCrypto.loadLE32(b, 0)) & 0x03FF_FFFF
            h1 &+= (UInt64(TOTPCrypto.loadLE32(b, 3)) >> 2) & 0x03FF_FFFF
            h2 &+= (UInt64(TOTPCrypto.loadLE32(b, 6)) >> 4) & 0x03FF_FFFF
            h3 &+= (UInt64(TOTPCrypto.loadLE32(b, 9)) >> 6) & 0x03FF_FFFF
            h4 &+= (UInt64(TOTPCrypto.loadLE32(b, 12)) >> 8) | hibit

            let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
            var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
            var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
            var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
            var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0

            var c = d0 >> 26; h0 = d0 & 0x03FF_FFFF; d1 &+= c
            c = d1 >> 26; h1 = d1 & 0x03FF_FFFF; d2 &+= c
            c = d2 >> 26; h2 = d2 & 0x03FF_FFFF; d3 &+= c
            c = d3 >> 26; h3 = d3 & 0x03FF_FFFF; d4 &+= c
            c = d4 >> 26; h4 = d4 & 0x03FF_FFFF; h0 &+= c * 5
            c = h0 >> 26; h0 &= 0x03FF_FFFF; h1 &+= c
        }
    }

    // MARK: - Minimal Pure-Swift ZIP Reader (.1pux & Backup Archives)

    static func extractZipEntries(from data: Data, maxEntryOutput: Int = 64 * 1024 * 1024) throws -> [String: Data] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw TOTPCryptoError.unsupportedZipEntry }

        // Locate End of Central Directory record (0x06054b50) within last 64 KiB + 22 bytes.
        let minSearchStart = max(0, bytes.count - 65_557)
        var eocdOffset: Int?
        var idx = bytes.count - 22
        while idx >= minSearchStart {
            if bytes[idx] == 0x50, bytes[idx + 1] == 0x4B, bytes[idx + 2] == 0x05, bytes[idx + 3] == 0x06 {
                eocdOffset = idx
                break
            }
            idx -= 1
        }
        guard let eocd = eocdOffset else { throw TOTPCryptoError.unsupportedZipEntry }

        let totalEntries = Int(loadLE16(bytes, eocd + 10))
        let cdOffset = Int(loadLE32(bytes, eocd + 16))
        guard cdOffset >= 0, cdOffset < bytes.count else { throw TOTPCryptoError.unsupportedZipEntry }

        var result: [String: Data] = [:]
        var cursor = cdOffset
        for _ in 0..<totalEntries {
            guard cursor + 46 <= bytes.count else { break }
            guard loadLE32(bytes, cursor) == 0x0201_4B50 else { break }

            let compressionMethod = loadLE16(bytes, cursor + 10)
            let compressedSize = Int(loadLE32(bytes, cursor + 20))
            let uncompressedSize = Int(loadLE32(bytes, cursor + 24))
            let nameLen = Int(loadLE16(bytes, cursor + 28))
            let extraLen = Int(loadLE16(bytes, cursor + 30))
            let commentLen = Int(loadLE16(bytes, cursor + 32))
            let localHeaderOffset = Int(loadLE32(bytes, cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= bytes.count,
                  let name = String(bytes: bytes[nameStart..<(nameStart + nameLen)], encoding: .utf8)
            else { break }
            cursor = nameStart + nameLen + extraLen + commentLen

            guard !name.hasSuffix("/"),
                  uncompressedSize >= 0,
                  uncompressedSize <= maxEntryOutput,
                  localHeaderOffset + 30 <= bytes.count,
                  loadLE32(bytes, localHeaderOffset) == 0x0403_4B50
            else { continue }

            let localNameLen = Int(loadLE16(bytes, localHeaderOffset + 26))
            let localExtraLen = Int(loadLE16(bytes, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataStart >= 0, dataEnd <= bytes.count else { continue }

            let compressedSlice = Data(bytes[dataStart..<dataEnd])
            switch compressionMethod {
            case 0:
                result[name] = compressedSlice
            case 8:
                let inflated = try Zlib.inflateRaw(compressedSlice, maxOutput: maxEntryOutput)
                result[name] = inflated
            default:
                continue
            }
        }
        return result
    }

    // MARK: - Helpers

    static func decodeHex(_ hex: String) -> Data? {
        let chars = Array(hex.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = hexValue(chars[i]), let lo = hexValue(chars[i + 1]) else {
                return nil
            }
            bytes.append((hi << 4) | lo)
        }
        return Data(bytes)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }

    @inline(__always)
    private static func quarterRound(_ x: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        @inline(__always) func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 {
            (v << n) | (v >> (32 - n))
        }
        x[a] &+= x[b]; x[d] = rotl(x[d] ^ x[a], 16)
        x[c] &+= x[d]; x[b] = rotl(x[b] ^ x[c], 12)
        x[a] &+= x[b]; x[d] = rotl(x[d] ^ x[a], 8)
        x[c] &+= x[d]; x[b] = rotl(x[b] ^ x[c], 7)
    }

    static func loadLE16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func le64Bytes(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}
