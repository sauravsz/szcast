import AppKit
import Foundation
import LocalAuthentication
import Observation
import os

/// Manages Bitwarden authentication, offline encrypted cache, sync, Touch ID unlock, CRUD, TOTP, and auto-lock.
@MainActor
@Observable
final class BitwardenService {
    enum FormMode: Equatable, Sendable {
        case none
        case createItem
        case editItem(String)
        case createFolder
    }

    struct PendingReprompt: Equatable, Sendable {
        enum Action: Equatable, Sendable {
            case copyPassword
            case autofill
            case autoType(pressReturn: Bool)
            case copyTotp
            case copyCardNumber
            case copyCardCode
            case copySSHPrivateKey
            case copyCustomField(Int)
            case downloadAttachment(String)
            case revealSecrets
            case editItem
            case addSite(String, String?)
        }

        let itemID: String
        let itemName: String
        let action: Action
    }

    var onHidePalette: (() -> Void)?
    var onShowMessage: ((String) -> Void)?
    var onShowError: ((String) -> Void)?
    var onConfirm: ((String, String, String) async -> Bool)?
    var onVaultLocked: (() -> Void)?
    var onAutofill: ((String, String?, UUID) -> Void)?
    var onAutoType: ((String, String?, UUID, Bool) -> Void)?

    var resumedItem: BitwardenItem?
    var selectedItem: BitwardenItem?
    var items: [BitwardenItem] = []
    var filteredItems: [BitwardenItem] = []
    private(set) var autofillPicker: AutofillPicker?

    func setAutofillPicker(_ state: AutofillPicker?) {
        guard state != autofillPicker else { return }
        let finishingDetection = autofillPicker == .resolving && state != nil
        autofillPicker = state
        if !finishingDetection { resumedItem = nil }
        let preserveSelection = finishingDetection && AutofillPicker.isSearching(searchQuery)
        if !preserveSelection { selectedItem = nil }
        applyFilters(preserveSelection: preserveSelection)
    }
    var folders: [BitwardenFolder] = []
    var collections: [BitwardenCollection] = []
    private(set) var organizationNames: [String: String] = [:]
    private(set) var renamingFolder: BitwardenFolder?
    private(set) var needsRefresh = false
    var order = BitwardenOrder.favorites { didSet { applyFilters() } }
    var session = BitwardenSession()

    var canWrite: Bool {
        BitwardenSession.mayWrite(
            unlocked: isUnlocked, offline: isOfflineSession,
            busy: isSyncing || isSaving || isLoading, needsRefresh: needsRefresh)
    }

    var isUnlocked: Bool = false
    var isLoading: Bool = false
    var isSyncing: Bool = false
    var isSaving: Bool = false
    var isOfflineSession: Bool = false
    var errorMessage: String?
    var isAuthenticatingTouchID: Bool = false
    var touchIDErrorMessage: String?
    var hasStoredPassword: Bool = false
    var hasStoredAPIKey: Bool = false

    var pendingTwoFactor: BitwardenTwoFactorChallenge?
    var selectedTwoFactorProvider: BitwardenTwoFactorMethod = .authenticator
    var pendingReprompt: PendingReprompt?
    var revealedItemIDs: Set<String> = []

    var searchQuery: String = "" {
        didSet { applyFilters() }
    }
    var activeFilter: BitwardenFilter = .all {
        didSet { applyFilters() }
    }
    var activeFormMode: FormMode = .none
    var editorDraft: BitwardenItemDraft?

    var isFormActive: Bool { activeFormMode != .none }

    var hasAccountConfigured: Bool {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if authMethod == .apiKey {
            return !trimmedEmail.isEmpty && (hasStoredAPIKey || hasCachedOfflineVault)
        }
        return !trimmedEmail.isEmpty || hasCachedOfflineVault
    }

    private(set) var hasCachedOfflineVault: Bool = false

    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let secretStore: KeychainSecretStore
    @ObservationIgnored let apiClient: BitwardenAPIClient
    @ObservationIgnored let cache: BitwardenVaultCache
    @ObservationIgnored let logger = Logger(
        subsystem: "com.sauravsz.szcast", category: "Bitwarden")

