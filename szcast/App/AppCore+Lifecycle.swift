import AppKit
import Darwin
import os

extension AppCore {
    func start(launchedByUser: Bool) {
        Signposts.interval("AppCore.start") {
            BundledFontCatalog.registerIfNeeded()
            // Shorten AppKit's ~2–3s tooltip delay; registration domain, so a user default wins.
            UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 250])
            NSApp.setActivationPolicy(.accessory)
            dictationAudioDucker.recover()
            applyAppearance()
            applyMotion()
            applyIconStyle()
            observeEffectiveAppearance()
            observeDisplayOptions()
            pinnedEmoji.onPersistenceFailure = { [weak self] in
                self?.showMessage(String(localized: "Couldn't save Emoji & Symbols pins"), tone: .danger)
            }

            typealias EmojiSuggestions = (range: NSRange, suggestions: [String])
            let emojiProvider: (String, Int) -> EmojiSuggestions? = { [weak self] text, cursor in
                guard let self,
                      let trigger = InlineEmojiCompletionService.shared.detectTrigger(in: text, cursorLocation: cursor) else {
                    return nil
                }
                let suggestions = InlineEmojiCompletionService.shared.suggestions(
                    for: trigger.token,
                    index: emojiIndex,
                    frequent: frequentEmoji,
                    pinned: pinnedEmoji,
                    tone: settings.emojiSkinTone,
                    limit: 10
                ).map(\.glyph)
                return (trigger.range, suggestions)
            }
            FormTextArea.defaultEmojiSuggestionProvider = emojiProvider
            NoteTextView.defaultEmojiSuggestionProvider = emojiProvider
            ComposerTextView.defaultEmojiSuggestionProvider = emojiProvider
            ComposerTextView.defaultMentionSuggestionProvider = { [weak self] text, cursor in
                guard let self,
                      let trigger = InlineMentionCompletionService.shared.detectTrigger(in: text, cursorLocation: cursor) else {
                    return nil
                }
                let activeChat = aiChatCoordinator.chats.window
                let skillSlugs: [String]
                let workFiles: [String]
                if activeChat.agentConfig.isEnabled {
                    skillSlugs = AgentSkillLoader.loadSkills(
                        workDirectory: activeChat.agentConfig.workDirectoryURL
                    ).map(\.slug)
                    workFiles = activeChat.agentConfig.workDirectoryURL.map {
                        WorkDirectoryFileIndex.listRelativeFiles(in: $0, limit: 200)
                    } ?? []
                } else {
                    skillSlugs = []
                    workFiles = []
                }
                let suggestions = InlineMentionCompletionService.shared.suggestions(
                    for: trigger.token,
                    mcpSlugs: mcpCoordinator.slugs,
                    promptSlugs: chatPrompts.prompts.map(\.slug),
                    skillSlugs: skillSlugs,
                    workDirectoryFiles: workFiles
                )
                guard !suggestions.isEmpty else { return nil }
                return (trigger.range, suggestions)
            }

