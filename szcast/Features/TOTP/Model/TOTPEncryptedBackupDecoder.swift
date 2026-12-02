import CryptoKit
import Foundation

/// Password-protected container decryptors for universal 2FA backup imports.
enum TOTPEncryptedBackupDecoder {
    private static let protonAAD = Data("proton.authenticator.export.v1".utf8)
    private static let maxArgonMemoryBytes: UInt64 = 1 << 30
    private static let minArgonMemoryBytes: UInt64 = 8_192

    // MARK: - Encrypted Argon2id + SecretStream JSON Backup (`{ version: 1, kdfParams, encryptedData, encryptionNonce }`)

    static func isEncryptedStreamBackup(_ object: [String: Any]) -> Bool {
        object["kdfParams"] != nil && object["encryptedData"] is String && object["encryptionNonce"] is String
    }

    static func decryptStreamBackup(object: [String: Any], password: String?) throws -> String {
        guard let password else {
            throw TOTPImportError.passwordRequired(formatName: "Encrypted Backup")
        }
        guard (object["version"] as? Int) == 1,
              let kdfParams = object["kdfParams"] as? [String: Any],
              let memLimitNum = (kdfParams["memLimit"] as? NSNumber)?.uint64Value,
              let opsLimitNum = (kdfParams["opsLimit"] as? NSNumber)?.uint64Value,
              let saltB64 = kdfParams["salt"] as? String,
              let encryptedB64 = object["encryptedData"] as? String,
              let nonceB64 = object["encryptionNonce"] as? String,
              let salt = Data(base64Encoded: saltB64, options: .ignoreUnknownCharacters),
              let ciphertext = Data(base64Encoded: encryptedB64, options: .ignoreUnknownCharacters),
              let header = Data(base64Encoded: nonceB64, options: .ignoreUnknownCharacters)
        else {
            throw TOTPImportError.invalidPayload("Invalid encrypted backup envelope.")
        }
        guard memLimitNum >= minArgonMemoryBytes,
              memLimitNum <= maxArgonMemoryBytes,
              memLimitNum.isMultiple(of: 1024),
              opsLimitNum >= 1,
              opsLimitNum <= 64,
              header.count == 24,
              ciphertext.count >= 17
        else {
            throw TOTPImportError.invalidPayload("Unsupported encrypted backup parameters.")
        }
        guard let derivedKey = try? KdbxArgon2.derive(
            password: Array(password.utf8),
            salt: [UInt8](salt),
            variant: .argon2id,
            memoryBytes: memLimitNum,
            iterations: opsLimitNum,
            parallelism: 1,
            outputLength: 32
        ) else {
            throw TOTPImportError.invalidPayload("Failed to derive encrypted backup key.")
        }
        guard let plaintext = try? TOTPCrypto.decryptSecretStreamSingleMessage(
            ciphertext: ciphertext,
            header: header,
            key: Data(derivedKey)
        ),
            let decodedText = String(data: plaintext, encoding: .utf8)
        else {
            throw TOTPImportError.incorrectPassword(formatName: "Encrypted Backup")
        }
        return decodedText
    }

    // MARK: - Aegis Encrypted Vault JSON

