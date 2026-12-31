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
    private var session = BitwardenSession()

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

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secretStore: KeychainSecretStore
    @ObservationIgnored private let apiClient: BitwardenAPIClient
    @ObservationIgnored private let cache: BitwardenVaultCache
    @ObservationIgnored private let logger = Logger(
        subsystem: "com.sauravsz.szcast", category: "Bitwarden")

    @ObservationIgnored private let serverPresetKey = "bitwarden.serverPreset"
    @ObservationIgnored private let customServerURLKey = "bitwarden.customServerURL"
    @ObservationIgnored private let authMethodKey = "bitwarden.authMethod"
    @ObservationIgnored private let emailKey = "bitwarden.email"
    @ObservationIgnored private let touchIDEnabledKey = "bitwarden.touchIDEnabled"
    @ObservationIgnored private let autoLockMinutesKey = "bitwarden.autoLockMinutes"
    @ObservationIgnored private let clearClipboardSecondsKey = "bitwarden.clearClipboardSeconds"
    @ObservationIgnored private let resumeOnReopenKey = "bitwarden.resumeOnReopen"
    @ObservationIgnored private let deviceIDKey = "bitwarden.deviceIdentifier"
    @ObservationIgnored private let lastSyncDateKey = "bitwarden.lastSyncDate"
    @ObservationIgnored private let kdfConfigKey = "bitwarden.kdfConfig"
    @ObservationIgnored private let twoFactorTokenOwnerKey = "bitwarden.twoFactorTokenOwner"

    @ObservationIgnored private let vaultPasswordSecretAccount = "masterPassword"
    @ObservationIgnored private let apiClientIDSecretAccount = "apiClientId"
    @ObservationIgnored private let apiClientSecretAccount = "apiClientSecret"
    @ObservationIgnored private let refreshTokenSecretAccount = "refreshToken"
    @ObservationIgnored private let twoFactorTokenSecretAccount = "twoFactorToken"

    private struct PendingAuthContext {
        let endpoints: BitwardenServerEndpoints
        let email: String
        let vaultPassword: String
        let kdfConfig: BitwardenKdfConfig
        let derived: DerivedKeyMaterial
    }

    @ObservationIgnored private var pendingAuthContext: PendingAuthContext?
    @ObservationIgnored private var stretchedKey: BitwardenCrypto.SymmetricKeyPair?
    @ObservationIgnored private var userKeys: BitwardenCrypto.SymmetricKeyPair?
    @ObservationIgnored private var organizationKeys: [String: BitwardenCrypto.SymmetricKeyPair] = [:]
    @ObservationIgnored private var sessionVaultPassword: String?
    @ObservationIgnored private var accessToken: String?
    @ObservationIgnored private var accessTokenExpiresAt: Date?
    @ObservationIgnored private var repromptAuthorizedIDs: Set<String> = []
    @ObservationIgnored private let sessionController = VaultSessionController()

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

    // MARK: - Unlock & Login

    func unlockWithTouchID() async -> Bool {
        guard !isAuthenticatingTouchID, !isLoading else { return false }
        let ticket = session.generation
        touchIDErrorMessage = nil
        refreshCredentialPresence()
        guard touchIDEnabled, hasStoredPassword else {
            touchIDErrorMessage = String(localized: "Save your master password first to enable Touch ID unlock.")
            return false
        }
        isAuthenticatingTouchID = true
        defer { isAuthenticatingTouchID = false }

        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Use Password")
        let policy: LAPolicy = Self.isBiometryAvailable()
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication
        var authError: NSError?
        guard context.canEvaluatePolicy(policy, error: &authError) else {
            touchIDErrorMessage = authError?.localizedDescription
                ?? String(localized: "Touch ID is unavailable on this Mac.")
            return false
        }

        let reason = String(localized: "Unlock your Bitwarden vault in szcast.")
        do {
            let granted = try await context.evaluatePolicy(policy, localizedReason: reason)
            guard session.accepts(ticket) else { return false }
            guard granted else {
                touchIDErrorMessage = String(localized: "Touch ID authentication failed.")
                return false
            }
        } catch {
            guard session.accepts(ticket) else { return false }
            touchIDErrorMessage = error.localizedDescription
            return false
        }

        guard let storedPwd = try? secretStore.secret(for: vaultPasswordSecretAccount),
              !storedPwd.isEmpty
        else {
            touchIDErrorMessage = String(localized: "Saved Bitwarden master password was not found.")
            hasStoredPassword = false
            return false
        }

        if cache.hasCache {
            let offlineOk = await unlockFromOfflineCache(vaultPassword: storedPwd)
            guard session.accepts(ticket) else { return false }
            if offlineOk {
                Task { @MainActor [weak self] in
                    guard self?.session.accepts(ticket) == true else { return }
                    _ = await self?.syncNow(silent: true)
                }
                return true
            }
        }
        return await unlock(vaultPassword: storedPwd)
    }

    func unlock(
        vaultPassword: String,
        apiClientID: String? = nil,
        apiClientSecret: String? = nil,
        twoFactorCode: String? = nil,
        twoFactorProvider: BitwardenTwoFactorMethod? = nil,
        rememberTwoFactor: Bool = false
    ) async -> Bool {
        guard !isLoading else { return false }
        let ticket = session.generation
        errorMessage = nil
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoints = resolvedEndpoints else {
            errorMessage = BitwardenError.invalidServerURL.errorDescription
            return false
        }
        let cachedAuth: PendingAuthContext? = {
            guard let ctx = pendingAuthContext,
                  pendingTwoFactor != nil,
                  authMethod == .password,
                  ctx.endpoints == endpoints,
                  ctx.email.caseInsensitiveCompare(cleanEmail) == .orderedSame,
                  vaultPassword.isEmpty || ctx.vaultPassword == vaultPassword
            else { return nil }
            return ctx
        }()
        let effectivePassword = vaultPassword.isEmpty ? (cachedAuth?.vaultPassword ?? "") : vaultPassword
        guard !effectivePassword.isEmpty, !cleanEmail.isEmpty else {
            errorMessage = BitwardenError.missingCredentials.errorDescription
            return false
        }

        isLoading = true
        defer { isLoading = false }

        if let id = apiClientID, let secret = apiClientSecret,
           !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            try? saveAPIKeyCredentials(clientID: id, clientSecret: secret)
        }

        let owner = twoFactorTokenOwner(endpoints: endpoints, email: cleanEmail)
        var usedSavedTwoFactor = false
        var passwordKdfConfig: BitwardenKdfConfig?
        var passwordDerived: DerivedKeyMaterial?
        let activeProvider = twoFactorProvider ?? selectedTwoFactorProvider
        let sanitizedTwoFactorCode: String? = twoFactorCode.flatMap { raw in
            let cleaned = activeProvider.sanitizeCode(raw)
            return cleaned.isEmpty ? nil : cleaned
        }

        do {
            let kdfConfig: BitwardenKdfConfig
            let authResponse: BitwardenAPIClient.AuthResponse
            let derived: DerivedKeyMaterial

            switch authMethod {
            case .password:
                // Reuse derived key material while answering a 2FA challenge so retries feel instant.
                if let cachedAuth {
                    kdfConfig = cachedAuth.kdfConfig
                    derived = cachedAuth.derived
                } else {
                    kdfConfig = try await apiClient.prelogin(email: cleanEmail, endpoints: endpoints)
                    guard session.accepts(ticket) else { return false }
                    derived = try await Self.deriveKeysDetached(
                        password: effectivePassword, email: cleanEmail, kdf: kdfConfig)
                    guard session.accepts(ticket) else { return false }
                }
                passwordKdfConfig = kdfConfig
                passwordDerived = derived
                let savedOwner = defaults.string(forKey: twoFactorTokenOwnerKey)
                let savedTwoFactor: String? = (sanitizedTwoFactorCode == nil && (savedOwner == nil || savedOwner == owner))
                    ? (try? secretStore.secret(for: twoFactorTokenSecretAccount))
                    : nil
                usedSavedTwoFactor = !(savedTwoFactor ?? "").isEmpty
                authResponse = try await apiClient.loginWithPassword(
                    email: cleanEmail,
                    passwordHash: derived.passwordHash,
                    twoFactorCode: sanitizedTwoFactorCode,
                    twoFactorProvider: activeProvider,
                    rememberTwoFactor: rememberTwoFactor,
                    rememberedTwoFactorToken: savedTwoFactor,
                    deviceIdentifier: persistentDeviceID(),
                    endpoints: endpoints)
                guard session.accepts(ticket) else { return false }

            case .apiKey:
                let stored = loadSavedAPIKeyCredentials()
                let cid = (apiClientID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? apiClientID!.trimmingCharacters(in: .whitespacesAndNewlines)
                    : stored.clientID
                let csec = (apiClientSecret?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? apiClientSecret!.trimmingCharacters(in: .whitespacesAndNewlines)
                    : stored.clientSecret
                guard !cid.isEmpty, !csec.isEmpty else {
                    errorMessage = BitwardenError.missingCredentials.errorDescription
                    return false
                }
                authResponse = try await apiClient.loginWithAPIKey(
                    clientID: cid,
                    clientSecret: csec,
                    deviceIdentifier: persistentDeviceID(),
                    endpoints: endpoints)
                guard session.accepts(ticket) else { return false }
                if let respKdf = authResponse.kdf {
                    kdfConfig = respKdf
                } else {
                    kdfConfig = try await apiClient.prelogin(email: cleanEmail, endpoints: endpoints)
                }
                guard session.accepts(ticket) else { return false }
                derived = try await Self.deriveKeysDetached(
                    password: effectivePassword, email: cleanEmail, kdf: kdfConfig)
                guard session.accepts(ticket) else { return false }
            }

            let syncData = try await apiClient.fetchSync(
                accessToken: authResponse.accessToken, endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            let decoded = try await Self.decodeSyncDetached(
                data: syncData, stretchedKey: derived.stretchedKey)
            guard session.accepts(ticket) else { return false }

            // A server probe or failed sign-in must not replace a working offline configuration.
            self.stretchedKey = derived.stretchedKey
            installAccessToken(authResponse)
            if let refresh = authResponse.refreshToken, !refresh.isEmpty {
                try? secretStore.setSecret(refresh, for: refreshTokenSecretAccount)
            }
            if let twoFactorToken = authResponse.twoFactorToken, !twoFactorToken.isEmpty {
                try? secretStore.setSecret(twoFactorToken, for: twoFactorTokenSecretAccount)
                defaults.set(owner, forKey: twoFactorTokenOwnerKey)
            }
            self.pendingTwoFactor = nil
            self.pendingAuthContext = nil
            do {
                try cache.save(syncData: syncData)
                saveCachedKdfConfig(kdfConfig)
            } catch {
                logger.debug("Bitwarden offline cache could not be updated.")
            }

            if touchIDEnabled {
                try? secretStore.setSecret(effectivePassword, for: vaultPasswordSecretAccount)
                hasStoredPassword = true
            }

            applyDecodedSync(
                decoded,
                vaultPassword: effectivePassword,
                isOffline: false)
            lastSyncDate = Date()
            return true
        } catch let bwErr as BitwardenError {
            guard session.accepts(ticket) else { return false }
            switch bwErr {
            case .twoFactorRequired(let challenge):
                if usedSavedTwoFactor {
                    try? secretStore.removeSecret(for: twoFactorTokenSecretAccount)
                    defaults.removeObject(forKey: twoFactorTokenOwnerKey)
                }
                if let passwordKdfConfig, let passwordDerived {
                    pendingAuthContext = PendingAuthContext(
                        endpoints: endpoints,
                        email: cleanEmail,
                        vaultPassword: effectivePassword,
                        kdfConfig: passwordKdfConfig,
                        derived: passwordDerived)
                }
                pendingTwoFactor = challenge
                if sanitizedTwoFactorCode == nil || !challenge.providers.contains(selectedTwoFactorProvider) {
                    selectedTwoFactorProvider = challenge.selectedProvider
                }
                // Moving from password to 2FA is step 2, not a sign-in error.
                errorMessage = sanitizedTwoFactorCode == nil ? nil : bwErr.errorDescription
                return false
            default:
                errorMessage = bwErr.errorDescription
                return false
            }
        } catch {
            guard session.accepts(ticket) else { return false }
            if Self.isNetworkUnavailableError(error),
               cache.hasCache,
               await performUnlockFromOfflineCache(
                   vaultPassword: effectivePassword, managesLoading: false)
            {
                return true
            }
            guard session.accepts(ticket) else { return false }
            errorMessage = Self.friendlyNetworkMessage(for: error, serverLabel: endpoints.hostLabel)
            return false
        }
    }

    func unlockFromOfflineCache(vaultPassword: String) async -> Bool {
        await performUnlockFromOfflineCache(vaultPassword: vaultPassword, managesLoading: true)
    }

    private func performUnlockFromOfflineCache(
        vaultPassword: String, managesLoading: Bool
    ) async -> Bool {
        if managesLoading {
            guard !isLoading else { return false }
        }
        let ticket = session.generation
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vaultPassword.isEmpty, !cleanEmail.isEmpty else {
            errorMessage = BitwardenError.missingCredentials.errorDescription
            return false
        }
        guard let cached = try? cache.load() else {
            errorMessage = BitwardenError.offlineCacheMissing.errorDescription
            return false
        }
        if managesLoading { isLoading = true }
        defer { if managesLoading { isLoading = false } }

        let kdf = loadCachedKdfConfig()
        do {
            let derived = try await Self.deriveKeysDetached(
                password: vaultPassword, email: cleanEmail, kdf: kdf)
            let decoded = try await Self.decodeSyncDetached(
                data: cached.syncData, stretchedKey: derived.stretchedKey)
            guard session.accepts(ticket) else { return false }
            self.stretchedKey = derived.stretchedKey
            if touchIDEnabled {
                try? secretStore.setSecret(vaultPassword, for: vaultPasswordSecretAccount)
                hasStoredPassword = true
            }
            applyDecodedSync(decoded, vaultPassword: vaultPassword, isOffline: true)
            lastSyncDate = cached.savedAt
            return true
        } catch let bwErr as BitwardenError {
            guard session.accepts(ticket) else { return false }
            errorMessage = bwErr.errorDescription
            return false
        } catch {
            guard session.accepts(ticket) else { return false }
            errorMessage = BitwardenError.invalidVaultPassword.errorDescription
            return false
        }
    }

    func syncNow(silent: Bool = false) async -> Bool {
        guard !isSaving else { return false }
        return await refresh(silent: silent)
    }

    private func refresh(silent: Bool) async -> Bool {
        guard isUnlocked, !isSyncing else { return false }
        let ticket = session.generation
        guard let endpoints = resolvedEndpoints else {
            if !silent { errorMessage = BitwardenError.invalidServerURL.errorDescription }
            return false
        }
        isSyncing = true
        defer { isSyncing = false }

        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            let syncData = try await apiClient.fetchSync(accessToken: token, endpoints: endpoints)
            guard session.accepts(ticket), let stretched = stretchedKey else { return false }
            do {
                let decoded = try await Self.decodeSyncDetached(
                    data: syncData, stretchedKey: stretched)
                guard session.accepts(ticket), isUnlocked else { return false }
                try? cache.save(syncData: syncData)
                applyDecodedSync(
                    decoded,
                    vaultPassword: sessionVaultPassword ?? "",
                    isOffline: false)
            }
            needsRefresh = false
            lastSyncDate = Date()
            if !silent {
                onShowMessage?(String(localized: "Bitwarden vault synced"))
            }
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            needsRefresh = true
            if let failure = error as? BitwardenError, failure == .sessionExpired {
                accessToken = nil
                accessTokenExpiresAt = nil
            }
            if !silent {
                errorMessage = error.localizedDescription
                onShowError?(error.localizedDescription)
            }
            logger.debug("Bitwarden sync failed.")
            return false
        }
    }

    func testConnection() async -> Result<BitwardenKdfConfig, Error> {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty else {
            return .failure(BitwardenError.missingCredentials)
        }
        guard let endpoints = resolvedEndpoints else {
            return .failure(BitwardenError.invalidServerURL)
        }
        do {
            let config = try await apiClient.prelogin(email: cleanEmail, endpoints: endpoints)
            guard !Task.isCancelled, resolvedEndpoints == endpoints,
                  email.trimmingCharacters(in: .whitespacesAndNewlines) == cleanEmail else {
                return .failure(CancellationError())
            }
            return .success(config)
        } catch let bwError as BitwardenError {
            return .failure(bwError)
        } catch {
            return .failure(BitwardenError.serverError(
                Self.friendlyNetworkMessage(for: error, serverLabel: endpoints.hostLabel)))
        }
    }

    // MARK: - Search, Selection, Filtering & Navigation

    func selectItem(_ item: BitwardenItem?) {
        selectedItem = item
        recordActivity()
    }

    func moveSelection(by delta: Int) {
        guard !filteredItems.isEmpty else { return }
        recordActivity()
        guard let current = selectedItem,
              let idx = filteredItems.firstIndex(where: { $0.id == current.id })
        else {
            selectedItem = delta >= 0 ? filteredItems.first : filteredItems.last
            return
        }
        let nextIdx = max(0, min(filteredItems.count - 1, idx + delta))
        selectedItem = filteredItems[nextIdx]
    }

    func setFilter(_ filter: BitwardenFilter) {
        activeFilter = filter
        recordActivity()
    }

    func isRevealed(_ item: BitwardenItem) -> Bool {
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            return false
        }
        return revealedItemIDs.contains(item.id)
    }

    func toggleRevealSecrets(for item: BitwardenItem) {
        recordActivity()
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .revealSecrets)
            return
        }
        if revealedItemIDs.contains(item.id) {
            revealedItemIDs.remove(item.id)
        } else {
            revealedItemIDs.insert(item.id)
        }
    }

    // MARK: - Reprompt Verification

    func submitReprompt(vaultPassword: String) -> Bool {
        guard let req = pendingReprompt else { return false }
        guard verifyVaultPassword(vaultPassword) else {
            return false
        }
        repromptAuthorizedIDs.insert(req.itemID)
        pendingReprompt = nil
        if let item = items.first(where: { $0.id == req.itemID }) {
            performAuthorizedAction(req.action, on: item)
        }
        return true
    }

    func cancelReprompt() {
        pendingReprompt = nil
    }

    private func verifyVaultPassword(_ candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        if let activePwd = sessionVaultPassword, !activePwd.isEmpty {
            return TOTPCrypto.constantTimeEqual(Data(candidate.utf8), Data(activePwd.utf8))
        }
        let cleanEmail = (unlockedEmail ?? email).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let derived = try? BitwardenCrypto.deriveAccountKey(
            password: candidate, email: cleanEmail, kdf: loadCachedKdfConfig()),
              let stretched = try? BitwardenCrypto.stretchAccountKey(derived),
              let existing = stretchedKey
        else { return false }
        let a = existing.encKey.withUnsafeBytes { Data($0) }
        let b = stretched.encKey.withUnsafeBytes { Data($0) }
        return TOTPCrypto.constantTimeEqual(a, b)
    }

    private func performAuthorizedAction(_ action: PendingReprompt.Action, on item: BitwardenItem) {
        switch action {
        case .revealSecrets:
            revealedItemIDs.insert(item.id)
        case .autofill:
            requestAutofill(for: item)
        case .autoType(let pressReturn):
            requestAutoType(for: item, pressReturn: pressReturn)
        case .copyPassword:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.password, label: String(localized: "Password"))
        case .copyTotp:
            copyTotpCode(for: item, bypassReprompt: true)
        case .copyCardNumber:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.card?.number ?? "", label: String(localized: "Card Number"))
        case .copyCardCode:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.card?.code ?? "", label: String(localized: "Security Code"))
        case .copySSHPrivateKey:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.sshKey?.privateKey ?? "", label: String(localized: "SSH Private Key"))
        case .downloadAttachment(let attachmentID):
            if let attachment = item.attachments.first(where: { $0.id == attachmentID }) {
                Task { await self.saveAttachment(attachment, for: item) }
            }
        case .copyCustomField(let index):
            if item.fields.indices.contains(index) {
                let field = item.fields[index]
                if resumeOnReopen { resumedItem = item }
                copySecretToPasteboard(field.value, label: field.name)
            }
        case .editItem:
            openEditor(for: item, bypassReprompt: true)
        case .addSite(let site, let revision):
            editAddingSite(site, id: item.id, revision: revision)
        }
    }

    // MARK: - Copy Actions

    func copyUsername(for item: BitwardenItem) {
        let value: String
        if item.type == .identity, let identity = item.identity {
            let candidate = identity.username.isEmpty ? identity.email : identity.username
            value = candidate.isEmpty ? item.username : candidate
        } else {
            value = item.username
        }
        guard !value.isEmpty else { return }
        if resumeOnReopen { resumedItem = item }
        writeToPasteboard(value, conceal: false)
        recordActivity()
        onHidePalette?()
        onShowMessage?(String(localized: "Copied username"))
    }

    var isPickingLogin: Bool { autofillPicker != nil && resumedItem == nil }

    func shouldFill(_ item: BitwardenItem) -> Bool {
        guard let destination = autofillPicker?.destination else { return false }
        return matchesAutofill(item, at: destination)
    }

    func activateSuggestion(_ item: BitwardenItem) {
        enforceAutoLockDeadlineIfNeeded()
        guard isPickingLogin, isUnlocked, !isFormActive, pendingReprompt == nil,
              let live = filteredItems.first(where: { $0.id == item.id }),
              live.serverRevision == item.serverRevision, live.type == .login, !live.isInTrash else { return }
        selectItem(live)
        if shouldFill(live) {
            requestAutofill(for: live)
        } else {
            resumedItem = live
        }
    }

    func canAddSite(to item: BitwardenItem) -> Bool {
        guard canWrite, item.type == .login, !item.isInTrash, !shouldFill(item),
              let site = autofillPicker?.webOrigin else { return false }
        // Never override a narrower or disabled match rule for an existing origin.
        return !item.uris.contains { saved in
            guard let url = URL(string: saved.uri.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
            return AutofillDestination.origin(url) == site
        }
    }

    func editAddingSite(_ site: String, id: String, revision: String?) {
        enforceAutoLockDeadlineIfNeeded()
        guard !isFormActive, pendingReprompt == nil, autofillPicker?.webOrigin == site,
              resumedItem?.id == id, let item = items.first(where: { $0.id == id }),
              item.serverRevision == revision, canAddSite(to: item) else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(id) {
            pendingReprompt = PendingReprompt(itemID: id, itemName: item.name, action: .addSite(site, revision))
            return
        }
        openEditor(for: item)
        guard var draft = editorDraft, draft.itemID == id else { return }
        draft.urisText += (draft.urisText.isEmpty ? "" : "\n") + site
        draft.uriMatches[site] = 1
        editorDraft = draft
    }

    func requestAutofill(for item: BitwardenItem) {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isFormActive, pendingReprompt == nil, current(item),
              item.type == .login, !item.isInTrash, !item.password.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(itemID: item.id, itemName: item.name, action: .autofill)
            return
        }
        onAutofill?(item.id, item.serverRevision, session.generation)
    }

    func requestAutoType(for item: BitwardenItem, pressReturn: Bool = false) {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isFormActive, pendingReprompt == nil, current(item),
              item.type == .login, !item.isInTrash, !item.password.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .autoType(pressReturn: pressReturn))
            return
        }
        onAutoType?(item.id, item.serverRevision, session.generation, pressReturn)
    }

    func copySSHPublicKey(for item: BitwardenItem) {
        guard let publicKey = item.sshKey?.publicKey, !publicKey.isEmpty else { return }
        copyPlainValue(publicKey, label: String(localized: "SSH Public Key"))
    }

    func copySSHFingerprint(for item: BitwardenItem) {
        guard let fingerprint = item.sshKey?.keyFingerprint, !fingerprint.isEmpty else { return }
        copyPlainValue(fingerprint, label: String(localized: "SSH Key Fingerprint"))
    }

    func copySSHPrivateKey(for item: BitwardenItem) {
        guard let privateKey = item.sshKey?.privateKey, !privateKey.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copySSHPrivateKey)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(privateKey, label: String(localized: "SSH Private Key"))
    }

    func downloadAttachment(
        _ attachment: BitwardenAttachment,
        for item: BitwardenItem
    ) async -> Result<(fileName: String, data: Data), Error> {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isOfflineSession, current(item) else {
            return .failure(BitwardenError.serverError(String(localized: "Reconnect online to download attachments.")))
        }
        guard let safeName = BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName) else {
            return .failure(BitwardenError.serverError(String(localized: "Attachment filename is unsafe.")))
        }
        if let size = attachment.size, !BitwardenAttachmentPolicy.isWithinSizeLimit(size) {
            return .failure(BitwardenError.serverError(String(localized: "Attachment exceeds the maximum allowed size.")))
        }
        guard let endpoints = resolvedEndpoints else {
            return .failure(BitwardenError.invalidServerURL)
        }
        guard let baseKeys = encryptionKeys(forOrganizationID: item.organizationId) else {
            return .failure(BitwardenError.cryptoFailed("Vault encryption keys are unavailable."))
        }
        let cipherKeys: BitwardenCrypto.SymmetricKeyPair
        if let encCipherKey = item.encryptedKey, !encCipherKey.isEmpty {
            guard let unwrapped = try? BitwardenCrypto.unwrapSymmetricKey(
                protectedKey: encCipherKey, stretchedKey: baseKeys)
            else {
                return .failure(BitwardenError.cryptoFailed("Could not unwrap cipher key for attachment."))
            }
            cipherKeys = unwrapped
        } else {
            cipherKeys = baseKeys
        }
        let ticket = session.generation
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return .failure(BitwardenError.sessionExpired) }
            let meta = try await apiClient.fetchAttachmentMetadata(
                cipherID: item.id, attachmentID: attachment.id,
                accessToken: token, endpoints: endpoints)
            guard session.accepts(ticket) else { return .failure(BitwardenError.sessionExpired) }
            if let metaSize = meta.size, !BitwardenAttachmentPolicy.isWithinSizeLimit(metaSize) {
                return .failure(BitwardenError.serverError(String(localized: "Attachment exceeds the maximum allowed size.")))
            }
            guard let encryptedKey = meta.key ?? attachment.key, !encryptedKey.isEmpty else {
                return .failure(BitwardenError.cryptoFailed("Missing encrypted Bitwarden attachment key."))
            }
            guard let downloadURL = meta.url ?? attachment.url, !downloadURL.isEmpty else {
                return .failure(BitwardenError.serverError(String(localized: "Attachment download URL is missing.")))
            }
            let encryptedBytes = try await apiClient.downloadAttachmentData(
                from: downloadURL, accessToken: token, endpoints: endpoints)
            guard session.accepts(ticket) else { return .failure(BitwardenError.sessionExpired) }
            let plaintext = try BitwardenCrypto.decryptAttachmentData(
                encryptedBytes, encryptedAttachmentKey: encryptedKey, cipherKeys: cipherKeys)
            recordActivity()
            return .success((safeName, plaintext))
        } catch {
            return .failure(error)
        }
    }

    func saveAttachment(_ attachment: BitwardenAttachment, for item: BitwardenItem) async {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isOfflineSession, current(item) else {
            onShowError?(String(localized: "Reconnect online to download attachments."))
            return
        }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .downloadAttachment(attachment.id))
            return
        }
        guard let safeName = BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName) else {
            onShowError?(String(localized: "Attachment filename is unsafe."))
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        let result = await downloadAttachment(attachment, for: item)
        switch result {
        case .success(let payload):
            var mutableData = payload.data
            defer {
                mutableData.resetBytes(in: mutableData.startIndex..<mutableData.endIndex)
            }
            do {
                try BitwardenAttachmentPolicy.writeSecureFile(mutableData, to: destinationURL)
                onShowMessage?(String(localized: "Saved attachment"))
            } catch {
                onShowError?(error.localizedDescription)
            }
        case .failure(let error):
            onShowError?(error.localizedDescription)
        }
    }

    func authorizedLogin(id: String, revision: String?, generation: UUID,
                         destination: AutofillDestination) -> BitwardenItem? {
        enforceAutoLockDeadlineIfNeeded()
        guard session.accepts(generation), isUnlocked, !isFormActive, pendingReprompt == nil,
              let item = items.first(where: { $0.id == id }), item.serverRevision == revision,
              !item.reprompt || repromptAuthorizedIDs.contains(item.id),
              matchesAutofill(item, at: destination) else { return nil }
        return item
    }

    private func matchesAutofill(_ item: BitwardenItem, at destination: AutofillDestination) -> Bool {
        !item.isInTrash && item.type == .login && !item.password.isEmpty
            && item.uris.contains { destination.accepts($0.uri, match: $0.match) }
    }

    func copyPassword(for item: BitwardenItem) {
        guard !item.password.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyPassword)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(item.password, label: String(localized: "Password"))
    }

    func copyTotpCode(for item: BitwardenItem, bypassReprompt: Bool = false) {
        guard let config = item.totpConfig else { return }
        if !bypassReprompt, item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyTotp)
            return
        }
        let token = KdbxTotpParser.tokenInfo(for: config, at: Date())
        guard !token.currentCode.isEmpty else { return }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(token.currentCode, label: String(localized: "2FA Code"))
    }

    func copyCardNumber(for item: BitwardenItem) {
        guard let number = item.card?.number, !number.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyCardNumber)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(number, label: String(localized: "Card Number"))
    }

    func copyCardCode(for item: BitwardenItem) {
        guard let code = item.card?.code, !code.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyCardCode)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(code, label: String(localized: "Security Code"))
    }

    func copyCustomField(item: BitwardenItem, index: Int) {
        guard item.fields.indices.contains(index) else { return }
        let field = item.fields[index]
        guard !field.value.isEmpty else { return }
        if field.isProtected && item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyCustomField(index))
            return
        }
        if resumeOnReopen { resumedItem = item }
        if field.isProtected {
            copySecretToPasteboard(field.value, label: field.name)
        } else {
            writeToPasteboard(field.value, conceal: false)
            recordActivity()
            onHidePalette?()
            onShowMessage?(String(localized: "Copied \(field.name)"))
        }
    }

    func copyPlainValue(_ value: String, label: String) {
        guard !value.isEmpty else { return }
        if resumeOnReopen, let current = resumedItem ?? selectedItem {
            resumedItem = current
        }
        writeToPasteboard(value, conceal: false)
        recordActivity()
        onHidePalette?()
        onShowMessage?(String(localized: "Copied \(label)"))
    }

    func copySensitiveIdentityValue(_ value: String, label: String, item: BitwardenItem) {
        guard !value.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .revealSecrets)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(value, label: label)
    }

    func openPrimaryURL(for item: BitwardenItem) {
        guard let raw = item.uris.first?.uri.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return }
        let normalized = raw.contains("://") ? raw : "https://\(raw)"
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        if resumeOnReopen { resumedItem = item }
        recordActivity()
        NSWorkspace.shared.open(url)
        onHidePalette?()
    }

    // MARK: - CRUD & Folders

    func beginCreateItem(defaultType: BitwardenItem.ItemType = .login) {
        guard canWrite else { return }
        renamingFolder = nil
        var defaultFolder: String?
        var defaultOrgID: String?
        var defaultCollectionIDs: [String] = []
        switch activeFilter {
        case .folder(let fid, _):
            defaultFolder = fid
        case .organization(let orgID, _):
            if organizationKeys[orgID] != nil {
                defaultOrgID = orgID
            }
        case .collection(let colID, _):
            if let col = collections.first(where: { $0.id == colID }),
               organizationKeys[col.organizationId] != nil
            {
                defaultOrgID = col.organizationId
                defaultCollectionIDs = [colID]
            }
        default:
            break
        }
        let resolvedType: BitwardenItem.ItemType
        switch activeFilter {
        case .notes: resolvedType = .secureNote
        case .cards: resolvedType = .card
        case .identities: resolvedType = .identity
        default: resolvedType = defaultType
        }
        editorDraft = BitwardenItemDraft(
            organizationId: defaultOrgID,
            folderId: defaultFolder,
            collectionIds: defaultCollectionIDs,
            type: resolvedType)
        activeFormMode = .createItem
        recordActivity()
    }

    func openEditor(for item: BitwardenItem, bypassReprompt: Bool = false) {
        guard canWrite, current(item) else { return }
        renamingFolder = nil
        if !bypassReprompt, item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .editItem)
            return
        }
        editorDraft = BitwardenItemDraft(
            itemID: item.id,
            serverRevision: item.serverRevision,
            organizationId: item.organizationId,
            folderId: item.folderId,
            collectionIds: item.collectionIds,
            type: item.type,
            name: item.name,
            username: item.username,
            password: item.password,
            urisText: item.uris.map(\.uri).joined(separator: "\n"),
            uriMatches: Dictionary(
                item.uris.compactMap { uri in uri.match.map { (uri.uri, $0) } },
                uniquingKeysWith: { first, _ in first }),
            totpInput: item.totpRaw,
            notes: item.notes,
            card: item.card ?? .init(),
            identity: item.identity ?? .init(),
            sshKey: item.sshKey ?? .init(),
            fields: item.fields.map {
                BitwardenItemDraft.CustomFieldDraft(name: $0.name, value: $0.value, type: $0.type)
            },
            favorite: item.favorite,
            reprompt: item.reprompt,
            preservedRawData: item.preservedRawData)
        activeFormMode = .editItem(item.id)
        recordActivity()
    }

    func cancelForm() {
        guard !isSaving else { return }
        renamingFolder = nil
        activeFormMode = .none
        editorDraft = nil
        errorMessage = nil
    }

    private func current(_ item: BitwardenItem) -> Bool {
        items.contains { $0.id == item.id && $0.serverRevision == item.serverRevision && $0.isInTrash == item.isInTrash }
    }

    private func changedElsewhere() -> Bool {
        errorMessage = String(localized: "This item changed. Sync, then reopen it before editing.")
        if let errorMessage { onShowError?(errorMessage) }
        return false
    }

    private func finishWrite(_ ticket: UUID) async -> Bool {
        guard session.accepts(ticket) else { return false }
        let refreshed = await refresh(silent: true)
        guard session.accepts(ticket) else { return false }
        if !refreshed {
            needsRefresh = true
            onShowError?(String(localized: "Saved on the server. Sync again to refresh this view."))
        }
        return true
    }

    func saveDraft() async -> Bool {
        guard let draft = editorDraft else { return false }
        guard canWrite else { return false }
        let existingItem: BitwardenItem?
        if let id = draft.itemID {
            guard let live = items.first(where: { $0.id == id }), !live.isInTrash,
                live.serverRevision == draft.serverRevision else { return changedElsewhere() }
            existingItem = live
        } else {
            existingItem = nil
        }
        let ticket = session.generation
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = String(localized: "Item name is required.")
            return false
        }
        guard let endpoints = resolvedEndpoints else {
            errorMessage = BitwardenError.invalidServerURL.errorDescription
            return false
        }
        let normalizedOrgID = draft.organizationId.flatMap { $0.isEmpty ? nil : $0 }
        let existingOrgID = existingItem?.organizationId.flatMap { $0.isEmpty ? nil : $0 }
        if existingItem != nil && normalizedOrgID != existingOrgID {
            errorMessage = String(localized: "Moving an existing item between organizations isn't supported yet.")
            return false
        }
        let sanitizedCollections = BitwardenAssignmentPolicy.sanitizedCollectionIDs(
            draft.collectionIds,
            organizationID: normalizedOrgID,
            availableCollections: collections,
            existingCollectionIDs: existingItem?.collectionIds ?? [])
        let keys = encryptionKeys(forOrganizationID: normalizedOrgID)
        if let validationError = BitwardenAssignmentPolicy.validate(
            draftOrganizationID: normalizedOrgID,
            existingOrganizationID: existingOrgID,
            collectionIDs: sanitizedCollections,
            hasOrganizationKey: keys != nil,
            existingCollectionIDs: existingItem?.collectionIds ?? []
        ) {
            switch validationError {
            case .organizationChangeUnsupported:
                errorMessage = String(localized: "Moving an existing item between organizations isn't supported yet.")
            case .missingOrganizationKey:
                errorMessage = String(localized: "Organization encryption key is unavailable.")
            case .collectionRequired:
                errorMessage = String(localized: "Select at least one collection for an organization item.")
            }
            return false
        }
        guard let keys else {
            errorMessage = BitwardenError.cryptoFailed("Vault encryption keys are unavailable.").errorDescription
            return false
        }

        isSaving = true
        defer { isSaving = false }
        errorMessage = nil

        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            var cleanDraft = draft
            cleanDraft.name = trimmedName
            cleanDraft.organizationId = normalizedOrgID
            cleanDraft.collectionIds = sanitizedCollections
            let payload = try BitwardenCipherCodec.encodeCipherRequest(draft: cleanDraft, keys: keys)

            let responseDict: [String: Any]
            if let existingID = draft.itemID {
                responseDict = try await apiClient.updateCipher(
                    id: existingID, payload: payload, accessToken: token, endpoints: endpoints)
                if normalizedOrgID != nil,
                   Set(sanitizedCollections) != Set(existingItem?.collectionIds ?? [])
                {
                    do {
                        try await apiClient.updateCipherCollections(
                            id: existingID,
                            collectionIDs: sanitizedCollections,
                            accessToken: token,
                            endpoints: endpoints)
                    } catch {
                        needsRefresh = true
                        throw error
                    }
                }
            } else {
                responseDict = try await apiClient.createCipher(
                    payload,
                    organizationID: normalizedOrgID,
                    collectionIDs: sanitizedCollections,
                    accessToken: token,
                    endpoints: endpoints)
            }

            let createdOrUpdatedID = (responseDict["id"] as? String)
                ?? (responseDict["Id"] as? String)
                ?? draft.itemID

            guard await finishWrite(ticket) else { return false }
            if let targetID = createdOrUpdatedID {
                let updated = items.first { $0.id == targetID }
                selectedItem = updated
                if resumeOnReopen { resumedItem = updated }
            }
            activeFormMode = .none
            editorDraft = nil
            onShowMessage?(
                draft.itemID == nil
                    ? String(localized: "Bitwarden item created")
                    : String(localized: "Bitwarden item updated"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func toggleFavorite(for item: BitwardenItem) async -> Bool {
        guard canWrite, !item.isInTrash, current(item) else { return false }
        let ticket = session.generation
        isSaving = true
        defer { isSaving = false }
        let draft = BitwardenItemDraft(
            itemID: item.id,
            serverRevision: item.serverRevision,
            organizationId: item.organizationId,
            folderId: item.folderId,
            collectionIds: item.collectionIds,
            type: item.type,
            name: item.name,
            username: item.username,
            password: item.password,
            urisText: item.uris.map(\.uri).joined(separator: "\n"),
            uriMatches: Dictionary(
                item.uris.compactMap { uri in uri.match.map { (uri.uri, $0) } },
                uniquingKeysWith: { first, _ in first }),
            totpInput: item.totpRaw,
            notes: item.notes,
            card: item.card ?? .init(),
            identity: item.identity ?? .init(),
            sshKey: item.sshKey ?? .init(),
            fields: item.fields.map {
                BitwardenItemDraft.CustomFieldDraft(name: $0.name, value: $0.value, type: $0.type)
            },
            favorite: !item.favorite,
            reprompt: item.reprompt,
            preservedRawData: item.preservedRawData)
        guard let endpoints = resolvedEndpoints,
              let keys = encryptionKeys(forOrganizationID: draft.organizationId)
        else { return false }

        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            let payload = try BitwardenCipherCodec.encodeCipherRequest(draft: draft, keys: keys)
            _ = try await apiClient.updateCipher(
                id: item.id, payload: payload, accessToken: token, endpoints: endpoints)
            guard await finishWrite(ticket) else { return false }
            selectedItem = items.first { $0.id == item.id }
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func deleteItem(_ item: BitwardenItem) async -> Bool {
        guard let endpoints = resolvedEndpoints else { return false }
        guard canWrite, current(item) else { return false }
        let ticket = session.generation
        if item.isInTrash {
            guard let onConfirm else { return false }
            let confirmed = await onConfirm(
                String(localized: "Delete Permanently?"),
                String(localized: "Permanently delete \"\(item.name)\"? This cannot be undone."),
                String(localized: "Delete"))
            guard confirmed, session.accepts(ticket), canWrite, current(item) else { return false }
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            if item.isInTrash {
                try await apiClient.deleteCipherPermanently(
                    id: item.id, accessToken: token, endpoints: endpoints)
            } else {
                try await apiClient.softDeleteCipher(
                    id: item.id, accessToken: token, endpoints: endpoints)
            }
            guard await finishWrite(ticket) else { return false }
            if resumedItem?.id == item.id {
                resumedItem = nil
            }
            onShowMessage?(
                item.isInTrash
                    ? String(localized: "Item permanently deleted")
                    : String(localized: "Moved to Trash"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func restoreItem(_ item: BitwardenItem) async -> Bool {
        guard canWrite, item.isInTrash, current(item) else { return false }
        let ticket = session.generation
        guard let endpoints = resolvedEndpoints else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            try await apiClient.restoreCipher(id: item.id, accessToken: token, endpoints: endpoints)
            guard await finishWrite(ticket) else { return false }
            selectedItem = items.first { $0.id == item.id }
            onShowMessage?(String(localized: "Restored item"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func beginCreateFolder(renaming folder: BitwardenFolder? = nil) {
        guard canWrite else { return }
        renamingFolder = folder
        activeFormMode = .createFolder
        recordActivity()
    }

    func createFolder(name: String) async -> Bool {
        guard canWrite else { return false }
        let ticket = session.generation
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let keys = userKeys,
              let endpoints = resolvedEndpoints
        else { return false }

        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            guard let encName = try BitwardenCrypto.encryptEncString(trimmed, keys: keys) else {
                return false
            }
            let createdID: String?
            let renaming = renamingFolder
            if let folder = renaming {
                guard folders.contains(folder) else { return false }
                try await apiClient.renameFolder(
                    id: folder.id, encryptedName: encName, accessToken: token, endpoints: endpoints)
                createdID = folder.id
            } else {
                createdID = try await apiClient.createFolder(
                    encryptedName: encName, accessToken: token, endpoints: endpoints)
            }
            guard await finishWrite(ticket) else { return false }
            activeFormMode = .none
            renamingFolder = nil
            if let createdID,
               let folder = folders.first(where: { $0.id == createdID })
            {
                activeFilter = .folder(folder.id, folder.name)
            }
            onShowMessage?(renaming == nil ? String(localized: "Folder created") : String(localized: "Folder renamed"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func deleteFolder(_ folder: BitwardenFolder) async {
        guard canWrite, folders.contains(folder), let onConfirm, let endpoints = resolvedEndpoints else { return }
        let ticket = session.generation
        guard await onConfirm(
            String(localized: "Delete folder?"),
            String(localized: "Items in “\(folder.name)” will be kept without a folder."),
            String(localized: "Delete")), session.accepts(ticket), canWrite, folders.contains(folder) else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return }
            try await apiClient.deleteFolder(id: folder.id, accessToken: token, endpoints: endpoints)
            guard await finishWrite(ticket) else { return }
            if case .folder(let id, _) = activeFilter, id == folder.id { activeFilter = .all }
        } catch {
            guard session.accepts(ticket) else { return }
            onShowError?(error.localizedDescription)
        }
    }

    // MARK: - Private Crypto, Auth & Filter Helpers

    private func applyDecodedSync(
        _ decoded: BitwardenCipherCodec.DecodedSync,
        vaultPassword: String,
        isOffline: Bool
    ) {
        userKeys = decoded.userKeys
        organizationKeys = decoded.organizationKeys
        if !vaultPassword.isEmpty {
            sessionVaultPassword = vaultPassword
        }
        if !decoded.email.isEmpty {
            defaults.set(decoded.email, forKey: emailKey)
        }
        folders = decoded.folders
        collections = decoded.collections
        organizationNames = decoded.organizationNames
        items = decoded.items
        isUnlocked = true
        needsRefresh = false
        isOfflineSession = isOffline
        hasCachedOfflineVault = cache.hasCache
        errorMessage = nil
        applyFilters()
        resetAutoLockTimer()
    }

    private func applyFilters(preserveSelection: Bool = false) {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if let picker = autofillPicker, query.isEmpty {
            // Detection has no rows yet. Once verified, sort only the site's matches.
            var matches = picker.results(items, query: query) { matchesAutofill($0, at: $1) }
            matches.sort(by: order.precedes)
            publishResults(matches, preserveSelection: false)
            return
        }
        var list = items.filter { item in
            if autofillPicker != nil {
                return item.type == .login && !item.isInTrash
            }
            switch activeFilter {
            case .all:
                return !item.isInTrash
            case .favorites:
                return !item.isInTrash && item.favorite
            case .totp:
                return !item.isInTrash && item.totpConfig != nil
            case .logins:
                return !item.isInTrash && item.type == .login
            case .notes:
                return !item.isInTrash && item.type == .secureNote
            case .cards:
                return !item.isInTrash && item.type == .card
            case .identities:
                return !item.isInTrash && item.type == .identity
            case .sshKeys:
                return !item.isInTrash && item.type == .sshKey
            case .folder(let id, _):
                return !item.isInTrash && item.folderId == id
            case .collection(let id, _):
                return !item.isInTrash && item.collectionIds.contains(id)
            case .organization(let id, _):
                return !item.isInTrash && item.organizationId == id
            case .trash:
                return item.isInTrash
            }
        }

        if !query.isEmpty {
            let search = BitwardenQuery(query)
            list = list.filter(search.matches)
        }

        list.sort(by: order.precedes)
        if let autofillPicker {
            list = autofillPicker.results(list, query: query) { matchesAutofill($0, at: $1) }
        }
        publishResults(list, preserveSelection: autofillPicker == nil || preserveSelection)
    }

    private func publishResults(_ list: [BitwardenItem], preserveSelection: Bool) {
        filteredItems = list
        if preserveSelection, let sel = selectedItem, let match = list.first(where: { $0.id == sel.id }) {
            selectedItem = match
        } else {
            selectedItem = list.first
        }
        if let id = resumedItem?.id { resumedItem = items.first { $0.id == id && !$0.isInTrash } }
    }

    private func encryptionKeys(forOrganizationID orgID: String?) -> BitwardenCrypto.SymmetricKeyPair? {
        if let orgID, !orgID.isEmpty {
            return organizationKeys[orgID]
        }
        return userKeys
    }

    private func installAccessToken(_ response: BitwardenAPIClient.AuthResponse) {
        accessToken = response.accessToken
        let lifetime = response.expiresIn
        accessTokenExpiresAt = Date().addingTimeInterval(lifetime - min(30, lifetime / 2))
    }

    private func ensureAccessToken(endpoints: BitwardenServerEndpoints) async throws -> String {
        let ticket = session.generation
        if let token = accessToken, let exp = accessTokenExpiresAt, exp > Date() {
            return token
        }

        if authMethod == .password,
           let refresh = try? secretStore.secret(for: refreshTokenSecretAccount), !refresh.isEmpty {
            let response = try await apiClient.refreshAccessToken(refreshToken: refresh, endpoints: endpoints)
            guard session.accepts(ticket) else { throw BitwardenError.sessionExpired }
            installAccessToken(response)
            if let nextRefresh = response.refreshToken, !nextRefresh.isEmpty {
                try? secretStore.setSecret(nextRefresh, for: refreshTokenSecretAccount)
            }
            return response.accessToken
        }

        guard session.accepts(ticket) else { throw BitwardenError.sessionExpired }
        if authMethod == .apiKey {
            let creds = loadSavedAPIKeyCredentials()
            if !creds.clientID.isEmpty, !creds.clientSecret.isEmpty {
                let resp = try await apiClient.loginWithAPIKey(
                    clientID: creds.clientID,
                    clientSecret: creds.clientSecret,
                    deviceIdentifier: persistentDeviceID(),
                    endpoints: endpoints)
                guard session.accepts(ticket) else { throw BitwardenError.sessionExpired }
                installAccessToken(resp)
                return resp.accessToken
            }
        }

        if let pwd = sessionVaultPassword, !pwd.isEmpty, authMethod == .password {
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            let kdf = try await apiClient.prelogin(email: cleanEmail, endpoints: endpoints)
            guard session.accepts(ticket) else { throw BitwardenError.sessionExpired }
            let derived = try await Self.deriveKeysDetached(password: pwd, email: cleanEmail, kdf: kdf)
            guard session.accepts(ticket) else { throw BitwardenError.sessionExpired }
            let resp = try await apiClient.loginWithPassword(
                email: cleanEmail,
                passwordHash: derived.passwordHash,
                deviceIdentifier: persistentDeviceID(),
                endpoints: endpoints)
            guard session.accepts(ticket) else { throw BitwardenError.sessionExpired }
            installAccessToken(resp)
            if let nextRefresh = resp.refreshToken, !nextRefresh.isEmpty {
                try? secretStore.setSecret(nextRefresh, for: refreshTokenSecretAccount)
            }
            return resp.accessToken
        }

        throw BitwardenError.sessionExpired
    }

    private func persistentDeviceID() -> String {
        if let existing = defaults.string(forKey: deviceIDKey), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        defaults.set(generated, forKey: deviceIDKey)
        return generated
    }

    private func loadCachedKdfConfig() -> BitwardenKdfConfig {
        guard let data = defaults.data(forKey: kdfConfigKey),
              let config = try? JSONDecoder().decode(BitwardenKdfConfig.self, from: data)
        else { return .defaultPBKDF2 }
        return config
    }

    private func saveCachedKdfConfig(_ config: BitwardenKdfConfig) {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: kdfConfigKey)
        }
    }

    private var unlockedEmail: String? {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Pasteboard & Auto-Lock

    private func copySecretToPasteboard(_ secret: String, label: String) {
        guard !secret.isEmpty else { return }
        writeToPasteboard(secret, conceal: true)
        recordActivity()
        onHidePalette?()
        onShowMessage?(String(localized: "Copied \(label)"))
    }

    private func writeToPasteboard(_ value: String, conceal: Bool) {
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

    private func resetAutoLockTimer() {
        sessionController.resetAutoLockTimer()
    }

    // MARK: - Detached Workers

    private struct DerivedKeyMaterial: Sendable {
        let accountKey: Data
        let stretchedKey: BitwardenCrypto.SymmetricKeyPair
        let passwordHash: String
    }

    private nonisolated static func deriveKeysDetached(
        password: String,
        email: String,
        kdf: BitwardenKdfConfig
    ) async throws -> DerivedKeyMaterial {
        try await Task.detached(priority: .userInitiated) {
            let key = try BitwardenCrypto.deriveAccountKey(password: password, email: email, kdf: kdf)
            let stretched = try BitwardenCrypto.stretchAccountKey(key)
            let hash = try BitwardenCrypto.derivePasswordHash(accountKey: key, password: password)
            return DerivedKeyMaterial(accountKey: key, stretchedKey: stretched, passwordHash: hash)
        }.value
    }

    private nonisolated static func decodeSyncDetached(
        data: Data,
        stretchedKey: BitwardenCrypto.SymmetricKeyPair
    ) async throws -> BitwardenCipherCodec.DecodedSync {
        try await Task.detached(priority: .userInitiated) {
            try BitwardenCipherCodec.decodeSync(data: data, stretchedKey: stretchedKey)
        }.value
    }

    private func twoFactorTokenOwner(endpoints: BitwardenServerEndpoints, email: String) -> String {
        let base = endpoints.vaultBaseURL.absoluteString.lowercased()
        let user = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(base)|\(user)"
    }

    nonisolated static func friendlyNetworkMessage(for error: Error, serverLabel: String) -> String {
        if let bwError = error as? BitwardenError, let desc = bwError.errorDescription {
            return desc
        }
        guard let urlError = error as? URLError else {
            return error.localizedDescription
        }
        switch urlError.code {
        case .notConnectedToInternet:
            return String(localized: "You're offline. Check your internet connection and try again.")
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
            return String(localized: "Couldn't reach \(serverLabel). Double-check the server address.")
        case .timedOut:
            return String(localized: "\(serverLabel) took too long to respond. Try again in a moment.")
        case .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .secureConnectionFailed:
            return String(localized: "Couldn't verify the security certificate for \(serverLabel).")
        case .networkConnectionLost:
            return String(localized: "Connection to \(serverLabel) dropped. Try again.")
        default:
            return urlError.localizedDescription
        }
    }

    private nonisolated static func isNetworkUnavailableError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return true
            default:
                return false
            }
        }
        return false
    }
}