            appIndex.start(settings: settings)
            rootWidgetStore.attach(appIndex: appIndex)
            configureWidgetManager()
            WeatherService.shared.useFahrenheit = settings.weatherUseFahrenheit
            FlightTrackerService.shared.isEnabled = settings.flightTrackerEnabled
            clipboardCoordinator.applyEnabled()
            extensions.start(appIndex: appIndex, coordinator: extensionCoordinator)
            extensionCoordinator.applyEnabled()
            fileSearchCoordinator.applyEnabled()
            windowSwitchCoordinator.applyEnabled()
            menuSearchCoordinator.applyEnabled()
            fileSearchCoordinator.applyPolicy()
            notesCoordinator.applyEnabled()
            if settings.notetakerEnabled && settings.notetakerDetectCalls {
                meetingNotetaker.syncCallDetection()
            }
            installedAI.launchSettings = { [aiSettings] in aiSettings.launch(for: $0) }
            chatGPTSubscription.launchSettings = { [aiSettings] in aiSettings.launch(for: .codex) }
            aiChatCoordinator.applyEnabled()
            mcpCoordinator.applyEnabled()
            customQuickActions.onChange = { [weak self] _ in
                self?.quickActionCoordinator.applyCustomQuickActionsPresence()
            }
            // Before `hotKeys.start` even when off: the prune reads it.
            customQuickActions.load()
            quickActionCoordinator.applyEnabled()
            customCommands.onChange = { [weak self] _ in
                self?.customCommandCoordinator.applyCustomCommandsPresence()
            }
            customCommandCoordinator.applyCustomCommandsPresence()
            applyWindowCommandsPresence()
            customWindowSizes.onChange = { [weak self] _ in
                self?.customWindowSizeCoordinator.applyCustomWindowSizesPresence()
            }
            customWindowSizeCoordinator.applyCustomWindowSizesPresence()
            windowLayouts.onChange = { [weak self] _ in
                self?.windowLayoutCoordinator.applyWindowLayoutsPresence()
            }
            windowLayoutCoordinator.applyWindowLayoutsPresence()
            rooms.onChange = { [weak self] _ in self?.roomCoordinator.applyRoomsPresence() }
            roomCoordinator.applyRoomsPresence()
            // A crash can leave windows parked off-screen; they come home before anything else.
            roomCoordinator.recoverParkedWindows()
            quicklinks.onChange = { [weak self] _ in
                self?.quicklinkCoordinator.applyQuicklinksPresence()
            }
            // Before `hotKeys.start` even when off: the prune reads it. docs/features/quicklinks.md
            quicklinks.load()
            quicklinks.seedDefaultsIfNeeded()
            quicklinkCoordinator.applyQuicklinksPresence()
            appleShortcutCoordinator.applyPresence()
            paletteCoordinator.onLauncherShown = { [weak self] in
                guard let self else { return }
                self.appleShortcutCoordinator.refresh()
                self.aiChatCoordinator.prepareSelectionForLauncher(
                    from: self.paletteCoordinator.targetApp)
                self.onLauncherShownForWidgets()
            }
            paletteCoordinator.onScreenOpening = { [weak self] mode in
                StatsMonitor.shared.isDashboardActive = (mode == .systemStats)
                switch mode {
                case .menuSearch: self?.menuSearchCoordinator.load()
                case .switchWindows: self?.windowSwitchCoordinator.load()
                case .rooms, .roomWindows: self?.roomCoordinator.load()
                case .keesz: self?.keeSZService.enforceAutoLockDeadlineIfNeeded()
                case .bitwarden: self?.bitwardenService.enforceAutoLockDeadlineIfNeeded()
                default: break
                }
            }
            updateCoordinator.applyEnabled()
            calendarCoordinator.applyEnabled()
            applyExtendedFeaturesPresence()
            Task { await appIndex.refresh() }
            Task { await emojiIndex.load(languages: SystemLanguages.preferred) }
            currencyRates.start()
            systemsReaderService.startBackgroundTranscriptSync()
            memoryPressureMonitor = SystemMemoryPressureMonitor {
                IconCache.clearMemory()
                ExtensionIconCache.clearMemory()
                NoteImageCache.clear()
                ClipboardLinkPreviewCache.shared.clearMemory()
                StatsProcessIconCache.shared.clearMemory()
                DictationLlamaServerManager.shared.handleMemoryPressure()
            }
            if let bridge = BrowserLinkBridge(
                keeSZService: keeSZService,
                bitwardenService: bitwardenService,
                isKeeSZEnabled: { [weak self] in self?.settings.keeszEnabled ?? true },
                isBitwardenEnabled: { [weak self] in self?.settings.bitwardenEnabled ?? true },
                bundleID: Bundle.main.bundleIdentifier
            ) {
                bridge.start()
                browserLinkBridge = bridge
            }
            updateChecker.onUpdateAvailable = { [weak self] in self?.updateCoordinator.offer($0) }
            updateCoordinator.applyAutomaticChecking()