    static func decryptAegisDatabase(root: [String: Any], password: String?) throws -> [String: Any] {
        guard let header = root["header"] as? [String: Any] else {
            throw TOTPImportError.invalidPayload("Missing Aegis vault header.")
        }
        if let slots = header["slots"] as? [[String: Any]], !slots.isEmpty {
            guard let password else {
                throw TOTPImportError.passwordRequired(formatName: "Aegis Vault")
            }
            var vaultKey: Data?
            for slot in slots {
                guard (slot["type"] as? Int) == 1 else { continue }
                if let unlocked = decryptAegisPasswordSlot(slot, password: password) {
                    vaultKey = unlocked
                    break
                }
            }
            guard let vaultKey else {
                throw TOTPImportError.incorrectPassword(formatName: "Aegis Vault")
            }
            guard let params = header["params"] as? [String: Any],
                  let nonceHex = params["nonce"] as? String,
                  let tagHex = params["tag"] as? String,
                  let nonce = TOTPCrypto.decodeHex(nonceHex),
                  let tag = TOTPCrypto.decodeHex(tagHex),
                  let dbB64 = root["db"] as? String,
                  var encryptedDB = Data(base64Encoded: dbB64, options: .ignoreUnknownCharacters)
            else {
                throw TOTPImportError.invalidPayload("Invalid Aegis database encryption parameters.")
            }
            encryptedDB.append(tag)
            guard let plaintext = try? TOTPCrypto.decryptAESGCM(
                key: vaultKey,
                nonce: nonce,
                ciphertextAndTag: encryptedDB
            ),
                let dbObj = try? JSONSerialization.jsonObject(with: plaintext) as? [String: Any]
            else {
                throw TOTPImportError.incorrectPassword(formatName: "Aegis Vault")
            }
            return dbObj
        }
        if let dbObj = root["db"] as? [String: Any] {
            return dbObj
        }
        throw TOTPImportError.invalidPayload("Invalid Aegis vault payload.")
    }

    private static func decryptAegisPasswordSlot(_ slot: [String: Any], password: String) -> Data? {
        guard let n = slot["n"] as? Int,
              let r = slot["r"] as? Int,
              let p = slot["p"] as? Int,
              n > 0, (n & (n - 1)) == 0, r > 0, p > 0,
              n * r <= 131_072 * 8,
              let saltHex = slot["salt"] as? String,
              let salt = TOTPCrypto.decodeHex(saltHex),
              let keyParams = slot["key_params"] as? [String: Any],
              let nonceHex = keyParams["nonce"] as? String,
              let tagHex = keyParams["tag"] as? String,
              let nonce = TOTPCrypto.decodeHex(nonceHex),
              let tag = TOTPCrypto.decodeHex(tagHex),
              let wrappedHex = slot["key"] as? String,
              var wrapped = TOTPCrypto.decodeHex(wrappedHex)
        else { return nil }

        let derived = Scrypt.derive(passphrase: Array(password.utf8), salt: [UInt8](salt), n: n, r: r, p: p, dkLen: 32)
        wrapped.append(tag)
        return try? TOTPCrypto.decryptAESGCM(key: Data(derived), nonce: nonce, ciphertextAndTag: wrapped)
    }

    // MARK: - 2FAS Encrypted Backup

    static func decryptTwoFASServices(root: [String: Any], password: String?) throws -> [[String: Any]] {
        if let encrypted = root["servicesEncrypted"] as? String, !encrypted.isEmpty {
            guard let password else {
                throw TOTPImportError.passwordRequired(formatName: "2FAS Backup")
            }
            let parts = encrypted.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3,
                  let ciphertext = Data(base64Encoded: parts[0], options: .ignoreUnknownCharacters),
                  let salt = Data(base64Encoded: parts[1], options: .ignoreUnknownCharacters),
                  let nonce = Data(base64Encoded: parts[2], options: .ignoreUnknownCharacters),
                  let key = try? TOTPCrypto.pbkdf2SHA256(
                      password: Array(password.utf8),
                      salt: [UInt8](salt),
                      iterations: 10_000,
                      keyLength: 32
                  ),
                  let plaintext = try? TOTPCrypto.decryptAESGCM(
                      key: Data(key),
                      nonce: nonce,
                      ciphertextAndTag: ciphertext
                  ),
                  let decoded = try? JSONSerialization.jsonObject(with: plaintext) as? [[String: Any]]
            else {
                throw TOTPImportError.incorrectPassword(formatName: "2FAS Backup")
            }
            return decoded
        }
        if let services = root["services"] as? [[String: Any]] {
            return services
        }
        throw TOTPImportError.invalidPayload("Invalid 2FAS backup structure.")
    }

