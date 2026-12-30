import AppKit
import os

@MainActor
final class ExtensionMenuBarManager: ExtensionRuntimeDelegate {
    private let storage: ExtensionStorage
    private let commandMetadata: ExtensionCommandMetadataStore
    private let supportDirectory: URL
    private let executionTimeout: Duration
    private let showsStatusItems: Bool
    private let now: @MainActor () -> Date
    private let makeExecution: (InstalledExtension, ExtensionCommand, ExtensionLaunchType) -> Execution?
    private let onError: (String, InstalledExtension, Bool) -> Void
    private var installed: [InstalledExtension] = []
    private var controllers: [String: ExtensionMenuBarController] = [:]
    private var requests: [Request] = []
    private var active: Session?
    private var launchTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    struct Execution {
        let runtime: ExtensionRuntime
        var stop: () -> Void
        var enableInteraction: () -> Void = {}
    }

    var isRunning: Bool { active != nil }

    private struct Request {
        let reference: ExtensionCommandRef
        var type: ExtensionLaunchType = .background
        var arguments: [String: String] = [:]
        var context: [String: RenderValue] = [:]
        var scheduled = false
        var grantKey: ExtensionGrantKey?
    }

    private final class Session {
        let id = UUID().uuidString
        let request: Request
        let owner: InstalledExtension
        let mode: ExtensionCommandMode
        let execution: Execution
        var runtime: ExtensionRuntime { execution.runtime }
        var isLoading = true
        var pendingActions = 0
        var isInteractive: Bool

        init(request: Request, owner: InstalledExtension, mode: ExtensionCommandMode, execution: Execution) {
            self.request = request
            self.owner = owner
            self.mode = mode
            self.execution = execution
            isInteractive = request.type == .userInitiated
        }

        func enableInteraction() {
            isInteractive = true
            execution.enableInteraction()
        }
    }

    init(
        storage: ExtensionStorage, commandMetadata: ExtensionCommandMetadataStore, supportDirectory: URL,
        executionTimeout: Duration = .seconds(60), showsStatusItems: Bool = true,
        now: @escaping @MainActor () -> Date = Date.init,
        makeExecution: @escaping (InstalledExtension, ExtensionCommand, ExtensionLaunchType) -> Execution?,
        onError: @escaping (String, InstalledExtension, Bool) -> Void
    ) {
        self.storage = storage
        self.commandMetadata = commandMetadata
        self.supportDirectory = supportDirectory
        self.executionTimeout = executionTimeout
        self.showsStatusItems = showsStatusItems
        self.now = now
        self.makeExecution = makeExecution
        self.onError = onError
    }

    func synchronize(_ installed: [InstalledExtension]) {
        self.installed = installed
        let allowedEntryIDs = Set(
            installed.flatMap { owner in
                owner.manifest.commands.compactMap { command -> String? in
                    guard command.mode == .menuBar else { return nil }
                    let ref = ExtensionCommandRef(
                        extensionName: owner.manifest.name, commandName: command.name)
                    return metadata(ref).menuBarEnabled ? ref.entryID : nil
                }
            }
        )
        requests.removeAll { request in
            guard let (_, command) = resolve(request.reference) else { return true }
            if command.mode == .noView {
                return request.type == .background && !metadata(request.reference).backgroundEnabled
            }
            return !allowedEntryIDs.contains(request.reference.entryID)
        }
        if let active,
            active.mode == .menuBar,
            !allowedEntryIDs.contains(active.request.reference.entryID)
        {
            finish()
        }
        for reference in menuBarReferences() {
            guard let (owner, command) = resolve(reference), command.mode == .menuBar
            else {
                disable(reference.entryID)
                continue
            }
            if let snapshot = metadata(reference).menuBarSnapshot {
                controller(for: reference, owner: owner).update(snapshot)
            }
        }
        scheduleRefresh()
    }

    func run(
        _ owner: InstalledExtension, command: ExtensionCommand, arguments: [String: String] = [:],
        type: ExtensionLaunchType = .userInitiated, context: [String: RenderValue] = [:],
        grantKey: ExtensionGrantKey? = nil
    ) {
        let reference = ExtensionCommandRef(extensionName: owner.manifest.name, commandName: command.name)
        if command.mode == .noView, type == .background, !metadata(reference).backgroundEnabled {
            return
        }
        if command.mode == .menuBar, type == .userInitiated, !metadata(reference).menuBarEnabled {
            let effectiveKey =
                grantKey
                ?? ExtensionGrantKey(
                    ownerID: owner.manifest.name,
                    sourceIdentity: metadata(reference).sourceIdentity ?? .localUnverified,
                    commandID: command.name,
                    unattendedMode: .menuBar,
                    capabilityRevision: ExtensionCapabilityRevision(
                        modeRaw: command.mode.rawValue, intervalSeconds: command.interval))
            commandMetadata.setMenuBarEnabled(
                true, extension: reference.extensionName,
                command: reference.commandName, grantKey: effectiveKey)
            commandMetadata.flush()
        }
        enqueue(
            Request(
                reference: reference, type: type, arguments: arguments, context: context,
                grantKey: grantKey))
    }