    @ObservationIgnored private let serverPresetKey = "bitwarden.serverPreset"
    @ObservationIgnored private let customServerURLKey = "bitwarden.customServerURL"
    @ObservationIgnored private let authMethodKey = "bitwarden.authMethod"
    @ObservationIgnored let emailKey = "bitwarden.email"
    @ObservationIgnored private let touchIDEnabledKey = "bitwarden.touchIDEnabled"
    @ObservationIgnored private let autoLockMinutesKey = "bitwarden.autoLockMinutes"
    @ObservationIgnored private let clearClipboardSecondsKey = "bitwarden.clearClipboardSeconds"
    @ObservationIgnored private let resumeOnReopenKey = "bitwarden.resumeOnReopen"
    @ObservationIgnored let deviceIDKey = "bitwarden.deviceIdentifier"
    @ObservationIgnored private let lastSyncDateKey = "bitwarden.lastSyncDate"
    @ObservationIgnored let kdfConfigKey = "bitwarden.kdfConfig"
    @ObservationIgnored let twoFactorTokenOwnerKey = "bitwarden.twoFactorTokenOwner"

    @ObservationIgnored let vaultPasswordSecretAccount = "masterPassword"
    @ObservationIgnored let apiClientIDSecretAccount = "apiClientId"
    @ObservationIgnored let apiClientSecretAccount = "apiClientSecret"
    @ObservationIgnored let refreshTokenSecretAccount = "refreshToken"
    @ObservationIgnored let twoFactorTokenSecretAccount = "twoFactorToken"

    struct PendingAuthContext {
        let endpoints: BitwardenServerEndpoints
        let email: String
        let vaultPassword: String
        let kdfConfig: BitwardenKdfConfig
        let derived: DerivedKeyMaterial
    }

    @ObservationIgnored var pendingAuthContext: PendingAuthContext?
    @ObservationIgnored var stretchedKey: BitwardenCrypto.SymmetricKeyPair?
    @ObservationIgnored var userKeys: BitwardenCrypto.SymmetricKeyPair?
    @ObservationIgnored var organizationKeys: [String: BitwardenCrypto.SymmetricKeyPair] = [:]
    @ObservationIgnored var sessionVaultPassword: String?
    @ObservationIgnored var accessToken: String?
    @ObservationIgnored var accessTokenExpiresAt: Date?
    @ObservationIgnored var repromptAuthorizedIDs: Set<String> = []
    @ObservationIgnored let sessionController = VaultSessionController()

    var autoLockDeadline: Date? {
        get { sessionController.autoLockDeadline }
        set { sessionController.autoLockDeadline = newValue }
    }

    init(
        defaults: UserDefaults = .standard,
        keychain: KeychainSecretStore = .bitwardenSecrets,
        apiClient: BitwardenAPIClient = BitwardenAPIClient(),
        cache: BitwardenVaultCache = BitwardenVaultCache()
    ) {
        self.defaults = defaults
        self.secretStore = keychain
        self.apiClient = apiClient
        self.cache = cache
        self.hasCachedOfflineVault = cache.hasCache
        sessionController.attach(
            isUnlocked: { [weak self] in self?.isUnlocked ?? false },
            autoLockMinutes: { [weak self] in self?.autoLockMinutes ?? 0 },
            clearClipboardSeconds: { [weak self] in self?.clearClipboardSeconds ?? 0 },
            onLock: { [weak self] in self?.lockVault() }
        )
    }

    isolated deinit {
        sessionController.cancelTimers()
    }

    // MARK: - Settings Properties

    var serverPreset: BitwardenServerPreset {
        get {
            access(keyPath: \.serverPreset)
            let raw = defaults.string(forKey: serverPresetKey) ?? BitwardenServerPreset.us.rawValue
            return BitwardenServerPreset(rawValue: raw) ?? .us
        }
        set {
            if newValue != serverPreset {
                pendingTwoFactor = nil
                pendingAuthContext = nil
                if isUnlocked || isLoading || isAuthenticatingTouchID { lockVault() }
            }
            withMutation(keyPath: \.serverPreset) {
                defaults.set(newValue.rawValue, forKey: serverPresetKey)
            }
        }
    }

    var customServerURL: String {
        get {
            access(keyPath: \.customServerURL)
            return defaults.string(forKey: customServerURLKey) ?? ""
        }
        set {
            let trimmedNew = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedOld = customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedNew != trimmedOld {
                pendingTwoFactor = nil
                pendingAuthContext = nil
                if isUnlocked || isLoading || isAuthenticatingTouchID { lockVault() }
            }
            withMutation(keyPath: \.customServerURL) {
                defaults.set(newValue, forKey: customServerURLKey)
            }
        }
    }

    var authMethod: BitwardenAuthMethod {
        get {
            access(keyPath: \.authMethod)
            let raw = defaults.string(forKey: authMethodKey) ?? BitwardenAuthMethod.password.rawValue
            return BitwardenAuthMethod(rawValue: raw) ?? .password
        }
        set {
            if newValue != authMethod {
                pendingTwoFactor = nil
                pendingAuthContext = nil
                if isUnlocked || isLoading || isAuthenticatingTouchID { lockVault() }
            }
            withMutation(keyPath: \.authMethod) {
                defaults.set(newValue.rawValue, forKey: authMethodKey)
            }
        }
    }

