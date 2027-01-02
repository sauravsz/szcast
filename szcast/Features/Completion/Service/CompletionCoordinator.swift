import AppKit
import Carbon.HIToolbox
import Foundation

/// Optional callback delivering snippet bodies into Rex / Claude Code prompts as typed text.
typealias RexTypedInsertHandler = @MainActor (
    _ text: InjectedText,
    _ target: InjectionTarget,
    _ keyword: String,
    _ deletionCount: Int
) -> Void

/// Orchestrates contextual completion triggering, privacy gating, popup UI, and text delivery.
@MainActor
@Observable
final class CompletionCoordinator {
    enum Pane: Equatable, Sendable {
        case sidebar
        case list
    }

    static let secureInputPausedMessage = "Completions paused by Secure Input"

    private(set) var isVisible = false
    private(set) var isSecureInputPaused = false
    private(set) var statusBanner: String?
    private(set) var emptyListHint: String?
    private(set) var activeTrigger = CompletionTriggerDetector.defaultTrigger
    private(set) var rawQuery = ""
    private(set) var parsedQuery = CompletionQuery.parse("")
    private(set) var selectedCategory: CompletionCategory = .manual
    private(set) var activePane: Pane = .list
    private(set) var selectedIndex = 0
    private(set) var detailFocused = false
    private(set) var detailScrollTick = 0
    private(set) var detailScrollDirection = 0
    private(set) var displayedMatches: [CompletionMatch] = []
    private(set) var appearance: CompletionAppearance = .init()
    private(set) var popupPosition: CompletionPopupPosition = .auto
    private(set) var effectiveConfig: CompletionResolvedConfig = .default
    private(set) var configWarnings: [String] = []
    private(set) var isRexBrowserMode = false
    private(set) var rexSearchFocused = false
    private(set) var activeRemoteHost: String?
    var rexHosts: [RexHostMapping] { effectiveConfig.rexHosts }
    private(set) var discoveredConfigFiles: [CompletionConfigDiscoveredFile] = []
    private(set) var customProviderSpecs: [CompletionProviderSpec] = []
    private(set) var activeProjectRootPath: String?
    private(set) var activeMainCheckoutPath: String?

    var visibleCategories: [CompletionCategory] {
        CompletionConfigEditor.orderedVisibleCategories(
            from: effectiveConfig,
            allowedSources: allowedSources)
    }

    var activeGlobalConfigURL: URL {
        if let global = discoveredConfigFiles.last(where: { $0.layer == .global && $0.prefix == .szcast }) {
            return global.url
        }
        if let tabtype = discoveredConfigFiles.last(where: { $0.layer == .global && $0.prefix == .tabtype }) {
            return tabtype.url
        }
        if let local = discoveredConfigFiles.last(where: { $0.layer == .globalLocal }) {
            return local.url
        }
        return CompletionConfigPaths.defaultGlobalJSONURL()
    }

    var editableGlobalJSONURL: URL {
        if let json = discoveredConfigFiles.last(where: {
            $0.layer == .global && $0.prefix == .szcast && $0.format == .json
        }) {
            return json.url
        }
        return CompletionConfigPaths.defaultGlobalJSONURL()
    }

    var isAccessibilityTrusted: Bool {
        accessibilityTrusted()
    }

    var selectedItem: CompletionItem? {
        guard displayedMatches.indices.contains(selectedIndex) else { return nil }
        return displayedMatches[selectedIndex].item
    }

    var showsDetailPane: Bool {
        detailFocused
            || (parsedQuery.mode == .empty
                && activePane == .list
                && !(selectedItem?.previewText.isEmpty ?? true))
    }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let injector: TextInjector
    @ObservationIgnored private let learningStore: BehaviorLearningStore
    @ObservationIgnored private let snippetsStore: SnippetsStore?
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let showMessage: @MainActor (String, DialogTone) -> Void
    @ObservationIgnored private let accessibilityTrusted: () -> Bool
    @ObservationIgnored private let secureEventInputEnabled: () -> Bool
    @ObservationIgnored private let currentTarget: @MainActor () -> InjectionTarget?
    @ObservationIgnored private let caretRectProvider: @MainActor (InjectionTarget?) -> CGRect?

    private struct ScanSignature: Equatable {
        let projectRootPath: String?
        let providers: [String]?
        let maxBranchAgeDays: Int?
        let fileInsertionMode: CompletionFileInsertionMode?
        let skillInsertionMode: CompletionSkillInsertionMode?
        let includePaths: [String]?
        let customProviders: [CompletionRawProviderConfig]
    }

    @ObservationIgnored private let triggerListener: CompletionTriggerListener
    @ObservationIgnored private let activeTap: CompletionActiveTap
    @ObservationIgnored private let configLoader: CompletionConfigLoader
    @ObservationIgnored private let terminalContextResolver: any TerminalContextResolving
    @ObservationIgnored private let projectScanner: CompletionProjectScanner
    @ObservationIgnored private let pathService: CompletionPathService
    @ObservationIgnored private let customRunner: CompletionCustomRunner
    @ObservationIgnored private let remoteSession: CompletionRemoteSession
    @ObservationIgnored private let onRexTypedInsert: RexTypedInsertHandler?
    @ObservationIgnored private let secureInputMonitor = SecureInputMonitor()
    @ObservationIgnored private var popupController: CompletionPopupController?
    @ObservationIgnored private var observers: [NotificationToken] = []

    @ObservationIgnored private var catalogItems: [CompletionItem] = []
    @ObservationIgnored private var projectItems: [CompletionItem] = []
    @ObservationIgnored private var customScanItems: [CompletionItem] = []
    @ObservationIgnored private var customProviders: [CompletionProviderSpec] = []
    @ObservationIgnored private var customProvidersByID: [String: CompletionProviderSpec] = [:]
    @ObservationIgnored private var customScopes: [String: CompletionSourceID] = [:]
    @ObservationIgnored private var customScopeIDs: [CompletionSourceID] = []
    @ObservationIgnored private var scanStatusBanner: String?
    @ObservationIgnored private var liveStatusBanner: String?
    @ObservationIgnored private var remoteStatusBanner: String?
    @ObservationIgnored private var activeRepoFiles: [String] = []
    @ObservationIgnored private var activeTerminalCWD: URL?
    @ObservationIgnored private var activeProjectRoot: URL?
    @ObservationIgnored private var explicitProjectRoot: URL?
    @ObservationIgnored private var paneRoute: RexPaneRoute = .local
    private var remoteSessionSpec: SSHRemoteSessionSpec? { paneRoute.sshSpec }
    @ObservationIgnored private var activeRemoteResult: CompletionRemoteFetchResult?
    @ObservationIgnored private var contextScanTask: Task<Void, Never>?
    @ObservationIgnored private var pathLookupTask: Task<Void, Never>?
    @ObservationIgnored private var liveProviderTask: Task<Void, Never>?
    @ObservationIgnored private var remoteFetchTask: Task<Void, Never>?
    @ObservationIgnored private var contextScanGeneration: UInt64 = 0
    @ObservationIgnored private var pathLookupGeneration: UInt64 = 0
    @ObservationIgnored private var liveProviderGeneration: UInt64 = 0
    @ObservationIgnored private var remoteFetchGeneration: UInt64 = 0
    @ObservationIgnored private var lastScanSignature: ScanSignature?
    @ObservationIgnored private var snippetRecordsByKey: [String: CompletionSnippetRecord] = [:]
    @ObservationIgnored private var snippetRecordsByID: [String: CompletionSnippetRecord] = [:]
    @ObservationIgnored private var allowedSources: Set<CompletionSourceID>?
    @ObservationIgnored private var activeTarget: InjectionTarget?
    @ObservationIgnored private var activeCaretRect: CGRect?