    // MARK: - Bitwarden Password-Protected JSON Export

    static func decryptBitwardenExport(root: [String: Any], password: String?) throws -> [String: Any] {
        guard (root["passwordProtected"] as? Bool) == true else {
            throw TOTPImportError.invalidPayload(
                "Account-restricted Bitwarden exports cannot be decrypted offline. "
                    + "Export as Password-Protected JSON or unencrypted JSON."
            )
        }
        guard let password else {
            throw TOTPImportError.passwordRequired(formatName: "Bitwarden Export")
        }
        guard let saltString = root["salt"] as? String,
              let kdfType = root["kdfType"] as? Int,
              let iterations = root["kdfIterations"] as? Int,
              iterations >= 1,
              let encryptedData = root["data"] as? String
        else {
            throw TOTPImportError.invalidPayload("Invalid encrypted Bitwarden export.")
        }

        let saltBytes = [UInt8](saltString.utf8)
        let seedKey: [UInt8]
        switch kdfType {
        case 0:
            guard iterations <= 2_500_000 else {
                throw TOTPImportError.invalidPayload("Unsupported Bitwarden PBKDF2 iteration count.")
            }
            seedKey = try TOTPCrypto.pbkdf2SHA256(
                password: Array(password.utf8),
                salt: saltBytes,
                iterations: iterations,
                keyLength: 32
            )
        case 1:
            let memoryMiB = UInt64(max(1, (root["kdfMemory"] as? Int) ?? 64))
            let parallelism = UInt32(max(1, (root["kdfParallelism"] as? Int) ?? 4))
            let memBytes = memoryMiB * 1024 * 1024
            guard memBytes <= maxArgonMemoryBytes else {
                throw TOTPImportError.invalidPayload("Unsupported Bitwarden Argon2 memory setting.")
            }
            let hashedSalt = Array(SHA256.hash(data: Data(saltBytes)))
            seedKey = try KdbxArgon2.derive(
                password: Array(password.utf8),
                salt: hashedSalt,
                variant: .argon2id,
                memoryBytes: memBytes,
                iterations: UInt64(iterations),
                parallelism: parallelism,
                outputLength: 32
            )
        default:
            throw TOTPImportError.invalidPayload("Unsupported Bitwarden KDF type: \(kdfType).")
        }

        let ikm = SymmetricKey(data: Data(seedKey))
        let encKey = HKDF<SHA256>.expand(pseudoRandomKey: ikm, info: Data("enc".utf8), outputByteCount: 32)
        let macKey = HKDF<SHA256>.expand(pseudoRandomKey: ikm, info: Data("mac".utf8), outputByteCount: 32)

        if let validationString = root["encKeyValidation_DO_NOT_EDIT"] as? String {
            guard (try? decryptBitwardenEncString(validationString, encKey: encKey, macKey: macKey)) != nil else {
                throw TOTPImportError.incorrectPassword(formatName: "Bitwarden Export")
            }
        }
        guard let plaintext = try? decryptBitwardenEncString(encryptedData, encKey: encKey, macKey: macKey),
              let vaultObj = try? JSONSerialization.jsonObject(with: plaintext) as? [String: Any]
        else {
            throw TOTPImportError.incorrectPassword(formatName: "Bitwarden Export")
        }
        return vaultObj
    }

