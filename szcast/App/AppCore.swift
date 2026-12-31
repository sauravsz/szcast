import AppKit
import Darwin
import os
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

/// Single owner of every long-lived manager. Wired up once from the app delegate.
@MainActor
@Observable
final class AppCore {
    static let shared = AppCore()

    let launcherRanking: LauncherRankingStore
    let learningStore = BehaviorLearningStore()
    @ObservationIgnored let latestContextBundleID = OSAllocatedUnfairLock<String?>(initialState: nil)
    let appIndex: AppIndex
    let customCommands = CustomCommandStore()
    @ObservationIgnored private(set) lazy var backupScheduler = BackupScheduler(core: self)
    let quicklinks = QuicklinkStore()
    let windowLayouts = WindowLayoutStore()
    let customWindowSizes = CustomWindowSizeStore()
    let rooms = RoomStore()
    let roomMinimums = RoomMinimumSizeStore()
    let roomParking = RoomParkingLedger(
        fileURL: AppPaths.applicationSupport().appendingPathComponent("room-parking.json"))
    let roomSession = RoomSession()
    let clipboardStore = ClipboardStore()
    @ObservationIgnored var clipboardTextIndexer: ClipboardTextIndexer?
    let clipboardManager: ClipboardManager
    let snippetsStore: SnippetsStore
    let snippetListener = SnippetKeywordListener(
        syntheticEventTag: Paster.szcastEventTag)
    let textInjector: TextInjector
    let hotKeys = HotKeyManager()
    let dictationAudioDucker = DictationAudioDucker()
    @ObservationIgnored var didCreateDictationModels = false
    @ObservationIgnored private(set) lazy var dictationModels: DictationModelStore = {
        didCreateDictationModels = true
        return DictationModelStore(
            idleRelease: settings.dictationIdleRelease,
            tokenProvider: { try? KeychainSecretStore.huggingFaceToken.secret(for: "default") }
        )
    }()
    @ObservationIgnored var sleepWakeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private(set) lazy var hyperKey = HyperKeyManager(
        settings: settings, hotKeys: hotKeys)
    @ObservationIgnored lazy var dictationKey = DictationKeyManager(hotKeys: hotKeys)
    let windowMover = WindowMover()
    let spaceSwitcher = SpaceSwitcher()
    let inputSourceSwitcher = InputSourceSwitcher()
    let settings: AppSettings
    /// Mirrors settings into settings.json; nil while the Backup pane's switch is off.
    @ObservationIgnored var settingsFile: SettingsFileRepository?
    /// The file's launcher items, kept to apply a waiting record once its app is installed.
    @ObservationIgnored var launcherSettingsFile: LauncherSettingsFile?
    @ObservationIgnored var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored var displayOptionsObserver: NotificationToken?
    /// Observes chat routing inputs so `mcpCoordinator` updates only when the verdict changes.
    @ObservationIgnored var chatRouteObservation: ChatRouteObservation?
    @ObservationIgnored let iconStyle = IconStyleMonitor()
    let favorites = FavoritesStore()
    let visibility = VisibilityStore()
    let aliases = AliasStore()
    let fallbacks = FallbackStore()
    let calcHistory = CalculatorHistoryStore()
    let currencyRates = CurrencyRateStore()
    let regionNumberFormat = RegionNumberFormatMonitor()
    let calendarStore = CalendarStore()
    let meetingClock = MeetingClock()
    let updateChecker = UpdateCheckStore()
    let emojiIndex = EmojiIndex()
    let frequentEmoji = FrequentEmojiStore()
    let pinnedEmoji = PinnedEmojiStore()
    let runningApps = RunningAppsMonitor()
    let palette = PaletteState()
    let fileIndexer = FileIndexer()
    @ObservationIgnored private(set) lazy var fileSearch = FileSearchSession(index: fileIndexer.index)
    let dictionary = DictionarySession()
    let menuSearch = MenuSearchSession()
    let windowSwitch = WindowSwitchSession()
    let activationPolicy = ActivationPolicy()
    let uninstall = UninstallSession()
    let notesStore: NotesStore
    let extensions: ExtensionManager
    let nowPlayingService = NowPlayingService()
    let rootWidgetStore: RootWidgetStore
    let extensionWidgetManager: ExtensionWidgetManager
    let chatHistory: ChatHistoryStore
    let aiChats: AIChatSurfacesState
    let aiSettings = AISettingsStore(
        environmentStore: .keychain,
        isAppleIntelligenceAvailable: { AppleIntelligenceProvider.status().isAvailable })
    let mcpSettings = MCPSettingsStore()
    let mcpOAuth = MCPOAuthManager()
    @ObservationIgnored private(set) lazy var mcp = MCPServerManager(oauth: mcpOAuth)
    let quickActionSettings = QuickActionSettingsStore()
    let customQuickActions = CustomQuickActionStore()
    let chatPresets = ChatPresetStore()
    let chatPrompts = ChatPromptStore()
    let chatGPTSubscription = ChatGPTSubscriptionManager()
    let installedAI = InstalledAIManager()
    @ObservationIgnored var appliedLaunchRevisions: [InstalledAIKind: Int] = [:]

