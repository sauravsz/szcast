import AppKit
import Foundation

@main
@MainActor
struct KeeSZTests {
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

    static func makeEphemeralService() -> (
        service: KeeSZService, defaults: UserDefaults, suite: String, keychain: KeychainSecretStore
    ) {
        let suite = "test.kpxc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let keychain = KeychainSecretStore(scope: suite)
        let service = KeeSZService(defaults: defaults, keychain: keychain)
        return (service, defaults, suite, keychain)
    }

    static func cleanupEphemeral(suite: String, keychain: KeychainSecretStore, tempDir: URL? = nil) {
        try? keychain.removeSecret(for: "masterPassword")
        UserDefaults.standard.removePersistentDomain(forName: suite)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    static func main() async {
        testEntryModel()
        testCryptoVectors()
        await testKdbxFormatsAndUpgrade()
        testTotpAndPasswordGenerator()
        testServiceState()
        await testShortcutHooks()
        testFilter()
        testRecycleBinFiltering()
        await testFullNativeServiceLifecycle()

        print("KeeSZTests: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func testEntryModel() {
        let entry = KeeSZEntry(
            path: "Root/Logins/GitHub",
            title: "GitHub",
            username: "sauravsz",
            password: "supersecretpassword",
            url: "https://github.com",
            notes: "Work credentials",
            uuid: "{12345678-1234-1234-1234-123456789abc}",
            group: "Logins"
        )
        expect(entry.id == "{12345678-1234-1234-1234-123456789abc}", "Entry ID uses UUID when present")
        expect(entry.title == "GitHub", "Entry title matches")
        expect(entry.username == "sauravsz", "Entry username matches")
        expect(entry.password == "supersecretpassword", "Entry password matches")
        expect(entry.url == "https://github.com", "Entry URL matches")
        expect(entry.notes == "Work credentials", "Entry notes match")
        expect(entry.uuid == "{12345678-1234-1234-1234-123456789abc}", "Entry UUID matches")
        expect(entry.group == "Logins", "Entry group matches")

        let entryAutoTitle = KeeSZEntry(path: "Cloud/AWS", title: "")
        expect(entryAutoTitle.id == "Cloud/AWS", "Fallback ID uses path without UUID")
        expect(entryAutoTitle.title == "AWS", "Title deduced from leaf path")
    }

    static func testCryptoVectors() {
        let blakeAbc = KdbxBlake2b.hash(Data("abc".utf8), outputLength: 64)
        let blakeHex = blakeAbc.map { String(format: "%02x", $0) }.joined()
        expect(
            blakeHex.hasPrefix("ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1"),
            "BLAKE2b-512 'abc' KAT matches RFC 7693")

        do {
            let argonId = try KdbxArgon2.derive(
                password: [UInt8](repeating: 0x01, count: 32),
                salt: [UInt8](repeating: 0x02, count: 16),
                variant: .argon2id,
                memoryBytes: 32 * 1024,
                iterations: 3,
                parallelism: 4,
                secretKey: [UInt8](repeating: 0x03, count: 8),
                associatedData: [UInt8](repeating: 0x04, count: 12),
                outputLength: 32)
            let argonIdHex = argonId.map { String(format: "%02x", $0) }.joined()
            expect(
                argonIdHex == "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659",
                "Argon2id RFC 9106 KAT matches")

            let argonD = try KdbxArgon2.derive(
                password: [UInt8](repeating: 0x01, count: 32),
                salt: [UInt8](repeating: 0x02, count: 16),
                variant: .argon2d,
                memoryBytes: 32 * 1024,
                iterations: 3,
                parallelism: 4,
                secretKey: [UInt8](repeating: 0x03, count: 8),
                associatedData: [UInt8](repeating: 0x04, count: 12),
                outputLength: 32)
            let argonDHex = argonD.map { String(format: "%02x", $0) }.joined()
            expect(
                argonDHex == "512b391b6f1162975371d30919734294f868e3be3984f3c1a13a4db9fabe4acb",
                "Argon2d RFC 9106 KAT matches")
        } catch {
            expect(false, "Argon2 KAT threw: \(error)")
        }

        let ptStr = "Ladies and Gentlemen of the class of '99: "
            + "If I could offer you only one tip for the future, sunscreen would be it."
        let pt = Data(ptStr.utf8)
        let key = Data((0..<32).map { UInt8($0) })
        let nonce = Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x4A, 0x00, 0x00, 0x00, 0x00])
        if var enc = KdbxChaCha20(key: key, nonce: nonce, initialCounter: 1),
           var dec = KdbxChaCha20(key: key, nonce: nonce, initialCounter: 1) {
            let ct = enc.process(pt)
            let rt = dec.process(ct)
            expect(
                ct.prefix(4).map { String(format: "%02x", $0) }.joined() == "6e2e359a",
                "ChaCha20 RFC 8439 prefix matches")
            expect(rt == pt, "ChaCha20 decrypts cleanly")
        } else {
            expect(false, "ChaCha20 init failed")
        }

        if let tf = try? KdbxTwofish(key: Data(repeating: 0, count: 32)) {
            let block = tf.encryptBlock([UInt8](repeating: 0, count: 16))
            let hex = block.map { String(format: "%02x", $0) }.joined().uppercased()
            expect(hex == "57FF739D4DC92C1BD7FC01700CC8216F", "Twofish-256 zero KAT matches")
        } else {
            expect(false, "Twofish init failed")
        }
    }