            hyperKey.healthTicker = healthTicker
            dictationKey.healthTicker = healthTicker
            hotKeys.modifierTapMonitor.healthTicker = healthTicker
            snippetListener.healthTicker = healthTicker

            hotKeys.onTogglePalette = { [weak self] in self?.paletteCoordinator.togglePalette() }
            hotKeys.dictationEnabled = settings.dictationEnabled
            hotKeys.dictationHoldToTalk = settings.dictationMode == .pushToTalk
            hotKeys.onDictationPressed = { [weak self] in self?.dictationCoordinator.pressed() }
            hotKeys.onDictationSecondaryPressed = { [weak self] in self?.dictationCoordinator.pressedSecondary() }
            hotKeys.onDictationSecondaryReleased = { [weak self] in self?.dictationCoordinator.releasedSecondary() }
            hotKeys.onDictationReleased = { [weak self] in self?.dictationCoordinator.released() }
            hotKeys.onDictationCancelled = { [weak self] in self?.dictationCoordinator.cancel() }
            hotKeys.onDictationHoldTap = { [weak self] in self?.dictationCoordinator.holdTapped() }
            hotKeys.onDictationHoldDoubleTap = { [weak self] in self?.dictationCoordinator.holdDoubleTapped() }
            hotKeys.onDictationAddWord = { [weak self] in self?.dictationCoordinator.addSelectedWordToDictionary() }
            hotKeys.onDictationPasteLast = { [weak self] in self?.dictationCoordinator.pasteLastDictation() }
            hotKeys.onDictationCopyLast = { [weak self] in self?.dictationCoordinator.copyLastDictation() }
            hotKeys.onRunCommand = { [weak self] id in
                self?.recordHotKeySignal(itemKey: id.rawValue)
                self?.launcherCoordinator.runCommand(id)
            }
            hotKeys.onRunCustomCommand = { [weak self] id in
                self?.recordHotKeySignal(itemKey: CustomCommand.entryIDPrefix + id.uuidString.lowercased())
                self?.customCommandCoordinator.runCustomCommand(id: id)
            }
            hotKeys.onRunSystemAction = { [weak self] id in
                self?.recordHotKeySignal(itemKey: "system-action:" + id.rawValue)
                self?.systemActionCoordinator.runSystemAction(id: id)
            }

            // Display Tweaks: only apply if explicitly enabled; default is off and native ColorSync gamma restored
            if settings.displayTweaksEnabled {
                DisplayTweaksService.shared.applyGammaSet(
                    settings.displayTweaksGammaSet,
                    displayID: settings.displayTweaksDisplayID
                )
            } else {
                DisplayTweaksService.shared.restoreGamma()
            }

