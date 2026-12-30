import AppKit
import Foundation

/// In-memory cache of evaluated extension bundles to eliminate redundant disk reads across command runs.
final class ExtensionBundleCache: @unchecked Sendable {
    static let shared = ExtensionBundleCache()
    private static let maxCachedBundles = 32
    private var cache: [URL: (mtime: Date, code: String)] = [:]
    private var order: [URL] = []
    private let lock = NSLock()

    func code(for url: URL) -> String? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        lock.lock()
        defer { lock.unlock() }
        if let entry = cache[url], entry.mtime == mtime {
            order.removeAll { $0 == url }
            order.append(url)
            return entry.code
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        cache[url] = (mtime, text)
        order.removeAll { $0 == url }
        order.append(url)
        while order.count > Self.maxCachedBundles {
            let oldest = order.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        return text
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
        order.removeAll()
    }
}

enum ExtensionSessionState: Equatable {
    case idle
    case launching
    case rendered(RenderTree)
    case failed(String)
    case needsPreferences(String)
    /// A no-view command that ran to completion.
    case finished
}

enum ExtensionLane: Equatable, Sendable {
    case foreground
    case background(requiresGrant: Bool)
}

/// Owns the installed set, the runtime and the running command.
@MainActor
@Observable
final class ExtensionManager: ExtensionRuntimeDelegate, ExtensionHostContext {
    struct SessionLease: Equatable, Sendable {
        let ownerID: String
        let commandID: String
        let sessionID: String
        let generation: Int
        let lane: ExtensionLane
    }

    private(set) var installed: [InstalledExtension] = []
    /// The store's newer version of each installed extension that has one, keyed by manifest name.
    private(set) var updates: [String: ExtensionListing] = [:]
    private(set) var updating: Set<String> = []
    private(set) var menuBars: ExtensionMenuBarManager?
    private(set) var state: ExtensionSessionState = .idle
    private(set) var running: ExtensionCommandRef?
    /// The command waits on a browser sign-in; resetting the palette now would end it.
    var isSigningIn: Bool { bridge.isSigningIn }
    /// Toasts the running command asked for, newest last.
    private(set) var toasts: [ExtensionToast] = []
    /// Depth of the extension's own navigation stack; >1 means Escape should pop rather than close.
    private(set) var navigationDepth = 1
    /// Each search-bar dropdown's choice, keyed by navigation depth + semantic key so re-renders
    /// preserve selection while pushed screens keep their own.
    private(set) var accessoryValues: [String: String] = [:]

    /// Off means nothing scanned, published or held: the feature costs an unused stored property.
    private(set) var isEnabled = false
    /// Whether the commands reach the launcher at all; independent of `isEnabled`.
    private(set) var showsInLauncher = true

    let storage: ExtensionStorage
    /// Extension-scoped state the launcher and Settings read through here, like `storage`.
    let appearances = ExtensionAppearanceStore()
    private let commandMetadata: ExtensionCommandMetadataStore
    private let storeVersions: ExtensionVersionStore
    @ObservationIgnored private let supportDirectory: URL
    @ObservationIgnored private let runtimeURL: URL?
    @ObservationIgnored private let catalogScanner: @Sendable () -> [InstalledExtension]
    @ObservationIgnored private let bundleLoader: @Sendable (URL) async throws -> String
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let backgroundTimeoutOverride: TimeInterval?
    @ObservationIgnored private let runtime: ExtensionRuntime
    @ObservationIgnored private let bridge: ExtensionHostBridge
    @ObservationIgnored private weak var appIndex: AppIndex?
    @ObservationIgnored private weak var coordinator: ExtensionCoordinator?

    /// The entry ids an uninstall invalidated, so another feature can drop what it keyed to them.
    @ObservationIgnored var onDidUninstall: (([String]) -> Void)?
    /// The uninstalled extension name (covers widget-only extensions with zero commands).
    @ObservationIgnored var onDidUninstallExtension: ((String) -> Void)?
    /// Asked once per schedulable command, on the first manual run. Nil consents to nothing.
    @ObservationIgnored var onBackgroundConsent: ((String, String, TimeInterval) async -> Bool)?

    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var foregroundLease: SessionLease?
    @ObservationIgnored private var foregroundHostContext: ManagerSessionHostContext?
    @ObservationIgnored private var backgroundSessionID: String?
    @ObservationIgnored private var backgroundLease: SessionLease?
    @ObservationIgnored private var backgroundHostContext: ManagerSessionHostContext?
    @ObservationIgnored private var backgroundRef: ExtensionCommandRef?
    @ObservationIgnored private var backgroundContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var backgroundResult: Bool?
    @ObservationIgnored private var backgroundFailure: String?
    @ObservationIgnored private var backgroundRevoked = false
    @ObservationIgnored private var backgroundGeneration = 0
    @ObservationIgnored private var backgroundTask: Task<Void, Never>?
    @ObservationIgnored private var refreshNowTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var lastRefreshRefusalForTesting: String?
    var pendingRefreshNowCount: Int { refreshNowTasks.count }
    @ObservationIgnored private var enableGeneration: UInt64 = 0
    @ObservationIgnored private var runGeneration = 0
    @ObservationIgnored private var stoppingToken: UInt64 = 0
    @ObservationIgnored private var stoppingSession: Task<Void, Never>?
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?
    @ObservationIgnored private var toastDismissTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var toastDismissTokens: [Int: UUID] = [:]
    @ObservationIgnored private var nextToastID = 1
    @ObservationIgnored private var searchState = ExtensionSearchState()

    init(
        runtimeURL: URL? = nil,
        storageDirectory: URL = ExtensionCatalog.storageDirectory(),
        commandMetadataFile: URL = ExtensionCatalog.commandMetadataFile(),
        storeVersionsFile: URL = ExtensionCatalog.storeVersionsFile(),
        supportDirectory: URL = ExtensionCatalog.supportRoot(),
        catalogScanner: (@Sendable () -> [InstalledExtension])? = nil,
        bundleLoader: (@Sendable (URL) async throws -> String)? = nil,
        now: @escaping @MainActor () -> Date = Date.init,
        backgroundTimeoutOverride: TimeInterval? = nil
    ) {
        storage = ExtensionStorage(directory: storageDirectory)
        commandMetadata = ExtensionCommandMetadataStore(fileURL: commandMetadataFile)
        storeVersions = ExtensionVersionStore(fileURL: storeVersionsFile)
        self.supportDirectory = supportDirectory
        self.runtimeURL = runtimeURL
        self.catalogScanner = catalogScanner ?? { ExtensionCatalog.scan() }
        self.bundleLoader = bundleLoader ?? { bundle in
            ExtensionBundleCache.shared.code(for: bundle) ?? ""
        }
        self.now = now
        self.backgroundTimeoutOverride = backgroundTimeoutOverride
        bridge = ExtensionHostBridge()
        runtime = ExtensionRuntime(hostAPI: bridge, runtimeURL: runtimeURL)
        runtime.setDelegate(self)
    }

    var diagnosticsRuntimeCounts: (timers: Int, hostCalls: Int, idleWaiters: Int) {
        runtime.diagnosticsCounts
    }

    var hasPendingPrewarmTask: Bool { prewarmTask != nil }
    var isDrainingSession: Bool { stoppingSession != nil }
    var hasActiveForegroundSession: Bool { sessionID != nil }
    var hasActiveBackgroundSession: Bool { backgroundSessionID != nil }

    func isCurrent(_ lease: SessionLease) -> Bool {
        isCurrent(
            owner: lease.ownerID,
            command: lease.commandID,
            session: lease.sessionID,
            generation: lease.generation,
            lane: lease.lane)
    }