    private static func decryptBitwardenEncString(
        _ value: String,
        encKey: SymmetricKey,
        macKey: SymmetricKey
    ) throws -> Data {
        guard value.hasPrefix("2.") else {
            throw TOTPImportError.invalidPayload("Unsupported Bitwarden cipher string type.")
        }
        let payload = String(value.dropFirst(2))
        let parts = payload.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let iv = Data(base64Encoded: parts[0], options: .ignoreUnknownCharacters),
              let ciphertext = Data(base64Encoded: parts[1], options: .ignoreUnknownCharacters),
              let mac = Data(base64Encoded: parts[2], options: .ignoreUnknownCharacters)
        else {
            throw TOTPImportError.invalidPayload("Malformed Bitwarden encrypted payload.")
        }
        var signed = Data()
        signed.append(iv)
        signed.append(ciphertext)
        let expectedMAC = Data(HMAC<SHA256>.authenticationCode(for: signed, using: macKey))
        guard TOTPCrypto.constantTimeEqual(expectedMAC, mac) else {
            throw TOTPCrypto.constantTimeEqual(expectedMAC, mac)
                ? TOTPImportError.invalidPayload("MAC")
                : TOTPImportError.incorrectPassword(formatName: "Bitwarden Export")
        }
        let encKeyData = encKey.withUnsafeBytes { Data($0) }
        return try TOTPCrypto.decryptAES256CBC(key: encKeyData, iv: iv, ciphertext: ciphertext)
    }

    // MARK: - Proton Authenticator Encrypted JSON

    static func decryptProtonAuthenticator(root: [String: Any], password: String?) throws -> [String: Any] {
        guard let password else {
            throw TOTPImportError.passwordRequired(formatName: "Proton Authenticator")
        }
        guard let saltB64 = root["salt"] as? String,
              let contentB64 = root["content"] as? String,
              let salt = Data(base64Encoded: saltB64, options: .ignoreUnknownCharacters),
              let content = Data(base64Encoded: contentB64, options: .ignoreUnknownCharacters),
              salt.count == 16,
              content.count > 28
        else {
            throw TOTPImportError.invalidPayload("Invalid Proton Authenticator export.")
        }
        guard let derivedKey = try? KdbxArgon2.derive(
            password: Array(password.utf8),
            salt: [UInt8](salt),
            variant: .argon2id,
            memoryBytes: 19 * 1024 * 1024,
            iterations: 2,
            parallelism: 1,
            outputLength: 32
        ) else {
            throw TOTPImportError.invalidPayload("Failed to derive Proton export key.")
        }
        let nonce = content.prefix(12)
        let encrypted = content.dropFirst(12)
        guard let plaintext = try? TOTPCrypto.decryptAESGCM(
            key: Data(derivedKey),
            nonce: Data(nonce),
            ciphertextAndTag: Data(encrypted),
            aad: protonAAD
        ),
            let decoded = try? JSONSerialization.jsonObject(with: plaintext) as? [String: Any]
        else {
            throw TOTPImportError.incorrectPassword(formatName: "Proton Authenticator")
        }
        return decoded
    }

    // MARK: - andOTP Encrypted Binary (.aes)

    static func decryptAndOTPBinary(_ data: Data, password: String?) throws -> [[String: Any]] {
        guard let password else {
            throw TOTPImportError.passwordRequired(formatName: "andOTP Backup")
        }
        let bytes = [UInt8](data)
        guard bytes.count >= 28 else {
            throw TOTPImportError.invalidPayload("Invalid andOTP encrypted file.")
        }
        let iterations = (Int(bytes[0]) << 24) | (Int(bytes[1]) << 16) | (Int(bytes[2]) << 8) | Int(bytes[3])
        guard iterations > 0, iterations <= 160_000 else {
            throw TOTPImportError.invalidPayload("Unsupported andOTP iteration count.")
        }
        let salt = Array(bytes[4..<16])
        let nonce = Data(bytes[16..<28])
        let ciphertextAndTag = Data(bytes[28...])
        guard let key = try? TOTPCrypto.pbkdf2SHA1(
            password: Array(password.utf8),
            salt: salt,
            iterations: iterations,
            keyLength: 32
        ),
            let plaintext = try? TOTPCrypto.decryptAESGCM(
                key: Data(key),
                nonce: nonce,
                ciphertextAndTag: ciphertextAndTag
            ),
            let entries = try? JSONSerialization.jsonObject(with: plaintext) as? [[String: Any]]
        else {
            throw TOTPImportError.incorrectPassword(formatName: "andOTP Backup")
        }
        return entries
    }