            if settings.statsEnabled {
                StatsMonitor.shared.start(interval: settings.statsRefreshInterval)
                StatsMenuBarManager.shared.syncWithSettings()
            }
            hotKeys.onRunWindowCommand = { [weak self] id in
                self?.recordHotKeySignal(itemKey: "window-command:" + id.rawValue)
                self?.windowCommandCoordinator.runWindowCommand(id: id)
            }
            hotKeys.onRunWindowLayout = { [weak self] id in
                self?.recordHotKeySignal(itemKey: WindowLayout.entryIDPrefix + id.uuidString.lowercased())
                self?.windowLayoutCoordinator.runWindowLayout(id: id)
            }
            hotKeys.onEnterRoom = { [weak self] id in
                self?.recordHotKeySignal(itemKey: Room.entryIDPrefix + id.uuidString.lowercased())
                self?.roomCoordinator.enterRoom(id: id)
            }
            hotKeys.onRunCustomWindowSize = { [weak self] id in
                self?.recordHotKeySignal(itemKey: CustomWindowSize.entryIDPrefix + id.uuidString.lowercased())
                self?.windowCommandCoordinator.runCustomWindowSize(id: id)
            }
            hotKeys.onOpenQuicklink = { [weak self] id in
                self?.recordHotKeySignal(itemKey: Quicklink.entryIDPrefix + id.uuidString.lowercased())
                self?.quicklinkCoordinator.openQuicklinkFromHotKey(id: id)
            }
            hotKeys.onRunQuickAction = { [weak self] id in
                self?.recordHotKeySignal(itemKey: CustomQuickAction.entryIDPrefix + id.uuidString.lowercased())
                self?.quickActionCoordinator.run(id: id)
            }
            hotKeys.onRunAppleShortcut = { [weak self] id in
                self?.recordHotKeySignal(itemKey: AppleShortcut.entryID(for: id))
                self?.appleShortcutCoordinator.run(id: id)
            }
            hotKeys.onExpandSnippet = { [weak self] id in
                self?.recordHotKeySignal(itemKey: id, scope: .snippet)
                self?.recordHotKeySignal(itemKey: StoredSnippet.entryIDPrefix + id, scope: .launcher)
                self?.snippetCoordinator.expandSnippetFromHotKey(id: id)
            }
            hotKeys.onRunExtensionCommand = { [weak self] entryID in
                self?.recordHotKeySignal(itemKey: entryID)
                self?.extensionCoordinator.runExtensionCommand(entryID: entryID)
            }
            extensions.onDidUninstall = { [weak self] entryIDs in
                self?.extensionCoordinator.removeExtensionReferences(entryIDs: entryIDs)
                let names = Set(entryIDs.compactMap { ExtensionCommandRef(entryID: $0)?.extensionName })
                for name in names {
                    self?.rootWidgetStore.purgeRemovedExtensionWidgets(extensionName: name)
                    self?.extensionWidgetManager.purgeRemovedExtension(name: name)
                }
            }
            extensions.onDidUninstallExtension = { [weak self] name in
                self?.rootWidgetStore.purgeRemovedExtensionWidgets(extensionName: name)
                self?.extensionWidgetManager.purgeRemovedExtension(name: name)
            }
            // A schedule runs with nobody watching, so it is asked for rather than assumed.
            extensions.onBackgroundConsent = { [weak self] extensionName, commandTitle, interval
                in
                guard let self else { return false }
                return await self.confirm(
                    title: String(
                        localized: "Run “\(commandTitle)” in the background?"),
                    message: String(
                        localized: """
                            \(extensionName) can run this command on a schedule, about every \
                            \(Self.intervalDescription(interval)). It runs on this Mac with no \
                            window open, so it can reach the network and your files while you \
                            are not watching. You can turn this off again in Settings.
                            """),
                    symbol: "clock.arrow.circlepath", confirmTitle: String(localized: "Allow"),
                    tone: .neutral, confirmRole: .standard)
            }
            appIndex.onScan = { [weak self] in
                guard let self else { return }
                hotKeys.removeAppBindings(where: appIndex.isUninstalled)
                // After the first scan, so the file's apps and panes have entries to match.
                if settings.settingsFileEnabled, settingsFile == nil {
                    startSettingsFile(importing: true)
                    // The import may have cleared bindings the file has no opinion about; seeding
                    // afterwards means the shipped chords survive a first-run settings.json.
                    hotKeys.seedDefaultsIfNeeded()
                } else if let launcherSettingsFile {
                    reportSettingsFileIssues(launcherSettingsFile.applyInstalled())
                }
            }
            appIndex.contextProvider = { [weak self] in self?.currentLearningContext() }
            fileIndexer.index.contextProvider = { [weak self] in self?.currentBackgroundLearningContext() }
            syncLearningConfiguration()
            learningStore.start(
                migratingLauncherURL: AppPaths.applicationSupport()
                    .appendingPathComponent("launcher-ranking.json"),
                migratingEmojiRecords: frequentEmoji.records.map {
                    BehaviorLearningStore.LegacyEmojiSeed(glyph: $0.glyph, count: $0.count, lastUsed: $0.lastUsed)
                })

