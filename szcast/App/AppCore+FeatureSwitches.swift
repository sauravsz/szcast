import AppKit
import os

extension AppCore {
    // MARK: - Feature switches

    func observeFeatureSwitches() {
        track(
            { _ = $0.automaticallyCheckForUpdates },
            reproject: { $0.updateCoordinator.applyAutomaticChecking() })
        track(
            {
                _ = $0.windowManagementEnabled
                _ = $0.windowManagementShowInLauncher
            },
            reproject: {
                $0.applyWindowCommandsPresence()
                $0.customWindowSizeCoordinator.applyCustomWindowSizesPresence()
            })
        track(
            {
                _ = $0.windowManagementEnabled
                _ = $0.windowLayoutsShowInLauncher
            }, reproject: { $0.windowLayoutCoordinator.applyWindowLayoutsPresence() })
        track(
            {
                _ = $0.windowManagementEnabled
                _ = $0.windowRoomsShowInLauncher
            }, reproject: { $0.roomCoordinator.applyEnabled() })
        track(
            {
                _ = $0.customCommandsEnabled
                _ = $0.customCommandsShowInLauncher
            }, reproject: { $0.customCommandCoordinator.applyCustomCommandsPresence() })
        track(
            {
                _ = $0.quicklinksEnabled
                _ = $0.quicklinksShowInLauncher
            }, reproject: { $0.quicklinkCoordinator.applyQuicklinksPresence() })
        track(
            { _ = $0.appleShortcutsEnabled },
            reproject: { $0.appleShortcutCoordinator.applyPresence() })
        track(
            { _ = $0.clipboardEnabled }, reproject: { $0.clipboardCoordinator.applyEnabled() })
        track(
            { _ = $0.clipboardTextSearchEnabled }, reproject: { $0.applyClipboardTextSearch() })
        track({ _ = $0.fileSearchEnabled }, reproject: { $0.fileSearchCoordinator.applyEnabled() })
        track(
            { _ = $0.fileSearchShowInLauncher },
            reproject: { $0.fileSearchCoordinator.applyLauncherFiles() })
        // Two features, one switch: each coordinator gates only its own command and mode.
        track(
            { _ = $0.navigationEnabled },
            reproject: {
                $0.windowSwitchCoordinator.applyEnabled()
                $0.menuSearchCoordinator.applyEnabled()
            })
        track({ _ = $0.notesEnabled }, reproject: { $0.notesCoordinator.applyEnabled() })
        track(
            { _ = $0.notesShowsInMenuBar }, reproject: { $0.notesCoordinator.applyMenuBarItem() })
        track({ _ = $0.aiEnabled }, reproject: { $0.aiChatCoordinator.applyEnabled() })
        track(
            { _ = $0.appThemePreset },
            reproject: {
                if $0.settings.appThemePreset == .funUs {
                    $0.aiSettings.chatFontFamily = BundledFontDefaults.family
                }
                $0.applyAppearance()
            })
        track(
            { _ = $0.dictationIdleRelease },
            reproject: {
                if $0.didCreateDictationModels {
                    $0.dictationModels.setIdleRelease($0.settings.dictationIdleRelease)
                }
            })
        track(
            { _ = $0.dictationS1IdleRelease },
            reproject: {
                DictationLlamaServerManager.shared.setIdleRelease($0.settings.dictationS1IdleRelease)
            })
        track(
            {
                _ = $0.dictationEnabled
                _ = $0.dictationMode
            },
            reproject: {
                $0.hotKeys.dictationHoldToTalk = $0.settings.dictationMode == .pushToTalk
                $0.hotKeys.dictationEnabled = $0.settings.dictationEnabled
                if $0.settings.dictationEnabled {
                    $0.dictationCoordinator.prewarm()
                } else {
                    DictationLlamaServerManager.shared.stop()
                    if $0.didCreateDictationModels {
                        let models = $0.dictationModels
                        Task { await models.release() }
                    }
                }
            })
        track(
            {
                _ = $0.dictationEnabled
                _ = $0.dictationMacWordRepoEnabled
                _ = $0.dictationShareVocabulary
                _ = $0.dictationScreenContextEnabled
                _ = $0.dictationScreenOCREnabled
                _ = $0.dictationInstantInsertion
            },
            reproject: { $0.applyDictationWordRepoSettings() })
        track(
            {
                _ = $0.dictationWordRepoAutoScan
                _ = $0.dictationWordRepoFolders
                _ = $0.dictationWordRepoMarkdownEnabled
                _ = $0.dictationWordRepoIncludeObsidianVaults
                _ = $0.dictationWordRepoMarkdownFolders
                _ = $0.dictationWordRepoDirectObsidianVaultPath
            },
            reproject: {
                if $0.didCreateDictationCoordinator {
                    $0.dictationCoordinator.wordRepository.withdrawWorkspace()
                }
            })
        track(
            {
                _ = $0.notetakerEnabled
                _ = $0.notetakerDetectCalls
            },
            reproject: {
                if $0.settings.notetakerEnabled || $0.didCreateMeetingNotetaker {
                    $0.meetingNotetaker.syncCallDetection()
                }
            })
        track(
            {
                _ = $0.aiEnabled
                _ = $0.mcpEnabled
            }, reproject: { $0.mcpCoordinator.applyEnabled() })
        track(
            { _ = $0.quickActionsEnabled },
            reproject: { $0.quickActionCoordinator.applyEnabled() })
        track({ _ = $0.calendarEnabled }, reproject: { $0.calendarCoordinator.applyEnabled() })
        track(
            {
                _ = $0.calendarShowInLauncher
                _ = $0.calendarLauncherLimit
            }, reproject: { $0.calendarCoordinator.publishEntries() })
        track(
            { _ = $0.calendarSpan },
            reproject: { $0.calendarCoordinator.applySpan() })
        track(
            {
                _ = $0.autoJoinMeetings
                _ = $0.menuBarEvents
                _ = $0.calendarMenuBarDisplay
                _ = $0.menuBarLinkedEventsOnly
                _ = $0.hideCurrentEvent
            }, reproject: { $0.calendarCoordinator.applyClock() })
        track(
            {
                _ = $0.fileSearchScopes
                _ = $0.fileSearchIncludesHiddenFiles
                _ = $0.fileSearchIgnorePatterns
                _ = $0.fileSearchRemovedDefaultPatterns
            }, reproject: {
                $0.fileSearchCoordinator.applyPolicy()
                $0.syncLearningConfiguration()
            })
        track(
            {
                _ = $0.adaptiveLearningEnabled
                _ = $0.adaptiveLearningUsesContext
                _ = $0.adaptiveLearningExcludedApps
                _ = $0.adaptiveLearningExcludedPaths
            }, reproject: { $0.syncLearningConfiguration() })
        track({ _ = $0.snippetsEnabled }, reproject: { $0.snippetCoordinator.applySnippetsEnabled() })
        track(
            {
                _ = $0.contextualCompletionEnabled
                _ = $0.contextualCompletionTrigger
            },
            reproject: {
                if $0.settings.contextualCompletionEnabled || $0.didCreateCompletionCoordinator {
                    $0.completionCoordinator.applySettings()
                }
            })
        // Not a feature switch, but the same re-projection: a combo has the chord's ⇧ bit baked in.
        track({ _ = $0.hyperKeyIncludesShift }, reproject: { $0.applyHyperChord() })
        track(
            { _ = $0.snippetsShowInLauncher },
            reproject: { $0.snippetCoordinator.applySnippetsLauncherPresence() })
        track({ _ = $0.appearance }, reproject: { $0.applyAppearance() })
        track({ _ = $0.iconStyle }, reproject: { $0.applyIconStyle() })
        track({ _ = $0.animationsEnabled }, reproject: { $0.applyMotion() })
        track({ _ = $0.language }, reproject: { $0.offerLanguageRelaunch() })
        track({ _ = $0.interfaceSize }, reproject: { $0.windowController.applyInterfaceSize() })
        // Settings panes did these on change; settings.json can change them with no pane open.
        track(
            { _ = $0.clipboardRetention },
            reproject: { $0.clipboardCoordinator.applyRetention($0.settings.clipboardRetention) })
        track(aiSettings, { _ = $0.retention }, reproject: { $0.aiChatCoordinator.applyRetention() })
        track(aiSettings, { _ = $0.launchRevisions }, reproject: { $0.applyInstalledLaunches() })
        track(
            { _ = $0.extensionsShowInLauncher },
            reproject: { $0.extensionCoordinator.applyExtensionsLauncherPresence() })
        observeValue(
            { [weak self] in self?.settings.dictationLocalTextModel },
            onChange: { _ in DictationLlamaServerManager.shared.stop() })
        observeValue(
            { [weak self] in self?.settings.extensionsEnabled },
            onChange: { [weak self] _ in self?.extensionCoordinator.applyEnabled() })
        observeValue(
            { [weak self] () -> String? in
                guard let self, self.palette.isVisible, self.palette.mode == .launcher else { return nil }
                return self.palette.query
            },
            onChange: { query in
                let active = query ?? ""
                let weather = WeatherService.shared.resolveWeather(query: active)
                let travel = weather == nil ? TravelTimeService.shared.resolveTravel(query: active) : nil
                if weather != nil { _ = TravelTimeService.shared.resolveTravel(query: "") }
                if weather == nil && travel == nil {
                    _ = FlightTrackerService.shared.resolveFlight(query: active)
                } else {
                    _ = FlightTrackerService.shared.resolveFlight(query: "")
                }
            })
        observeValue(
            { [weak self] in self?.settings.displayTweaksEnabled },
            onChange: { [weak self] enabled in
                guard let self, let enabled else { return }
                if enabled {
                    DisplayTweaksService.shared.applyGammaSet(
                        self.settings.displayTweaksGammaSet,
                        displayID: self.settings.displayTweaksDisplayID
                    )
                } else {
                    DisplayTweaksService.shared.restoreGamma()
                }
            })
        track(
            {
                _ = $0.totpEnabled
                _ = $0.keeszEnabled
                _ = $0.bitwardenEnabled
                _ = $0.duckDuckGoEmailEnabled
                _ = $0.systemsReaderEnabled
                _ = $0.cleanKeyboardEnabled
            },
            reproject: { $0.applyExtendedCommandVisibility() })
        track(
            { _ = $0.weatherUseFahrenheit },
            reproject: { WeatherService.shared.useFahrenheit = $0.settings.weatherUseFahrenheit })
        track(
            { _ = $0.flightTrackerEnabled },
            reproject: {
                FlightTrackerService.shared.isEnabled = $0.settings.flightTrackerEnabled
                $0.rootWidgetStore.syncCommandVisibility()
            })
        track(
            {
                _ = $0.widgetsEnabled
                _ = $0.rootWidgetSlotsJSON
            },
            reproject: {
                $0.rootWidgetStore.reloadFromSettings()
                $0.extensionWidgetManager.reconcile(slots: $0.rootWidgetStore.visibleSlots())
            })
        track(
            {
                _ = $0.calendarEnabled
                _ = $0.aiEnabled
                _ = $0.notesEnabled
                _ = $0.extensionsEnabled
            },
            reproject: {
                $0.rootWidgetStore.syncCommandVisibility()
                $0.extensionWidgetManager.reconcile(slots: $0.rootWidgetStore.visibleSlots())
            })
        track(
            rootWidgetStore,
            { _ = $0.focusFilterHiddenOverride },
            reproject: {
                $0.extensionWidgetManager.reconcile(slots: $0.rootWidgetStore.visibleSlots())
            })
        track(
            extensions,
            { _ = $0.installed },
            reproject: {
                $0.rootWidgetStore.syncCommandVisibility()
                $0.extensionWidgetManager.reconcile(slots: $0.rootWidgetStore.visibleSlots())
            })
        track({ _ = $0.snippetsFolder }, reproject: { $0.applySnippetsFolder() })
        track({ _ = $0.notesFolder }, reproject: { $0.applyNotesFolder() })
        track(
            {
                _ = $0.statsEnabled
                _ = $0.statsRefreshInterval
                _ = $0.statsCPUEnabled
                _ = $0.statsRAMEnabled
                _ = $0.statsDiskEnabled
                _ = $0.statsBatteryEnabled
                _ = $0.statsNetworkEnabled
                _ = $0.statsCPUMenuBar
                _ = $0.statsRAMMenuBar
                _ = $0.statsDiskMenuBar
                _ = $0.statsBatteryMenuBar
                _ = $0.statsNetworkMenuBar
                _ = $0.statsMenuBarSpacing
            },
            reproject: { $0.applyStatsSettings() }
        )
        trackChatRoute()
    }