    /// Set when a layout editor should open with Settings; the pane consumes it.
    var pendingWindowLayoutEdit: WindowLayoutEditRequest?
    var pendingExtensionStoreInstall: ExtensionDeepLink.StoreInstall?
    var pendingManageWidgets = false
    var pendingConfigureWidgetID: String?

    @ObservationIgnored private(set) lazy var snippetCoordinator = SnippetCoordinator(
        store: snippetsStore, listener: snippetListener, injector: textInjector,
        clipboardStore: clipboardStore, appIndex: appIndex, settings: settings,
        windowController: windowController, paletteCoordinator: paletteCoordinator,
        palette: palette,
        showMessage: { [unowned self] in self.showMessage($0, tone: $1) }, core: self)
    @ObservationIgnored var didCreateCompletionCoordinator = false
    @ObservationIgnored private(set) lazy var completionCoordinator: CompletionCoordinator = {
        didCreateCompletionCoordinator = true
        return CompletionCoordinator(
            settings: settings,
            injector: textInjector,
            learningStore: learningStore,
            snippetsStore: snippetsStore,
            pasteboard: NSPasteboard.general,
            showMessage: { [unowned self] in self.showMessage($0, tone: $1) })
    }()
    @ObservationIgnored var didCreateDictationCoordinator = false
    @ObservationIgnored private(set) lazy var dictationCoordinator: DictationCoordinator = {
        didCreateDictationCoordinator = true
        let coordinator = DictationCoordinator(
            settings: settings, hotKeys: hotKeys, models: dictationModels, injector: textInjector,
            audioDucker: dictationAudioDucker,
            confirmEnable: { [unowned self] in
                await self.confirm(
                    title: String(localized: "Enable Dictation?"),
                    message: String(
                        localized: """
                            szcast needs microphone access for dictation and Accessibility to paste into \
                            other apps. Audio is processed on this Mac.
                            """),
                    symbol: "waveform", confirmTitle: String(localized: "Continue"), tone: .neutral,
                    confirmRole: .standard)
            },
            showMessage: { [unowned self] in self.showMessage($0, tone: $1) })
        coordinator.aiTextCompletion = { [weak self] systemPrompt, userPrompt in
            guard let self else { throw AIProviderError.unavailable("Unavailable") }
            return try await self.runDefaultAITextCompletion(
                systemPrompt: systemPrompt, userPrompt: userPrompt)
        }
        coordinator.byokGroqAPIKey = { [weak self] in
            self?.aiSettings.firstEnabledBYOKGroqKey()
        }
        coordinator.ollamaConnectionConfig = { [weak self] in
            guard let conn = self?.aiSettings.connections.first(where: { $0.provider == .ollama }) else {
                return nil
            }
            return (baseURL: conn.baseURL, defaultModel: conn.models.first)
        }
        return coordinator
    }()

    /// Resolves the active Groq key from either Dictation Settings or an enabled BYOK Groq connection.
    var effectiveGroqAPIKey: String {
        let direct = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        return aiSettings.firstEnabledBYOKGroqKey() ?? ""
    }