    func disable(_ entryID: String) {
        requests.removeAll { $0.reference.entryID == entryID }
        controllers.removeValue(forKey: entryID)?.remove()
        if let reference = ExtensionCommandRef(entryID: entryID) {
            commandMetadata.setMenuBarEnabled(
                false, extension: reference.extensionName,
                command: reference.commandName)
            commandMetadata.flush()
        }
        if active?.request.reference.entryID == entryID { finish() }
        runNext()
        scheduleRefresh()
    }

    func remove(extensionName: String) {
        requests.removeAll { $0.reference.extensionName == extensionName }
        if active?.owner.manifest.name == extensionName { finish() }
        for reference in menuBarReferences() where reference.extensionName == extensionName {
            disable(reference.entryID)
        }
        commandMetadata.flush()
        runNext()
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        requests.removeAll()
        finish()
        for controller in controllers.values { controller.remove() }
        controllers.removeAll()
        installed = []
        commandMetadata.flush()
    }

    private func resolve(_ reference: ExtensionCommandRef) -> (InstalledExtension, ExtensionCommand)? {
        guard let owner = installed.first(where: { $0.manifest.name == reference.extensionName }),
            let command = owner.command(named: reference.commandName)
        else { return nil }
        return (owner, command)
    }

    private func metadata(_ reference: ExtensionCommandRef) -> ExtensionCommandMetadata {
        commandMetadata.metadata(extension: reference.extensionName, command: reference.commandName)
    }

    private func menuBarReferences() -> [ExtensionCommandRef] {
        commandMetadata.menuBarCommands().map {
            ExtensionCommandRef(extensionName: $0.extension, commandName: $0.command)
        }
    }

    private func enqueue(_ request: Request) {
        if request.scheduled, requests.contains(where: { $0.reference == request.reference }) { return }
        requests.removeAll { $0.reference == request.reference && $0.scheduled }
        requests.append(request)
        if active == nil { runNext() }
    }

