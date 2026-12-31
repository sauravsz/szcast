import Foundation
import LocalAuthentication
import os

extension BitwardenService {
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

    func refresh(silent: Bool) async -> Bool {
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
            setNeedsRefresh(false)
            lastSyncDate = Date()
            if !silent {
                onShowMessage?(String(localized: "Bitwarden vault synced"))
            }
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            setNeedsRefresh(true)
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
        setOrganizationNames(decoded.organizationNames)
        items = decoded.items
        isUnlocked = true
        setNeedsRefresh(false)
        isOfflineSession = isOffline
        setHasCachedOfflineVault(cache.hasCache)
        errorMessage = nil
        applyFilters()
        resetAutoLockTimer()
    }

    func encryptionKeys(forOrganizationID orgID: String?) -> BitwardenCrypto.SymmetricKeyPair? {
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

    func ensureAccessToken(endpoints: BitwardenServerEndpoints) async throws -> String {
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

    func loadCachedKdfConfig() -> BitwardenKdfConfig {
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

    var unlockedEmail: String? {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Detached Workers

    struct DerivedKeyMaterial: Sendable {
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