    func isCurrent(
        owner ownerID: String,
        command commandID: String,
        session: String,
        generation: Int,
        lane: ExtensionLane
    ) -> Bool {
        guard isEnabled,
            let owner = extensionNamed(ownerID),
            let command = owner.command(named: commandID)
        else { return false }
        let ref = ExtensionCommandRef(extensionName: ownerID, commandName: commandID)
        switch lane {
        case .foreground:
            return sessionID == session && runGeneration == generation && running == ref
        case .background(let requiresGrant):
            guard backgroundSessionID == session,
                backgroundGeneration == generation,
                !backgroundRevoked,
                backgroundRef == ref
            else { return false }
            guard requiresGrant else { return true }
            let metadata = commandMetadata.metadata(extension: ownerID, command: commandID)
            let expected = grantKey(for: owner, command: command, mode: .background)
            return metadata.backgroundEnabled
                && ExtensionGrantPolicy.canReuseApproval(
                    stored: metadata.backgroundGrantKey, incoming: expected)
        }
    }

    /// Wires collaborators only; the coordinator decides whether anything scans.
    func start(appIndex: AppIndex, coordinator: ExtensionCoordinator) {
        self.appIndex = appIndex
        self.coordinator = coordinator
        runtime.setDelegate(self)
        // Not gated on `isEnabled`: a stranded workspace is ours whether or not the feature is on.
        let temp = FileManager.default.temporaryDirectory
        Task.detached(priority: .utility) { ExtensionCleanup.sweepWorkspaces(in: temp) }
    }

    // MARK: - The switches

    /// Idempotent both ways, so launch and the switch are the same call.
    func setEnabled(_ enabled: Bool) async {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        enableGeneration &+= 1
        let token = enableGeneration
        guard enabled else {
            runGeneration &+= 1
            backgroundGeneration &+= 1
            backgroundRevoked = true
            prewarmTask?.cancel()
            prewarmTask = nil
            for task in refreshNowTasks.values { task.cancel() }
            refreshNowTasks.removeAll()
            backgroundTask?.cancel()
            backgroundTask = nil
            installed = []
            updates = [:]
            appIndex?.setExtensionCommands([])
            menuBars?.stop()
            menuBars = nil
            await abortBackgroundRun(revoked: true)
            guard enableGeneration == token else { return }
            await stop()
            guard enableGeneration == token else { return }
            await runtime.shutdownAsync()
            guard enableGeneration == token else { return }
            commandMetadata.flush()
            return
        }
        if let coordinator {
            menuBars = ExtensionMenuBarManager(
                storage: storage,
                commandMetadata: commandMetadata,
                supportDirectory: supportDirectory,
                now: now,
                makeExecution: { [weak self, weak coordinator] owner, command, type in
                    guard let self, let coordinator else { return nil }
                    let host = ExtensionMenuBarHost(
                        owner: owner, command: command, launchType: type, storage: self.storage,
                        manager: self, coordinator: coordinator)
                    let bridge = self.bridge.scoped(to: host)
                    return .init(
                        runtime: ExtensionRuntime(
                            hostAPI: bridge,
                            runtimeURL: self.runtimeURL,
                            priority: type == .background ? .utility : .userInitiated),
                        stop: {
                            bridge.sessionEnded()
                        }, enableInteraction: { host.enableInteraction() })
                },
                onError: { [weak coordinator] message, owner, needsPreferences in
                    coordinator?.showHUD(message)
                    if needsPreferences { coordinator?.showExtensionSettings(for: owner) }
                })
        }
        await refresh()
        guard enableGeneration == token, isEnabled else { return }
        ensureBackgroundLoop()
    }

    func setShowsInLauncher(_ shows: Bool) {
        guard shows != showsInLauncher else { return }
        showsInLauncher = shows
        publishLauncherEntries()
    }

    // MARK: - Installed set

    func refresh() async {
        guard isEnabled else { return }
        let scanner = catalogScanner
        let found = await Task.detached(priority: .utility) { scanner() }.value
        guard isEnabled else { return }
        for owner in found {
            reconcileProvenance(for: owner, sourceIdentity: sourceIdentity(for: owner))
        }
        if found != installed {
            installed = found
            publishLauncherEntries()
            restartBackgroundLoop()
        }
        menuBars?.synchronize(found)
        prewarmRuntimeIfNeeded()
    }

    func extensionNamed(_ name: String) -> InstalledExtension? {
        installed.first { $0.manifest.name == name }
    }

    /// Built from the installed set, not `AppIndex`: a shortcut can fire before a row ever exists.
    func launcherEntry(forEntryID entryID: String) -> AppEntry? {
        guard let reference = ExtensionCommandRef(entryID: entryID),
            let owner = extensionNamed(reference.extensionName),
            let command = owner.command(named: reference.commandName)
        else { return nil }
        return entry(for: command, in: owner)
    }