    private func runDefaultAITextCompletion(systemPrompt: String, userPrompt: String) async throws -> String {
        let selection: AIModelSelection?
        if let cleanup = aiSettings.cleanupModel {
            selection = cleanup
        } else {
            aiSettings.resolveDefaultModel()
            selection = aiSettings.defaultModel
        }
        guard let selection else {
            throw AIProviderError.unavailable(String(localized: "No default text model configured."))
        }
        let wordCount = userPrompt.split(whereSeparator: \.isWhitespace).count
        let maxTokens = max(1_024, min(4_096, wordCount * 4 + 512))
        return try await runSingleTurnTextCompletion(
            selection: selection,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxOutputTokens: maxTokens,
            temperature: 0,
            timeoutInterval: 15,
            explicitMaxOutputTokens: maxTokens,
            prefersLowLatencyReasoning: true
        )
    }

    private func runSingleTurnTextCompletion(
        selection: AIModelSelection,
        systemPrompt: String,
        userPrompt: String,
        maxOutputTokens: Int = AIRequest.defaultMaxOutputTokens,
        temperature: Double? = nil,
        timeoutInterval: TimeInterval? = nil,
        explicitMaxOutputTokens: Int? = nil,
        prefersLowLatencyReasoning: Bool = false
    ) async throws -> String {
        let provider = try AIProviderFactory.make(
            selection: selection,
            settings: aiSettings,
            subscription: chatGPTSubscription,
            installedAI: installedAI,
            guardrails: .permissiveContentTransformations
        )
        return try await Self.collectText(
            from: provider,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxOutputTokens: maxOutputTokens,
            temperature: temperature,
            timeoutInterval: timeoutInterval,
            explicitMaxOutputTokens: explicitMaxOutputTokens,
            prefersLowLatencyReasoning: prefersLowLatencyReasoning
        )
    }

    nonisolated static func collectText(
        from provider: any AIProvider,
        systemPrompt: String,
        userPrompt: String,
        maxOutputTokens: Int,
        temperature: Double? = nil,
        timeoutInterval: TimeInterval? = nil,
        explicitMaxOutputTokens: Int? = nil,
        prefersLowLatencyReasoning: Bool = false
    ) async throws -> String {
        let req = AIRequest(
            instructions: systemPrompt,
            messages: [AIMessage(role: .user, text: userPrompt)],
            maxOutputTokens: maxOutputTokens,
            temperature: temperature,
            timeoutInterval: timeoutInterval,
            explicitMaxOutputTokens: explicitMaxOutputTokens,
            prefersLowLatencyReasoning: prefersLowLatencyReasoning
        )
        var text = ""
        for try await event in provider.stream(req) {
            if case .text(let chunk) = event { text += chunk }
        }
        return text
    }

    private static func emojiModelCacheKey(for selection: AIModelSelection) -> String {
        switch selection {
        case .appleIntelligence: return "appleIntelligence"
        case .localText(let model): return "localText:\(model)"
        case .codex(let model, let effort): return "codex:\(model):\(effort ?? "")"
        case .claude(let model, let effort): return "claude:\(model):\(effort ?? "")"
        case .grok(let model, let effort): return "grok:\(model):\(effort ?? "")"
        case .openCode(let model, let effort): return "openCode:\(model):\(effort ?? "")"
        case .cursor(let model, let effort): return "cursor:\(model):\(effort ?? "")"
        case .api(let connection, let model, let effort):
            return "api:\(connection.uuidString):\(model):\(effort ?? "")"
        }
    }