    init(
        settings: AppSettings,
        injector: TextInjector,
        learningStore: BehaviorLearningStore,
        snippetsStore: SnippetsStore? = nil,
        pasteboard: NSPasteboard = .general,
        showMessage: @escaping @MainActor (String, DialogTone) -> Void,
        accessibilityTrusted: @escaping () -> Bool = AXIsProcessTrusted,
        secureEventInputEnabled: @escaping () -> Bool = IsSecureEventInputEnabled,
        currentTarget: @escaping @MainActor () -> InjectionTarget? = { InjectionTarget.current() },
        caretRectProvider: @escaping @MainActor (InjectionTarget?) -> CGRect? = {
            DictationInsertionContext.focusedCaretRect(in: $0?.externalApp)
        },
        configLoader: CompletionConfigLoader = CompletionConfigLoader(),
        terminalContextResolver: any TerminalContextResolving = TerminalContextResolver(),
        projectScanner: CompletionProjectScanner = CompletionProjectScanner(),
        pathService: CompletionPathService = CompletionPathService(canReadProtectedFolder: { _ in true }),
        customRunner: CompletionCustomRunner = CompletionCustomRunner(),
        remoteSession: CompletionRemoteSession = CompletionRemoteSession(),
        onRexTypedInsert: RexTypedInsertHandler? = nil
    ) {
        self.settings = settings
        self.injector = injector
        self.learningStore = learningStore
        self.snippetsStore = snippetsStore
        self.pasteboard = pasteboard
        self.showMessage = showMessage
        self.accessibilityTrusted = accessibilityTrusted
        self.secureEventInputEnabled = secureEventInputEnabled
        self.currentTarget = currentTarget
        self.caretRectProvider = caretRectProvider
        self.configLoader = configLoader
        self.terminalContextResolver = terminalContextResolver
        self.projectScanner = projectScanner
        self.pathService = pathService
        self.customRunner = customRunner
        self.remoteSession = remoteSession
        self.onRexTypedInsert = onRexTypedInsert

        let listener = CompletionTriggerListener(
            trigger: settings.contextualCompletionTrigger,
            accessibilityTrusted: accessibilityTrusted,
            secureEventInputEnabled: secureEventInputEnabled)
        self.triggerListener = listener

        self.activeTap = CompletionActiveTap()

        activeTap.setHandlers(
            onAction: { [weak self] action in
                self?.handleKeyAction(action)
            },
            onSecureInputActivated: { [weak self] in
                self?.handleSecureInputActivated()
            })
        listener.onTrigger = { [weak self] trigger in
            self?.handleTrigger(trigger)
        }
        listener.onOutsideClick = { [weak self] location in
            self?.handleOutsideClick(location)
        }
        listener.onTapDisabled = { [weak self] in
            self?.dismiss()
        }
        secureInputMonitor.onChange = { [weak self] active in
            self?.handleSecureInputChanged(active)
        }
        configLoader.onChange = { [weak self] result in
            self?.applyConfigResult(result)
        }
    }

    isolated deinit {
        stop()
    }

    func start() {
        guard settings.contextualCompletionEnabled else {
            stop()
            return
        }
        configLoader.onChange = { [weak self] result in
            self?.applyConfigResult(result)
        }
        configLoader.start()
        if let result = configLoader.lastResult {
            applyConfigResult(result)
        } else {
            syncEffectiveTrigger()
        }
        secureInputMonitor.start()
        handleSecureInputChanged(secureInputMonitor.isActive || secureEventInputEnabled())
        installObserversIfNeeded()
        if let snippetsStore {
            Task { await snippetsStore.start() }
        }
        _ = triggerListener.start()
    }

    var isListenerRunning: Bool {
        triggerListener.isRunning
    }

    func stop() {
        cancelAsyncTasks()
        customRunner.cancelActiveProcesses()
        dismiss()
        activeTap.disable()
        triggerListener.stop()
        configLoader.onChange = nil
        configLoader.stop()
        popupController?.close()
        popupController = nil
        observers.removeAll()
        secureInputMonitor.onChange = nil
        isSecureInputPaused = false
        catalogItems = []
        projectItems = []
        customScanItems = []
        activeRepoFiles = []
        activeTerminalCWD = nil
        activeProjectRoot = nil
        explicitProjectRoot = nil
        activeProjectRootPath = nil
        activeMainCheckoutPath = nil
        lastScanSignature = nil
        scanStatusBanner = nil
        liveStatusBanner = nil
        remoteStatusBanner = nil
        emptyListHint = nil
        statusBanner = nil
    }

    /// Opens the completion popup in "Browse Snippets in Rex" mode with optional target host.
    func openRexBrowser(host: String? = nil) {
        guard settings.contextualCompletionEnabled, accessibilityTrusted() else { return }
        if secureInputMonitor.isActive || secureEventInputEnabled() {
            setSecureInputPaused(true)
            return
        }
        setSecureInputPaused(false)

        let target = currentTarget()
        if let app = target?.externalApp {
            guard !DictationVocabularyExtractor.isSensitiveApp(
                bundleID: app.bundleIdentifier,
                appName: app.localizedName)
            else { return }
            let meta = AccessibilityText.focusedWindowMetadata(for: app)
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(meta.windowTitle),
                !DictationVocabularyExtractor.isSensitiveTextOrPath(meta.documentURL)
            else { return }
            guard !DictationInsertionContext.isFocusedFieldSecure(in: target) else { return }
        }

        if isVisible { dismiss() } else { cancelAsyncTasks() }
        let trimmed = host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needsProbe = Self.isRexApp(target?.externalApp) || !trimmed.isEmpty
        setPaneRoute(needsProbe ? .unavailable : .local)
        isRexBrowserMode = true
        rexSearchFocused = false
        activeTarget = target
        activeCaretRect = caretRectProvider(target)
        activeTrigger = effectiveConfig.trigger ?? settings.contextualCompletionTrigger
        rawQuery = ""
        parsedQuery = CompletionQuery.parse("")
        let categories = visibleCategories
        selectedCategory = categories.contains(.manual) ? .manual : (categories.first ?? .manual)
        activePane = .list
        selectedIndex = 0
        detailFocused = false
        detailScrollTick = 0
        detailScrollDirection = 0

        var hasInvalidExplicitHost = false
        if !trimmed.isEmpty {
            if let mapped = RexHostMapping.match(server: trimmed, in: rexHosts) {
                let tokens = mapped.ssh.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if case .accepted(let spec) = CompletionRemoteProtocol.classifySSHSession(args: tokens) {
                    setPaneRoute(.remote(spec))
                } else {
                    hasInvalidExplicitHost = true
                }
            } else if case .accepted(let spec) = CompletionRemoteProtocol.classifySSHSession(args: [trimmed]) {
                setPaneRoute(.remote(spec))
            } else {
                hasInvalidExplicitHost = true
            }
        }
        if hasInvalidExplicitHost {
            // Invalid explicit host must never fall back to local laptop files or pinned project root.
            remoteStatusBanner = "Could not resolve Rex host “\(trimmed)”."
            syncStatusBanner()
        }

        popupPosition = effectiveConfig.popupPosition(
            forBundleID: target?.externalApp?.bundleIdentifier)
        appearance = effectiveConfig.appearance
        rebuildCatalog(forBundleID: target?.externalApp?.bundleIdentifier)
        refreshMatches()

        let controller = ensurePopupController()
        controller.show(
            position: popupPosition,
            caretRect: activeCaretRect,
            appearance: appearance,
            showDetail: showsDetailPane)
        isVisible = true
        triggerListener.isPopupActive = true
        syncActiveTapRouting()
        activeTap.enable()

        if let spec = remoteSessionSpec {
            scheduleRemoteFetch(spec: spec, cwd: nil, forceRescan: false)
        } else if !hasInvalidExplicitHost {
            scheduleContextRefresh(for: target?.externalApp)
        }
    }