    private func applyDictationWordRepoSettings() {
        let repoEnabled = settings.dictationMacWordRepoEnabled
        if didCreateDictationCoordinator || settings.dictationEnabled {
            dictationCoordinator.wordRepository.isEnabled = repoEnabled
            dictationCoordinator.syncContextConsent()
            if !settings.dictationEnabled { dictationCoordinator.wordRepository.invalidatePendingWork() }
        }
        if settings.dictationEnabled,
           repoEnabled,
           let provider = dictationCoordinator.macVocabularySourceProvider {
            dictationCoordinator.wordRepository.refreshIfNeeded(
                minimumInterval: 300,
                sourceProvider: provider
            )
        }
    }

    private func observeValue<Value: Equatable>(
        _ read: @escaping @MainActor () -> Value,
        onChange: @escaping @MainActor (Value) -> Void
    ) {
        let subscription = ObservationSubscription(read: read, onChange: onChange)
        subscription.start()
        observationStops.append { [weak subscription] in subscription?.stop() }
    }

    private func applyStatsSettings() {
        appIndex.setCommandsVisible([.systemStats], settings.statsEnabled)
        if settings.statsEnabled {
            StatsMonitor.shared.start(interval: settings.statsRefreshInterval)
            StatsMenuBarManager.shared.syncWithSettings()
        } else {
            StatsMonitor.shared.stop()
            StatsMenuBarManager.shared.removeAll()
        }
    }