    private func runNext() {
        guard active == nil, !requests.isEmpty else { return }
        let request = requests.removeFirst()
        let entryID = request.reference.entryID
        guard let (owner, command) = resolve(request.reference),
            (command.mode == .noView && (request.type != .background || metadata(request.reference).backgroundEnabled))
                || (command.mode == .menuBar && metadata(request.reference).menuBarEnabled)
        else { runNext(); return }
        if command.mode == .menuBar {
            let revision = ExtensionCapabilityRevision(
                modeRaw: command.mode.rawValue, intervalSeconds: command.interval)
            let stored = metadata(request.reference)
            let grantKey =
                request.grantKey
                ?? (stored.menuBarGrantKey?.capabilityRevision == revision
                    ? stored.menuBarGrantKey : nil)
                ?? ExtensionGrantKey(
                    ownerID: owner.manifest.name,
                    sourceIdentity: stored.sourceIdentity ?? .localUnverified,
                    commandID: command.name,
                    unattendedMode: .menuBar,
                    capabilityRevision: revision)
            commandMetadata.recordMenuBarRun(
                extension: request.reference.extensionName,
                command: request.reference.commandName,
                now: now(),
                grantKey: grantKey)
            scheduleRefresh()
        }

        let missing = storage.missingRequiredPreferences(
            extension: owner.manifest.name,
            schemas: owner.manifest.preferences + command.preferences)
        guard missing.isEmpty, let bundle = owner.bundleURL(for: command) else {
            let message =
                missing.isEmpty
                ? ExtensionLaunchError.notBuilt(command.title).localizedDescription
                : ExtensionLaunchError.missingPreferences(missing).localizedDescription
            controllers[entryID]?.showError(message)
            if request.type == .userInitiated || controllers[entryID]?.isOpen == true {
                onError(message, owner, !missing.isEmpty)
            }
            runNext()
            return
        }
        guard let execution = makeExecution(owner, command, request.type) else { runNext(); return }
        let runtime = execution.runtime
        runtime.setDelegate(self)
        let session = Session(request: request, owner: owner, mode: command.mode, execution: execution)
        active = session
        if controllers[entryID]?.isOpen == true { session.enableInteraction() }
        let support = supportDirectory.appendingPathComponent(ExtensionCatalog.safeName(owner.manifest.name))
        let context = ExtensionLaunchContext(
            extensionName: owner.manifest.name, extensionTitle: owner.title, commandName: command.name,
            commandMode: command.mode, assetsPath: owner.assetsPath, supportPath: support.path,
            preferences: storage.resolvedPreferences(
                extension: owner.manifest.name,
                schemas: owner.manifest.preferences + command.preferences),
            caches: storage.caches(extension: owner.manifest.name),
            arguments: command.completeArguments(request.arguments),
            fallbackText: nil, launchType: request.type,
            isDarkAppearance: ThemeAppearancePolicy.isDarkSurface(
                preset: Theme.activePreset,
                appEffectiveIsDark: NSApp?.effectiveAppearance.isDark ?? false), launchContext: request.context)
        launchTask = Task { [weak self] in
            do {
                let code = try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
                    return try String(contentsOf: bundle, encoding: .utf8)
                }.value
                guard !Task.isCancelled else { return }
                try await runtime.boot(config: .current(supportDirectory: support))
                guard !Task.isCancelled else { runtime.shutdown(); return }
                await runtime.start(
                    session: session.id, code: code, file: bundle, mode: command.mode, context: context)
            } catch {
                self?.runtime(runtime, session: session.id, didFail: error.localizedDescription)
            }
        }
        armDeadline(session)
    }

    func controller(
        for reference: ExtensionCommandRef, owner: InstalledExtension
    ) -> ExtensionMenuBarController {
        if let controller = controllers[reference.entryID] { return controller }
        let controller = ExtensionMenuBarController(
            entryID: reference.entryID, assetsPath: owner.assetsPath,
            isVisible: showsStatusItems)
        controller.onOpen = { [weak self] in
            guard let self else { return }
            if self.active?.request.reference == reference {
                self.idleTask?.cancel()
                self.active?.enableInteraction()
                return
            }
            let queued = self.requests.firstIndex { $0.reference == reference && !$0.scheduled }
            let request =
                queued.map { self.requests.remove(at: $0) }
                ?? Request(reference: reference, type: .userInitiated)
            self.requests.removeAll { $0.reference == reference && $0.scheduled }
            self.requests.insert(request, at: 0)
            self.releaseIfIdle()
            self.runNext()
        }
        controller.onClose = { [weak self] in
            guard let self, let active = self.active, active.request.reference == reference else { return }
            self.armDeadline(active)
            self.releaseIfIdle()
        }
        controller.onAction = { [weak self] session, handler, type in
            guard let self, let active = self.active, active.id == session else { return }
            self.idleTask?.cancel()
            active.enableInteraction()
            active.pendingActions += 1
            self.armDeadline(active)
            Task {
                await active.runtime.dispatch(
                    session: session, handler: handler,
                    payload: ExtensionRuntime.jsonString(from: [["type": type]]),
                    completesSession: true)
            }
        }
        controller.onActionUnavailable = { [weak self] in
            self?.onError(
                String(localized: "This menu item changed. Open the menu and try again."), owner, false)
        }
        controllers[reference.entryID] = controller
        return controller
    }

    private func armDeadline(_ session: Session) {
        deadlineTask?.cancel()
        let timeout = executionTimeout
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.active?.id == session.id else { return }
            if self.controllers[session.request.reference.entryID]?.isOpen == true,
                !session.isLoading, session.pendingActions == 0
            {
                return
            }
            self.runtime(
                session.runtime, session: session.id,
                didFail: String(localized: "The menu bar command timed out."))
        }
    }

    private func releaseIfIdle() {
        idleTask?.cancel()
        guard let active, !active.isLoading, active.pendingActions == 0,
            controllers[active.request.reference.entryID]?.isOpen != true
        else { return }
        idleTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            await active.runtime.drainHostCalls()
            // Settled host calls commit their render on a later React tick.
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard !Task.isCancelled, let self, self.active?.id == active.id,
                !active.isLoading, active.pendingActions == 0,
                self.controllers[active.request.reference.entryID]?.isOpen != true
            else { return }
            self.finish()
            self.runNext()
        }
    }

    private func finish() {
        launchTask?.cancel()
        deadlineTask?.cancel()
        idleTask?.cancel()
        launchTask = nil
        deadlineTask = nil
        idleTask = nil
        guard let session = active else { return }
        active = nil
        session.execution.stop()
        session.runtime.shutdown()
        storage.flush()
        controllers[session.request.reference.entryID]?.clearMenu()
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        let currentTime = now()
        guard let next = dueDates(at: currentTime).values.min() else { return }
        let waitSeconds = max(0, next.timeIntervalSince(currentTime))
        refreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(waitSeconds), tolerance: .seconds(1))
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.enqueueDueScheduledCommands()
            self.scheduleRefresh()
        }
    }

    func enqueueDueScheduledCommands() {
        let currentTime = now()
        for (reference, date) in dueDates(at: currentTime) where date <= currentTime {
            guard active?.request.reference != reference else { continue }
            enqueue(Request(reference: reference, scheduled: true))
        }
    }

    var queuedRequestCount: Int { requests.count }

    /// The background loop's cadence: from lastRun, with its backoff and per-command phase.
    func dueDates(at currentTime: Date? = nil) -> [ExtensionCommandRef: Date] {
        var dates: [ExtensionCommandRef: Date] = [:]
        let currentTime = currentTime ?? now()
        for reference in menuBarReferences() {
            guard let (_, command) = resolve(reference), let interval = command.interval else { continue }
            let record = metadata(reference)
            dates[reference] = ExtensionRefreshPolicy.nextDue(
                lastRun: record.lastRun, now: currentTime, interval: interval,
                consecutiveFailures: record.consecutiveFailures, entryID: reference.entryID)
        }
        return dates
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree) {
        guard let active, active.id == session else { return }
        let reference = active.request.reference
        let root = tree.activeRoot
        guard root == nil || root?.type == "MenuBarExtra" else {
            self.runtime(
                runtime, session: session,
                didFail: String(localized: "A menu bar command must render MenuBarExtra or null."))
            return
        }
        let wasLoading = active.isLoading
        active.isLoading = root?.bool("isLoading") == true
        if !wasLoading, active.isLoading { armDeadline(active) }
        if let root {
            let snapshot = ExtensionMenuBarSnapshot(node: root)
            let controller = controller(for: reference, owner: active.owner)
            if !active.isLoading || metadata(reference).menuBarSnapshot == nil { controller.update(snapshot) }
            controller.showMenu(root, session: session)
            if !active.isLoading, active.mode == .menuBar {
                commandMetadata.setMenuBarSnapshot(
                    snapshot, extension: reference.extensionName,
                    command: reference.commandName)
                commandMetadata.clearBackgroundError(
                    extension: reference.extensionName,
                    command: reference.commandName)
            }
        } else {
            controllers.removeValue(forKey: reference.entryID)?.remove()
            if active.mode == .menuBar {
                commandMetadata.setMenuBarSnapshot(
                    nil, extension: reference.extensionName,
                    command: reference.commandName)
            }
        }
        releaseIfIdle()
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String) {
        guard let active, active.id == session else { return }
        let reference = active.request.reference
        // Recorded as a failed refresh, so a broken item backs off instead of retrying.
        if active.mode == .menuBar {
            commandMetadata.recordBackgroundResult(
                extension: reference.extensionName, command: reference.commandName, success: false,
                error: message, now: now())
        }
        controllers[active.request.reference.entryID]?.showError(message)
        if active.isInteractive { onError(message, active.owner, false) }
        finish()
        runNext()
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth: Int) {}

    func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void) {
        guard let active, active.id == session else { return }
        active.pendingActions = max(0, active.pendingActions - 1)
        if active.mode == .noView { active.isLoading = false }
        releaseIfIdle()
    }

    func runtime(_ runtime: ExtensionRuntime, log level: String, message: String) {
        if level == "error" {
            Logger(subsystem: "com.sauravsz.szcast", category: "extension-menu-bar").error(
                "\(message, privacy: .public)")
        }
    }
}

extension ExtensionMenuBarSnapshot {
    /// The icon travels as JSON because a rendered prop is not Codable.
    init(node: RenderNode) {
        title = node.string("title")
        tooltip = node.string("tooltip")
        if let value = node.props["icon"],
            let data = try? JSONSerialization.data(
                withJSONObject: value.jsonValue, options: .fragmentsAllowed)
        {
            iconJSON = String(bytes: data, encoding: .utf8)
        } else {
            iconJSON = nil
        }
        hasMenu = !node.children.isEmpty
    }

    var icon: RenderValue? {
        guard let data = iconJSON?.data(using: .utf8),
            let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        else { return nil }
        return RenderValue(json: value)
    }
}
