import Foundation

extension ExtensionManager {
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
    func ensureBackgroundLoop() {
        guard isEnabled, backgroundTask == nil, hasEnabledBackgroundCommands else { return }
        backgroundTask = Task { [weak self] in await self?.backgroundLoop() }
    }

    private var hasEnabledBackgroundCommands: Bool {
        schedulableCommands().contains { owner, command in
            commandMetadata.metadata(extension: owner.manifest.name, command: command.name)
                .backgroundEnabled
        }
    }

    func restartBackgroundLoop() {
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
    func abortBackgroundRun(revoked: Bool = false) async {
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
    func resumeBackground(forSession session: String? = nil, with result: Bool) {
        guard let activeSession = backgroundSessionID, backgroundResult == nil else { return }
        if let session, session != activeSession { return }
        backgroundResult = result
        guard let continuation = backgroundContinuation else { return }
        backgroundContinuation = nil
        continuation.resume(returning: result)
    }
}
