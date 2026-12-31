import AppKit
import CryptoKit
import Foundation
import Security

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@main
@MainActor
struct BitwardenTests {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        testServerEndpoints()
        testCryptoAndEncStrings()
        testOrgKeyRSAUnwrap()
        await testCodecAndVaultCache()
        await testFullServiceMockFlow()
        await testAPIKeyNewDeviceAndArgonSyncFlow()
        await testPhase3SessionConflictSearchAndFolders()
        testPassphraseGenerator()
        await testOrgAndCollectionAssignment()
        await testAttachmentsSSHKeysAndPasskeys()
        testPrivacyAndRedactionGuards()

        print("BitwardenTests: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Server Presets

    static func testServerEndpoints() {
        let us = BitwardenServerPreset.us.endpoints()
        let eu = BitwardenServerPreset.eu.endpoints()
        let selfHosted = BitwardenServerPreset.custom.endpoints(customBaseURL: "vault.mycompany.internal/")
        expect(us?.apiBaseURL.absoluteString == "https://api.bitwarden.com", "US API endpoint")
        expect(eu?.identityBaseURL.absoluteString == "https://identity.bitwarden.eu", "EU identity endpoint")
        expect(selfHosted?.apiBaseURL.absoluteString == "https://vault.mycompany.internal/api", "Custom API path")
        expect(
            selfHosted?.identityBaseURL.absoluteString == "https://vault.mycompany.internal/identity",
            "Custom identity path")
        let pastedURL = BitwardenServerPreset.custom.endpoints(customBaseURL: "https://vw.home.lan:8443/#/vault?x=1")
        expect(pastedURL?.apiBaseURL.absoluteString == "https://vw.home.lan:8443/api", "Vaultwarden fragment stripped")
        expect(BitwardenServerPreset.custom.endpoints(customBaseURL: "") == nil, "Empty custom URL rejected")
    }

    // MARK: - Cryptography & EncString

    static func testCryptoAndEncStrings() {
        do {
            let pbkdf2 = BitwardenKdfConfig(kdf: 0, kdfIterations: 5_000, kdfMemory: nil, kdfParallelism: nil)
            let mk = try BitwardenCrypto.deriveAccountKey(
                password: "CorrectHorseBatteryStaple",
                email: "Alice@Example.com ",
                kdf: pbkdf2)
            expect(mk.count == 32, "PBKDF2 master key is 32 bytes")
            let mkLower = try BitwardenCrypto.deriveAccountKey(
                password: "CorrectHorseBatteryStaple",
                email: "alice@example.com",
                kdf: pbkdf2)
            expect(mk == mkLower, "Email normalization matches for KDF salt")

            let stretched = try BitwardenCrypto.stretchAccountKey(mk)
            let hash = try BitwardenCrypto.derivePasswordHash(
                accountKey: mk, password: "CorrectHorseBatteryStaple")
            expect(!hash.isEmpty, "Master password hash generated")

            let argon = BitwardenKdfConfig(kdf: 1, kdfIterations: 2, kdfMemory: 16, kdfParallelism: 1)
            let argonMK = try BitwardenCrypto.deriveAccountKey(
                password: "CorrectHorseBatteryStaple", email: "alice@example.com", kdf: argon)
            expect(argonMK.count == 32, "Argon2id master key is 32 bytes")

            let pair = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256),
                macKey: SymmetricKey(size: .bits256))
            let encProtected = try BitwardenCrypto.encryptEncStringData(
                pair.encKey.withUnsafeBytes { Data($0) } + pair.macKey.withUnsafeBytes { Data($0) },
                keys: stretched)
            let unwrapped = try BitwardenCrypto.unwrapSymmetricKey(
                protectedKey: encProtected, stretchedKey: stretched)
            let unwrappedEnc = unwrapped.encKey.withUnsafeBytes { Data($0) }
            let origEnc = pair.encKey.withUnsafeBytes { Data($0) }
            expect(unwrappedEnc == origEnc, "Symmetric key wrap/unwrap round-trips")

            let cipher = try BitwardenCrypto.encryptEncString("s3cr3t-token", keys: pair) ?? ""
            expect(cipher.hasPrefix("2."), "Type-2 EncString prefix")
            let plain = try BitwardenCrypto.decryptEncString(cipher, keys: pair)
            expect(plain == "s3cr3t-token", "EncString decrypt round-trips")

            var tampered = cipher
            tampered.removeLast()
            tampered.append(cipher.last == "A" ? "B" : "A")
            var threwTamper = false
            do {
                _ = try BitwardenCrypto.decryptEncString(tampered, keys: pair)
            } catch BitwardenError.invalidVaultPassword {
                threwTamper = true
            }
            expect(threwTamper, "Tampered MAC fails verification")
        } catch {
            expect(false, "Unexpected crypto error: \(error)")
        }
    }

    // MARK: - Org RSA-OAEP Key Unwrap

    static func testOrgKeyRSAUnwrap() {
        do {
            let keyAttrs: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeRSA,
                kSecAttrKeySizeInBits: 2048
            ]
            var cfErr: Unmanaged<CFError>?
            guard let privKey = SecKeyCreateRandomKey(keyAttrs as CFDictionary, &cfErr),
                  let pubKey = SecKeyCopyPublicKey(privKey),
                  let pkcs1Data = SecKeyCopyExternalRepresentation(privKey, &cfErr) as Data?
            else {
                expect(false, "Failed to generate test RSA keypair")
                return
            }

            // Build PKCS#8 PrivateKeyInfo wrapper around PKCS#1 RSA key to test stripPKCS8RSAPrivateKeyHeader
            let pkcs8 = wrapPKCS1InPKCS8(pkcs1Data)
            let userKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256),
                macKey: SymmetricKey(size: .bits256))
            let encPriv = try BitwardenCrypto.encryptEncStringData(pkcs8, keys: userKeys)

            let orgRaw = Data((0..<64).map { UInt8(($0 * 7) & 0xFF) })
            guard let rsaEncryptedOrg = SecKeyCreateEncryptedData(
                pubKey, .rsaEncryptionOAEPSHA1, orgRaw as CFData, &cfErr) as Data?
            else {
                expect(false, "RSA encryption failed")
                return
            }
            let type4OrgKey = "4.\(rsaEncryptedOrg.base64EncodedString())"

            let decodedPriv = try BitwardenCrypto.unwrapRSAPrivateKey(
                encryptedPrivateKey: encPriv, userKeys: userKeys)
            let unwrappedOrg = try BitwardenCrypto.unwrapOrganizationKey(
                encryptedOrgKey: type4OrgKey, privateKey: decodedPriv)
            let unwrappedBytes = unwrappedOrg.encKey.withUnsafeBytes { Data($0) }
                + unwrappedOrg.macKey.withUnsafeBytes { Data($0) }
            expect(unwrappedBytes == orgRaw, "Org key RSA-OAEP + PKCS#8 unwrap round-trips")
        } catch {
            expect(false, "Org key unwrap threw: \(error)")
        }
    }

    private static func wrapPKCS1InPKCS8(_ pkcs1: Data) -> Data {
        let algID: [UInt8] = [
            0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00
        ]
        let version: [UInt8] = [0x02, 0x01, 0x00]
        var octet = Data([0x04])
        octet.append(asn1Length(pkcs1.count))
        octet.append(pkcs1)

        var body = Data(version)
        body.append(contentsOf: algID)
        body.append(octet)

        var seq = Data([0x30])
        seq.append(asn1Length(body.count))
        seq.append(body)
        return seq
    }

    private static func asn1Length(_ len: Int) -> Data {
        if len < 0x80 { return Data([UInt8(len)]) }
        if len <= 0xFF { return Data([0x81, UInt8(len)]) }
        return Data([0x82, UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
    }

    // MARK: - Sync Codec & Vault Cache

    static func testCodecAndVaultCache() async {
        do {
            let kdf = BitwardenKdfConfig(kdf: 0, kdfIterations: 1_000, kdfMemory: nil, kdfParallelism: nil)
            let mk = try BitwardenCrypto.deriveAccountKey(password: "pw", email: "u@example.com", kdf: kdf)
            let stretched = try BitwardenCrypto.stretchAccountKey(mk)
            let userKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256),
                macKey: SymmetricKey(size: .bits256))
            let syncJSON = try buildSyntheticSyncJSON(stretched: stretched, userKeys: userKeys)

            let decoded = try BitwardenCipherCodec.decodeSync(data: syncJSON, stretchedKey: stretched)
            expect(decoded.folders.count == 1 && decoded.folders[0].name == "Work", "Folder decrypted")
            expect(decoded.items.count == 4, "All 4 item types decoded")

            let login = decoded.items.first { $0.type == .login }
            expect(login?.name == "GitHub", "Login name decrypted")
            expect(login?.username == "alice", "Login username decrypted")
            expect(login?.totpConfig != nil, "TOTP secret parsed on login")
            expect(login?.reprompt == true, "Reprompt flag preserved")
            expect(login?.fields.first?.isProtected == true, "Hidden custom field preserved")

            let draft = BitwardenItemDraft(
                folderId: decoded.folders[0].id,
                type: .card,
                name: "Corporate Amex",
                card: .init(
                    cardholderName: "Alice",
                    brand: "Amex",
                    number: "378282246310005",
                    expMonth: "08",
                    expYear: "2029",
                    code: "1234"),
                favorite: true,
                reprompt: false)
            let encoded = try BitwardenCipherCodec.encodeCipherRequest(draft: draft, keys: userKeys)
            var syntheticRaw = encoded
            syntheticRaw["id"] = "cipher-card-99"
            let redecoded = BitwardenCipherCodec.decodeCipher(
                syntheticRaw, userKeys: userKeys, orgKeys: [:], folderMap: [decoded.folders[0].id: "Work"])
            expect(redecoded?.name == "Corporate Amex", "Encoded cipher name round-trips")
            expect(redecoded?.card?.code == "1234", "Encoded card CVV round-trips")
            expect(redecoded?.folderName == "Work", "Folder map resolves encoded cipher folder")

            // Test BitwardenVaultCache permissions & round-trip
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("bw-cache-test-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            let cache = BitwardenVaultCache(directoryURL: tempDir)
            try cache.save(syncData: syncJSON)
            expect(cache.hasCache, "Vault cache written to disk")

            let attrs = try FileManager.default.attributesOfItem(atPath: cache.cacheFileURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            expect(perms == 0o600, "Vault cache file enforces 0600 permissions")

            let loaded = try cache.load()
            expect(loaded?.syncData == syncJSON, "Vault cache payload matches byte-for-byte")
            cache.clear()
            expect(!cache.hasCache, "Vault cache cleared")
        } catch {
            expect(false, "Codec/cache test error: \(error)")
        }
    }

    // MARK: - End-to-End Service with MockURLProtocol

    static func testFullServiceMockFlow() async {
        let suite = "test.bw.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let keychain = KeychainSecretStore(scope: suite)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-service-\(UUID().uuidString)", isDirectory: true)
        let cache = BitwardenVaultCache(directoryURL: tempDir)
        defer {
            MockURLProtocol.handler = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
            try? keychain.removeSecret(for: "masterPassword")
            try? keychain.removeSecret(for: "refreshToken")
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = BitwardenAPIClient(session: session)
        let service = BitwardenService(defaults: defaults, keychain: keychain, apiClient: client, cache: cache)
        service.serverPreset = .custom
        service.customServerURL = "https://vault.test.local"
        service.email = "alice@test.local"

        do {
            let kdf = BitwardenKdfConfig(kdf: 0, kdfIterations: 1_000, kdfMemory: nil, kdfParallelism: nil)
            let mk = try BitwardenCrypto.deriveAccountKey(
                password: "MasterPassword123!", email: "alice@test.local", kdf: kdf)
            let stretched = try BitwardenCrypto.stretchAccountKey(mk)
            let userKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256),
                macKey: SymmetricKey(size: .bits256))
            let syncBytes = try buildSyntheticSyncJSON(stretched: stretched, userKeys: userKeys)

            var editedCipherIDs: [String] = []
            var trashedCipherIDs: [String] = []
            var restoredCipherIDs: [String] = []
            var purgedCipherIDs: [String] = []
            var preloginCount = 0
            var networkOffline = false
            var currentSyncBytes = syncBytes

            MockURLProtocol.handler = { req in
                if networkOffline {
                    throw URLError(.notConnectedToInternet)
                }
                let urlStr = req.url?.absoluteString ?? ""
                let okResp = HTTPURLResponse(
                    url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let badResp = HTTPURLResponse(
                    url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!

                if urlStr.hasSuffix("/identity/accounts/prelogin/password") {
                    preloginCount += 1
                    let body = try JSONSerialization.data(withJSONObject: [
                        "kdf": 0, "kdfIterations": 1_000
                    ])
                    return (okResp, body)
                }
                if urlStr.hasSuffix("/identity/connect/token") {
                    let bodyData = readHTTPBody(req)
                    let bodyText = String(data: bodyData, encoding: .utf8) ?? ""
                    if bodyText.contains("twoFactorToken=654321") {
                        let json = try JSONSerialization.data(withJSONObject: [
                            "access_token": "tok_live_1",
                            "refresh_token": "ref_live_1",
                            "expires_in": 3600
                        ])
                        return (okResp, json)
                    }
                    let challenge = try JSONSerialization.data(withJSONObject: [
                        "error": "invalid_grant",
                        "TwoFactorProviders": [0, 1]
                    ])
                    return (badResp, challenge)
                }
                if urlStr.contains("/api/sync") {
                    return (okResp, currentSyncBytes)
                }
                if urlStr.hasSuffix("/api/folders") && req.httpMethod == "POST" {
                    let json = try JSONSerialization.data(withJSONObject: ["id": "folder-new-2"])
                    return (okResp, json)
                }
                if urlStr.hasSuffix("/api/ciphers") && req.httpMethod == "POST" {
                    let json = try JSONSerialization.data(withJSONObject: ["id": "cipher-created-1"])
                    return (okResp, json)
                }
                if urlStr.hasSuffix("/delete") && req.httpMethod == "PUT" {
                    trashedCipherIDs.append(req.url?.path ?? "")
                    return (okResp, Data("{}".utf8))
                }
                if urlStr.hasSuffix("/restore") && req.httpMethod == "PUT" {
                    restoredCipherIDs.append(req.url?.path ?? "")
                    return (okResp, Data("{}".utf8))
                }
                if urlStr.contains("/api/ciphers/") && req.httpMethod == "PUT" {
                    editedCipherIDs.append(req.url?.lastPathComponent ?? "")
                    let json = try JSONSerialization.data(withJSONObject: ["id": req.url?.lastPathComponent ?? ""])
                    return (okResp, json)
                }
                if urlStr.contains("/api/ciphers/") && req.httpMethod == "DELETE" {
                    purgedCipherIDs.append(req.url?.lastPathComponent ?? "")
                    return (okResp, Data("{}".utf8))
                }
                return (okResp, Data("{}".utf8))
            }

            let connResult = await service.testConnection()
            expect((try? connResult.get().kdfIterations) == 1_000, "testConnection parses prelogin KDF")

            // 1. Trigger 2FA challenge first
            let initialUnlock = await service.unlock(vaultPassword: "MasterPassword123!")
            expect(!initialUnlock, "Login stops for 2FA challenge")
            expect(service.pendingTwoFactor?.providers.contains(.authenticator) == true, "Authenticator 2FA offered")
            expect(service.errorMessage == nil, "2FA prompt does not show a red error")
            let preloginAfterStepOne = preloginCount

            // 2. Verify Back/cancel resets step 2 cleanly, then re-enter step 2
            service.cancelTwoFactor()
            expect(service.pendingTwoFactor == nil && service.errorMessage == nil, "cancelTwoFactor clears state")
            let secondPrompt = await service.unlock(vaultPassword: "MasterPassword123!")
            expect(!secondPrompt && service.pendingTwoFactor != nil, "Second login stops for 2FA again")
            let preloginBeforeStepTwo = preloginCount
            expect(preloginBeforeStepTwo == preloginAfterStepOne + 1, "Fresh login calls prelogin once")

            // 3. Complete unlock with spaced 2FA code and cached password/derived key
            let twoFactorUnlock = await service.unlock(
                vaultPassword: "",
                twoFactorCode: "654 321",
                twoFactorProvider: .authenticator,
                rememberTwoFactor: true)
            expect(twoFactorUnlock && service.isUnlocked, "2FA login unlocks vault")
            expect(preloginCount == preloginBeforeStepTwo, "2FA submission reuses prelogin and derived key")
            expect(service.hasCachedOfflineVault, "Offline vault flag set after sync")
            expect(service.pendingTwoFactor == nil, "2FA challenge cleared")
            expect(service.activeItemsCount == 3, "Non-trash active items counted")
            expect(service.trashedItemsCount == 1, "Trashed item counted")

            // 3. Verify reprompt protection + concealed pasteboard + resumedItem
            if let repromptLogin = service.items.first(where: { $0.reprompt }) {
                service.copyPassword(for: repromptLogin)
                expect(service.pendingReprompt?.itemID == repromptLogin.id, "Reprompt blocks unverified password copy")
                expect(!service.submitReprompt(vaultPassword: "wrong"), "Wrong reprompt rejected")
                expect(service.submitReprompt(vaultPassword: "MasterPassword123!"), "Correct reprompt passes")
                expect(service.pendingReprompt == nil, "Pending reprompt cleared")
                expect(service.resumedItem?.id == repromptLogin.id, "Copy sets resumedItem for quick reopen")

                let pbTypes = NSPasteboard.general.types ?? []
                let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
                expect(pbTypes.contains(concealed), "Password copy marks pasteboard ConcealedType")

                service.copyTotpCode(for: repromptLogin)
                let totpText = NSPasteboard.general.string(forType: .string) ?? ""
                expect(totpText.count == 6 && totpText.allSatisfy(\.isNumber), "TOTP copy writes 6-digit code")

                service.copyUsername(for: repromptLogin)
                expect(
                    NSPasteboard.general.string(forType: .string) == "alice",
                    "Username copy writes plaintext username")
            } else {
                expect(false, "Expected reprompt login in fixture")
            }

            // 4. Filter checks & arrow movement
            service.setFilter(.totp)
            expect(service.filteredItems.count == 1, "TOTP filter isolates items with 2FA")
            service.setFilter(.trash)
            expect(service.filteredItems.count == 1, "Trash filter isolates trashed items")
            service.setFilter(.all)
            service.searchQuery = "Visa"
            expect(service.filteredItems.first?.type == .card, "Search narrows to card item")
            service.searchQuery = ""
            service.moveSelection(by: 1)

            // 5. Create Folder + Create/Edit/Favorite/Trash/Restore/Purge Item
            let folderCreated = await service.createFolder(name: "Personal")
            expect(folderCreated, "Folder creation succeeded via API")
            service.beginCreateItem(defaultType: .secureNote)
            service.editorDraft?.name = "Recovery Kit"
            service.editorDraft?.notes = "Offline backup keys"
            currentSyncBytes = syncBytes
            let itemCreated = await service.saveDraft()
            expect(itemCreated, "Cipher create request succeeded")

            if let cardItem = service.items.first(where: { $0.type == .card }) {
                service.openEditor(for: cardItem)
                service.editorDraft?.name = "Corporate Visa"
                let updated = await service.saveDraft()
                expect(updated, "Cipher update PUT request succeeded")
                expect(editedCipherIDs.contains(cardItem.id), "Edit hit PUT /api/ciphers/{id}")

                let favToggled = await service.toggleFavorite(for: cardItem)
                expect(favToggled, "Toggle favorite updated cipher")
                let softDeleted = await service.deleteItem(cardItem)
                expect(softDeleted, "Soft delete moved item to Trash")
                expect(trashedCipherIDs.contains("/api/ciphers/\(cardItem.id)/delete"), "Soft delete endpoint hit")
            }

            if let trashedItem = service.items.first(where: \.isInTrash) {
                let restored = await service.restoreItem(trashedItem)
                expect(restored, "Restore endpoint succeeded")
                expect(restoredCipherIDs.contains("/api/ciphers/\(trashedItem.id)/restore"), "Restore endpoint hit")

                service.onConfirm = { _, _, _ in true }
                let purged = await service.deleteItem(trashedItem)
                expect(purged, "Permanent delete confirmed and succeeded")
                expect(purgedCipherIDs.contains(trashedItem.id), "DELETE endpoint hit")
            }

            // 6. Lock, offline cache fallback, and sign out cleanup
            service.lockVault()
            expect(!service.isUnlocked, "Vault locks and clears memory")
            expect(service.items.isEmpty, "In-memory items wiped on lock")

            networkOffline = true
            let offlineUnlock = await service.unlock(vaultPassword: "MasterPassword123!")
            expect(offlineUnlock && service.isUnlocked, "Offline cache fallback unlocks when network unavailable")
            expect(service.isOfflineSession, "Offline session flag set")

            service.signOut()
            expect(!service.isUnlocked && !service.hasCachedOfflineVault, "Sign out clears vault and cache flag")
        } catch {
            expect(false, "Service integration threw: \(error)")
        }
    }

    static func testAPIKeyNewDeviceAndArgonSyncFlow() async {
        let suite = "test.bw.api.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let keychain = KeychainSecretStore(scope: suite)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-api-\(UUID().uuidString)", isDirectory: true)
        let cache = BitwardenVaultCache(directoryURL: tempDir)
        defer {
            MockURLProtocol.handler = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
            try? keychain.removeSecret(for: "masterPassword")
            try? keychain.removeSecret(for: "apiClientId")
            try? keychain.removeSecret(for: "apiClientSecret")
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = BitwardenAPIClient(session: URLSession(configuration: config))
        let service = BitwardenService(defaults: defaults, keychain: keychain, apiClient: client, cache: cache)
        service.serverPreset = .custom
        service.customServerURL = "https://vault.argon.local"
        service.email = "org@argon.local"

        do {
            // Build Argon2id sync payload with an Org Type-4 RSA cipher
            let kdf = BitwardenKdfConfig(kdf: 1, kdfIterations: 2, kdfMemory: 16, kdfParallelism: 1)
            let mk = try BitwardenCrypto.deriveAccountKey(password: "ArgonPass!", email: "org@argon.local", kdf: kdf)
            let stretched = try BitwardenCrypto.stretchAccountKey(mk)
            let userKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))

            var cfErr: Unmanaged<CFError>?
            let rsaKey = SecKeyCreateRandomKey([
                kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048
            ] as CFDictionary, &cfErr)!
            let rsaPub = SecKeyCopyPublicKey(rsaKey)!
            let pkcs1 = SecKeyCopyExternalRepresentation(rsaKey, &cfErr)! as Data
            let pkcs8 = wrapPKCS1InPKCS8(pkcs1)
            let encPriv = try BitwardenCrypto.encryptEncStringData(pkcs8, keys: userKeys)

            let orgKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))
            let rawOrg = orgKeys.encKey.withUnsafeBytes { Data($0) }
                + orgKeys.macKey.withUnsafeBytes { Data($0) }
            let encOrg = SecKeyCreateEncryptedData(rsaPub, .rsaEncryptionOAEPSHA1, rawOrg as CFData, &cfErr)! as Data
            let rawUser = userKeys.encKey.withUnsafeBytes { Data($0) }
                + userKeys.macKey.withUnsafeBytes { Data($0) }

            let syncDict: [String: Any] = [
                "Profile": [
                    "Email": "org@argon.local",
                    "Key": try BitwardenCrypto.encryptEncStringData(rawUser, keys: stretched),
                    "PrivateKey": encPriv,
                    "Organizations": [
                        ["Id": "org-1", "Key": "4.\(encOrg.base64EncodedString())"]
                    ]
                ],
                "Folders": [],
                "Collections": [
                    ["Id": "col-1", "OrganizationId": "org-1",
                     "Name": try BitwardenCrypto.encryptEncString("Engineering", keys: orgKeys) ?? ""]
                ],
                "Ciphers": [
                    [
                        "Id": "cipher-org-1",
                        "OrganizationId": "org-1",
                        "CollectionIds": ["col-1"],
                        "Type": 1,
                        "Name": try BitwardenCrypto.encryptEncString("Prod AWS", keys: orgKeys) ?? "",
                        "Login": [
                            "Username": try BitwardenCrypto.encryptEncString("devops", keys: orgKeys) ?? "",
                            "Password": try BitwardenCrypto.encryptEncString("org-secret-99", keys: orgKeys) ?? ""
                        ]
                    ]
                ]
            ]
            let syncBytes = try JSONSerialization.data(withJSONObject: syncDict)

            MockURLProtocol.handler = { req in
                let urlStr = req.url?.absoluteString ?? ""
                let okResp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let badResp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                if urlStr.hasSuffix("/identity/accounts/prelogin/password") {
                    return (okResp, try JSONSerialization.data(withJSONObject: [
                        "kdf": 1, "kdfIterations": 2, "kdfMemory": 16, "kdfParallelism": 1
                    ]))
                }
                if urlStr.hasSuffix("/identity/connect/token") {
                    let body = String(data: readHTTPBody(req), encoding: .utf8) ?? ""
                    if body.contains("grant_type=client_credentials") {
                        return (okResp, try JSONSerialization.data(withJSONObject: [
                            "access_token": "tok_api_key",
                            "expires_in": 3600,
                            "Kdf": 1, "KdfIterations": 2, "KdfMemory": 16, "KdfParallelism": 1
                        ]))
                    }
                    if body.contains("newDeviceOtp=998877") {
                        return (okResp, try JSONSerialization.data(withJSONObject: [
                            "access_token": "tok_new_dev", "expires_in": 3600
                        ]))
                    }
                    return (badResp, try JSONSerialization.data(withJSONObject: [
                        "ErrorModel": ["Message": "New device verification required."]
                    ]))
                }
                if urlStr.contains("/api/sync") {
                    return (okResp, syncBytes)
                }
                return (okResp, Data("{}".utf8))
            }

            // Test New Device Email OTP prompt & submission
            let needsOTP = await service.unlock(vaultPassword: "ArgonPass!")
            expect(!needsOTP && service.pendingTwoFactor?.isNewDeviceVerification == true, "New Device OTP detected")
            let okOTP = await service.unlock(
                vaultPassword: "ArgonPass!", twoFactorCode: "998877", twoFactorProvider: .newDeviceOtp)
            expect(okOTP && service.isUnlocked, "New Device OTP unlocks vault")
            expect(service.items.first?.name == "Prod AWS", "PascalCase + Org RSA Type-4 cipher decrypted")
            expect(service.items.first?.password == "org-secret-99", "Org shared cipher password matches")
            service.lockVault()

            // Test Personal API Key flow (client_credentials + Argon2id)
            service.authMethod = .apiKey
            let apiOK = await service.unlock(
                vaultPassword: "ArgonPass!",
                apiClientID: "user.api-123",
                apiClientSecret: "secret_xyz")
            expect(apiOK && service.isUnlocked, "Personal API key unlocks Argon2id + Org vault")
            expect(service.hasStoredAPIKey, "API key persisted in sealed store")

            if let first = service.filteredItems.first {
                service.selectItem(first)
                service.handlePaletteOpen()
                expect(service.resumedItem?.id == first.id, "handlePaletteOpen resumes selected item")
            }

            // Verify 24-hour (1 day) auto-lock across sleep vs short timeout lock-on-sleep
            service.autoLockMinutes = 1440
            expect(service.isUnlocked, "Bitwarden stays unlocked after setting 24-hour timeout")
            service.handleWorkspaceSleepEvent()
            expect(service.isUnlocked, "Bitwarden stays unlocked across short sleep when set to 24 hours")
            service.enforceAutoLockDeadlineIfNeeded(now: Date().addingTimeInterval(23 * 3600))
            expect(service.isUnlocked, "Bitwarden stays unlocked at 23 hours")
            service.enforceAutoLockDeadlineIfNeeded(now: Date().addingTimeInterval(24 * 3600 + 5))
            expect(!service.isUnlocked, "Bitwarden locks once 24-hour deadline elapses")
        } catch {
            expect(false, "API key / Argon2id org test threw: \(error)")
        }
    }

    // MARK: - Phase 3: Session Safety, Conflicts, Folders, Query, Sort & Passkeys

    static func testPhase3SessionConflictSearchAndFolders() async {
        // Pure policy checks: BitwardenSession, BitwardenOrder, BitwardenQuery
        var session = BitwardenSession()
        let firstTicket = session.generation
        expect(session.accepts(firstTicket), "Active session accepts current ticket")
        session.invalidate()
        expect(!session.accepts(firstTicket), "Invalidated session rejects stale ticket")
        expect(
            BitwardenSession.mayWrite(unlocked: true, offline: false, busy: false, needsRefresh: false),
            "mayWrite allows healthy online session")
        expect(
            !BitwardenSession.mayWrite(unlocked: true, offline: true, busy: false, needsRefresh: false),
            "mayWrite blocks offline session")
        expect(
            !BitwardenSession.mayWrite(unlocked: true, offline: false, busy: true, needsRefresh: false),
            "mayWrite blocks busy session")
        expect(
            !BitwardenSession.mayWrite(unlocked: true, offline: false, busy: false, needsRefresh: true),
            "mayWrite blocks stale session")

        let passkeyItem = BitwardenItem(
            id: "pk-1", organizationId: nil, folderId: nil, folderName: "Security", collectionIds: [],
            type: .login, name: "Passkey Login", username: "bob@example.com", password: "",
            uris: [.init(uri: "https://keys.example.com", match: 3)], totpRaw: "", totpConfig: nil,
            notes: "", card: nil, identity: nil, fields: [], favorite: true, reprompt: false,
            deletedDate: nil, revisionDate: Date(timeIntervalSince1970: 200), creationDate: nil,
            preservedRawData: nil, hasPasskey: true, serverRevision: "2026-12-27T01:00:00Z")
        let plainItem = BitwardenItem(
            id: "pl-1", organizationId: nil, folderId: nil, folderName: "Work", collectionIds: [],
            type: .login, name: "Alpha Mail", username: "alice@example.com", password: "",
            uris: [.init(uri: "https://mail.example.com", match: 1)], totpRaw: "", totpConfig: nil,
            notes: "", card: nil, identity: nil, fields: [], favorite: false, reprompt: false,
            deletedDate: nil, revisionDate: Date(timeIntervalSince1970: 100), creationDate: nil,
            preservedRawData: nil, hasPasskey: false, serverRevision: "2026-12-26T01:00:00Z")
        expect(BitwardenQuery("has:passkey").matches(passkeyItem), "has:passkey matches passkey item")
        expect(!BitwardenQuery("has:passkey").matches(plainItem), "has:passkey excludes non-passkey item")
        expect(BitwardenQuery("is:favorite folder:security").matches(passkeyItem), "Combined favorite + folder query")
        expect(BitwardenQuery("name:alpha user:alice site:mail.example.com").matches(plainItem), "Field-scoped query operators")
        expect(BitwardenOrder.name.precedes(plainItem, passkeyItem), "Name order sorts alphabetically")
        expect(BitwardenOrder.recent.precedes(passkeyItem, plainItem), "Recent order sorts newest first")
        expect(BitwardenOrder.favorites.precedes(passkeyItem, plainItem), "Favorites order puts favorites first")

        let suite = "test.bw.p3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let keychain = KeychainSecretStore(scope: suite)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-p3-\(UUID().uuidString)", isDirectory: true)
        let cache = BitwardenVaultCache(directoryURL: tempDir)
        defer {
            MockURLProtocol.handler = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
            try? keychain.removeSecret(for: "masterPassword")
            try? keychain.removeSecret(for: "refreshToken")
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let service = BitwardenService(
            defaults: defaults, keychain: keychain,
            apiClient: BitwardenAPIClient(session: URLSession(configuration: config)),
            cache: cache)
        service.serverPreset = .custom
        service.customServerURL = "https://vault.p3.local"
        service.email = "p3@test.local"

        do {
            let kdf = BitwardenKdfConfig(kdf: 0, kdfIterations: 1_000, kdfMemory: nil, kdfParallelism: nil)
            let mk = try BitwardenCrypto.deriveAccountKey(password: "P3Pass!", email: "p3@test.local", kdf: kdf)
            let stretched = try BitwardenCrypto.stretchAccountKey(mk)
            let userKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))
            let rawUser = userKeys.encKey.withUnsafeBytes { Data($0) } + userKeys.macKey.withUnsafeBytes { Data($0) }
            let protectedKey = try BitwardenCrypto.encryptEncStringData(rawUser, keys: stretched)

            let syncDict: [String: Any] = [
                "profile": ["email": "p3@test.local", "key": protectedKey],
                "folders": [["id": "f1", "name": try BitwardenCrypto.encryptEncString("OldName", keys: userKeys) ?? ""]],
                "collections": [],
                "ciphers": [[
                    "id": "c-pk",
                    "type": 1,
                    "folderId": "f1",
                    "revisionDate": "2026-12-27T01:00:00Z",
                    "name": try BitwardenCrypto.encryptEncString("WebAuthn Site", keys: userKeys) ?? "",
                    "login": [
                        "username": try BitwardenCrypto.encryptEncString("p3user", keys: userKeys) ?? "",
                        "password": try BitwardenCrypto.encryptEncString("p3pass", keys: userKeys) ?? "",
                        "uris": [[
                            "uri": try BitwardenCrypto.encryptEncString("https://webauthn.example.com", keys: userKeys) ?? "",
                            "match": 3
                        ]],
                        "fido2Credentials": [["credentialId": "synth-cred-1"]]
                    ]
                ]]
            ]
            let syncBytes = try JSONSerialization.data(withJSONObject: syncDict)

            // Verify codec preserves passkey metadata, revision date, and URI match mode.
            let decoded = try BitwardenCipherCodec.decodeSync(data: syncBytes, stretchedKey: stretched)
            expect(decoded.items.first?.hasPasskey == true, "decodeSync detects fido2Credentials passkey")
            expect(decoded.items.first?.serverRevision == "2026-12-27T01:00:00Z", "decodeSync preserves serverRevision")
            expect(decoded.items.first?.uris.first?.match == 3, "decodeSync preserves URI match mode")
            let roundtripDraft = BitwardenItemDraft(
                itemID: "c-pk", serverRevision: "2026-12-27T01:00:00Z", type: .login,
                name: "WebAuthn Site", username: "p3user", password: "p3pass",
                urisText: "https://webauthn.example.com",
                uriMatches: ["https://webauthn.example.com": 3],
                preservedRawData: decoded.items.first?.preservedRawData)
            let encodedReq = try BitwardenCipherCodec.encodeCipherRequest(draft: roundtripDraft, keys: userKeys)
            expect(
                (encodedReq["lastKnownRevisionDate"] as? String) == "2026-12-27T01:00:00Z",
                "encodeCipherRequest includes lastKnownRevisionDate")
            let loginObj = encodedReq["login"] as? [String: Any]
            let uriArr = loginObj?["uris"] as? [[String: Any]]
            expect((uriArr?.first?["match"] as? Int) == 3, "encodeCipherRequest keeps URI match mode")
            expect(
                (loginObj?["fido2Credentials"] as? [[String: Any]])?.count == 1,
                "encodeCipherRequest preserves fido2Credentials")

            var syncStatus = 200
            var failUpdateWithConflict = false
            var lastUpdateMethod = ""
            var lastDeleteFolderPath = ""
            MockURLProtocol.handler = { req in
                let urlStr = req.url?.absoluteString ?? ""
                let okResp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if urlStr.hasSuffix("/identity/accounts/prelogin/password") {
                    return (okResp, try JSONSerialization.data(withJSONObject: ["kdf": 0, "kdfIterations": 1_000]))
                }
                if urlStr.hasSuffix("/identity/connect/token") {
                    return (okResp, try JSONSerialization.data(withJSONObject: [
                        "access_token": "tok_p3", "expires_in": 3600
                    ]))
                }
                if urlStr.contains("/api/sync") {
                    let resp = HTTPURLResponse(url: req.url!, statusCode: syncStatus, httpVersion: nil, headerFields: nil)!
                    return (resp, syncStatus == 200 ? syncBytes : Data("{\"message\":\"err\"}".utf8))
                }
                if urlStr.contains("/api/ciphers/c-pk") && req.httpMethod == "PUT" && failUpdateWithConflict {
                    let resp = HTTPURLResponse(url: req.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
                    return (resp, Data("{}".utf8))
                }
                if urlStr.contains("/api/folders/f1") && req.httpMethod == "PUT" {
                    lastUpdateMethod = "PUT"
                    return (okResp, Data("{}".utf8))
                }
                if urlStr.contains("/api/folders/f1") && req.httpMethod == "DELETE" {
                    lastDeleteFolderPath = req.url?.path ?? ""
                    return (okResp, Data("{}".utf8))
                }
                return (okResp, Data("{}".utf8))
            }

            let unlocked = await service.unlock(vaultPassword: "P3Pass!")
            expect(unlocked && service.canWrite, "Phase 3 service unlocked online and writable")

            // Sync failure enters needsRefresh read-only state; retry clears it.
            syncStatus = 500
            let failedSync = await service.syncNow(silent: false)
            expect(!failedSync && service.needsRefresh && !service.canWrite, "Failed sync pauses writes with needsRefresh")
            syncStatus = 200
            let recoveredSync = await service.syncNow(silent: false)
            expect(recoveredSync && !service.needsRefresh && service.canWrite, "Retry sync restores write access")

            // 409 conflict surfaced cleanly without crashing or unlocking stale edits.
            if let item = service.items.first {
                service.openEditor(for: item)
                failUpdateWithConflict = true
                let conflictSave = await service.saveDraft()
                expect(!conflictSave && (service.errorMessage?.contains("changed") == true), "409 conflict reported cleanly")
                failUpdateWithConflict = false
                service.cancelForm()
            }

            // Folder rename and delete hit expected endpoints.
            if let folder = service.folders.first {
                service.beginCreateFolder(renaming: folder)
                let renamed = await service.createFolder(name: "Renamed")
                expect(renamed && lastUpdateMethod == "PUT", "Folder rename used PUT")
                service.onConfirm = { _, _, _ in true }
                await service.deleteFolder(folder)
                expect(lastDeleteFolderPath == "/api/folders/f1", "Folder delete used DELETE")
            }

            // Lock during in-flight sync must not re-unlock the vault.
            let syncTask = Task { await service.syncNow(silent: true) }
            service.lockVault()
            let afterLockResult = await syncTask.value
            expect(
                !afterLockResult && !service.isUnlocked && service.items.isEmpty,
                "In-flight sync cannot restore unlocked state after lock")

            // Offline read-only mode blocks writes.
            let offlineOk = await service.unlockFromOfflineCache(vaultPassword: "P3Pass!")
            expect(offlineOk && service.isOfflineSession && !service.canWrite, "Offline session is strictly read-only")
            service.beginCreateItem()
            expect(service.editorDraft == nil, "Offline session refuses beginCreateItem")
        } catch {
            expect(false, "Phase 3 test threw: \(error)")
        }
    }

    // MARK: - Passphrase Generator

    static func testPassphraseGenerator() {
        let words = BitwardenPassphraseGenerator.wordList
        expect(words.count == 1024, "Passphrase wordlist has exactly 1024 words")
        expect(Set(words).count == words.count, "Passphrase wordlist contains no duplicates")
        expect(
            words.allSatisfy { word in
                (4...8).contains(word.count) && word.allSatisfy { $0.isASCII && $0.isLowercase }
            },
            "Passphrase wordlist entries are lowercase ASCII 4..8 chars")

        let defaultPhrase = BitwardenPassphraseGenerator.generate()
        let defaultParts = defaultPhrase.split(separator: "-")
        expect(defaultParts.count == 5, "Default passphrase generates 5 hyphen-separated words")
        expect(
            defaultParts.allSatisfy { $0.first?.isUppercase == true && !$0.contains(where: \.isNumber) },
            "Default passphrase capitalizes each word without adding a digit")

        let samples = Set((0..<12).map { _ in BitwardenPassphraseGenerator.generate() })
        expect(samples.count == 12, "Passphrase generator produces distinct outputs")

        let tooShort = BitwardenPassphraseGenerator.generate(
            config: .init(wordCount: 1, separator: " ", capitalize: false, includeNumber: false),
            randomIndex: { _ in 0 })
        expect(
            tooShort.split(separator: " ").count == BitwardenPassphraseGenerator.minWordCount,
            "Passphrase wordCount clamps to minimum")

        let tooLong = BitwardenPassphraseGenerator.generate(
            config: .init(wordCount: 99, separator: "_", capitalize: false, includeNumber: false),
            randomIndex: { _ in 1 })
        expect(
            tooLong.split(separator: "_").count == BitwardenPassphraseGenerator.maxWordCount,
            "Passphrase wordCount clamps to maximum")

        var sequence = [0, 1, 2, 1, 7]
        let numbered = BitwardenPassphraseGenerator.generate(
            config: .init(wordCount: 3, separator: ".", capitalize: true, includeNumber: true),
            randomIndex: { _ in sequence.removeFirst() })
        let expected = [
            words[0].prefix(1).uppercased() + words[0].dropFirst(),
            words[1].prefix(1).uppercased() + words[1].dropFirst() + "7",
            words[2].prefix(1).uppercased() + words[2].dropFirst()
        ].joined(separator: ".")
        expect(numbered == expected, "Passphrase deterministic separator, capitalization, and digit placement")

        let baseEntropy = BitwardenPassphraseGenerator.estimatedEntropyBits(
            for: .init(wordCount: 5, includeNumber: false))
        expect(abs(baseEntropy - 50.0) < 0.001, "5 words from 1024-word list estimate 50 bits of entropy")
        let numEntropy = BitwardenPassphraseGenerator.estimatedEntropyBits(
            for: .init(wordCount: 5, includeNumber: true))
        expect(
            abs(numEntropy - (50.0 + log2(10.0) + log2(5.0))) < 0.001,
            "Include-number adds digit and position entropy")

        for bound in [1, 10, 1024] {
            let valid = (0..<50).allSatisfy { _ in
                let idx = BitwardenPassphraseGenerator.unbiasedRandomIndex(upperBound: bound)
                return idx >= 0 && idx < bound
            }
            expect(valid, "unbiasedRandomIndex stays within 0..<\(bound)")
        }
    }

    // MARK: - Organization & Collection Assignment

    static func testOrgAndCollectionAssignment() async {
        let colA = BitwardenCollection(id: "col-a", organizationId: "org-1", name: "Engineering")
        let colB = BitwardenCollection(id: "col-b", organizationId: "org-1", name: "Ops", readOnly: true)
        let colOther = BitwardenCollection(id: "col-x", organizationId: "org-2", name: "Finance")

        let filteredPersonal = BitwardenAssignmentPolicy.sanitizedCollectionIDs(
            ["col-a"], organizationID: nil, availableCollections: [colA, colB, colOther])
        expect(filteredPersonal.isEmpty, "Personal items clear collectionIds")

        let filteredOrg = BitwardenAssignmentPolicy.sanitizedCollectionIDs(
            ["col-a", "col-a", "col-x", "col-legacy"],
            organizationID: "org-1",
            availableCollections: [colA, colB, colOther],
            existingCollectionIDs: ["col-legacy"])
        expect(filteredOrg == ["col-a", "col-legacy"], "Sanitizer dedupes, rejects cross-org, keeps existing")

        expect(
            BitwardenAssignmentPolicy.validate(
                draftOrganizationID: "org-2", existingOrganizationID: "org-1",
                collectionIDs: ["col-x"], hasOrganizationKey: true) == .organizationChangeUnsupported,
            "Blocks changing organization on existing org item")
        expect(
            BitwardenAssignmentPolicy.validate(
                draftOrganizationID: "org-1", existingOrganizationID: nil,
                collectionIDs: ["col-a"], hasOrganizationKey: false) == .missingOrganizationKey,
            "Blocks org item when org key is unavailable")
        expect(
            BitwardenAssignmentPolicy.validate(
                draftOrganizationID: "org-1", existingOrganizationID: nil,
                collectionIDs: [], hasOrganizationKey: true) == .collectionRequired,
            "Requires at least one collection when creating org item")
        expect(
            BitwardenAssignmentPolicy.validate(
                draftOrganizationID: "org-1", existingOrganizationID: "org-1",
                collectionIDs: [], hasOrganizationKey: true, existingCollectionIDs: ["col-a"]) == .collectionRequired,
            "Blocks emptying existing org item collections")
        expect(
            BitwardenAssignmentPolicy.validate(
                draftOrganizationID: "org-1", existingOrganizationID: "org-1",
                collectionIDs: [], hasOrganizationKey: true, existingCollectionIDs: []) == nil,
            "Allows saving existing org item that already had zero collections")

        let personalDraft = BitwardenItemDraft(
            organizationId: nil, collectionIds: ["col-a"], type: .secureNote, name: "Note")
        let dummyKeys = BitwardenCrypto.SymmetricKeyPair(
            encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))
        if let personalPayload = try? BitwardenCipherCodec.encodeCipherRequest(
            draft: personalDraft, keys: dummyKeys)
        {
            expect(personalPayload["organizationId"] == nil, "Personal payload omits organizationId")
            expect(personalPayload["collectionIds"] == nil, "Personal payload omits collectionIds")
        } else {
            expect(false, "Failed to encode personal draft")
        }

        let suite = "test.bw.org.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let keychain = KeychainSecretStore(scope: suite)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-org-\(UUID().uuidString)", isDirectory: true)
        let cache = BitwardenVaultCache(directoryURL: tempDir)
        defer {
            MockURLProtocol.handler = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
            try? keychain.removeSecret(for: "masterPassword")
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let service = BitwardenService(
            defaults: defaults, keychain: keychain,
            apiClient: BitwardenAPIClient(session: URLSession(configuration: config)),
            cache: cache)
        service.serverPreset = .custom
        service.customServerURL = "https://vault.org.local"
        service.email = "org-editor@test.local"

        do {
            let kdf = BitwardenKdfConfig(kdf: 0, kdfIterations: 1_000, kdfMemory: nil, kdfParallelism: nil)
            let mk = try BitwardenCrypto.deriveAccountKey(
                password: "OrgPass!", email: "org-editor@test.local", kdf: kdf)
            let stretched = try BitwardenCrypto.stretchAccountKey(mk)
            let userKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))
            let orgKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))

            var cfErr: Unmanaged<CFError>?
            let rsaKey = SecKeyCreateRandomKey([
                kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048
            ] as CFDictionary, &cfErr)!
            let rsaPub = SecKeyCopyPublicKey(rsaKey)!
            let pkcs1 = SecKeyCopyExternalRepresentation(rsaKey, &cfErr)! as Data
            let encPriv = try BitwardenCrypto.encryptEncStringData(wrapPKCS1InPKCS8(pkcs1), keys: userKeys)
            let rawOrg = orgKeys.encKey.withUnsafeBytes { Data($0) }
                + orgKeys.macKey.withUnsafeBytes { Data($0) }
            let encOrg = SecKeyCreateEncryptedData(rsaPub, .rsaEncryptionOAEPSHA1, rawOrg as CFData, &cfErr)! as Data
            let rawUser = userKeys.encKey.withUnsafeBytes { Data($0) }
                + userKeys.macKey.withUnsafeBytes { Data($0) }

            let syncDict: [String: Any] = [
                "profile": [
                    "email": "org-editor@test.local",
                    "key": try BitwardenCrypto.encryptEncStringData(rawUser, keys: stretched),
                    "privateKey": encPriv,
                    "organizations": [
                        ["id": "org-1", "name": "Acme Corp", "key": "4.\(encOrg.base64EncodedString())"]
                    ]
                ],
                "folders": [],
                "collections": [
                    [
                        "id": "col-1", "organizationId": "org-1", "readOnly": false,
                        "name": try BitwardenCrypto.encryptEncString("Engineering", keys: orgKeys) ?? ""
                    ],
                    [
                        "id": "col-2", "organizationId": "org-1", "readOnly": true,
                        "name": try BitwardenCrypto.encryptEncString("Audit", keys: orgKeys) ?? ""
                    ]
                ],
                "ciphers": [
                    [
                        "id": "c-org-1",
                        "organizationId": "org-1",
                        "collectionIds": ["col-1"],
                        "type": 2,
                        "revisionDate": "2026-12-30T01:00:00Z",
                        "name": try BitwardenCrypto.encryptEncString("Runbook", keys: orgKeys) ?? "",
                        "notes": try BitwardenCrypto.encryptEncString("Check logs", keys: orgKeys) ?? ""
                    ],
                    [
                        "id": "c-personal-1",
                        "type": 2,
                        "revisionDate": "2026-12-30T01:00:00Z",
                        "name": try BitwardenCrypto.encryptEncString("Private Note", keys: userKeys) ?? "",
                        "notes": try BitwardenCrypto.encryptEncString("Personal", keys: userKeys) ?? ""
                    ]
                ]
            ]
            let syncBytes = try JSONSerialization.data(withJSONObject: syncDict)

            var createOrgBody: [String: Any]?
            var updatedCollectionIDs: [String]?
            var failCollectionsUpdate = false

            MockURLProtocol.handler = { req in
                let urlStr = req.url?.absoluteString ?? ""
                let okResp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if urlStr.hasSuffix("/identity/accounts/prelogin/password") {
                    return (okResp, try JSONSerialization.data(withJSONObject: ["kdf": 0, "kdfIterations": 1_000]))
                }
                if urlStr.hasSuffix("/identity/connect/token") {
                    return (okResp, try JSONSerialization.data(withJSONObject: [
                        "access_token": "tok_org", "expires_in": 3600
                    ]))
                }
                if urlStr.contains("/api/sync") {
                    return (okResp, syncBytes)
                }
                if urlStr.hasSuffix("/api/ciphers/create") && req.httpMethod == "POST" {
                    createOrgBody = try JSONSerialization.jsonObject(with: readHTTPBody(req)) as? [String: Any]
                    return (okResp, try JSONSerialization.data(withJSONObject: ["id": "c-org-new"]))
                }
                if urlStr.hasSuffix("/api/ciphers/c-org-1/collections") && req.httpMethod == "PUT" {
                    if failCollectionsUpdate {
                        let bad = HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                        return (bad, Data(#"{"message":"Collection denied"}"#.utf8))
                    }
                    let obj = try JSONSerialization.jsonObject(with: readHTTPBody(req)) as? [String: Any]
                    updatedCollectionIDs = obj?["collectionIds"] as? [String]
                    return (okResp, Data("{}".utf8))
                }
                if urlStr.hasSuffix("/api/ciphers/c-org-1") && req.httpMethod == "PUT" {
                    return (okResp, try JSONSerialization.data(withJSONObject: ["id": "c-org-1"]))
                }
                return (okResp, Data("{}".utf8))
            }

            let unlocked = await service.unlock(vaultPassword: "OrgPass!")
            expect(unlocked && service.writableOrganizations.count == 1, "Writable org list populated")
            expect(service.writableOrganizations.first?.name == "Acme Corp", "Org display name decoded")
            let orgCols = service.collections(forOrganizationID: "org-1")
            expect(orgCols.count == 2, "Org collections listed")
            expect(orgCols.first(where: { $0.id == "col-2" })?.readOnly == true, "readOnly collection decoded")

            // Prefill from collection filter
            service.setFilter(.collection("col-1", "Engineering"))
            service.beginCreateItem(defaultType: .secureNote)
            expect(
                service.editorDraft?.organizationId == "org-1" && service.editorDraft?.collectionIds == ["col-1"],
                "beginCreateItem prefills org and collection from active collection filter")

            // Empty collections blocked cleanly on create
            service.editorDraft?.name = "Shared Note"
            service.editorDraft?.collectionIds = []
            let emptyBlocked = await service.saveDraft()
            expect(!emptyBlocked && createOrgBody == nil, "Create org item without collections blocked")

            // Valid org create hits /ciphers/create and encrypts with orgKeys (not userKeys)
            service.editorDraft?.collectionIds = ["col-1", "col-other"]
            let created = await service.saveDraft()
            expect(created && createOrgBody != nil, "Create org item hit POST /api/ciphers/create")
            expect(
                (createOrgBody?["collectionIds"] as? [String]) == ["col-1"],
                "Create org item filters invalid cross-org collectionIds")
            if let cipherDict = createOrgBody?["cipher"] as? [String: Any],
               let encName = cipherDict["name"] as? String
            {
                let decWithOrg = try? BitwardenCrypto.decryptEncString(encName, keys: orgKeys)
                let decWithUser = try? BitwardenCrypto.decryptEncString(encName, keys: userKeys)
                expect(decWithOrg == "Shared Note" && decWithUser == nil, "Org cipher encrypted with org key only")
            } else {
                expect(false, "Missing cipher payload on POST /api/ciphers/create")
            }

            // Moving existing personal item to org rejected without hitting network
            if let personal = service.items.first(where: { $0.id == "c-personal-1" }) {
                service.openEditor(for: personal)
                service.editorDraft?.organizationId = "org-1"
                service.editorDraft?.collectionIds = ["col-1"]
                let moveBlocked = await service.saveDraft()
                expect(!moveBlocked && updatedCollectionIDs == nil, "Moving personal item to org blocked")
                service.cancelForm()
            }

            // Updating collections on existing org cipher hits PUT /ciphers/{id}/collections
            if let orgItem = service.items.first(where: { $0.id == "c-org-1" }) {
                service.openEditor(for: orgItem)
                service.editorDraft?.collectionIds = ["col-1", "col-2"]
                let colUpdated = await service.saveDraft()
                expect(colUpdated && updatedCollectionIDs == ["col-1", "col-2"], "PUT /collections updated org item")

                service.openEditor(for: orgItem)
                service.editorDraft?.collectionIds = ["col-2"]
                failCollectionsUpdate = true
                let colFailed = await service.saveDraft()
                expect(!colFailed && service.needsRefresh, "Failed PUT /collections marks needsRefresh")
                service.cancelForm()
            }
        } catch {
            expect(false, "Org/collection editor test threw: \(error)")
        }
    }

    // MARK: - Attachments, SSH Keys (Type 5) & Passkey Metadata

    static func testAttachmentsSSHKeysAndPasskeys() async {
        // Filename, size, URL & auth-header policies
        expect(BitwardenAttachmentPolicy.sanitizedFileName("recovery-codes.txt") == "recovery-codes.txt", "Valid filename")
        for unsafe in ["", "   ", ".", "..", "../secret", "dir/file", "dir\\file", "a\0b", "a\nb", "a..b.txt",
                       String(repeating: "x", count: 256)]
        {
            expect(BitwardenAttachmentPolicy.sanitizedFileName(unsafe) == nil, "Rejects unsafe filename")
        }
        expect(BitwardenAttachmentPolicy.isWithinSizeLimit(0), "Zero-byte attachment within limit")
        expect(BitwardenAttachmentPolicy.isWithinSizeLimit(BitwardenAttachmentPolicy.maxAttachmentBytes), "Exact max allowed")
        expect(!BitwardenAttachmentPolicy.isWithinSizeLimit(BitwardenAttachmentPolicy.maxAttachmentBytes + 1), "Over max blocked")
        expect(!BitwardenAttachmentPolicy.isWithinSizeLimit(-1), "Negative size blocked")

        let apiBase = URL(string: "https://vault.example.test/api")!
        let sameOriginURL = URL(string: "https://vault.example.test/attachments/1/file")!
        let presignedURL = URL(string: "https://storage.blob.example.net/c/file?sig=abc")!
        expect(
            BitwardenAttachmentPolicy.validatedDownloadURL(presignedURL.absoluteString, apiBaseURL: apiBase) != nil,
            "HTTPS presigned download URL allowed")
        expect(
            BitwardenAttachmentPolicy.validatedDownloadURL("http://evil.example.net/a", apiBaseURL: apiBase) == nil,
            "Cross-origin HTTP download URL rejected")
        expect(
            BitwardenAttachmentPolicy.validatedDownloadURL("https://user:pw@vault.example.test/a", apiBaseURL: apiBase) == nil,
            "Download URL with embedded credentials rejected")
        expect(
            BitwardenAttachmentPolicy.shouldSendAuthorizationHeader(to: sameOriginURL, apiBaseURL: apiBase),
            "Same-origin download receives auth header")
        expect(
            !BitwardenAttachmentPolicy.shouldSendAuthorizationHeader(to: presignedURL, apiBaseURL: apiBase),
            "Cross-origin presigned download omits auth header")

        // Secure 0600 temp-then-rename write
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-att-write-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let dest = tempDir.appendingPathComponent("saved.bin")
            let sample = Data("attachment-payload-bytes".utf8)
            try BitwardenAttachmentPolicy.writeSecureFile(sample, to: dest)
            let readBack = try Data(contentsOf: dest)
            let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            let entries = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            expect(
                readBack == sample && perms == 0o600 && entries == ["saved.bin"],
                "writeSecureFile enforces 0600 and cleans temp")
        } catch {
            expect(false, "writeSecureFile threw: \(error)")
        }

        // Attachment crypto round-trip and fail-closed tamper checks
        let cipherKeys = BitwardenCrypto.SymmetricKeyPair(
            encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))
        let wrongKeys = BitwardenCrypto.SymmetricKeyPair(
            encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))
        do {
            for payload in [Data(), Data("Hello encrypted attachment!".utf8), Data((0..<4096).map { UInt8($0 & 0xFF) })] {
                let packed = try BitwardenCrypto.encryptAttachmentData(payload, cipherKeys: cipherKeys)
                let plain = try BitwardenCrypto.decryptAttachmentData(
                    packed.encryptedData, encryptedAttachmentKey: packed.encryptedKey, cipherKeys: cipherKeys)
                expect(plain == payload, "Attachment encrypt/decrypt round-trips (\(payload.count) bytes)")
            }
            let sample = Data("tamper-check".utf8)
            let packed = try BitwardenCrypto.encryptAttachmentData(sample, cipherKeys: cipherKeys)
            var badType = packed.encryptedData
            badType[0] = 0x00
            let badTypeRejected = (try? BitwardenCrypto.decryptAttachmentData(
                badType, encryptedAttachmentKey: packed.encryptedKey, cipherKeys: cipherKeys)) == nil
            var badMAC = packed.encryptedData
            badMAC[20] ^= 0xFF
            let badMACRejected = (try? BitwardenCrypto.decryptAttachmentData(
                badMAC, encryptedAttachmentKey: packed.encryptedKey, cipherKeys: cipherKeys)) == nil
            var badCT = packed.encryptedData
            badCT[badCT.count - 1] ^= 0x01
            let badCTRejected = (try? BitwardenCrypto.decryptAttachmentData(
                badCT, encryptedAttachmentKey: packed.encryptedKey, cipherKeys: cipherKeys)) == nil
            let missingKeyRejected = (try? BitwardenCrypto.decryptAttachmentData(
                packed.encryptedData, encryptedAttachmentKey: "", cipherKeys: cipherKeys)) == nil
            let wrongKeyRejected = (try? BitwardenCrypto.decryptAttachmentData(
                packed.encryptedData, encryptedAttachmentKey: packed.encryptedKey, cipherKeys: wrongKeys)) == nil
            let truncatedRejected = (try? BitwardenCrypto.decryptAttachmentData(
                Data(packed.encryptedData.prefix(40)),
                encryptedAttachmentKey: packed.encryptedKey,
                cipherKeys: cipherKeys)) == nil
            expect(
                badTypeRejected && badMACRejected && badCTRejected && missingKeyRejected
                    && wrongKeyRejected && truncatedRejected,
                "Attachment crypto fails closed on type, MAC, ciphertext, key, and truncation errors")
        } catch {
            expect(false, "Attachment crypto threw: \(error)")
        }

        // Codec: SSH key (type 5), attachments + unknown fields, encrypted passkey metadata (no keyValue)
        do {
            expect(!BitwardenItem.ItemType.creatableCases.contains(.sshKey), "New Item picker excludes SSH Key")
            let kdf = BitwardenKdfConfig(kdf: 0, kdfIterations: 1_000, kdfMemory: nil, kdfParallelism: nil)
            let mk = try BitwardenCrypto.deriveAccountKey(password: "AdvPass!", email: "adv@test.local", kdf: kdf)
            let stretched = try BitwardenCrypto.stretchAccountKey(mk)
            let userKeys = BitwardenCrypto.SymmetricKeyPair(
                encKey: SymmetricKey(size: .bits256), macKey: SymmetricKey(size: .bits256))
            let rawUser = userKeys.encKey.withUnsafeBytes { Data($0) } + userKeys.macKey.withUnsafeBytes { Data($0) }
            let protectedUserKey = try BitwardenCrypto.encryptEncStringData(rawUser, keys: stretched)
            let attachmentPlain = Data("ssh-config-secret-file".utf8)
            let packedAttachment = try BitwardenCrypto.encryptAttachmentData(attachmentPlain, cipherKeys: userKeys)

            let syncDict: [String: Any] = [
                "profile": ["email": "adv@test.local", "key": protectedUserKey],
                "folders": [],
                "collections": [],
                "ciphers": [
                    [
                        "id": "c-ssh-1",
                        "type": 5,
                        "reprompt": 1,
                        "revisionDate": "2026-12-31T01:00:00Z",
                        "name": try BitwardenCrypto.encryptEncString("Deploy Key", keys: userKeys) ?? "",
                        "sshKey": [
                            "privateKey": try BitwardenCrypto.encryptEncString("PRIVATE-KEY-SYNTH", keys: userKeys) ?? "",
                            "publicKey": try BitwardenCrypto.encryptEncString("ssh-ed25519 AAAA-SYNTH", keys: userKeys) ?? "",
                            "keyFingerprint": try BitwardenCrypto.encryptEncString("SHA256:synth123", keys: userKeys) ?? "",
                            "futureField": "keep-me"
                        ],
                        "attachments": [
                            [
                                "id": "att-1",
                                "fileName": try BitwardenCrypto.encryptEncString("config.txt", keys: userKeys) ?? "",
                                "size": String(packedAttachment.encryptedData.count),
                                "sizeName": "100 B",
                                "key": packedAttachment.encryptedKey,
                                "url": "https://cdn.example.invalid/att-1?sig=1",
                                "extraAttField": "keep-att"
                            ]
                        ]
                    ],
                    [
                        "id": "c-pk-meta",
                        "type": 1,
                        "revisionDate": "2026-12-31T01:00:00Z",
                        "name": try BitwardenCrypto.encryptEncString("Passkey Account", keys: userKeys) ?? "",
                        "login": [
                            "username": try BitwardenCrypto.encryptEncString("pkuser", keys: userKeys) ?? "",
                            "password": try BitwardenCrypto.encryptEncString("pkpass", keys: userKeys) ?? "",
                            "fido2Credentials": [
                                [
                                    "credentialId": try BitwardenCrypto.encryptEncString("cred-abc-123", keys: userKeys) ?? "",
                                    "rpId": try BitwardenCrypto.encryptEncString("github.com", keys: userKeys) ?? "",
                                    "rpName": try BitwardenCrypto.encryptEncString("GitHub", keys: userKeys) ?? "",
                                    "userName": try BitwardenCrypto.encryptEncString("octocat", keys: userKeys) ?? "",
                                    "userDisplayName": try BitwardenCrypto.encryptEncString("Octo Cat", keys: userKeys) ?? "",
                                    "creationDate": try BitwardenCrypto.encryptEncString(
                                        "2026-12-01T12:00:00Z", keys: userKeys) ?? "",
                                    "discoverable": try BitwardenCrypto.encryptEncString("true", keys: userKeys) ?? "",
                                    "keyValue": try BitwardenCrypto.encryptEncString("NEVER-EXPOSE", keys: userKeys) ?? ""
                                ]
                            ]
                        ]
                    ]
                ]
            ]
            let syncBytes = try JSONSerialization.data(withJSONObject: syncDict)
            let decoded = try BitwardenCipherCodec.decodeSync(data: syncBytes, stretchedKey: stretched)

            guard let sshItem = decoded.items.first(where: { $0.id == "c-ssh-1" }) else {
                expect(false, "SSH Key cipher decoded")
                return
            }
            expect(sshItem.type == .sshKey, "SSH key cipher has type .sshKey")
            expect(sshItem.sshKey?.publicKey == "ssh-ed25519 AAAA-SYNTH", "SSH publicKey decrypted")
            expect(sshItem.sshKey?.keyFingerprint == "SHA256:synth123", "SSH keyFingerprint decrypted")
            expect(sshItem.sshKey?.privateKey == "PRIVATE-KEY-SYNTH", "SSH privateKey decrypted")
            expect(sshItem.attachments.first?.fileName == "config.txt", "Attachment filename decrypted")
            expect(
                sshItem.attachments.first?.size == Int64(packedAttachment.encryptedData.count),
                "Attachment string size parsed")

            let sshDraft = BitwardenItemDraft(
                itemID: sshItem.id, serverRevision: sshItem.serverRevision, type: .sshKey,
                name: "Deploy Key Renamed", sshKey: sshItem.sshKey ?? .init(),
                preservedRawData: sshItem.preservedRawData)
            let encodedSSH = try BitwardenCipherCodec.encodeCipherRequest(draft: sshDraft, keys: userKeys)
            let encodedSSHDict = encodedSSH["sshKey"] as? [String: Any]
            let encodedAtts = encodedSSH["attachments"] as? [[String: Any]]
            expect((encodedSSHDict?["futureField"] as? String) == "keep-me", "SSH unknown field preserved on round-trip")
            expect((encodedAtts?.first?["extraAttField"] as? String) == "keep-att", "Attachment unknown field preserved")

            guard let pkItem = decoded.items.first(where: { $0.id == "c-pk-meta" }),
                  let pk = pkItem.passkeys.first
            else {
                expect(false, "Passkey metadata decoded")
                return
            }
            expect(pkItem.hasPasskey && pk.rpId == "github.com" && pk.rpName == "GitHub", "Passkey RP metadata decrypted")
            expect(pk.credentialId == "cred-abc-123" && pk.userName == "octocat", "Passkey credential metadata decrypted")
            expect(pk.userDisplayName == "Octo Cat" && pk.discoverable == true && pk.creationDate != nil, "Passkey flags parsed")
            expect(!String(describing: pk).contains("NEVER-EXPOSE"), "Passkey metadata excludes private keyValue")

            // End-to-end service test for attachment download (no Bearer header on presigned CDN) + SSH copy reprompt
            let suite = "test.bw.adv.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            let keychain = KeychainSecretStore(scope: suite)
            let cacheDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("bw-adv-cache-\(UUID().uuidString)", isDirectory: true)
            defer {
                MockURLProtocol.handler = nil
                UserDefaults.standard.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: cacheDir)
                try? keychain.removeSecret(for: "masterPassword")
            }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [MockURLProtocol.self]
            let service = BitwardenService(
                defaults: defaults, keychain: keychain,
                apiClient: BitwardenAPIClient(session: URLSession(configuration: cfg)),
                cache: BitwardenVaultCache(directoryURL: cacheDir))
            service.serverPreset = .custom
            service.customServerURL = "https://vault.adv.local"
            service.email = "adv@test.local"

            var cdnHadAuthHeader = false
            var serveOversized = false
            MockURLProtocol.handler = { req in
                let urlStr = req.url?.absoluteString ?? ""
                let okResp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if urlStr.hasSuffix("/identity/accounts/prelogin/password") {
                    return (okResp, try JSONSerialization.data(withJSONObject: ["kdf": 0, "kdfIterations": 1_000]))
                }
                if urlStr.hasSuffix("/identity/connect/token") {
                    return (okResp, try JSONSerialization.data(withJSONObject: ["access_token": "tok_adv", "expires_in": 3600]))
                }
                if urlStr.contains("/api/sync") { return (okResp, syncBytes) }
                if urlStr.hasSuffix("/api/ciphers/c-ssh-1/attachment/att-1") {
                    let meta = try JSONSerialization.data(withJSONObject: [
                        "id": "att-1",
                        "url": "https://cdn.example.invalid/att-1?sig=1",
                        "key": packedAttachment.encryptedKey,
                        "size": serveOversized
                            ? String(BitwardenAttachmentPolicy.maxAttachmentBytes + 10)
                            : String(packedAttachment.encryptedData.count)
                    ])
                    return (okResp, meta)
                }
                if urlStr.hasPrefix("https://cdn.example.invalid/att-1") {
                    cdnHadAuthHeader = req.value(forHTTPHeaderField: "Authorization") != nil
                    return (okResp, packedAttachment.encryptedData)
                }
                return (okResp, Data("{}".utf8))
            }

            let unlocked = await service.unlock(vaultPassword: "AdvPass!")
            expect(unlocked, "Advanced features service unlocked")
            if let liveSSH = service.items.first(where: { $0.id == "c-ssh-1" }),
               let attachment = liveSSH.attachments.first
            {
                let dlResult = await service.downloadAttachment(attachment, for: liveSSH)
                if case .success(let payload) = dlResult {
                    expect(
                        payload.fileName == "config.txt" && payload.data == attachmentPlain,
                        "Attachment downloaded & decrypted")
                } else {
                    expect(false, "Expected attachment download success")
                }
                expect(!cdnHadAuthHeader, "Cross-origin attachment download omitted Authorization header")

                serveOversized = true
                let overResult = await service.downloadAttachment(attachment, for: liveSSH)
                if case .failure = overResult {
                    expect(true, "Oversized attachment metadata rejected")
                } else {
                    expect(false, "Expected oversized attachment to fail")
                }

                // SSH key copy guards
                service.copySSHPublicKey(for: liveSSH)
                expect(NSPasteboard.general.string(forType: .string) == "ssh-ed25519 AAAA-SYNTH", "SSH public key copied")
                service.copySSHFingerprint(for: liveSSH)
                expect(NSPasteboard.general.string(forType: .string) == "SHA256:synth123", "SSH fingerprint copied")
                service.copySSHPrivateKey(for: liveSSH)
                expect(service.pendingReprompt?.itemID == liveSSH.id, "SSH private key copy gated by reprompt")
                expect(service.submitReprompt(vaultPassword: "AdvPass!"), "Reprompt allows SSH private key copy")
                expect(
                    NSPasteboard.general.string(forType: .string) == "PRIVATE-KEY-SYNTH"
                        && NSPasteboard.general.types?.contains(.init("org.nspasteboard.ConcealedType")) == true,
                    "SSH private key copied as concealed secret")
            } else {
                expect(false, "Missing live SSH item or attachment")
            }
        } catch {
            expect(false, "Advanced features test threw: \(error)")
        }
    }

    // MARK: - Redaction & Path Safety

    static func testPrivacyAndRedactionGuards() {
        let base = FileManager.default.homeDirectoryForCurrentUser
        let excludedPath = base.appendingPathComponent("Bitwarden/vault-cache.json").path
        expect(
            LearningRedaction.isExcluded(
                scope: .launcher,
                itemKey: "command:bitwarden",
                path: excludedPath),
            "Learning redaction excludes vault-cache.json")
        let bwCachePath = "/Users/test/Library/Application Support/com.sauravsz.szcast/Bitwarden/vault-cache.json"
        expect(
            AgentPathSafety.isForbiddenSensitivePath(bwCachePath),
            "Agent path safety blocks Bitwarden vault cache")
        let cmd = "cat ~/Library/Application\\ Support/com.sauravsz.szcast/Bitwarden/vault-cache.json"
        expect(
            AgentPathSafety.containsForbiddenSensitiveCommand(cmd),
            "Agent bash safety blocks vault-cache.json inspection")
        expect(
            AgentPathSafety.containsForbiddenSensitiveCommand("cat 'vault-ca''che.json'"),
            "Agent bash safety catches quote-obfuscated secrets")
        expect(
            AgentPathSafety.containsForbiddenSensitiveCommand("strings k\\eesz.kdbx"),
            "Agent bash safety catches backslash-obfuscated secrets")
    }

    // MARK: - Helpers

    private static func readHTTPBody(_ req: URLRequest) -> Data {
        if let body = req.httpBody { return body }
        guard let stream = req.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buf, maxLength: buf.count)
            if read <= 0 { break }
            data.append(buf, count: read)
        }
        return data
    }

    private static func buildSyntheticSyncJSON(
        stretched: BitwardenCrypto.SymmetricKeyPair,
        userKeys: BitwardenCrypto.SymmetricKeyPair
    ) throws -> Data {
        let rawUserKey = userKeys.encKey.withUnsafeBytes { Data($0) }
            + userKeys.macKey.withUnsafeBytes { Data($0) }
        let protectedKey = try BitwardenCrypto.encryptEncStringData(rawUserKey, keys: stretched)
        let folderID = "folder-work-1"
        let root: [String: Any] = [
            "profile": [
                "email": "alice@test.local",
                "key": protectedKey
            ],
            "folders": [
                [
                    "id": folderID,
                    "name": try BitwardenCrypto.encryptEncString("Work", keys: userKeys) ?? ""
                ]
            ],
            "collections": [],
            "ciphers": [
                [
                    "id": "cipher-login-1",
                    "type": 1,
                    "folderId": folderID,
                    "favorite": true,
                    "reprompt": 1,
                    "name": try BitwardenCrypto.encryptEncString("GitHub", keys: userKeys) ?? "",
                    "notes": try BitwardenCrypto.encryptEncString("Dev account", keys: userKeys) ?? "",
                    "login": [
                        "username": try BitwardenCrypto.encryptEncString("alice", keys: userKeys) ?? "",
                        "password": try BitwardenCrypto.encryptEncString("hunter2-pw", keys: userKeys) ?? "",
                        "totp": try BitwardenCrypto.encryptEncString("JBSWY3DPEHPK3PXP", keys: userKeys) ?? "",
                        "uris": [
                            ["uri": try BitwardenCrypto.encryptEncString("https://github.com", keys: userKeys) ?? ""]
                        ]
                    ],
                    "fields": [
                        [
                            "name": try BitwardenCrypto.encryptEncString("Recovery", keys: userKeys) ?? "",
                            "value": try BitwardenCrypto.encryptEncString("999-111", keys: userKeys) ?? "",
                            "type": 1
                        ]
                    ]
                ],
                [
                    "id": "cipher-card-1",
                    "type": 3,
                    "favorite": false,
                    "reprompt": 0,
                    "name": try BitwardenCrypto.encryptEncString("Personal Visa", keys: userKeys) ?? "",
                    "card": [
                        "cardholderName": try BitwardenCrypto.encryptEncString("Alice", keys: userKeys) ?? "",
                        "brand": try BitwardenCrypto.encryptEncString("Visa", keys: userKeys) ?? "",
                        "number": try BitwardenCrypto.encryptEncString("4111111111111111", keys: userKeys) ?? "",
                        "expMonth": try BitwardenCrypto.encryptEncString("12", keys: userKeys) ?? "",
                        "expYear": try BitwardenCrypto.encryptEncString("2030", keys: userKeys) ?? "",
                        "code": try BitwardenCrypto.encryptEncString("999", keys: userKeys) ?? ""
                    ]
                ],
                [
                    "id": "cipher-identity-1",
                    "type": 4,
                    "favorite": false,
                    "reprompt": 0,
                    "name": try BitwardenCrypto.encryptEncString("Alice Identity", keys: userKeys) ?? "",
                    "identity": [
                        "firstName": try BitwardenCrypto.encryptEncString("Alice", keys: userKeys) ?? "",
                        "lastName": try BitwardenCrypto.encryptEncString("Doe", keys: userKeys) ?? "",
                        "email": try BitwardenCrypto.encryptEncString("alice@test.local", keys: userKeys) ?? ""
                    ]
                ],
                [
                    "id": "cipher-note-trash-1",
                    "type": 2,
                    "favorite": false,
                    "reprompt": 0,
                    "deletedDate": "2026-12-01T10:00:00Z",
                    "name": try BitwardenCrypto.encryptEncString("Old Note", keys: userKeys) ?? "",
                    "notes": try BitwardenCrypto.encryptEncString("Archived text", keys: userKeys) ?? ""
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: root)
    }
}