    // MARK: - Open Authenticator Encrypted JSON

    static func decryptOpenAuthenticator(root: [String: Any], password: String?) throws -> [TOTPAccount] {
        guard let password else {
            throw TOTPImportError.passwordRequired(formatName: "Open Authenticator Backup")
        }
        guard let saltB64 = root["salt"] as? String,
              let sigB64 = root["passwordSignature"] as? String,
              let salt = Data(base64Encoded: saltB64, options: .ignoreUnknownCharacters),
              let signature = Data(base64Encoded: sigB64, options: .ignoreUnknownCharacters),
              salt.count == 32,
              signature.count == 32,
              let totps = root["totps"] as? [[String: Any]]
        else {
            throw TOTPImportError.invalidPayload("Invalid Open Authenticator backup.")
        }
        guard let derivedKey = try? KdbxArgon2.derive(
            password: Array(password.utf8),
            salt: [UInt8](salt),
            variant: .argon2id,
            memoryBytes: 4096 * 1024,
            iterations: 3,
            parallelism: 8,
            outputLength: 32
        ) else {
            throw TOTPImportError.invalidPayload("Failed to derive Open Authenticator key.")
        }
        let keyData = Data(derivedKey)
        let computedSig = Data(HMAC<SHA256>.authenticationCode(for: Data(password.utf8), using: SymmetricKey(data: keyData)))
        guard TOTPCrypto.constantTimeEqual(computedSig, signature) else {
            throw TOTPImportError.incorrectPassword(formatName: "Open Authenticator Backup")
        }

        var results: [TOTPAccount] = []
        for entry in totps {
            guard let secretBytes = byteArray(entry["secret"]),
                  let secret = decryptOpenAuthField(secretBytes, key: keyData),
                  TOTPEngine.decodeBase32(secret) != nil
            else {
                throw TOTPImportError.invalidPayload("Corrupted entry inside Open Authenticator backup.")
            }
            let label = byteArray(entry["label"]).flatMap { decryptOpenAuthField($0, key: keyData) } ?? ""
            let issuer = byteArray(entry["issuer"]).flatMap { decryptOpenAuthField($0, key: keyData) } ?? ""
            let uuidFallback = (entry["uuid"] as? String) ?? ""
            let username = label.isEmpty ? uuidFallback : label
            let digits = (entry["digits"] as? Int) ?? 6
            let period = (entry["validity"] as? Int) ?? 30
            let algo = parseAlgorithm(entry["algorithm"] as? String)
            results.append(TOTPAccount(
                issuer: issuer.isEmpty ? (username.isEmpty ? "Account" : username) : issuer,
                username: username,
                secret: secret,
                kind: .totp,
                algorithm: algo,
                digits: digits,
                period: period
            ))
        }
        return results
    }

    private static func decryptOpenAuthField(_ bytes: [UInt8], key: Data) -> String? {
        guard bytes.count >= 28 else { return nil }
        let nonce = Data(bytes.prefix(12))
        let ciphertextAndTag = Data(bytes.dropFirst(12))
        guard let plaintext = try? TOTPCrypto.decryptAESGCM(key: key, nonce: nonce, ciphertextAndTag: ciphertextAndTag) else {
            return nil
        }
        return String(data: plaintext, encoding: .utf8)
    }

    private static func byteArray(_ value: Any?) -> [UInt8]? {
        guard let ints = value as? [Int] else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(ints.count)
        for v in ints {
            guard (0...255).contains(v) else { return nil }
            bytes.append(UInt8(v))
        }
        return bytes
    }

    static func parseAlgorithm(_ raw: String?) -> TOTPAlgorithm {
        switch (raw ?? "SHA1").uppercased().replacingOccurrences(of: "-", with: "") {
        case "SHA256", "HMACSHA256": return .sha256
        case "SHA512", "HMACSHA512": return .sha512
        default: return .sha1
        }
    }
}
