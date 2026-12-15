import CryptoKit
import Foundation
import IOKit
import Security

struct KeychainSecretStore: Sendable {
    enum StoreError: Error {
        case invalidEncoding
        case keychain(OSStatus)
    }

    private let service: String
    private let cachesInMemory: Bool
    private let isTestStore: Bool

    /// Every scope the app stores under, named here so the whole secret surface is one list.
    static let aiAPIKeys = KeychainSecretStore(scope: "ai-api-keys")
    static let aiRequestHeaders = KeychainSecretStore(scope: "ai-request-headers")
    static let mcpSecrets = KeychainSecretStore(scope: "mcp-secrets")
    static let installedAIEnvironment = KeychainSecretStore(scope: "installed-ai-environment")
    /// Third-party OAuth tokens, one JSON item per extension/provider pair.
    static let extensionOAuthTokens = KeychainSecretStore(scope: "extension-oauth-tokens")
    /// Web search API keys (Tavily, Exa, Jina).
    static let webSearchAPIKeys = KeychainSecretStore(scope: "web-search-api-keys")
    /// Groq Cloud API key.
    static let groqAPIKeys = KeychainSecretStore(scope: "groq-api-keys")
    /// Deepgram Cloud API key.
    static let deepgramAPIKeys = KeychainSecretStore(scope: "deepgram-api-keys")
    /// DuckDuckGo Email Protection API token.
    static let duckDuckGoToken = KeychainSecretStore(scope: "duckduckgo-token")
    /// Systems Reader personal API key (`sr_live_...`).
    static let systemsReaderAPIKeys = KeychainSecretStore(scope: "systems-reader-api-keys")
    /// KeeSZ database secrets (never cached globally here so Touch ID / deletion flows always query live state).
    static let keeSZSecrets = KeychainSecretStore(scope: "keesz-secrets", cachesInMemory: false)
    /// Bitwarden account secrets (API keys, refresh token, optional Touch ID master password).
    static let bitwardenSecrets = KeychainSecretStore(scope: "bitwarden-secrets", cachesInMemory: false)
    /// Standalone TOTP 2FA accounts payload stored sealed inside SealedSecretVault.
    static let totpSecrets = KeychainSecretStore(scope: "totp-secrets", cachesInMemory: false)
    /// Hugging Face API user token for gated models (SraVaani, Canary, etc.).
    static let huggingFaceToken = KeychainSecretStore(scope: "huggingface-token")

    init(
        scope: String,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        cachesInMemory: Bool = true
    ) {
        let mainBundleID = Bundle.main.bundleIdentifier
        let resolvedBundle = bundleIdentifier ?? "com.sauravsz.szcast"
        service = "\(resolvedBundle).\(scope)"
        self.cachesInMemory = cachesInMemory
        let runningInAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        isTestStore = !runningInAppBundle
            || (bundleIdentifier != nil && bundleIdentifier != mainBundleID)
            || scope.hasPrefix("test.")
    }

    func secret(for account: UUID) throws -> String? {
        try secret(for: account.uuidString)
    }

    func secret(for account: String) throws -> String? {
        if cachesInMemory,
           let cached = KeychainSecretMemoryCache.shared.get(service: service, account: account)
        {
            switch cached {
            case .value(let value):
                return value
            case .missing:
                return nil
            case .denied(let status):
                throw StoreError.keychain(status)
            }
        }

        if Self.prefersSealedLocalVault(isTestStore: isTestStore) {
            if let sealedValue = try SealedSecretVault.shared.secret(
                service: service, account: account, isTestStore: isTestStore
            ) {
                if cachesInMemory {
                    KeychainSecretMemoryCache.shared.set(
                        .value(sealedValue), service: service, account: account
                    )
                }
                return sealedValue
            }
            if isTestStore {
                if cachesInMemory {
                    KeychainSecretMemoryCache.shared.set(.missing, service: service, account: account)
                }
                return nil
            }
            // Check legacy login Keychain without requesting secret bytes; avoids prompts for absent keys.
            if let legacy = try migrateLegacyKeychainSecretIfPresent(for: account) {
                if cachesInMemory {
                    KeychainSecretMemoryCache.shared.set(
                        .value(legacy), service: service, account: account
                    )
                }
                return legacy
            }
            if cachesInMemory {
                KeychainSecretMemoryCache.shared.set(.missing, service: service, account: account)
            }
            return nil
        }

        guard try hasLegacyKeychainSecret(for: account) else {
            if cachesInMemory {
                KeychainSecretMemoryCache.shared.set(.missing, service: service, account: account)
            }
            return nil
        }
        let value = try readLegacyKeychainSecret(for: account)
        if let value, cachesInMemory {
            KeychainSecretMemoryCache.shared.set(.value(value), service: service, account: account)
        }
        return value
    }

