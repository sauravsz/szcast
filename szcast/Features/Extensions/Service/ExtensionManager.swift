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

    var installed: [InstalledExtension] = []
    /// The store's newer version of each installed extension that has one, keyed by manifest name.
    var updates: [String: ExtensionListing] = [:]
    var updating: Set<String> = []
    var menuBars: ExtensionMenuBarManager?
    var state: ExtensionSessionState = .idle
    var running: ExtensionCommandRef?
    /// The command waits on a browser sign-in; resetting the palette now would end it.
    var isSigningIn: Bool { bridge.isSigningIn }
    /// Toasts the running command asked for, newest last.
    var toasts: [ExtensionToast] = []
    /// Depth of the extension's own navigation stack; >1 means Escape should pop rather than close.
    var navigationDepth = 1
    /// Each search-bar dropdown's choice, keyed by navigation depth + semantic key so re-renders
    /// preserve selection while pushed screens keep their own.
    var accessoryValues: [String: String] = [:]

    /// Off means nothing scanned, published or held: the feature costs an unused stored property.
    private(set) var isEnabled = false
    /// Whether the commands reach the launcher at all; independent of `isEnabled`.
    private(set) var showsInLauncher = true

    let storage: ExtensionStorage
    /// Extension-scoped state the launcher and Settings read through here, like `storage`.
    let appearances = ExtensionAppearanceStore()
    let commandMetadata: ExtensionCommandMetadataStore
    let storeVersions: ExtensionVersionStore
    @ObservationIgnored let supportDirectory: URL
    @ObservationIgnored private let runtimeURL: URL?
    @ObservationIgnored let catalogScanner: @Sendable () -> [InstalledExtension]
    @ObservationIgnored let bundleLoader: @Sendable (URL) async throws -> String
    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored let backgroundTimeoutOverride: TimeInterval?
    @ObservationIgnored let runtime: ExtensionRuntime
    @ObservationIgnored let bridge: ExtensionHostBridge
    @ObservationIgnored weak var appIndex: AppIndex?
    @ObservationIgnored weak var coordinator: ExtensionCoordinator?

    /// The entry ids an uninstall invalidated, so another feature can drop what it keyed to them.
    @ObservationIgnored var onDidUninstall: (([String]) -> Void)?
    /// The uninstalled extension name (covers widget-only extensions with zero commands).
    @ObservationIgnored var onDidUninstallExtension: ((String) -> Void)?
    /// Asked once per schedulable command, on the first manual run. Nil consents to nothing.
    @ObservationIgnored var onBackgroundConsent: ((String, String, TimeInterval) async -> Bool)?

    @ObservationIgnored var sessionID: String?
    @ObservationIgnored var foregroundLease: SessionLease?
    @ObservationIgnored var foregroundHostContext: ManagerSessionHostContext?
    @ObservationIgnored var backgroundSessionID: String?
    @ObservationIgnored var backgroundLease: SessionLease?
    @ObservationIgnored var backgroundHostContext: ManagerSessionHostContext?
    @ObservationIgnored var backgroundRef: ExtensionCommandRef?
    @ObservationIgnored var backgroundContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored var backgroundResult: Bool?
    @ObservationIgnored var backgroundFailure: String?
    @ObservationIgnored var backgroundRevoked = false
    @ObservationIgnored var backgroundGeneration = 0
    @ObservationIgnored var backgroundTask: Task<Void, Never>?
    @ObservationIgnored var refreshNowTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var lastRefreshRefusalForTesting: String?
    var pendingRefreshNowCount: Int { refreshNowTasks.count }
    @ObservationIgnored private var enableGeneration: UInt64 = 0
    @ObservationIgnored var runGeneration = 0
    @ObservationIgnored var stoppingToken: UInt64 = 0
    @ObservationIgnored var stoppingSession: Task<Void, Never>?
    @ObservationIgnored var prewarmTask: Task<Void, Never>?
    @ObservationIgnored var toastDismissTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored var toastDismissTokens: [Int: UUID] = [:]
    @ObservationIgnored var nextToastID = 1
    @ObservationIgnored var searchState = ExtensionSearchState()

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
}