    func setProjectRoot(_ root: URL?) {
        let normalized = root?.resolvingSymlinksInPath().standardizedFileURL
        explicitProjectRoot = normalized
        guard paneRoute == .local else { return }
        activeProjectRoot = normalized
        activeProjectRootPath = activeProjectRoot?.path
        updateProjectConfig(normalized)
        scheduleProjectScan(
            projectRoot: activeProjectRoot,
            bundleID: activeTarget?.externalApp?.bundleIdentifier)
    }

    func reloadConfig() {
        configLoader.reload()
    }

    @discardableResult
    func saveGlobalJSON(
        _ transform: (Data?) throws -> Data
    ) -> Result<Void, CompletionConfigEditorError> {
        guard !effectiveConfig.isGlobalReadOnlyInGUI else {
            return .failure(.readOnlyTOMLActive)
        }
        let targetURL = editableGlobalJSONURL
        let existingData = try? Data(contentsOf: targetURL)
        do {
            let updated = try transform(existingData)
            try CompletionConfigEditor.writeAtomically(updated, to: targetURL)
            reloadConfig()
            return .success(())
        } catch let error as CompletionConfigEditorError {
            return .failure(error)
        } catch {
            return .failure(.invalidExistingJSON(error.localizedDescription))
        }
    }

    func ensureGlobalJSONConfigFile() -> Result<URL, CompletionConfigEditorError> {
        guard !effectiveConfig.isGlobalReadOnlyInGUI else {
            return .failure(.readOnlyTOMLActive)
        }
        let targetURL = editableGlobalJSONURL
        if FileManager.default.fileExists(atPath: targetURL.path) {
            return .success(targetURL)
        }
        do {
            let starter = try CompletionConfigEditor.starterJSONData(trigger: activeTrigger)
            try CompletionConfigEditor.writeAtomically(starter, to: targetURL)
            reloadConfig()
            return .success(targetURL)
        } catch let error as CompletionConfigEditorError {
            return .failure(error)
        } catch {
            return .failure(.invalidExistingJSON(error.localizedDescription))
        }
    }

    func applySettings() {
        guard settings.contextualCompletionEnabled else {
            stop()
            return
        }
        syncEffectiveTrigger()
        secureInputMonitor.onChange = { [weak self] active in
            self?.handleSecureInputChanged(active)
        }
        start()
    }

    func selectCategory(_ category: CompletionCategory) {
        selectedCategory = category
        activePane = .list
        selectedIndex = 0
        detailFocused = false
        refreshMatches()
        syncActiveTapRouting()
        updatePopupFrameIfVisible()
    }

    func acceptItem(_ item: CompletionItem) {
        if let idx = displayedMatches.firstIndex(where: { $0.item.id == item.id }) {
            selectedIndex = idx
        }
        acceptSelected()
    }

    func dismiss() {
        cancelAsyncTasks()
        activeTap.disable()
        triggerListener.isPopupActive = false
        popupController?.hide()
        isVisible = false
        rawQuery = ""
        parsedQuery = CompletionQuery.parse("")
        selectedIndex = 0
        detailFocused = false
        activePane = .list
        activeTarget = nil
        activeCaretRect = nil
        activeTerminalCWD = nil
        liveStatusBanner = nil
        emptyListHint = nil
        isRexBrowserMode = false
        rexSearchFocused = false
        setPaneRoute(.local)
    }

    private func handleTrigger(_ trigger: String) {
        guard settings.contextualCompletionEnabled, accessibilityTrusted() else { return }
        if secureInputMonitor.isActive || secureEventInputEnabled() {
            setSecureInputPaused(true)
            return
        }
        setSecureInputPaused(false)

        let target = currentTarget()
        if let app = target?.externalApp {
            guard !DictationVocabularyExtractor.isSensitiveApp(
                bundleID: app.bundleIdentifier,
                appName: app.localizedName)
            else { return }
            let meta = AccessibilityText.focusedWindowMetadata(for: app)
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(meta.windowTitle),
                !DictationVocabularyExtractor.isSensitiveTextOrPath(meta.documentURL)
            else { return }
            guard !DictationInsertionContext.isFocusedFieldSecure(in: target) else { return }
        }

        // Hide the previous project's files while the focused Rex pane is being identified.
        setPaneRoute(Self.isRexApp(target?.externalApp) ? .unavailable : .local)
        activeTarget = target
        activeCaretRect = caretRectProvider(target)
        activeTrigger = trigger
        rawQuery = ""
        parsedQuery = CompletionQuery.parse("")
        let categories = visibleCategories
        selectedCategory = categories.contains(.manual) ? .manual : (categories.first ?? .manual)
        activePane = .list
        selectedIndex = 0
        detailFocused = false
        detailScrollTick = 0
        detailScrollDirection = 0

        popupPosition = effectiveConfig.popupPosition(
            forBundleID: target?.externalApp?.bundleIdentifier)
        appearance = effectiveConfig.appearance
        rebuildCatalog(
            forBundleID: target?.externalApp?.bundleIdentifier,
            appName: target?.externalApp?.localizedName)
        refreshMatches()

        let controller = ensurePopupController()
        controller.show(
            position: popupPosition,
            caretRect: activeCaretRect,
            appearance: appearance,
            showDetail: showsDetailPane)
        isVisible = true
        triggerListener.isPopupActive = true
        syncActiveTapRouting()
        if !activeTap.enable() {
            dismiss()
            showMessage("Couldn't start contextual completion keyboard hook. Check Accessibility access.", .danger)
            return
        }
        scheduleContextRefresh(for: target?.externalApp)
    }

    private func handleOutsideClick(_ screenPoint: CGPoint) {
        guard isVisible, let controller = popupController else { return }
        if !controller.panelFrame.contains(screenPoint) {
            dismiss()
        }
    }

    private func handleSecureInputActivated() {
        setSecureInputPaused(true)
        dismiss()
    }

    private func handleSecureInputChanged(_ active: Bool) {
        setSecureInputPaused(active)
        if active {
            triggerListener.resetBuffer()
            if isVisible {
                dismiss()
            }
        }
    }

    private func setSecureInputPaused(_ paused: Bool) {
        isSecureInputPaused = paused
        syncStatusBanner()
    }

    private func syncStatusBanner() {
        if isSecureInputPaused {
            statusBanner = Self.secureInputPausedMessage
        } else {
            statusBanner = liveStatusBanner ?? remoteStatusBanner ?? scanStatusBanner
        }
    }