    var email: String {
        get {
            access(keyPath: \.email)
            return defaults.string(forKey: emailKey) ?? ""
        }
        set {
            let normalizedNew = newValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedOld = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedNew != normalizedOld {
                pendingTwoFactor = nil
                pendingAuthContext = nil
                if isUnlocked || isLoading || isAuthenticatingTouchID { lockVault() }
            }
            withMutation(keyPath: \.email) {
                defaults.set(newValue, forKey: emailKey)
            }
        }
    }

    var touchIDEnabled: Bool {
        get {
            access(keyPath: \.touchIDEnabled)
            if defaults.object(forKey: touchIDEnabledKey) == nil { return true }
            return defaults.bool(forKey: touchIDEnabledKey)
        }
        set {
            withMutation(keyPath: \.touchIDEnabled) {
                defaults.set(newValue, forKey: touchIDEnabledKey)
            }
            if !newValue {
                clearSavedPassword()
            }
        }
    }

    var resumeOnReopen: Bool {
        get {
            access(keyPath: \.resumeOnReopen)
            if defaults.object(forKey: resumeOnReopenKey) == nil { return true }
            return defaults.bool(forKey: resumeOnReopenKey)
        }
        set {
            withMutation(keyPath: \.resumeOnReopen) {
                defaults.set(newValue, forKey: resumeOnReopenKey)
            }
        }
    }

    var autoLockMinutes: Int {
        get {
            access(keyPath: \.autoLockMinutes)
            if defaults.object(forKey: autoLockMinutesKey) == nil { return 10 }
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
            if defaults.object(forKey: clearClipboardSecondsKey) == nil { return 30 }
            return max(0, defaults.integer(forKey: clearClipboardSecondsKey))
        }
        set {
            withMutation(keyPath: \.clearClipboardSeconds) {
                defaults.set(max(0, newValue), forKey: clearClipboardSecondsKey)
            }
        }
    }

    var lastSyncDate: Date? {
        get {
            access(keyPath: \.lastSyncDate)
            return defaults.object(forKey: lastSyncDateKey) as? Date
        }
        set {
            withMutation(keyPath: \.lastSyncDate) {
                if let newValue {
                    defaults.set(newValue, forKey: lastSyncDateKey)
                } else {
                    defaults.removeObject(forKey: lastSyncDateKey)
                }
            }
        }
    }

    var resolvedEndpoints: BitwardenServerEndpoints? {
        serverPreset.endpoints(customBaseURL: customServerURL)
    }

    var activeServerLabel: String {
        switch serverPreset {
        case .us: "bitwarden.com"
        case .eu: "bitwarden.eu"
        case .custom: resolvedEndpoints?.hostLabel ?? String(localized: "Self-hosted")
        }
    }

    var activeItemsCount: Int {
        items.filter { !$0.isInTrash }.count
    }

    var trashedItemsCount: Int {
        items.filter(\.isInTrash).count
    }

    var favoritesCount: Int {
        items.filter { !$0.isInTrash && $0.favorite }.count
    }

    var totpItemsCount: Int {
        items.filter { !$0.isInTrash && $0.totpConfig != nil }.count
    }

    func folderItemCount(_ folderID: String) -> Int {
        items.filter { !$0.isInTrash && $0.folderId == folderID }.count
    }