    private func makeEmojiAISearchService() -> EmojiAISearchService {
        EmojiAISearchService(
            index: emojiIndex,
            activeModelKeyProvider: { [weak self] in
                guard let self, self.settings.aiEnabled, let selection = self.aiSettings.defaultModel else {
                    return nil
                }
                return Self.emojiModelCacheKey(for: selection)
            },
            routeProvider: { [weak self] in
                guard let self, self.settings.aiEnabled else { return nil }
                self.aiSettings.resolveDefaultModel()
                guard let selection = self.aiSettings.defaultModel else { return nil }
                let modelKey = Self.emojiModelCacheKey(for: selection)
                let displayName = self.aiChatCoordinator.modelTitle(
                    of: selection,
                    among: self.aiChatCoordinator.modelOptions
                )
                do {
                    let provider = try AIProviderFactory.make(
                        selection: selection,
                        settings: self.aiSettings,
                        subscription: self.chatGPTSubscription,
                        installedAI: self.installedAI,
                        guardrails: .permissiveContentTransformations
                    )
                    return EmojiAISearchService.Route(
                        modelKey: modelKey,
                        displayName: displayName,
                        run: { systemPrompt, userPrompt in
                            try await Self.collectText(
                                from: provider,
                                systemPrompt: systemPrompt,
                                userPrompt: userPrompt,
                                maxOutputTokens: 1_024
                            )
                        }
                    )
                } catch {
                    return EmojiAISearchService.Route(
                        modelKey: modelKey,
                        displayName: displayName,
                        run: { _, _ in throw error }
                    )
                }
            }
        )
    }
    @ObservationIgnored var didCreateMeetingNotetaker = false
    @ObservationIgnored private(set) lazy var meetingNotetaker: MeetingNotetakerCoordinator = {
        didCreateMeetingNotetaker = true
        return MeetingNotetakerCoordinator(
            settings: settings,
            aiSettings: aiSettings,
            chatGPTSubscription: chatGPTSubscription,
            installedAI: installedAI,
            models: dictationModels,
            store: dictationCoordinator.historyStore.store,
            dictionaryStore: dictationCoordinator.dictionaryStore,
            showMessage: { [unowned self] in self.showMessage($0, tone: $1) })
    }()
    @ObservationIgnored private(set) lazy var transcriptStudio = TranscriptStudioCoordinator(
        store: dictationCoordinator.historyStore.store,
        models: dictationModels,
        settings: settings,
        aiSettings: aiSettings,
        chatGPTSubscription: chatGPTSubscription,
        installedAI: installedAI,
        dictionaryStore: dictationCoordinator.dictionaryStore,
        meetingNotetaker: meetingNotetaker,
        openNotetakerSettings: { [unowned self] in
            self.settingsCoordinator.showSettings(tab: .dictation)
        },
        showMessage: { [unowned self] in self.showMessage($0, tone: $1) })
    @ObservationIgnored private(set) lazy var quicklinkCoordinator = QuicklinkCoordinator(
        store: quicklinks, settings: settings,
        appIndex: appIndex, injector: textInjector, hotKeys: hotKeys, favorites: favorites,
        visibility: visibility, ranking: launcherRanking, aliases: aliases,
        windowController: windowController,
        paletteCoordinator: paletteCoordinator,
        clipboardHistory: { [unowned self] in self.snippetCoordinator.clipboardHistoryForExpansion() },
        core: self)