            hotKeys.displayName = { [weak self] action in self?.hotKeyDisplayName(for: action) }
            hotKeys.allowsAction = { [weak self] in self?.allowsHotKeyAction($0) ?? false }
            KeyShortcut.displayedHyperChord = { [settings] in
                guard settings.hyperKey != .none else { return nil }
                return KeyShortcut.hyperChord(includesShift: settings.hyperKeyIncludesShift)
            }
            SystemActionRunner.onAsyncFailure = { [weak self] id, failure in
                self?.systemActionCoordinator.presentSystemActionFailure(id: id, failure: failure)
            }
            hotKeys.onRegistrationFailure = { [weak self] shortcut in
                let chord = shortcut.keycaps.joined()
                self?.showMessage(String(localized: "Couldn't Activate “\(chord)”"), tone: .danger)
            }
            hotKeys.start(
                customCommandIDs: Set(customCommands.commands.map(\.id)),
                quicklinkIDs: quicklinks.isAvailable ? Set(quicklinks.quicklinks.map(\.id)) : nil,
                windowLayoutIDs: Set(windowLayouts.layouts.map(\.id)),
                windowRoomIDs: Set(rooms.rooms.map(\.id)),
                customWindowSizeIDs: Set(customWindowSizes.sizes.map(\.id)),
                quickActionIDs: customQuickActions.isAvailable ? Set(customQuickActions.actions.map(\.id)) : nil)
            trackHotKeyAllowance()
            // After `hotKeys.start`: Secure Input equivalents are built from the loaded bindings.
            hyperKey.onProblem = { [weak self] in self?.showMessage($0, tone: .danger) }
            hyperKey.start()
            dictationKey.onProblem = { [weak self] in self?.showMessage($0, tone: .danger) }
            dictationKey.start()

            snippetsStore.onSnippetIDsMoved = { [weak self] moves in
                self?.hotKeys.migrateSnippetBindings(moves)
            }
            snippetsStore.onSnapshot = { [weak self] snapshot in
                guard let self else { return }
                self.snippetCoordinator.applySnippetsLauncherPresence()
                self.snippetListener.update(snapshot.records, folders: snapshot.folders)
                self.hotKeys.removeSnippetBindings(keeping: snapshot.fileIDs)
                self.hotKeys.applyAllowance()
            }
            // Off out of the box, so an unused feature costs no load, watcher or tap.
            if settings.snippetsEnabled {
                Task { await snippetsStore.start() }
                snippetCoordinator.startSnippetKeywordListener()
            }
            if settings.contextualCompletionEnabled {
                completionCoordinator.start()
            }
            // Unconditional: a disabled feature has to take its command rows down with it.
            snippetCoordinator.applySnippetsLauncherPresence()

            observeFeatureSwitches()
            observeSleepAndWake()

            dictationCoordinator.macVocabularySourceProvider = { [weak self] in
                guard let self else { return .init() }
                return await self.collectMacVocabularySnapshot()
            }
            dictationCoordinator.appleIntelligenceNarrativeGenerator = { system, user in
                guard AppleIntelligenceProvider.status().isAvailable else { return nil }
                let provider = AppleIntelligenceProvider(guardrails: .permissiveContentTransformations)
                return try? await Self.collectText(
                    from: provider,
                    systemPrompt: system,
                    userPrompt: user,
                    maxOutputTokens: 256
                )
            }