    static func testKdbxFormatsAndUpgrade() async {
        let (_, keyXml) = KdbxKeyFile.generateV2Xml()
        guard let keyDigest = try? KdbxKeyFile.digest(from: keyXml) else {
            expect(false, "Keyfile digest failed")
            return
        }

        let kdfFast = KdbxVault.KdfConfig.argon2id(
            salt: KdbxVault.randomBytes(32),
            memoryBytes: 8 * 1024 * 1024,
            iterations: 2,
            parallelism: 2,
            secretKey: nil,
            assocData: nil)
        var vault = KdbxVault.createNew(name: "Matrix", cipher: .twofish, kdf: kdfFast)
        vault.innerStreamKind = .salsa20
        let grp = vault.addGroup(name: "Work")
        var entry = KdbxVault.Entry(
            title: "API", username: "dev", password: "pw&<1>", url: "https://api.example.com", notes: "n1\n  n2")
        entry.setFavorite(true)
        entry.setString("custom-secret", for: "Token", isProtected: true)
        entry.attachments = [KdbxVault.Attachment(filename: "key.pem", data: Data("PEMDATA".utf8))]
        vault.addEntry(entry, toGroupUUID: grp)

        do {
            let blob = try KdbxCodec.write(vault: vault, password: "p@ss", keyFileData: keyDigest)
            let decoded = try KdbxCodec.read(data: blob, password: "p@ss", keyFileData: keyDigest)
            expect(decoded.format == .kdbx4, "KDBX4 format round-trips")
            expect(decoded.cipher == .twofish, "Twofish cipher round-trips")
            expect(decoded.innerStreamKind == .salsa20, "Salsa20 inner stream round-trips")
            let found = decoded.findEntry(uuid: entry.uuid)?.entry
            expect(found?.password == "pw&<1>", "Protected XML field preserves symbols")
            expect(found?.notes == "n1\n  n2", "Notes whitespace preserved")
            expect(found?.stringValue(for: "Token") == "custom-secret", "Protected custom field preserved")
            expect(found?.attachments.first?.filename == "key.pem", "Attachment round-trips")

            var v3 = decoded
            v3.format = .kdbx3
            v3.versionMinor = 1
            v3.kdf = .aes(seed: KdbxVault.randomBytes(32), rounds: 500, kdbx4: false)
            let v3Blob = try KdbxCodec.write(vault: v3, password: "v3pw", keyFileData: nil)
            var v3Out = try KdbxCodec.read(data: v3Blob, password: "v3pw", keyFileData: nil)
            expect(v3Out.format == .kdbx3, "KDBX 3.1 round-trips")
            v3Out.upgradeToKdbx4()
            expect(v3Out.format == .kdbx4, "Upgrade converts KDBX 3.1 to 4.1")

            var kdb1 = KdbxVault.createNew(
                name: "Legacy",
                cipher: .aes256,
                kdf: .aes(seed: KdbxVault.randomBytes(16), rounds: 500, kdbx4: false))
            kdb1.format = .kdb1
            kdb1.versionMinor = 0
            let kdb1Grp = kdb1.addGroup(name: "RootSub")
            kdb1.addEntry(
                KdbxVault.Entry(title: "Router", username: "admin", password: "secret", url: "", notes: "ok"),
                toGroupUUID: kdb1Grp)
            let kdb1Blob = try KdbxCodec.write(vault: kdb1, password: "kdb1", keyFileData: nil)
            let kdb1Out = try KdbxCodec.read(data: kdb1Blob, password: "kdb1", keyFileData: nil)
            expect(kdb1Out.format == .kdb1, "KDB 1.x format round-trips")
            expect(kdb1Out.projectedEntries().first?.password == "secret", "KDB 1.x entry password round-trips")
        } catch {
            expect(false, "Codec round-trip threw unexpectedly: \(error)")
        }
    }