    var writableOrganizations: [BitwardenOrganization] {
        organizationNames
            .filter { organizationKeys[$0.key] != nil }
            .map { BitwardenOrganization(id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func collections(forOrganizationID orgID: String?) -> [BitwardenCollection] {
        guard let orgID, !orgID.isEmpty else { return [] }
        return collections
            .filter { $0.organizationId == orgID }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func organizationName(for orgID: String?) -> String? {
        guard let orgID, !orgID.isEmpty else { return nil }
        return organizationNames[orgID] ?? orgID
    }

    // MARK: - Credentials & Touch ID Presence

    func refreshCredentialPresence() {
        hasCachedOfflineVault = cache.hasCache
        hasStoredPassword = (try? secretStore.hasSecret(for: vaultPasswordSecretAccount)) ?? false
        let hasID = (try? secretStore.hasSecret(for: apiClientIDSecretAccount)) ?? false
        let hasSecret = (try? secretStore.hasSecret(for: apiClientSecretAccount)) ?? false
        hasStoredAPIKey = hasID && hasSecret
    }

    func loadSavedAPIKeyCredentials() -> (clientID: String, clientSecret: String) {
        let id = (try? secretStore.secret(for: apiClientIDSecretAccount)) ?? ""
        let secret = (try? secretStore.secret(for: apiClientSecretAccount)) ?? ""
        return (id, secret)
    }

    func saveAPIKeyCredentials(clientID: String, clientSecret: String) throws {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedSecret.isEmpty else {
            throw BitwardenError.missingCredentials
        }
        try secretStore.setSecret(trimmedID, for: apiClientIDSecretAccount)
        try secretStore.setSecret(trimmedSecret, for: apiClientSecretAccount)
        hasStoredAPIKey = true
    }

    func clearSavedAPIKeyCredentials() {
        try? secretStore.removeSecret(for: apiClientIDSecretAccount)
        try? secretStore.removeSecret(for: apiClientSecretAccount)
        hasStoredAPIKey = false
    }

    func clearSavedPassword() {
        try? secretStore.removeSecret(for: vaultPasswordSecretAccount)
        hasStoredPassword = false
    }

    nonisolated static func isBiometryAvailable() -> Bool {
        let context = LAContext()
        var err: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    func canAttemptTouchIDUnlock() -> Bool {
        refreshCredentialPresence()
        return touchIDEnabled && hasStoredPassword && Self.isBiometryAvailable()
    }

    // MARK: - Palette Lifecycle & Session Handling

    func handlePaletteOpen() {
        refreshCredentialPresence()
        enforceAutoLockDeadlineIfNeeded()
        if !isUnlocked {
            resumedItem = nil
            return
        }
        resetAutoLockTimer()
        if autofillPicker == nil, resumeOnReopen, let current = selectedItem {
            resumedItem = current
        } else {
            resumedItem = nil
        }
    }

    func clearResumedItem() {
        resumedItem = nil
    }

    func cancelTwoFactor() {
        pendingTwoFactor = nil
        pendingAuthContext = nil
        errorMessage = nil
    }

    func lockVault() {
        session.invalidate()
        accessToken = nil
        accessTokenExpiresAt = nil
        pendingTwoFactor = nil
        pendingAuthContext = nil
        autofillPicker = nil
        needsRefresh = false
        renamingFolder = nil
        organizationNames = [:]
        sessionController.cancelAutoLock()
        stretchedKey = nil
        userKeys = nil
        organizationKeys = [:]
        sessionVaultPassword = nil
        repromptAuthorizedIDs = []
        revealedItemIDs = []
        pendingReprompt = nil
        activeFormMode = .none
        editorDraft = nil
        resumedItem = nil
        selectedItem = nil
        items = []
        filteredItems = []
        folders = []
        collections = []
        activeFilter = .all
        searchQuery = ""
        isUnlocked = false
        isOfflineSession = false
        errorMessage = nil
        onVaultLocked?()
    }

    func signOut() {
        lockVault()
        cache.clear()
        hasCachedOfflineVault = false
        clearSavedPassword()
        clearSavedAPIKeyCredentials()
        try? secretStore.removeSecret(for: refreshTokenSecretAccount)
        try? secretStore.removeSecret(for: twoFactorTokenSecretAccount)
        defaults.removeObject(forKey: twoFactorTokenOwnerKey)
        lastSyncDate = nil
    }

    // MARK: - Internal Extension Mutators

    func setOrganizationNames(_ value: [String: String]) { organizationNames = value }
    func setRenamingFolder(_ value: BitwardenFolder?) { renamingFolder = value }
    func setNeedsRefresh(_ value: Bool) { needsRefresh = value }
    func setHasCachedOfflineVault(_ value: Bool) { hasCachedOfflineVault = value }

    // MARK: - Pasteboard & Auto-Lock

    func copySecretToPasteboard(_ secret: String, label: String) {
        guard !secret.isEmpty else { return }
        writeToPasteboard(secret, conceal: true)
        recordActivity()
        onHidePalette?()
        onShowMessage?(String(localized: "Copied \(label)"))
    }

    func writeToPasteboard(_ value: String, conceal: Bool) {
        sessionController.writeToPasteboard(value, conceal: conceal)
    }

    func recordActivity() {
        sessionController.recordActivity()
    }

    func enforceAutoLockDeadlineIfNeeded(now: Date = Date()) {
        sessionController.enforceAutoLockDeadlineIfNeeded(now: now)
    }

    func handleWorkspaceSleepEvent() {
        sessionController.handleWorkspaceSleepEvent()
    }

    func resetAutoLockTimer() {
        sessionController.resetAutoLockTimer()
    }
}