    private func publishLauncherEntries() {
        guard isEnabled, showsInLauncher else {
            appIndex?.setExtensionCommands([])
            return
        }
        let entries =
            installed
            .flatMap { owner in owner.manifest.commands.map { entry(for: $0, in: owner) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        appIndex?.setExtensionCommands(entries)
    }

    /// One command as a row; a chosen appearance replaces the shipped icon for all of them.
    func entry(for command: ExtensionCommand, in owner: InstalledExtension) -> AppEntry {
        let appearance = appearances.appearance(for: owner.manifest.name)
        let reference = ExtensionCommandRef(
            extensionName: owner.manifest.name, commandName: command.name)
        let metadata = commandMetadata.metadata(
            extension: owner.manifest.name, command: command.name)
        // A dropped `interval` retires the dot with it, however stale the stored flag is.
        let schedulable = ExtensionRefreshPolicy.isSchedulable(
            mode: command.mode, interval: command.interval)
        return AppEntry(
            id: reference.entryID,
            name: command.title,
            url: owner.directory,
            bundleID: nil,
            kind: .extensionCommand,
            subtitle: ExtensionRefreshPolicy.displaySubtitle(
                manifest: command.subtitle, override: metadata.subtitle, ownerTitle: owner.title),
            backgroundRefresh: ExtensionRefreshPolicy.indicator(
                schedulable: schedulable, backgroundEnabled: metadata.backgroundEnabled,
                lastError: metadata.lastError),
            keywords: command.keywords,
            iconOverride: icon(for: command, in: owner, appearance: appearance),
            ownerName: owner.title, installedAt: owner.installedAt,
            acceptsArguments: !command.arguments.isEmpty)
    }

    /// Persist and re-publish, so rows change under the user rather than on the next scan.
    func setAppearance(_ appearance: ExtensionAppearance?, for extensionName: String) {
        appearances.set(appearance, for: extensionName)
        publishLauncherEntries()
    }

    private func icon(
        for command: ExtensionCommand, in owner: InstalledExtension,
        appearance: ExtensionAppearance?
    ) -> EntryIcon {
        if let appearance {
            return .tintedSymbol(name: appearance.symbol, tint: appearance.tint.symbolTint)
        }
        guard let path = commandIconPath(command, in: owner) ?? owner.iconPath else {
            return .symbol("puzzlepiece.extension")
        }
        return .artwork(path: path, extent: ExtensionIconCache.extent)
    }

    private func commandIconPath(_ command: ExtensionCommand, in owner: InstalledExtension) -> String? {
        guard let icon = command.icon else { return nil }
        let candidate = owner.directory.appendingPathComponent("assets").appendingPathComponent(icon)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate.path : nil
    }

    // MARK: - Install / uninstall

    func install(from source: URL) async throws {
        try requireUnreviewedSourceAllowed()
        if let candidate = try? ExtensionManifest.load(directory: source) {
            await stopActiveWork(forExtensionNamed: candidate.name)
        }
        let installedExtension = try ExtensionCatalog.install(from: source)
        ExtensionBundleCache.shared.clear()
        storeVersions.record(nil, for: installedExtension.manifest.name, sourceKind: .localUnverified)
        updates[installedExtension.manifest.name] = nil
        reconcileProvenance(for: installedExtension, sourceIdentity: .localUnverified)
        await refresh()
    }

    /// Store-only is the default: any other source needs the user to have turned it on.
    private func requireUnreviewedSourceAllowed() throws {
        guard ExtensionInstallPolicy.allowsUnreviewedSources() else {
            throw ExtensionInstallPolicyError.storeOnly
        }
    }

    /// Scanned off-main: it reads a manifest per directory, and a full Raycast install is dozens.
    func raycastImportCandidates() async -> [RaycastImportCandidate] {
        let candidates = await Task.detached(priority: .userInitiated) {
            ExtensionCatalog.importableFromRaycast()
        }.value
        let have = Set(installed.map(\.manifest.name))
        return candidates.map {
            RaycastImportCandidate(installed: $0, isInstalled: have.contains($0.manifest.name))
        }
    }

    func install(
        _ listing: ExtensionListing,
        onProgress: @Sendable @escaping (ExtensionInstaller.Progress) -> Void
    ) async throws {
        try await installFromStore(listing, onProgress: onProgress)
        await refresh()
    }

    /// Progress is reported per step: building from source can take minutes.
    @discardableResult
    func install(
        _ source: ExtensionGitHubSource, packageManager: ExtensionPackageManager,
        additionalSearchPaths: [String],
        onProgress: @Sendable @escaping (ExtensionInstaller.Progress) -> Void
    ) async throws -> InstalledExtension {
        try requireUnreviewedSourceAllowed()
        let installer = ExtensionInstaller(
            packageManager: packageManager, additionalSearchPaths: additionalSearchPaths)
        let installed = try await installer.install(source, onProgress: onProgress)
        ExtensionBundleCache.shared.clear()
        let identity = ExtensionSourceIdentity.github(
            owner: source.owner, repository: source.repository, path: source.path, ref: source.ref)
        storeVersions.record(
            nil, for: installed.manifest.name, sourceKind: .github,
            sourceHandle: "\(source.owner)/\(source.repository)",
            githubPath: source.path, githubRef: source.ref)
        updates[installed.manifest.name] = nil
        reconcileProvenance(for: installed, sourceIdentity: identity)
        await refresh()
        return installed
    }

    /// Refreshes once at the end, and returns what failed so the pane can name it.
    @discardableResult
    func importAllFromRaycast(
        _ candidates: [InstalledExtension], onProgress: (Int) -> Void = { _ in }
    ) async -> [String] {
        // Whatever sits in Raycast's folder is not necessarily from its store: dev builds and
        // GitHub installs land there too, so it takes the unreviewed path.
        guard ExtensionInstallPolicy.allowsUnreviewedSources() else {
            return candidates.map(\.title)
        }
        var failed: [String] = []
        for (index, candidate) in candidates.enumerated() {
            do {
                await stopActiveWork(forExtensionNamed: candidate.manifest.name)
                let imported = try ExtensionCatalog.install(from: candidate.directory)
                ExtensionBundleCache.shared.clear()
                storeVersions.record(
                    nil, for: imported.manifest.name, sourceKind: .raycastImport)
                updates[imported.manifest.name] = nil
                reconcileProvenance(for: imported, sourceIdentity: .localUnverified)
            } catch {
                failed.append(candidate.title)
            }
            onProgress(index + 1)
        }
        await refresh()
        return failed
    }

    // MARK: - Updates

    /// Asked when Settings opens; a lookup that fails is skipped rather than reported.
    func checkForUpdates() async {
        guard isEnabled else { return }
        let tracked = storeVersions.tracked
        let lookups = installed.map(\.manifest).filter { tracked.contains($0.name) }
        let client = ExtensionStoreClient()
        let latest = await withTaskGroup(of: ExtensionListing?.self) { group in
            for manifest in lookups {
                let handle =
                    storeVersions.provenance(for: manifest.name)?.sourceHandle
                    ?? manifest.storeHandle
                let name = manifest.name
                group.addTask { try? await client.lookup(handle: handle, name: name) }
            }
            var found: [ExtensionListing] = []
            for await listing in group {
                if let listing { found.append(listing) }
            }
            return found
        }
        guard isEnabled, !Task.isCancelled else { return }
        updates = Dictionary(
            storeVersions.reconcile(with: latest).map { ($0.name, $0) }, uniquingKeysWith: { $1 })
    }

    /// One at a time, like an import; returns the titles that failed so the pane can name them.
    func update(_ names: [String]) async -> [String] {
        guard isEnabled else { return [] }
        updating.formUnion(names)
        var failed: [String] = []
        for name in names {
            defer { updating.remove(name) }
            guard isEnabled, let listing = updates[name] else { continue }
            do {
                try await installFromStore(listing, onProgress: { _ in })
            } catch {
                failed.append(listing.title)
            }
        }
        await refresh()
        return failed
    }

    /// Replaces only the extension's directory after staging and stops active sessions first.
    private func installFromStore(
        _ listing: ExtensionListing,
        onProgress: @Sendable @escaping (ExtensionInstaller.Progress) -> Void
    ) async throws {
        // The URL comes back from a remote response; store-only means it must name the store.
        guard ExtensionInstallPolicy.isTrustedDownloadURL(listing.downloadURL) else {
            throw ExtensionInstallPolicyError.untrustedDownloadHost(listing.downloadURL.host ?? "")
        }
        await stopActiveWork(forExtensionNamed: listing.name)
        let installed = try await ExtensionInstaller().install(listing, onProgress: onProgress)
        ExtensionBundleCache.shared.clear()
        let handle = installed.manifest.storeHandle
        let identity = ExtensionSourceIdentity.store(handle: handle, listingID: listing.id)
        storeVersions.record(
            listing.commitSHA, for: installed.manifest.name, sourceKind: .store,
            sourceHandle: handle, listingID: listing.id)
        updates[installed.manifest.name] = nil
        reconcileProvenance(for: installed, sourceIdentity: identity)
    }

    /// A folder or GitHub install is the user's own copy, so the store has nothing to offer it.
    private func untrack(_ name: String) {
        storeVersions.forget(name)
        updates[name] = nil
    }

    /// Takes everything keyed to it: files, storage, icon, and its shortcuts.
    func uninstall(_ installedExtension: InstalledExtension) async {
        let name = installedExtension.manifest.name
        let entryIDs = installedExtension.manifest.commands.map {
            ExtensionCommandRef(extensionName: name, commandName: $0.name).entryID
        }
        installed.removeAll { $0.manifest.name == name }
        for entryID in entryIDs {
            refreshNowTasks.removeValue(forKey: entryID)?.cancel()
        }
        await stopActiveWork(forExtensionNamed: name)
        try? ExtensionCatalog.uninstall(installedExtension)
        ExtensionBundleCache.shared.clear()
        storage.removeAll(extension: name)
        commandMetadata.removeAll(extension: name)
        commandMetadata.flush()
        untrack(name)
        appearances.set(nil, for: name)
        onDidUninstall?(entryIDs)
        onDidUninstallExtension?(name)
        await refresh()
    }

    private func stopActiveWork(forExtensionNamed name: String) async {
        menuBars?.remove(extensionName: name)
        if running?.extensionName == name { await stop() }
        if backgroundRef?.extensionName == name {
            await abortBackgroundRun(revoked: true)
        }
    }

    private func sourceIdentity(for owner: InstalledExtension) -> ExtensionSourceIdentity {
        guard let provenance = storeVersions.provenance(for: owner.manifest.name) else {
            return .localUnverified
        }
        switch provenance.sourceKind {
        case .store:
            return .store(
                handle: provenance.sourceHandle ?? owner.manifest.storeHandle,
                listingID: provenance.listingID)
        case .github:
            let parts = (provenance.sourceHandle ?? "").split(separator: "/").map(String.init)
            guard parts.count >= 2 else { return .localUnverified }
            return .github(
                owner: parts[0],
                repository: parts[1],
                path: provenance.githubPath ?? "",
                ref: provenance.githubRef ?? "")
        case .localUnverified, .raycastImport, .legacyUnverified:
            return .localUnverified
        }
    }

    private func grantKey(
        for owner: InstalledExtension,
        command: ExtensionCommand,
        mode: ExtensionUnattendedMode,
        sourceIdentity override: ExtensionSourceIdentity? = nil
    ) -> ExtensionGrantKey {
        ExtensionGrantKey(
            ownerID: owner.manifest.name,
            sourceIdentity: override ?? sourceIdentity(for: owner),
            commandID: command.name,
            unattendedMode: mode,
            capabilityRevision: ExtensionCapabilityRevision(
                modeRaw: command.mode.rawValue, intervalSeconds: command.interval)
        )
    }

    private func reconcileProvenance(
        for owner: InstalledExtension,
        sourceIdentity: ExtensionSourceIdentity
    ) {
        var keys: [String: (background: ExtensionGrantKey?, menuBar: ExtensionGrantKey?)] = [:]
        for command in owner.manifest.commands {
            let bgKey =
                ExtensionRefreshPolicy.isSchedulable(mode: command.mode, interval: command.interval)
                ? grantKey(
                    for: owner, command: command, mode: .background, sourceIdentity: sourceIdentity)
                : nil
            let menuKey =
                command.mode == .menuBar
                ? grantKey(
                    for: owner, command: command, mode: .menuBar, sourceIdentity: sourceIdentity)
                : nil
            keys[command.name] = (background: bgKey, menuBar: menuKey)
        }
        commandMetadata.reconcileProvenance(
            extension: owner.manifest.name, sourceIdentity: sourceIdentity, commandKeys: keys)
    }

    // MARK: - Running a command

    func resolve(_ entry: AppEntry) -> (InstalledExtension, ExtensionCommand)? {
        guard let reference = ExtensionCommandRef(entryID: entry.id),
            let owner = extensionNamed(reference.extensionName),
            let command = owner.command(named: reference.commandName)
        else { return nil }
        return (owner, command)
    }

    /// A deep link names owner/extension/command; the owner is a hint, the slug decides.
    func resolve(_ link: ExtensionDeepLink) -> (InstalledExtension, ExtensionCommand)? {
        let candidates = installed.filter { link.matches(manifestName: $0.manifest.name) }
        guard
            let owner = link.extensionCandidates.lazy.compactMap({ want in
                candidates.first { $0.manifest.name.lowercased() == want.lowercased() }
            }).first ?? candidates.first,
            let command = owner.manifest.commands.first(where: {
                $0.name.lowercased() == link.commandName.lowercased()
            })
        else { return nil }
        return (owner, command)
    }

    func run(_ entry: AppEntry, arguments: [String: String] = [:]) async {
        guard let (owner, command) = resolve(entry) else {
            state = .failed(ExtensionLaunchError.unknownCommand(entry.id).localizedDescription)
            return
        }
        await run(owner, command: command, arguments: arguments)
    }

    func run(
        _ owner: InstalledExtension, command: ExtensionCommand, arguments: [String: String] = [:],
        fallbackText: String? = nil, launchType: ExtensionLaunchType = .userInitiated,
        launchContext: [String: RenderValue] = [:]
    ) async {
        guard isEnabled else { return }
        if command.mode == .menuBar || (command.mode == .noView && launchType == .background) {
            let key =
                command.mode == .menuBar
                ? grantKey(for: owner, command: command, mode: .menuBar) : nil
            menuBars?.run(
                owner, command: command, arguments: arguments, type: launchType,
                context: launchContext, grantKey: key)
            return
        }
        runGeneration &+= 1
        let activeRun = runGeneration
        prewarmTask?.cancel()
        prewarmTask = nil
        await endSession(prewarm: false)
        guard isEnabled, activeRun == runGeneration else { return }
        let schemas = owner.manifest.preferences + command.preferences
        let missing = storage.missingRequiredPreferences(
            extension: owner.manifest.name, schemas: schemas)
        guard missing.isEmpty else {
            running = ExtensionCommandRef(
                extensionName: owner.manifest.name, commandName: command.name)
            state = .needsPreferences(
                ExtensionLaunchError.missingPreferences(missing).localizedDescription)
            return
        }
        guard let bundle = owner.bundleURL(for: command) else {
            running = ExtensionCommandRef(
                extensionName: owner.manifest.name, commandName: command.name)
            state = .failed(ExtensionLaunchError.notBuilt(command.title).localizedDescription)
            return
        }

        running = ExtensionCommandRef(extensionName: owner.manifest.name, commandName: command.name)
        navigationDepth = 1
        state = .launching

        // The runtime holds one context: a background tick in flight yields to the manual run.
        await abortBackgroundRun()
        guard isEnabled, activeRun == runGeneration else { return }

        // A first manual run used to arm the schedule silently, which meant one click bought
        // permanent unattended execution. Consent is now explicit, and asked once per command.
        if ExtensionRefreshPolicy.isSchedulable(mode: command.mode, interval: command.interval),
            let interval = command.interval,
            !commandMetadata.metadata(
                extension: owner.manifest.name, command: command.name
            ).backgroundAsked,
            let consentPrompt = onBackgroundConsent
        {
            let approved = await consentPrompt(owner.manifest.title, command.title, interval)
            guard isEnabled, activeRun == runGeneration else { return }
            let source = sourceIdentity(for: owner)
            commandMetadata.markBackgroundAsked(
                extension: owner.manifest.name, command: command.name, sourceIdentity: source)
            if approved {
                commandMetadata.activateBackgroundRefresh(
                    extension: owner.manifest.name,
                    command: command.name,
                    now: now(),
                    grantKey: grantKey(
                        for: owner, command: command, mode: .background, sourceIdentity: source))
                restartBackgroundLoop()
            }
            commandMetadata.flush()
        }

        let supportPath = supportDirectory.appendingPathComponent(ExtensionCatalog.safeName(owner.manifest.name))
        try? FileManager.default.createDirectory(at: supportPath, withIntermediateDirectories: true)

        do {
            // No-op while a context is already up; after `stop()` this builds a fresh one.
            try await runtime.boot(config: .current(supportDirectory: supportPath))
        } catch {
            if activeRun == runGeneration {
                state = .failed(error.localizedDescription)
            }
            return
        }
        guard isEnabled, activeRun == runGeneration else { return }

        // Reading a few hundred KB of bundle is IO; keep it off the main actor with in-memory caching.
        let loader = bundleLoader
        let code = await Task.detached(priority: .userInitiated) {
            (try? await loader(bundle)) ?? ""
        }.value
        guard isEnabled, activeRun == runGeneration else { return }
        guard !code.isEmpty else {
            state = .failed(ExtensionLaunchError.notBuilt(command.title).localizedDescription)
            return
        }

        let session = UUID().uuidString
        let lease = SessionLease(
            ownerID: owner.manifest.name,
            commandID: command.name,
            sessionID: session,
            generation: activeRun,
            lane: .foreground)
        sessionID = session
        foregroundLease = lease
        let hostContext = ManagerSessionHostContext(lease: lease, manager: self, storage: storage)
        foregroundHostContext = hostContext
        bridge.context = hostContext
        let context = makeLaunchContext(
            owner: owner, command: command, arguments: arguments, supportPath: supportPath,
            fallbackText: fallbackText,
            launchType: command.mode == .view ? .userInitiated : launchType,
            launchContext: launchContext)

        await runtime.start(
            session: session, code: code, file: bundle, mode: command.mode, context: context)
    }

    private func makeLaunchContext(
        owner: InstalledExtension, command: ExtensionCommand, arguments: [String: String],
        supportPath: URL, fallbackText: String? = nil, launchType: ExtensionLaunchType,
        launchContext: [String: RenderValue] = [:]
    ) -> ExtensionLaunchContext {
        let schemas = owner.manifest.preferences + command.preferences
        return ExtensionLaunchContext(
            extensionName: owner.manifest.name,
            extensionTitle: owner.title,
            commandName: command.name,
            commandMode: command.mode,
            assetsPath: owner.assetsPath,
            supportPath: supportPath.path,
            preferences: storage.resolvedPreferences(
                extension: owner.manifest.name, schemas: schemas),
            caches: storage.caches(extension: owner.manifest.name),
            formValues: storage.formValues(extension: owner.manifest.name, command: command.name),
            arguments: command.completeArguments(arguments),
            fallbackText: fallbackText,
            launchType: launchType,
            isDarkAppearance: ThemeAppearancePolicy.isDarkSurface(
                preset: Theme.activePreset,
                appEffectiveIsDark: NSApp?.effectiveAppearance.isDark ?? false),
            launchContext: launchContext)
    }

    func stop() async {
        runGeneration &+= 1
        prewarmTask?.cancel()
        prewarmTask = nil
        await endSession(prewarm: true)
    }

    private func endSession(prewarm: Bool = true) async {
        prewarmTask?.cancel()
        prewarmTask = nil
        foregroundLease = nil
        foregroundHostContext = nil
        bridge.context = nil
        bridge.sessionEnded()
        resetSessionState()
        if let stoppingSession {
            await stoppingSession.value
            return
        }
        guard let sessionID else { return }
        self.sessionID = nil
        await tearDownRuntime(sessionID, prewarm: prewarm)
    }

    private func tearDownRuntime(_ sessionID: String, prewarm: Bool) async {
        prewarmTask?.cancel()
        prewarmTask = nil
        stoppingToken &+= 1
        let token = stoppingToken
        let expectedRunGeneration = runGeneration
        let teardown = Task { @MainActor in
            await runtime.stop(session: sessionID)
            await runtime.drainHostCalls()
            await runtime.shutdownAsync()
            storage.flush()
            if self.stoppingToken == token {
                self.stoppingSession = nil
            }
            if prewarm,
                !Task.isCancelled,
                isEnabled,
                runGeneration == expectedRunGeneration,
                self.sessionID == nil,
                self.backgroundSessionID == nil
            {
                prewarmRuntimeIfNeeded()
            }
        }
        stoppingSession = teardown
        await teardown.value
    }

    func prepareForTermination() {
        runGeneration &+= 1
        backgroundGeneration &+= 1
        backgroundRevoked = true
        prewarmTask?.cancel()
        prewarmTask = nil
        for task in refreshNowTasks.values { task.cancel() }
        refreshNowTasks.removeAll()
        stoppingToken &+= 1
        stoppingSession?.cancel()
        stoppingSession = nil
        if let backgroundSessionID {
            resumeBackground(forSession: backgroundSessionID, with: false)
        }
        backgroundSessionID = nil
        backgroundLease = nil
        backgroundHostContext = nil
        backgroundRef = nil
        backgroundTask?.cancel()
        backgroundTask = nil
        menuBars?.stop()
        menuBars = nil
        sessionID = nil
        foregroundLease = nil
        foregroundHostContext = nil
        bridge.context = nil
        bridge.sessionEnded()
        runtime.shutdown()
        storage.flush()
        commandMetadata.flush()
        resetSessionState()
    }

    private func prewarmRuntimeIfNeeded() {
        guard isEnabled,
            sessionID == nil,
            backgroundSessionID == nil,
            stoppingSession == nil
        else { return }
        prewarmTask?.cancel()
        let expectedRunGeneration = runGeneration
        let support = supportDirectory
        let runtime = self.runtime
        prewarmTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.runGeneration == expectedRunGeneration {
                    self.prewarmTask = nil
                }
            }
            do {
                try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
                }.value
                guard !Task.isCancelled,
                    let self,
                    self.isEnabled,
                    self.runGeneration == expectedRunGeneration,
                    self.sessionID == nil,
                    self.backgroundSessionID == nil,
                    self.stoppingSession == nil
                else { return }
                try await runtime.boot(config: .current(supportDirectory: support))
            } catch {}
        }
    }