    static func testTotpAndPasswordGenerator() {
        var entry = KdbxVault.Entry(title: "Steam", username: "gamer", password: "pw")
        entry.setString("otpauth://totp/Steam:gamer?secret=JBSWY3DPEHPK3PXP&encoder=steam", for: "otp", isProtected: true)
        if let cfg = KdbxTotpParser.extractConfig(from: entry) {
            let tok = KdbxTotpParser.tokenInfo(for: cfg, at: Date(timeIntervalSince1970: 1_700_000_000))
            expect(tok.currentCode.count == 5, "Steam Guard produces 5-char token")
        } else {
            expect(false, "Failed to extract Steam otpauth config")
        }

        let pw = KdbxPasswordGenerator.generate(config: .init(mode: .random, length: 24))
        expect(pw.count == 24, "Generated random password has exact length")
        expect(KdbxPasswordGenerator.strength(for: pw) == .veryStrong, "24-char password is Very Strong")
        let phrase = KdbxPasswordGenerator.generate(config: .init(mode: .passphrase, wordCount: 5))
        expect(phrase.split(separator: "-").count == 5, "Passphrase has requested word count")
    }

    static func testServiceState() {
        let env = makeEphemeralService()
        let service = env.service
        defer { cleanupEphemeral(suite: env.suite, keychain: env.keychain) }

        service.databasePath = ""
        service.keyfilePath = ""
        service.touchIDEnabled = false

        expect(!service.isConfigured, "Empty database path is not configured")
        expect(!service.isUnlocked, "Locked initially without opened file")
        expect(service.resumedEntry == nil, "Initial resumedEntry is nil")

        service.masterPassword = "vault_master_password_99"
        expect(service.hasStoredPassword, "hasStoredPassword true after setting Keychain secret")
        expect(service.masterPassword == "vault_master_password_99", "Keychain secret matches")

        service.lockVault()
        expect(!service.isUnlocked, "Vault locked after lockVault()")
        expect(service.hasStoredPassword, "Keychain secret retained across lockVault()")

        service.touchIDEnabled = true
        expect(!service.isTouchIDAvailable || service.requiresTouchIDUnlock, "Touch ID flag tracks preference")

        service.clearStoredPassword()
        expect(!service.hasStoredPassword, "hasStoredPassword false after clearing")

        service.databasePath = "/Users/test/vault.kdbx"
        expect(service.isConfigured, "Service configured after setting path")

        let entry = KeeSZEntry(path: "Test/Entry", title: "Entry")
        service.resumedEntry = entry
        expect(service.resumedEntry?.id == entry.id, "resumedEntry stored")

        service.keyfilePath = "/Users/test/keyfile.keyx"
        expect(service.resumedEntry == nil, "Changing keyfilePath resets resumedEntry via lockVault")
        expect(service.errorMessage == nil, "Changing keyfilePath clears errorMessage")

        service.resumedEntry = entry
        service.clearResumedEntry()
        expect(service.resumedEntry == nil, "resumedEntry cleared via clearResumedEntry")
    }

