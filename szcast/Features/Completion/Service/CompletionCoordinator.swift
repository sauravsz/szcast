import AppKit
import Carbon.HIToolbox
import Foundation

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

    var visibleCategories: [CompletionCategory] {
        guard let allowed = allowedSources else { return CompletionCategory.allCases }
        return CompletionCategory.allCases.filter { category in
            category.sourceIDs.contains { allowed.contains($0) }
        }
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

    @ObservationIgnored private let triggerListener: CompletionTriggerListener
    @ObservationIgnored private let activeTap: CompletionActiveTap
    @ObservationIgnored private let configLoader: CompletionConfigLoader
    @ObservationIgnored private let secureInputMonitor = SecureInputMonitor()
    @ObservationIgnored private var popupController: CompletionPopupController?
    @ObservationIgnored private var observers: [NotificationToken] = []

    @ObservationIgnored private var catalogItems: [CompletionItem] = []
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
        configLoader: CompletionConfigLoader = CompletionConfigLoader()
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

    func stop() {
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
        statusBanner = nil
    }

    func setProjectRoot(_ root: URL?) {
        configLoader.setProjectRoot(root)
        if let result = configLoader.lastResult {
            applyConfigResult(result)
        }
    }

    func reloadConfig() {
        configLoader.reload()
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
        statusBanner = paused ? Self.secureInputPausedMessage : nil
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
                dismiss()
            } else {
                rawQuery.removeLast()
                queryDidChange()
            }
        case .appendText(let chunk):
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
        parsedQuery = CompletionQuery.parse(rawQuery)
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
                        $0.isRecordableInLearning && isSourceAllowed($0.source)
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
            displayedMatches = CompletionItem.scopePickerItems(filter: filter).map {
                CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
            }
        case .scoped(let source, let scopedQuery, _):
            let scopedItems = isSourceAllowed(source)
                ? catalogItems.filter { $0.source == source }
                : []
            displayedMatches = CompletionFuzzyRanker.rank(
                items: scopedItems,
                query: scopedQuery,
                learningSnapshot: snapshot,
                context: context)
        case .literalAt(let literal):
            let allowedItems = allowedSources == nil
                ? catalogItems
                : catalogItems.filter { isSourceAllowed($0.source) }
            displayedMatches = CompletionFuzzyRanker.filterLiteralAt(
                items: allowedItems,
                literalQuery: literal)
        case .path:
            displayedMatches = []
        case .search(let term):
            let filteredItems = allowedSources == nil
                ? catalogItems
                : catalogItems.filter { isSourceAllowed($0.source) }
            displayedMatches = CompletionFuzzyRanker.rank(
                items: filteredItems,
                query: term,
                learningSnapshot: snapshot,
                context: context)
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

            deliverAcceptedItem(item, text: textToInsert, cursorOffsetFromEnd: cursorOffset)
        case .path, .permission:
            deliverAcceptedItem(
                item,
                text: item.insertionText,
                cursorOffsetFromEnd: item.cursorOffsetFromEnd)
        }
    }

    private func deliverAcceptedItem(
        _ item: CompletionItem,
        text: String,
        cursorOffsetFromEnd: Int?
    ) {
        let target = activeTarget
        let trigger = activeTrigger
        let querySnapshot = parsedQuery.searchTerm
        let deletionCount = CompletionQuery.totalDeletionLength(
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

        injector.deliver(
            InjectedText(text, cursorOffsetFromEnd: cursorOffsetFromEnd),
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
                try await snippetsStore.create(snippet)
                self?.showMessage("Saved \"\(label)\" as a snippet.", .success)
            } catch {
                self?.showMessage("Couldn't save \"\(label)\": \(error.localizedDescription)", .danger)
            }
        }
    }

    private func rescan() {
        reloadConfig()
        if configWarnings.isEmpty {
            showMessage("Reloaded completion configuration.", .success)
        } else {
            showMessage("Reloaded config with \(configWarnings.count) warning(s).", .neutral)
        }
    }

    private func applyConfigResult(_ result: CompletionConfigLoadResult) {
        effectiveConfig = result.config
        configWarnings = result.warnings.map(\.formatted)
        allowedSources = effectiveConfig.allowedSourceIDs()
        appearance = effectiveConfig.appearance
        popupPosition = effectiveConfig.popupPosition(
            forBundleID: activeTarget?.externalApp?.bundleIdentifier)
        syncEffectiveTrigger()

        let categories = visibleCategories
        if !categories.isEmpty, !categories.contains(selectedCategory) {
            selectedCategory = categories[0]
        }

        if isVisible {
            rebuildCatalog(forBundleID: activeTarget?.externalApp?.bundleIdentifier)
            refreshMatches()
            updatePopupFrameIfVisible()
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

    private func rebuildCatalog(forBundleID bundleID: String?) {
        let storedSnippets = snippetsStore.map {
            CompletionTemplate.bridgeStoredSnippets($0.snippets, folders: $0.folders)
        } ?? []
        let configSnippets = effectiveConfig.snippets(forBundleID: bundleID)
        // Precedence: built-ins < SnippetsStore < config global/project < config app_snippets[bundleID].
        let userSnippets = CompletionConfig.mergeSnippets(base: storedSnippets, overlay: configSnippets)
        let catalog = CompletionTemplate.mergedCatalog(userSnippets: userSnippets)
        snippetRecordsByKey = catalog.byKey
        snippetRecordsByID = Dictionary(uniqueKeysWithValues: catalog.ordered.map { ($0.id, $0) })
        catalogItems = catalog.ordered.map { $0.toCompletionItem() }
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
