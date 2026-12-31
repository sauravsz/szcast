import Darwin
import Foundation
import LocalAuthentication
import os
#if canImport(SzcastBrowserLinkCore)
import SzcastBrowserLinkCore
#endif

/// Serves same-user local IPC for BrowserLinkHost across KeeSZ and Bitwarden without logging credentials.
@MainActor
final class BrowserLinkBridge {
    private struct EntryRef {
        let source: BrowserCredentialSource
        let id: String
        let reprompt: Bool
    }

    private struct Session {
        let requestID: String
        let hostname: String
        let entries: [EntryRef]
        let expiresAt: ContinuousClock.Instant
    }

    private struct VaultState {
        let configured: Bool
        let unlocked: Bool
        let canTouchIDUnlock: Bool
    }

    private let keeSZService: KeeSZService
    private let bitwardenService: BitwardenService
    private let isKeeSZEnabled: () -> Bool
    private let isBitwardenEnabled: () -> Bool
    private let siteList: BrowserSiteList
    private let logger = Logger(subsystem: "com.sauravsz.szcast", category: "BrowserLink")
    private var sessions: [String: Session] = [:]
    private var serverFD: Int32 = -1
    private var acceptTask: Task<Void, Never>?
    private var isPromptActive = false
    private var lastPromptByHost: [String: ContinuousClock.Instant] = [:]
    private static let maxSessions = 16
    private static let maxTrackedHosts = 128
    private static let hostCooldown: Duration = .seconds(15)
    private static let bitwardenNeverMatch = 5

    init?(
        keeSZService: KeeSZService,
        bitwardenService: BitwardenService,
        isKeeSZEnabled: @escaping () -> Bool = { true },
        isBitwardenEnabled: @escaping () -> Bool = { true },
        bundleID: String?
    ) {
        guard let siteList = BrowserSiteList(bundleID: bundleID) else { return nil }
        self.keeSZService = keeSZService
        self.bitwardenService = bitwardenService
        self.isKeeSZEnabled = isKeeSZEnabled
        self.isBitwardenEnabled = isBitwardenEnabled
        self.siteList = siteList
        keeSZService.onVaultLocked = { [weak self] in
            self?.clearSessions(for: .keesz)
        }
        bitwardenService.onVaultLocked = { [weak self] in
            self?.clearSessions(for: .bitwarden)
        }
        if isBitwardenEnabled() {
            bitwardenService.refreshCredentialPresence()
        }
    }

    isolated deinit {
        stop()
    }

