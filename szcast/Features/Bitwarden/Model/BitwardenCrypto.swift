import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Pure-Swift Bitwarden cryptographic engine (PBKDF2/Argon2id, HKDF, AES-256-CBC-HMAC, RSA-OAEP).
enum BitwardenCrypto {
    struct SymmetricKeyPair: Sendable {
        let encKey: SymmetricKey
        let macKey: SymmetricKey
    }

    private static let maxArgonMemoryMiB = 1024

    // MARK: - Key Derivation & Stretching

    static func deriveAccountKey(
        password: String,
        email: String,
        kdf: BitwardenKdfConfig
    ) throws -> Data {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !password.isEmpty, !normalizedEmail.isEmpty else {
            throw BitwardenError.missingCredentials
        }
        let passwordBytes = Array(password.utf8)
        guard kdf.isSupported else { throw BitwardenError.invalidPrelogin }
        let saltBytes = Array((kdf.salt ?? normalizedEmail).utf8)

        switch kdf.kdf {
        case 0:
            guard kdf.kdfIterations >= 1, kdf.kdfIterations <= 2_500_000 else {
                throw BitwardenError.cryptoFailed("Unsupported Bitwarden PBKDF2 iteration count.")
            }
            let derived = try TOTPCrypto.pbkdf2SHA256(
                password: passwordBytes,
                salt: saltBytes,
                iterations: kdf.kdfIterations,
                keyLength: 32)
            return Data(derived)

        case 1:
            let memoryMiB = min(maxArgonMemoryMiB, max(1, kdf.kdfMemory ?? 64))
            let parallelism = UInt32(max(1, kdf.kdfParallelism ?? 4))
            let iterations = UInt64(max(1, kdf.kdfIterations))
            let hashedSalt = Array(SHA256.hash(data: Data(saltBytes)))
            let derived = try KdbxArgon2.derive(
                password: passwordBytes,
                salt: hashedSalt,
                variant: .argon2id,
                memoryBytes: UInt64(memoryMiB) * 1024 * 1024,
                iterations: iterations,
                parallelism: parallelism,
                outputLength: 32)
            return Data(derived)

        default:
            throw BitwardenError.cryptoFailed("Unsupported Bitwarden KDF type: \(kdf.kdf).")
        }
    }

    static func stretchAccountKey(_ accountKey: Data) throws -> SymmetricKeyPair {
        guard accountKey.count == 32 else {
            throw BitwardenError.cryptoFailed("Invalid master key length.")
        }
        let ikm = SymmetricKey(data: accountKey)
        let enc = HKDF<SHA256>.expand(
            pseudoRandomKey: ikm, info: Data("enc".utf8), outputByteCount: 32)
        let mac = HKDF<SHA256>.expand(
            pseudoRandomKey: ikm, info: Data("mac".utf8), outputByteCount: 32)
        return SymmetricKeyPair(encKey: enc, macKey: mac)
    }

    static func derivePasswordHash(accountKey: Data, password: String) throws -> String {
        let hashBytes = try TOTPCrypto.pbkdf2SHA256(
            password: Array(accountKey),
            salt: Array(password.utf8),
            iterations: 1,
            keyLength: 32)
        return Data(hashBytes).base64EncodedString()
    }

    // MARK: - Symmetric Key & Org Key Unwrap

    static func unwrapSymmetricKey(
        protectedKey: String,
        stretchedKey: SymmetricKeyPair
    ) throws -> SymmetricKeyPair {
        let keyData = try decryptEncStringData(
            protectedKey,
            encKey: stretchedKey.encKey,
            macKey: stretchedKey.macKey)
        return try splitSymmetricKey(keyData)
    }

    static func splitSymmetricKey(_ raw: Data) throws -> SymmetricKeyPair {
        if raw.count == 64 {
            return SymmetricKeyPair(
                encKey: SymmetricKey(data: raw.prefix(32)),
                macKey: SymmetricKey(data: raw.suffix(32)))
        }
        if raw.count == 32 {
            // Legacy 256-bit key: derive mac key as zero-padded or SHA-256 isn't used in type 0.
            return SymmetricKeyPair(
                encKey: SymmetricKey(data: raw),
                macKey: SymmetricKey(data: Data(repeating: 0, count: 32)))
        }
        throw BitwardenError.cryptoFailed("Invalid Bitwarden symmetric key length (\(raw.count) bytes).")
    }

