import CommonCrypto
import CryptoKit
import Foundation

@main
@MainActor
struct TOTPTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        testBase32RoundTrip()
        testRFC6238TOTPVectors()
        testRFC4226HOTPVectors()
        testSteamGuardCode()
        testOTPAuthURIsAndSerialization()
        testGoogleMigrationProtobufDecoding()
        testPlaintextJSONProviders()
        testCSVProviders()
        testOnePasswordZIPArchive()
        testCryptoKnownAnswerVectors()
        testEncryptedBackupProviders()
        testStorePersistenceAndMergePolicies()

        print("TOTPTests: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Core OTP & Base32

    static func testBase32RoundTrip() {
        let data = TOTPEngine.decodeBase32("JBSWY3DP")
        expect(data != nil, "Base32 decodes valid string")
        if let data {
            expect(String(data: data, encoding: .utf8) == "Hello", "Base32 decodes Hello")
            expect(TOTPEngine.encodeBase32(data) == "JBSWY3DP", "Base32 re-encodes Hello")
        }
        expect(TOTPEngine.decodeBase32("jbsw y3dp-====") == data, "Base32 handles whitespace, hyphens, and padding")
        expect(TOTPEngine.decodeBase32("JBSWY89!") == nil, "Base32 rejects invalid symbols")
        expect(TOTPEngine.formatCode("123456") == "123 456", "Formats 6-digit token")
        expect(TOTPEngine.formatCode("12345678") == "1234 5678", "Formats 8-digit token")
        expect(TOTPEngine.formatCode("BCDF2", kind: .steam) == "BCDF2", "Leaves Steam code unsplit")
    }

    static func testRFC6238TOTPVectors() {
        let sha1Secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        expect(
            TOTPEngine.generateCode(
                secret: sha1Secret, timestamp: Date(timeIntervalSince1970: 59), period: 30, digits: 8, algorithm: .sha1
            ) == "94287082",
            "RFC 6238 T=59s SHA1"
        )
        expect(
            TOTPEngine.generateCode(
                secret: sha1Secret, timestamp: Date(timeIntervalSince1970: 1_111_111_109), period: 30, digits: 8, algorithm: .sha1
            ) == "07081804",
            "RFC 6238 T=1111111109s SHA1"
        )
        expect(
            TOTPEngine.generateCode(
                secret: sha1Secret, timestamp: Date(timeIntervalSince1970: 59), period: 30, digits: 6, algorithm: .sha1
            ) == "287082",
            "RFC 6238 6-digit SHA1"
        )

        // RFC 6238 SHA256 (32-byte key "12345678901234567890123456789012") & SHA512 (64-byte key)
        let key256 = TOTPEngine.encodeBase32(Data("12345678901234567890123456789012".utf8))
        expect(
            TOTPEngine.generateCode(
                secret: key256, timestamp: Date(timeIntervalSince1970: 59), period: 30, digits: 8, algorithm: .sha256
            ) == "46119246",
            "RFC 6238 T=59s SHA256"
        )
        let key512Raw = "1234567890123456789012345678901234567890123456789012345678901234"
        let key512 = TOTPEngine.encodeBase32(Data(key512Raw.utf8))
        expect(
            TOTPEngine.generateCode(
                secret: key512, timestamp: Date(timeIntervalSince1970: 59), period: 30, digits: 8, algorithm: .sha512
            ) == "90693936",
            "RFC 6238 T=59s SHA512"
        )
    }

    static func testRFC4226HOTPVectors() {
        // RFC 4226 Appendix D official 6-digit HOTP values for "12345678901234567890"
        let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let expected = ["755224", "287082", "359152", "969429", "338314", "254676", "287922", "162583", "399871", "520489"]
        for (counter, code) in expected.enumerated() {
            let generated = TOTPEngine.generateHOTPCode(secret: secret, counter: Int64(counter), digits: 6, algorithm: .sha1)
            expect(generated == code, "RFC 4226 HOTP counter \(counter) expected \(code), got \(generated)")
        }
    }

    static func testSteamGuardCode() {
        let code = TOTPEngine.generateCode(
            secret: "JBSWY3DPEHPK3PXP",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            period: 30,
            digits: 5,
            algorithm: .sha1,
            kind: .steam
        )
        let allowed = Set("23456789BCDFGHJKMNPQRTVWXY")
        expect(
            code.count == 5 && code.allSatisfy { allowed.contains($0) },
            "Steam Guard emits 5-char custom alphabet code: \(code)"
        )
    }

    // MARK: - URI & Google Migration

    static func testOTPAuthURIsAndSerialization() {
        let totpURI =
            "otpauth://totp/GitHub:alice%40example.com?secret=JBSWY3DPEHPK3PXP"
            + "&issuer=GitHub&algorithm=SHA256&digits=8&period=60&tags=Work,Code"
        let acc = TOTPImporter.parseOTPAuthURI(totpURI)
        expect(acc != nil, "Parses extended TOTP URI")
        if let acc {
            expect(acc.issuer == "GitHub" && acc.username == "alice@example.com", "Parses issuer and username")
            expect(acc.kind == .totp && acc.algorithm == .sha256 && acc.digits == 8 && acc.period == 60, "Parses TOTP params")
            expect(acc.tags == ["Work", "Code"], "Parses tags")
            let roundTrip = TOTPImporter.parseOTPAuthURI(acc.otpAuthURI())
            expect(
                roundTrip?.secret == acc.secret && roundTrip?.digits == 8 && roundTrip?.algorithm == .sha256,
                "Serializes round-trip TOTP URI"
            )
        }

        let hotpURI = "otpauth://hotp/SSH:root@box?secret=GEZDGNBVGY3TQOJQ&counter=42&digits=6"
        let hotp = TOTPImporter.parseOTPAuthURI(hotpURI)
        expect(hotp?.kind == .hotp && hotp?.counter == 42, "Parses HOTP URI and initial counter")
        if let hotp {
            expect(TOTPImporter.parseOTPAuthURI(hotp.otpAuthURI())?.counter == 42, "Round-trips HOTP URI counter")
        }

        let steamURI = "otpauth://totp/Steam:player?secret=JBSWY3DPEHPK3PXP&encoder=steam&digits=5"
        let steam = TOTPImporter.parseOTPAuthURI(steamURI)
        expect(steam?.kind == .steam && steam?.digits == 5, "Parses Steam URI")
        if let steam {
            expect(steam.otpAuthURI().contains("encoder=steam"), "Serializes encoder=steam")
        }

        let spacedURI = "otpauth://totp/Acme Corp: john doe@example.com?secret=JBSWY3DPEHPK3PXP&issuer=Acme Corp"
        let spaced = TOTPImporter.parseOTPAuthURI(spacedURI)
        expect(spaced?.issuer == "Acme Corp" && spaced?.username == "john doe@example.com", "Handles unencoded spaces in URI")
    }

    static func testGoogleMigrationProtobufDecoding() {
        // Construct binary MigrationPayload with one TOTP (SHA256, 8 digits) and one HOTP (counter=7)
        let secretBytes = Array("1234567890".utf8)
        let otp1 = encodeProtoMessage([
            (1, .bytes(secretBytes)),
            (2, .bytes(Array("alice@acme.test".utf8))),
            (3, .bytes(Array("Acme".utf8))),
            (4, .varint(2)), // SHA256
            (5, .varint(2)), // 8 digits
            (6, .varint(2))  // TOTP
        ])
        let otp2 = encodeProtoMessage([
            (1, .bytes(Array("HelloWorld".utf8))),
            (2, .bytes(Array("ops@infra.test".utf8))),
            (3, .bytes(Array("Bastion".utf8))),
            (4, .varint(1)), // SHA1
            (5, .varint(1)), // 6 digits
            (6, .varint(1)), // HOTP
            (7, .varint(7))  // counter=7
        ])
        let payload = encodeProtoMessage([
            (1, .bytes(otp1)),
            (1, .bytes(otp2)),
            (2, .varint(1))
        ])
        let b64 = Data(payload).base64EncodedString()
        let encodedB64 = b64.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? b64
        let uri = "otpauth-migration://offline?data=\(encodedB64)"

        let result = try? TOTPImporter.parseText(uri)
        expect(result?.accounts.count == 2, "Google migration URI decodes 2 accounts")
        if let first = result?.accounts.first, let second = result?.accounts.last {
            expect(
                first.issuer == "Acme"
                    && first.username == "alice@acme.test"
                    && first.algorithm == .sha256
                    && first.digits == 8
                    && first.kind == .totp,
                "First migration account decoded"
            )
            expect(
                second.issuer == "Bastion" && second.kind == .hotp && second.counter == 7 && second.digits == 6,
                "Second HOTP migration account decoded"
            )
        }
    }

    // MARK: - Plaintext Provider Formats & Archives

    static func testPlaintextJSONProviders() {
        // Aegis plaintext
        let aegisJSON = """
        {
          "version": 1,
          "header": {"slots": null, "params": null},
          "db": {
            "version": 3,
            "groups": [{"uuid": "g1", "name": "Work"}],
            "entries": [
              {
                "type": "totp", "name": "dev@aegis.test", "issuer": "GitLab",
                "favorite": true, "groups": ["g1"], "note": "Work Git",
                "info": {"secret": "JBSWY3DPEHPK3PXP", "algo": "SHA256", "digits": 6, "period": 30}
              },
              {
                "type": "steam", "name": "gamer", "issuer": "Steam",
                "info": {"secret": "JBSWY3DPEHPK3PXP", "algo": "SHA1", "digits": 5, "period": 30}
              }
            ]
          }
        }
        """
        let aegis = try? TOTPImporter.parseText(aegisJSON)
        expect(
            aegis?.accounts.count == 2
                && aegis?.accounts.first?.isFavorite == true
                && aegis?.accounts.first?.tags == ["Work"],
            "Aegis plaintext JSON imports entries, groups, and favorite"
        )

        // 2FAS v4 plaintext + source Link fallback
        let twoFASJSON = """
        {
          "schemaVersion": 4,
          "groups": [{"id": "grp", "name": "Finance"}],
          "services": [
            {
              "name": "",
              "groupId": "grp",
              "secret": "JBSWY3DPEHPK3PXP",
              "otp": {
                "source": "link",
                "link": "otpauth://totp/Bank:alice?secret=HIDDEN&issuer=Bank",
                "tokenType": "TOTP",
                "algorithm": "SHA1",
                "digits": 6,
                "period": 30
              }
            }
          ]
        }
        """
        let twoFAS = try? TOTPImporter.parseText(twoFASJSON)
        expect(
            twoFAS?.accounts.count == 1
                && twoFAS?.accounts.first?.issuer == "Bank"
                && twoFAS?.accounts.first?.username == "alice"
                && twoFAS?.accounts.first?.tags == ["Finance"],
            "2FAS v4 imports group and fallback URI labels"
        )

        // Bitwarden plaintext JSON
        let bitwardenJSON = """
        {
          "encrypted": false,
          "folders": [{"id": "f1", "name": "Cloud"}],
          "items": [{
            "name": "AWS Root", "folderId": "f1", "notes": "Hardware alt",
            "login": {"username": "root@aws.test", "totp": "JBSWY3DPEHPK3PXP"}
          }]
        }
        """
        let bitwarden = try? TOTPImporter.parseText(bitwardenJSON)
        expect(
            bitwarden?.accounts.count == 1
                && bitwarden?.accounts.first?.tags == ["Cloud"]
                && bitwarden?.accounts.first?.notes == "Hardware alt",
            "Bitwarden plaintext JSON imports folders and notes"
        )

        // Proton Authenticator plaintext & Proton Pass JSON
        let protonAuth = """
        {
          "version": 1,
          "entries": [
            {"note": "Main", "content": {"entry_type": "Totp", "uri": "otpauth://totp/Proton:me@pm.me?secret=JBSWY3DPEHPK3PXP&issuer=Proton"}},
            {"content": {"entry_type": "Steam", "name": "Steam Deck", "uri": "steam://JBSWY3DPEHPK3PXP"}}
          ]
        }
        """
        let pa = try? TOTPImporter.parseText(protonAuth)
        expect(
            pa?.accounts.count == 2 && pa?.accounts.last?.kind == .steam,
            "Proton Authenticator imports TOTP and Steam entries"
        )

        let protonPass = """
        {
          "vaults": [{
            "name": "Personal",
            "items": [{
              "data": {
                "metadata": {"name": "Reddit", "note": "2FA"},
                "content": {"username": "u/test", "totpUri": "otpauth://totp/Reddit:u/test?secret=JBSWY3DPEHPK3PXP&issuer=Reddit"}
              }
            }]
          }]
        }
        """
        let pp = try? TOTPImporter.parseText(protonPass)
        expect(
            pp?.accounts.count == 1 && pp?.accounts.first?.tags == ["Personal"],
            "Proton Pass JSON imports vault name tag and TOTP"
        )

        // LastPass, Raivo, andOTP
        let lastPass =
            #"{"accounts":[{"issuerName":"Linear","userName":"dev@co.test","secret":"JBSWY3DPEHPK3PXP","#
            + #""algorithm":"SHA1","digits":6,"timeStep":30}]}"#
        expect((try? TOTPImporter.parseText(lastPass))?.accounts.count == 1, "LastPass JSON imports cleanly")

        let raivo =
            #"[{"kind":"totp","issuer":"Npm","account":"pkg","secret":"JBSWY3DPEHPK3PXP","#
            + #""algorithm":"SHA1","digits":6,"timer":30}]"#
        expect((try? TOTPImporter.parseText(raivo))?.accounts.count == 1, "Raivo JSON imports cleanly")

        let andOTP =
            #"[{"type":"HOTP","issuer":"Router","label":"admin","#
            + #""secret":"JBSWY3DPEHPK3PXP","counter":5,"tags":["Home"]}]"#
        let parsedAnd = try? TOTPImporter.parseText(andOTP)
        expect(
            parsedAnd?.accounts.count == 1
                && parsedAnd?.accounts.first?.kind == .hotp
                && parsedAnd?.accounts.first?.counter == 5,
            "andOTP array imports HOTP and tags"
        )
    }

    static func testCSVProviders() {
        let appleCSV = """
        Title,URL,Username,Password,Notes,OTPAuth
        GitHub,https://github.com/login,alice@git.test,pw123,"comma, in note",otpauth://totp/GitHub:alice@git.test?secret=JBSWY3DPEHPK3PXP&issuer=GitHub
        NoOTP,https://example.com,bob,pw,,
        """
        let apple = try? TOTPImporter.parseText(appleCSV)
        expect(
            apple?.accounts.count == 1
                && apple?.accounts.first?.issuer == "GitHub"
                && apple?.accounts.first?.notes == "comma, in note",
            "Apple Passwords CSV handles quoted fields and OTPAuth"
        )

        let bwCSV =
            "folder,favorite,type,name,notes,fields,login_uri,login_username,login_password,login_totp\n"
            + "Work,1,login,Cloudflare,,[],https://dash.cloudflare.com,cf@work.test,pw,JBSWY3DPEHPK3PXP"
        let bw = try? TOTPImporter.parseText(bwCSV)
        expect(
            bw?.accounts.count == 1 && bw?.accounts.first?.tags == ["Work"],
            "Bitwarden CSV imports Base32 secret and folder tag"
        )
    }

    static func testOnePasswordZIPArchive() {
        let exportDataJSON = """
        {
          "accounts": [{
            "vaults": [{
              "name": "Engineering",
              "items": [{
                "overview": {"title": "Production Console", "tags": ["Infra"]},
                "details": {
                  "loginFields": [{"designation": "username", "value": "admin@prod.test"}],
                  "sections": [{
                    "fields": [{
                      "type": "OTP",
                      "value": {"totp": "otpauth://totp/Prod:admin@prod.test?secret=JBSWY3DPEHPK3PXP&issuer=Prod"}
                    }]
                  }]
                }
              }]
            }]
          }]
        }
        """
        let zip = makeZipArchive(entries: [
            "export.attributes": Data("{}".utf8),
            "export.data": Data(exportDataJSON.utf8)
        ])
        let parsed = try? TOTPImporter.parseData(zip, fileName: "backup.1pux")
        expect(
            parsed?.accounts.count == 1
                && parsed?.accounts.first?.tags == ["Infra"]
                && parsed?.accounts.first?.username == "admin@prod.test",
            "1Password .1pux ZIP archive extracts nested OTP section"
        )
    }

    // MARK: - Cryptographic Vectors & Encrypted Backups

    static func testCryptoKnownAnswerVectors() {
        // RFC 8439 Section 2.5.2 Poly1305 official vector
        let polyKey = hexData("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b")
        let polyMsg = [UInt8]("Cryptographic Forum Research Group".utf8)
        var poly = TOTPCrypto.Poly1305(key: polyKey)
        poly.update(polyMsg)
        let polyTag = poly.finalize()
        let expectedPolyTag = hexData("a8061dc1305136c6c22b8baf0c0127a9")
        expect(polyTag == expectedPolyTag, "RFC 8439 Poly1305 known-answer vector matches")

        // draft-irtf-cfrg-xchacha HChaCha20 official vector
        let hcKey = hexData("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
        let hcNonce = hexData("000000090000004a0000000031415927")
        let subkey = try? TOTPCrypto.hChaCha20(key: hcKey, nonce16: hcNonce)
        let expectedSubkey = hexData("82413b4227b27bfed30e42508a877d73a0f9e4d58a74a853c12ec41326d3ecdc")
        expect(subkey == expectedSubkey, "HChaCha20 official test vector matches")
    }

    static func testEncryptedBackupProviders() {
        let password = "correct horse battery"

        // 1. Aegis Encrypted JSON
        let aegisSalt = [UInt8](repeating: 0x11, count: 16)
        let slotKey = Data(Scrypt.derive(passphrase: Array(password.utf8), salt: aegisSalt, n: 1024, r: 8, p: 1, dkLen: 32))
        let rootKey = Data(repeating: 0x22, count: 32)
        let slotNonce = Data(repeating: 0x33, count: 12)
        let wrappedSlot = aesGCMEncrypt(key: slotKey, nonce: slotNonce, plaintext: rootKey, aad: Data())
        let dbNonce = Data(repeating: 0x44, count: 12)
        let dbPlainStr =
            #"{"entries":[{"type":"totp","name":"aegis-enc","issuer":"Sealed","#
            + #""info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA1","digits":6,"period":30}}]}"#
        let dbPlain = Data(dbPlainStr.utf8)
        let encryptedDB = aesGCMEncrypt(key: rootKey, nonce: dbNonce, plaintext: dbPlain, aad: Data())

        let aegisEncObj: [String: Any] = [
            "version": 1,
            "header": [
                "slots": [[
                    "type": 1,
                    "n": 1024, "r": 8, "p": 1,
                    "salt": hexString(Data(aegisSalt)),
                    "key": hexString(wrappedSlot.ciphertext),
                    "key_params": ["nonce": hexString(slotNonce), "tag": hexString(wrappedSlot.tag)]
                ]],
                "params": ["nonce": hexString(dbNonce), "tag": hexString(encryptedDB.tag)]
            ],
            "db": encryptedDB.ciphertext.base64EncodedString()
        ]
        let aegisData = (try? JSONSerialization.data(withJSONObject: aegisEncObj)) ?? Data()
        expectThrowsPasswordRequired { try TOTPImporter.parseData(aegisData) }
        expectThrowsIncorrectPassword { try TOTPImporter.parseData(aegisData, password: "wrong") }
        let aegisDecrypted = try? TOTPImporter.parseData(aegisData, password: password)
        expect(
            aegisDecrypted?.accounts.count == 1 && aegisDecrypted?.accounts.first?.issuer == "Sealed",
            "Aegis encrypted backup decrypts and imports"
        )

        // 2. 2FAS Encrypted (.2fas)
        let twoFASSalt = Data(repeating: 0x55, count: 16)
        let twoFASNonce = Data(repeating: 0x66, count: 12)
        let twoFASKey = Data(
            (try? TOTPCrypto.pbkdf2SHA256(password: Array(password.utf8), salt: [UInt8](twoFASSalt), iterations: 10_000)) ?? []
        )
        let twoFASStr =
            #"[{"name":"2FAS Vault","secret":"JBSWY3DPEHPK3PXP","#
            + #""otp":{"account":"enc@2fas.test","tokenType":"TOTP","digits":6,"period":30,"algorithm":"SHA1"}}]"#
        let twoFASServices = Data(twoFASStr.utf8)
        let twoFASEnc = aesGCMEncrypt(key: twoFASKey, nonce: twoFASNonce, plaintext: twoFASServices, aad: Data())
        var combined2FAS = twoFASEnc.ciphertext
        combined2FAS.append(twoFASEnc.tag)
        let twoFASCombined = "\(combined2FAS.base64EncodedString()):"
            + "\(twoFASSalt.base64EncodedString()):\(twoFASNonce.base64EncodedString())"
        let twoFASPayload = """
        {"schemaVersion":4,"reference":"encrypted","servicesEncrypted":"\(twoFASCombined)"}
        """
        expectThrowsPasswordRequired { try TOTPImporter.parseText(twoFASPayload) }
        let twoFASDecrypted = try? TOTPImporter.parseText(twoFASPayload, password: password)
        expect(
            twoFASDecrypted?.accounts.count == 1 && twoFASDecrypted?.accounts.first?.username == "enc@2fas.test",
            "2FAS encrypted backup decrypts cleanly"
        )

        // 3. Bitwarden Password-Protected JSON (both PBKDF2 and Argon2id)
        for kdfType in [0, 1] {
            let saltStr = "c2FsdC1zdHJpbmctMTZieXRlcyE="
            let seed: [UInt8]
            if kdfType == 0 {
                seed = (try? TOTPCrypto.pbkdf2SHA256(
                    password: Array(password.utf8), salt: Array(saltStr.utf8), iterations: 5_000
                )) ?? []
            } else {
                let hashed = Array(SHA256.hash(data: Data(saltStr.utf8)))
                seed = (try? KdbxArgon2.derive(
                    password: Array(password.utf8), salt: hashed,
                    variant: .argon2id, memoryBytes: 1 * 1024 * 1024, iterations: 1, parallelism: 1
                )) ?? []
            }
            let ikm = SymmetricKey(data: Data(seed))
            let encKey = HKDF<SHA256>.expand(pseudoRandomKey: ikm, info: Data("enc".utf8), outputByteCount: 32)
            let macKey = HKDF<SHA256>.expand(pseudoRandomKey: ikm, info: Data("mac".utf8), outputByteCount: 32)
            let checkStr = makeBitwardenEncString(Data("uuid-validation".utf8), encKey: encKey, macKey: macKey)
            let vaultStr =
                #"{"folders":[],"items":[{"name":"Bitwarden Enc","#
                + #""login":{"username":"bw@enc.test","totp":"JBSWY3DPEHPK3PXP"}}]}"#
            let vaultPlain = Data(vaultStr.utf8)
            let dataStr = makeBitwardenEncString(vaultPlain, encKey: encKey, macKey: macKey)
            let bwObj: [String: Any] = [
                "encrypted": true,
                "passwordProtected": true,
                "salt": saltStr,
                "kdfType": kdfType,
                "kdfIterations": kdfType == 0 ? 5_000 : 1,
                "kdfMemory": 1,
                "kdfParallelism": 1,
                "encKeyValidation_DO_NOT_EDIT": checkStr,
                "data": dataStr
            ]
            let bwData = (try? JSONSerialization.data(withJSONObject: bwObj)) ?? Data()
            expectThrowsIncorrectPassword { try TOTPImporter.parseData(bwData, password: "bad") }
            let parsedBW = try? TOTPImporter.parseData(bwData, password: password)
            expect(
                parsedBW?.accounts.count == 1 && parsedBW?.accounts.first?.issuer == "Bitwarden Enc",
                "Bitwarden encrypted kdfType=\(kdfType) decrypts cleanly"
            )
        }

        // 4. Proton Authenticator Encrypted JSON
        let protonSalt = Data(repeating: 0x77, count: 16)
        let protonNonce = Data(repeating: 0x88, count: 12)
        let protonKey = Data((try? KdbxArgon2.derive(
            password: Array(password.utf8), salt: [UInt8](protonSalt),
            variant: .argon2id, memoryBytes: 19 * 1024 * 1024, iterations: 2, parallelism: 1
        )) ?? [])
        let protonInnerStr =
            #"{"version":1,"entries":[{"content":{"entry_type":"Totp","#
            + #""uri":"otpauth://totp/Proton:p@enc.test?secret=JBSWY3DPEHPK3PXP&issuer=Proton"}}]}"#
        let protonInner = Data(protonInnerStr.utf8)
        let protonSealed = aesGCMEncrypt(
            key: protonKey, nonce: protonNonce, plaintext: protonInner, aad: Data("proton.authenticator.export.v1".utf8)
        )
        var protonContent = Data(protonNonce)
        protonContent.append(protonSealed.ciphertext)
        protonContent.append(protonSealed.tag)
        let protonEncJSON = """
        {"version":1,"salt":"\(protonSalt.base64EncodedString())","content":"\(protonContent.base64EncodedString())"}
        """
        let protonDecrypted = try? TOTPImporter.parseText(protonEncJSON, password: password)
        expect(
            protonDecrypted?.accounts.count == 1 && protonDecrypted?.accounts.first?.username == "p@enc.test",
            "Proton Authenticator encrypted export decrypts cleanly"
        )

        // 5. andOTP Encrypted Binary (.aes)
        let andIterations: UInt32 = 2_000
        let andSalt = [UInt8](repeating: 0x99, count: 12)
        let andNonce = Data(repeating: 0xAA, count: 12)
        let andKey = Data(
            (try? TOTPCrypto.pbkdf2SHA1(password: Array(password.utf8), salt: andSalt, iterations: Int(andIterations))) ?? []
        )
        let andPlain = Data(#"[{"type":"TOTP","issuer":"BinaryEnc","label":"user","secret":"JBSWY3DPEHPK3PXP"}]"#.utf8)
        let andSealed = aesGCMEncrypt(key: andKey, nonce: andNonce, plaintext: andPlain, aad: Data())
        var andBinary = Data([
            UInt8((andIterations >> 24) & 0xFF), UInt8((andIterations >> 16) & 0xFF),
            UInt8((andIterations >> 8) & 0xFF), UInt8(andIterations & 0xFF)
        ])
        andBinary.append(contentsOf: andSalt)
        andBinary.append(andNonce)
        andBinary.append(andSealed.ciphertext)
        andBinary.append(andSealed.tag)
        expectThrowsPasswordRequired { try TOTPImporter.parseData(andBinary) }
        let andDecrypted = try? TOTPImporter.parseData(andBinary, fileName: "backup.aes", password: password)
        expect(
            andDecrypted?.accounts.count == 1 && andDecrypted?.accounts.first?.issuer == "BinaryEnc",
            "andOTP binary .aes backup decrypts cleanly"
        )

        // 6. Encrypted Argon2id + SecretStream JSON Backup
        let streamSalt = Data(repeating: 0xBB, count: 16)
        let streamHeader = Data(repeating: 0xCC, count: 24)
        let streamMemBytes: UInt64 = 16_384 // 16 KiB fast test vector
        let streamKey = Data((try? KdbxArgon2.derive(
            password: Array(password.utf8), salt: [UInt8](streamSalt),
            variant: .argon2id, memoryBytes: streamMemBytes, iterations: 1, parallelism: 1
        )) ?? [])
        let streamLines =
            "otpauth://totp/Stream:sealed@test?secret=JBSWY3DPEHPK3PXP&issuer=Stream\n"
            + "otpauth://hotp/Counter:h@test?secret=GEZDGNBVGY3TQOJQ&counter=3"
        let streamPlain = Data(streamLines.utf8)
        let streamCiphertext = secretStreamEncryptSingleMessage(plaintext: streamPlain, header: streamHeader, key: streamKey)
        let streamJSON: [String: Any] = [
            "version": 1,
            "kdfParams": [
                "memLimit": streamMemBytes,
                "opsLimit": 1,
                "salt": streamSalt.base64EncodedString()
            ],
            "encryptedData": streamCiphertext.base64EncodedString(),
            "encryptionNonce": streamHeader.base64EncodedString()
        ]
        let streamData = (try? JSONSerialization.data(withJSONObject: streamJSON)) ?? Data()
        expectThrowsIncorrectPassword { try TOTPImporter.parseData(streamData, password: "wrong-password") }
        let streamDecrypted = try? TOTPImporter.parseData(streamData, password: password)
        expect(
            streamDecrypted?.accounts.count == 2 && streamDecrypted?.accounts.last?.counter == 3,
            "Argon2id + SecretStream backup decrypts multiple URI lines"
        )
    }

    // MARK: - Store Persistence & Merge

    static func testStorePersistenceAndMergePolicies() {
        let testScope = "test.totp.\(UUID().uuidString)"
        let secretStore = KeychainSecretStore(scope: testScope)
        let store = TOTPStore(secretStore: secretStore)

        let acc1 = TOTPAccount(issuer: "GitHub", username: "a@a.com", secret: "JBSWY3DPEHPK3PXP")
        let acc2 = TOTPAccount(issuer: "SSH", username: "ops", secret: "GEZDGNBVGY3TQOJQ", kind: .hotp, counter: 10)
        let firstMerge = store.importMerged([acc1, acc2], formatLabel: "Test", policy: .skipDuplicates)
        expect(firstMerge.added == 2 && store.accounts.count == 2, "Adds initial accounts")

        // Skip duplicates
        let dupAcc1 = TOTPAccount(issuer: "GitHub New", username: "a@a.com", secret: "JBSWY3DPEHPK3PXP", tags: ["Dev"])
        let skipMerge = store.importMerged([dupAcc1], formatLabel: "Test", policy: .skipDuplicates)
        expect(skipMerge.skipped == 1 && store.accounts.count == 2, "SkipDuplicates skips matching secret")

        // Update matching entry
        let updAcc1 = TOTPAccount(
            issuer: "GitHub", username: "a@a.com", secret: "JBSWY3DPEHPK3PXP", tags: ["Work"], isFavorite: true
        )
        let updMerge = store.importMerged([updAcc1], formatLabel: "Test", policy: .updateExisting)
        expect(
            updMerge.updated == 1
                && store.accounts.first?.tags == ["Work"]
                && store.accounts.first?.isFavorite == true,
            "UpdateExisting merges tags & favorite"
        )

        // Keep all copies
        let keepMerge = store.importMerged([dupAcc1], formatLabel: "Test", policy: .keepAll)
        expect(keepMerge.added == 1 && store.accounts.count == 3, "KeepAll preserves duplicate secret as separate entry")

        // HOTP counter increment + sealed reload persistence
        store.incrementCounter(id: acc2.id)
        let reloaded = TOTPStore(secretStore: secretStore)
        expect(reloaded.accounts.count == 3, "Sealed store reloads 3 persisted accounts")
        expect(reloaded.accounts.first { $0.id == acc2.id }?.counter == 11, "HOTP counter persists after increment")

        // Cleanup test store
        reloaded.deleteAllAccounts()
        let emptyCheck = TOTPStore(secretStore: secretStore)
        expect(emptyCheck.accounts.isEmpty, "DeleteAll removes sealed accounts cleanly")
    }

    // MARK: - Test Helpers

    private enum ProtoValue {
        case varint(UInt64)
        case bytes([UInt8])
    }

    private static func encodeProtoMessage(_ fields: [(Int, ProtoValue)]) -> [UInt8] {
        var out: [UInt8] = []
        for (field, val) in fields {
            switch val {
            case .varint(let v):
                out.append(contentsOf: encodeVarint(UInt64(field << 3)))
                out.append(contentsOf: encodeVarint(v))
            case .bytes(let b):
                out.append(contentsOf: encodeVarint(UInt64((field << 3) | 2)))
                out.append(contentsOf: encodeVarint(UInt64(b.count)))
                out.append(contentsOf: b)
            }
        }
        return out
    }

    private static func encodeVarint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    private static func aesGCMEncrypt(key: Data, nonce: Data, plaintext: Data, aad: Data) -> (ciphertext: Data, tag: Data) {
        guard let gcmNonce = try? AES.GCM.Nonce(data: nonce),
              let box = try? AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: gcmNonce, authenticating: aad)
        else { fatalError("Test AES-GCM failed") }
        return (box.ciphertext, box.tag)
    }

    private static func makeBitwardenEncString(_ plaintext: Data, encKey: SymmetricKey, macKey: SymmetricKey) -> String {
        let iv = Data(repeating: 0x12, count: 16)
        let keyData = encKey.withUnsafeBytes { Data($0) }
        var out = [UInt8](repeating: 0, count: plaintext.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = keyData.withUnsafeBytes { kPtr in
            iv.withUnsafeBytes { ivPtr in
                plaintext.withUnsafeBytes { pPtr in
                    CCCrypt(
                        CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        kPtr.baseAddress, keyData.count, ivPtr.baseAddress,
                        pPtr.baseAddress, plaintext.count, &out, out.count, &outLen
                    )
                }
            }
        }
        precondition(status == kCCSuccess)
        let ciphertext = Data(out.prefix(outLen))
        var signed = Data(iv)
        signed.append(ciphertext)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: signed, using: macKey))
        return "2.\(iv.base64EncodedString())|\(ciphertext.base64EncodedString())|\(mac.base64EncodedString())"
    }

    private static func secretStreamEncryptSingleMessage(plaintext: Data, header: Data, key: Data) -> Data {
        guard let subkey = try? TOTPCrypto.hChaCha20(key: key, nonce16: header.prefix(16)) else {
            fatalError("Test HChaCha20 failed")
        }
        var stateNonce = [UInt8](repeating: 0, count: 12)
        stateNonce[0] = 1
        let inonce = [UInt8](header.suffix(8))
        for i in 0..<8 { stateNonce[4 + i] = inonce[i] }
        let nonce12 = Data(stateNonce)

        let polyKey = Data(TOTPCrypto.chaCha20Block(key: subkey, nonce12: nonce12, counter: 0).prefix(32))
        var poly = TOTPCrypto.Poly1305(key: polyKey)

        var block1 = [UInt8](repeating: 0, count: 64)
        block1[0] = 0x03 // TAG_FINAL
        let ks1 = TOTPCrypto.chaCha20Block(key: subkey, nonce12: nonce12, counter: 1)
        for i in 0..<64 { block1[i] ^= ks1[i] }
        let outTag = block1[0]
        poly.update(block1)

        var cipher = KdbxChaCha20(key: subkey, nonce: nonce12, initialCounter: 2)!
        let ctBytes = [UInt8](cipher.process(plaintext))
        poly.update(ctBytes)
        let padLen = ctBytes.count & 0x0F
        if padLen > 0 { poly.update([UInt8](repeating: 0, count: padLen)) }
        poly.update([UInt8](repeating: 0, count: 8))
        let totalLen = UInt64(64 + ctBytes.count)
        poly.update((0..<8).map { UInt8(truncatingIfNeeded: totalLen >> ($0 * 8)) })
        let mac = poly.finalize()

        var out = Data([outTag])
        out.append(contentsOf: ctBytes)
        out.append(mac)
        return out
    }

    private static func makeZipArchive(entries: [String: Data]) -> Data {
        var data = Data()
        var centralDir = Data()
        for (name, content) in entries.sorted(by: { $0.key < $1.key }) {
            let localOffset = UInt32(data.count)
            let nameBytes = Array(name.utf8)
            let rawBytes = [UInt8](content)
            let crc = crc32(rawBytes)
            // Local file header
            data.append(contentsOf: le32(0x0403_4B50))
            data.append(contentsOf: le16(20)) // version
            data.append(contentsOf: le16(0))  // flags
            data.append(contentsOf: le16(0))  // method: store
            data.append(contentsOf: le16(0))  // time
            data.append(contentsOf: le16(0))  // date
            data.append(contentsOf: le32(crc))
            data.append(contentsOf: le32(UInt32(rawBytes.count)))
            data.append(contentsOf: le32(UInt32(rawBytes.count)))
            data.append(contentsOf: le16(UInt16(nameBytes.count)))
            data.append(contentsOf: le16(0))
            data.append(contentsOf: nameBytes)
            data.append(contentsOf: rawBytes)

            // Central directory header
            centralDir.append(contentsOf: le32(0x0201_4B50))
            centralDir.append(contentsOf: le16(20))
            centralDir.append(contentsOf: le16(20))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le32(crc))
            centralDir.append(contentsOf: le32(UInt32(rawBytes.count)))
            centralDir.append(contentsOf: le32(UInt32(rawBytes.count)))
            centralDir.append(contentsOf: le16(UInt16(nameBytes.count)))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le16(0))
            centralDir.append(contentsOf: le32(0))
            centralDir.append(contentsOf: le32(localOffset))
            centralDir.append(contentsOf: nameBytes)
        }
        let cdOffset = UInt32(data.count)
        let cdSize = UInt32(centralDir.count)
        data.append(centralDir)
        // End of central directory
        data.append(contentsOf: le32(0x0605_4B50))
        data.append(contentsOf: le16(0))
        data.append(contentsOf: le16(0))
        data.append(contentsOf: le16(UInt16(entries.count)))
        data.append(contentsOf: le16(UInt16(entries.count)))
        data.append(contentsOf: le32(cdSize))
        data.append(contentsOf: le32(cdOffset))
        data.append(contentsOf: le16(0))
        return data
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xEDB8_8320 : 0)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    private static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    private static func hexData(_ hex: String) -> Data { TOTPCrypto.decodeHex(hex) ?? Data() }
    private static func hexString(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private static func expectThrowsPasswordRequired(_ block: () throws -> Any) {
        do {
            _ = try block()
            expect(false, "Expected passwordRequired error")
        } catch TOTPImportError.passwordRequired {
            expect(true, "Throws passwordRequired error")
        } catch {
            expect(false, "Unexpected error instead of passwordRequired: \(error)")
        }
    }

    private static func expectThrowsIncorrectPassword(_ block: () throws -> Any) {
        do {
            _ = try block()
            expect(false, "Expected incorrectPassword error")
        } catch TOTPImportError.incorrectPassword {
            expect(true, "Throws incorrectPassword error")
        } catch {
            expect(false, "Unexpected error instead of incorrectPassword: \(error)")
        }
    }
}