    func start() {
        guard serverFD < 0 else { return }
        guard let fd = Self.openListeningSocket(at: siteList) else {
            logger.error("Browser Link socket could not be created")
            return
        }
        serverFD = fd
        acceptTask = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&descriptor, 1, 250)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if (descriptor.revents & Int16(POLLNVAL | POLLERR | POLLHUP)) != 0 { break }
                var clientAddr = sockaddr_un()
                var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.accept(fd, sockPtr, &addrLen)
                    }
                }
                if clientFD < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    break
                }
                guard let self else {
                    Darwin.close(clientFD)
                    break
                }
                Task.detached(priority: .userInitiated) {
                    await self.handleClient(fd: clientFD)
                }
            }
        }
    }

    func stop() {
        acceptTask?.cancel()
        acceptTask = nil
        clearSessions()
        if serverFD >= 0 {
            let fd = serverFD
            serverFD = -1
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        Self.removeSocketIfOwned(at: siteList.socketURL)
    }

    func clearSessions() {
        sessions.removeAll()
    }

    func clearSessions(for source: BrowserCredentialSource) {
        sessions = sessions.filter { !$0.value.entries.contains(where: { $0.source == source }) }
    }

    nonisolated private func handleClient(fd: Int32) async {
        defer { Darwin.close(fd) }
        BrowserLinkIPC.applySocketTimeout(fd: fd, seconds: 5)
        guard BrowserLinkIPC.isSameUser(fd: fd),
            let request = BrowserLinkIPC.readFrame(BrowserLinkRequest.self, fd: fd)
        else { return }
        BrowserLinkIPC.applySocketTimeout(fd: fd, seconds: 50)
        let response = await self.process(request)
        if let frame = try? BrowserLinkIPC.encodeFrame(response, limit: BrowserLinkIPC.maxResponseBytes) {
            BrowserLinkIPC.writeAll(fd: fd, data: frame)
        }
    }

    private func process(_ request: BrowserLinkRequest) async -> BrowserLinkResponse {
        guard request.version == "2", UUID(uuidString: request.requestID) != nil,
            let site = BrowserSite(request.hostname)
        else {
            return BrowserLinkResponse(requestID: request.requestID, status: "rejected")
        }
        pruneExpiredSessions()
        switch request.action {
        case "inline-status":
            return handleInlineStatus(requestID: request.requestID, site: site)
        case "probe":
            return await handleProbe(requestID: request.requestID, site: site, vault: request.vault)
        case "auto-probe":
            return await handleAutoProbe(requestID: request.requestID, site: site)
        case "redeem":
            return await handleRedeem(request: request, site: site)
        default:
            return BrowserLinkResponse(requestID: request.requestID, status: "rejected")
        }
    }

    private func vaultStates() -> [BrowserCredentialSource: VaultState] {
        let bwEnabled = isBitwardenEnabled()
        if bwEnabled && !bitwardenService.isUnlocked {
            bitwardenService.refreshCredentialPresence()
        }
        let ksConfigured = isKeeSZEnabled() && keeSZService.isConfigured
        let ksUnlocked = ksConfigured && keeSZService.isUnlocked
        let ksCanUnlock = ksConfigured && !ksUnlocked
            && keeSZService.touchIDEnabled && keeSZService.hasStoredPassword

        let bwConfigured = bwEnabled && bitwardenService.hasAccountConfigured
        let bwUnlocked = bwConfigured && bitwardenService.isUnlocked
        let bwCanUnlock = bwConfigured && !bwUnlocked
            && bitwardenService.touchIDEnabled && bitwardenService.hasStoredPassword

        return [
            .keesz: VaultState(configured: ksConfigured, unlocked: ksUnlocked, canTouchIDUnlock: ksCanUnlock),
            .bitwarden: VaultState(configured: bwConfigured, unlocked: bwUnlocked, canTouchIDUnlock: bwCanUnlock)
        ]
    }

    /// Passive check on field focus: never prompts Touch ID or exposes labels while locked.
    private func handleInlineStatus(requestID: String, site: BrowserSite) -> BrowserLinkResponse {
        makeInlineStateResponse(requestID: requestID, site: site, states: vaultStates())
    }

    private func makeInlineStateResponse(
        requestID: String, site: BrowserSite, states: [BrowserCredentialSource: VaultState]
    ) -> BrowserLinkResponse {
        let order = BrowserCredentialSource.allCases
        let configured = order.filter { states[$0]?.configured == true }
        guard !configured.isEmpty else {
            return BrowserLinkResponse(requestID: requestID, status: "provider-unavailable")
        }
        let lockedVaults = configured.filter { states[$0]?.unlocked == false }.map(\.rawValue)
        let unlockableVaults = configured.filter { states[$0]?.canTouchIDUnlock == true }.map(\.rawValue)
        let matches = matchingCandidates(for: site, states: states)
        if !matches.isEmpty {
            storeSession(
                Session(
                    requestID: requestID,
                    hostname: site.hostname,
                    entries: matches.map { EntryRef(source: $0.source, id: $0.id, reprompt: $0.reprompt) },
                    expiresAt: ContinuousClock.now.advanced(by: .seconds(60))))
            return BrowserLinkResponse(
                requestID: requestID,
                status: "choices",
                count: String(matches.count),
                labels: matches.map(\.displayLabel),
                sources: matches.map { $0.source.rawValue },
                reprompt: matches.map(\.reprompt),
                canUnlock: !unlockableVaults.isEmpty,
                lockedVaults: lockedVaults.isEmpty ? nil : lockedVaults,
                unlockableVaults: unlockableVaults.isEmpty ? nil : unlockableVaults)
        }
        if !lockedVaults.isEmpty {
            return BrowserLinkResponse(
                requestID: requestID,
                status: "locked",
                canUnlock: !unlockableVaults.isEmpty,
                lockedVaults: lockedVaults,
                unlockableVaults: unlockableVaults.isEmpty ? nil : unlockableVaults)
        }
        return BrowserLinkResponse(requestID: requestID, status: "no-matches")
    }

    private func handleProbe(
        requestID: String, site: BrowserSite, vault: String?
    ) async -> BrowserLinkResponse {
        let requestedSource: BrowserCredentialSource?
        if let vault {
            guard let parsed = BrowserCredentialSource(rawValue: vault) else {
                return BrowserLinkResponse(requestID: requestID, status: "rejected")
            }
            requestedSource = parsed
        } else {
            requestedSource = nil
        }

        let initialStates = vaultStates()
        guard initialStates.values.contains(where: \.configured) else {
            return BrowserLinkResponse(requestID: requestID, status: "provider-unavailable")
        }

        let targetSource: BrowserCredentialSource?
        if let requestedSource {
            targetSource = initialStates[requestedSource]?.canTouchIDUnlock == true ? requestedSource : nil
        } else if matchingCandidates(for: site, states: initialStates).isEmpty {
            targetSource = BrowserCredentialSource.allCases.first {
                initialStates[$0]?.canTouchIDUnlock == true
            }
        } else {
            targetSource = nil
        }

        if let targetSource {
            await unlockVault(targetSource)
        }
        return makeInlineStateResponse(requestID: requestID, site: site, states: vaultStates())
    }

    private func unlockVault(_ source: BrowserCredentialSource) async {
        guard !isPromptActive else { return }
        switch source {
        case .keesz:
            guard isKeeSZEnabled(), keeSZService.isConfigured, !keeSZService.isUnlocked,
                keeSZService.touchIDEnabled, keeSZService.hasStoredPassword
            else { return }
            isPromptActive = true
            defer { isPromptActive = false }
            _ = await keeSZService.authenticateWithTouchID()
        case .bitwarden:
            guard isBitwardenEnabled(), bitwardenService.hasAccountConfigured, !bitwardenService.isUnlocked,
                bitwardenService.touchIDEnabled, bitwardenService.hasStoredPassword,
                !bitwardenService.isAuthenticatingTouchID
            else { return }
            isPromptActive = true
            defer { isPromptActive = false }
            _ = await bitwardenService.unlockWithTouchID()
        }
    }

    private func handleAutoProbe(requestID: String, site: BrowserSite) async -> BrowserLinkResponse {
        guard isKeeSZEnabled(), keeSZService.isConfigured else {
            return BrowserLinkResponse(requestID: requestID, status: "no-matches")
        }
        if keeSZService.isUnlocked {
            guard !matchingKeeSZCandidates(for: site).isEmpty else {
                return BrowserLinkResponse(requestID: requestID, status: "no-matches")
            }
            guard beginAutoPrompt(for: site.hostname) else {
                return BrowserLinkResponse(requestID: requestID, status: "skipped")
            }
            defer { isPromptActive = false }
            let approved = await evaluateTouchID(reason: "Autofill \(site.hostname) from KeeSZ")
            guard approved, keeSZService.isUnlocked else {
                return BrowserLinkResponse(requestID: requestID, status: "skipped")
            }
        } else {
            guard (try? siteList.read().contains(site.hostname)) == true,
                keeSZService.touchIDEnabled, keeSZService.hasStoredPassword
            else {
                return BrowserLinkResponse(requestID: requestID, status: "no-matches")
            }
            guard beginAutoPrompt(for: site.hostname) else {
                return BrowserLinkResponse(requestID: requestID, status: "skipped")
            }
            defer { isPromptActive = false }
            let unlocked = await keeSZService.authenticateWithTouchID()
            guard unlocked, keeSZService.isUnlocked else {
                return BrowserLinkResponse(requestID: requestID, status: "skipped")
            }
        }
        let matches = matchingKeeSZCandidates(for: site)
        guard !matches.isEmpty else {
            return BrowserLinkResponse(requestID: requestID, status: "no-matches")
        }
        guard matches.count == 1, let match = matches.first else {
            return BrowserLinkResponse(requestID: requestID, status: "open-search")
        }
        storeSession(
            Session(
                requestID: requestID,
                hostname: site.hostname,
                entries: [EntryRef(source: .keesz, id: match.id, reprompt: false)],
                expiresAt: ContinuousClock.now.advanced(by: .seconds(15))))
        return BrowserLinkResponse(requestID: requestID, status: "auto-fill-ready")
    }

    private func handleRedeem(
        request: BrowserLinkRequest, site: BrowserSite
    ) async -> BrowserLinkResponse {
        // Consume immediately so the session stays strictly single-use across any async Touch ID await.
        guard let session = sessions.removeValue(forKey: request.requestID),
            ContinuousClock.now < session.expiresAt,
            session.hostname == site.hostname,
            let rawIndex = request.index,
            let index = Int(rawIndex),
            String(index) == rawIndex,
            session.entries.indices.contains(index)
        else {
            return BrowserLinkResponse(requestID: request.requestID, status: "rejected")
        }
        let target = session.entries[index]
        switch target.source {
        case .keesz:
            return redeemKeeSZ(requestID: request.requestID, targetID: target.id, site: site)
        case .bitwarden:
            return await redeemBitwarden(
                requestID: request.requestID,
                targetID: target.id,
                sessionRequiresReprompt: target.reprompt,
                site: site)
        }
    }

    private func redeemKeeSZ(
        requestID: String, targetID: String, site: BrowserSite
    ) -> BrowserLinkResponse {
        guard isKeeSZEnabled(), keeSZService.isUnlocked, let targetUUID = UUID(uuidString: targetID),
            let entry = keeSZService.activeEntries.first(where: { $0.uuid.flatMap(UUID.init(uuidString:)) == targetUUID })
        else {
            return BrowserLinkResponse(requestID: requestID, status: "rejected")
        }
        let candidate = BrowserCredentialCandidate(
            source: .keesz,
            id: targetUUID.uuidString,
            title: entry.title,
            username: entry.username,
            urls: keeSZService.autofillURLs(for: entry),
            hasPassword: !entry.password.isEmpty,
            isInRecycleBin: entry.isInRecycleBin)
        guard BrowserSiteMatcher.matches(candidate, site: site) else {
            return BrowserLinkResponse(requestID: requestID, status: "rejected")
        }
        keeSZService.recordActivity()
        return BrowserLinkResponse(
            requestID: requestID,
            status: "credentials",
            username: entry.username,
            password: entry.password)
    }

    private func redeemBitwarden(
        requestID: String,
        targetID: String,
        sessionRequiresReprompt: Bool,
        site: BrowserSite
    ) async -> BrowserLinkResponse {
        guard let initial = matchingBitwardenItem(id: targetID, site: site) else {
            return BrowserLinkResponse(requestID: requestID, status: "rejected")
        }
        let needsReprompt = initial.reprompt || sessionRequiresReprompt
        if needsReprompt {
            guard !isPromptActive else {
                return BrowserLinkResponse(requestID: requestID, status: "reprompt-cancelled")
            }
            isPromptActive = true
            defer { isPromptActive = false }
            let cleanTitle = initial.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = cleanTitle.isEmpty
                ? "Autofill \(site.hostname) from Bitwarden"
                : "Autofill \(cleanTitle) on \(site.hostname)"
            let approved = await evaluateTouchID(reason: reason)
            guard approved else {
                return BrowserLinkResponse(requestID: requestID, status: "reprompt-cancelled")
            }
        }
        // Re-verify live vault state and hostname match after any biometric prompt.
        guard let live = matchingBitwardenItem(id: targetID, site: site) else {
            return BrowserLinkResponse(requestID: requestID, status: "rejected")
        }
        bitwardenService.recordActivity()
        return BrowserLinkResponse(
            requestID: requestID,
            status: "credentials",
            username: live.username,
            password: live.password)
    }

    private func matchingBitwardenItem(id: String, site: BrowserSite) -> BitwardenItem? {
        guard isBitwardenEnabled(), bitwardenService.isUnlocked,
            let item = bitwardenService.items.first(where: { $0.id == id && $0.type == .login && !$0.isInTrash }),
            BrowserSiteMatcher.matches(bitwardenCandidate(item), site: site)
        else { return nil }
        return item
    }

    private func bitwardenCandidate(_ item: BitwardenItem) -> BrowserCredentialCandidate {
        BrowserCredentialCandidate(
            source: .bitwarden,
            id: item.id,
            title: item.name,
            username: item.username,
            urls: item.uris.filter { $0.match != Self.bitwardenNeverMatch }.map(\.uri),
            hasPassword: !item.password.isEmpty,
            isInRecycleBin: item.isInTrash,
            reprompt: item.reprompt)
    }

    private func matchingKeeSZCandidates(for site: BrowserSite) -> [BrowserCredentialCandidate] {
        let candidates = keeSZService.activeEntries.compactMap { entry -> BrowserCredentialCandidate? in
            guard let uuidString = entry.uuid, let uuid = UUID(uuidString: uuidString) else { return nil }
            return BrowserCredentialCandidate(
                source: .keesz,
                id: uuid.uuidString,
                title: entry.title,
                username: entry.username,
                urls: keeSZService.autofillURLs(for: entry),
                hasPassword: !entry.password.isEmpty,
                isInRecycleBin: entry.isInRecycleBin)
        }
        return BrowserSiteMatcher.match(entries: candidates, for: site)
    }

    private func matchingCandidates(
        for site: BrowserSite, states: [BrowserCredentialSource: VaultState]
    ) -> [BrowserCredentialCandidate] {
        var all: [BrowserCredentialCandidate] = []
        if states[.keesz]?.unlocked == true {
            for entry in keeSZService.activeEntries {
                guard let uuidString = entry.uuid, let uuid = UUID(uuidString: uuidString) else { continue }
                all.append(
                    BrowserCredentialCandidate(
                        source: .keesz,
                        id: uuid.uuidString,
                        title: entry.title,
                        username: entry.username,
                        urls: keeSZService.autofillURLs(for: entry),
                        hasPassword: !entry.password.isEmpty,
                        isInRecycleBin: entry.isInRecycleBin))
            }
        }
        if states[.bitwarden]?.unlocked == true {
            for item in bitwardenService.items where item.type == .login && !item.isInTrash {
                all.append(bitwardenCandidate(item))
            }
        }
        return BrowserSiteMatcher.match(entries: all, for: site)
    }

    private func beginAutoPrompt(for hostname: String) -> Bool {
        guard !isPromptActive else { return false }
        let now = ContinuousClock.now
        if let last = lastPromptByHost[hostname], now - last < Self.hostCooldown {
            return false
        }
        if lastPromptByHost.count >= Self.maxTrackedHosts {
            lastPromptByHost.removeAll()
        }
        lastPromptByHost[hostname] = now
        isPromptActive = true
        return true
    }

    private func evaluateTouchID(reason: String) async -> Bool {
        let context = LAContext()
        defer { context.invalidate() }
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
            context.biometryType == .touchID
        else { return false }
        return (try? await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)) == true
    }

    private func storeSession(_ session: Session) {
        if sessions.count >= Self.maxSessions,
            let oldest = sessions.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key
        {
            sessions.removeValue(forKey: oldest)
        }
        sessions[session.requestID] = session
    }

    private func pruneExpiredSessions() {
        let now = ContinuousClock.now
        sessions = sessions.filter { $0.value.expiresAt > now }
    }

    nonisolated private static func openListeningSocket(at siteList: BrowserSiteList) -> Int32? {
        do {
            try FileManager.default.createDirectory(
                at: siteList.directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: siteList.directory.path)
        } catch {
            return nil
        }
        let socketURL = siteList.socketURL
        removeSocketIfOwned(at: socketURL)
        guard let address = BrowserLinkIPC.makeUnixAddress(path: socketURL.path) else { return nil }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var mutableAddress = address
        let bound = withUnsafePointer(to: &mutableAddress) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return nil
        }
        guard Darwin.chmod(socketURL.path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            removeSocketIfOwned(at: socketURL)
            return nil
        }
        return fd
    }

    nonisolated private static func removeSocketIfOwned(at socketURL: URL) {
        var info = stat()
        guard lstat(socketURL.path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK, info.st_uid == getuid() else { return }
        Darwin.unlink(socketURL.path)
    }
}
