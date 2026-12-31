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
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let showMessage: @MainActor (String, DialogTone) -> Void
    @ObservationIgnored private let accessibilityTrusted: () -> Bool
    @ObservationIgnored private let secureEventInputEnabled: () -> Bool
    @ObservationIgnored private let currentTarget: @MainActor () -> InjectionTarget?
    @ObservationIgnored private let caretRectProvider: @MainActor (InjectionTarget?) -> CGRect?

    @ObservationIgnored private let triggerListener: CompletionTriggerListener
    @ObservationIgnored private let activeTap: CompletionActiveTap
    @ObservationIgnored private let secureInputMonitor = SecureInputMonitor()
    @ObservationIgnored private var popupController: CompletionPopupController?
    @ObservationIgnored private var observers: [NotificationToken] = []

    @ObservationIgnored private var catalogItems: [CompletionItem] = []
    @ObservationIgnored private var activeTarget: InjectionTarget?
    @ObservationIgnored private var activeCaretRect: CGRect?

    init(
        settings: AppSettings,
        injector: TextInjector,
        learningStore: BehaviorLearningStore,
        pasteboard: NSPasteboard = .general,
        showMessage: @escaping @MainActor (String, DialogTone) -> Void,
        accessibilityTrusted: @escaping () -> Bool = AXIsProcessTrusted,
        secureEventInputEnabled: @escaping () -> Bool = IsSecureEventInputEnabled,
        currentTarget: @escaping @MainActor () -> InjectionTarget? = { InjectionTarget.current() },
        caretRectProvider: @escaping @MainActor (InjectionTarget?) -> CGRect? = {
            DictationInsertionContext.focusedCaretRect(in: $0?.externalApp)
        }
    ) {
        self.settings = settings
        self.injector = injector
        self.learningStore = learningStore
        self.pasteboard = pasteboard
        self.showMessage = showMessage
        self.accessibilityTrusted = accessibilityTrusted
        self.secureEventInputEnabled = secureEventInputEnabled
        self.currentTarget = currentTarget
        self.caretRectProvider = caretRectProvider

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
    }

    isolated deinit {
        stop()
    }

    func start() {
        guard settings.contextualCompletionEnabled else {
            stop()
            return
        }
        activeTrigger = CompletionTriggerDetector.normalizeTrigger(settings.contextualCompletionTrigger)
        triggerListener.updateTrigger(activeTrigger)
        secureInputMonitor.start()
        handleSecureInputChanged(secureInputMonitor.isActive || secureEventInputEnabled())
        installObserversIfNeeded()
        _ = triggerListener.start()
    }

    func stop() {
        dismiss()
        activeTap.disable()
        triggerListener.stop()
        popupController?.close()
        popupController = nil
        observers.removeAll()
        secureInputMonitor.onChange = nil
        isSecureInputPaused = false
        statusBanner = nil
    }

    func applySettings() {
        guard settings.contextualCompletionEnabled else {
            stop()
            return
        }
        let normalized = CompletionTriggerDetector.normalizeTrigger(settings.contextualCompletionTrigger)
        if normalized != activeTrigger {
            activeTrigger = normalized
            triggerListener.updateTrigger(normalized)
        }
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
        selectedCategory = .manual
        activePane = .list
        selectedIndex = 0
        detailFocused = false
        detailScrollTick = 0
        detailScrollDirection = 0

        // Avoid reading the pasteboard eagerly; read `starter:paste` only on acceptance.
        catalogItems = CompletionItem.builtInStarterItems(clipboard: nil)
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
            let all = CompletionCategory.allCases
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
            if selectedCategory == .recent {
                items = catalogItems.filter(\.isRecordableInLearning)
            } else {
                let allowedSources = Set(selectedCategory.sourceIDs)
                items = catalogItems.filter { allowedSources.contains($0.source) }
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
            let scopedItems = catalogItems.filter { $0.source == source }
            displayedMatches = CompletionFuzzyRanker.rank(
                items: scopedItems,
                query: scopedQuery,
                learningSnapshot: snapshot,
                context: context)
        case .literalAt(let literal):
            displayedMatches = CompletionFuzzyRanker.filterLiteralAt(
                items: catalogItems,
                literalQuery: literal)
        case .path:
            displayedMatches = []
        case .search(let term):
            displayedMatches = CompletionFuzzyRanker.rank(
                items: catalogItems,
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
        case .text, .url, .path, .permission:
            let textToInsert: String
            if item.id == "starter:paste" {
                guard let clipboardText = safeClipboardString() else {
                    dismiss()
                    showMessage("Clipboard item is concealed or empty.", .neutral)
                    return
                }
                textToInsert = clipboardText
            } else {
                textToInsert = item.insertionText
            }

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
                InjectedText(textToInsert, cursorOffsetFromEnd: item.cursorOffsetFromEnd),
                target: target,
                expectedKeyword: trigger,
                keywordLength: deletionCount,
                automaticGeneration: nil)
        }
    }

    private func copyRaw() {
        guard let item = selectedItem else { return }
        if item.id == "starter:paste" {
            showMessage("Clipboard snippet already mirrors the clipboard.", .neutral)
            return
        }
        pasteboard.clearContents()
        pasteboard.setString(item.insertionText, forType: .string)
        showMessage("Copied raw value for \(item.label).", .success)
    }

    private func openURL() {
        guard let item = selectedItem, item.isURL,
            let rawURL = item.url,
            let url = URL(string: rawURL),
            let scheme = url.scheme?.lowercased(),
            !scheme.isEmpty,
            scheme != "file",
            scheme != "javascript",
            scheme != "data",
            scheme != "vbscript"
        else { return }
        dismiss()
        NSWorkspace.shared.open(url)
    }

    private func saveSnippet() {
        showMessage("Saving snippets arrives with config support.", .neutral)
    }

    private func rescan() {
        showMessage("Project providers arrive in the next update.", .neutral)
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