    private func handleKeyAction(_ action: CompletionKeyAction) {
        guard isVisible else { return }
        switch action {
        case .accept:
            acceptSelected()
        case .moveSelection(let delta):
            moveSelection(delta)
        case .focusSidebar:
            activePane = .sidebar
            syncActiveTapRouting()
            updatePopupFrameIfVisible()
        case .focusList:
            activePane = .list
            syncActiveTapRouting()
            updatePopupFrameIfVisible()
        case .toggleDetailFocus:
            detailFocused.toggle()
            syncActiveTapRouting()
            updatePopupFrameIfVisible()
        case .scrollDetail(let delta):
            detailScrollDirection = delta
            detailScrollTick &+= 1
        case .dismissOrBack:
            if detailFocused {
                detailFocused = false
                syncActiveTapRouting()
                updatePopupFrameIfVisible()
            } else if isRexBrowserMode && !rawQuery.isEmpty {
                rawQuery = ""
                rexSearchFocused = false
                queryDidChange()
            } else {
                dismiss()
            }
        case .copyRaw:
            copyRaw()
        case .saveSnippet:
            saveSnippet()
        case .openURL:
            openURL()
        case .rescan:
            rescan()
        case .deleteBackward:
            if rawQuery.isEmpty {
                if isRexBrowserMode && rexSearchFocused {
                    rexSearchFocused = false
                } else {
                    dismiss()
                }
            } else {
                rawQuery.removeLast()
                queryDidChange()
            }
        case .appendText(let chunk):
            if isRexBrowserMode && rawQuery.isEmpty && chunk == "/" && !rexSearchFocused {
                rexSearchFocused = true
                return
            }
            rawQuery.append(chunk)
            queryDidChange()
        case .passThroughAndDismiss:
            dismiss()
        case .passThrough:
            break
        }
    }

    private func moveSelection(_ delta: Int) {
        if activePane == .sidebar && parsedQuery.mode == .empty {
            let all = visibleCategories
            guard let current = all.firstIndex(of: selectedCategory), !all.isEmpty else { return }
            let next = (current + delta + all.count) % all.count
            selectedCategory = all[next]
            selectedIndex = 0
            refreshMatches()
            updatePopupFrameIfVisible()
            return
        }
        guard !displayedMatches.isEmpty else { return }
        let count = displayedMatches.count
        selectedIndex = (selectedIndex + delta % count + count) % count
        updatePopupFrameIfVisible()
    }

    private func queryDidChange() {
        parsedQuery = CompletionQuery.parse(rawQuery, customScopes: customScopes)
        selectedIndex = 0
        activePane = .list
        detailFocused = false
        refreshMatches()
        syncActiveTapRouting()
        updatePopupFrameIfVisible()
    }

    private func refreshMatches() {
        let snapshot = learningStore.snapshot(for: .contextualCompletion)
        let context = LearningContext.capture(frontmostBundleID: activeTarget?.externalApp?.bundleIdentifier)

        if !parsedQuery.isTypingPath {
            cancelPathLookup()
        }

        let isLiveCustomScope: Bool
        if case .scoped(let source, _, _) = parsedQuery.mode,
            case .custom(let id) = source,
            customProvidersByID[id]?.mode == .live
        {
            isLiveCustomScope = true
        } else {
            isLiveCustomScope = false
        }
        if !isLiveCustomScope {
            cancelLiveProvider()
            if liveStatusBanner != nil || emptyListHint != nil {
                liveStatusBanner = nil
                emptyListHint = nil
                syncStatusBanner()
            }
        }

        switch parsedQuery.mode {
        case .empty:
            let items: [CompletionItem]
            if visibleCategories.isEmpty {
                items = []
            } else if selectedCategory == .recent {
                if let allowedSources, !allowedSources.contains(.recent) {
                    items = []
                } else {
                    items = catalogItems.filter {
                        $0.isRecordableInLearning
                            && isSourceAllowed($0.source)
                            && snapshot.items[$0.id] != nil
                    }
                }
            } else if selectedCategory == .git {
                let gitAggregateAllowed = isSourceAllowed(.git)
                items = catalogItems.filter { item in
                    switch item.source {
                    case .git, .branch, .tag, .remote:
                        gitAggregateAllowed || isSourceAllowed(item.source)
                    default:
                        false
                    }
                }
            } else {
                let categorySources = Set(selectedCategory.sourceIDs)
                items = catalogItems.filter {
                    categorySources.contains($0.source) && isSourceAllowed($0.source)
                }
            }
            displayedMatches = CompletionFuzzyRanker.rank(
                items: items,
                query: "",
                learningSnapshot: snapshot,
                context: context)
        case .cheatSheet:
            displayedMatches = CompletionItem.cheatSheetItems.map {
                CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
            }
        case .scopePicker(let filter):
            displayedMatches = CompletionItem.scopePickerItems(
                filter: filter,
                customScopes: customScopeIDs
            ).map {
                CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
            }
        case .scoped(let source, let scopedQuery, _):
            if case .custom(let id) = source,
                let provider = customProvidersByID[id],
                provider.mode == .live
            {
                refreshLiveProviderMatches(provider: provider, query: scopedQuery)
                return
            }
            let scopedItems: [CompletionItem]
            if source == .git {
                scopedItems = isSourceAllowed(.git)
                    ? catalogItems.filter {
                        $0.source == .git || $0.source == .branch || $0.source == .tag || $0.source == .remote
                    }
                    : []
            } else {
                scopedItems = isSourceAllowed(source)
                    ? catalogItems.filter { $0.source == source }
                    : []
            }
            displayedMatches = CompletionFuzzyRanker.rank(
                items: scopedItems,
                query: scopedQuery,
                learningSnapshot: snapshot,
                context: context,
                caseSensitive: effectiveConfig.caseSensitive ?? false)
        case .literalAt(let literal):
            let allowedItems = allowedSources == nil
                ? catalogItems
                : catalogItems.filter { isSourceAllowed($0.source) }
            displayedMatches = CompletionFuzzyRanker.filterLiteralAt(
                items: allowedItems,
                literalQuery: literal,
                caseSensitive: effectiveConfig.caseSensitive ?? false)
        case .path(let rawPath, let prefix):
            refreshPathMatches(rawPath: rawPath, prefix: prefix)
        case .search(let term):
            let filteredItems = allowedSources == nil
                ? catalogItems
                : catalogItems.filter {
                    if isSourceAllowed($0.source) { return true }
                    return isSourceAllowed(.git)
                        && ($0.source == .branch || $0.source == .tag || $0.source == .remote)
                }
            displayedMatches = CompletionFuzzyRanker.rank(
                items: filteredItems,
                query: term,
                learningSnapshot: snapshot,
                context: context,
                caseSensitive: effectiveConfig.caseSensitive ?? false)
        }

        if selectedIndex >= displayedMatches.count {
            selectedIndex = max(0, displayedMatches.count - 1)
        }
    }