    static func testShortcutHooks() async {
        let env = makeEphemeralService()
        let service = env.service
        defer { cleanupEphemeral(suite: env.suite, keychain: env.keychain) }

        var didHidePalette = false
        var shownMessage: String?
        service.onHidePalette = { didHidePalette = true }
        service.onShowMessage = { msg in shownMessage = msg }

        let totpCfg = KdbxTotpParser.parseUserInput("JBSWY3DPEHPK3PXP")
        let entry = KeeSZEntry(
            path: "Work/GitHub",
            title: "GitHub",
            username: "sauravsz",
            password: "gh_secret_value",
            url: "https://github.com",
            notes: "",
            totpConfig: totpCfg
        )
        service.entries = [entry]
        service.selectedEntry = entry

        service.handleShortcutCopyUsername(entry: entry)
        expect(service.resumedEntry?.id == entry.id, "resumedEntry set on copy username")
        expect(didHidePalette, "Palette hide callback invoked")
        expect(shownMessage != nil, "Message confirms copied username")
        expect(NSPasteboard.general.string(forType: .string) == "sauravsz", "Username written to pasteboard")

        didHidePalette = false
        service.handleShortcutCopyTOTP(entry: entry)
        expect(didHidePalette, "Copy TOTP dismisses palette")
        expect((NSPasteboard.general.string(forType: .string) ?? "").count == 6, "Live TOTP copied natively")
    }

    static func testFilter() {
        let env = makeEphemeralService()
        let service = env.service
        defer { cleanupEphemeral(suite: env.suite, keychain: env.keychain) }

        service.entries = [
            KeeSZEntry(path: "Personal/GitHub", title: "GitHub", username: "dev", group: "Personal"),
            KeeSZEntry(path: "Personal/Gmail", title: "Gmail", username: "me@gmail.com", group: "Personal"),
            KeeSZEntry(path: "Work/Slack", title: "Slack", username: "work@co.com", group: "Work")
        ]

        service.filterEntries(query: "git")
        expect(service.filteredEntries.count == 1, "Filter matches git")
        expect(service.filteredEntries.first?.title == "GitHub", "Filtered result is GitHub")

        service.filterEntries(query: "Work")
        expect(service.filteredEntries.count == 1, "Filter matches group Work")
        expect(service.filteredEntries.first?.title == "Slack", "Filtered result is Slack")

        service.filterEntries(query: "")
        expect(service.filteredEntries.count == 3, "Empty filter shows all entries")
    }

    static func testRecycleBinFiltering() {
        let env = makeEphemeralService()
        let service = env.service
        defer { cleanupEphemeral(suite: env.suite, keychain: env.keychain) }

        service.entries = [
            KeeSZEntry(path: "Logins/GitHub", title: "GitHub", group: "Logins"),
            KeeSZEntry(path: "Recycle Bin/Old GitHub", title: "Old GitHub", group: "Recycle Bin"),
            KeeSZEntry(path: "TrashOnly/Item", title: "Deleted", group: "Recycle Bin/Subfolder")
        ]

        service.filterEntries(query: "")
        expect(service.filteredEntries.map(\.title) == ["GitHub"], "Empty filter omits Recycle Bin entries")

        service.filterEntries(query: "git")
        expect(service.filteredEntries.map(\.title) == ["GitHub"], "Query filter omits Recycle Bin matches")
    }

    static func testFullNativeServiceLifecycle() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keesz-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let env = makeEphemeralService()
        let service = env.service
        defer { cleanupEphemeral(suite: env.suite, keychain: env.keychain, tempDir: tempDir) }

        let keyURL = tempDir.appendingPathComponent("test.keyx")
        do {
            try service.generateKeyfile(at: keyURL, attachToCurrentConfig: false)
            expect(FileManager.default.fileExists(atPath: keyURL.path), "Keyfile created on disk")
        } catch {
            expect(false, "Keyfile generation failed: \(error)")
            return
        }