    private func resetSessionState() {
        for task in toastDismissTasks.values { task.cancel() }
        toastDismissTasks.removeAll()
        toastDismissTokens.removeAll()
        state = .idle
        running = nil
        toasts = []
        navigationDepth = 1
        accessoryValues = [:]
        searchState = ExtensionSearchState()
    }

    // MARK: - Background refresh

    func backgroundInfo(extension name: String, command: String) -> ExtensionCommandMetadata {
        commandMetadata.metadata(extension: name, command: command)
    }

    func setBackgroundEnabled(_ enabled: Bool, extension name: String, command: String) {
        let ref = ExtensionCommandRef(extensionName: name, commandName: command)
        let key: ExtensionGrantKey?
        if enabled, let owner = extensionNamed(name), let cmd = owner.command(named: command) {
            key = grantKey(for: owner, command: cmd, mode: .background)
        } else {
            key = nil
        }
        commandMetadata.setBackgroundEnabled(
            enabled, extension: name, command: command, grantKey: key)
        if !enabled {
            refreshNowTasks.removeValue(forKey: ref.entryID)?.cancel()
            if backgroundRef == ref {
                backgroundRevoked = true
                Task { [weak self] in await self?.abortBackgroundRun(revoked: true) }
            }
            commandMetadata.clearBackgroundError(extension: name, command: command)
        }
        commandMetadata.flush()
        publishLauncherEntries()
        restartBackgroundLoop()
    }

