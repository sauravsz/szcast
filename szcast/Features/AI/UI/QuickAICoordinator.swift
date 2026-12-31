import AppKit
import Foundation

/// Owns the palette's Quick AI screen: summoning, selection capture, attachments, model selection, and streaming.
@MainActor
final class QuickAICoordinator {
    let state: QuickAIState
    private let settings: AppSettings
    private let palette: PaletteState
    private let paletteCoordinator: PaletteCoordinator
    private let settingsCoordinator: SettingsCoordinator
    private unowned let core: AppCore

    private var lastExternalApp: NSRunningApplication?
    private var selectionCaptureTask: Task<Void, Never>?
    private var selectionCaptureGeneration = 0
    private var pendingSendTask: (token: UUID, task: Task<Void, Never>)?
    private var activationObserver: NSObjectProtocol?

    init(
        state: QuickAIState, settings: AppSettings, palette: PaletteState,
        paletteCoordinator: PaletteCoordinator, settingsCoordinator: SettingsCoordinator,
        core: AppCore
    ) {
        self.state = state
        self.settings = settings
        self.palette = palette
        self.paletteCoordinator = paletteCoordinator
        self.settingsCoordinator = settingsCoordinator
        self.core = core
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.recordExternalAppIfActive() }
        }
        recordExternalAppIfActive()
    }

    isolated deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
    }

    var aiSettings: AISettingsStore { core.aiSettings }

    func applyEnabled() {
        if !settings.aiEnabled {
            pendingSendTask?.task.cancel()
            pendingSendTask = nil
            selectionCaptureTask?.cancel()
            selectionCaptureTask = nil
            reset()
            leave()
        }
    }

    func reset() {
        pendingSendTask?.task.cancel()
        pendingSendTask = nil
        state.reset()
    }

    func leave() {
        if palette.mode == .ai { palette.prepare(mode: .launcher) }
    }

    func show(captureSelection: Bool = true) {
        guard settings.aiEnabled else { return }
        guard !paletteCoordinator.isShowing(.ai) else {
            paletteCoordinator.hidePalette()
            return
        }
        stageOpenSelection(captureSelection: captureSelection)
        paletteCoordinator.showPalette(mode: .ai)
    }

    func show(draft: String, captureSelection: Bool = true) {
        guard settings.aiEnabled else { return }
        stageOpenSelection(captureSelection: captureSelection)
        paletteCoordinator.showPalette(mode: .ai, seeding: draft)
    }

    private func stageOpenSelection(captureSelection: Bool) {
        guard captureSelection else { return }
        let target = resolvedExternalTargetApp()
        let existingSelection = state.stagedSelection
        let wasAutoCaptured = state.hasAutoCapturedSelection
        let cameFromLauncher = paletteCoordinator.isShowing(.launcher)
        if let existingSelection, cameFromLauncher {
            if wasAutoCaptured {
                state.replaceAutoSelection(with: existingSelection)
            } else {
                _ = state.attach(existingSelection)
            }
        } else {
            captureSelectionByDefault(from: target, allowCopyFallback: false)
        }
    }

    func ask(_ prompt: String) {
        guard settings.aiEnabled else { return }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            show()
            return
        }
        let target = resolvedExternalTargetApp()
        let preservedSelection = state.stagedSelection
        let wasAutoCaptured = state.hasAutoCapturedSelection
        state.reset()
        if let preservedSelection {
            if wasAutoCaptured {
                state.replaceAutoSelection(with: preservedSelection)
            } else {
                _ = state.attach(preservedSelection)
            }
        } else {
            captureSelectionByDefault(from: target, allowCopyFallback: false)
        }
        paletteCoordinator.showPalette(mode: .ai)
        send(prompt)
    }

    func startNewChat() {
        pendingSendTask?.task.cancel()
        pendingSendTask = nil
        state.reset()
        palette.replace(mode: .ai)
    }

    func stopResponse() {
        pendingSendTask?.task.cancel()
        pendingSendTask = nil
        state.cancel()
    }

    func copyLastResponse() {
        guard let text = state.lastAssistantText else { return }
        Paster.copyPlainText(text)
    }

    func removeSelectedText() {
        selectionCaptureTask?.cancel()
        selectionCaptureGeneration += 1
        state.removeSelection()
    }

    func removeLastAttachment() -> Bool {
        state.removeLastAttachment()
    }

    func clearAttachments() {
        state.clearAttachments()
    }

    func removeAttachment(_ id: UUID) {
        state.removeAttachment(id)
    }

    func attachPastedFileFromLauncher(files: [URL]) -> Bool {
        guard settings.aiEnabled, !files.isEmpty else { return false }
        show()
        return attachPastedFile(files: files)
    }

    func attachPastedFile(files: [URL]) -> Bool {
        let pasteboard = NSPasteboard.general
        let pasted =
            files.isEmpty && pasteboard.string(forType: .string) == nil
            ? pasteboard.availableType(from: [.png, .tiff]).flatMap { pasteboard.data(forType: $0) }
            : nil
        guard !files.isEmpty || pasted != nil else { return false }
        if let refusal = unattachable(files) {
            core.showMessage(refusal.message, tone: .neutral)
            return true
        }
        if pasted != nil, !capabilities.images {
            core.showMessage(ChatAttachmentRefusal.imagesUnsupported.message, tone: .neutral)
            return true
        }
        stage(files: files, pasted: pasted)
        return true
    }

    @discardableResult
    func send(_ rawInput: String) -> Bool {
        guard settings.aiEnabled else { return false }
        pendingSendTask?.task.cancel()
        pendingSendTask = nil
        if rawInput.contains("@selection") {
            let target = resolvedExternalTargetApp()
            let live = readSelectionSynchronously(from: target)?.text
            if let resolved = live ?? state.stagedSelectionText {
                return dispatchSend(
                    rawInput.replacingOccurrences(of: "@selection", with: resolved),
                    consumeSelection: true)
            }
            if let target, Permissions.isAccessibilityTrusted(), !state.isStreaming {
                let returnToQuickAI = paletteCoordinator.isShowing(.ai)
                let expectedSessionID = state.session.id
                let expectedInput = rawInput
                let sendToken = UUID()
                let task = Task { @MainActor [weak self] in
                    defer {
                        if self?.pendingSendTask?.token == sendToken {
                            self?.pendingSendTask = nil
                        }
                    }
                    guard let self, !Task.isCancelled, self.settings.aiEnabled,
                        !self.state.isStreaming
                    else { return }
                    let captured = await self.readSelectionWithFallback(
                        from: target, returnToQuickAI: returnToQuickAI)
                    guard !Task.isCancelled, self.settings.aiEnabled, !self.state.isStreaming,
                        self.state.session.id == expectedSessionID
                    else { return }
                    let replacement = captured?.text ?? "(no selection)"
                    let resolvedInput = expectedInput.replacingOccurrences(
                        of: "@selection", with: replacement)
                    if self.dispatchSend(resolvedInput, consumeSelection: true),
                        self.core.palette.query == expectedInput
                    {
                        self.core.palette.query = ""
                    }
                }
                pendingSendTask = (token: sendToken, task: task)
                return false
            }
            return dispatchSend(rawInput.replacingOccurrences(of: "@selection", with: "(no selection)"))
        }
        return dispatchSend(rawInput)
    }

    @discardableResult
    private func dispatchSend(_ input: String, consumeSelection: Bool = false) -> Bool {
        do {
            var textToSend = input
            if textToSend.contains("@clipboard") {
                let clip = NSPasteboard.general.string(forType: .string) ?? ""
                textToSend = textToSend.replacingOccurrences(
                    of: "@clipboard", with: clip.isEmpty ? "(empty clipboard)" : clip)
            }
            let resolvedProvider = try provider()
            if consumeSelection { state.removeSelection() }
            return state.send(
                textToSend, using: resolvedProvider, model: currentModel,
                contextBudget: contextBudget)
        } catch {
            state.report(error.localizedDescription)
            return false
        }
    }

    func regenerate() {
        guard settings.aiEnabled else { return }
        do {
            let resolvedProvider = try provider()
            state.regenerate(
                using: resolvedProvider, model: currentModel, contextBudget: contextBudget)
        } catch {
            state.report(error.localizedDescription)
        }
    }

    // MARK: - Selection Capture

    private func recordExternalAppIfActive() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidate: NSRunningApplication?
        if let frontmost = NSWorkspace.shared.frontmostApplication,
            frontmost.processIdentifier != ownPID, !frontmost.isTerminated
        {
            candidate = frontmost
        } else if let menuOwner = NSWorkspace.shared.menuBarOwningApplication,
            menuOwner.processIdentifier != ownPID, !menuOwner.isTerminated
        {
            candidate = menuOwner
        } else {
            candidate = nil
        }
        guard let candidate else { return }
        lastExternalApp = candidate
        if Permissions.isAccessibilityTrusted() {
            AccessibilityText.warmUp(app: candidate)
        }
    }

    func resolvedExternalTargetApp(preferred: NSRunningApplication? = nil) -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidates = [
            preferred,
            paletteCoordinator.targetApp,
            FrontmostApp.current,
            NSWorkspace.shared.menuBarOwningApplication,
            lastExternalApp
        ]
        for candidate in candidates {
            if let candidate, candidate.processIdentifier != ownPID, !candidate.isTerminated {
                lastExternalApp = candidate
                return candidate
            }
        }
        return nil
    }

    func readSelectionSynchronously(from targetApp: NSRunningApplication?) -> (
        text: String, appName: String?
    )? {
        guard let app = resolvedExternalTargetApp(preferred: targetApp),
            case .text(let extracted) = AccessibilityText.read(in: app),
            let bounded = AIAttachmentPolicy.boundedSelection(extracted)
        else { return nil }
        return (bounded, app.localizedName)
    }

    func prepareSelectionForLauncher(from preferredApp: NSRunningApplication? = nil) {
        guard settings.aiEnabled else { return }
        captureSelectionByDefault(from: preferredApp, allowCopyFallback: false)
    }

    private func captureSelectionByDefault(
        from preferredApp: NSRunningApplication? = nil,
        allowCopyFallback: Bool = false
    ) {
        selectionCaptureTask?.cancel()
        selectionCaptureTask = nil
        selectionCaptureGeneration += 1
        let generation = selectionCaptureGeneration

        guard settings.aiEnabled, !state.isStreaming else { return }
        guard let target = resolvedExternalTargetApp(preferred: preferredApp) else {
            state.replaceAutoSelection(with: nil)
            return
        }

        let detailed = AccessibilityText.readDetailed(in: target)
        if case .text(let extracted) = detailed.selection,
            let bounded = AIAttachmentPolicy.boundedSelection(extracted)
        {
            state.replaceAutoSelection(bounded, sourceAppName: target.localizedName)
            return
        }
        if detailed.isExplicitlyEmpty {
            state.replaceAutoSelection(nil)
            return
        }

        let canPeekCopy = allowCopyFallback
            && Permissions.isAccessibilityTrusted()
            && target.bundleIdentifier != "com.apple.finder"
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
        state.replaceAutoSelection(nil)
        selectionCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, self.selectionCaptureGeneration == generation,
                !self.state.isStreaming, !target.isTerminated
            else { return }

            let retried = AccessibilityText.readDetailed(in: target)
            if case .text(let extracted) = retried.selection,
                let bounded = AIAttachmentPolicy.boundedSelection(extracted)
            {
                self.state.replaceAutoSelection(bounded, sourceAppName: target.localizedName)
                return
            }
            if retried.isExplicitlyEmpty || !canPeekCopy
                || NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier
            {
                return
            }
            if let copied = await self.core.textInjector.peekSelectionWithoutActivating(
                from: target, attempts: 8),
                !Task.isCancelled, self.selectionCaptureGeneration == generation,
                !self.state.isStreaming,
                let bounded = AIAttachmentPolicy.boundedSelection(copied)
            {
                self.state.replaceAutoSelection(bounded, sourceAppName: target.localizedName)
            }
        }
    }

    private func readSelectionWithFallback(
        from targetApp: NSRunningApplication?, returnToQuickAI: Bool
    ) async -> (text: String, appName: String?)? {
        if let immediate = readSelectionSynchronously(from: targetApp) {
            return immediate
        }
        guard let target = resolvedExternalTargetApp(preferred: targetApp),
            Permissions.isAccessibilityTrusted()
        else { return nil }
        core.isCapturingSelection = true
        let copied = await core.textInjector.copySelection(from: target)
        if returnToQuickAI {
            paletteCoordinator.showPalette(mode: .ai)
        }
        core.isCapturingSelection = false
        guard let copied, let bounded = AIAttachmentPolicy.boundedSelection(copied) else { return nil }
        return (bounded, target.localizedName)
    }

    // MARK: - Attachments

    private func unattachable(_ files: [URL]) -> ChatAttachmentRefusal? {
        let can = capabilities
        for file in files {
            guard let kind = AIAttachmentPolicy.kind(forFileName: file.lastPathComponent) else {
                return .unsupported(file.pathExtension.lowercased())
            }
            switch kind {
            case .image where !can.images: return .imagesUnsupported
            case .pdf where !can.documents: return .documentsUnsupported
            default: continue
            }
        }
        return nil
    }

    private func stage(files: [URL], pasted: Data?) {
        let generation = state.stagingGeneration
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) {
                () -> [ChatAttachmentReader.Outcome] in
                if !files.isEmpty { return files.map(ChatAttachmentReader.read) }
                return pasted.map { [ChatAttachmentReader.image($0)] } ?? []
            }.value
            guard let self else { return }
            guard generation == self.state.stagingGeneration else {
                self.core.showMessage(
                    String(localized: "That file was still loading and did not make it into Quick AI."),
                    tone: .neutral)
                return
            }
            for outcome in read {
                switch outcome {
                case .failed(let refusal):
                    self.core.showMessage(refusal.message, tone: .neutral)
                    return
                case .staged(let item):
                    let attachment = ChatAttachment(
                        payload: item.payload, name: item.name, preview: item.preview)
                    if let refusal = self.state.attach(attachment) {
                        self.core.showMessage(refusal.message, tone: .neutral)
                        return
                    }
                }
            }
        }
    }

    // MARK: - Models

    var modelOptions: [AIModelOption] {
        modelGroups.flatMap(\.options)
    }

    var isModelCatalogLoading: Bool {
        core.aiSettings.enabledInstalledProviders.contains { kind in
            switch kind {
            case .codex: core.chatGPTSubscription.phase == .starting
            default: core.installedAI.status(for: kind).phase == .checking
            }
        }
    }

    var modelGroups: [AIModelOptionGroup] {
        AIModelOption.availableGroups(
            settings: core.aiSettings, subscription: core.chatGPTSubscription,
            installedAI: core.installedAI)
    }

    var currentModel: AIModelSelection? {
        if let own = state.session.model, isReachable(own) { return own }
        return core.aiSettings.defaultModel
    }

    private func isReachable(_ selection: AIModelSelection) -> Bool {
        switch selection {
        case .appleIntelligence:
            return true
        case .localText(let model):
            return DictationTextModel(rawValue: model)
                .map { DictationLlamaServerManager.resolveGGUFModel(for: $0) != nil } ?? false
        case .api(let connection, let model, _):
            return core.aiSettings.connection(id: connection)?.models.contains(model) == true
        case .codex, .claude, .grok, .openCode, .cursor, .pi:
            return selection.source.installedKind.map {
                core.aiSettings.enabledInstalledProviders.contains($0)
            } ?? false
        }
    }

    var capabilities: AIModelCapabilities {
        switch currentModel {
        case .appleIntelligence?: return .appleIntelligence
        case .localText?, .grok?, .cursor?, .pi?: return .none
        case .codex?: return .codex
        case .claude?: return .claudeCommand
        case .openCode(let model, _)?:
            let entry = core.installedAI.status(for: .openCode).models.first { $0.id == model }
            return AIModelCapabilities(
                images: entry?.acceptsImages == true, documents: false, webSearch: false,
                tools: false)
        case .api(let connection, let model, _)?:
            return core.aiSettings.connection(id: connection)?.capabilities(for: model)
                ?? AIModelCapabilities.none
        case nil: return AIModelCapabilities.none
        }
    }

    private var contextBudget: Int {
        currentModel?.isOnDevice == true
            ? AppleIntelligence.contextBudget : ChatSession.defaultTextBudget
    }

    private func provider() throws -> any AIProvider {
        guard let selection = currentModel else {
            throw AIProviderError.unavailable(String(localized: "Choose a default AI model in Settings."))
        }
        return try AIProviderFactory.make(
            selection: selection, settings: core.aiSettings,
            subscription: core.chatGPTSubscription, installedAI: core.installedAI)
    }

    var selectedModelTitle: String {
        modelTitle(of: currentModel, among: modelOptions)
    }

    func modelTitle(of selected: AIModelSelection?, among options: [AIModelOption]) -> String {
        guard let selected else { return String(localized: "Choose Model") }
        let title = options.first { $0.matches(selected) }?.title ?? selected.model
        guard title.count > Self.maxModelTitleLength else { return title }
        let keep = Self.maxModelTitleLength / 2
        return "\(title.prefix(keep))…\(title.suffix(keep))"
    }

    private static let maxModelTitleLength = 26

    var selectedModelIcon: PopoverMenuIcon {
        modelIcon(of: currentModel)
    }

    func modelIcon(of selected: AIModelSelection?) -> PopoverMenuIcon {
        switch selected {
        case .appleIntelligence?: return AIModelOption.appleIntelligenceIcon
        case .localText(let model)?: return AIModelOption.icon(AIBrand.resolve(model: model))
        case .codex?: return .asset(AIBrand.openAI.assetName)
        case .claude?: return .asset(AIBrand.claude.assetName)
        case .grok?: return .asset(AIBrand.grok.assetName)
        case .cursor?: return AIModelOption.cursorIcon
        case .pi?: return AIModelOption.piIcon
        case .openCode(let model, _)?: return AIModelOption.icon(AIBrand.resolve(model: model))
        case .api(let connection, let model, _)?:
            return AIModelOption.icon(
                core.aiSettings.connection(id: connection).flatMap {
                    AIBrand.resolve(provider: $0.provider, model: model)
                })
        case nil: return AIModelOption.icon(nil)
        }
    }

    func prepareForChat() {
        warmUpModelList()
    }

    func warmUpModelList() {
        guard let stored = core.aiSettings.defaultModel else {
            prepareModelSwitcher()
            core.aiSettings.resolveDefaultModel()
            return
        }
        if stored.source.installedKind != nil { prepareModelSwitcher() }
    }

    /// Stores `"none"` silently on Quick AI selections; `AIProviderFactory` omits it when unsupported.
    func selectModel(_ option: AIModelOption) {
        let selection = option.selection.withEffort(AIConnection.ReasoningOptions.noEffort)
        state.setModel(selection)
        core.aiSettings.select(selection)
    }

    @discardableResult
    func prepareModelSwitcher() -> Task<Void, Never> {
        core.applyInstalledAILifecycle()
    }

    func availability() -> String? {
        do {
            _ = try provider()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func showSettings() {
        if paletteCoordinator.isVisible { paletteCoordinator.hidePalette(restoreFocus: false) }
        settingsCoordinator.showSettings(tab: .dictationAndAI, revealing: .section(.aiAI))
    }
}