    /// `.system` resolves to `nil`, so AppKit follows macOS with nothing polling.
    func applyAppearance() {
        NSApp.appearance = settings.appearance.nsAppearance
        windowController.applyAppearance()
        for case let panel as any ThemeAppearancePanel in NSApp.windows {
            panel.applyThemeAppearance(settings.appThemePreset)
        }
        IconCache.setDarkSurface(
            ThemeAppearancePolicy.isDarkSurface(
                preset: settings.appThemePreset,
                appEffectiveIsDark: NSApp.effectiveAppearance.isDark))
    }

    func applyIconStyle() {
        IconCache.style.tilesFollowSystem = settings.iconStyle == .system
    }

    /// A built panel keeps the behaviour it was made with, so the live ones are re-pointed.
    func applyMotion() {
        Motion.isEnabled = settings.animationsEnabled
        for case let panel as any AnimatedPanel in NSApp.windows {
            panel.followMotion()
        }
    }

    private var isLanguagePending: Bool { settings.language.rawValue != launchLocalization }

    private func offerLanguageRelaunch() {
        guard isLanguagePending else { return }
        Task {
            guard
                await confirm(
                    title: String(localized: "Relaunch szcast?"),
                    message: String(localized: "The new language applies after szcast relaunches."),
                    symbol: "globe", confirmTitle: String(localized: "Relaunch"), tone: .neutral,
                    confirmRole: .standard, dismissTitle: String(localized: "Later")),
                isLanguagePending
            else { return }
            relaunch()
        }
    }