    static func unwrapRSAPrivateKey(
        encryptedPrivateKey: String,
        userKeys: SymmetricKeyPair
    ) throws -> SecKey {
        let pkcs8 = try decryptEncStringData(
            encryptedPrivateKey,
            encKey: userKeys.encKey,
            macKey: userKeys.macKey)
        let pkcs1 = try stripPKCS8RSAPrivateKeyHeader(pkcs8)
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
        var cfError: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &cfError) else {
            let reason = cfError?.takeRetainedValue().localizedDescription ?? "Invalid RSA private key"
            throw BitwardenError.cryptoFailed(reason)
        }
        return key
    }

    static func unwrapOrganizationKey(
        encryptedOrgKey: String,
        privateKey: SecKey
    ) throws -> SymmetricKeyPair {
        guard encryptedOrgKey.hasPrefix("4.") else {
            throw BitwardenError.cryptoFailed("Unsupported organization key cipher type.")
        }
        let payload = String(encryptedOrgKey.dropFirst(2))
        let b64 = payload.split(separator: "|", omittingEmptySubsequences: false).first.map(String.init) ?? payload
        guard let ciphertext = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else {
            throw BitwardenError.cryptoFailed("Malformed RSA organization key payload.")
        }
        var cfError: Unmanaged<CFError>?
        guard let decrypted = SecKeyCreateDecryptedData(
            privateKey, .rsaEncryptionOAEPSHA1, ciphertext as CFData, &cfError) as Data?
        else {
            let reason = cfError?.takeRetainedValue().localizedDescription ?? "Failed to decrypt org key"
            throw BitwardenError.cryptoFailed(reason)
        }
        return try splitSymmetricKey(decrypted)
    }

    // MARK: - EncString Encrypt & Decrypt

    /// Decrypts a Bitwarden Type-2 `EncArrayBuffer` attachment (`0x02 || iv[16] || mac[32] || ct`).
    /// Fails closed if the per-attachment key is missing, unauthenticated, or MAC verification fails.
    static func decryptAttachmentData(
        _ encryptedData: Data,
        encryptedAttachmentKey: String,
        cipherKeys: SymmetricKeyPair
    ) throws -> Data {
        guard !encryptedAttachmentKey.isEmpty else {
            throw BitwardenError.cryptoFailed("Missing encrypted Bitwarden attachment key.")
        }
        let rawAttachmentKey = try decryptEncStringData(
            encryptedAttachmentKey,
            encKey: cipherKeys.encKey,
            macKey: cipherKeys.macKey)
        guard rawAttachmentKey.count == 64 else {
            throw BitwardenError.cryptoFailed("Unsupported unauthenticated Bitwarden attachment key.")
        }
        let attachmentKeys = SymmetricKeyPair(
            encKey: SymmetricKey(data: rawAttachmentKey.prefix(32)),
            macKey: SymmetricKey(data: rawAttachmentKey.suffix(32)))

        // Type byte (1) + IV (16) + HMAC-SHA256 (32) + at least one AES block (16) = 65 bytes.
        guard encryptedData.count >= 65 else {
            throw BitwardenError.cryptoFailed("Malformed Bitwarden attachment payload.")
        }
        let start = encryptedData.startIndex
        let encType = encryptedData[start]
        guard encType == 0x02 else {
            throw BitwardenError.cryptoFailed("Unsupported Bitwarden attachment encryption type: \(encType).")
        }
        let ivEnd = encryptedData.index(start, offsetBy: 17)
        let macEnd = encryptedData.index(start, offsetBy: 49)
        let iv = Data(encryptedData[encryptedData.index(start, offsetBy: 1)..<ivEnd])
        let mac = Data(encryptedData[ivEnd..<macEnd])
        let ciphertext = Data(encryptedData[macEnd..<encryptedData.endIndex])
        guard !ciphertext.isEmpty, ciphertext.count.isMultiple(of: 16) else {
            throw BitwardenError.cryptoFailed("Malformed Bitwarden attachment ciphertext length.")
        }

        var signed = Data()
        signed.append(iv)
        signed.append(ciphertext)
        let expectedMAC = Data(HMAC<SHA256>.authenticationCode(for: signed, using: attachmentKeys.macKey))
        guard TOTPCrypto.constantTimeEqual(expectedMAC, mac) else {
            throw BitwardenError.cryptoFailed("Bitwarden attachment integrity check failed.")
        }

        let encData = attachmentKeys.encKey.withUnsafeBytes { Data($0) }
        do {
            return try KdbxAesCipher.decryptCBC(ciphertext, key: encData, iv: iv)
        } catch {
            throw BitwardenError.cryptoFailed("Failed to decrypt Bitwarden attachment.")
        }
    }

    /// Encrypts attachment bytes into Bitwarden's Type-2 `EncArrayBuffer` layout
    /// (`0x02 || iv[16] || mac[32] || ct`) using a fresh random 64-byte attachment key.
    static func encryptAttachmentData(
        _ plaintext: Data,
        cipherKeys: SymmetricKeyPair
    ) throws -> (encryptedData: Data, encryptedKey: String) {
        var rawKey = [UInt8](repeating: 0, count: 64)
        var ivBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, rawKey.count, &rawKey) == errSecSuccess,
              SecRandomCopyBytes(kSecRandomDefault, ivBytes.count, &ivBytes) == errSecSuccess
        else {
            throw BitwardenError.cryptoFailed("Unable to generate random attachment key or IV.")
        }
        let keyData = Data(rawKey)
        let encKeyData = Data(rawKey.prefix(32))
        let macKey = SymmetricKey(data: rawKey.suffix(32))
        let iv = Data(ivBytes)
        let ciphertext = try KdbxAesCipher.encryptCBC(plaintext, key: encKeyData, iv: iv)
        var signed = Data()
        signed.append(iv)
        signed.append(ciphertext)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: signed, using: macKey))
        var blob = Data([0x02])
        blob.append(iv)
        blob.append(mac)
        blob.append(ciphertext)
        let encryptedKey = try encryptEncStringData(keyData, keys: cipherKeys)
        return (blob, encryptedKey)
    }

    static func decryptEncString(
        _ value: String?,
        keys: SymmetricKeyPair
    ) throws -> String? {
        guard let value, !value.isEmpty else { return nil }
        let data = try decryptEncStringData(value, encKey: keys.encKey, macKey: keys.macKey)
        guard let string = String(data: data, encoding: .utf8) else {
            throw BitwardenError.cryptoFailed("Decrypted Bitwarden string is not valid UTF-8.")
        }
        return string
    }

    static func decryptEncStringData(
        _ value: String,
        encKey: SymmetricKey,
        macKey: SymmetricKey
    ) throws -> Data {
        guard let dotIndex = value.firstIndex(of: "."),
              let typeCode = Int(value[..<dotIndex])
        else {
            throw BitwardenError.cryptoFailed("Malformed Bitwarden cipher string.")
        }
        let body = String(value[value.index(after: dotIndex)...])
        let parts = body.split(separator: "|", omittingEmptySubsequences: false).map(String.init)

        switch typeCode {
        case 0:
            guard parts.count >= 2,
                  let iv = Data(base64Encoded: parts[0], options: .ignoreUnknownCharacters),
                  let ciphertext = Data(base64Encoded: parts[1], options: .ignoreUnknownCharacters)
            else {
                throw BitwardenError.cryptoFailed("Malformed Type-0 Bitwarden cipher string.")
            }
            let encData = encKey.withUnsafeBytes { Data($0) }
            do {
                return try KdbxAesCipher.decryptCBC(ciphertext, key: encData, iv: iv)
            } catch {
                throw BitwardenError.invalidVaultPassword
            }

        case 2:
            guard parts.count >= 3,
                  let iv = Data(base64Encoded: parts[0], options: .ignoreUnknownCharacters),
                  let ciphertext = Data(base64Encoded: parts[1], options: .ignoreUnknownCharacters),
                  let mac = Data(base64Encoded: parts[2], options: .ignoreUnknownCharacters)
            else {
                throw BitwardenError.cryptoFailed("Malformed Type-2 Bitwarden cipher string.")
            }
            var signed = Data()
            signed.append(iv)
            signed.append(ciphertext)
            let expectedMAC = Data(HMAC<SHA256>.authenticationCode(for: signed, using: macKey))
            guard TOTPCrypto.constantTimeEqual(expectedMAC, mac) else {
                throw BitwardenError.invalidVaultPassword
            }
            let encData = encKey.withUnsafeBytes { Data($0) }
            do {
                return try KdbxAesCipher.decryptCBC(ciphertext, key: encData, iv: iv)
            } catch {
                throw BitwardenError.invalidVaultPassword
            }

        default:
            throw BitwardenError.cryptoFailed("Unsupported Bitwarden cipher string type: \(typeCode).")
        }
    }

    static func encryptEncString(
        _ plaintext: String?,
        keys: SymmetricKeyPair
    ) throws -> String? {
        guard let plaintext, !plaintext.isEmpty else { return nil }
        return try encryptEncStringData(Data(plaintext.utf8), keys: keys)
    }

    static func encryptEncStringData(
        _ data: Data,
        keys: SymmetricKeyPair
    ) throws -> String {
        var ivBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, ivBytes.count, &ivBytes) == errSecSuccess else {
            throw BitwardenError.cryptoFailed("Unable to generate random IV.")
        }
        let iv = Data(ivBytes)
        let encData = keys.encKey.withUnsafeBytes { Data($0) }
        let ciphertext = try KdbxAesCipher.encryptCBC(data, key: encData, iv: iv)
        var signed = Data()
        signed.append(iv)
        signed.append(ciphertext)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: signed, using: keys.macKey))
        return "2.\(iv.base64EncodedString())|\(ciphertext.base64EncodedString())|\(mac.base64EncodedString())"
    }

    // MARK: - PKCS#8 RSA Header Unwrapper

    /// Extracts the inner PKCS#1 RSAPrivateKey DER sequence from a PKCS#8 PrivateKeyInfo wrapper.
    private static func stripPKCS8RSAPrivateKeyHeader(_ pkcs8: Data) throws -> Data {
        let bytes = [UInt8](pkcs8)
        // Verify ASN.1 SEQUENCE (0x30) and scan for the OCTET STRING (0x04) holding the inner RSAPrivateKey.
        var idx = 0
        guard readTagAndLength(bytes, at: &idx, expectedTag: 0x30) != nil else {
            return pkcs8
        }
        // Version INTEGER
        guard let verLen = readTagAndLength(bytes, at: &idx, expectedTag: 0x02) else {
            return pkcs8
        }
        idx += verLen
        // AlgorithmIdentifier SEQUENCE
        guard let algLen = readTagAndLength(bytes, at: &idx, expectedTag: 0x30) else {
            return pkcs8
        }
        idx += algLen
        // PrivateKey OCTET STRING
        guard let keyLen = readTagAndLength(bytes, at: &idx, expectedTag: 0x04),
              idx + keyLen <= bytes.count
        else {
            return pkcs8
        }
        return Data(bytes[idx..<(idx + keyLen)])
    }

    private static func readTagAndLength(
        _ bytes: [UInt8],
        at idx: inout Int,
        expectedTag: UInt8
    ) -> Int? {
        guard idx < bytes.count, bytes[idx] == expectedTag else { return nil }
        idx += 1
        guard idx < bytes.count else { return nil }
        let firstLen = bytes[idx]
        idx += 1
        if firstLen & 0x80 == 0 {
            return Int(firstLen)
        }
        let octets = Int(firstLen & 0x7F)
        guard octets > 0, octets <= 4, idx + octets <= bytes.count else { return nil }
        var length = 0
        for _ in 0..<octets {
            length = (length << 8) | Int(bytes[idx])
            idx += 1
        }
        return length
    }
}