    func menuBarIsEnabled(_ reference: ExtensionCommandRef) -> Bool {
        commandMetadata.metadata(
            extension: reference.extensionName, command: reference.commandName
        ).menuBarEnabled
    }

    /// Switching one on runs it: the item it draws is whatever that run renders.
    func setMenuBarEnabled(_ enabled: Bool, reference: ExtensionCommandRef) {
        guard enabled else {
            if let menuBars {
                menuBars.disable(reference.entryID)
            } else {
                commandMetadata.setMenuBarEnabled(
                    false, extension: reference.extensionName, command: reference.commandName)
                commandMetadata.flush()
            }
            return
        }
        guard let owner = extensionNamed(reference.extensionName),
            let command = owner.command(named: reference.commandName)
        else { return }
        menuBars?.run(
            owner, command: command,
            grantKey: grantKey(for: owner, command: command, mode: .menuBar))
    }

    func isBackgroundSchedulable(for entry: AppEntry) -> Bool {
        guard let (_, command) = resolve(entry) else { return false }
        return ExtensionRefreshPolicy.isSchedulable(mode: command.mode, interval: command.interval)
    }

    func isBackgroundEnabled(for entry: AppEntry) -> Bool {
        guard let reference = ExtensionCommandRef(entryID: entry.id) else { return false }
        return commandMetadata.metadata(
            extension: reference.extensionName, command: reference.commandName
        ).backgroundEnabled
    }

    func toggleBackgroundRefresh(for entry: AppEntry) {
        guard let reference = ExtensionCommandRef(entryID: entry.id),
            isBackgroundSchedulable(for: entry)
        else { return }
        let enabled = commandMetadata.metadata(
            extension: reference.extensionName, command: reference.commandName
        ).backgroundEnabled
        setBackgroundEnabled(!enabled, extension: reference.extensionName, command: reference.commandName)
    }

    /// One headless run right now, without touching the enable flag or the palette.
    func refreshNow(_ entry: AppEntry) {
        guard let (owner, command) = resolve(entry),
            ExtensionRefreshPolicy.isSchedulable(mode: command.mode, interval: command.interval)
        else { return }
        let reference = ExtensionCommandRef(
            extensionName: owner.manifest.name, commandName: command.name)
        let activeRefreshingCommand = backgroundRef?.entryID ?? refreshNowTasks.keys.first
        if let refusal = ExtensionRefreshPolicy.refreshNowRefusal(
            foregroundRunning: running != nil || stoppingSession != nil,
            refreshingCommand: activeRefreshingCommand,
            command: reference.entryID)
        {
            lastRefreshRefusalForTesting = refusal
            coordinator?.showHUD(refusal)
            return
        }
        lastRefreshRefusalForTesting = nil
        refreshNowTasks[reference.entryID] = Task { [weak self] in
            defer { self?.refreshNowTasks.removeValue(forKey: reference.entryID) }
            guard let self, self.isEnabled, self.extensionNamed(owner.manifest.name) != nil else {
                return
            }
            await self.runInBackground(owner, command: command, requiresGrant: false)
            if self.isEnabled { self.restartBackgroundLoop() }
        }
    }