    /// IconCache is told here, not from `applyAppearance()`, which never fires under `.system`.
    func observeEffectiveAppearance() {
        // Synchronous on main, so no row can cache a tile under the outgoing appearance's key.
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial]) { [weak self] app, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                IconCache.setDarkSurface(
                    ThemeAppearancePolicy.isDarkSurface(
                        preset: self.settings.appThemePreset,
                        appEffectiveIsDark: app.effectiveAppearance.isDark))
            }
        }
    }

    /// Single shared display-options observer; additional accessibility reactions belong here.
    func observeDisplayOptions() {
        let token = AccessibilitySurface.observeDisplayOptions { [weak self] in
            Motion.refreshDisplayOptions()
            self?.applyMotion()
        }
        displayOptionsObserver = NotificationToken(token, center: NSWorkspace.shared.notificationCenter)
    }

    private func track(
        _ reads: @escaping @Sendable @MainActor (AppSettings) -> Void,
        reproject: @escaping @Sendable @MainActor (AppCore) -> Void
    ) {
        track(settings, reads, reproject: reproject)
    }

    /// Fires synchronously on main before the write lands, so the task re-arms and re-reads.
    private func track<Store: AnyObject & Sendable>(
        _ store: Store,
        _ reads: @escaping @Sendable @MainActor (Store) -> Void,
        reproject: @escaping @Sendable @MainActor (AppCore) -> Void
    ) {
        withObservationTracking {
            reads(store)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.track(store, reads, reproject: reproject)
                reproject(self)
            }
        }
    }

    /// A chat route that runs its own MCP client decides which servers szcast runs itself.
    private func trackChatRoute() {
        chatRouteObservation?.stop()
        let observer = ChatRouteObservation(
            evaluate: { [weak self] in
                self?.aiChatCoordinator.everyChatRunsItsOwnTools ?? false
            },
            onChangeApply: { [weak self] _ in
                self?.mcpCoordinator.applyEnabled()
            }
        )
        chatRouteObservation = observer
        observer.start()
    }

    /// Without a Hyper key the chord means nothing, so a literal ⌃⌥⌘ combo is left as recorded.
    private func applyHyperChord() {
        guard settings.hyperKey != .none else { return }
        hotKeys.retargetHyperBindings(includesShift: settings.hyperKeyIncludesShift)
    }

    private func applySnippetsFolder() {
        let repository = Self.snippetsRepository(for: settings)
        Task { await snippetsStore.relocate(to: repository) }
    }

    private func applyNotesFolder() {
        let repository = Self.notesRepository(for: settings)
        Task {
            await notesStore.relocate(to: repository)
            notesCoordinator.notesDirectoryDidChange()
        }
    }

    static func snippetsRepository(for settings: AppSettings) -> SnippetRepository {
        SnippetRepository(
            snippetsDirectory: AppPaths.contentFolder(settings.snippetsFolder, named: "Snippets"))
    }

    static func notesRepository(for settings: AppSettings) -> NotesRepository {
        NotesRepository(notesDirectory: AppPaths.contentFolder(settings.notesFolder, named: "Notes"))
    }

    func applyWindowCommandsPresence() {
        let visible = settings.windowManagementEnabled && settings.windowManagementShowInLauncher
        appIndex.setWindowCommandsVisible(visible)
    }

    func isAutofillProviderEnabled(_ provider: AutofillProvider) -> Bool {
        switch provider {
        case .bitwarden: settings.bitwardenEnabled
        case .keesz: settings.keeszEnabled
        }
    }

    func applyExtendedCommandVisibility() {
        appIndex.setCommandsVisible([.totp], settings.totpEnabled)
        appIndex.setCommandsVisible([.keesz], settings.keeszEnabled)
        appIndex.setCommandsVisible([.bitwarden], settings.bitwardenEnabled)
        appIndex.setCommandsVisible([.autofillLogin], settings.keeszEnabled || settings.bitwardenEnabled)
        appIndex.setCommandsVisible([.generateDuckAddress], settings.duckDuckGoEmailEnabled)
        appIndex.setCommandsVisible(
            [
                .saveToSystemsReader,
                .saveBrowserTabToSystemsReader,
                .saveClipboardToSystemsReader,
                .saveSelectionToSystemsReader
            ],
            settings.systemsReaderEnabled
        )
        appIndex.setCommandsVisible([.cleanKeyboard], settings.cleanKeyboardEnabled)
        appIndex.setCommandsVisible([.systemStats], settings.statsEnabled)
    }

    func applyExtendedFeaturesPresence() {
        applyExtendedCommandVisibility()
        calendarCoordinator.applyEnabled()
        appleShortcutCoordinator.refresh()
    }
}
