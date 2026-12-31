import AppKit
import Foundation

extension ExtensionManager {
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

    func makeLaunchContext(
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

    func tearDownRuntime(_ sessionID: String, prewarm: Bool) async {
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

    func prewarmRuntimeIfNeeded() {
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
    func seedSearchBarAccessory(in tree: RenderTree) {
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
}