        let dbURL = tempDir.appendingPathComponent("vault.kdbx")
        let created = await service.createVault(
            at: dbURL,
            name: "E2E Vault",
            password: "initial-strong-password",
            cipher: .aes256,
            kdfPreset: .argon2idStandard,
            keyfileURL: keyURL,
            storeInKeychain: true)
        expect(created, "createVault succeeds with Argon2id + keyfile")
        expect(service.isUnlocked, "Vault unlocked immediately after creation")
        expect(service.activeEntries.count == 1, "Starter entry present")

        let rootUUID = service.groupSummaries.first?.uuid ?? UUID()
        let financeUUID = await service.createGroup(name: "Finance", parentUUID: rootUUID)
        expect(financeUUID != nil, "createGroup creates folder")

        let draft = KeeSZService.EntryDraft(
            entryUUID: nil,
            groupUUID: financeUUID ?? rootUUID,
            title: "Bank Portal",
            username: "user@bank.test",
            password: "BankPassword#1",
            url: "https://bank.test",
            notes: "Account notes",
            totpInput: "JBSWY3DPEHPK3PXP",
            customFields: [.init(key: "PIN", value: "9090", isProtected: true)],
            attachments: [KdbxVault.Attachment(filename: "stmt.txt", data: Data("STATEMENT".utf8))],
            tagsText: "primary, checking",
            isFavorite: true)
        let savedEntry = await service.saveEntryDraft(draft)
        expect(savedEntry != nil, "saveEntryDraft creates new entry")
        expect(service.favoriteEntries.contains { $0.title == "Bank Portal" }, "Favorites filter tracks entry")
        expect(service.totpEntries.contains { $0.title == "Bank Portal" }, "TOTP filter tracks entry")

        if let savedEntry, let uuid = UUID(uuidString: savedEntry.uuid ?? "") {
            service.resumedEntry = savedEntry
            expect(service.hasAutofillSite("https://bank.test", in: savedEntry), "hasAutofillSite matches primary URL")
            expect(
                service.editAddingBrowserSite(
                    "https://bank.test", id: savedEntry.id, modified: savedEntry.lastModificationTime)
                    == .alreadyPresent,
                "editAddingBrowserSite is idempotent for existing primary origin")
            expect(
                service.editAddingBrowserSite(
                    "https://sso.bank.test", id: savedEntry.id, modified: savedEntry.lastModificationTime)
                    == .openedEditor,
                "editAddingBrowserSite opens editor for new origin")
            expect(
                service.editorDraft?.customFields.contains {
                    AutofillSiteField.isSite($0.key) && $0.value == "https://sso.bank.test"
                } == true,
                "editAddingBrowserSite appends AutofillSiteField when primary URL is occupied")
            if let siteDraft = service.editorDraft {
                let withSite = await service.saveEntryDraft(siteDraft)
                expect(withSite != nil, "saveEntryDraft persists added autofill site")
                if let withSite {
                    expect(
                        service.hasAutofillSite("https://sso.bank.test", in: withSite),
                        "hasAutofillSite matches additional autofill site field")
                    expect(
                        service.editAddingBrowserSite(
                            "https://sso.bank.test", id: withSite.id, modified: withSite.lastModificationTime)
                            == .alreadyPresent,
                        "editAddingBrowserSite is idempotent for saved custom site field")
                    expect(
                        service.editAddingBrowserSite(
                            "http://insecure.bank.test", id: withSite.id, modified: withSite.lastModificationTime)
                            == .rejected,
                        "editAddingBrowserSite rejects insecure HTTP origin")
                    expect(
                        service.editAddingBrowserSite(
                            "https://other.bank.test", id: withSite.id,
                            modified: withSite.lastModificationTime?.addingTimeInterval(-10))
                            == .rejected,
                        "editAddingBrowserSite rejects stale modification timestamp")
                }
            }
            service.cancelFormFlow()

            var editDraft = draft
            editDraft.entryUUID = uuid
            editDraft.password = "BankPassword#2"
            let updated = await service.saveEntryDraft(editDraft)
            expect(updated?.historyCount == 2, "Updating entry archives history snapshot")

            let restoredHist = await service.restoreHistoryVersion(entryUUID: uuid, historyIndex: 0)
            expect(restoredHist, "History snapshot restores cleanly")
            expect(service.entry(withUUID: savedEntry.uuid)?.password == "BankPassword#1", "Restored password matches v1")

            let exportURL = tempDir.appendingPathComponent("exported-stmt.txt")
            do {
                try service.exportAttachment(entryUUID: uuid, index: 0, to: exportURL)
                let exported = try Data(contentsOf: exportURL)
                expect(String(bytes: exported, encoding: .utf8) == "STATEMENT", "Exported attachment bytes match")
            } catch {
                expect(false, "Attachment export failed: \(error)")
            }

            let recycled = await service.recycleOrDeleteEntry(savedEntry, confirmPermanent: false)
            expect(recycled, "Recycle moves entry to bin")
            expect(service.recycleBinEntries.count == 1, "Recycle Bin holds recycled entry")
            let restoredFromBin = await service.restoreEntry(savedEntry)
            expect(restoredFromBin, "Restore moves entry out of bin")
            expect(service.recycleBinEntries.isEmpty, "Recycle Bin empty after restore")
            let reRecycled = await service.recycleOrDeleteEntry(savedEntry, confirmPermanent: false)
            expect(reRecycled, "Re-recycle moves entry to bin")
            let emptied = await service.emptyRecycleBin(confirmFirst: false)
            expect(emptied, "Empty Recycle Bin clears binned entry")
        }

