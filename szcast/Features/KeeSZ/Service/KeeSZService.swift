import AppKit
import Foundation
import LocalAuthentication
import Observation
import os

/// Manages native KeeSZ (.kdbx / .kdb) vaults, Touch ID unlock, CRUD, TOTP, and auto-lock.
@MainActor
@Observable
final class KeeSZService {
    enum VaultFilter: Hashable, Sendable {
        case all
        case favorites
        case totp
        case group(UUID, String)
        case recycleBin

        var title: String {
            switch self {
            case .all: String(localized: "All Entries")
            case .favorites: String(localized: "Favorites")
            case .totp: String(localized: "2FA Codes")
            case .group(_, let name): name
            case .recycleBin: String(localized: "Recycle Bin")
            }
        }
    }

    enum KdfPreset: String, CaseIterable, Sendable, Identifiable {
        case argon2idStandard
        case argon2dStandard
        case aesStandard

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .argon2idStandard: String(localized: "Argon2id (Recommended · 64 MiB)")
            case .argon2dStandard: String(localized: "Argon2d (64 MiB)")
            case .aesStandard: String(localized: "AES-KDF (60,000 rounds)")
            }
        }

        func makeConfig() -> KdbxVault.KdfConfig {
            switch self {
            case .argon2idStandard:
                return .defaultArgon2id()
            case .argon2dStandard:
                return .argon2d(
                    salt: KdbxVault.randomBytes(32),
                    memoryBytes: 64 * 1024 * 1024,
                    iterations: 2,
                    parallelism: 2,
                    secretKey: nil,
                    assocData: nil)
            case .aesStandard:
                return .aes(seed: KdbxVault.randomBytes(32), rounds: 60_000, kdbx4: true)
            }
        }
    }

    enum FormMode: Equatable, Sendable {
        case none
        case createVault
        case createEntry
        case editEntry(UUID)
        case createGroup
        case changePassword
    }

    struct GroupSummary: Identifiable, Hashable, Sendable {
        var id: UUID { uuid }
        let uuid: UUID
        let name: String
        let path: String
        let depth: Int
        let isRecycleBin: Bool
        let entryCount: Int
    }

    struct VaultSummary: Equatable, Sendable {
        let databaseName: String
        let formatLabel: String
        let cipherName: String
        let kdfDescription: String
        let groupCount: Int
        let activeEntryCount: Int
        let recycleBinCount: Int
        let historyEntryCount: Int
        let canUpgradeToKdbx4: Bool
    }

    struct CustomFieldDraft: Identifiable, Equatable, Sendable {
        var id: UUID = UUID()
        var key: String
        var value: String
        var isProtected: Bool
    }

    struct EntryDraft: Equatable, Sendable {
        var entryUUID: UUID?
        var groupUUID: UUID
        var title: String
        var username: String
        var password: String
        var url: String
        var notes: String
        var totpInput: String
        var customFields: [CustomFieldDraft]
        var attachments: [KdbxVault.Attachment]
        var tagsText: String
        var isFavorite: Bool
    }

    enum KeeSZError: LocalizedError, Equatable {
        case notConfigured
        case databaseNotFound(String)
        case keyfileNotFound(String)
        case missingPassword
        case incorrectCredentials
        case externalModificationConflict
        case encodingFailed(String)

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return String(localized: "KeeSZ database path is not configured.")
            case .databaseNotFound(let path):
                return String(localized: "Database file not found at: \(path)")
            case .keyfileNotFound(let path):
                return String(localized: "Keyfile not found at: \(path)")
            case .missingPassword:
                return String(localized: "Master password or keyfile is required.")
            case .incorrectCredentials:
                return String(localized: "Incorrect master password or keyfile.")
            case .externalModificationConflict:
                return String(localized: "The database was modified on disk by another app.")
            case .encodingFailed(let msg):
                return msg
            }
        }
    }

    var onHidePalette: (() -> Void)?
    var onShowMessage: ((String) -> Void)?
    var onShowError: ((String) -> Void)?
    var onConfirm: ((String, String, String) async -> Bool)?
    var onVaultLocked: (() -> Void)?
    var onAutofill: ((String, Date?, UInt64) -> Void)?

    var resumedEntry: KeeSZEntry?
    var selectedEntry: KeeSZEntry?
    var entries: [KeeSZEntry] = []
    var filteredEntries: [KeeSZEntry] = []
    private(set) var autofillPicker: AutofillPicker?
    var isLoading: Bool = false
    var isSaving: Bool = false
    var errorMessage: String?
    var isAuthenticatingTouchID: Bool = false
    var touchIDErrorMessage: String?

    var activeFilter: VaultFilter = .all
    var activeFormMode: FormMode = .none
    var editorDraft: EntryDraft?

    var isFormActive: Bool { activeFormMode != .none }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secretStore: KeychainSecretStore
    @ObservationIgnored private let logger = Logger(
        subsystem: "com.sauravsz.szcast", category: "KeeSZ")
    @ObservationIgnored private let databasePathKey = "keesz.databasePath"
    @ObservationIgnored private let keyfilePathKey = "keesz.keyfilePath"
    @ObservationIgnored private let touchIDEnabledKey = "keesz.touchIDEnabled"
    @ObservationIgnored private let autoLockMinutesKey = "keesz.autoLockMinutes"
    @ObservationIgnored private let clearClipboardSecondsKey = "keesz.clearClipboardSeconds"
    @ObservationIgnored private let masterPasswordSecretKey = "masterPassword"

    @ObservationIgnored private var hasStoredPasswordCache: Bool?
    @ObservationIgnored private var sessionPassword: String?
    @ObservationIgnored private var unlockedKeyfileDigest: Data?
    @ObservationIgnored private var unlockedVault: KdbxVault?
    @ObservationIgnored private var lastFileModifiedDate: Date?
    @ObservationIgnored private var touchIDAuthenticated: Bool = false
    @ObservationIgnored private var unlockGeneration: UInt64 = 0
    @ObservationIgnored private var workspaceTokens: [NotificationToken] = []
    @ObservationIgnored private var autoLockTask: Task<Void, Never>?
    @ObservationIgnored var autoLockDeadline: Date?
    @ObservationIgnored private var clipboardClearTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        keychain: KeychainSecretStore = .keeSZSecrets
    ) {
        self.defaults = defaults
        self.secretStore = keychain
        installWorkspaceObservers()
    }

    isolated deinit {
        autoLockTask?.cancel()
        clipboardClearTask?.cancel()
    }

    // MARK: - Settings & Configuration

    var databasePath: String {
        get {
            access(keyPath: \.databasePath)
            return defaults.string(forKey: databasePathKey) ?? ""
        }
        set {
            withMutation(keyPath: \.databasePath) {
                defaults.set(newValue, forKey: databasePathKey)
            }
            lockVault()
        }
    }

    var keyfilePath: String {
        get {
            access(keyPath: \.keyfilePath)
            return defaults.string(forKey: keyfilePathKey) ?? ""
        }
        set {
            withMutation(keyPath: \.keyfilePath) {
                defaults.set(newValue, forKey: keyfilePathKey)
            }
            lockVault()
        }
    }

    var touchIDEnabled: Bool {
        get {
            access(keyPath: \.touchIDEnabled)
            return defaults.bool(forKey: touchIDEnabledKey)
        }
        set {
            withMutation(keyPath: \.touchIDEnabled) {
                defaults.set(newValue, forKey: touchIDEnabledKey)
            }
            if !newValue {
                touchIDAuthenticated = false
            }
        }
    }

    var autoLockMinutes: Int {
        get {
            access(keyPath: \.autoLockMinutes)
            if defaults.object(forKey: autoLockMinutesKey) == nil { return 15 }
            return max(0, defaults.integer(forKey: autoLockMinutesKey))
        }
        set {
            withMutation(keyPath: \.autoLockMinutes) {
                defaults.set(max(0, newValue), forKey: autoLockMinutesKey)
            }
            resetAutoLockTimer()
        }
    }

    var clearClipboardSeconds: Int {
        get {
            access(keyPath: \.clearClipboardSeconds)
            if defaults.object(forKey: clearClipboardSecondsKey) == nil { return 45 }
            return max(0, defaults.integer(forKey: clearClipboardSecondsKey))
        }
        set {
            withMutation(keyPath: \.clearClipboardSeconds) {
                defaults.set(max(0, newValue), forKey: clearClipboardSecondsKey)
            }
        }
    }

    /// Reads or persists the master password in macOS Keychain via KeychainSecretStore.
    var masterPassword: String? {
        get {
            readStoredPassword()
        }
        set {
            if let pwd = newValue, !pwd.isEmpty {
                if writeStoredPassword(pwd) {
                    hasStoredPasswordCache = true
                }
            } else {
                if deleteStoredPassword() {
                    hasStoredPasswordCache = false
                }
            }
            if newValue != sessionPassword {
                lockVault()
            }
        }
    }

    var isConfigured: Bool {
        !databasePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasStoredPassword: Bool {
        if let cached = hasStoredPasswordCache { return cached }
        let exists = (try? secretStore.hasSecret(for: masterPasswordSecretKey)) ?? false
        hasStoredPasswordCache = exists
        return exists
    }

    private func readStoredPassword() -> String? {
        do {
            return try secretStore.secret(for: masterPasswordSecretKey)
        } catch {
            logger.error("Failed to read master password from Keychain: \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    private func writeStoredPassword(_ password: String) -> Bool {
        do {
            try secretStore.setSecret(password, for: masterPasswordSecretKey)
            return true
        } catch {
            logger.error("Failed to store master password in Keychain: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    private func deleteStoredPassword() -> Bool {
        do {
            try secretStore.removeSecret(for: masterPasswordSecretKey)
            return true
        } catch {
            logger.error("Failed to remove master password from Keychain: \(error.localizedDescription)")
            return false
        }
    }

    var storedPasswordCount: Int {
        hasStoredPassword ? 1 : 0
    }

    func clearStoredPassword() {
        masterPassword = nil
    }

    var hasKeyfile: Bool {
        !keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isTouchIDAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    var isSessionUnlocked: Bool {
        unlockedVault != nil
    }

    var requiresTouchIDUnlock: Bool {
        touchIDEnabled && hasStoredPassword && !isSessionUnlocked && !touchIDAuthenticated
    }

    var isUnlocked: Bool {
        unlockedVault != nil
    }

    // MARK: - Vault Overview & Filtering

    var activeEntries: [KeeSZEntry] {
        entries.filter { !Self.isRecycleBinPath($0.path, group: $0.group) && !$0.isInRecycleBin }
    }

    var recycleBinEntries: [KeeSZEntry] {
        entries.filter { $0.isInRecycleBin || Self.isRecycleBinPath($0.path, group: $0.group) }
    }

    var favoriteEntries: [KeeSZEntry] {
        activeEntries.filter(\.isFavorite)
    }

    var totpEntries: [KeeSZEntry] {
        activeEntries.filter { $0.totpConfig != nil }
    }

    var groupSummaries: [GroupSummary] {
        guard let vault = unlockedVault else { return [] }
        let allEntries = entries
        return vault.groupTreeSummaries().map { item in
            let count = allEntries.filter { entry in
                if item.isRecycleBin {
                    return entry.isInRecycleBin
                }
                return !entry.isInRecycleBin && entry.groupUUID == item.uuid
            }.count
            return GroupSummary(
                uuid: item.uuid,
                name: item.name,
                path: item.path,
                depth: item.depth,
                isRecycleBin: item.isRecycleBin,
                entryCount: count)
        }
    }

    var vaultSummary: VaultSummary? {
        guard let vault = unlockedVault else { return nil }
        let fmtLabel = switch vault.format {
        case .kdbx4: "KDBX 4.\(vault.versionMinor)"
        case .kdbx3: "KDBX 3.\(vault.versionMinor)"
        case .kdb1: "KDB 1.x (Legacy)"
        }
        let historyTotal = countHistoryEntries(in: vault.rootGroup)
        let dbTitle = vault.metadata.databaseName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = URL(fileURLWithPath: databasePath).deletingPathExtension().lastPathComponent
        let resolvedName = (dbTitle?.isEmpty == false ? dbTitle : nil) ?? fallbackName
        return VaultSummary(
            databaseName: resolvedName.isEmpty ? "KeeSZ Vault" : resolvedName,
            formatLabel: fmtLabel,
            cipherName: vault.cipher.displayName,
            kdfDescription: vault.kdf.displayName,
            groupCount: vault.groupTreeSummaries().count,
            activeEntryCount: activeEntries.count,
            recycleBinCount: recycleBinEntries.count,
            historyEntryCount: historyTotal,
            canUpgradeToKdbx4: vault.format != .kdbx4)
    }

    func entries(matchingFilter filter: VaultFilter) -> [KeeSZEntry] {
        switch filter {
        case .all:
            return activeEntries
        case .favorites:
            return favoriteEntries
        case .totp:
            return totpEntries
        case .group(let groupUUID, _):
            guard let vault = unlockedVault else { return [] }
            let subtreeIDs = collectSubtreeGroupUUIDs(root: vault.rootGroup, target: groupUUID)
            return activeEntries.filter { entry in
                guard let gID = entry.groupUUID else { return false }
                return subtreeIDs.contains(gID)
            }
        case .recycleBin:
            return recycleBinEntries
        }
    }

    // MARK: - Unlock & Lock

    func unlockWithSessionPassword(_ password: String, saveToKeychain: Bool) {
        sessionPassword = password
        errorMessage = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await unlock(password: password, saveToKeychain: saveToKeychain)
            if !ok, sessionPassword == password {
                sessionPassword = nil
            }
        }
    }

    func lockVault() {
        unlockGeneration &+= 1
        autofillPicker = nil
        sessionPassword = nil
        unlockedKeyfileDigest = nil
        unlockedVault = nil
        touchIDAuthenticated = false
        entries = []
        filteredEntries = []
        selectedEntry = nil
        resumedEntry = nil
        editorDraft = nil
        activeFormMode = .none
        activeFilter = .all
        lastFileModifiedDate = nil
        isLoading = false
        errorMessage = nil
        autoLockTask?.cancel()
        autoLockTask = nil
        autoLockDeadline = nil
        onVaultLocked?()
    }

    func authenticateWithTouchID() async -> Bool {
        if isUnlocked { return true }
        guard touchIDEnabled, hasStoredPassword else {
            return false
        }
        guard !isAuthenticatingTouchID else { return false }
        isAuthenticatingTouchID = true
        touchIDErrorMessage = nil
        defer { isAuthenticatingTouchID = false }

        let context = LAContext()
        context.localizedFallbackTitle = String(localized: "Use Master Password")
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
        else {
            touchIDErrorMessage = authError?.localizedDescription
                ?? String(localized: "Touch ID is not available.")
            return false
        }

        do {
            let reason = String(localized: "Unlock KeeSZ Vault")
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            if success {
                guard let stored = masterPassword, !stored.isEmpty else {
                    touchIDErrorMessage = String(localized: "No master password saved in Keychain.")
                    return false
                }
                touchIDAuthenticated = true
                return await unlock(password: stored, saveToKeychain: false)
            }
            return false
        } catch let error as LAError {
            if error.code != .userCancel && error.code != .appCancel {
                touchIDErrorMessage = error.localizedDescription
            }
            return false
        } catch {
            touchIDErrorMessage = error.localizedDescription
            return false
        }
    }

    func ensureUnlockedIfPossible() async {
        if isUnlocked { return }
        guard isConfigured else { return }
        if touchIDEnabled && hasStoredPassword && !touchIDAuthenticated {
            _ = await authenticateWithTouchID()
            return
        }
        if !touchIDEnabled && !hasStoredPassword && !hasKeyfile {
            return
        }
        if touchIDEnabled && hasStoredPassword && touchIDAuthenticated,
           let stored = masterPassword, !stored.isEmpty {
            _ = await unlock(password: stored, saveToKeychain: false)
        } else if hasKeyfile && (sessionPassword == nil) && !hasStoredPassword && !touchIDEnabled {
            _ = await unlock(password: "", saveToKeychain: false)
        }
    }

    func loadEntries() async {
        if let pwd = sessionPassword {
            _ = await unlock(password: pwd, saveToKeychain: false)
            return
        }
        if touchIDEnabled && hasStoredPassword && touchIDAuthenticated, let stored = masterPassword {
            _ = await unlock(password: stored, saveToKeychain: false)
            return
        }
        if hasKeyfile && !hasStoredPassword {
            _ = await unlock(password: "", saveToKeychain: false)
            return
        }
        if !isUnlocked {
            errorMessage = KeeSZError.missingPassword.errorDescription
        }
    }

    @discardableResult
    func unlock(password: String, saveToKeychain: Bool = false) async -> Bool {
        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !db.isEmpty else {
            errorMessage = KeeSZError.notConfigured.errorDescription
            return false
        }
        guard FileManager.default.fileExists(atPath: db) else {
            errorMessage = KeeSZError.databaseNotFound(db).errorDescription
            return false
        }

        let kfPath = keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kfPath.isEmpty && !FileManager.default.fileExists(atPath: kfPath) {
            errorMessage = KeeSZError.keyfileNotFound(kfPath).errorDescription
            return false
        }

        let effectivePassword: String? = password.isEmpty ? nil : password
        if effectivePassword == nil && kfPath.isEmpty {
            errorMessage = KeeSZError.missingPassword.errorDescription
            return false
        }

        let gen = unlockGeneration &+ 1
        unlockGeneration = gen
        isLoading = true
        errorMessage = nil

        let dbURL = URL(fileURLWithPath: db)
        let kfURL = kfPath.isEmpty ? nil : URL(fileURLWithPath: kfPath)

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try Self.readDatabaseFile(
                    dbURL: dbURL, keyfileURL: kfURL, password: effectivePassword)
            }.value

            guard unlockGeneration == gen else { return false }

            unlockedVault = result.vault
            unlockedKeyfileDigest = result.keyfileDigest
            sessionPassword = password
            lastFileModifiedDate = result.modifiedDate
            applyVaultSnapshot(result.vault)

            if saveToKeychain, !password.isEmpty {
                if writeStoredPassword(password) {
                    hasStoredPasswordCache = true
                }
            }

            isLoading = false
            resetAutoLockTimer()
            return true
        } catch {
            guard unlockGeneration == gen else { return false }
            isLoading = false
            unlockedVault = nil
            unlockedKeyfileDigest = nil
            entries = []
            filteredEntries = []
            touchIDAuthenticated = false
            if case KdbxCodec.CodecError.incorrectCredentials = error {
                errorMessage = KeeSZError.incorrectCredentials.errorDescription
            } else {
                errorMessage = error.localizedDescription
            }
            logger.error("Failed to unlock database: \(error.localizedDescription)")
            return false
        }
    }

    func reloadFromDisk() async -> Bool {
        let pwd = sessionPassword ?? (touchIDAuthenticated ? masterPassword : nil) ?? ""
        return await unlock(password: pwd, saveToKeychain: false)
    }

    // MARK: - Search & Queries

    static func isRecycleBinPath(_ path: String, group: String? = nil) -> Bool {
        let segments = path.split(separator: "/").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if segments.contains("recycle bin") || segments.contains("trash") {
            return true
        }
        if let group {
            let groupParts = group.split(separator: "/").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            if groupParts.contains("recycle bin") || groupParts.contains("trash") {
                return true
            }
        }
        return false
    }

    func setAutofillPicker(_ state: AutofillPicker?) {
        guard state != autofillPicker else { return }
        let finishingDetection = autofillPicker == .resolving && state != nil
        autofillPicker = state
        if !finishingDetection {
            resumedEntry = nil
            selectedEntry = nil
        }
        filteredEntries = searchResults(query: "")
    }

    var isPickingLogin: Bool { autofillPicker != nil && resumedEntry == nil }

    func additionalAutofillSites(for entry: KeeSZEntry) -> [String] {
        entry.customFields.compactMap { field in
            guard !field.isProtected, AutofillSiteField.isSite(field.key),
                  let url = URL(string: field.value), AutofillDestination.origin(url) == field.value else { return nil }
            return field.value
        }
    }

    func autofillURLs(for entry: KeeSZEntry) -> [String] {
        [entry.url] + additionalAutofillSites(for: entry)
    }

    func matchesAutofill(_ entry: KeeSZEntry, at destination: AutofillDestination) -> Bool {
        guard !entry.isInRecycleBin, !Self.isRecycleBinPath(entry.path, group: entry.group),
              !entry.password.isEmpty else { return false }
        return destination.accepts(entry.url.trimmingCharacters(in: .whitespacesAndNewlines), match: nil)
            || additionalAutofillSites(for: entry).contains { destination.accepts($0, match: nil) }
    }

    func shouldFill(_ entry: KeeSZEntry) -> Bool {
        guard let destination = autofillPicker?.destination else { return false }
        return matchesAutofill(entry, at: destination)
    }

    func activateSuggestion(_ entry: KeeSZEntry) {
        enforceAutoLockDeadlineIfNeeded()
        guard isPickingLogin, isUnlocked, !isFormActive,
              let live = activeEntries.first(where: { $0.id == entry.id }),
              live.lastModificationTime == entry.lastModificationTime else { return }
        selectedEntry = live
        if shouldFill(live) {
            requestAutofill(for: live)
        } else {
            recordActivity()
            resumedEntry = live
        }
    }

    func editAddingSite(_ site: String, id: String, modified: Date?) {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isFormActive, !isSaving, !isLoading,
              autofillPicker?.webOrigin == site, resumedEntry?.id == id,
              let live = activeEntries.first(where: { $0.id == id }), live.lastModificationTime == modified,
              !shouldFill(live), !live.password.isEmpty else { return }
        beginEditEntry(live)
        guard var draft = editorDraft, draft.entryUUID?.uuidString == live.uuid else { return }
        if draft.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.url = site
        } else {
            let key = AutofillSiteField.nextKey(used: draft.customFields.map(\.key))
            draft.customFields.append(CustomFieldDraft(key: key, value: site, isProtected: false))
        }
        editorDraft = draft
    }

    func requestAutofill(for entry: KeeSZEntry) {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isFormActive,
              let live = entries.first(where: { $0.id == entry.id }),
              !live.isInRecycleBin, !Self.isRecycleBinPath(live.path, group: live.group),
              !live.password.isEmpty else { return }
        recordActivity()
        onAutofill?(live.id, live.lastModificationTime, unlockGeneration)
    }

    func authorizedEntry(
        id: String,
        modified: Date?,
        generation: UInt64,
        destination: AutofillDestination
    ) -> KeeSZEntry? {
        enforceAutoLockDeadlineIfNeeded()
        guard unlockGeneration == generation, isUnlocked, !isFormActive,
              let entry = entries.first(where: { $0.id == id }),
              entry.lastModificationTime == modified,
              matchesAutofill(entry, at: destination) else { return nil }
        return entry
    }

    func filterEntries(query: String) {
        recordActivity()
        filteredEntries = searchResults(query: query)
    }

    func searchResults(query rawQuery: String) -> [KeeSZEntry] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = autofillPicker == nil ? entries(matchingFilter: activeFilter) : activeEntries.filter { !$0.password.isEmpty }
        if !query.isEmpty {
            list = list.filter { entry in
                entry.title.localizedCaseInsensitiveContains(query)
                    || entry.path.localizedCaseInsensitiveContains(query)
                    || (entry.group?.localizedCaseInsensitiveContains(query) ?? false)
                    || entry.username.localizedCaseInsensitiveContains(query)
                    || entry.url.localizedCaseInsensitiveContains(query)
                    || entry.tags.contains { $0.localizedCaseInsensitiveContains(query) }
                    || additionalAutofillSites(for: entry).contains { $0.localizedCaseInsensitiveContains(query) }
            }
        }
        guard let autofillPicker else { return list }
        return autofillPicker.results(list, query: query) { matchesAutofill($0, at: $1) }
    }

    func cachedEntry(for path: String) -> KeeSZEntry? {
        entries.first { $0.path == path }
    }

    func entry(withUUID uuidString: String?) -> KeeSZEntry? {
        guard let uuidString else { return nil }
        return entries.first { $0.uuid == uuidString }
    }

    func fullEntry(uuid: UUID) -> KdbxVault.Entry? {
        unlockedVault?.findEntry(uuid: uuid)?.entry
    }

    func fetchEntryDetails(entryPath: String) async throws -> KeeSZEntry {
        guard isUnlocked else { throw KeeSZError.missingPassword }
        guard let match = entries.first(where: { $0.path == entryPath }) else {
            throw KeeSZError.databaseNotFound(entryPath)
        }
        selectedEntry = match
        return match
    }

    func totpToken(for entry: KeeSZEntry, at date: Date = Date()) -> TOTPEngine.TokenInfo? {
        guard let cfg = entry.totpConfig else { return nil }
        return KdbxTotpParser.tokenInfo(for: cfg, at: date)
    }

    func fetchTOTP(entryPath: String) async throws -> String {
        guard isUnlocked else { throw KeeSZError.missingPassword }
        guard let match = entries.first(where: { $0.path == entryPath }),
              let cfg = match.totpConfig else {
            throw KeeSZError.encodingFailed(
                String(localized: "No 2FA code configured for \(entryPath)."))
        }
        return KdbxTotpParser.tokenInfo(for: cfg).currentCode
    }

    // MARK: - Vault Creation & Keyfiles

    func beginCreateVaultFlow() {
        activeFormMode = .createVault
    }

    func cancelFormFlow() {
        editorDraft = nil
        activeFormMode = .none
    }

    @discardableResult
    func createVault(
        at url: URL,
        name: String,
        password: String,
        cipher: KdbxVault.Cipher = .aes256,
        kdfPreset: KdfPreset = .argon2idStandard,
        keyfileURL: URL? = nil,
        storeInKeychain: Bool = false
    ) async -> Bool {
        let trimmedPass = password
        guard !trimmedPass.isEmpty || keyfileURL != nil else {
            errorMessage = KeeSZError.missingPassword.errorDescription
            onShowError?(KeeSZError.missingPassword.localizedDescription)
            return false
        }

        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            var vault = KdbxVault.createNew(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                cipher: cipher,
                kdf: kdfPreset.makeConfig())

            var starter = KdbxVault.Entry(
                title: "Welcome to KeeSZ",
                username: "example@domain.com",
                password: KdbxPasswordGenerator.generate(config: .init(mode: .random, length: 20)),
                url: "https://example.com",
                notes: String(localized: "Sample entry — edit or delete anytime."))
            starter.iconId = 0
            vault.addEntry(starter, toGroupUUID: vault.rootGroup.uuid)

            let kfDigest: Data? = try keyfileURL.map { try KdbxKeyFile.digest(fromFileAt: $0) }
            let vaultSnapshot = vault
            let encoded = try await Task.detached(priority: .userInitiated) {
                try KdbxCodec.write(
                    vault: vaultSnapshot,
                    password: trimmedPass.isEmpty ? nil : trimmedPass,
                    keyFileData: kfDigest)
            }.value

            try Self.writeAtomically(encoded, to: url, createBackup: false)
            let modDate = Self.modificationDate(at: url)

            withMutation(keyPath: \.databasePath) {
                defaults.set(url.path, forKey: databasePathKey)
            }
            withMutation(keyPath: \.keyfilePath) {
                defaults.set(keyfileURL?.path ?? "", forKey: keyfilePathKey)
            }

            if storeInKeychain, !trimmedPass.isEmpty {
                if writeStoredPassword(trimmedPass) {
                    hasStoredPasswordCache = true
                }
            }

            unlockedVault = vaultSnapshot
            unlockedKeyfileDigest = kfDigest
            sessionPassword = trimmedPass
            touchIDAuthenticated = true
            lastFileModifiedDate = modDate
            activeFormMode = .none
            activeFilter = .all
            applyVaultSnapshot(vaultSnapshot)
            resetAutoLockTimer()
            onShowMessage?(String(localized: "Created KeeSZ database"))
            return true
        } catch {
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            logger.error("Failed to create vault: \(error.localizedDescription)")
            return false
        }
    }

    func generateKeyfile(at url: URL, attachToCurrentConfig: Bool = true) throws {
        let (_, xmlData) = KdbxKeyFile.generateV2Xml()
        try Self.writeAtomically(xmlData, to: url, createBackup: false)
        if attachToCurrentConfig {
            withMutation(keyPath: \.keyfilePath) {
                defaults.set(url.path, forKey: keyfilePathKey)
            }
        }
        onShowMessage?(String(localized: "Generated keyfile"))
    }

    // MARK: - Entry CRUD & Organization

    func beginCreateEntry() {
        guard let vault = unlockedVault else { return }
        let targetGroup: UUID = if case .group(let gUUID, _) = activeFilter {
            gUUID
        } else {
            vault.rootGroup.uuid
        }
        editorDraft = EntryDraft(
            entryUUID: nil,
            groupUUID: targetGroup,
            title: "",
            username: vault.metadata.defaultUserName ?? "",
            password: "",
            url: "",
            notes: "",
            totpInput: "",
            customFields: [],
            attachments: [],
            tagsText: "",
            isFavorite: activeFilter == .favorites)
        activeFormMode = .createEntry
    }

    func beginEditEntry(_ entry: KeeSZEntry) {
        guard let vault = unlockedVault,
              let uuidStr = entry.uuid,
              let entryUUID = UUID(uuidString: uuidStr),
              let located = vault.findEntry(uuid: entryUUID) else {
            return
        }
        let full = located.entry
        let totpValue = extractEditableTotpInput(from: full)
        let skippedKeys: Set<String> = [
            "otp", "TOTP Seed", "TOTP Settings", "TimeOtp-Secret-Base32",
            "TimeOtp-Secret-Hex", "TimeOtp-Secret", "TimeOtp-Length",
            "TimeOtp-Period", "TimeOtp-Algorithm"
        ]
        let extraFields = full.customFields.compactMap { field -> CustomFieldDraft? in
            if skippedKeys.contains(field.key) { return nil }
            return CustomFieldDraft(key: field.key, value: field.value, isProtected: field.isProtected)
        }
        let nonFavTags = full.tags.filter {
            $0.caseInsensitiveCompare(KdbxVault.Entry.favoriteTag) != .orderedSame
        }
        editorDraft = EntryDraft(
            entryUUID: entryUUID,
            groupUUID: located.groupUUID,
            title: full.title,
            username: full.username,
            password: full.password,
            url: full.url,
            notes: full.notes,
            totpInput: totpValue,
            customFields: extraFields,
            attachments: full.attachments,
            tagsText: nonFavTags.joined(separator: ", "),
            isFavorite: full.isFavorite)
        activeFormMode = .editEntry(entryUUID)
    }

    @discardableResult
    func saveEntryDraft(_ draft: EntryDraft) async -> KeeSZEntry? {
        guard var vault = unlockedVault else { return nil }
        recordActivity()

        let now = Date()
        var modelEntry: KdbxVault.Entry
        if let existingUUID = draft.entryUUID,
           let located = vault.findEntry(uuid: existingUUID) {
            modelEntry = located.entry
        } else {
            modelEntry = KdbxVault.Entry(now: now)
        }

        let cleanTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        modelEntry.title = cleanTitle.isEmpty ? String(localized: "Untitled") : cleanTitle
        modelEntry.username = draft.username
        modelEntry.password = draft.password
        modelEntry.url = draft.url
        modelEntry.notes = draft.notes
        modelEntry.attachments = draft.attachments

        var tags = draft.tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter {
                !$0.isEmpty && $0.caseInsensitiveCompare(KdbxVault.Entry.favoriteTag) != .orderedSame
            }
        if draft.isFavorite {
            tags.append(KdbxVault.Entry.favoriteTag)
        }
        modelEntry.tags = tags

        var updatedFields: [KdbxVault.StringField] = [
            .init(key: "Title", value: modelEntry.title, isProtected: false),
            .init(key: "UserName", value: modelEntry.username, isProtected: false),
            .init(key: "Password", value: modelEntry.password, isProtected: true),
            .init(key: "URL", value: modelEntry.url, isProtected: false),
            .init(key: "Notes", value: modelEntry.notes, isProtected: false)
        ]

        let cleanedTotp = draft.totpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedTotp.isEmpty {
            let otpValue: String = if cleanedTotp.lowercased().hasPrefix("otpauth://") {
                cleanedTotp
            } else if let parsed = KdbxTotpParser.parseUserInput(cleanedTotp) {
                parsed.otpAuthURI(issuer: modelEntry.title, account: modelEntry.username)
            } else {
                cleanedTotp
            }
            updatedFields.append(.init(key: "otp", value: otpValue, isProtected: true))
        }

        for field in draft.customFields {
            let key = field.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !KdbxVault.Entry.reservedKeys.contains(key) else { continue }
            updatedFields.append(
                .init(key: key, value: field.value, isProtected: field.isProtected))
        }
        modelEntry.fields = updatedFields

        if draft.entryUUID != nil {
            vault.updateEntry(modelEntry, saveHistory: true, targetGroupUUID: draft.groupUUID, now: now)
        } else {
            vault.addEntry(modelEntry, toGroupUUID: draft.groupUUID, now: now)
        }

        guard await commitVaultMutation(vault) else { return nil }
        editorDraft = nil
        activeFormMode = .none
        let updated = entries.first { $0.uuid == modelEntry.uuid.uuidString }
        selectedEntry = updated
        resumedEntry = updated
        onShowMessage?(draft.entryUUID == nil ? String(localized: "Entry created") : String(localized: "Entry saved"))
        return updated
    }

    @discardableResult
    func toggleFavorite(entry: KeeSZEntry) async -> Bool {
        guard var vault = unlockedVault,
              let uuidStr = entry.uuid,
              let uuid = UUID(uuidString: uuidStr),
              let located = vault.findEntry(uuid: uuid) else {
            return false
        }
        var updated = located.entry
        updated.setFavorite(!updated.isFavorite)
        vault.updateEntry(updated, saveHistory: false)
        guard await commitVaultMutation(vault) else { return false }
        refreshSelection(uuid: uuid)
        return true
    }

    @discardableResult
    func duplicateEntry(_ entry: KeeSZEntry) async -> KeeSZEntry? {
        guard var vault = unlockedVault,
              let uuidStr = entry.uuid,
              let uuid = UUID(uuidString: uuidStr),
              let located = vault.findEntry(uuid: uuid) else {
            return nil
        }
        var copy = located.entry
        copy.uuid = UUID()
        copy.history = []
        copy.title = "\(located.entry.title) Copy"
        vault.addEntry(copy, toGroupUUID: located.groupUUID)
        guard await commitVaultMutation(vault) else { return nil }
        let created = entries.first { $0.uuid == copy.uuid.uuidString }
        selectedEntry = created
        onShowMessage?(String(localized: "Entry duplicated"))
        return created
    }

    @discardableResult
    func moveEntry(_ entry: KeeSZEntry, toGroupUUID groupUUID: UUID) async -> Bool {
        guard var vault = unlockedVault,
              let uuidStr = entry.uuid,
              let uuid = UUID(uuidString: uuidStr),
              let located = vault.findEntry(uuid: uuid) else {
            return false
        }
        vault.updateEntry(located.entry, saveHistory: false, targetGroupUUID: groupUUID)
        guard await commitVaultMutation(vault) else { return false }
        refreshSelection(uuid: uuid)
        onShowMessage?(String(localized: "Entry moved"))
        return true
    }

    @discardableResult
    func recycleOrDeleteEntry(_ entry: KeeSZEntry, confirmPermanent: Bool = true) async -> Bool {
        guard var vault = unlockedVault,
              let uuidStr = entry.uuid,
              let uuid = UUID(uuidString: uuidStr),
              let located = vault.findEntry(uuid: uuid) else {
            return false
        }
        let willDeletePermanently = located.inRecycleBin || !vault.metadata.recycleBinEnabled
        if willDeletePermanently && confirmPermanent, let onConfirm {
            let ok = await onConfirm(
                String(localized: "Delete Entry Permanently?"),
                String(localized: "\"\(entry.title)\" will be permanently removed from your database."),
                String(localized: "Delete Forever"))
            if !ok { return false }
        }

        guard vault.recycleOrDeleteEntry(uuid: uuid) else { return false }
        guard await commitVaultMutation(vault) else { return false }
        if selectedEntry?.uuid == entry.uuid {
            selectedEntry = nil
            resumedEntry = nil
        }
        onShowMessage?(
            willDeletePermanently
                ? String(localized: "Entry permanently deleted")
                : String(localized: "Moved to Recycle Bin"))
        return true
    }

    @discardableResult
    func restoreEntry(_ entry: KeeSZEntry) async -> Bool {
        guard var vault = unlockedVault,
              let uuidStr = entry.uuid,
              let uuid = UUID(uuidString: uuidStr) else {
            return false
        }
        guard vault.restoreEntryFromRecycleBin(uuid: uuid) else { return false }
        guard await commitVaultMutation(vault) else { return false }
        refreshSelection(uuid: uuid)
        onShowMessage?(String(localized: "Entry restored"))
        return true
    }

    @discardableResult
    func emptyRecycleBin(confirmFirst: Bool = true) async -> Bool {
        guard var vault = unlockedVault else { return false }
        let count = recycleBinEntries.count
        guard count > 0 else { return false }
        if confirmFirst, let onConfirm {
            let ok = await onConfirm(
                String(localized: "Empty Recycle Bin?"),
                String(localized: "\(count) items will be permanently deleted."),
                String(localized: "Empty Recycle Bin"))
            if !ok { return false }
        }
        vault.emptyRecycleBin()
        guard await commitVaultMutation(vault) else { return false }
        if selectedEntry?.isInRecycleBin == true {
            selectedEntry = nil
            resumedEntry = nil
        }
        onShowMessage?(String(localized: "Recycle Bin emptied"))
        return true
    }

    @discardableResult
    func restoreHistoryVersion(entryUUID: UUID, historyIndex: Int) async -> Bool {
        guard var vault = unlockedVault else { return false }
        guard vault.restoreHistoryEntry(entryUUID: entryUUID, historyIndex: historyIndex) else {
            return false
        }
        guard await commitVaultMutation(vault) else { return false }
        refreshSelection(uuid: entryUUID)
        onShowMessage?(String(localized: "Restored previous version"))
        return true
    }

    @discardableResult
    func createGroup(name: String, parentUUID: UUID? = nil) async -> UUID? {
        guard var vault = unlockedVault else { return nil }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let newID = vault.addGroup(name: clean, parentUUID: parentUUID)
        guard await commitVaultMutation(vault) else { return nil }
        if activeFormMode == .createGroup {
            activeFormMode = .none
        }
        activeFilter = .group(newID, clean)
        onShowMessage?(String(localized: "Folder \"\(clean)\" created"))
        return newID
    }

    @discardableResult
    func renameGroup(uuid: UUID, name: String) async -> Bool {
        guard var vault = unlockedVault else { return false }
        guard vault.renameGroup(uuid: uuid, name: name) else { return false }
        guard await commitVaultMutation(vault) else { return false }
        if case .group(uuid, _) = activeFilter {
            activeFilter = .group(uuid, name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        onShowMessage?(String(localized: "Folder renamed"))
        return true
    }

    // MARK: - Attachments & Backup

    func exportAttachment(entryUUID: UUID, index: Int, to url: URL) throws {
        guard let full = fullEntry(uuid: entryUUID),
              full.attachments.indices.contains(index) else {
            throw KeeSZError.databaseNotFound("Attachment")
        }
        try Self.writeAtomically(full.attachments[index].data, to: url, createBackup: false)
        onShowMessage?(String(localized: "Attachment saved"))
    }

    func exportBackupCopy(to url: URL) throws {
        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !db.isEmpty, FileManager.default.fileExists(atPath: db) else {
            throw KeeSZError.databaseNotFound(db)
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: db))
        try Self.writeAtomically(data, to: url, createBackup: false)
        onShowMessage?(String(localized: "Backup saved"))
    }

    // MARK: - Vault Encryption & Credentials

    @discardableResult
    func changeMasterCredentials(
        newPassword: String,
        newKeyfilePath: String?,
        clearKeyfile: Bool
    ) async -> Bool {
        guard let vault = unlockedVault else { return false }
        let nextKfPath: String = if clearKeyfile {
            ""
        } else if let newKeyfilePath {
            newKeyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard !newPassword.isEmpty || !nextKfPath.isEmpty else {
            onShowError?(KeeSZError.missingPassword.localizedDescription)
            return false
        }

        var updatedVault = vault
        updatedVault.metadata.masterKeyChanged = Date()

        do {
            let kfDigest: Data? = nextKfPath.isEmpty
                ? nil
                : try KdbxKeyFile.digest(fromFileAt: URL(fileURLWithPath: nextKfPath))

            let saved = await commitVaultMutation(
                updatedVault,
                overridePassword: newPassword,
                overrideKeyfileDigest: .some(kfDigest))
            guard saved else { return false }

            withMutation(keyPath: \.keyfilePath) {
                defaults.set(nextKfPath, forKey: keyfilePathKey)
            }
            if hasStoredPassword || touchIDEnabled, !newPassword.isEmpty {
                if writeStoredPassword(newPassword) {
                    hasStoredPasswordCache = true
                }
            } else if newPassword.isEmpty {
                if deleteStoredPassword() {
                    hasStoredPasswordCache = false
                }
            }
            if activeFormMode == .changePassword {
                activeFormMode = .none
            }
            onShowMessage?(String(localized: "Master credentials updated"))
            return true
        } catch {
            onShowError?(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func upgradeToKdbx4() async -> Bool {
        guard var vault = unlockedVault else { return false }
        vault.upgradeToKdbx4()
        guard await commitVaultMutation(vault) else { return false }
        onShowMessage?(String(localized: "Upgraded vault to KDBX 4 (Argon2id)"))
        return true
    }

    @discardableResult
    func changeVaultCipher(_ cipher: KdbxVault.Cipher) async -> Bool {
        guard var vault = unlockedVault else { return false }
        vault.cipher = cipher
        vault.metadata.settingsChanged = Date()
        guard await commitVaultMutation(vault) else { return false }
        onShowMessage?(String(localized: "Cipher changed to \(cipher.displayName)"))
        return true
    }

    @discardableResult
    func changeVaultKdf(_ preset: KdfPreset) async -> Bool {
        guard var vault = unlockedVault else { return false }
        if vault.format != .kdbx4 {
            vault.upgradeToKdbx4()
        }
        vault.kdf = preset.makeConfig()
        vault.metadata.settingsChanged = Date()
        guard await commitVaultMutation(vault) else { return false }
        onShowMessage?(String(localized: "Updated key derivation settings"))
        return true
    }

    // MARK: - Palette Shortcuts & Clipboard

    func handleShortcutCopyPassword(entry: KeeSZEntry? = nil) {
        guard let target = entry ?? selectedEntry ?? resumedEntry else { return }
        recordActivity()
        if !target.password.isEmpty {
            resumedEntry = target
            copyToPasteboard(target.password, conceal: true)
            onShowMessage?(String(localized: "Password copied"))
            onHidePalette?()
        } else {
            onShowError?(String(localized: "No password stored for this entry."))
        }
    }

    func handleShortcutCopyTOTP(entry: KeeSZEntry? = nil) {
        guard let target = entry ?? selectedEntry ?? resumedEntry else { return }
        recordActivity()
        guard let cfg = target.totpConfig else {
            onShowError?(String(localized: "No 2FA code configured for this entry."))
            return
        }
        resumedEntry = target
        let token = KdbxTotpParser.tokenInfo(for: cfg)
        copyToPasteboard(token.currentCode, conceal: true)
        onShowMessage?(String(localized: "TOTP copied (\(token.currentFormatted))"))
        onHidePalette?()
    }

    func handleShortcutCopyUsername(entry: KeeSZEntry? = nil) {
        guard let target = entry ?? selectedEntry ?? resumedEntry else { return }
        recordActivity()
        if !target.username.isEmpty {
            resumedEntry = target
            copyToPasteboard(target.username, conceal: false)
            onShowMessage?(String(localized: "Username copied"))
            onHidePalette?()
        }
    }

    func handleShortcutOpenURL(entry: KeeSZEntry? = nil) {
        guard let target = entry ?? selectedEntry ?? resumedEntry else { return }
        recordActivity()
        var cleanURL = target.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else { return }
        if !cleanURL.contains("://") {
            cleanURL = "https://\(cleanURL)"
        }
        guard let url = URL(string: cleanURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        resumedEntry = target
        NSWorkspace.shared.open(url)
        onHidePalette?()
    }

    func clearResumedEntry() {
        resumedEntry = nil
    }

    func copyToPasteboard(_ text: String, conceal: Bool = false) {
        recordActivity()
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if conceal {
            let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
            let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
            let autoGenerated = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
            item.setData(Data(), forType: concealed)
            item.setData(Data(), forType: transient)
            item.setData(Data(), forType: autoGenerated)
        }
        pb.writeObjects([item])

        if conceal {
            scheduleClipboardAutoClear(writtenChangeCount: pb.changeCount)
        }
    }

    // MARK: - Persistence & Auto-Lock Internals

    func recordActivity() {
        guard isUnlocked else { return }
        resetAutoLockTimer()
    }

    private var shouldLockOnSleep: Bool {
        let minutes = autoLockMinutes
        return minutes > 0 && minutes < 1440
    }

    func enforceAutoLockDeadlineIfNeeded(now: Date = Date()) {
        guard isUnlocked else { return }
        if let deadline = autoLockDeadline, now >= deadline {
            lockVault()
            return
        }
        if let deadline = autoLockDeadline {
            scheduleAutoLockTask(remainingSeconds: max(1, Int(ceil(deadline.timeIntervalSince(now)))))
        }
    }

    func handleWorkspaceSleepEvent() {
        guard isUnlocked else { return }
        if shouldLockOnSleep {
            lockVault()
        }
    }

    private func resetAutoLockTimer() {
        autoLockTask?.cancel()
        autoLockTask = nil
        let minutes = autoLockMinutes
        guard isUnlocked, minutes > 0 else {
            autoLockDeadline = nil
            return
        }
        let seconds = minutes * 60
        autoLockDeadline = Date().addingTimeInterval(TimeInterval(seconds))
        scheduleAutoLockTask(remainingSeconds: seconds)
    }

    private func scheduleAutoLockTask(remainingSeconds: Int) {
        autoLockTask?.cancel()
        autoLockTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(remainingSeconds))
            guard !Task.isCancelled, let self, self.isUnlocked else { return }
            self.lockVault()
        }
    }

    private func scheduleClipboardAutoClear(writtenChangeCount: Int) {
        clipboardClearTask?.cancel()
        clipboardClearTask = nil
        let seconds = clearClipboardSeconds
        guard seconds > 0 else { return }
        clipboardClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self != nil else { return }
            let pb = NSPasteboard.general
            if pb.changeCount == writtenChangeCount {
                pb.clearContents()
            }
        }
    }

    private func installWorkspaceObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepToken = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleWorkspaceSleepEvent() }
        }
        let screenToken = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleWorkspaceSleepEvent() }
        }
        let wakeToken = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.enforceAutoLockDeadlineIfNeeded() }
        }
        let screenWakeToken = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.enforceAutoLockDeadlineIfNeeded() }
        }
        workspaceTokens = [
            NotificationToken(sleepToken, center: wsCenter),
            NotificationToken(screenToken, center: wsCenter),
            NotificationToken(wakeToken, center: wsCenter),
            NotificationToken(screenWakeToken, center: wsCenter)
        ]
    }

    private func commitVaultMutation(
        _ nextVault: KdbxVault,
        overridePassword: String? = nil,
        overrideKeyfileDigest: Data?? = nil,
        forceOverwrite: Bool = false
    ) async -> Bool {
        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !db.isEmpty else {
            onShowError?(KeeSZError.notConfigured.localizedDescription)
            return false
        }
        let dbURL = URL(fileURLWithPath: db)

        if !forceOverwrite,
           let knownMod = lastFileModifiedDate,
           let diskMod = Self.modificationDate(at: dbURL),
           diskMod > knownMod.addingTimeInterval(0.5) {
            if let onConfirm {
                let overwrite = await onConfirm(
                    String(localized: "Database Changed on Disk"),
                    String(localized: "Another app modified this vault since you unlocked it. Overwrite with your changes?"),
                    String(localized: "Overwrite"))
                if !overwrite { return false }
            } else {
                errorMessage = KeeSZError.externalModificationConflict.errorDescription
                onShowError?(KeeSZError.externalModificationConflict.localizedDescription)
                return false
            }
        }

        let effectivePwdString = overridePassword ?? sessionPassword ?? masterPassword ?? ""
        let effectivePwd: String? = effectivePwdString.isEmpty ? nil : effectivePwdString
        let effectiveKf: Data? = switch overrideKeyfileDigest {
        case .some(let explicit): explicit
        case .none: unlockedKeyfileDigest
        }

        isSaving = true
        defer { isSaving = false }

        do {
            let encoded = try await Task.detached(priority: .userInitiated) {
                try KdbxCodec.write(vault: nextVault, password: effectivePwd, keyFileData: effectiveKf)
            }.value

            try Self.writeAtomically(encoded, to: dbURL, createBackup: true)
            lastFileModifiedDate = Self.modificationDate(at: dbURL)
            unlockedVault = nextVault
            if let overridePassword {
                sessionPassword = overridePassword
            }
            if case .some(let explicit) = overrideKeyfileDigest {
                unlockedKeyfileDigest = explicit
            }
            applyVaultSnapshot(nextVault)
            resetAutoLockTimer()
            return true
        } catch {
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            logger.error("Failed to save database: \(error.localizedDescription)")
            return false
        }
    }

    private func applyVaultSnapshot(_ vault: KdbxVault) {
        let projected = vault.projectedEntries(includeRecycleBin: true)
        entries = projected
        filteredEntries = searchResults(query: "")
        if let sel = selectedEntry, let uuid = sel.uuid {
            selectedEntry = entries.first { $0.uuid == uuid }
        }
        if let res = resumedEntry, let uuid = res.uuid {
            resumedEntry = entries.first { $0.uuid == uuid }
        }
    }

    private func refreshSelection(uuid: UUID) {
        let idStr = uuid.uuidString
        selectedEntry = entries.first { $0.uuid == idStr }
        if resumedEntry?.uuid == idStr {
            resumedEntry = selectedEntry
        }
    }

    private func collectSubtreeGroupUUIDs(root: KdbxVault.Group, target: UUID) -> Set<UUID> {
        func findSubtree(_ group: KdbxVault.Group) -> KdbxVault.Group? {
            if group.uuid == target { return group }
            for child in group.subgroups {
                if let hit = findSubtree(child) { return hit }
            }
            return nil
        }
        guard let found = findSubtree(root) else { return [target] }
        var ids = Set<UUID>()
        func gather(_ g: KdbxVault.Group) {
            ids.insert(g.uuid)
            for child in g.subgroups { gather(child) }
        }
        gather(found)
        return ids
    }

    private func countHistoryEntries(in group: KdbxVault.Group) -> Int {
        let own = group.entries.reduce(0) { $0 + $1.history.count }
        return own + group.subgroups.reduce(0) { $0 + countHistoryEntries(in: $1) }
    }

    private func extractEditableTotpInput(from entry: KdbxVault.Entry) -> String {
        if let otp = entry.fields.first(where: { $0.key == "otp" })?.value, !otp.isEmpty {
            return otp
        }
        return KdbxTotpParser.extractConfig(from: entry)?.otpAuthURI(
            issuer: entry.title, account: entry.username) ?? ""
    }

    // MARK: - File I/O Helpers

    private nonisolated static func readDatabaseFile(
        dbURL: URL,
        keyfileURL: URL?,
        password: String?
    ) throws -> (vault: KdbxVault, keyfileDigest: Data?, modifiedDate: Date?) {
        let dbData = try Data(contentsOf: dbURL)
        let kfDigest = try keyfileURL.map { try KdbxKeyFile.digest(fromFileAt: $0) }
        let modDate = modificationDate(at: dbURL)
        let vault = try KdbxCodec.read(data: dbData, password: password, keyFileData: kfDigest)
        return (vault, kfDigest, modDate)
    }

    private nonisolated static func writeAtomically(
        _ data: Data, to url: URL, createBackup: Bool
    ) throws {
        let fm = FileManager.default
        if createBackup, fm.fileExists(atPath: url.path) {
            let bakURL = URL(fileURLWithPath: url.path + ".bak")
            if fm.fileExists(atPath: bakURL.path) {
                try? fm.removeItem(at: bakURL)
            }
            try? fm.copyItem(at: url, to: bakURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bakURL.path)
        }
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try data.write(to: url, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private nonisolated static func modificationDate(at url: URL) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attrs?[.modificationDate] as? Date
    }
}