    /// Presence check without `kSecReturn*`, so no secret bytes are materialized.
    func hasSecret(for account: UUID) throws -> Bool {
        try hasSecret(for: account.uuidString)
    }

    func hasSecret(for account: String) throws -> Bool {
        if cachesInMemory,
           let cached = KeychainSecretMemoryCache.shared.get(service: service, account: account)
        {
            switch cached {
            case .value, .denied:
                return true
            case .missing:
                return false
            }
        }
        if Self.prefersSealedLocalVault(isTestStore: isTestStore) {
            if try SealedSecretVault.shared.hasSecret(
                service: service, account: account, isTestStore: isTestStore
            ) {
                return true
            }
            if isTestStore { return false }
        }
        return try hasLegacyKeychainSecret(for: account)
    }

    func setSecret(_ secret: String, for account: UUID) throws {
        try setSecret(secret, for: account.uuidString)
    }

    func setSecret(_ secret: String, for account: String) throws {
        if Self.prefersSealedLocalVault(isTestStore: isTestStore) {
            try SealedSecretVault.shared.setSecret(
                secret, service: service, account: account, isTestStore: isTestStore
            )
            if !isTestStore {
                _ = SecItemDelete(query(for: account, returningData: false) as CFDictionary)
            }
            if cachesInMemory {
                KeychainSecretMemoryCache.shared.set(.value(secret), service: service, account: account)
            }
            return
        }

        guard let data = secret.data(using: .utf8) else { throw StoreError.invalidEncoding }
        let lookup = query(for: account, returningData: false)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(lookup as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var addition = lookup
            addition[kSecValueData as String] = data
            addition[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addition as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw StoreError.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw StoreError.keychain(status)
        }
        if cachesInMemory {
            KeychainSecretMemoryCache.shared.set(.value(secret), service: service, account: account)
        }
    }

    func removeSecret(for account: UUID) throws {
        try removeSecret(for: account.uuidString)
    }

    func removeSecret(for account: String) throws {
        if Self.prefersSealedLocalVault(isTestStore: isTestStore) {
            try SealedSecretVault.shared.removeSecret(
                service: service, account: account, isTestStore: isTestStore
            )
        }
        if !isTestStore {
            let status = SecItemDelete(query(for: account, returningData: false) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StoreError.keychain(status)
            }
        }
        if cachesInMemory {
            KeychainSecretMemoryCache.shared.set(.missing, service: service, account: account)
        }
    }

    /// Deletes every item in this scope. An uninstalled extension leaves no credentials behind.
    func removeAllSecrets() throws {
        if Self.prefersSealedLocalVault(isTestStore: isTestStore) {
            try SealedSecretVault.shared.removeAllSecrets(service: service, isTestStore: isTestStore)
        }
        if !isTestStore {
            let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service] as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StoreError.keychain(status)
            }
        }
        if cachesInMemory {
            KeychainSecretMemoryCache.shared.clear(service: service)
        }
    }

    /// One JSON item per account. A failed read throws, and so does a garbled item: reporting
    /// "no values" would turn corruption into silent credential loss.
    func values(for account: UUID) throws -> [String: String] {
        guard let stored = try secret(for: account) else { return [:] }
        guard let data = stored.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else { throw StoreError.invalidEncoding }
        return decoded
    }

    func setValues(_ values: [String: String], for account: UUID) throws {
        guard !values.isEmpty else { return try removeSecret(for: account) }
        guard let encoded = String(bytes: try JSONEncoder().encode(values), encoding: .utf8) else {
            throw StoreError.invalidEncoding
        }
        try setSecret(encoded, for: account)
    }

    // MARK: - Legacy login.keychain-db helpers

    private func hasLegacyKeychainSecret(for account: String) throws -> Bool {
        let status = SecItemCopyMatching(
            query(for: account, returningData: false) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
        return true
    }

    private func readLegacyKeychainSecret(for account: String) throws -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(
            query(for: account, returningData: true) as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            if cachesInMemory, status == errSecUserCanceled || status == errSecAuthFailed {
                KeychainSecretMemoryCache.shared.set(.denied(status), service: service, account: account)
            }
            throw StoreError.keychain(status)
        }
        guard let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw StoreError.invalidEncoding
        }
        return secret
    }

    private func migrateLegacyKeychainSecretIfPresent(for account: String) throws -> String? {
        guard try hasLegacyKeychainSecret(for: account) else { return nil }
        guard let legacy = try readLegacyKeychainSecret(for: account) else { return nil }
        // Seal locally and drop the legacy ACL-bound entry so future updates/launches never re-prompt.
        try SealedSecretVault.shared.setSecret(
            legacy, service: service, account: account, isTestStore: false
        )
        _ = SecItemDelete(query(for: account, returningData: false) as CFDictionary)
        return legacy
    }

    private func query(for account: UUID, returningData: Bool) -> [String: Any] {
        query(for: account.uuidString, returningData: returningData)
    }

    private func query(for account: String, returningData: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if returningData {
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
        }
        return query
    }

    /// Uses Apple-team Keychain ACLs only when an Apple Developer / Team ID certificate signs the binary.
    /// Self-signed or ad-hoc builds (`TeamIdentifier == nil`) cannot satisfy persistent Keychain ACLs
    /// across app rebuilds or fresh Mac installs, so they seal secrets locally via `AES.GCM`.
    private static func prefersSealedLocalVault(isTestStore: Bool) -> Bool {
        if isTestStore { return true }
        return !hasAppleTeamSigningIdentity
    }

    private static let hasAppleTeamSigningIdentity: Bool = {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else {
            return false
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else {
            return false
        }
        var signingInfo: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, infoFlags, &signingInfo) == errSecSuccess,
              let info = signingInfo as? [String: Any],
              let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        else {
            return false
        }
        return !teamID.isEmpty
    }()
}

