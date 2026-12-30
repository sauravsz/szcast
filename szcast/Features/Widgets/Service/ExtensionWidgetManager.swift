import AppKit
import Foundation
import Observation
import os

@MainActor
protocol ExtensionWidgetHostProvider: AnyObject {
    var storage: ExtensionStorage { get }
    func extensionNamed(_ name: String) -> InstalledExtension?
    func present(toast: ExtensionToast) -> Int
    func update(toast id: Int, with toast: ExtensionToast)
    func hide(toast id: Int)
}

struct WidgetPollState: Sendable, Equatable {
    var epoch: UInt64 = 0
    var running = false
    var dirty = false
    var lastSuccess: Date?
}

/// Runs and caches `@raycast/api` Root Search extension widgets with bounded concurrency,
/// per-extension interval scheduling, and a 5-second palette-hide grace period.
@MainActor
@Observable
final class ExtensionWidgetManager: ExtensionRuntimeDelegate {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "extension-widget")
    static let maxConcurrentSessions = WidgetRowLayoutEngine.maxSlots
    static let executionTimeout: Duration = .seconds(30)
    static let hideGracePeriod: Duration = .seconds(5)

    private struct ActiveSession {
        let id: String
        let widgetID: String
        let epoch: UInt64
        let ref: ExtensionWidgetRef
        let owner: InstalledExtension
        let widget: ExtensionWidget
        let launchType: ExtensionLaunchType
        let runtime: ExtensionRuntime
        let bridge: ExtensionHostBridge
        let hostContext: WidgetSessionHostContext
        var timeoutTask: Task<Void, Never>?
        var isLoading = true
        var pendingActions = 0
        var hasDeliveredNonLoadingTree = false
    }

    private let extensions: any ExtensionWidgetHostProvider
    private let isExtensionsEnabled: @MainActor () -> Bool
    private let isDarkAppearance: @MainActor () -> Bool
    private let makeBridge: @MainActor () -> ExtensionHostBridge
    private let snapshotDirectory: URL
    private let metadataURL: URL
    private let supportDirectory: URL
    private let runtimeURL: URL?
    private let bundleLoader: @Sendable (URL) async throws -> String
    private let now: @MainActor () -> Date
    private let usesBackgroundTimer: Bool

    var onOpenPreferences: ((_ extensionName: String, _ widgetID: String?) -> Void)?
    var onDeepLink: ((ExtensionDeepLink) -> Void)?
    var onShowHUD: ((String) -> Void)?
    var onConfirmAlert: ((ExtensionAlert) async -> Bool)?
    var onOpenWith: ((_ fileName: String, _ appNames: [String]) async -> Int?)?
    var onClosePalette: ((Bool) -> Void)?
    var onReopenPalette: (() -> Void)?
    var onPasteTarget: (() -> NSRunningApplication?)?
    var onApplicationURLs: (() -> [URL])?
    var onRunCommand: (
        (
            _ owner: InstalledExtension, _ command: ExtensionCommand,
            _ arguments: [String: String], _ fallbackText: String?,
            _ launchType: ExtensionLaunchType, _ launchContext: [String: RenderValue]
        ) -> Void
    )?

    private(set) var liveTrees: [String: RenderTree] = [:]
    private(set) var cachedTrees: [String: RenderTree] = [:]
    private(set) var updatedDates: [String: Date] = [:]
    private(set) var statuses: [String: ExtensionWidgetStatus] = [:]
    private(set) var loadingIDs: Set<String> = []

    @ObservationIgnored private var sessions: [String: ActiveSession] = [:]
    @ObservationIgnored private var sessionIDByWidgetID: [String: String] = [:]
    @ObservationIgnored private var scheduleRecords: [String: ExtensionWidgetScheduleRecord] = [:]
    @ObservationIgnored private var pollStates: [String: WidgetPollState] = [:]
    @ObservationIgnored private(set) var pollCounts: [String: Int] = [:]
    @ObservationIgnored private(set) var scheduleCreationCount = 0
    @ObservationIgnored private var activeSlots: [WidgetSlot] = []
    @ObservationIgnored private var isLauncherVisible = false
    @ObservationIgnored private var hideGraceTask: Task<Void, Never>?
    @ObservationIgnored private var refreshScheduleTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledTargetDate: Date?
    @ObservationIgnored private var didLoadSnapshots = false
    @ObservationIgnored nonisolated(unsafe) private var wakeObserver: (any NSObjectProtocol)?

    init(
        extensions: any ExtensionWidgetHostProvider,
        isExtensionsEnabled: @escaping @MainActor () -> Bool,
        isDarkAppearance: @escaping @MainActor () -> Bool = { NSApp?.effectiveAppearance.isDark ?? false },
        makeBridge: @escaping @MainActor () -> ExtensionHostBridge,
        snapshotDirectory: URL,
        supportDirectory: URL,
        runtimeURL: URL? = nil,
        bundleLoader: (@Sendable (URL) async throws -> String)? = nil,
        now: @escaping @MainActor () -> Date = Date.init,
        usesBackgroundTimer: Bool = true,
        observeSystemWake: Bool = true
    ) {
        self.extensions = extensions
        self.isExtensionsEnabled = isExtensionsEnabled
        self.isDarkAppearance = isDarkAppearance
        self.makeBridge = makeBridge
        self.snapshotDirectory = snapshotDirectory
        self.metadataURL = snapshotDirectory.appendingPathComponent("schedule-metadata.json")
        self.supportDirectory = supportDirectory
        self.runtimeURL = runtimeURL
        self.bundleLoader = bundleLoader ?? { url in
            try String(contentsOf: url, encoding: .utf8)
        }
        self.now = now
        self.usesBackgroundTimer = usesBackgroundTimer
        try? FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        if observeSystemWake {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWake()
                }
            }
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - Presentation & Demand Lookup

    func renderTree(for widgetID: String) -> RenderTree? {
        liveTrees[widgetID] ?? cachedTrees[widgetID]
    }

    func hasLiveHandlers(for widgetID: String) -> Bool {
        liveTrees[widgetID] != nil && sessionIDByWidgetID[widgetID] != nil
    }

    func status(for widgetID: String) -> ExtensionWidgetStatus {
        statuses[widgetID] ?? .idle
    }

    func isLoading(_ widgetID: String) -> Bool {
        loadingIDs.contains(widgetID)
    }

    func updatedAt(for widgetID: String) -> Date? {
        updatedDates[widgetID]
    }

    func pollState(for widgetID: String) -> WidgetPollState {
        pollStates[widgetID] ?? WidgetPollState()
    }

    var activeSessionCount: Int {
        sessions.count
    }

    var hasScheduledRefresh: Bool {
        refreshScheduleTask != nil
    }

    // MARK: - Launcher & Slot Lifecycle

    func onLauncherShown(slots: [WidgetSlot]) {
        isLauncherVisible = true
        hideGraceTask?.cancel()
        hideGraceTask = nil
        reconcile(slots: slots)
    }

    func onLauncherHidden() {
        isLauncherVisible = false
        hideGraceTask?.cancel()
        hideGraceTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.hideGracePeriod) } catch { return }
            guard let self, !self.isLauncherVisible else { return }
            self.teardownIdleInteractiveSessions()
        }
    }

    func reconcile(slots: [WidgetSlot]) {
        activeSlots = slots
        loadSnapshotsIfNeeded()

        guard isExtensionsEnabled() else {
            stopAllSessions(clearCached: false)
            cancelScheduledRefresh()
            return
        }

        let refs = extensionRefs(from: slots)
        let desiredIDs = Set(refs.map(\.id))
        for existingWidgetID in Array(sessionIDByWidgetID.keys) where !desiredIDs.contains(existingWidgetID) {
            stopSession(widgetID: existingWidgetID)
        }
        for trackedID in Array(pollStates.keys) where !desiredIDs.contains(trackedID) {
            bumpEpochAndClear(widgetID: trackedID)
        }

        guard !refs.isEmpty else {
            cancelScheduledRefresh()
            return
        }

        if isLauncherVisible {
            for ref in refs.prefix(Self.maxConcurrentSessions)
            where sessionIDByWidgetID[ref.id] == nil {
                startOrRefreshIfNeeded(ref: ref, forceRestart: false, launchType: .background)
            }
        }
        scheduleNextBackgroundRefresh()
    }

    func refresh(widgetID: String, forceRestart: Bool = true) {
        guard isExtensionsEnabled() else { return }
        guard let ref = ref(forWidgetID: widgetID) else { return }
        startOrRefreshIfNeeded(ref: ref, forceRestart: forceRestart, launchType: .userInitiated)
    }

    func dispatchAction(widgetID: String, handlerID: String) {
        guard isExtensionsEnabled() else { return }
        guard let sessionID = sessionIDByWidgetID[widgetID], var session = sessions[sessionID] else {
            refresh(widgetID: widgetID, forceRestart: true)
            return
        }
        session.pendingActions += 1
        session.hostContext.activeActionCount = session.pendingActions
        sessions[sessionID] = session
        armTimeout(for: sessionID)

        Task {
            await session.runtime.dispatch(
                session: sessionID,
                handler: handlerID,
                payload: "[]",
                completesSession: true)
        }
    }

    func purgeRemovedExtension(name: String) {
        let matchingIDs = Set(
            Array(sessionIDByWidgetID.keys)
                + Array(cachedTrees.keys)
                + Array(liveTrees.keys)
                + Array(statuses.keys)
                + Array(pollStates.keys)
        ).filter { $0.hasPrefix("ext:\(name)/") }

        for id in matchingIDs {
            stopSession(widgetID: id)
            pollStates.removeValue(forKey: id)
            cachedTrees.removeValue(forKey: id)
            liveTrees.removeValue(forKey: id)
            updatedDates.removeValue(forKey: id)
            statuses.removeValue(forKey: id)
            loadingIDs.remove(id)
            scheduleRecords.removeValue(forKey: id)
            removeSnapshotFile(widgetID: id)
        }
        saveScheduleMetadata()
        scheduleNextBackgroundRefresh()
    }

    func handleWake() {
        guard isExtensionsEnabled() else { return }
        for widgetID in Array(pollStates.keys) {
            pollStates[widgetID]?.dirty = false
        }
        let currentNow = now()
        runDueBackgroundTick(at: currentNow)
        scheduleNextBackgroundRefresh()
    }

    func runDueBackgroundTick(at currentNow: Date? = nil) {
        guard isExtensionsEnabled() else { return }
        let evalNow = currentNow ?? now()
        for (ref, date) in dueDates(at: evalNow, includeInFlight: true)
        where date <= evalNow.addingTimeInterval(ExtensionRefreshPolicy.coalescingWindow) {
            let widgetID = ref.id
            let hasPendingAction = sessionIDByWidgetID[widgetID].flatMap { sessions[$0]?.pendingActions } ?? 0 > 0
            let isDrainingHidden = !isLauncherVisible && sessionIDByWidgetID[widgetID] != nil
            if pollStates[widgetID]?.running == true || hasPendingAction || isDrainingHidden {
                var state = pollStates[widgetID] ?? WidgetPollState()
                state.dirty = true
                pollStates[widgetID] = state
            } else {
                startOrRefreshIfNeeded(ref: ref, forceRestart: true, launchType: .background)
            }
        }
    }

    func shutdown() {
        hideGraceTask?.cancel()
        hideGraceTask = nil
        cancelScheduledRefresh()
        stopAllSessions(clearCached: false)
    }

    // MARK: - Execution

    private func startOrRefreshIfNeeded(
        ref: ExtensionWidgetRef,
        forceRestart: Bool,
        launchType: ExtensionLaunchType
    ) {
        guard isExtensionsEnabled() else { return }
        let widgetID = ref.id
        if !forceRestart, let sessionID = sessionIDByWidgetID[widgetID], sessions[sessionID] != nil {
            return
        }

        stopSession(widgetID: widgetID)

        guard let owner = extensions.extensionNamed(ref.extensionName),
            let widget = owner.widget(named: ref.widgetName)
        else {
            statuses[widgetID] = .failed(String(localized: "Widget is no longer installed."))
            loadingIDs.remove(widgetID)
            return
        }

        let schemas = widget.mergedPreferences(extensionPreferences: owner.manifest.preferences)
        let missing = extensions.storage.missingRequiredPreferences(
            extension: owner.manifest.name, schemas: schemas)
        guard missing.isEmpty else {
            loadingIDs.remove(widgetID)
            statuses[widgetID] = .missingRequiredPreferences(missing)
            return
        }

        guard let bundleURL = owner.bundleURL(for: widget) else {
            loadingIDs.remove(widgetID)
            statuses[widgetID] = .failed(ExtensionLaunchError.notBuilt(widget.title).localizedDescription)
            return
        }

        // Bound concurrency to at most 4 active runtimes.
        while sessions.count >= Self.maxConcurrentSessions {
            if let victimWidgetID = sessionIDByWidgetID.keys.first {
                stopSession(widgetID: victimWidgetID)
            } else {
                break
            }
        }

        var pollState = pollStates[widgetID] ?? WidgetPollState()
        pollState.epoch &+= 1
        pollState.running = true
        pollState.dirty = false
        let capturedEpoch = pollState.epoch
        pollStates[widgetID] = pollState
        pollCounts[widgetID, default: 0] += 1

        let sessionID = UUID().uuidString
        let bridge = makeBridge()
        let hostContext = WidgetSessionHostContext(
            owner: owner,
            widgetID: widgetID,
            sessionID: sessionID,
            epoch: capturedEpoch,
            baseLaunchType: launchType,
            storage: extensions.storage,
            extensions: extensions,
            manager: self)
        bridge.context = hostContext

        let priority: DispatchQoS = (launchType == .background && !isLauncherVisible) ? .utility : .userInitiated
        let runtime = ExtensionRuntime(hostAPI: bridge, runtimeURL: runtimeURL, priority: priority)
        runtime.setDelegate(self)

        let session = ActiveSession(
            id: sessionID,
            widgetID: widgetID,
            epoch: capturedEpoch,
            ref: ref,
            owner: owner,
            widget: widget,
            launchType: launchType,
            runtime: runtime,
            bridge: bridge,
            hostContext: hostContext)
        sessions[sessionID] = session
        sessionIDByWidgetID[widgetID] = sessionID
        loadingIDs.insert(widgetID)
        if cachedTrees[widgetID] == nil {
            statuses[widgetID] = .loading
        }
        armTimeout(for: sessionID)

        let supportPath = supportDirectory.appendingPathComponent(ExtensionCatalog.safeName(owner.manifest.name))
        let preferences = extensions.storage.resolvedPreferences(
            extension: owner.manifest.name, schemas: schemas)
        let caches = extensions.storage.caches(extension: owner.manifest.name)
        let context = ExtensionLaunchContext(
            extensionName: owner.manifest.name,
            extensionTitle: owner.title,
            commandName: widget.name,
            commandMode: .widget,
            assetsPath: owner.assetsPath,
            supportPath: supportPath.path,
            preferences: preferences,
            caches: caches,
            arguments: [:],
            fallbackText: nil,
            launchType: launchType,
            isDarkAppearance: isDarkAppearance(),
            launchContext: [:])

        let loader = bundleLoader
        Task { [weak self] in
            do {
                let code = try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: supportPath, withIntermediateDirectories: true)
                    return try await loader(bundleURL)
                }.value
                guard !Task.isCancelled,
                    let self,
                    self.isCurrentSession(sessionID, widgetID: widgetID, epoch: capturedEpoch)
                else {
                    runtime.shutdown()
                    return
                }
                guard !code.isEmpty else {
                    self.runtime(
                        runtime, session: sessionID,
                        didFail: ExtensionLaunchError.notBuilt(widget.title).localizedDescription)
                    return
                }
                try await runtime.boot(config: .current(supportDirectory: supportPath))
                guard !Task.isCancelled,
                    self.isCurrentSession(sessionID, widgetID: widgetID, epoch: capturedEpoch)
                else {
                    runtime.shutdown()
                    return
                }
                await runtime.start(
                    session: sessionID, code: code, file: bundleURL, mode: .widget, context: context)
            } catch {
                guard let self,
                    self.isCurrentSession(sessionID, widgetID: widgetID, epoch: capturedEpoch)
                else {
                    runtime.shutdown()
                    return
                }
                self.runtime(runtime, session: sessionID, didFail: error.localizedDescription)
            }
        }
    }

    fileprivate func isCurrentSession(_ sessionID: String, widgetID: String, epoch: UInt64) -> Bool {
        guard isExtensionsEnabled(),
            sessionIDByWidgetID[widgetID] == sessionID,
            sessions[sessionID]?.epoch == epoch,
            pollStates[widgetID]?.epoch == epoch
        else { return false }
        return true
    }

    private func armTimeout(for sessionID: String) {
        guard var session = sessions[sessionID] else { return }
        let widgetID = session.widgetID
        let epoch = session.epoch
        session.timeoutTask?.cancel()
        session.timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.executionTimeout) } catch { return }
            guard !Task.isCancelled,
                let self,
                self.isCurrentSession(sessionID, widgetID: widgetID, epoch: epoch),
                let active = self.sessions[sessionID]
            else { return }
            if !active.isLoading && active.pendingActions == 0 {
                return
            }
            self.runtime(
                active.runtime,
                session: sessionID,
                didFail: String(localized: "Widget refresh timed out after 30 seconds."))
        }
        sessions[sessionID] = session
    }

    private func bumpEpochAndClear(widgetID: String) {
        var state = pollStates[widgetID] ?? WidgetPollState()
        state.epoch &+= 1
        state.running = false
        state.dirty = false
        pollStates[widgetID] = state
    }

    private func stopSession(widgetID: String) {
        bumpEpochAndClear(widgetID: widgetID)
        guard let sessionID = sessionIDByWidgetID.removeValue(forKey: widgetID),
            let session = sessions.removeValue(forKey: sessionID)
        else { return }
        session.timeoutTask?.cancel()
        session.bridge.context = nil
        session.bridge.sessionEnded()
        session.runtime.shutdown()
        liveTrees.removeValue(forKey: widgetID)
        loadingIDs.remove(widgetID)
    }

    private func stopAllSessions(clearCached: Bool) {
        for widgetID in Array(sessionIDByWidgetID.keys) {
            stopSession(widgetID: widgetID)
        }
        for widgetID in Array(pollStates.keys) {
            bumpEpochAndClear(widgetID: widgetID)
        }
        if clearCached {
            cachedTrees.removeAll()
            updatedDates.removeAll()
            statuses.removeAll()
        }
    }

    private func teardownIdleInteractiveSessions() {
        for session in Array(sessions.values) where session.pendingActions == 0 {
            stopSession(widgetID: session.widgetID)
        }
        extensions.storage.flush()
    }

    // MARK: - Background Scheduling

    private func cancelScheduledRefresh() {
        refreshScheduleTask?.cancel()
        refreshScheduleTask = nil
        scheduledTargetDate = nil
    }

    private func scheduleNextBackgroundRefresh() {
        guard isExtensionsEnabled() else {
            cancelScheduledRefresh()
            return
        }

        let currentNow = now()
        let due = dueDates(at: currentNow)
        guard let earliest = due.values.min() else {
            cancelScheduledRefresh()
            return
        }

        if refreshScheduleTask != nil, scheduledTargetDate == earliest {
            return
        }

        refreshScheduleTask?.cancel()
        scheduledTargetDate = earliest
        scheduleCreationCount += 1

        guard usesBackgroundTimer else { return }

        let delay = max(1, earliest.timeIntervalSince(currentNow))
        refreshScheduleTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay), tolerance: .seconds(1))
            } catch { return }
            guard !Task.isCancelled, let self, self.isExtensionsEnabled() else { return }
            self.scheduledTargetDate = nil
            self.refreshScheduleTask = nil
            self.runDueBackgroundTick(at: self.now())
            self.scheduleNextBackgroundRefresh()
        }
    }

    func nextDueDates(at currentNow: Date? = nil) -> [ExtensionWidgetRef: Date] {
        dueDates(at: currentNow ?? now())
    }

    private func dueDates(at currentNow: Date, includeInFlight: Bool = false) -> [ExtensionWidgetRef: Date] {
        var result: [ExtensionWidgetRef: Date] = [:]
        for ref in extensionRefs(from: activeSlots) {
            guard let owner = extensions.extensionNamed(ref.extensionName),
                let widget = owner.widget(named: ref.widgetName),
                let interval = widget.interval
            else { continue }
            let record = scheduleRecords[ref.id] ?? ExtensionWidgetScheduleRecord()
            let inFlight = pollStates[ref.id]?.running == true || sessionIDByWidgetID[ref.id] != nil
            if !includeInFlight {
                // Never schedule a 1s busy loop while a poll or hidden drain is already in-flight.
                if pollStates[ref.id]?.running == true
                    || (sessionIDByWidgetID[ref.id] != nil && (!isLauncherVisible || record.lastRun == nil))
                {
                    continue
                }
            } else if record.lastRun == nil, inFlight {
                continue
            }
            result[ref] = ExtensionRefreshPolicy.nextDue(
                lastRun: record.lastRun,
                now: currentNow,
                interval: interval,
                consecutiveFailures: record.consecutiveFailures,
                entryID: ref.id)
        }
        return result
    }

    // MARK: - ExtensionRuntimeDelegate

    func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree) {
        guard var active = sessions[session],
            isCurrentSession(session, widgetID: active.widgetID, epoch: active.epoch)
        else { return }
        guard let root = tree.activeRoot, ExtensionWidgetTemplateKind(nodeType: root.type) != nil else {
            self.runtime(
                runtime, session: session,
                didFail: String(
                    localized: """
                        Widgets must render a Widget template component (Charts, Gauges, List, Media, Stats, \
                        Status, or Timer).
                        """))
            return
        }

        let isStillLoading = root.bool("isLoading") == true
        active.isLoading = isStillLoading
        sessions[session] = active

        liveTrees[active.widgetID] = tree

        if !isStillLoading || cachedTrees[active.widgetID] == nil {
            cachedTrees[active.widgetID] = tree
        }

        if !isStillLoading {
            let timestamp = now()
            active.hasDeliveredNonLoadingTree = true
            sessions[session] = active
            loadingIDs.remove(active.widgetID)
            updatedDates[active.widgetID] = timestamp
            statuses[active.widgetID] = .ready(updatedAt: timestamp)

            let followUp = completePoll(widgetID: active.widgetID, at: timestamp)
            recordRefreshResult(widgetID: active.widgetID, success: true, error: nil, now: timestamp)
            persistSnapshot(ref: active.ref, tree: tree, updatedAt: timestamp)

            if !isLauncherVisible, active.pendingActions == 0 {
                let widgetID = active.widgetID
                let ref = active.ref
                let epoch = active.epoch
                Task { @MainActor [weak self] in
                    await active.runtime.drainHostCalls()
                    guard let self,
                        self.isCurrentSession(session, widgetID: widgetID, epoch: epoch)
                    else { return }
                    let shouldFollowUp = followUp || (self.pollStates[widgetID]?.dirty == true)
                    if !self.isLauncherVisible, self.sessions[session]?.pendingActions == 0 {
                        self.stopSession(widgetID: widgetID)
                        if shouldFollowUp, self.activeSlots.contains(where: { $0.id == widgetID }) {
                            self.startOrRefreshIfNeeded(ref: ref, forceRestart: false, launchType: .background)
                        }
                    } else if shouldFollowUp, self.activeSlots.contains(where: { $0.id == widgetID }) {
                        self.startOrRefreshIfNeeded(ref: ref, forceRestart: true, launchType: .background)
                    }
                }
            } else if followUp {
                startOrRefreshIfNeeded(ref: active.ref, forceRestart: true, launchType: .background)
            }
        }
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String) {
        guard let active = sessions[session],
            isCurrentSession(session, widgetID: active.widgetID, epoch: active.epoch)
        else { return }
        let widgetID = active.widgetID
        loadingIDs.remove(widgetID)
        statuses[widgetID] = .failed(message)
        _ = completePoll(widgetID: widgetID, at: now())
        recordRefreshResult(widgetID: widgetID, success: false, error: message, now: now())
        Self.logger.error("Widget \(widgetID, privacy: .public) failed: \(message, privacy: .public)")
        stopSession(widgetID: widgetID)
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth: Int) {}

    func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void) {
        guard var active = sessions[session],
            isCurrentSession(session, widgetID: active.widgetID, epoch: active.epoch)
        else { return }
        active.pendingActions = max(0, active.pendingActions - 1)
        active.hostContext.activeActionCount = active.pendingActions
        sessions[session] = active
        if active.pendingActions == 0 {
            if !isLauncherVisible {
                stopSession(widgetID: active.widgetID)
            } else {
                active.timeoutTask?.cancel()
                sessions[session] = active
            }
        }
    }

    func runtime(_ runtime: ExtensionRuntime, log level: String, message: String) {
        if level == "error" {
            Self.logger.error("\(message, privacy: .public)")
        }
    }

    private func completePoll(widgetID: String, at timestamp: Date) -> Bool {
        var state = pollStates[widgetID] ?? WidgetPollState()
        state.running = false
        let followUp = state.dirty
        state.dirty = false
        state.lastSuccess = timestamp
        pollStates[widgetID] = state
        return followUp
    }

    // MARK: - Helpers & Disk Snapshots

    private func extensionRefs(from slots: [WidgetSlot]) -> [ExtensionWidgetRef] {
        slots.compactMap { slot in
            guard case .extensionWidget(let ext, let widget) = slot.descriptor else { return nil }
            return ExtensionWidgetRef(extensionName: ext, widgetName: widget)
        }
    }

    private func ref(forWidgetID widgetID: String) -> ExtensionWidgetRef? {
        for slot in activeSlots {
            if slot.id == widgetID, case .extensionWidget(let ext, let widget) = slot.descriptor {
                return ExtensionWidgetRef(extensionName: ext, widgetName: widget)
            }
        }
        guard widgetID.hasPrefix("ext:") else { return nil }
        let stripped = String(widgetID.dropFirst(4))
        guard let slash = stripped.firstIndex(of: "/") else { return nil }
        return ExtensionWidgetRef(
            extensionName: String(stripped[..<slash]),
            widgetName: String(stripped[stripped.index(after: slash)...]))
    }

    private func recordRefreshResult(widgetID: String, success: Bool, error: String?, now: Date) {
        var record = scheduleRecords[widgetID] ?? ExtensionWidgetScheduleRecord()
        record.lastRun = now
        if success {
            record.consecutiveFailures = 0
            record.lastError = nil
        } else {
            record.consecutiveFailures += 1
            record.lastError = error
        }
        scheduleRecords[widgetID] = record
        saveScheduleMetadata()
        scheduleNextBackgroundRefresh()
    }

    private func snapshotFileURL(widgetID: String) -> URL {
        let safe = widgetID.replacingOccurrences(of: "/", with: "__")
            .replacingOccurrences(of: ":", with: "_")
        return snapshotDirectory.appendingPathComponent("\(safe).json")
    }

    private func removeSnapshotFile(widgetID: String) {
        let url = snapshotFileURL(widgetID: widgetID)
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func persistSnapshot(ref: ExtensionWidgetRef, tree: RenderTree, updatedAt: Date) {
        guard let snapshot = ExtensionWidgetSnapshot(
            extensionName: ref.extensionName,
            widgetName: ref.widgetName,
            updatedAt: updatedAt,
            tree: tree),
            let data = try? JSONEncoder().encode(snapshot)
        else { return }
        let url = snapshotFileURL(widgetID: ref.id)
        let dir = snapshotDirectory
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private func loadSnapshotsIfNeeded() {
        guard !didLoadSnapshots else { return }
        didLoadSnapshots = true

        if let data = try? Data(contentsOf: metadataURL),
            let decoded = try? JSONDecoder().decode([String: ExtensionWidgetScheduleRecord].self, from: data)
        {
            scheduleRecords = decoded
        }

        let files = (try? FileManager.default.contentsOfDirectory(
            at: snapshotDirectory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        for url in files where url.pathExtension == "json" && url != metadataURL {
            guard let data = try? Data(contentsOf: url),
                let snapshot = try? decoder.decode(ExtensionWidgetSnapshot.self, from: data),
                let tree = snapshot.decodedTree()
            else { continue }
            let id = ExtensionWidgetRef(
                extensionName: snapshot.extensionName,
                widgetName: snapshot.widgetName).id
            if cachedTrees[id] == nil {
                cachedTrees[id] = tree
                updatedDates[id] = snapshot.updatedAt
                statuses[id] = .ready(updatedAt: snapshot.updatedAt)
            }
        }
    }

    private func saveScheduleMetadata() {
        guard let data = try? JSONEncoder().encode(scheduleRecords) else { return }
        let url = metadataURL
        let dir = snapshotDirectory
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Per-session `ExtensionHostContext` so up to 4 concurrent widget runtimes keep isolated storage,
/// extension attribution, and interactive vs. background guards.
@MainActor
private final class WidgetSessionHostContext: ExtensionHostContext {
    private let owner: InstalledExtension
    private let widgetID: String
    private let sessionID: String
    private let epoch: UInt64
    private let baseLaunchType: ExtensionLaunchType
    let storage: ExtensionStorage
    private weak var extensions: (any ExtensionWidgetHostProvider)?
    private weak var manager: ExtensionWidgetManager?
    var activeActionCount = 0

    init(
        owner: InstalledExtension,
        widgetID: String,
        sessionID: String,
        epoch: UInt64,
        baseLaunchType: ExtensionLaunchType,
        storage: ExtensionStorage,
        extensions: any ExtensionWidgetHostProvider,
        manager: ExtensionWidgetManager
    ) {
        self.owner = owner
        self.widgetID = widgetID
        self.sessionID = sessionID
        self.epoch = epoch
        self.baseLaunchType = baseLaunchType
        self.storage = storage
        self.extensions = extensions
        self.manager = manager
    }

    private var isValidSession: Bool {
        manager?.isCurrentSession(sessionID, widgetID: widgetID, epoch: epoch) == true
    }

    var activeExtensionName: String? { isValidSession ? owner.manifest.name : nil }

    var activeLaunchType: ExtensionLaunchType {
        activeActionCount > 0 ? .userInitiated : baseLaunchType
    }

    var pasteTarget: NSRunningApplication? {
        guard isValidSession else { return nil }
        return manager?.onPasteTarget?() ?? NSWorkspace.shared.frontmostApplication
    }

    var applicationURLs: [URL] {
        guard isValidSession else { return [] }
        return manager?.onApplicationURLs?() ?? []
    }

    func closeMainWindow(clearRootSearch: Bool) {
        guard isValidSession else { return }
        manager?.onClosePalette?(clearRootSearch)
    }

    func reopenPalette() {
        guard isValidSession else { return }
        manager?.onReopenPalette?()
    }

    func popToRoot() {}
    func clearSearchBar() {}

    func openPreferences(scope: String) {
        guard isValidSession else { return }
        manager?.onOpenPreferences?(owner.manifest.name, widgetID)
    }

    func updateCommandMetadata(subtitle: String?) {}

    func present(toast: ExtensionToast) -> Int {
        guard isValidSession, activeActionCount > 0 else { return 0 }
        return extensions?.present(toast: toast) ?? 0
    }

    func update(toast id: Int, with toast: ExtensionToast) {
        guard isValidSession, activeActionCount > 0 else { return }
        extensions?.update(toast: id, with: toast)
    }

    func hide(toast id: Int) {
        guard isValidSession else { return }
        extensions?.hide(toast: id)
    }

    func showHUD(_ text: String) {
        guard isValidSession, activeActionCount > 0 else { return }
        manager?.onShowHUD?(text)
    }

    func confirmAlert(_ alert: ExtensionAlert) async -> Bool {
        guard isValidSession, activeActionCount > 0 else { return false }
        let confirmed = await manager?.onConfirmAlert?(alert) ?? false
        return isValidSession && confirmed
    }

    func openWithPicker(path: String) async {
        guard isValidSession else { return }
        let target = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let candidates = NSWorkspace.shared.urlsForApplications(toOpen: target)
        guard candidates.count > 1 else {
            NSWorkspace.shared.open(target)
            return
        }
        let options = Array(candidates.prefix(4))
        let names = options.map { $0.deletingPathExtension().lastPathComponent }
        guard let choice = await manager?.onOpenWith?(target.lastPathComponent, names),
            isValidSession,
            options.indices.contains(choice)
        else { return }
        NSWorkspace.shared.open(
            [target], withApplicationAt: options[choice],
            configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    func launch(
        command name: String, extensionName: String?, arguments: [String: String],
        fallbackText: String?, launchType: ExtensionLaunchType, launchContext: [String: RenderValue]
    ) throws {
        guard isValidSession, let extensions else { throw ExtensionLaunchError.unknownCommand(name) }
        let targetExtensionName = extensionName ?? owner.manifest.name
        guard let targetOwner = extensions.extensionNamed(targetExtensionName),
            let command = targetOwner.command(named: name)
        else { throw ExtensionLaunchError.unknownCommand(name) }
        guard launchType != .background || command.mode != .view else {
            throw ExtensionLaunchError.unsupported("A view command cannot run in the background.")
        }
        manager?.onRunCommand?(targetOwner, command, arguments, fallbackText, launchType, launchContext)
    }

    func launch(_ link: ExtensionDeepLink) throws {
        guard isValidSession else { return }
        manager?.onDeepLink?(link)
    }
}