    @ObservationIgnored private(set) lazy var paletteCoordinator = PaletteCoordinator(
        palette: palette, settings: settings, widgetStore: rootWidgetStore, appIndex: appIndex,
        fileSearch: fileSearch, menuSearch: menuSearch, windowSwitch: windowSwitch,
        windowController: windowController)
    /// Its own window and lifecycle: neither coordinator shows or closes the other's surface.
    @ObservationIgnored private(set) lazy var settingsCoordinator = SettingsCoordinator(core: self)
    @ObservationIgnored private(set) lazy var onboardingCoordinator = OnboardingCoordinator(
        core: self)
    @ObservationIgnored private(set) lazy var systemActionCoordinator = SystemActionCoordinator(
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var uninstallCoordinator = UninstallCoordinator(
        session: uninstall, palette: palette, paletteCoordinator: paletteCoordinator,
        appIndex: appIndex, runningApps: runningApps, hotKeys: hotKeys, favorites: favorites,
        visibility: visibility, ranking: launcherRanking, aliases: aliases, core: self)
    @ObservationIgnored private(set) lazy var extensionCoordinator = ExtensionCoordinator(
        extensions: extensions, palette: palette, paletteCoordinator: paletteCoordinator,
        settingsCoordinator: settingsCoordinator, settings: settings, core: self)
    @ObservationIgnored private(set) lazy var windowCommandCoordinator = WindowCommandCoordinator(
        settings: settings, paletteCoordinator: paletteCoordinator, windowMover: windowMover,
        spaceSwitcher: spaceSwitcher, customSizes: customWindowSizes)
    @ObservationIgnored private(set) lazy var customWindowSizeCoordinator =
        CustomWindowSizeCoordinator(
            store: customWindowSizes, settings: settings, appIndex: appIndex, hotKeys: hotKeys,
            favorites: favorites, visibility: visibility, ranking: launcherRanking,
            aliases: aliases, core: self)
    @ObservationIgnored private(set) lazy var windowShortcutPresetCoordinator =
        WindowShortcutPresetCoordinator(hotKeys: hotKeys, core: self)
    @ObservationIgnored private(set) lazy var windowLayoutCoordinator = WindowLayoutCoordinator(
        store: windowLayouts, settings: settings, appIndex: appIndex, hotKeys: hotKeys,
        favorites: favorites, visibility: visibility, ranking: launcherRanking, aliases: aliases,
        paletteCoordinator: paletteCoordinator, settingsCoordinator: settingsCoordinator,
        core: self)
    @ObservationIgnored private(set) lazy var roomCoordinator = RoomCoordinator(
        store: rooms, minimums: roomMinimums, ledger: roomParking, session: roomSession,
        settings: settings, appIndex: appIndex, hotKeys: hotKeys, favorites: favorites,
        visibility: visibility, ranking: launcherRanking, aliases: aliases, palette: palette,
        paletteCoordinator: paletteCoordinator,
        hud: RoomHUDController(settings: settings, presenter: pillPresenter), core: self)
    @ObservationIgnored private(set) lazy var customCommandCoordinator = CustomCommandCoordinator(
        store: customCommands, settings: settings, appIndex: appIndex,
        paletteCoordinator: paletteCoordinator, settingsCoordinator: settingsCoordinator,
        hotKeys: hotKeys, favorites: favorites, visibility: visibility,
        ranking: launcherRanking, aliases: aliases, activationPolicy: activationPolicy, core: self)
    @ObservationIgnored private(set) lazy var appleShortcutCoordinator = AppleShortcutCoordinator(
        settings: settings, appIndex: appIndex, hotKeys: hotKeys, favorites: favorites,
        visibility: visibility, ranking: launcherRanking, aliases: aliases,
        paletteCoordinator: paletteCoordinator, core: self)
    /// Window state, not preferences: they ride `UserDefaults` like the active note's filename.
    private nonisolated static let noteFormattingBarKey = "notesFormattingBarExpanded"
    private nonisolated static let noteWindowFitsKey = "notesWindowFitsNote"
    @ObservationIgnored private(set) lazy var notesCoordinator = NotesCoordinator(
        store: notesStore,
        settings: settings,
        appIndex: appIndex,
        core: self,
        isFormattingBarExpanded: UserDefaults.standard.bool(forKey: Self.noteFormattingBarKey),
        saveFormattingBarExpanded: {
            UserDefaults.standard.set($0, forKey: Self.noteFormattingBarKey)
        },
        fitsWindowToNote: UserDefaults.standard.object(forKey: Self.noteWindowFitsKey) as? Bool ?? true,
        saveFitsWindowToNote: { UserDefaults.standard.set($0, forKey: Self.noteWindowFitsKey) })

    @ObservationIgnored private(set) lazy var launcherCoordinator = LauncherCoordinator(
        ranking: launcherRanking, windowController: windowController,
        paletteCoordinator: paletteCoordinator,
        settingsCoordinator: settingsCoordinator,
        customCommandCoordinator: customCommandCoordinator,
        systemActionCoordinator: systemActionCoordinator,
        quicklinkCoordinator: quicklinkCoordinator,
        windowCommandCoordinator: windowCommandCoordinator,
        windowLayoutCoordinator: windowLayoutCoordinator,
        snippetCoordinator: snippetCoordinator, fileSearchCoordinator: fileSearchCoordinator,
        menuSearchCoordinator: menuSearchCoordinator,
        windowSwitchCoordinator: windowSwitchCoordinator,
        notesCoordinator: notesCoordinator, extensionCoordinator: extensionCoordinator,
        calendarCoordinator: calendarCoordinator,
        core: self)
    @ObservationIgnored private(set) lazy var fallbackCoordinator = FallbackCoordinator(
        store: fallbacks, quicklinks: quicklinks, settings: settings, visibility: visibility,
        core: self)
    @ObservationIgnored private(set) lazy var clipboardCoordinator = ClipboardCoordinator(
        clipboardStore: clipboardStore, clipboardManager: clipboardManager, settings: settings,
        appIndex: appIndex, palette: palette, windowController: windowController,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var emojiAISearch = makeEmojiAISearchService()
    @ObservationIgnored private(set) lazy var emojiCoordinator = EmojiCoordinator(
        frequentEmoji: frequentEmoji, settings: settings, windowController: windowController,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var calculatorCoordinator = CalculatorCoordinator(
        calcHistory: calcHistory, paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var calendarCoordinator = CalendarCoordinator(
        store: calendarStore, clock: meetingClock, appIndex: appIndex, settings: settings,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var fileSearchCoordinator = FileSearchCoordinator(
        settings: settings, appIndex: appIndex, session: fileSearch, indexer: fileIndexer,
        palette: palette, paletteCoordinator: paletteCoordinator,
        windowController: windowController, core: self)
    @ObservationIgnored private(set) lazy var menuSearchCoordinator = MenuSearchCoordinator(
        settings: settings, appIndex: appIndex, session: menuSearch, palette: palette,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var windowSwitchCoordinator = WindowSwitchCoordinator(
        settings: settings, appIndex: appIndex, session: windowSwitch, palette: palette,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var cameraCoordinator = CameraCoordinator(core: self)
    @ObservationIgnored private(set) lazy var dictionaryCoordinator = DictionaryCoordinator(
        paletteCoordinator: paletteCoordinator)
    @ObservationIgnored private(set) lazy var updateCoordinator = UpdateCoordinator(
        store: updateChecker, core: self)
    @ObservationIgnored private(set) lazy var quickActionCoordinator = QuickActionCoordinator(
        settings: settings, store: quickActionSettings, customActions: customQuickActions,
        injector: textInjector, appIndex: appIndex, hotKeys: hotKeys, favorites: favorites,
        visibility: visibility, ranking: launcherRanking, aliases: aliases,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var mcpCoordinator = MCPCoordinator(
        settings: settings, store: mcpSettings, manager: mcp, core: self)
    /// Its own window and lifecycle, like Settings; Quick AI is the palette's half of the feature.
    @ObservationIgnored private(set) lazy var aiChatCoordinator = AIChatCoordinator(
        chats: aiChats, settings: settings, appIndex: appIndex,
        paletteCoordinator: paletteCoordinator, settingsCoordinator: settingsCoordinator,
        core: self)
    @ObservationIgnored private(set) lazy var quickAICoordinator = QuickAICoordinator(
        chats: aiChats, settings: settings, palette: palette,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var deepLinkCoordinator = DeepLinkCoordinator(
        scheme: AppURLScheme.current, settings: settings, hotKeys: hotKeys,
        paletteCoordinator: paletteCoordinator, settingsCoordinator: settingsCoordinator,
        core: self)
    @ObservationIgnored private(set) lazy var sensoryCoordinator = SensoryCoordinator(settings: settings)
    @ObservationIgnored private(set) lazy var eyeBreakCoordinator = EyeBreakCoordinator(
        settings: settings, focus: focusTimerCoordinator,
        meetingInProgress: { [weak self] in
            guard let self, self.settings.notetakerEnabled, self.didCreateMeetingNotetaker else { return false }
            return self.meetingNotetaker.isRecording || self.meetingNotetaker.callDetector.activeCall != nil
        },
        notify: { [weak self] in self?.showMessage($0) })
    @ObservationIgnored private(set) lazy var focusTimerCoordinator = FocusTimerCoordinator(
        settings: settings, sensory: sensoryCoordinator,
        showMessage: { [unowned self] in self.showMessage($0, tone: $1) })
    @ObservationIgnored private(set) lazy var totpStore = TOTPStore()
    @ObservationIgnored private(set) lazy var duckDuckGoEmailService = DuckDuckGoEmailService()
    @ObservationIgnored private(set) lazy var systemsReaderService: SystemsReaderService = {
        let service = SystemsReaderService()
        service.onDraftSubmitted = { [weak self] outcome in
            guard let self else { return }
            if outcome.success {
                if self.paletteCoordinator.isShowing(.systemsReaderSave) {
                    self.paletteCoordinator.hidePalette(restoreFocus: false)
                }
                self.showMessage(outcome.message, tone: .success)
            } else {
                self.showMessage(outcome.message, tone: .danger)
            }
        }
        return service
    }()
    @ObservationIgnored private var cleanKeyboardWindowController: CleanKeyboardWindowController?
    @ObservationIgnored private(set) lazy var cleanKeyboardService: CleanKeyboardService = {
        let service = CleanKeyboardService.shared
        service.onNeedsAccessibility = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if await self.confirm(
                    title: String(localized: "Accessibility Permission Required"),
                    message: String(
                        localized: """
                        Clean Keyboard mode requires Accessibility permission to intercept keyboard input. \
                        Please grant permission in System Settings > Privacy & Security > Accessibility.
                        """
                    ),
                    symbol: "keyboard",
                    confirmTitle: String(localized: "Open Settings"),
                    tone: .neutral,
                    confirmRole: .standard
                ) {
                    Permissions.openAccessibilitySettings()
                }
            }
        }
        let controller = CleanKeyboardWindowController(service: service)
        self.cleanKeyboardWindowController = controller
        return service
    }()
    @ObservationIgnored private(set) lazy var keeSZService: KeeSZService = {
        let service = KeeSZService()
        service.onAutofill = { [weak self] id, modified, generation in
            self?.autofillCoordinator.requestKeeSZ(id: id, modified: modified, generation: generation)
        }
        service.onHidePalette = { [weak self] in
            self?.paletteCoordinator.hidePalette(restoreFocus: false)
        }
        service.onShowMessage = { [weak self] msg in
            self?.showMessage(msg, tone: .success)
        }
        service.onShowError = { [weak self] msg in
            self?.showMessage(msg, tone: .danger)
        }
        service.onConfirm = { [weak self] title, message, confirmTitle in
            guard let self else { return false }
            return await self.confirm(
                title: title,
                message: message,
                symbol: "exclamationmark.triangle",
                confirmTitle: confirmTitle)
        }
        return service
    }()
    @ObservationIgnored var browserLinkBridge: BrowserLinkBridge?
    @ObservationIgnored private(set) lazy var autofillCoordinator = AutofillCoordinator(core: self)
    @ObservationIgnored private(set) lazy var usageCounter = UsageCounter(settings: settings) { [weak self] in
        let msg = String(
            localized: "Daily usage count is on. Turn it off in Settings → General."
        )
        self?.showMessage(msg, tone: .neutral)
    }
    @ObservationIgnored private(set) lazy var bitwardenService: BitwardenService = {
        let service = BitwardenService()
        service.onAutofill = { [weak self] id, revision, generation in
            self?.autofillCoordinator.request(id: id, revision: revision, generation: generation)
        }
        service.onAutoType = { [weak self] id, revision, generation, pressReturn in
            self?.autofillCoordinator.requestAutoType(
                id: id, revision: revision, generation: generation, pressReturn: pressReturn)
        }
        service.onHidePalette = { [weak self] in
            self?.paletteCoordinator.hidePalette(restoreFocus: false)
        }
        service.onShowMessage = { [weak self] msg in
            self?.showMessage(msg, tone: .success)
        }
        service.onShowError = { [weak self] msg in
            self?.showMessage(msg, tone: .danger)
        }
        service.onConfirm = { [weak self] title, message, confirmTitle in
            guard let self else { return false }
            return await self.confirm(
                title: title,
                message: message,
                symbol: "exclamationmark.triangle",
                confirmTitle: confirmTitle)
        }
        return service
    }()

    @ObservationIgnored lazy var windowController = PaletteWindowController(core: self)
    /// Every pill shares this panel, so a later one replaces the earlier rather than stacking.
    @ObservationIgnored private lazy var pillPresenter = HUDPresenter(
        anchor: .edgeInset(Theme.Size.hudEdgeOffset), dwell: Theme.Duration.messageHUD,
        screen: { [settings] in settings.openOnCursorScreen ? .underCursor : .primary })
    @ObservationIgnored lazy var messageHUD = MessageHUDController(
        settings: settings, presenter: pillPresenter)
    private(set) var isShowingDialog = false
    /// Prevents palette auto-dismiss when borrowing focus briefly for ⌘C selection fallback.
    var isCapturingSelection = false
    /// A link that launched the app can arrive before `start` wires anything; it waits, then runs.
    @ObservationIgnored var pendingURLs: [URL]? = []
    var isDimmingPaletteForDialog: Bool { isShowingDialog && windowController.isVisible }
    @ObservationIgnored private(set) lazy var dialogs = DialogController(
        settings: settings,
        onPresentationChanged: { [weak self] isPresenting in
            guard let self else { return }
            isShowingDialog = isPresenting
        })
    let healthTicker = HealthTicker()
    /// Resolved once by AppKit, so it is what this process shows until it relaunches.
    let launchLocalization = Bundle.main.preferredLocalizations.first
    var relaunchRequested = false
    var isLauncherObservingNowPlaying = false
    @ObservationIgnored var observationStops: [() -> Void] = []
    @ObservationIgnored var memoryPressureMonitor: SystemMemoryPressureMonitor?

    private init() {
        let launcherRanking = LauncherRankingStore()
        let settings = AppSettings()
        let chatHistory = ChatHistoryStore(directory: AppPaths.applicationSupport())
        self.launcherRanking = launcherRanking
        self.settings = settings
        self.chatHistory = chatHistory
        aiChats = AIChatSurfacesState(history: chatHistory)
        appIndex = AppIndex(ranking: launcherRanking, aliases: aliases)
        appIndex.learning = learningStore
        fileIndexer.index.learning = learningStore
        let clipboardManager = ClipboardManager(store: clipboardStore, settings: settings)
        clipboardManager.onWebLinkCaptured = { url in
            ClipboardLinkPreviewCache.shared.prefetch(url: url)
        }
        self.clipboardManager = clipboardManager
        extensions = ExtensionManager()
        rootWidgetStore = RootWidgetStore(settings: settings, extensions: extensions)
        extensionWidgetManager = ExtensionWidgetManager(
            extensions: extensions,
            isExtensionsEnabled: { settings.extensionsEnabled },
            isDarkAppearance: {
                ThemeAppearancePolicy.isDarkSurface(
                    preset: settings.appThemePreset,
                    appEffectiveIsDark: NSApp?.effectiveAppearance.isDark ?? false)
            },
            makeBridge: { ExtensionHostBridge() },
            snapshotDirectory: AppPaths.applicationSupport()
                .appendingPathComponent("ExtensionWidgetSnapshots", isDirectory: true),
            supportDirectory: ExtensionCatalog.supportRoot())
        snippetsStore = SnippetsStore(repository: Self.snippetsRepository(for: settings))
        textInjector = TextInjector(
            clipboardManager: clipboardManager,
            settings: settings)
        let noteSelectionKey = "notesActiveFileName"
        notesStore = NotesStore(
            repository: Self.notesRepository(for: settings),
            loadSelection: {
                UserDefaults.standard.string(forKey: noteSelectionKey).map(NoteID.init(rawValue:))
            },
            saveSelection: { UserDefaults.standard.set($0?.rawValue, forKey: noteSelectionKey) })
    }
}

extension ExtensionManager: ExtensionWidgetHostProvider {}