    /// Starts the loop once, and only when a command wants it: with nothing enabled there is
    /// no task at all, so an unused schedule costs nothing.
    private func ensureBackgroundLoop() {
        guard isEnabled, backgroundTask == nil, hasEnabledBackgroundCommands else { return }
        backgroundTask = Task { [weak self] in await self?.backgroundLoop() }
    }

    private var hasEnabledBackgroundCommands: Bool {
        schedulableCommands().contains { owner, command in
            commandMetadata.metadata(extension: owner.manifest.name, command: command.name)
                .backgroundEnabled
        }
    }

    private func restartBackgroundLoop() {
        backgroundTask?.cancel()
        backgroundTask = nil
        ensureBackgroundLoop()
    }

    private func backgroundLoop() async {
        try? await Task.sleep(for: .seconds(5))
        while !Task.isCancelled {
            guard isEnabled else { return }
            await runDueBackgroundCommands()
            if Task.isCancelled { return }
            // The last schedule going away stops the loop itself; enabling restarts it.
            guard hasEnabledBackgroundCommands else {
                backgroundTask = nil
                return
            }
            let delay = nextBackgroundDelay()
            try? await Task.sleep(
                for: .seconds(delay),
                tolerance: .seconds(min(30, max(1, delay * 0.1))))
        }
    }

    private func schedulableCommands() -> [(InstalledExtension, ExtensionCommand)] {
        installed.flatMap { owner in
            owner.manifest.commands.compactMap { command in
                guard
                    ExtensionRefreshPolicy.isSchedulable(mode: command.mode, interval: command.interval)
                else { return nil }
                return (owner, command)
            }
        }
    }

    /// Due commands within one window fire as a batch, so close ticks share a single wakeup.
    func runDueBackgroundCommands() async {
        guard running == nil, backgroundSessionID == nil, refreshNowTasks.isEmpty else { return }
        let currentTime = now()
        let due = schedulableCommands().filter { owner, command in
            let reference = ExtensionCommandRef(
                extensionName: owner.manifest.name, commandName: command.name)
            let metadata = commandMetadata.metadata(
                extension: owner.manifest.name, command: command.name)
            guard metadata.backgroundEnabled, let interval = command.interval else { return false }
            return ExtensionRefreshPolicy.nextDue(
                lastRun: metadata.lastRun, now: currentTime, interval: interval,
                consecutiveFailures: metadata.consecutiveFailures, entryID: reference.entryID)
                <= currentTime.addingTimeInterval(ExtensionRefreshPolicy.coalescingWindow)
        }
        guard !due.isEmpty else { return }
        for (owner, command) in due {
            guard !Task.isCancelled, isEnabled, running == nil else { break }
            await runInBackground(owner, command: command, requiresGrant: true)
        }
    }

    /// Capped, so an install or a toggle surfaces without anyone restarting the loop.
    func nextBackgroundDelay() -> TimeInterval {
        guard running == nil else { return ExtensionRefreshPolicy.coalescingWindow }
        let currentTime = now()
        var delay = ExtensionRefreshPolicy.idleHeartbeat
        for (owner, command) in schedulableCommands() {
            let reference = ExtensionCommandRef(
                extensionName: owner.manifest.name, commandName: command.name)
            let metadata = commandMetadata.metadata(
                extension: owner.manifest.name, command: command.name)
            guard metadata.backgroundEnabled, let interval = command.interval else { continue }
            let due = ExtensionRefreshPolicy.nextDue(
                lastRun: metadata.lastRun, now: currentTime, interval: interval,
                consecutiveFailures: metadata.consecutiveFailures, entryID: reference.entryID)
            delay = min(delay, max(due.timeIntervalSince(currentTime), 5))
        }
        return delay
    }

    /// A headless `no-view` run: the palette never moves and no feedback fires, only the subtitle can.
    private func runInBackground(
        _ owner: InstalledExtension, command: ExtensionCommand, requiresGrant: Bool = true
    ) async {
        guard isEnabled,
            extensionNamed(owner.manifest.name) != nil,
            backgroundSessionID == nil,
            stoppingSession == nil,
            running == nil,
            let interval = command.interval
        else {
            return
        }
        if requiresGrant {
            let metadata = commandMetadata.metadata(
                extension: owner.manifest.name, command: command.name)
            let expected = grantKey(for: owner, command: command, mode: .background)
            guard metadata.backgroundEnabled,
                ExtensionGrantPolicy.canReuseApproval(
                    stored: metadata.backgroundGrantKey, incoming: expected)
            else { return }
        }
        guard let bundle = owner.bundleURL(for: command) else { return }
        let reference = ExtensionCommandRef(
            extensionName: owner.manifest.name, commandName: command.name)
        let supportPath = supportDirectory.appendingPathComponent(
            ExtensionCatalog.safeName(owner.manifest.name))
        try? FileManager.default.createDirectory(at: supportPath, withIntermediateDirectories: true)

        prewarmTask?.cancel()
        prewarmTask = nil
        backgroundGeneration &+= 1
        let activeBG = backgroundGeneration
        let session = UUID().uuidString
        let lease = SessionLease(
            ownerID: owner.manifest.name,
            commandID: command.name,
            sessionID: session,
            generation: activeBG,
            lane: .background(requiresGrant: requiresGrant))
        backgroundSessionID = session
        backgroundLease = lease
        backgroundRef = reference
        backgroundFailure = nil
        backgroundResult = nil
        backgroundRevoked = false
        let bgContext = ManagerSessionHostContext(lease: lease, manager: self, storage: storage)
        backgroundHostContext = bgContext
        bridge.context = bgContext
        var succeeded = false
        var needsTeardown = false
        do {
            needsTeardown = true
            try await runtime.boot(config: .current(supportDirectory: supportPath))
        } catch {
            if backgroundSessionID == session && backgroundGeneration == activeBG {
                backgroundFailure = error.localizedDescription
            }
            if backgroundSessionID == session && backgroundGeneration == activeBG {
                finishBackgroundSession(reference, succeeded: false)
                await tearDownRuntime(session, prewarm: false)
            }
            return
        }
        guard isCurrent(lease), !Task.isCancelled else {
            if needsTeardown, backgroundSessionID == session && backgroundGeneration == activeBG {
                finishBackgroundSession(reference, succeeded: false)
                await tearDownRuntime(session, prewarm: false)
            }
            return
        }
        let loader = bundleLoader
        let code = await Task.detached(priority: .utility) {
            (try? await loader(bundle)) ?? ""
        }.value
        guard isCurrent(lease), !Task.isCancelled else {
            if backgroundSessionID == session && backgroundGeneration == activeBG {
                finishBackgroundSession(reference, succeeded: false, recordResult: false)
                await tearDownRuntime(session, prewarm: false)
            }
            return
        }
        guard !code.isEmpty else {
            if backgroundSessionID == session && backgroundGeneration == activeBG {
                backgroundFailure = ExtensionLaunchError.notBuilt(command.title).localizedDescription
                finishBackgroundSession(reference, succeeded: false)
                await tearDownRuntime(session, prewarm: false)
            }
            return
        }
        let context = makeLaunchContext(
            owner: owner, command: command, arguments: [:], supportPath: supportPath,
            launchType: .background)
        await runtime.start(
            session: session, code: code, file: bundle, mode: command.mode, context: context)
        guard isCurrent(lease) else {
            if backgroundSessionID == session && backgroundGeneration == activeBG {
                finishBackgroundSession(reference, succeeded: false, recordResult: false)
                await tearDownRuntime(session, prewarm: false)
            }
            return
        }
        let timeout = backgroundTimeoutOverride ?? ExtensionRefreshPolicy.timeout(interval: interval)
        succeeded = await waitForBackgroundResult(session: session, timeout: timeout)
        guard isCurrent(lease) else {
            if backgroundSessionID == session && backgroundGeneration == activeBG {
                finishBackgroundSession(reference, succeeded: false, recordResult: false)
                await tearDownRuntime(session, prewarm: false)
            }
            return
        }
        finishBackgroundSession(reference, succeeded: succeeded, recordResult: !Task.isCancelled)
        await tearDownRuntime(session, prewarm: false)
    }