        let rotated = await service.changeMasterCredentials(
            newPassword: "rotated-master-password",
            newKeyfilePath: nil,
            clearKeyfile: true)
        expect(rotated, "Master password rotation without keyfile succeeds")

        service.lockVault()
        expect(!service.isUnlocked, "Vault locks cleanly")
        expect(service.resumedEntry == nil, "resumedEntry cleared on lock")

        let badUnlock = await service.unlock(password: "wrong-password", saveToKeychain: false)
        expect(!badUnlock, "Wrong password rejected cleanly")
        expect(service.errorMessage != nil, "Wrong password populates errorMessage")

        let goodUnlock = await service.unlock(password: "rotated-master-password", saveToKeychain: false)
        expect(goodUnlock, "Rotated master password unlocks vault")
        expect(FileManager.default.fileExists(atPath: dbURL.path + ".bak"), "Rolling .bak backup created on save")

        let backupURL = tempDir.appendingPathComponent("manual-backup.kdbx")
        do {
            try service.exportBackupCopy(to: backupURL)
            expect(FileManager.default.fileExists(atPath: backupURL.path), "Manual backup export succeeds")
        } catch {
            expect(false, "Backup copy failed: \(error)")
        }

        // Verify 24-hour (1 day) auto-lock keeps unlocked across sleep and locks after 24h deadline
        service.autoLockMinutes = 1440
        expect(service.isUnlocked, "KeeSZ remains unlocked with 24-hour timeout")
        service.handleWorkspaceSleepEvent()
        expect(service.isUnlocked, "KeeSZ stays unlocked across short Mac sleep when set to 24 hours")
        service.enforceAutoLockDeadlineIfNeeded(now: Date().addingTimeInterval(23 * 3600))
        expect(service.isUnlocked, "KeeSZ stays unlocked at 23 hours")
        service.enforceAutoLockDeadlineIfNeeded(now: Date().addingTimeInterval(24 * 3600 + 5))
        expect(!service.isUnlocked, "KeeSZ locks automatically once 24-hour deadline elapses")

        // Verify short timeout locks on sleep
        _ = await service.unlock(password: "rotated-master-password", saveToKeychain: false)
        service.autoLockMinutes = 15
        service.handleWorkspaceSleepEvent()
        expect(!service.isUnlocked, "KeeSZ locks on sleep for short idle timeout")
    }
}