    private func acceptSelected() {
        guard let item = selectedItem else {
            dismiss()
            return
        }

        switch item.kind {
        case .scopePicker:
            let scopeToken = item.key.hasPrefix("@") ? item.key : "@\(item.key)"
            rawQuery = "\(scopeToken) "
            queryDidChange()
        case .cheatSheet:
            dismiss()
        case .text, .url:
            if isRexBrowserMode && item.isURL {
                openURL()
                return
            }
            let record = snippetRecordsByID[item.id]
            let rawTemplate = record?.rawTemplate ?? item.insertionText
            let needsClipboard = CompletionTemplate.referencesClipboard(
                rawTemplate,
                snippets: snippetRecordsByKey,
                rootKey: record?.key)
            let clipboardSnapshot = needsClipboard ? safeClipboardString() : nil
            if rawTemplate.trimmingCharacters(in: .whitespacesAndNewlines) == "{{clipboard}}",
                clipboardSnapshot == nil
            {
                dismiss()
                showMessage("Clipboard item is concealed or empty.", .neutral)
                return
            }

            let now = Date()
            let context = CompletionTemplate.Context(now: now, clipboard: { clipboardSnapshot })
            let expansion = CompletionTemplate.expand(
                rawTemplate,
                snippets: snippetRecordsByKey,
                context: context,
                rootKey: record?.key)
            var textToInsert = expansion.text
            var cursorOffset = expansion.cursorOffsetFromEnd ?? item.cursorOffsetFromEnd
            if record?.isStoredSnippet == true,
                textToInsert.contains("{"),
                !textToInsert.contains("{{")
            {
                let legacyContext = SnippetTemplateEngine.ExpansionContext(
                    clipboard: clipboardSnapshot ?? "",
                    selection: "",
                    now: now,
                    calendar: context.calendar,
                    locale: context.locale,
                    timeZone: context.timeZone)
                let legacy = SnippetTemplateEngine.expand(text: textToInsert, context: legacyContext)
                textToInsert = legacy.text
                if cursorOffset == nil {
                    cursorOffset = legacy.cursorOffsetFromEnd
                }
            }

            deliverAcceptedItem(
                item,
                text: textToInsert,
                cursorOffsetFromEnd: cursorOffset,
                rawTemplate: rawTemplate,
                containsClipboardReference: needsClipboard)
        case .path:
            deliverAcceptedItem(
                item,
                text: item.insertionText,
                cursorOffsetFromEnd: item.cursorOffsetFromEnd,
                rawTemplate: item.insertionText,
                containsClipboardReference: false)
        case .permission:
            if item.id.hasPrefix("path:permission:") {
                dismiss()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                    NSWorkspace.shared.open(url)
                }
                showMessage("Grant Files & Folders access in System Settings.", .neutral)
            } else {
                dismiss()
            }
        }
    }

    private func deliverAcceptedItem(
        _ item: CompletionItem,
        text: String,
        cursorOffsetFromEnd: Int?,
        rawTemplate: String,
        containsClipboardReference: Bool
    ) {
        let target = activeTarget
        let trigger = activeTrigger
        let querySnapshot = parsedQuery.searchTerm
        let injected = InjectedText(text, cursorOffsetFromEnd: cursorOffsetFromEnd)
        let deletionCount = isRexBrowserMode
            ? 0
            : CompletionQuery.totalDeletionLength(
                trigger: trigger,
                rawQuery: rawQuery,
                consumeTypedQuery: true)

        dismiss()

        if item.isRecordableInLearning {
            let context = LearningContext.capture(
                frontmostBundleID: target?.externalApp?.bundleIdentifier)
            learningStore.recordInteraction(
                scope: .contextualCompletion,
                itemKey: item.id,
                query: querySnapshot.isEmpty ? nil : querySnapshot,
                signal: .paste,
                path: item.filePath,
                context: context)
        }

        if item.kind == .text, let target, Self.isRexApp(target.externalApp), let onRexTypedInsert {
            let isProviderOutput: Bool
            if case .custom = item.source {
                isProviderOutput = true
            } else {
                isProviderOutput = false
            }
            let mode = CompletionRemoteProtocol.classifyRexDeliveryMode(
                isProviderOutput: isProviderOutput,
                rawTemplate: rawTemplate,
                containsClipboardReference: containsClipboardReference,
                expandedText: text)
            if mode == .typedText {
                onRexTypedInsert(injected, target, trigger, deletionCount)
                return
            }
        }

        injector.deliver(
            injected,
            target: target,
            expectedKeyword: trigger,
            keywordLength: deletionCount,
            automaticGeneration: nil)
    }

    private func copyRaw() {
        guard let item = selectedItem else { return }
        let rawTemplate = snippetRecordsByID[item.id]?.rawTemplate ?? item.insertionText
        pasteboard.clearContents()
        pasteboard.setString(rawTemplate, forType: .string)
        showMessage("Copied raw template for \(item.label).", .success)
    }

    private func openURL() {
        guard let item = selectedItem, item.isURL else { return }
        let record = snippetRecordsByID[item.id]
        guard let rawURL = record?.url ?? item.url else { return }
        let needsClipboard = CompletionTemplate.referencesClipboard(
            rawURL,
            snippets: snippetRecordsByKey,
            rootKey: record?.key)
        let clipboardSnapshot = needsClipboard ? safeClipboardString() : nil
        let context = CompletionTemplate.Context(now: Date(), clipboard: { clipboardSnapshot })
        let expanded = CompletionTemplate.expand(
            rawURL,
            snippets: snippetRecordsByKey,
            context: context,
            rootKey: record?.key
        ).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CompletionSnippetRecord.isAllowedURLScheme(expanded),
            let url = URL(string: expanded)
        else { return }
        dismiss()
        NSWorkspace.shared.open(url)
    }

    private func saveSnippet() {
        guard let item = selectedItem,
            item.kind == .text || item.kind == .url,
            !item.isSensitive
        else { return }
        let record = snippetRecordsByID[item.id]
        if record?.isStoredSnippet == true || item.id.hasPrefix("stored:") {
            showMessage("Already saved in your snippets.", .neutral)
            return
        }
        guard let snippetsStore else {
            showMessage("Snippet store is unavailable.", .neutral)
            return
        }
        let rawTemplate = record?.rawTemplate ?? item.insertionText
        let label = item.label
        let snippet = Snippet(name: label, text: rawTemplate, keyword: item.key, isEnabled: true)
        Task { @MainActor [weak self] in
            do {
                await snippetsStore.start()
                try await snippetsStore.create(snippet)
                guard let self else { return }
                self.rebuildCatalog(
                    forBundleID: self.activeTarget?.externalApp?.bundleIdentifier,
                    appName: self.activeTarget?.externalApp?.localizedName)
                if self.isVisible {
                    self.refreshMatches()
                }
                self.showMessage("Saved \"\(label)\" as a snippet.", .success)
            } catch {
                self?.showMessage("Couldn't save \"\(label)\": \(error.localizedDescription)", .danger)
            }
        }
    }

    private func rescan() {
        reloadConfig()
        if let spec = remoteSessionSpec {
            scheduleRemoteFetch(spec: spec, cwd: activeRemoteResult?.cwd, forceRescan: true)
        } else if let app = activeTarget?.externalApp {
            scheduleContextRefresh(for: app, forceRescan: true)
        } else {
            scheduleProjectScan(projectRoot: activeProjectRoot, bundleID: nil, forceRescan: true)
        }
        if case .scoped(let source, _, _) = parsedQuery.mode,
            case .custom(let id) = source,
            customProvidersByID[id]?.mode == .live,
            isVisible
        {
            refreshMatches()
        }
        if configWarnings.isEmpty {
            showMessage("Reloaded completion configuration.", .success)
        } else {
            showMessage("Reloaded config with \(configWarnings.count) warning(s).", .neutral)
        }
    }

    private func updateProjectConfig(_ root: URL?, allowDismiss: Bool = true) {
        if let result = configLoader.setProjectRoot(root) {
            applyConfigResult(result, rescan: false, allowDismiss: allowDismiss)
        }
    }

    private func applyConfigResult(
        _ result: CompletionConfigLoadResult,
        rescan: Bool = true,
        allowDismiss: Bool = true
    ) {
        // Do not let a pending Rex lookup or an open popup use an obsolete host mapping.
        if allowDismiss, effectiveConfig.rexHosts != result.config.rexHosts,
            isRexBrowserMode || Self.isRexApp(activeTarget?.externalApp)
        {
            dismiss()
        }
        effectiveConfig = result.config
        discoveredConfigFiles = result.discoveredFiles
        activeMainCheckoutPath = result.mainCheckoutRoot?.path
        activeProjectRootPath = result.projectRoot?.path
        let validation = CompletionProviderSpec.validateMerged(effectiveConfig.customProviders)
        customProviders = validation.providers
        customProviderSpecs = validation.providers
        customProvidersByID = Dictionary(uniqueKeysWithValues: validation.providers.map { ($0.id, $0) })
        var scopes: [String: CompletionSourceID] = [:]
        var scopeIDs: [CompletionSourceID] = []
        scopeIDs.reserveCapacity(validation.providers.count)
        for spec in validation.providers {
            scopes[spec.id] = spec.sourceID
            scopes[spec.scope] = spec.sourceID
            scopeIDs.append(spec.sourceID)
        }
        customScopes = scopes
        customScopeIDs = scopeIDs

        configWarnings = result.warnings.map(\.formatted) + validation.warnings
        allowedSources = effectiveConfig.allowedSourceIDs(customScopes: customScopes)
        let allowedCustomIDs = Set(validation.providers.filter { isSourceAllowed($0.sourceID) }.map(\.id))
        customScanItems = customScanItems.filter { item in
            if case .custom(let id) = item.source {
                return allowedCustomIDs.contains(id) && customProvidersByID[id]?.mode == .scan
            }
            return false
        }
        let runner = customRunner
        let allowedSnapshot = allowedSources
        Task {
            await runner.pruneCache(allowedSources: allowedSnapshot)
        }

        appearance = effectiveConfig.appearance
        popupPosition = effectiveConfig.popupPosition(
            forBundleID: activeTarget?.externalApp?.bundleIdentifier)
        syncEffectiveTrigger()

        let categories = visibleCategories
        if !categories.isEmpty, !categories.contains(selectedCategory) {
            selectedCategory = categories[0]
        }

        if isVisible {
            parsedQuery = CompletionQuery.parse(rawQuery, customScopes: customScopes)
            rebuildCatalog(forBundleID: activeTarget?.externalApp?.bundleIdentifier)
            refreshMatches()
            updatePopupFrameIfVisible()
            if rescan, paneRoute == .local, currentScanSignature(projectRoot: activeProjectRoot) != lastScanSignature {
                scheduleProjectScan(
                    projectRoot: activeProjectRoot,
                    bundleID: activeTarget?.externalApp?.bundleIdentifier)
            }
        }
    }

    private func syncEffectiveTrigger() {
        let rawTrigger = effectiveConfig.trigger ?? settings.contextualCompletionTrigger
        let normalized = CompletionTriggerDetector.normalizeTrigger(rawTrigger)
        if normalized != activeTrigger {
            activeTrigger = normalized
            triggerListener.updateTrigger(normalized)
        }
    }

    private func isSourceAllowed(_ source: CompletionSourceID) -> Bool {
        guard let allowedSources else { return true }
        return allowedSources.contains(source)
    }

    private func rebuildCatalog(forBundleID bundleID: String?, appName: String? = nil) {
        let storedSnippets = snippetsStore.map {
            CompletionTemplate.bridgeStoredSnippets($0.snippets, folders: $0.folders)
        } ?? []
        let configSnippets = effectiveConfig.snippets(
            forBundleID: bundleID,
            appName: appName ?? activeTarget?.externalApp?.localizedName,
            includeProject: paneRoute == .local)
        // Precedence: built-ins < SnippetsStore < config global/project < config app_snippets[bundleID].
        let userSnippets = CompletionConfig.mergeSnippets(base: storedSnippets, overlay: configSnippets)
        let catalog = CompletionTemplate.mergedCatalog(userSnippets: userSnippets)
        snippetRecordsByKey = catalog.byKey
        snippetRecordsByID = Dictionary(uniqueKeysWithValues: catalog.ordered.map { ($0.id, $0) })

        var merged = catalog.ordered.map { $0.toCompletionItem() }
        if paneRoute != .local {
            if let remote = activeRemoteResult {
                catalogItems = CompletionRemoteSession.mergeLocality(
                    localItems: merged,
                    remoteResult: remote)
            } else {
                catalogItems = merged.filter { CompletionRemoteSession.isLocalUserItem($0) }
            }
            return
        }
        var seenIDs = Set(merged.map(\.id))
        for item in projectItems where seenIDs.insert(item.id).inserted {
            merged.append(item)
        }
        for item in customScanItems where seenIDs.insert(item.id).inserted {
            merged.append(item)
        }
        catalogItems = merged
    }

    private func currentScanSignature(projectRoot: URL?) -> ScanSignature {
        ScanSignature(
            projectRootPath: projectRoot?.standardizedFileURL.path,
            providers: effectiveConfig.providers,
            maxBranchAgeDays: effectiveConfig.maxBranchAgeDays,
            fileInsertionMode: effectiveConfig.fileInsertionMode,
            skillInsertionMode: effectiveConfig.skillInsertionMode,
            includePaths: effectiveConfig.includePaths,
            customProviders: effectiveConfig.customProviders)
    }

    private func cancelAsyncTasks() {
        contextScanTask?.cancel()
        contextScanTask = nil
        contextScanGeneration &+= 1
        cancelRemoteFetch()
        cancelPathLookup()
        cancelLiveProvider()
    }

    private func cancelRemoteFetch() {
        remoteFetchTask?.cancel()
        remoteFetchTask = nil
        remoteFetchGeneration &+= 1
    }

    private func setPaneRoute(_ route: RexPaneRoute) {
        cancelRemoteFetch()
        paneRoute = route
        activeRemoteHost = route.sshSpec?.host
        activeRemoteResult = nil
        remoteStatusBanner = nil
        defer { syncStatusBanner() }
        guard route != .local else { return }

        cancelPathLookup()
        cancelLiveProvider()
        activeTerminalCWD = nil
        activeProjectRootPath = nil
        activeMainCheckoutPath = nil
        scanStatusBanner = nil
        liveStatusBanner = nil
        projectItems = []
        customScanItems = []
        activeRepoFiles = []
        activeProjectRoot = nil
        lastScanSignature = nil
        updateProjectConfig(nil, allowDismiss: false)
    }

    private func scheduleRemoteFetch(
        spec: SSHRemoteSessionSpec,
        cwd: String?,
        forceRescan: Bool
    ) {
        cancelRemoteFetch()
        let generation = remoteFetchGeneration
        let session = remoteSession
        let bundleID = activeTarget?.externalApp?.bundleIdentifier
        let appName = activeTarget?.externalApp?.localizedName
        let allowed = allowedSources?.map(\.id).sorted()
        let request = CompletionRemoteRequest(
            cwd: cwd,
            query: "",
            mode: .scan,
            allowedSources: allowed,
            maxItems: CompletionRemoteProtocol.maxItemsPerResponse,
            maxBranchAgeDays: effectiveConfig.maxBranchAgeDays,
            fileInsertionMode: effectiveConfig.fileInsertionMode?.rawValue,
            caseSensitive: effectiveConfig.caseSensitive ?? false,
            appBundleID: bundleID,
            appName: appName)

        remoteFetchTask = Task { [weak self] in
            let result = await session.fetch(spec: spec, request: request, forceRescan: forceRescan)
            guard !Task.isCancelled,
                let self,
                self.remoteFetchGeneration == generation,
                self.remoteSessionSpec?.normalizedHostKey == spec.normalizedHostKey
            else { return }

            self.activeRemoteResult = result
            self.activeRepoFiles = result.repoFiles
            self.remoteStatusBanner = result.statusBanner
            self.syncStatusBanner()
            self.rebuildCatalog(forBundleID: bundleID)
            if self.isVisible {
                self.refreshMatches()
                self.updatePopupFrameIfVisible()
            }
        }
    }

    private func cancelPathLookup() {
        pathLookupTask?.cancel()
        pathLookupTask = nil
        pathLookupGeneration &+= 1
    }

    private func cancelLiveProvider() {
        liveProviderTask?.cancel()
        liveProviderTask = nil
        liveProviderGeneration &+= 1
    }

    private func scheduleContextRefresh(for app: NSRunningApplication?, forceRescan: Bool = false) {
        contextScanTask?.cancel()
        contextScanGeneration &+= 1
        let generation = contextScanGeneration
        let resolver = terminalContextResolver
        let remote = remoteSession
        let descriptor = app.map(TerminalAppDescriptor.init(app:))
        let bundleID = descriptor?.bundleID
        let documentURL = app.flatMap { AccessibilityText.focusedWindowMetadata(for: $0).documentURL }

        let isRex = Self.isRexApp(descriptor)
        if isRex, paneRoute != .unavailable {
            setPaneRoute(.unavailable)
            rebuildCatalog(forBundleID: bundleID)
            if isVisible { refreshMatches() }
        }
        guard contextScanGeneration == generation else { return }
        let configuredRexHosts = rexHosts
        contextScanTask = Task { [weak self] in
            var localRexPane: RexRemotePaneContext?
            if isRex {
                let context = await remote.resolveRexPaneContext(rexMappings: configuredRexHosts)
                guard !Task.isCancelled, let self, self.contextScanGeneration == generation else { return }
                // A missing mapping (or failed probe) is not evidence of a local pane.
                guard context.route == .local else {
                    self.setPaneRoute(context.route)
                    self.rebuildCatalog(forBundleID: bundleID)
                    if self.isVisible {
                        self.refreshMatches()
                        self.updatePopupFrameIfVisible()
                    }
                    if let spec = context.route.sshSpec {
                        self.scheduleRemoteFetch(spec: spec, cwd: context.pane?.cwd, forceRescan: forceRescan)
                    }
                    return
                }
                localRexPane = context.pane
            }

            let cwdResult: TerminalCWDResult
            if let localRexPane {
                if let directory = await TerminalContextResolver.localRexDirectory(localRexPane) {
                    cwdResult = TerminalCWDResult(cwd: directory, source: "rex")
                } else if let pwd = await resolver.resolveRexPwd() {
                    cwdResult = TerminalCWDResult(cwd: pwd, source: "rex")
                } else {
                    cwdResult = .none
                }
            } else {
                cwdResult = await resolver.resolve(app: descriptor)
            }
            guard !Task.isCancelled, let self, self.contextScanGeneration == generation else { return }

            // A second probe can fail or see a different pane. Never substitute AX or a pinned root for it.
            guard !isRex || cwdResult.cwd != nil else { return }
            if self.paneRoute != .local { self.setPaneRoute(.local) }
            let fallbackDir = cwdResult.cwd ?? TerminalContextResolver.directoryURL(fromDocumentURL: documentURL)
            self.activeTerminalCWD = fallbackDir
            let discoveredRoot = fallbackDir.flatMap { CompletionConfigLoader.discoverProjectRoot(startingAt: $0) }
                ?? self.explicitProjectRoot
            let nextRoot = discoveredRoot?.resolvingSymlinksInPath().standardizedFileURL
            if nextRoot != self.activeProjectRoot {
                self.projectItems = []
                self.customScanItems = []
                self.activeRepoFiles = []
                self.lastScanSignature = nil
            }
            self.activeProjectRoot = nextRoot
            self.activeProjectRootPath = nextRoot?.path
            self.updateProjectConfig(nextRoot)

            await self.runProjectScan(
                generation: generation,
                projectRoot: self.activeProjectRoot,
                bundleID: bundleID,
                forceRescan: forceRescan)
        }
    }

    private func scheduleProjectScan(projectRoot: URL?, bundleID: String?, forceRescan: Bool = false) {
        guard paneRoute == .local else { return }
        contextScanTask?.cancel()
        contextScanGeneration &+= 1
        let generation = contextScanGeneration
        contextScanTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            await self.runProjectScan(
                generation: generation,
                projectRoot: projectRoot,
                bundleID: bundleID,
                forceRescan: forceRescan)
        }
    }

    private func runProjectScan(
        generation: UInt64,
        projectRoot: URL?,
        bundleID: String?,
        forceRescan: Bool = false
    ) async {
        guard !Task.isCancelled, contextScanGeneration == generation, paneRoute == .local else { return }
        let configSnapshot = effectiveConfig
        let scanner = CompletionProjectScanner(
            homeDirectory: projectScanner.homeDirectory,
            skillInsertionMode: configSnapshot.skillInsertionMode ?? .path,
            gitTimeout: projectScanner.gitTimeout,
            now: projectScanner.now)
        let allowedSnapshot = allowedSources
        let providersSnapshot = customProviders
        let signature = currentScanSignature(projectRoot: projectRoot)

        let builtInTask = Task {
            await scanner.scan(
                projectRoot: projectRoot,
                config: configSnapshot,
                allowedSources: allowedSnapshot)
        }
        let customTask = Task { [customRunner] () -> [CompletionProviderRunResult] in
            if let projectRoot {
                return await customRunner.runScans(
                    providers: providersSnapshot,
                    projectRoot: projectRoot,
                    allowedSources: allowedSnapshot,
                    forceRescan: forceRescan)
            }
            await customRunner.pruneCache(allowedSources: allowedSnapshot)
            return []
        }

        // Publish built-in Files/Folders/Skills/Git immediately without blocking behind slow shell providers.
        let result = await builtInTask.value
        guard !Task.isCancelled, contextScanGeneration == generation else {
            customTask.cancel()
            return
        }

        lastScanSignature = signature
        projectItems = result.items
        activeRepoFiles = result.repoFiles
        rebuildCatalog(forBundleID: bundleID)
        if isVisible {
            refreshMatches()
            updatePopupFrameIfVisible()
        }

        let customResults = await customTask.value
        guard !Task.isCancelled, contextScanGeneration == generation else { return }

        var mergedCustomItems: [CompletionItem] = []
        var banners: [String] = []
        for runResult in customResults {
            if runResult.status == .succeeded {
                mergedCustomItems.append(contentsOf: runResult.items)
            }
            if let banner = runResult.statusBanner, !banner.isEmpty {
                banners.append(banner)
            }
        }
        customScanItems = mergedCustomItems
        if let firstBanner = banners.first {
            scanStatusBanner = banners.count == 1
                ? firstBanner
                : "\(firstBanner) (+\(banners.count - 1) more)"
        } else {
            scanStatusBanner = nil
        }
        syncStatusBanner()

        rebuildCatalog(forBundleID: bundleID)
        if isVisible {
            refreshMatches()
            updatePopupFrameIfVisible()
        }
    }

    private func refreshLiveProviderMatches(provider: CompletionProviderSpec, query: String) {
        cancelLiveProvider()
        guard paneRoute == .local, isSourceAllowed(provider.sourceID) else {
            displayedMatches = []
            selectedIndex = 0
            emptyListHint = nil
            liveStatusBanner = nil
            syncStatusBanner()
            return
        }

        displayedMatches = []
        selectedIndex = 0
        emptyListHint = nil
        liveStatusBanner = nil
        syncStatusBanner()

        let generation = liveProviderGeneration
        let runner = customRunner
        let projectRoot = activeProjectRoot
        let app = activeTarget?.externalApp
        let bundleID = app?.bundleIdentifier
        let appName = app?.localizedName
        let caseSensitive = effectiveConfig.caseSensitive ?? false
        let allowedSnapshot = allowedSources

        liveProviderTask = Task { [weak self] in
            let result = await runner.runLive(
                provider: provider,
                query: query,
                projectRoot: projectRoot,
                appBundleID: bundleID,
                appName: appName,
                caseSensitive: caseSensitive,
                allowedSources: allowedSnapshot,
                debounce: true)
            guard !Task.isCancelled,
                let self,
                self.isVisible,
                self.liveProviderGeneration == generation,
                case .scoped(let source, _, _) = self.parsedQuery.mode,
                source == provider.sourceID
            else { return }

            self.liveStatusBanner = result.statusBanner
            self.syncStatusBanner()
            if result.status == .succeeded {
                self.displayedMatches = result.items.map {
                    CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
                }
                self.emptyListHint = result.items.isEmpty ? provider.emptyHint : nil
            } else {
                self.displayedMatches = []
                self.emptyListHint = provider.emptyHint
            }
            if self.selectedIndex >= self.displayedMatches.count {
                self.selectedIndex = max(0, self.displayedMatches.count - 1)
            }
            self.updatePopupFrameIfVisible()
        }
    }

    private func refreshPathMatches(rawPath: String, prefix: CompletionPathPrefix) {
        cancelPathLookup()
        if let spec = remoteSessionSpec {
            displayedMatches = []
            selectedIndex = 0
            let generation = pathLookupGeneration
            let session = remoteSession
            let cwd = activeRemoteResult?.cwd
            let caseSensitive = effectiveConfig.caseSensitive ?? false
            let allowed = allowedSources?.map(\.id).sorted()
            let request = CompletionRemoteRequest(
                cwd: cwd,
                query: rawPath,
                mode: .path,
                allowedSources: allowed,
                maxItems: CompletionRemoteProtocol.maxItemsPerResponse,
                caseSensitive: caseSensitive)
            pathLookupTask = Task { [weak self] in
                let result = await session.fetch(spec: spec, request: request)
                guard !Task.isCancelled,
                    let self,
                    self.isVisible,
                    self.pathLookupGeneration == generation,
                    self.parsedQuery.isTypingPath
                else { return }

                let rows: [CompletionItem]
                if result.failed, let errorItem = result.errorItem {
                    rows = [errorItem]
                } else {
                    rows = result.items
                }
                self.remoteStatusBanner = result.statusBanner
                self.syncStatusBanner()
                self.displayedMatches = rows.map {
                    CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
                }
                if self.selectedIndex >= self.displayedMatches.count {
                    self.selectedIndex = max(0, self.displayedMatches.count - 1)
                }
                self.updatePopupFrameIfVisible()
            }
            return
        }
        guard paneRoute == .local else {
            displayedMatches = []
            selectedIndex = 0
            return
        }
        if (prefix == .relativeCurrent || prefix == .relativeParent) && activeTerminalCWD == nil {
            displayedMatches = [
                CompletionMatch(
                    item: CompletionPathMatcher.missingCWDItem(prefix: prefix),
                    score: 0,
                    labelHighlights: [],
                    matchedField: .none)
            ]
            selectedIndex = 0
            return
        }

        displayedMatches = []
        selectedIndex = 0
        let generation = pathLookupGeneration
        let service = pathService
        let cwd = activeTerminalCWD
        let root = activeProjectRoot
        let repoFiles = activeRepoFiles
        let caseSensitive = effectiveConfig.caseSensitive ?? false

        pathLookupTask = Task { [weak self] in
            let items = await service.complete(
                rawPath: rawPath,
                currentWorkingDirectory: cwd,
                projectRoot: root,
                repoFiles: repoFiles,
                caseSensitive: caseSensitive)
            guard !Task.isCancelled,
                let self,
                self.isVisible,
                self.pathLookupGeneration == generation,
                self.parsedQuery.isTypingPath
            else { return }

            self.displayedMatches = items.map {
                CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
            }
            if self.selectedIndex >= self.displayedMatches.count {
                self.selectedIndex = max(0, self.displayedMatches.count - 1)
            }
            self.updatePopupFrameIfVisible()
        }
    }

    private func safeClipboardString() -> String? {
        if let types = pasteboard.types,
            types.contains(where: { ClipboardManager.sensitiveTypes.contains($0) })
        {
            return nil
        }
        if let items = pasteboard.pasteboardItems,
            items.contains(where: { item in
                item.types.contains { ClipboardManager.sensitiveTypes.contains($0) }
            })
        {
            return nil
        }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func isRexApp(_ app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        let bundle = app.bundleIdentifier?.lowercased() ?? ""
        let name = app.localizedName?.lowercased() ?? ""
        return bundle.contains("superlogical.rex") || name == "rex"
    }

    private static func isRexApp(_ app: TerminalAppDescriptor?) -> Bool {
        guard let app else { return false }
        let bundle = app.bundleID?.lowercased() ?? ""
        let name = app.localizedName?.lowercased() ?? ""
        return bundle.contains("superlogical.rex") || name == "rex"
    }

    private func ensurePopupController() -> CompletionPopupController {
        if let popupController {
            return popupController
        }
        let controller = CompletionPopupController(coordinator: self)
        popupController = controller
        return controller
    }

    private func syncActiveTapRouting() {
        activeTap.updateRoutingState(
            CompletionActiveTap.RoutingState(
                isTypingPath: parsedQuery.isTypingPath,
                isEmptyMode: parsedQuery.mode == .empty,
                detailFocused: detailFocused,
                rawQueryIsEmpty: rawQuery.isEmpty,
                spaceInsertsLiteral: parsedQuery.isCompletingScopeSeparator))
    }

    private func updatePopupFrameIfVisible() {
        popupController?.updateFrameIfVisible(
            showDetail: showsDetailPane,
            appearance: appearance,
            position: popupPosition,
            caretRect: activeCaretRect)
    }

    private func installObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()
        let ownPID = NSRunningApplication.current.processIdentifier
        observers = [
            NotificationToken(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.triggerListener.resetBuffer()
                        if self.isVisible, app?.processIdentifier != ownPID {
                            self.dismiss()
                        }
                    }
                },
                center: workspaceCenter),
            NotificationToken(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.sessionDidResignActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.dismiss()
                        self.triggerListener.stop()
                    }
                },
                center: workspaceCenter),
            NotificationToken(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.sessionDidBecomeActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.settings.contextualCompletionEnabled else { return }
                        _ = self.triggerListener.start()
                    }
                },
                center: workspaceCenter),
            NotificationToken(
                distributedCenter.addObserver(
                    forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.triggerListener.resetBuffer()
                        if self.isVisible {
                            self.dismiss()
                        }
                    }
                },
                center: distributedCenter)
        ]
    }
}