    private func finishBackgroundSession(
        _ reference: ExtensionCommandRef, succeeded: Bool, recordResult: Bool = true
    ) {
        // Gone mid-run, revoked, or preempted/cancelled: never write misleading metadata.
        if recordResult, isEnabled, !backgroundRevoked, extensionNamed(reference.extensionName) != nil {
            commandMetadata.recordBackgroundResult(
                extension: reference.extensionName, command: reference.commandName,
                success: succeeded,
                error: succeeded ? nil : (backgroundFailure ?? String(localized: "Timed out.")),
                now: now())
        }
        backgroundSessionID = nil
        backgroundLease = nil
        backgroundHostContext = nil
        backgroundRef = nil
        backgroundFailure = nil
        backgroundResult = nil
        backgroundRevoked = false
        if sessionID == nil {
            bridge.context = nil
            bridge.sessionEnded()
        }
        publishLauncherEntries()
        storage.flush()
        commandMetadata.flush()
    }

    private func waitForBackgroundResult(session: String, timeout: TimeInterval) async -> Bool {
        // A fast command can finish before runtime.start returns.
        if let backgroundResult, backgroundSessionID == session { return backgroundResult }
        let capturedBG = backgroundGeneration
        let timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            guard let self,
                self.backgroundSessionID == session,
                self.backgroundGeneration == capturedBG
            else { return }
            self.resumeBackground(forSession: session, with: false)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let backgroundResult, backgroundSessionID == session {
                    continuation.resume(returning: backgroundResult)
                } else if backgroundSessionID != session || backgroundGeneration != capturedBG || Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    backgroundContinuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self,
                    self.backgroundSessionID == session,
                    self.backgroundGeneration == capturedBG
                else { return }
                self.resumeBackground(forSession: session, with: false)
            }
        }
    }

    /// Ends the in-flight background run without recording a synthetic success or failure.
    private func abortBackgroundRun(revoked: Bool = false) async {
        guard let session = backgroundSessionID, let reference = backgroundRef else { return }
        let capturedBG = backgroundGeneration
        if revoked { backgroundRevoked = true }
        resumeBackground(forSession: session, with: false)
        if backgroundSessionID == session && backgroundGeneration == capturedBG {
            finishBackgroundSession(reference, succeeded: false, recordResult: false)
        }
        await tearDownRuntime(session, prewarm: false)
    }

    /// Main-actor serial, so no two of those exits can resume the same continuation.
    private func resumeBackground(forSession session: String? = nil, with result: Bool) {
        guard let activeSession = backgroundSessionID, backgroundResult == nil else { return }
        if let session, session != activeSession { return }
        backgroundResult = result
        guard let continuation = backgroundContinuation else { return }
        backgroundContinuation = nil
        continuation.resume(returning: result)
    }

    // MARK: - Events from the palette

    func dispatch(handler: String, arguments: [Any] = []) {
        guard let sessionID else { return }
        let payload = ExtensionRuntime.jsonString(from: arguments)
        Task { await runtime.dispatch(session: sessionID, handler: handler, payload: payload) }
    }

    func searchQueryChanged(to query: String) {
        searchState.queryChanged(to: query)
    }

    func landingSelection(for query: String, rowCount: Int) -> Int {
        searchState.landingSelection(for: query, rowCount: rowCount)
    }

    func restoredLandingSelection(for query: String, rowCount: Int) -> Int? {
        searchState.restoredLandingSelection(for: query, rowCount: rowCount)
    }

    // MARK: - Search-bar dropdowns

    private func accessoryKey(for accessory: ExtensionSearchAccessory) -> String {
        "\(navigationDepth):\(accessory.selectionKey)"
    }

    /// What the dropdown shows: the extension's own `value` when it controls one, else the pick.
    func accessorySelection(_ accessory: ExtensionSearchAccessory) -> String? {
        accessory.controlledValue ?? accessoryValues[accessoryKey(for: accessory)]
    }

    /// A pick persists where the dropdown asked it to, then tells the extension.
    func chooseAccessorySelection(_ accessory: ExtensionSearchAccessory, value: String) {
        accessoryValues[accessoryKey(for: accessory)] = value
        if let key = accessory.storageKey, let name = running?.extensionName {
            storage.setAccessoryValue(extension: name, key: key, value: value)
        }
        guard let handler = accessory.onChange else { return }
        dispatch(handler: handler, arguments: [value])
    }

    /// Raycast reports a dropdown's opening choice through `onChange`, and an extension that
    /// filters its rows by that value draws nothing until it arrives. A controlled one needs none.
    private func seedSearchBarAccessory(in tree: RenderTree) {
        guard
            let accessory = ExtensionSearchAccessory(
                node: tree.activeRoot?.node("searchBarAccessory")),
            accessory.controlledValue == nil,
            accessoryValues[accessoryKey(for: accessory)] == nil,
            let value = accessory.initialValue(stored: storedAccessoryValue(accessory))
        else { return }
        accessoryValues[accessoryKey(for: accessory)] = value
        guard let handler = accessory.onChange else { return }
        dispatch(handler: handler, arguments: [value])
    }

    private func storedAccessoryValue(_ accessory: ExtensionSearchAccessory) -> String? {
        guard let key = accessory.storageKey, let name = running?.extensionName else { return nil }
        return storage.accessoryValue(extension: name, key: key)
    }

    /// Pops the extension's stack; false when there is nothing to pop and the palette should close.
    func popNavigation() async -> Bool {
        guard let sessionID, navigationDepth > 1 else { return false }
        return await runtime.popNavigation(session: sessionID)
    }

    func runToastAction(token: String) {
        Task { await runtime.runToastAction(token: token) }
    }

    // MARK: - ExtensionRuntimeDelegate

    func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree) {
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        if let current = coordinator?.extensionSearch,
            let search = searchState.navigate(to: tree.depth, current: current)
        {
            coordinator?.showExtensionSearch(search, tree: tree)
        }
        state = .rendered(tree)
        navigationDepth = tree.depth
        seedSearchBarAccessory(in: tree)
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String) {
        if let backgroundLease, isCurrent(backgroundLease), session == backgroundLease.sessionID {
            backgroundFailure = message
            resumeBackground(forSession: session, with: false)
            return
        }
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        state = .failed(message)
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth depth: Int) {
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        navigationDepth = depth
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void) {
        if let backgroundLease, isCurrent(backgroundLease), session == backgroundLease.sessionID {
            resumeBackground(forSession: session, with: true)
            return
        }
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        // A no-view command is done: the palette is already closing, so just release the session.
        state = .finished
        let capturedRunGeneration = runGeneration
        Task { [weak self] in
            guard let self, self.sessionID == session, self.runGeneration == capturedRunGeneration else { return }
            await self.stop()
        }
    }

    func runtime(_ runtime: ExtensionRuntime, log level: String, message: String) {
        #if DEBUG
            print("[extension \(level)] \(message)")
        #endif
    }

    // MARK: - ExtensionHostContext

    var activeExtensionName: String? { backgroundRef?.extensionName ?? running?.extensionName }
    var activeLaunchType: ExtensionLaunchType {
        backgroundSessionID != nil ? .background : .userInitiated
    }
    var pasteTarget: NSRunningApplication? { coordinator?.pasteTarget }
    var applicationURLs: [URL] { coordinator?.applicationURLs ?? [] }

    func closeMainWindow(clearRootSearch: Bool) {
        coordinator?.closeMainWindow()
    }

    func reopenPalette() {
        coordinator?.reopenPalette(hasRunningCommand: running != nil)
    }

    func popToRoot() {
        coordinator?.popExtensionToRoot()
    }

    func clearSearchBar() {
        coordinator?.clearSearchBar()
    }

    func openPreferences(scope: String) {
        guard let running, let owner = extensionNamed(running.extensionName) else { return }
        coordinator?.showExtensionSettings(for: owner)
    }

    /// The running command's row metadata; a missing key leaves the subtitle alone.
    func updateCommandMetadata(subtitle: String?) {
        guard let reference = backgroundRef ?? running else { return }
        updateCommandMetadata(subtitle: subtitle, for: reference)
    }

    func updateCommandMetadata(subtitle: String?, for reference: ExtensionCommandRef) {
        commandMetadata.setSubtitle(
            subtitle, extension: reference.extensionName, command: reference.commandName)
        publishLauncherEntries()
    }

    func present(toast: ExtensionToast) -> Int {
        var stamped = toast
        stamped.id = nextToastID
        nextToastID += 1
        // A no-view command's toast has no palette to appear in, so show a HUD.
        guard coordinator?.isPaletteVisible == true else {
            coordinator?.showHUD(
                [toast.title, toast.message].compactMap { $0 }.joined(separator: " — "))
            return stamped.id
        }
        toasts = [stamped]
        // Non-animated toasts self-dismiss; an animated one stays until the command hides it.
        if stamped.style != .animated { scheduleToastDismissal(id: stamped.id) }
        return stamped.id
    }

    func update(toast id: Int, with toast: ExtensionToast) {
        guard let index = toasts.firstIndex(where: { $0.id == id }) else { return }
        var stamped = toast
        stamped.id = id
        toasts[index] = stamped
        if stamped.style != .animated { scheduleToastDismissal(id: id) }
    }

    func hide(toast id: Int) {
        toasts.removeAll { $0.id == id }
    }

    private func scheduleToastDismissal(id: Int) {
        toastDismissTasks[id]?.cancel()
        let token = UUID()
        toastDismissTokens[id] = token
        toastDismissTasks[id] = Task { [weak self] in
            defer {
                if let self, self.toastDismissTokens[id] == token {
                    self.toastDismissTokens.removeValue(forKey: id)
                    self.toastDismissTasks.removeValue(forKey: id)
                }
            }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.toastDismissTokens[id] == token else { return }
            self.hide(toast: id)
        }
    }

    func showHUD(_ text: String) {
        coordinator?.showHUD(text)
    }

    func confirmAlert(_ alert: ExtensionAlert) async -> Bool {
        await coordinator?.confirmExtensionAlert(alert) ?? false
    }

    func openWithPicker(path: String) async {
        await openWithPicker(path: path, lease: nil)
    }

    func openWithPicker(path: String, lease: SessionLease?) async {
        let target = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let candidates = NSWorkspace.shared.urlsForApplications(toOpen: target)
        guard candidates.count > 1 else {
            NSWorkspace.shared.open(target)
            return
        }
        let options = Array(candidates.prefix(4))
        let appNames = options.map { $0.deletingPathExtension().lastPathComponent }
        guard let choice = await coordinator?.chooseOpenWithOption(
            fileName: target.lastPathComponent,
            appNames: appNames
        ),
            isEnabled,
            lease.map({ isCurrent($0) }) ?? true,
            options.indices.contains(choice)
        else { return }
        NSWorkspace.shared.open(
            [target], withApplicationAt: options[choice],
            configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// `launchCommand` from a running command: same extension unless it names another.
    func launch(
        command name: String, extensionName: String?, arguments: [String: String],
        fallbackText: String?, launchType: ExtensionLaunchType, launchContext: [String: RenderValue]
    ) throws {
        let owningName = extensionName ?? activeExtensionName
        guard let owningName, let owner = extensionNamed(owningName),
            let command = owner.command(named: name)
        else { throw ExtensionLaunchError.unknownCommand(name) }
        guard isEnabled else { throw ExtensionLaunchError.unsupported("Extensions are disabled.") }
        guard launchType != .background || command.mode != .view else {
            throw ExtensionLaunchError.unsupported("A view command cannot run in the background.")
        }
        if launchType == .background && command.mode == .noView {
            let metadata = commandMetadata.metadata(
                extension: owner.manifest.name, command: command.name)
            let expected = grantKey(for: owner, command: command, mode: .background)
            guard metadata.backgroundEnabled,
                ExtensionGrantPolicy.canReuseApproval(
                    stored: metadata.backgroundGrantKey, incoming: expected)
            else {
                throw ExtensionLaunchError.unsupported(
                    "Background execution requires explicit permission for \(command.title).")
            }
        }
        coordinator?.runExtensionCommand(
            entry(for: command, in: owner), arguments: arguments, fallbackText: fallbackText,
            launchType: launchType, launchContext: launchContext)
    }

    func launch(_ link: ExtensionDeepLink) throws {
        guard let (owner, command) = resolve(link) else {
            throw ExtensionLaunchError.unknownCommand(link.commandName)
        }
        coordinator?.runExtensionCommand(
            entry(for: command, in: owner), arguments: link.arguments,
            fallbackText: link.fallbackText, launchType: link.launchType,
            launchContext: link.launchContext)
    }
}

/// Binds each `ExtensionManager` session to an immutable `SessionLease`, preventing stale
/// host callbacks from mutating or re-triggering a successor session.
@MainActor
private final class ManagerSessionHostContext: ExtensionHostContext {
    private let lease: ExtensionManager.SessionLease
    private weak var manager: ExtensionManager?
    let storage: ExtensionStorage

    init(lease: ExtensionManager.SessionLease, manager: ExtensionManager, storage: ExtensionStorage) {
        self.lease = lease
        self.manager = manager
        self.storage = storage
    }

    private var currentManager: ExtensionManager? {
        guard let manager, manager.isCurrent(lease) else { return nil }
        return manager
    }

    var activeExtensionName: String? { currentManager != nil ? lease.ownerID : nil }
    var activeLaunchType: ExtensionLaunchType {
        if case .background = lease.lane { return .background }
        return .userInitiated
    }
    var pasteTarget: NSRunningApplication? { currentManager?.pasteTarget }
    var applicationURLs: [URL] { currentManager?.applicationURLs ?? [] }

    func closeMainWindow(clearRootSearch: Bool) {
        currentManager?.closeMainWindow(clearRootSearch: clearRootSearch)
    }

    func reopenPalette() {
        currentManager?.reopenPalette()
    }

    func popToRoot() {
        currentManager?.popToRoot()
    }

    func clearSearchBar() {
        currentManager?.clearSearchBar()
    }

    func openPreferences(scope: String) {
        currentManager?.openPreferences(scope: scope)
    }

    func updateCommandMetadata(subtitle: String?) {
        currentManager?.updateCommandMetadata(subtitle: subtitle)
    }

    func present(toast: ExtensionToast) -> Int {
        currentManager?.present(toast: toast) ?? 0
    }

    func update(toast id: Int, with toast: ExtensionToast) {
        currentManager?.update(toast: id, with: toast)
    }

    func hide(toast id: Int) {
        currentManager?.hide(toast: id)
    }

    func showHUD(_ text: String) {
        currentManager?.showHUD(text)
    }

    func confirmAlert(_ alert: ExtensionAlert) async -> Bool {
        guard let manager = currentManager else { return false }
        let confirmed = await manager.confirmAlert(alert)
        return currentManager != nil && confirmed
    }

    func openWithPicker(path: String) async {
        guard let manager = currentManager else { return }
        await manager.openWithPicker(path: path, lease: lease)
    }

    func launch(
        command: String, extensionName: String?, arguments: [String: String],
        fallbackText: String?, launchType: ExtensionLaunchType, launchContext: [String: RenderValue]
    ) throws {
        guard let manager = currentManager else {
            throw ExtensionHostError.noActiveExtension
        }
        try manager.launch(
            command: command, extensionName: extensionName, arguments: arguments,
            fallbackText: fallbackText, launchType: launchType, launchContext: launchContext)
    }

    func launch(_ link: ExtensionDeepLink) throws {
        guard let manager = currentManager else {
            throw ExtensionHostError.noActiveExtension
        }
        try manager.launch(link)
    }
}