            if settings.dictationEnabled {
                dictationCoordinator.prewarm()
                if settings.dictationMacWordRepoEnabled {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(4))
                        guard let self,
                              self.settings.dictationEnabled,
                              self.settings.dictationMacWordRepoEnabled,
                              let provider = self.dictationCoordinator.macVocabularySourceProvider
                        else { return }
                        self.dictationCoordinator.wordRepository.refreshIfNeeded(
                            minimumInterval: 300,
                            sourceProvider: provider
                        )
                    }
                }
            }

            // First launch binds no hotkey, so guide once; the marker is written at show-time.
            if !OnboardingState.hasOnboarded {
                OnboardingState.markShown()
                onboardingCoordinator.showOnboarding()
            } else if launchedByUser {
                paletteCoordinator.showPalette(mode: .launcher)
            }
            usageCounter.start()
            eyeBreakCoordinator.start()
            backupScheduler.start()
            reportInstall(updateChecker.takeInstallReport())
        }
        openPendingURLs()
    }

    private func reportInstall(_ report: UpdateCheckStore.InstallReport?) {
        switch report {
        case .installed(let version):
            showMessage(String(localized: "Updated to szcast \(version.description)"))
        case .notInstalled(let version):
            showMessage(
                String(
                    localized: """
                        szcast \(version.description) could not be installed. \
                        Check for updates to try again.
                        """),
                tone: .danger)
        case nil:
            break
        }
    }

    private func openPendingURLs() {
        let waiting = pendingURLs ?? []
        pendingURLs = nil
        waiting.forEach(handleOpenURL)
    }

    func handleReopen() {
        if settings.dictationEnabled {
            dictationCoordinator.prewarm()
        }
        if settingsCoordinator.focusExisting() { return }
        if aiChatCoordinator.focusExisting() { return }
        if onboardingCoordinator.focusExisting() { return }
        if customCommandCoordinator.focusOutputWindow() { return }
        paletteCoordinator.showPalette(mode: .launcher, restoreAnyMode: true)
    }

    func handleOpenURL(_ url: URL) {
        if pendingURLs != nil {
            pendingURLs?.append(url)
            return
        }
        if deepLinkCoordinator.handles(url) {
            deepLinkCoordinator.open(url)
            return
        }
        guard ExtensionDeepLink.claims(url) else { return }
        guard let route = ExtensionDeepLink.route(url: url) else {
            paletteCoordinator.showPalette(mode: .launcher, restoreAnyMode: true)
            return
        }
        switch route {
        case .command(let link):
            extensionCoordinator.runDeepLink(link)
        case .storeInstall(let install):
            extensionCoordinator.showStoreInstall(install)
        }
    }

    func allowsHotKeyAction(_ action: HotKeyAction) -> Bool {
        guard visibility.allowsHotKey(action) else { return false }
        switch action {
        case .dictation, .dictationSecondary, .dictationAddWord, .dictationPasteLast, .dictationCopyLast:
            return settings.dictationEnabled
        case .command(let id): return appIndex.isCommandEnabled(id)
        case .windowCommand, .customWindowSize, .windowLayout, .windowRoom:
            return settings.windowManagementEnabled
        case .customCommand(let id):
            return settings.customCommandsEnabled && customCommands.command(id: id)?.isEnabled == true
        // Snippets load after `start()`; observing `snippets` re-registers them once they arrive.
        case .snippet(let id):
            return settings.snippetsEnabled && snippetsStore.isSnippetEffectivelyEnabled(id: id)
        case .quickAction: return settings.quickActionsEnabled && customQuickActions.isAvailable
        case .quicklink(let id):
            return settings.quicklinksEnabled && quicklinks.isAvailable
                && quicklinks.quicklink(id: id)?.isEnabled == true
        case .appleShortcut: return settings.appleShortcutsEnabled
        case .extensionCommand: return settings.extensionsEnabled
        case .togglePalette, .app, .settingsPane, .systemAction: return true
        }
    }

    /// Re-arms on whatever `allowsHotKeyAction` read: feature switches, visibility, dictation.
    private func trackHotKeyAllowance() {
        withObservationTracking {
            hotKeys.applyAllowance()
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackHotKeyAllowance() }
        }
    }

    /// The store-backed half of the conflict message; `HotKeyManager` names the catalogs itself.
    private func hotKeyDisplayName(for action: HotKeyAction) -> String? {
        switch action {
        case .app(let bundleID):
            return appIndex.apps.first { $0.kind == .application && $0.bundleID == bundleID }?.name
        case .settingsPane(let bundleID):
            return appIndex.apps.first { $0.kind == .systemSettings && $0.bundleID == bundleID }?
                .name
        case .customCommand(let id):
            return customCommands.command(id: id)?.name
        case .quicklink(let id):
            return quicklinks.quicklink(id: id)?.name
        case .quickAction(let id):
            return customQuickActions.action(id: id)?.name
        case .windowLayout(let id):
            return windowLayouts.layout(id: id)?.name
        case .windowRoom(let id):
            return rooms.room(id: id)?.name
        case .customWindowSize(let id):
            return customWindowSizes.size(id: id)?.name
        case .appleShortcut(let id):
            return appleShortcutCoordinator.name(of: id)
        case .snippet(let id):
            return snippetsStore.record(id: id)?.snippet.name
        case .extensionCommand(let entryID):
            return appIndex.apps.first { $0.kind == .extensionCommand && $0.id == entryID }?.name
        case .togglePalette, .dictation, .dictationSecondary, .dictationAddWord,
             .dictationPasteLast, .dictationCopyLast, .command, .systemAction, .windowCommand:
            return nil
        }
    }

    func flushNotesForTermination() async -> Bool {
        await notesCoordinator.prepareForTermination()
    }

    func stopDictationForTermination() async {
        if didCreateMeetingNotetaker {
            await meetingNotetaker.prepareForTermination()
        }
        if didCreateDictationCoordinator {
            dictationCoordinator.prepareForTermination()
            await dictationCoordinator.historyStore.flushPendingWrites()
        }
        DictationLlamaServerManager.shared.stop()
        dictationAudioDucker.restoreImmediately()
        await dictationAudioDucker.waitForTransition()
        if didCreateDictationModels {
            await dictationModels.stop()
        }
    }

    func flushStoresForTermination() async {
        await launcherRanking.flush()
        learningStore.flush()
    }

    func drainTextInjectionForTermination() async {
        await textInjector.prepareForTerminationAndDrain()
    }

    func cancelTextInjectionTerminationDrain() {
        textInjector.cancelTerminationDrain()
    }

    /// Idempotent: both switches are tracked, and either one flipping re-runs the whole decision.
    func applyClipboardTextSearch() {
        guard settings.clipboardEnabled, settings.clipboardTextSearchEnabled else {
            clipboardStore.onItemsChanged = nil
            clipboardStore.onSearchResultsChanged = nil
            clipboardStore.setTextSearchEnabled(false)
            clipboardTextIndexer?.stop()
            return
        }
        guard clipboardStore.setTextSearchEnabled(true) else {
            showMessage(
                String(localized: "Couldn't enable text recognition for clipboard history."),
                tone: .danger)
            return
        }
        clipboardStore.setTextSearchActive(palette.isVisible)
        // Kept across a disable: the indexer reschedules itself once a cancelled run winds down.
        let indexer =
            clipboardTextIndexer
            ?? ClipboardTextIndexer(store: clipboardStore, canRun: { ClipboardTextIndexer.isSystemIdle })
        clipboardTextIndexer = indexer
        clipboardStore.onItemsChanged = { [weak indexer] in indexer?.schedule() }
        clipboardStore.onSearchResultsChanged = { [weak self] query, previous, current in
            self?.clipboardCoordinator.followSearchResults(query: query, previous: previous, current: current)
        }
        indexer.start()
    }

    func relaunch() {
        guard !relaunchRequested else { return }
        relaunchRequested = true
        // AppKit's termination loop must start outside a Swift task or dispatch callback.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }

    func prepareForTermination() {
        backupScheduler.stop()
        for observer in sleepWakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        sleepWakeObservers.removeAll()
        if didCreateMeetingNotetaker {
            meetingNotetaker.prepareForTerminationSync()
        }
        if didCreateDictationCoordinator {
            dictationCoordinator.prepareForTermination()
        } else if didCreateDictationModels {
            dictationModels.prepareForTermination()
        }
        learningStore.flush()
        DictationLlamaServerManager.shared.stop()
        fileIndexer.prepareForTermination()
        settingsFile?.flush()
        clipboardTextIndexer?.stop()
        clipboardCoordinator.stop()
        // HID remaps first: they outlive the process.
        usageCounter.stop()
        autofillCoordinator.stop()
        eyeBreakCoordinator.stop()
        hyperKey.prepareForTermination()
        dictationKey.prepareForTermination()
        windowLayoutCoordinator.prepareForTermination()
        roomCoordinator.prepareForTermination()
        inputSourceSwitcher.endSession()
        textInjector.prepareForTermination()
        snippetListener.stop()
        if didCreateCompletionCoordinator {
            completionCoordinator.stop()
        }
        snippetsStore.stop()
        CleanKeyboardService.shared.stopCleaning()
        DisplayTweaksService.shared.restoreGamma()
        displayOptionsObserver = nil
        chatRouteObservation?.stop()
        observationStops.forEach { $0() }
        observationStops.removeAll()
        memoryPressureMonitor = nil
        aiChats.reset()
        chatGPTSubscription.stop()
        mcpOAuth.stop()
        mcp.stop()
        browserLinkBridge?.stop()
        browserLinkBridge = nil
        extensions.prepareForTermination()
        extensionWidgetManager.shutdown()
        isLauncherObservingNowPlaying = false
        nowPlayingService.stopObserving()
        StatsMonitor.shared.stop()
        StatsMenuBarManager.shared.removeAll()
        installedAI.stop()
        updateCoordinator.installStagedUpdate()
        if relaunchRequested { RelaunchRunner.relaunchAfterExit(Bundle.main.bundleURL) }
    }

    private func observeSleepAndWake() {
        guard sleepWakeObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.didCreateDictationModels {
                    self.dictationModels.handleWillSleep()
                }
                if self.didCreateMeetingNotetaker {
                    self.meetingNotetaker.handleWillSleep()
                }
                DictationLlamaServerManager.shared.handleWillSleep()
            }
        }
        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backupScheduler.runIfDue()
                if self.didCreateDictationModels { self.dictationModels.handleDidWake() }
            }
        }
        sleepWakeObservers = [sleepObserver, wakeObserver]
    }

    /// Only the tool whose own path or variables changed is checked again; the rest keep running.
    func applyInstalledLaunches() {
        let revisions = aiSettings.launchRevisions
        let enabled =
            settings.aiEnabled || settings.quickActionsEnabled
            ? aiSettings.enabledInstalledProviders : []
        for kind in InstalledAIKind.allCases where appliedLaunchRevisions[kind] != revisions[kind] {
            guard enabled.contains(kind) else { continue }
            if kind == .codex {
                chatGPTSubscription.stop()
                chatGPTSubscription.refresh()
            } else {
                installedAI.refresh(kind: kind)
            }
        }
        appliedLaunchRevisions = revisions
    }

    @discardableResult
    func applyInstalledAILifecycle() -> Task<Void, Never> {
        let enabledKinds =
            settings.aiEnabled || settings.quickActionsEnabled
            ? aiSettings.enabledInstalledProviders : []
        var tasks: [Task<Void, Never>] = []
        if enabledKinds.contains(.codex) {
            tasks.append(
                chatGPTSubscription.phase == .idle
                    ? chatGPTSubscription.refresh()
                    : chatGPTSubscription.currentRefreshTask())
        } else {
            chatGPTSubscription.stop()
        }
        tasks.append(installedAI.ensure(enabledKinds: enabledKinds))
        return Task { for task in tasks { await task.value } }
    }

    /// Permissive guardrails: the text transformed is the reader's own, which `.default` refuses.
    func quickActionProvider(for action: QuickAction) throws -> any AIProvider {
        quickActionSettings.repairModel(
            against: aiSettings.connections, fallback: aiSettings.defaultModel)
        guard let selection = quickActionSettings.model(for: action) ?? aiSettings.defaultModel
        else {
            throw AIProviderError.unavailable(
                String(localized: "Choose a model in Settings \u{2192} Quick Actions."))
        }
        return try AIProviderFactory.make(
            selection: selection, settings: aiSettings, subscription: chatGPTSubscription,
            installedAI: installedAI,
            guardrails: .permissiveContentTransformations)
    }
}
