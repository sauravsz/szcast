import AppKit
import Darwin
import os

/// Single owner of every long-lived manager. Wired up once from the app delegate.
@MainActor
@Observable
final class AppCore {
    static let shared = AppCore()

    let launcherRanking: LauncherRankingStore
    let learningStore = BehaviorLearningStore()
    @ObservationIgnored private let latestContextBundleID = OSAllocatedUnfairLock<String?>(initialState: nil)
    let appIndex: AppIndex
    let customCommands = CustomCommandStore()
    let quicklinks = QuicklinkStore()
    let windowLayouts = WindowLayoutStore()
    let customWindowSizes = CustomWindowSizeStore()
    let rooms = RoomStore()
    let roomMinimums = RoomMinimumSizeStore()
    let roomParking = RoomParkingLedger(
        fileURL: AppPaths.applicationSupport().appendingPathComponent("room-parking.json"))
    let roomSession = RoomSession()
    let clipboardStore = ClipboardStore()
    @ObservationIgnored private var clipboardTextIndexer: ClipboardTextIndexer?
    let clipboardManager: ClipboardManager
    let snippetsStore: SnippetsStore
    let snippetListener = SnippetKeywordListener(
        syntheticEventTag: Paster.szcastEventTag)
    let textInjector: TextInjector
    let hotKeys = HotKeyManager()
    let dictationAudioDucker = DictationAudioDucker()
    @ObservationIgnored private var didCreateDictationModels = false
    @ObservationIgnored private(set) lazy var dictationModels: DictationModelStore = {
        didCreateDictationModels = true
        return DictationModelStore(
            idleRelease: settings.dictationIdleRelease,
            tokenProvider: { try? KeychainSecretStore.huggingFaceToken.secret(for: "default") }
        )
    }()
    @ObservationIgnored private var sleepWakeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private(set) lazy var hyperKey = HyperKeyManager(
        settings: settings, hotKeys: hotKeys)
    @ObservationIgnored private lazy var dictationKey = DictationKeyManager(hotKeys: hotKeys)
    let windowMover = WindowMover()
    let spaceSwitcher = SpaceSwitcher()
    let inputSourceSwitcher = InputSourceSwitcher()
    let settings: AppSettings
    /// Mirrors settings into settings.json; nil while the Backup pane's switch is off.
    @ObservationIgnored private var settingsFile: SettingsFileRepository?
    /// The file's launcher items, kept to apply a waiting record once its app is installed.
    @ObservationIgnored private var launcherSettingsFile: LauncherSettingsFile?
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    /// Observes chat routing inputs so `mcpCoordinator` updates only when the verdict changes.
    @ObservationIgnored private var chatRouteObservation: ChatRouteObservation?
    @ObservationIgnored private let iconStyle = IconStyleMonitor()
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
    @ObservationIgnored private var appliedLaunchRevisions: [InstalledAIKind: Int] = [:]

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
    @ObservationIgnored private var didCreateDictationCoordinator = false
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
        return try await runSingleTurnTextCompletion(
            selection: selection,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt
        )
    }

    private func runSingleTurnTextCompletion(
        selection: AIModelSelection,
        systemPrompt: String,
        userPrompt: String,
        maxOutputTokens: Int = AIRequest.defaultMaxOutputTokens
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
            maxOutputTokens: maxOutputTokens
        )
    }

    private nonisolated static func collectText(
        from provider: any AIProvider,
        systemPrompt: String,
        userPrompt: String,
        maxOutputTokens: Int
    ) async throws -> String {
        let req = AIRequest(
            instructions: systemPrompt,
            messages: [AIMessage(role: .user, text: userPrompt)],
            maxOutputTokens: maxOutputTokens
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
    @ObservationIgnored private(set) lazy var meetingNotetaker = MeetingNotetakerCoordinator(
        settings: settings,
        aiSettings: aiSettings,
        chatGPTSubscription: chatGPTSubscription,
        installedAI: installedAI,
        models: dictationModels,
        store: dictationCoordinator.historyStore.store,
        dictionaryStore: dictationCoordinator.dictionaryStore,
        showMessage: { [unowned self] in self.showMessage($0, tone: $1) })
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
            self.settingsCoordinator.showSettings(tab: .notetaker)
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
                    message: String(localized: "Clean Keyboard mode requires Accessibility permission to intercept keyboard input. Please grant permission in System Settings > Privacy & Security > Accessibility."),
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
    @ObservationIgnored private var browserLinkBridge: BrowserLinkBridge?
    @ObservationIgnored private(set) lazy var bitwardenService: BitwardenService = {
        let service = BitwardenService()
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

    @ObservationIgnored private lazy var windowController = PaletteWindowController(core: self)
    /// Every pill shares this panel, so a later one replaces the earlier rather than stacking.
    @ObservationIgnored private lazy var pillPresenter = HUDPresenter(
        anchor: .edgeInset(Theme.Size.hudEdgeOffset), dwell: Theme.Duration.messageHUD,
        screen: { [settings] in settings.openOnCursorScreen ? .underCursor : .primary })
    @ObservationIgnored private lazy var messageHUD = MessageHUDController(
        settings: settings, presenter: pillPresenter)
    private(set) var isShowingDialog = false
    /// Prevents palette auto-dismiss when borrowing focus briefly for ⌘C selection fallback.
    var isCapturingSelection = false
    /// A link that launched the app can arrive before `start` wires anything; it waits, then runs.
    @ObservationIgnored private var pendingURLs: [URL]? = []
    var isDimmingPaletteForDialog: Bool { isShowingDialog && windowController.isVisible }
    @ObservationIgnored private(set) lazy var dialogs = DialogController(
        settings: settings,
        onPresentationChanged: { [weak self] isPresenting in
            guard let self else { return }
            isShowingDialog = isPresenting
        })
    private let healthTicker = HealthTicker()
    /// Resolved once by AppKit, so it is what this process shows until it relaunches.
    private let launchLocalization = Bundle.main.preferredLocalizations.first
    private var relaunchRequested = false
    private var isLauncherObservingNowPlaying = false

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
        extensions = ExtensionManager(clipboardStore: clipboardStore)
        rootWidgetStore = RootWidgetStore(settings: settings, extensions: extensions)
        extensionWidgetManager = ExtensionWidgetManager(
            extensions: extensions,
            isExtensionsEnabled: { settings.extensionsEnabled },
            makeBridge: { [clipboardStore = self.clipboardStore] in
                ExtensionHostBridge(clipboardStore: clipboardStore)
            },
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
            pinnedEmoji.onPersistenceFailure = { [weak self] in
                self?.showMessage(String(localized: "Couldn't save Emoji & Symbols pins"), tone: .danger)
            }

            let emojiProvider: (_ text: String, _ cursor: Int) -> (range: NSRange, suggestions: [String])? = { [weak self] text, cursor in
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
            meetingNotetaker.syncCallDetection()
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
                quicklinkIDs: Set(quicklinks.quicklinks.map(\.id)),
                windowLayoutIDs: Set(windowLayouts.layouts.map(\.id)),
                windowRoomIDs: Set(rooms.rooms.map(\.id)),
                customWindowSizeIDs: Set(customWindowSizes.sizes.map(\.id)),
                quickActionIDs: Set(customQuickActions.actions.map(\.id)))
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
        case .quickAction: return settings.quickActionsEnabled
        case .quicklink(let id):
            return settings.quicklinksEnabled && quicklinks.quicklink(id: id)?.isEnabled == true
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
        case .togglePalette, .dictation, .dictationSecondary, .dictationAddWord, .dictationPasteLast, .dictationCopyLast, .command, .systemAction, .windowCommand:
            return nil
        }
    }

    func flushNotesForTermination() async -> Bool {
        await notesCoordinator.prepareForTermination()
    }

    func stopDictationForTermination() async {
        if didCreateDictationCoordinator || settings.dictationEnabled {
            dictationCoordinator.prepareForTermination()
        }
        DictationLlamaServerManager.shared.stop()
        dictationAudioDucker.restoreImmediately()
        await dictationAudioDucker.waitForTransition()
        await dictationModels.stop()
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
        for observer in sleepWakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        sleepWakeObservers.removeAll()
        if didCreateDictationCoordinator || settings.dictationEnabled {
            dictationCoordinator.prepareForTermination()
        } else if didCreateDictationModels {
            dictationModels.prepareForTermination()
        }
        DictationLlamaServerManager.shared.stop()
        fileIndexer.prepareForTermination()
        settingsFile?.flush()
        clipboardTextIndexer?.stop()
        // HID remaps first: they outlive the process.
        hyperKey.prepareForTermination()
        dictationKey.prepareForTermination()
        windowLayoutCoordinator.prepareForTermination()
        roomCoordinator.prepareForTermination()
        inputSourceSwitcher.endSession()
        textInjector.prepareForTermination()
        snippetListener.stop()
        snippetsStore.stop()
        CleanKeyboardService.shared.stopCleaning()
        DisplayTweaksService.shared.restoreGamma()
        chatRouteObservation?.stop()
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
                guard let self, self.didCreateDictationModels else { return }
                self.dictationModels.handleWillSleep()
            }
        }
        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.didCreateDictationModels else { return }
                self.dictationModels.handleDidWake()
            }
        }
        sleepWakeObservers = [sleepObserver, wakeObserver]
    }

    /// Only the tool whose own path or variables changed is checked again; the rest keep running.
    private func applyInstalledLaunches() {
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

    // MARK: - Feature switches

    private func observeFeatureSwitches() {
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
                $0.windowController.applyAppearance()
            })
        track(
            { _ = $0.dictationIdleRelease },
            reproject: {
                $0.dictationModels.setIdleRelease($0.settings.dictationIdleRelease)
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
                    let models = $0.dictationModels
                    Task { await models.release() }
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
            },
            reproject: { $0.dictationCoordinator.wordRepository.withdrawWorkspace() })
        track(
            {
                _ = $0.notetakerEnabled
                _ = $0.notetakerDetectCalls
            },
            reproject: { $0.meetingNotetaker.syncCallDetection() })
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

    private func applyStatsSettings() {
        if settings.statsEnabled {
            StatsMonitor.shared.start(interval: settings.statsRefreshInterval)
            StatsMenuBarManager.shared.syncWithSettings()
        } else {
            StatsMonitor.shared.stop()
            StatsMenuBarManager.shared.removeAll()
        }
    }

    /// `.system` resolves to `nil`, so AppKit follows macOS with nothing polling.
    private func applyAppearance() {
        NSApp.appearance = settings.appearance.nsAppearance
        windowController.applyAppearance()
    }

    private func applyIconStyle() {
        IconCache.style.tilesFollowSystem = settings.iconStyle == .system
    }

    /// A built panel keeps the behaviour it was made with, so the live ones are re-pointed.
    private func applyMotion() {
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
    private func observeEffectiveAppearance() {
        // Synchronous on main, so no row can cache a tile under the outgoing appearance's key.
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial]) { app, _ in
            MainActor.assumeIsolated { IconCache.setDarkSurface(app.effectiveAppearance.isDark) }
        }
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

    private static func snippetsRepository(for settings: AppSettings) -> SnippetRepository {
        SnippetRepository(
            snippetsDirectory: AppPaths.contentFolder(settings.snippetsFolder, named: "Snippets"))
    }

    private static func notesRepository(for settings: AppSettings) -> NotesRepository {
        NotesRepository(notesDirectory: AppPaths.contentFolder(settings.notesFolder, named: "Notes"))
    }

    private func applyWindowCommandsPresence() {
        let visible = settings.windowManagementEnabled && settings.windowManagementShowInLauncher
        appIndex.setWindowCommandsVisible(visible)
    }

    func applyExtendedFeaturesPresence() {
        appIndex.setCommandsVisible([.totp], settings.totpEnabled)
        appIndex.setCommandsVisible([.keesz], settings.keeszEnabled)
        appIndex.setCommandsVisible([.bitwarden], settings.bitwardenEnabled)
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
        calendarCoordinator.applyEnabled()
        appleShortcutCoordinator.refresh()
    }

    // MARK: - Settings file

    /// Mirrors settings into settings.json from now on; `importing` applies the file's own first.
    func startSettingsFile(importing: Bool) {
        guard settingsFile == nil else { return }
        let shortcuts = HotKeySettingsFile(hotKeys: hotKeys)
        let launcher = LauncherSettingsFile(
            appIndex: appIndex, aliases: aliases, visibility: visibility, shortcuts: shortcuts)
        let file = SettingsFileRepository(
            fileURL: AppPaths.settingsFile(),
            bindings: SettingsFileSchema.bindings(
                settings: settings, ai: aiSettings, quickActions: quickActionSettings,
                shortcuts: shortcuts, launcher: launcher,
                windowManagement: WindowManagementSettingsFile(
                    sizes: customWindowSizes, layouts: windowLayouts, rooms: rooms, aliases: aliases,
                    shortcuts: shortcuts)),
            commit: shortcuts.commit)
        file.onIssues = { [weak self] issues in self?.reportSettingsFileIssues(issues) }
        settingsFile = file
        launcherSettingsFile = launcher
        settings.settingsFileEnabled = true
        file.start(importing: importing)
    }

    /// Stops the mirror; the file stays on disk as last written.
    func stopSettingsFile() {
        settingsFile?.flush()
        settingsFile = nil
        launcherSettingsFile = nil
        settings.settingsFileEnabled = false
    }

    private func reportSettingsFileIssues(_ issues: [SettingsFileIssue]) {
        guard let summary = SettingsFileIssue.summary(issues) else { return }
        showMessage(summary, tone: .danger)
    }

    // MARK: - Interruption

    var currentActivity: UpdateActivity {
        UpdateActivity(
            isExpandingSnippet: textInjector.isDelivering,
            isRunningExtension: extensions.running != nil,
            isUninstalling: uninstall.isTrashing,
            isRecordingHotKey: hotKeys.recordingAction != nil,
            isShowingDialog: isShowingDialog,
            isPaletteVisible: paletteCoordinator.isVisible)
    }

    var canInterruptUser: Bool { UpdateReadiness.evaluate(currentActivity) == nil }

    // MARK: - Dialogs, routed here so `dialogs` stays the single owner

    func showNotice(title: String, message: String, symbol: String, tone: DialogTone) async {
        await dialogs.notice(title: title, message: message, symbol: symbol, tone: tone)
    }

    /// `tone` styles the glyph, `confirmRole` the button; separate on purpose.
    /// A human interval for the consent prompt: minutes under an hour, otherwise whole hours.
    private nonisolated static func intervalDescription(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        if minutes < 60 {
            return minutes == 1
                ? String(localized: "minute") : String(localized: "\(minutes) minutes")
        }
        let hours = Int((interval / 3600).rounded())
        return hours == 1 ? String(localized: "hour") : String(localized: "\(hours) hours")
    }

    func confirm(
        title: String, message: String?, symbol: String?, confirmTitle: String,
        tone: DialogTone = .danger, confirmRole: DialogAction.Role = .destructive,
        dismissTitle: String = String(localized: "Cancel")
    ) async -> Bool {
        await dialogs.confirm(
            title: title, message: message, symbol: symbol, tone: tone, confirmTitle: confirmTitle,
            confirmRole: confirmRole, dismissTitle: dismissTitle)
    }

    /// A question with more than two answers; the returned index is into `options`.
    func choose(
        title: String, message: String?, symbol: String?, options: [DialogAction],
        defaultIndex: Int, tone: DialogTone = .neutral
    ) async -> Int {
        await dialogs.choose(
            title: title, message: message, symbol: symbol, tone: tone, options: options,
            defaultIndex: defaultIndex)
    }

    /// A failure with one usable second option; `true` when the user takes it.
    func reportFailure(
        title: String, message: String, symbol: String, recovery: String?
    ) async
        -> Bool
    {
        await dialogs.reportFailure(
            title: title, message: message, symbol: symbol, recovery: recovery)
    }

    /// The transient success/info pill, so `messageHUD` stays single-owned alongside `dialogs`.
    func showMessage(_ message: String, tone: DialogTone = .success) {
        messageHUD.show(message: message, tone: tone)
    }

    /// The same pill with a spinner, for work the reader started and cannot otherwise see running.
    func showProgress(_ message: String, onCancel: (() -> Void)? = nil) {
        messageHUD.showProgress(message: message, onCancel: onCancel)
    }

    func hideProgress() {
        messageHUD.dismiss()
    }

    func pickVolume(current: Float32) async -> Float32? {
        await dialogs.pickVolume(current: current)
    }

    func fillSnippetArguments(
        snippetName: String, arguments: [SnippetTemplateEngine.MissingArgument]
    ) async -> [String: String]? {
        await dialogs.fillSnippetArguments(snippetName: snippetName, arguments: arguments)
    }

    func editClipboardText(_ text: String) async -> String? {
        await dialogs.editClipboardText(text)
    }

    func promptAlias(entry: AppEntry, currentAlias: String?) async -> (saved: Bool, alias: String?) {
        await dialogs.promptAlias(entry: entry, currentAlias: currentAlias)
    }

    func recordHotKey(entry: AppEntry, action: HotKeyAction) async {
        await dialogs.recordHotKey(entry: entry, action: action, hotKeys: hotKeys)
    }

    func currentLearningContext() -> LearningContext? {
        guard learningStore.isContextEnabled() else { return nil }
        let bundle = windowController.previousApp?.bundleIdentifier
            ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let filtered = (bundle == Bundle.main.bundleIdentifier) ? nil : bundle
        if let filtered {
            latestContextBundleID.withLock { $0 = filtered }
        }
        return LearningContext.capture(frontmostBundleID: filtered ?? latestContextBundleID.withLock { $0 })
    }

    nonisolated func currentBackgroundLearningContext() -> LearningContext? {
        guard learningStore.isContextEnabled() else { return nil }
        let bundle = latestContextBundleID.withLock { $0 }
        return LearningContext.capture(frontmostBundleID: bundle)
    }

    func syncLearningConfiguration() {
        learningStore.applyConfiguration(
            isEnabled: settings.adaptiveLearningEnabled,
            usesContext: settings.adaptiveLearningUsesContext,
            excludedApps: settings.adaptiveLearningExcludedApps,
            excludedPaths: settings.adaptiveLearningExcludedPaths + settings.fileSearchIgnorePatterns)
    }

    private func recordHotKeySignal(itemKey: String, scope: LearningScope = .launcher) {
        learningStore.recordInteraction(
            scope: scope, itemKey: itemKey, query: nil, signal: .hotkey,
            context: currentLearningContext())
    }

    func collectMacVocabularySnapshot(
        homeDirectory: URL? = nil,
        workspaceURL: URL? = nil,
        folderSnapshotProvider: (@Sendable () -> (
            focusedFolders: [String], focusedFiles: [String], folders: [String], files: [String]
        ))? = nil,
        markdownProvider: (@Sendable () -> (focused: [String], regular: [String]))? = nil
    ) async -> DictationWordRepository.MacVocabularySnapshot {
        var appTitles: [String] = []
        appTitles.reserveCapacity(appIndex.apps.count + customCommands.commands.count + 16)
        for app in appIndex.apps {
            appTitles.append(app.name)
            appTitles.append(contentsOf: app.alternateTitles)
        }
        for cmd in customCommands.commands {
            appTitles.append(cmd.name)
        }
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            if let name = running.localizedName { appTitles.append(name) }
        }

        var noteTitlesAndSnippets: [String] = notesStore.summaries.flatMap {
            [$0.title, $0.firstLine].compactMap { $0 }
        }
        if !notesStore.activeTitle.isEmpty {
            noteTitlesAndSnippets.append(notesStore.activeTitle)
        }
        if !notesStore.source.isEmpty {
            noteTitlesAndSnippets.append(String(notesStore.source.prefix(4_000)))
        }
        for snippet in snippetsStore.snippets {
            if let kw = snippet.snippet.keyword {
                noteTitlesAndSnippets.append(kw)
            }
            noteTitlesAndSnippets.append(snippet.snippet.name)
        }

        let dictationRecords: [(text: String, bundleID: String?, date: Date)] =
            dictationCoordinator.historyStore.store.all(kind: nil, limit: 200).map { record in
                let combined = record.title.isEmpty ? record.text : "\(record.title) \(record.text)"
                return (combined, record.appBundleID, record.createdAt)
            }

        var chatTexts = chatHistory.conversations.prefix(80).map(\.displayTitle)
        chatTexts.append(contentsOf: chatHistory.recentTextSnippets(limit: 100))

        let autoScan = settings.dictationWordRepoAutoScan
        let folderScopes = settings.dictationWordRepoFolders
        let markdownEnabled = settings.dictationWordRepoMarkdownEnabled
        let includeObsidianVaults = settings.dictationWordRepoIncludeObsidianVaults
        let markdownFolders = settings.dictationWordRepoMarkdownFolders
        let vocabEntries = autoScan
            ? fileIndexer.index.vocabularyEntries()
            : (snapshot: nil, addedFolders: [String](), addedFiles: [String]())
        let collection = Task.detached(priority: .utility) {
            let fs = folderSnapshotProvider?() ?? Self.collectWholeMacFoldersAndFiles(
                from: vocabEntries,
                autoScan: autoScan,
                folderScopes: folderScopes,
                homeDirectory: homeDirectory
            )
            let md: (focused: [String], regular: [String])
            if let markdownProvider {
                md = markdownProvider()
            } else if markdownEnabled && !Task.isCancelled {
                md = Self.collectMarkdownNotes(
                    folderScopes: folderScopes,
                    markdownFolders: markdownFolders,
                    includeObsidianVaults: includeObsidianVaults,
                    homeDirectory: homeDirectory,
                    workspaceURL: workspaceURL
                )
            } else {
                md = (focused: [String](), regular: [String]())
            }
            return (fs: fs, md: md)
        }
        let collected = await withTaskCancellationHandler {
            await collection.value
        } onCancel: {
            collection.cancel()
        }
        guard !Task.isCancelled, autoScan == settings.dictationWordRepoAutoScan,
              folderScopes == settings.dictationWordRepoFolders, markdownEnabled == settings.dictationWordRepoMarkdownEnabled,
              includeObsidianVaults == settings.dictationWordRepoIncludeObsidianVaults,
              markdownFolders == settings.dictationWordRepoMarkdownFolders else {
            if !Task.isCancelled { dictationCoordinator.wordRepository.withdrawWorkspace() }
            return .init()
        }

        return DictationWordRepository.MacVocabularySnapshot(
            appTitles: appTitles,
            focusedFolderNames: collected.fs.focusedFolders,
            focusedFileNames: collected.fs.focusedFiles,
            focusedMarkdownTexts: collected.md.focused,
            folderNames: collected.fs.folders,
            fileNames: collected.fs.files,
            markdownTexts: collected.md.regular,
            noteTitlesAndSnippets: noteTitlesAndSnippets,
            dictationRecords: dictationRecords,
            chatTexts: chatTexts
        )
    }

    private nonisolated static let ignoredVocabularyDirs: Set<String> = [
        "node_modules", ".git", ".build", "build", "dist", "target", "DerivedData", "Pods",
        ".next", ".venv", "__pycache__", "site-packages", "AudioRecordings", "Caches",
        "Cache", "Logs", "CrashReporter", "Trash", ".Trash", "CoreSimulator"
    ]

    private nonisolated static let sensitiveVocabularyExtensions: Set<String> = [
        "kdbx", "kdb", "2fas", "1pux", "p12", "pfx", "pem", "key", "sealed"
    ]

    private nonisolated static let skipSystemVolumeNames: Set<String> = [
        "Preboot", "Recovery", "VM", "Update", "Data", "Hardware", "xarts", "iSCPreboot"
    ]

    private nonisolated static func shouldSkipVocabularyEntry(name: String, isDirectory: Bool) -> Bool {
        guard !name.isEmpty, !name.hasPrefix(".") else { return true }
        let lower = name.lowercased()
        if lower == "accounts.json" ||
            lower.contains("keesz") ||
            lower.contains("keepass") ||
            lower.contains("1password") ||
            lower.contains("bitwarden") ||
            lower.contains("keychain") ||
            lower.contains("totp") ||
            lower.contains(".secrets.") {
            return true
        }
        if isDirectory {
            return ignoredVocabularyDirs.contains(name)
        }
        if let dot = lower.lastIndex(of: ".") {
            let ext = String(lower[lower.index(after: dot)...])
            if sensitiveVocabularyExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    private nonisolated static func withoutDatalessMaterialization<T>(_ body: () -> T) -> T {
        let policyType = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policyType, IOPOL_SCOPE_THREAD)
        setiopolicy_np(policyType, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previous >= 0 {
                setiopolicy_np(policyType, IOPOL_SCOPE_THREAD, previous)
            }
        }
        return body()
    }

    private nonisolated static func collectWholeMacFoldersAndFiles(
        from vocabEntries: (snapshot: FileIndexSnapshot?, addedFolders: [String], addedFiles: [String]),
        autoScan: Bool,
        folderScopes: [DictationWordRepoFolderScope],
        homeDirectory: URL? = nil
    ) -> (focusedFolders: [String], focusedFiles: [String], folders: [String], files: [String]) {
        var focusedFolders: [String] = []
        var focusedFiles: [String] = []
        var folders: [String] = []
        var files: [String] = []
        var seenFocusedFolders = Set<String>()
        var seenFocusedFiles = Set<String>()
        var seenFolders = Set<String>()
        var seenFiles = Set<String>()

        func appendFocusedFolder(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: true),
                  seenFocusedFolders.insert(name).inserted else { return }
            focusedFolders.append(name)
        }

        func appendFocusedFile(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: false),
                  seenFocusedFiles.insert(name).inserted else { return }
            focusedFiles.append(name)
        }

        func appendFolder(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: true),
                  seenFolders.insert(name).inserted else { return }
            folders.append(name)
        }

        func appendFile(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: false),
                  seenFiles.insert(name).inserted else { return }
            files.append(name)
        }

        let fm = FileManager.default
        let homeURL = (homeDirectory ?? fm.homeDirectoryForCurrentUser).standardizedFileURL
        let homePath = homeURL.path

        // 1. User-selected Focus Most and Include folders crawl first with dedicated depth & per-scope budget.
        let folderGroups: [(
            scopes: [DictationWordRepoFolderScope],
            depth: Int,
            budget: Int,
            recordFolder: (String) -> Void,
            recordFile: (String) -> Void
        )] = [
            (folderScopes.filter { $0.mode == .focus }, 10, 20_000, appendFocusedFolder, appendFocusedFile),
            (folderScopes.filter { $0.mode == .include }, 8, 15_000, appendFolder, appendFile)
        ]

        withoutDatalessMaterialization {
            for group in folderGroups where !group.scopes.isEmpty {
                for scope in group.scopes {
                    let scopeDeadline = Date().addingTimeInterval(scope.mode == .focus ? 2.0 : 1.5)
                    let rawURL = DictationWordRepoFolderScope.expand(scope.path, homeDirectory: homeURL)
                    group.recordFolder(rawURL.lastPathComponent)
                    let resolvedURL = rawURL.resolvingSymlinksInPath()
                    group.recordFolder(resolvedURL.lastPathComponent)
                    crawlDirectoryVocabulary(
                        rootURL: resolvedURL,
                        maxDepth: group.depth,
                        maxItems: group.budget,
                        deadline: scopeDeadline,
                        homePath: homePath,
                        appendFolder: group.recordFolder,
                        appendFile: group.recordFile
                    )
                }
            }
        }

        guard autoScan else {
            return (focusedFolders, focusedFiles, folders, files)
        }

        for folder in vocabEntries.addedFolders { appendFolder(folder) }
        for file in vocabEntries.addedFiles { appendFile(file) }

        let snapshot = vocabEntries.snapshot
        let hasSnapshot = snapshot != nil && (snapshot?.entryCount ?? 0) > (snapshot?.rootCount ?? 0)

        if let snapshot, snapshot.entryCount > snapshot.rootCount {
            var p1Folders: [String] = []
            var p1Files: [String] = []
            var seenFolderIDs = Set<UInt32>()
            var seenFileIDs = Set<UInt32>()
            for idx in snapshot.rootCount..<snapshot.entryCount {
                let entryPrior = snapshot.prior[idx]
                guard entryPrior >= 1 else { continue }
                let id = snapshot.nameID[idx]
                if snapshot.isDirectory(idx) {
                    guard seenFolderIDs.insert(id).inserted else { continue }
                    let name = snapshot.nameString(idx)
                    guard !shouldSkipVocabularyEntry(name: name, isDirectory: true) else { continue }
                    if entryPrior >= 2 {
                        appendFolder(name)
                    } else if seenFolders.insert(name).inserted {
                        p1Folders.append(name)
                    }
                } else {
                    guard seenFileIDs.insert(id).inserted else { continue }
                    let name = snapshot.nameString(idx)
                    guard !shouldSkipVocabularyEntry(name: name, isDirectory: false) else { continue }
                    if entryPrior >= 2 {
                        appendFile(name)
                    } else if seenFiles.insert(name).inserted {
                        p1Files.append(name)
                    }
                }
            }
            folders.append(contentsOf: p1Folders)
            files.append(contentsOf: p1Files)
        }

        var crawlRoots: [(url: URL, maxDepth: Int, budget: Int)] = [
            (URL(fileURLWithPath: "/Applications", isDirectory: true), 3, 4_000),
            (URL(fileURLWithPath: "/System/Applications", isDirectory: true), 2, 1_500),
            (homeURL.appendingPathComponent("Applications", isDirectory: true), 3, 2_000),
            (homeURL.appendingPathComponent("Library/CloudStorage", isDirectory: true), 8, 12_000),
            (homeURL.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true), 8, 12_000)
        ]

        if let mounted = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: "/Volumes", isDirectory: true),
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for volumeURL in mounted {
                let volName = volumeURL.lastPathComponent
                let resolvedPath = volumeURL.resolvingSymlinksInPath().path
                if resolvedPath == "/" ||
                    skipSystemVolumeNames.contains(volName) ||
                    volName.lowercased().contains("timemachine") ||
                    volName.hasPrefix("com.apple.") {
                    continue
                }
                crawlRoots.append((volumeURL, 5, 8_000))
            }
        }

        if let users = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: "/Users", isDirectory: true),
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for userURL in users where userURL.standardizedFileURL.path != homePath && userURL.lastPathComponent != "Shared" {
                crawlRoots.append((userURL, 3, 2_000))
            }
            let sharedURL = URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
            if fm.fileExists(atPath: sharedURL.path) {
                crawlRoots.append((sharedURL, 3, 2_000))
            }
        }

        if !hasSnapshot {
            crawlRoots.insert((homeURL, 7, 30_000), at: 0)
        }

        let crawlDeadline = Date().addingTimeInterval(3.0)
        withoutDatalessMaterialization {
            for root in crawlRoots {
                guard Date() < crawlDeadline else { break }
                crawlDirectoryVocabulary(
                    rootURL: root.url,
                    maxDepth: root.maxDepth,
                    maxItems: root.budget,
                    deadline: crawlDeadline,
                    homePath: homePath,
                    appendFolder: appendFolder,
                    appendFile: appendFile
                )
            }
        }

        if !hasSnapshot {
            let spotlight = recentSpotlightEntries(limit: 4_000)
            for name in spotlight.folders { appendFolder(name) }
            for name in spotlight.files { appendFile(name) }
        }

        return (focusedFolders, focusedFiles, folders, files)
    }

    private nonisolated static func crawlDirectoryVocabulary(
        rootURL: URL,
        maxDepth: Int,
        maxItems: Int,
        deadline: Date,
        homePath: String,
        appendFolder: (String) -> Void,
        appendFile: (String) -> Void
    ) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }

        let rootDepth = rootURL.pathComponents.count
        var count = 0
        let rootPath = rootURL.standardizedFileURL.path
        let libraryRoot = homePath + "/Library"

        while let url = enumerator.nextObject() as? URL {
            if Date() >= deadline || count >= maxItems { break }
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let isDir = vals?.isDirectory ?? false
            let isSymlink = vals?.isSymbolicLink ?? false
            let isPackage = vals?.isPackage ?? false
            let name = url.lastPathComponent

            if isSymlink {
                enumerator.skipDescendants()
            }

            if isDir && !isPackage {
                let path = url.standardizedFileURL.path
                if rootPath == homePath && (path == libraryRoot || path == "/Volumes" || path == "/System") {
                    // Home ~/Library/CloudStorage and iCloud are crawled via dedicated roots.
                    enumerator.skipDescendants()
                    continue
                }
                if shouldSkipVocabularyEntry(name: name, isDirectory: true) {
                    enumerator.skipDescendants()
                    continue
                }
                appendFolder(name)
                count += 1
                if (url.pathComponents.count - rootDepth) >= maxDepth {
                    enumerator.skipDescendants()
                }
            } else {
                if !shouldSkipVocabularyEntry(name: name, isDirectory: false) {
                    appendFile(name)
                    count += 1
                }
                if isPackage {
                    enumerator.skipDescendants()
                }
            }
        }
    }

    private nonisolated static func recentSpotlightEntries(limit: Int) -> (folders: [String], files: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = [
            "kMDItemLastUsedDate >= $time.today(-90) || kMDItemContentType == 'public.folder'"
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        let outBox = OSAllocatedUnfairLock<Data>(initialState: Data())
        let readerGroup = DispatchGroup()
        readerGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let chunk = pipe.fileHandleForReading.readDataToEndOfFile()
            outBox.withLock { $0 = chunk }
            readerGroup.leave()
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            try? pipe.fileHandleForReading.close()
            _ = readerGroup.wait(timeout: .now() + 0.5)
            return ([], [])
        }
        if terminated.wait(timeout: .now() + 2.0) == .timedOut {
            process.terminate()
            if terminated.wait(timeout: .now() + 0.3) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = terminated.wait(timeout: .now() + 0.3)
            }
        }
        try? pipe.fileHandleForReading.close()
        _ = readerGroup.wait(timeout: .now() + 1.0)
        let data = outBox.withLock { $0 }
        guard let output = String(bytes: data, encoding: .utf8) else { return ([], []) }

        let fm = FileManager.default
        var folders: [String] = []
        var files: [String] = []
        for rawPath in output.split(whereSeparator: \.isNewline).prefix(limit) {
            let path = String(rawPath)
            if path.contains("/Library/") && !path.contains("/Library/CloudStorage/") && !path.contains("/Mobile Documents/") {
                continue
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            let name = URL(fileURLWithPath: path).lastPathComponent
            if isDir.boolValue && !path.hasSuffix(".app") {
                folders.append(name)
            } else {
                files.append(name)
            }
        }
        return (folders, files)
    }

    nonisolated static func collectMarkdownNotes(
        folderScopes: [DictationWordRepoFolderScope],
        markdownFolders: [String],
        includeObsidianVaults: Bool,
        homeDirectory: URL? = nil,
        workspaceURL: URL? = nil
    ) -> (focused: [String], regular: [String]) {
        let fm = FileManager.default
        let homeURL = (homeDirectory ?? fm.homeDirectoryForCurrentUser).standardizedFileURL
        let workspace = (
            workspaceURL ?? homeURL.appending(path: "AIOS", directoryHint: .isDirectory)
        ).standardizedFileURL
        let aiosStdPath = workspace.path
        let aiosResolvedPath = workspace.resolvingSymlinksInPath().standardizedFileURL.path
        guard aiosStdPath == aiosResolvedPath else { return ([], []) }
        func allowed(_ url: URL) -> Bool {
            DictationWordRepoFolderScope.allowsMarkdown(url, in: workspace, includeMirror: includeObsidianVaults)
        }
        let focusRootPaths = folderScopes
            .filter { $0.mode == .focus }
            .map { DictationWordRepoFolderScope.expand($0.path, homeDirectory: homeURL).standardizedFileURL.path }

        func isUnderFocusRoot(_ path: String) -> Bool {
            focusRootPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        var explicitMarkdownPaths = Set<String>()
        func markExplicitPath(_ url: URL) {
            let std = url.standardizedFileURL
            if allowed(std) { explicitMarkdownPaths.insert(std.path) }
        }

        var rootByPath: [String: Bool] = [:]
        func addRoot(_ url: URL, focused: Bool) {
            guard allowed(url) else { return }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path == url.standardizedFileURL.path, allowed(resolved),
                  fm.fileExists(atPath: resolved.path),
                  !shouldSkipVocabularyEntry(name: resolved.lastPathComponent, isDirectory: true),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(resolved.path)
            else { return }
            let effectiveFocus = focused || isUnderFocusRoot(resolved.path)
            rootByPath[resolved.path] = (rootByPath[resolved.path] ?? false) || effectiveFocus
        }

        for scope in folderScopes {
            let expanded = DictationWordRepoFolderScope.expand(scope.path, homeDirectory: homeURL)
            markExplicitPath(expanded)
            addRoot(expanded, focused: scope.mode == .focus)
        }
        for rawPath in markdownFolders {
            let expanded = DictationWordRepoFolderScope.expand(rawPath, homeDirectory: homeURL)
            markExplicitPath(expanded)
            addRoot(expanded, focused: false)
        }
        if includeObsidianVaults {
            addRoot(DictationWordRepoFolderScope.mirror(in: workspace), focused: false)
        }
        guard !rootByPath.isEmpty else { return ([], []) }

        func isSkippedAIOSTranscripts(name: String, rawPath: String, resolvedPath: String) -> Bool {
            let isTranscripts = resolvedPath.hasSuffix("/AIOS/transcripts")
                || rawPath.hasSuffix("/AIOS/transcripts")
                || (name == "transcripts" && (
                    resolvedPath == aiosResolvedPath + "/transcripts"
                        || rawPath == aiosStdPath + "/transcripts"
                ))
            guard isTranscripts else { return false }
            if explicitMarkdownPaths.contains(resolvedPath) || explicitMarkdownPaths.contains(rawPath) {
                return false
            }
            return !explicitMarkdownPaths.contains {
                $0.hasPrefix(resolvedPath + "/") || $0.hasPrefix(rawPath + "/")
            }
        }

        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey
        ]
        let keySet = Set(keys)
        let overallDeadline = Date().addingTimeInterval(7.0)
        let discoveryDeadline = Date().addingTimeInterval(4.5)
        let maxDiscoveryCandidates = 10_000
        let maxReadFiles = 4_000
        var candidates: [(url: URL, modifiedAt: Date, isFocused: Bool)] = []
        candidates.reserveCapacity(1_024)
        var seenFiles = Set<String>()
        var bestDepthByDir: [String: Int] = [:]

        func shouldVisitDir(_ path: String, depth: Int) -> Bool {
            if let previous = bestDepthByDir[path], previous <= depth {
                return false
            }
            bestDepthByDir[path] = depth
            return true
        }

        let sortedRoots = rootByPath.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value && !rhs.value }
            return lhs.key < rhs.key
        }

        return withoutDatalessMaterialization {
            for (rootPath, rootFocused) in sortedRoots {
                guard Date() < discoveryDeadline, candidates.count < maxDiscoveryCandidates else { break }
                guard shouldVisitDir(rootPath, depth: 0) else { continue }
                let root = URL(fileURLWithPath: rootPath, isDirectory: true)
                autoreleasepool {
                    guard let enumerator = fm.enumerator(
                        at: root,
                        includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]
                    ) else { return }
                    let baseComponents = root.pathComponents.count

                    while let url = enumerator.nextObject() as? URL {
                        if Date() >= discoveryDeadline || candidates.count >= maxDiscoveryCandidates { break }
                        let vals = try? url.resourceValues(forKeys: keySet)
                        let name = url.lastPathComponent
                        let relDepth = url.pathComponents.count - baseComponents

                        guard vals?.isSymbolicLink == false else {
                            enumerator.skipDescendants()
                            continue
                        }

                        if vals?.isDirectory == true {
                            let dirPath = url.standardizedFileURL.path
                            if vals?.isPackage == true
                                || shouldSkipVocabularyEntry(name: name, isDirectory: true)
                                || !allowed(url)
                                || isSkippedAIOSTranscripts(name: name, rawPath: dirPath, resolvedPath: dirPath)
                                || relDepth >= 10
                                || !shouldVisitDir(dirPath, depth: relDepth)
                            {
                                enumerator.skipDescendants()
                            }
                            continue
                        }

                        let ext = url.pathExtension.lowercased()
                        guard ext == "md" || ext == "markdown",
                              name.lowercased() != "index.md",
                              !shouldSkipVocabularyEntry(name: name, isDirectory: false),
                              !DictationVocabularyExtractor.isSensitiveTextOrPath(url.path)
                        else { continue }
                        let size = vals?.fileSize ?? 0
                        guard size > 0, size <= 262_144 else { continue }
                        let canonicalPath = url.standardizedFileURL.path
                        guard seenFiles.insert(canonicalPath).inserted else { continue }
                        let modified = vals?.contentModificationDate ?? .distantPast
                        let focused = rootFocused || isUnderFocusRoot(canonicalPath)
                        candidates.append((url, modified, focused))
                    }
                }
            }

            candidates.sort { lhs, rhs in
                if lhs.isFocused != rhs.isFocused { return lhs.isFocused }
                if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
                return lhs.url.path < rhs.url.path
            }

            var focusedTexts: [String] = []
            var regularTexts: [String] = []
            for item in candidates.prefix(maxReadFiles) {
                guard Date() < overallDeadline else { break }
                guard allowed(item.url), item.url.resolvingSymlinksInPath().standardizedFileURL.path == item.url.path,
                      let data = try? Data(contentsOf: item.url, options: [.uncached]),
                      let rawText = String(data: data, encoding: .utf8),
                      !rawText.isEmpty, !DictationVocabularyExtractor.isSensitiveTextOrPath(rawText)
                else { continue }
                let clipped = String(rawText.prefix(12_000))
                if item.isFocused {
                    focusedTexts.append(clipped)
                } else {
                    regularTexts.append(clipped)
                }
            }
            return (focusedTexts, regularTexts)
        }
    }

    nonisolated static func discoveryHints(
        from snapshot: FileIndexSnapshot?,
        for root: DictationSourcePolicy.ApprovedRoot,
        limit: Int = 512
    ) -> [DictationSourceScanner.DiscoveryHint] {
        guard let snapshot, limit > 0, snapshot.entryCount > snapshot.rootCount else { return [] }
        let prefix = root.resolvedPath == "/" ? "/" : root.resolvedPath + "/"
        var items: [(path: String, modifiedAt: Date?)] = []
        items.reserveCapacity(min(limit, 128))
        for idx in snapshot.rootCount..<snapshot.entryCount where !snapshot.isDirectory(idx) {
            if items.count >= limit { break }
            let path = snapshot.path(of: idx)
            guard path.hasPrefix(prefix) else { continue }
            let modifiedAt = Date(timeIntervalSince1970: TimeInterval(snapshot.mtime[idx]))
            items.append((path: path, modifiedAt: modifiedAt))
        }
        return DictationSourceScanner.DiscoveryHint.fromHintedPaths(items, for: root, limit: limit)
    }

    private func configureWidgetManager() {
        extensionWidgetManager.onOpenPreferences = { [weak self] _, widgetID in
            self?.settingsCoordinator.showManageWidgets(configuring: widgetID)
        }
        extensionWidgetManager.onDeepLink = { [weak self] link in
            self?.extensionCoordinator.runDeepLink(link)
        }
        extensionWidgetManager.onShowHUD = { [weak self] message in
            self?.showMessage(message)
        }
        extensionWidgetManager.onConfirmAlert = { [weak self] alert in
            await self?.extensionCoordinator.confirmExtensionAlert(alert) ?? false
        }
        extensionWidgetManager.onOpenWith = { [weak self] fileName, appNames in
            await self?.extensionCoordinator.chooseOpenWithOption(
                fileName: fileName, appNames: appNames)
        }
        extensionWidgetManager.onClosePalette = { [weak self] clearRootSearch in
            if clearRootSearch { self?.palette.query = "" }
            self?.paletteCoordinator.hidePalette(restoreFocus: false)
        }
        extensionWidgetManager.onReopenPalette = { [weak self] in
            self?.paletteCoordinator.showPalette(mode: .launcher)
        }
        extensionWidgetManager.onPasteTarget = { [weak self] in
            self?.paletteCoordinator.targetApp
        }
        extensionWidgetManager.onApplicationURLs = { [weak self] in
            self?.extensionCoordinator.applicationURLs ?? []
        }
        extensionWidgetManager.onRunCommand = { [weak self] owner, command, arguments, fallbackText, launchType, launchContext in
            guard let self else { return }
            let entry = self.extensions.entry(for: command, in: owner)
            self.extensionCoordinator.runExtensionCommand(
                entry, arguments: arguments, fallbackText: fallbackText,
                launchType: launchType, launchContext: launchContext)
        }
        extensionWidgetManager.reconcile(slots: rootWidgetStore.visibleSlots())
    }

    func onLauncherShownForWidgets() {
        let slots = rootWidgetStore.visibleSlots()
        if slots.contains(where: { $0.descriptor == .builtIn(.nowPlaying) }) {
            if isLauncherObservingNowPlaying {
                nowPlayingService.refreshNow()
            } else {
                isLauncherObservingNowPlaying = true
                nowPlayingService.beginObserving()
            }
        } else if isLauncherObservingNowPlaying {
            isLauncherObservingNowPlaying = false
            nowPlayingService.endObserving()
        }
        if let weatherSlot = slots.first(where: { $0.descriptor == .builtIn(.weather) }) {
            let cityPref = rootWidgetStore.preference("city", for: weatherSlot.id)
            let effective = cityPref.isEmpty ? settings.weatherDefaultCity : cityPref
            _ = WeatherService.shared.resolveWidgetWeather(defaultCity: effective)
        }
        if settings.flightTrackerEnabled,
            let flightSlot = slots.first(where: { $0.descriptor == .builtIn(.flightTracker) })
        {
            let code = rootWidgetStore.preference("flightCode", for: flightSlot.id)
            _ = FlightTrackerService.shared.resolveWidgetFlight(code: code)
        }
        extensionWidgetManager.onLauncherShown(slots: slots)
    }

    func onLauncherHiddenForWidgets() {
        if isLauncherObservingNowPlaying {
            isLauncherObservingNowPlaying = false
            nowPlayingService.endObserving()
        }
        extensionWidgetManager.onLauncherHidden()
    }

    func configureSnippetFolder(
        isCreating: Bool,
        parentPath: String? = nil,
        folder: SnippetFolder? = nil
    ) async -> (name: String, metadata: SnippetFolderMetadata)? {
        await dialogs.configureSnippetFolder(
            isCreating: isCreating, parentPath: parentPath, folder: folder)
    }
}

extension ExtensionManager: ExtensionWidgetHostProvider {}