/// Device-bound `AES.GCM` encrypted vault (`0600`, excluded from backup) for self-signed / ad-hoc builds.
private final class SealedSecretVault: @unchecked Sendable {
    private struct Envelope: Codable {
        var version: Int
        var salt: Data
        var sealedRecords: Data
    }

    static let shared = SealedSecretVault()

    private let lock = NSLock()
    private var appStore: [String: [String: String]]?
    private var appSalt: Data?
    private var testStore: [String: [String: String]]?
    private var testSalt: Data?

    func secret(service: String, account: String, isTestStore: Bool) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let (store, _) = try loadLocked(isTestStore: isTestStore)
        return store[service]?[account]
    }

    func hasSecret(service: String, account: String, isTestStore: Bool) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let (store, _) = try loadLocked(isTestStore: isTestStore)
        return store[service]?[account] != nil
    }

    func setSecret(_ secret: String, service: String, account: String, isTestStore: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        var (store, salt) = try loadLocked(isTestStore: isTestStore)
        var scoped = store[service] ?? [:]
        scoped[account] = secret
        store[service] = scoped
        try saveLocked(store: store, salt: salt, isTestStore: isTestStore)
    }

    func removeSecret(service: String, account: String, isTestStore: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        var (store, salt) = try loadLocked(isTestStore: isTestStore)
        guard store[service]?[account] != nil else { return }
        store[service]?[account] = nil
        if store[service]?.isEmpty == true { store[service] = nil }
        try saveLocked(store: store, salt: salt, isTestStore: isTestStore)
    }

    func removeAllSecrets(service: String, isTestStore: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        var (store, salt) = try loadLocked(isTestStore: isTestStore)
        guard store[service] != nil else { return }
        store[service] = nil
        try saveLocked(store: store, salt: salt, isTestStore: isTestStore)
    }

    private func loadLocked(isTestStore: Bool) throws -> ([String: [String: String]], Data) {
        if isTestStore, let cached = testStore, let salt = testSalt {
            return (cached, salt)
        }
        if !isTestStore, let cached = appStore, let salt = appSalt {
            return (cached, salt)
        }

        let fileURL = vaultURL(isTestStore: isTestStore)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            var saltBytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
            let freshSalt = Data(saltBytes)
            if isTestStore {
                testStore = [:]
                testSalt = freshSalt
            } else {
                appStore = [:]
                appSalt = freshSalt
            }
            return ([:], freshSalt)
        }

        let raw = try Data(contentsOf: fileURL)
        let envelope = try JSONDecoder().decode(Envelope.self, from: raw)
        let key = deriveKey(salt: envelope.salt, isTestStore: isTestStore)
        let sealedBox = try AES.GCM.SealedBox(combined: envelope.sealedRecords)
        let plaintext = try AES.GCM.open(sealedBox, using: key)
        let decoded = try JSONDecoder().decode([String: [String: String]].self, from: plaintext)

        if isTestStore {
            testStore = decoded
            testSalt = envelope.salt
        } else {
            appStore = decoded
            appSalt = envelope.salt
        }
        return (decoded, envelope.salt)
    }

    private func saveLocked(
        store: [String: [String: String]],
        salt: Data,
        isTestStore: Bool
    ) throws {
        let fileURL = vaultURL(isTestStore: isTestStore)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let plaintext = try JSONEncoder().encode(store)
        let key = deriveKey(salt: salt, isTestStore: isTestStore)
        guard let combined = try AES.GCM.seal(plaintext, using: key).combined else {
            throw KeychainSecretStore.StoreError.invalidEncoding
        }
        let envelope = Envelope(version: 1, salt: salt, sealedRecords: combined)
        let encoded = try JSONEncoder().encode(envelope)

        let tmpURL = fileURL.appendingPathExtension("tmp-\(UUID().uuidString)")
        let created = FileManager.default.createFile(
            atPath: tmpURL.path,
            contents: encoded,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            throw KeychainSecretStore.StoreError.invalidEncoding
        }
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutableTmp = tmpURL
        try? mutableTmp.setResourceValues(rv)

        if rename(tmpURL.path, fileURL.path) != 0 {
            try? FileManager.default.removeItem(at: tmpURL)
            throw KeychainSecretStore.StoreError.invalidEncoding
        }
        var mutableFile = fileURL
        try? mutableFile.setResourceValues(rv)

        if isTestStore {
            testStore = store
            testSalt = salt
        } else {
            appStore = store
            appSalt = salt
        }
    }

    private func vaultURL(isTestStore: Bool) -> URL {
        if isTestStore {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "szcast-test-vault-\(ProcessInfo.processInfo.processIdentifier).sealed"
                )
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast"
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleID, isDirectory: true)
        return support.appendingPathComponent(".secrets.sealed", isDirectory: false)
    }

    private func deriveKey(salt: Data, isTestStore: Bool) -> SymmetricKey {
        let deviceID = Self.hardwarePlatformUUID() ?? NSUserName()
        let bundleID = isTestStore
            ? "com.sauravsz.szcast.tests"
            : (Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast")
        let material = Data("\(deviceID)\u{1F}\(bundleID)".utf8)
        let ikm = SymmetricKey(data: material)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Data("com.sauravsz.szcast.sealed-secrets.v1".utf8),
            outputByteCount: 32
        )
    }

    private static func hardwarePlatformUUID() -> String? {
        let matching = IOServiceMatching("IOPlatformExpertDevice")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(
            service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? String
    }
}

/// Process-local Keychain read cache keeping repeated SwiftUI/model-lookup reads from hammering
/// `securityd`, while immediately reflecting writes and deletions made in-process.
private final class KeychainSecretMemoryCache: @unchecked Sendable {
    enum Entry {
        case value(String)
        case missing
        case denied(OSStatus)
    }

    static let shared = KeychainSecretMemoryCache()
    private static let maxEntries = 128

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func get(service: String, account: String) -> Entry? {
        let key = "\(service)\u{1F}\(account)"
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func set(_ entry: Entry, service: String, account: String) {
        let key = "\(service)\u{1F}\(account)"
        lock.lock()
        defer { lock.unlock() }
        if entries.count >= Self.maxEntries, entries[key] == nil {
            entries.removeAll(keepingCapacity: true)
        }
        entries[key] = entry
    }

    func clear(service: String) {
        let prefix = "\(service)\u{1F}"
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
    }
}
