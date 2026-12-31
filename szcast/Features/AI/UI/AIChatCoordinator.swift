import AppKit
import SwiftUI

/// Chat actions for both surfaces, plus the AI Chat window's own; views route every mutation here.
@MainActor
@Observable
final class AIChatCoordinator {
    let chats: AIChatSurfacesState
    private let settings: AppSettings
    var appSettings: AppSettings { settings }
    private let appIndex: AppIndex
    private let paletteCoordinator: PaletteCoordinator
    private let settingsCoordinator: SettingsCoordinator
    private unowned let core: AppCore
    private let window: AppWindowController
    /// Chats with a title request in flight, so a quick second reply never asks twice.
    @ObservationIgnored private var naming: [UUID: Task<Void, Never>] = [:]
    /// Last external application active before szcast opened Quick AI or AI Chat.
    @ObservationIgnored private var lastExternalApp: NSRunningApplication?
    @ObservationIgnored private var workspaceActivationToken: NotificationToken?
    @ObservationIgnored private var appActivationToken: NotificationToken?
    @ObservationIgnored private var selectionCaptureTask: Task<Void, Never>?
    @ObservationIgnored private var selectionCaptureGeneration = 0
    @ObservationIgnored private var lastExplicitWindowShowAt: ContinuousClock.Instant?
    var sidebarSearchFocusRequest = 0
    var pendingFindQuery: String?
    var pendingPromptRequest: PendingPromptRequest?

    init(
        chats: AIChatSurfacesState, settings: AppSettings, appIndex: AppIndex,
        paletteCoordinator: PaletteCoordinator, settingsCoordinator: SettingsCoordinator,
        core: AppCore
    ) {
        self.chats = chats
        self.settings = settings
        self.appIndex = appIndex
        self.paletteCoordinator = paletteCoordinator
        self.settingsCoordinator = settingsCoordinator
        self.core = core
        window = AppWindowController(
            title: String(localized: "AI Chat"), contentSize: Theme.Size.aiChatWindow,
            minimumSize: Theme.Size.aiChatWindowMinimum, resizable: true,
            autosaveName: "AIChatWindow", activation: core.activationPolicy, closesOnEscape: true)
        chats.onReplyFinished = { [weak self] chat in self?.nameIfNeeded(chat) }
        recordExternalAppIfActive()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceActivationToken = NotificationToken(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.recordExternalAppIfActive() }
            },
            center: workspaceCenter)
        appActivationToken = NotificationToken(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.captureSelectionOnWindowActivation() }
            },
            center: NotificationCenter.default)
        AgenticToolService.shared.externalAppProvider = { [weak self] in
            self?.resolvedExternalTargetApp()
        }
    }

    func applyEnabled() {
        appIndex.setCommandsVisible([.aiChat, .quickAI], settings.aiEnabled)
        guard settings.aiEnabled else {
            selectionCaptureTask?.cancel()
            selectionCaptureTask = nil
            selectionCaptureGeneration += 1
            for entry in pendingSendTasks.values { entry.task.cancel() }
            pendingSendTasks.removeAll()
            for request in naming.values { request.cancel() }
            naming = [:]
            // Before the handle closes: cancelling an open reply saves the conversation it ends.
            chats.reset()
            window.close()
            core.applyInstalledAILifecycle()
            core.chatHistory.close()
            core.quickAICoordinator.leave()
            return
        }
        core.applyInstalledAILifecycle()
        core.chatPresets.load()
        core.chatPrompts.load()
        // Deferred off the launch path like the clipboard's own read; history fills in behind it.
        Task {
            core.chatHistory.load()
            // Inside the enabled branch only: off means the file is untouched, however old it gets.
            applyRetention()
        }
    }

    func applyRetention() {
        guard settings.aiEnabled,
            let cutoff = core.aiSettings.retention.cutoff(from: Date())
        else { return }
        core.chatHistory.prune(before: cutoff)
    }

    // MARK: - The window

    /// Reopens on whatever it last showed: the conversation is `AppCore`'s, not the window's.
    func showWindow(
        applyingOpenPolicy: Bool = false, captureSelection: Bool = true,
        capturingSelectionFrom preferredApp: NSRunningApplication? = nil,
        adoptingLauncherSelection: Bool = false
    ) {
        guard settings.aiEnabled else { return }
        let targetApp = captureSelection ? resolvedExternalTargetApp(preferred: preferredApp) : nil
        let launcherSelection =
            captureSelection && adoptingLauncherSelection
            ? chats.quickAI.takeAutoCapturedSelection()
            : nil
        prepareForChat()
        if applyingOpenPolicy {
            chats.applyWindowOpenPolicy(
                opensTo: core.aiSettings.opensTo, newAfter: core.aiSettings.newChatAfter)
        }
        guard captureSelection else {
            presentOrFocusWindow()
            return
        }
        captureSelectionByDefault(
            into: chats.window,
            from: targetApp,
            allowCopyFallback: false,
            fallbackSelection: launcherSelection
        ) { [weak self] in
            self?.presentOrFocusWindow()
        }
    }

    private func presentOrFocusWindow() {
        guard settings.aiEnabled else { return }
        lastExplicitWindowShowAt = ContinuousClock.now
        if window.focus() { return }
        // One find per window: the chrome's search field writes it, the transcript reads it.
        let find = ChatFindState()
        window.show(chrome: AIChatWindowChrome(coordinator: self, chats: chats, find: find)) {
            AIChatSplitViewController(
                sidebar: AIChatSidebarView().environment(self),
                detail: AIChatDetailView().environment(self).environment(find))
        }
    }

    func toggleWindow(
        capturingSelectionFrom preferredApp: NSRunningApplication? = nil,
        adoptingLauncherSelection: Bool = false
    ) {
        guard !closeWindowIfKey() else { return }
        showWindow(
            applyingOpenPolicy: true,
            capturingSelectionFrom: preferredApp,
            adoptingLauncherSelection: adoptingLauncherSelection)
    }

    /// A link to one saved chat opens the window on it, whatever the open policy would pick.
    func showChat(id: UUID) {
        guard settings.aiEnabled else { return }
        showWindow(captureSelection: false)
        openChat(id: id)
    }

    /// A link's text joins the unsent line; sending it stays the reader's call.
    func showWindow(appendingDraft text: String) {
        guard settings.aiEnabled else { return }
        showWindow(applyingOpenPolicy: true)
        let chat = chats.window
        chat.draft = chat.draft.isEmpty ? text : chat.draft + "\n" + text
    }

    func openNewChat(from deepLink: DeepLinkChatInput) async {
        guard settings.aiEnabled else { return }
        showWindow(captureSelection: false)
        newChat()
        let chat = chats.window

        if let assistantQuery = deepLink.assistant,
           let preset = core.chatPresets.preset(matching: assistantQuery)
        {
            chat.usePreset(preset)
        }
        if let modelQuery = deepLink.model,
           let option = matchingModelOption(for: modelQuery)
        {
            chat.setModel(option.selection)
        }
        if let rawDir = deepLink.workDirectory {
            let expanded = (rawDir as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                chat.agentConfig.isEnabled = true
                chat.agentConfig.workDirectoryPath = expanded
                core.chatHistory.saveAgentConfig(chat.agentConfig, for: chat.session.id)
            }
        }
        if !deepLink.files.isEmpty {
            let urls = deepLink.files.compactMap { raw -> URL? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                if trimmed.hasPrefix("file://"), let url = URL(string: trimmed) {
                    return url
                }
                let expanded = (trimmed as NSString).expandingTildeInPath
                return URL(fileURLWithPath: expanded)
            }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty {
                attach(files: urls, to: chat)
            }
        }

        if let promptQuery = deepLink.prompt {
            let matched = core.chatPrompts.prompt(matching: promptQuery)
            let template = matched?.body ?? promptQuery
            let vars = ChatPromptTemplateEngine.variables(in: template)
            if vars.isEmpty {
                let resolved = ChatPromptTemplateEngine.resolve(template, values: [:])
                if let input = deepLink.input, !input.isEmpty {
                    chat.draft = resolved + "\n\n" + input
                } else {
                    chat.draft = resolved
                }
            } else if let input = deepLink.input, !input.isEmpty {
                var values: [String: String] = [:]
                let targetVar = vars.first(where: \.isMultiline) ?? vars[0]
                if let url = ChatPromptTemplateEngine.urlCandidate(in: input),
                   let fetched = try? await ChatPromptURLFetcher.fetchReadableText(from: url),
                   !fetched.isEmpty
                {
                    values[targetVar.name] = "Source: \(url.absoluteString)\n\n\(fetched)"
                } else {
                    values[targetVar.name] = input
                }
                chat.draft = ChatPromptTemplateEngine.resolve(template, values: values)
            } else {
                let promptModel = matched ?? ChatPrompt(name: String(localized: "Deep Link Prompt"), body: template)
                pendingPromptRequest = PendingPromptRequest(chatID: chat.session.id, prompt: promptModel, initialValues: [:])
            }
        } else if let input = deepLink.input {
            chat.draft = input
        }
    }

    private func matchingModelOption(for query: String) -> AIModelOption? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let options = modelOptions
        return options.first { $0.selection.model.lowercased() == lower || $0.title.lowercased() == lower }
            ?? options.first { $0.selection.model.lowercased().contains(lower) || $0.title.lowercased().contains(lower) }
    }

    /// The window's views read these through the coordinator, never through `AppCore`.
    var history: ChatHistoryStore { core.chatHistory }
    var aiSettings: AISettingsStore { core.aiSettings }
    var dictation: DictationCoordinator { core.dictationCoordinator }

    func focusExisting() -> Bool {
        window.focus()
    }

    /// ⌘Q's target while the window is key; false leaves the chord to Settings.
    func closeWindowIfKey() -> Bool {
        guard NSApp.keyWindow?.identifier == AIChatWindowChrome.windowIdentifier else {
            return false
        }
        window.close()
        return true
    }

    func newChat() {
        chats.newWindowChat()
    }

    func openChat(id: UUID, findQuery: String? = nil) {
        guard chats.openInWindow(id: id) else {
            core.showMessage(String(localized: "That chat could not be opened."), tone: .danger)
            return
        }
        let trimmed = findQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        pendingFindQuery = trimmed.isEmpty ? nil : trimmed
    }

    func focusSidebarSearch() {
        sidebarSearchFocusRequest += 1
    }

    /// The sidebar's filter is the view's own state, so ⌃Tab walks every saved chat.
    func openAdjacentChat(step: Int) {
        guard
            let target = history.conversations.pinnedFirst.adjacent(
                to: chats.window.session.id, step: step)
        else { return }
        openChat(id: target.id)
    }

    /// Quick AI's ⌘J: the conversation, its staged files and the half-typed line all move over.
    func continueInWindow(draft: String, fallbackTarget: NSRunningApplication? = nil) {
        let moved = chats.continueQuickAIInWindow(draft: draft)
        showWindow(captureSelection: !moved, capturingSelectionFrom: fallbackTarget)
    }

    /// A chat with no message yet is unsaved, so it has nothing to pin, copy or delete.
    func isSaved(_ chat: AIChatState) -> Bool {
        core.chatHistory.conversation(id: chat.session.id) != nil
    }

    func isPinned(_ chat: AIChatState) -> Bool {
        core.chatHistory.conversation(id: chat.session.id)?.isPinned == true
    }

    func togglePin(id: UUID) {
        guard let conversation = core.chatHistory.conversation(id: id) else { return }
        core.chatHistory.setPinned(!conversation.isPinned, id: id)
    }

    func rename(id: UUID, to title: String) {
        core.chatHistory.rename(id: id, to: title)
    }

    func title(of chat: AIChatState) -> String {
        core.chatHistory.conversation(id: chat.session.id)?.displayTitle ?? chat.session.title
    }

    func copyDeepLink(toChat id: UUID) {
        core.deepLinkCoordinator.copyLink(toChat: id)
    }

    func copyChat(id: UUID) {
        guard let markdown = markdownTranscript(of: id) else { return }
        Paster.copyPlainText(markdown.text)
        core.showMessage(String(localized: "Chat copied"))
    }

    func exportChat(id: UUID) {
        guard let markdown = markdownTranscript(of: id) else { return }
        let panel = NSSavePanel()
        // A title may hold a slash or a colon, neither of which a file name can.
        panel.nameFieldStringValue = markdown.title.replacing(/[\/:]/, with: "-") + ".md"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try Data(markdown.text.utf8).write(to: url, options: .atomic)
                } catch {
                    core.showMessage(String(localized: "The chat could not be exported."), tone: .danger)
                }
            }
        }
    }

    /// Live wherever a surface holds the chat, so an answer still arriving is included.
    private func markdownTranscript(of id: UUID) -> (title: String, text: String)? {
        guard let session = chats.holder(of: id)?.session ?? core.chatHistory.session(id: id)
        else { return nil }
        let title = core.chatHistory.conversation(id: id)?.displayTitle ?? session.title
        return (title, session.markdownTranscript(title: title))
    }

    func deleteChat(id: UUID) async {
        let title = core.chatHistory.conversation(id: id)?.displayTitle ?? String(localized: "This chat")
        guard
            await core.confirm(
                title: String(localized: "Delete chat?"),
                message: String(localized: "“\(title)” will be removed. This can't be undone."),
                symbol: "trash", confirmTitle: String(localized: "Delete"))
        else { return }
        core.chatGPTSubscription.turns.discardConversation(id: id)
        chats.delete(id: id)
    }

    func deleteAllChats() async {
        guard
            await core.confirm(
                title: String(localized: "Delete all chats?"),
                message: String(
                    localized: """
                        Every saved conversation except pinned ones will be removed. This can't be undone.
                        """),
                symbol: "trash", confirmTitle: String(localized: "Delete All"))
        else { return }
        for conversation in core.chatHistory.conversations where !conversation.isPinned {
            core.chatGPTSubscription.turns.discardConversation(id: conversation.id)
        }
        chats.deleteAll()
    }

    // MARK: - Presets

    var presets: [ChatPreset] { core.chatPresets.presets }
    var prompts: [ChatPrompt] { core.chatPrompts.prompts }

    /// The on-device model takes no standing instructions, so its chats show no preset.
    func offersPresets(for chat: AIChatState) -> Bool {
        model(for: chat)?.isOnDevice != true
    }

    func resetToAssistant(in chat: AIChatState) {
        let live = chat.session.preset.flatMap { core.chatPresets.preset(id: $0.presetID) }
        chat.resetToAssistant(live)
        core.chatHistory.saveAgentConfig(chat.agentConfig, for: chat.session.id)
    }

    func addChatPrompt(_ draft: ChatPrompt) throws(ChatPromptError) {
        try core.chatPrompts.add(draft)
    }

    func updateChatPrompt(_ draft: ChatPrompt) throws(ChatPromptError) {
        try core.chatPrompts.update(draft)
    }

    func deleteChatPrompt(id: UUID) {
        _ = try? core.chatPrompts.remove(id: id)
    }

    func triggerPrompt(_ prompt: ChatPrompt, in chat: AIChatState, argument: String? = nil) {
        let vars = prompt.variables
        if vars.isEmpty {
            let resolved = ChatPromptTemplateEngine.resolve(prompt.body, values: [:])
            insertPromptText(resolved, into: chat)
            return
        }
        var initial: [String: String] = [:]
        if let arg = argument?.trimmingCharacters(in: .whitespacesAndNewlines), !arg.isEmpty {
            let primary = vars.first(where: \.isMultiline) ?? vars[0]
            initial[primary.name] = arg
        } else if let selection = chat.stagedSelectionText, !selection.isEmpty {
            let primary = vars.first(where: \.isMultiline) ?? vars[0]
            initial[primary.name] = selection
        }
        pendingPromptRequest = PendingPromptRequest(
            chatID: chat.session.id,
            prompt: prompt,
            initialValues: initial
        )
    }

    func insertPromptText(_ resolved: String, into chat: AIChatState) {
        let trimmed = resolved.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chat.draft = trimmed
        } else {
            chat.draft += "\n\n" + trimmed
        }
    }

    func resetChatPrompts() {
        try? core.chatPrompts.resetBuiltIns()
    }

    func addChatPreset(_ draft: ChatPreset) throws(ChatPresetError) {
        try core.chatPresets.add(draft)
    }

    func updateChatPreset(_ draft: ChatPreset) throws(ChatPresetError) {
        try core.chatPresets.update(draft)
        chats.followPreset(id: draft.id, to: core.chatPresets.preset(id: draft.id))
    }

    /// Chats it started keep their stamp; only the preset goes.
    func deleteChatPreset(id: UUID) {
        do {
            try core.chatPresets.remove(id: id)
            chats.followPreset(id: id, to: nil)
        } catch {
            core.showMessage(error.localizedDescription, tone: .danger)
        }
    }

    // MARK: - Titles

    /// Asked on the first send, again after an answer if that failed, and never over a rename.
    private func nameIfNeeded(_ chat: AIChatState) {
        let session = chat.session
        guard let conversation = core.chatHistory.conversation(id: session.id),
            conversation.customTitle == nil, conversation.generatedTitle == nil,
            let description = ChatTitle.description(of: session),
            naming[session.id] == nil
        else { return }
        let selection = model(for: chat)
        let servers = titleServers(for: chat, on: selection)
        naming[session.id] = Task {
            let title = await self.title(
                describing: description, with: selection, servers: servers)
            // Whoever cancelled already cleared the entry, which may now be a newer request's.
            guard !Task.isCancelled else { return }
            naming[session.id] = nil
            if let title { core.chatHistory.setGeneratedTitle(title, id: session.id) }
        }
    }

    /// Codex's list is fixed at launch, so a title borrows the reply's servers and may call none.
    private func titleServers(
        for chat: AIChatState, on selection: AIModelSelection?
    ) -> AIToolServerSession? {
        guard case .codex? = selection else { return nil }
        let scope = chat.session.messages.first { $0.role == .user }?.toolScope
        return toolServers(for: chat, scopedTo: scope).map { borrowed in
            AIToolServerSession(rounds: 1, servers: borrowed.servers) { _ in false }
        }
    }

    /// Claude's CLI names sessions itself; every other route is asked once, in a side request.
    private func title(
        describing description: String, with selection: AIModelSelection?,
        servers: AIToolServerSession?
    ) async -> String? {
        if case .claude? = selection, let title = await core.installedAI.claudeTitle(for: description) {
            return title
        }
        guard let selection,
            let provider = try? AIProviderFactory.make(
                selection: selection, settings: core.aiSettings,
                subscription: core.chatGPTSubscription, installedAI: core.installedAI,
                toolServers: servers)
        else { return nil }
        let request = AIRequest(
            instructions: ChatTitle.instructions,
            messages: [AIMessage(role: .user, text: description)])
        var text = ""
        do {
            for try await event in provider.stream(request) {
                if case .text(let delta) = event { text += delta }
                if case .finished = event { break }
            }
        } catch {
            return nil
        }
        return ChatTitle.sanitize(text)
    }

    // MARK: - Either surface

    // MARK: - Selected Text Capture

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
        // Pre-warm Chromium/Electron AX trees passively while user works, without triggering prompts.
        if Permissions.isAccessibilityTrusted() {
            AccessibilityText.warmUp(app: candidate)
        }
    }

    /// Best external app for reading selected text or active-window context, never szcast itself.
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

    /// Pre-captures external selected text automatically when Launcher opens on external apps.
    func prepareSelectionForLauncher(from preferredApp: NSRunningApplication? = nil) {
        guard settings.aiEnabled else { return }
        captureSelectionByDefault(into: chats.quickAI, from: preferredApp, allowCopyFallback: false)
    }

    /// Captures highlighted text via Accessibility without synthesizing ⌘C unless `allowCopyFallback` is enabled.
    func captureSelectionByDefault(
        into chat: AIChatState,
        from preferredApp: NSRunningApplication? = nil,
        allowCopyFallback: Bool = false,
        fallbackSelection: ChatAttachment? = nil,
        onReady: (@MainActor () -> Void)? = nil
    ) {
        selectionCaptureTask?.cancel()
        selectionCaptureTask = nil
        selectionCaptureGeneration += 1
        let generation = selectionCaptureGeneration

        guard settings.aiEnabled else { return }
        guard !chat.isStreaming else {
            onReady?()
            return
        }
        guard let target = resolvedExternalTargetApp(preferred: preferredApp) else {
            chat.replaceAutoSelection(with: fallbackSelection)
            onReady?()
            return
        }

        let detailed = AccessibilityText.readDetailed(in: target)
        if case .text(let extracted) = detailed.selection,
            let bounded = AIAttachmentPolicy.boundedSelection(extracted)
        {
            chat.replaceAutoSelection(bounded, sourceAppName: target.localizedName)
            onReady?()
            return
        }
        if let fallbackSelection {
            chat.replaceAutoSelection(with: fallbackSelection)
            onReady?()
            return
        }
        if detailed.isExplicitlyEmpty {
            chat.replaceAutoSelection(nil)
            onReady?()
            return
        }

        let canPeekCopy = allowCopyFallback
            && Permissions.isAccessibilityTrusted()
            && target.bundleIdentifier != "com.apple.finder"
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
        if onReady != nil && !canPeekCopy {
            chat.replaceAutoSelection(nil)
            onReady?()
            return
        }

        // Clear stale selection first while briefly probing unwarmed Electron/web views.
        chat.replaceAutoSelection(nil)
        let delay: Duration = onReady == nil ? .milliseconds(50) : .milliseconds(35)
        let peekAttempts = onReady == nil ? 8 : 4
        selectionCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, self.selectionCaptureGeneration == generation else { return }
            guard !chat.isStreaming, !target.isTerminated else {
                if self.settings.aiEnabled { onReady?() }
                return
            }

            let retried = AccessibilityText.readDetailed(in: target)
            if case .text(let extracted) = retried.selection,
                let bounded = AIAttachmentPolicy.boundedSelection(extracted)
            {
                chat.replaceAutoSelection(bounded, sourceAppName: target.localizedName)
                if self.settings.aiEnabled { onReady?() }
                return
            }
            if retried.isExplicitlyEmpty {
                if self.settings.aiEnabled { onReady?() }
                return
            }

            guard canPeekCopy,
                NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
            else {
                if self.settings.aiEnabled { onReady?() }
                return
            }

            if let copied = await self.core.textInjector.peekSelectionWithoutActivating(
                from: target, attempts: peekAttempts),
                !Task.isCancelled,
                self.selectionCaptureGeneration == generation,
                !chat.isStreaming,
                let bounded = AIAttachmentPolicy.boundedSelection(copied)
            {
                chat.replaceAutoSelection(bounded, sourceAppName: target.localizedName)
            }
            if !Task.isCancelled, self.selectionCaptureGeneration == generation, self.settings.aiEnabled {
                onReady?()
            }
        }
    }

    private func captureSelectionOnWindowActivation() {
        guard settings.aiEnabled, !core.isCapturingSelection else { return }
        if let lastShow = lastExplicitWindowShowAt,
            ContinuousClock.now - lastShow < .seconds(1)
        {
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard let self,
                self.settings.aiEnabled,
                !self.core.isCapturingSelection,
                NSApp.isActive,
                NSApp.modalWindow == nil,
                NSApp.keyWindow?.identifier == AIChatWindowChrome.windowIdentifier,
                !self.chats.window.isStreaming,
                !self.chats.window.hasPersistentStaging
            else { return }
            if let lastShow = self.lastExplicitWindowShowAt,
                ContinuousClock.now - lastShow < .seconds(1)
            {
                return
            }
            self.captureSelectionByDefault(
                into: self.chats.window,
                from: self.lastExternalApp,
                allowCopyFallback: false)
        }
    }

    func removeSelectedText(in chat: AIChatState) {
        selectionCaptureTask?.cancel()
        selectionCaptureGeneration += 1
        chat.removeSelection()
    }

    private func readSelectionWithFallback(
        from targetApp: NSRunningApplication?,
        restoreWindow: NSWindow?,
        returnToQuickAI: Bool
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
        } else if let restoreWindow {
            NSApp.activate(ignoringOtherApps: true)
            restoreWindow.makeKeyAndOrderFront(nil)
        }
        core.isCapturingSelection = false
        guard let copied, let bounded = AIAttachmentPolicy.boundedSelection(copied) else { return nil }
        return (bounded, target.localizedName)
    }

    @ObservationIgnored private var pendingSendTasks: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] = [:]

    @discardableResult
    func send(_ rawInput: String, in chat: AIChatState) -> Bool {
        guard settings.aiEnabled else { return false }
        let chatKey = ObjectIdentifier(chat)
        pendingSendTasks[chatKey]?.task.cancel()
        pendingSendTasks[chatKey] = nil
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var input = rawInput
        if trimmed.hasPrefix("/"), !trimmed.hasPrefix("//") {
            let body = String(trimmed.dropFirst())
            let split = body.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            let token = split.first.map(String.init) ?? ""
            let remainder = split.count > 1 ? String(split[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            if let prompt = core.chatPrompts.prompt(matching: token) {
                let vars = prompt.variables
                if vars.isEmpty {
                    let resolved = ChatPromptTemplateEngine.resolve(prompt.body, values: [:])
                    input = remainder.isEmpty ? resolved : "\(resolved)\n\n\(remainder)"
                } else if remainder.isEmpty {
                    triggerPrompt(prompt, in: chat)
                    return false
                } else {
                    let targetVar = vars.first(where: \.isMultiline) ?? vars[0]
                    if let url = ChatPromptTemplateEngine.urlCandidate(in: remainder) {
                        let expectedSessionID = chat.session.id
                        let expectedInput = rawInput
                        let wasWindow = (chat === chats.window)
                        let wasQuickAI = (chat === chats.quickAI)
                        let sendToken = UUID()
                        let task = Task { @MainActor [weak self, weak chat] in
                            defer {
                                if self?.pendingSendTasks[chatKey]?.token == sendToken {
                                    self?.pendingSendTasks[chatKey] = nil
                                }
                            }
                            guard let self, let chat, !Task.isCancelled,
                                  self.settings.aiEnabled, !chat.isStreaming
                            else { return }
                            let fetched = (try? await ChatPromptURLFetcher.fetchReadableText(from: url)) ?? ""
                            guard !Task.isCancelled,
                                  self.settings.aiEnabled,
                                  !chat.isStreaming,
                                  chat.session.id == expectedSessionID,
                                  !wasWindow || chat === self.chats.window,
                                  !wasQuickAI || chat === self.chats.quickAI
                            else { return }
                            let value = fetched.isEmpty ? remainder : "Source: \(url.absoluteString)\n\n\(fetched)"
                            let expanded = ChatPromptTemplateEngine.resolve(prompt.body, values: [targetVar.name: value])
                            if self.dispatchSend(expanded, in: chat) {
                                if chat === self.chats.window, chat.draft == expectedInput { chat.draft = "" }
                                if chat === self.chats.quickAI, self.core.palette.query == expectedInput {
                                    self.core.palette.query = ""
                                }
                            }
                        }
                        pendingSendTasks[chatKey] = (token: sendToken, task: task)
                        return false
                    }
                    input = ChatPromptTemplateEngine.resolve(prompt.body, values: [targetVar.name: remainder])
                }
            } else if chat.agentConfig.isEnabled {
                let skills = AgentSkillLoader.loadSkills(workDirectory: chat.agentConfig.workDirectoryURL)
                if let skill = AgentSkillLoader.matchingSkill(token, among: skills) {
                    input = remainder.isEmpty
                        ? "## Skill: \(skill.name)\n\n\(skill.body)"
                        : "## Skill: \(skill.name)\n\n\(skill.body)\n\n## Request\n\(remainder)"
                }
            }
        }
        if input.contains("@selection") {
            let target = resolvedExternalTargetApp()
            let live = readSelectionSynchronously(from: target)?.text
            if let resolved = live ?? chat.stagedSelectionText {
                // Avoid sending the selection both inline (`@selection`) and as a fenced attachment.
                return dispatchSend(
                    input.replacingOccurrences(of: "@selection", with: resolved), in: chat,
                    consumeSelection: true)
            }
            if let target, Permissions.isAccessibilityTrusted(), !chat.isStreaming {
                let restoreWindow = chat === chats.window ? NSApp.keyWindow : nil
                let returnToQuickAI = chat === chats.quickAI && paletteCoordinator.isShowing(.ai)
                let expectedSessionID = chat.session.id
                let expectedInput = rawInput
                let wasWindow = (chat === chats.window)
                let wasQuickAI = (chat === chats.quickAI)
                let capturedInput = input
                let sendToken = UUID()
                let task = Task { @MainActor [weak self, weak chat] in
                    defer {
                        if self?.pendingSendTasks[chatKey]?.token == sendToken {
                            self?.pendingSendTasks[chatKey] = nil
                        }
                    }
                    guard let self, let chat, !Task.isCancelled, self.settings.aiEnabled, !chat.isStreaming else { return }
                    let captured = await self.readSelectionWithFallback(
                        from: target, restoreWindow: restoreWindow, returnToQuickAI: returnToQuickAI)
                    guard !Task.isCancelled,
                          self.settings.aiEnabled,
                          !chat.isStreaming,
                          chat.session.id == expectedSessionID,
                          !wasWindow || chat === self.chats.window,
                          !wasQuickAI || chat === self.chats.quickAI
                    else { return }
                    let replacement = captured?.text ?? "(no selection)"
                    let resolvedInput = capturedInput.replacingOccurrences(of: "@selection", with: replacement)
                    if self.dispatchSend(resolvedInput, in: chat, consumeSelection: true) {
                        if chat === self.chats.window, chat.draft == expectedInput { chat.draft = "" }
                        if chat === self.chats.quickAI, self.core.palette.query == expectedInput {
                            self.core.palette.query = ""
                        }
                    }
                }
                pendingSendTasks[chatKey] = (token: sendToken, task: task)
                return false
            }
            return dispatchSend(
                input.replacingOccurrences(of: "@selection", with: "(no selection)"), in: chat)
        }
        return dispatchSend(input, in: chat)
    }

    @discardableResult
    private func dispatchSend(
        _ input: String, in chat: AIChatState, consumeSelection: Bool = false
    ) -> Bool {
        do {
            var textToSend = input
            var forceWebSearch = false
            if textToSend.hasPrefix("@web ") {
                textToSend = String(textToSend.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                forceWebSearch = true
            } else if textToSend == "@web" {
                textToSend = ""
                forceWebSearch = true
            }
            if textToSend.contains("@clipboard") {
                let clip = NSPasteboard.general.string(forType: .string) ?? ""
                textToSend = textToSend.replacingOccurrences(of: "@clipboard", with: clip.isEmpty ? "(empty clipboard)" : clip)
            }
            if chat.agentConfig.isEnabled,
               let workDir = chat.agentConfig.workDirectoryURL,
               let fileMentions = WorkDirectoryFileIndex.resolveFileMentions(in: textToSend, workDirectory: workDir)
            {
                textToSend += "\n\n" + fileMentions
            }
            let address = MCPComposerAddress.parse(textToSend, slugs: core.mcpCoordinator.slugs)
            let resolvedProvider = try provider(for: chat, scopedTo: address.slug)
            if consumeSelection { chat.removeSelection() }
            let sent = chat.send(
                address.rest, using: resolvedProvider,
                model: model(for: chat), webSearch: forceWebSearch || webSearch(for: chat),
                instructions: instructions(for: chat), contextBudget: contextBudget(for: chat),
                toolScope: address.slug)
            // Named while the answer streams, so the sidebar has a title before the reply ends.
            if sent { nameIfNeeded(chat) }
            return sent
        } catch {
            chat.report(error.localizedDescription)
            return false
        }
    }

    /// The same question, asked of whichever model is selected now, of the server it named.
    func regenerate(in chat: AIChatState) {
        guard settings.aiEnabled else { return }
        let scope = chat.session.messages.last { $0.role == .user }?.toolScope
        do {
            chat.regenerate(
                using: try provider(for: chat, scopedTo: scope),
                model: model(for: chat), webSearch: webSearch(for: chat),
                instructions: instructions(for: chat), contextBudget: contextBudget(for: chat))
        } catch {
            chat.report(error.localizedDescription)
        }
    }

    func isWebSearchEnabled(for chat: AIChatState) -> Bool {
        if chat.agentConfig.isEnabled {
            return chat.agentConfig.webSearchEnabled
        }
        return chat.webSearchOverride ?? chat.session.preset?.webSearchEnabled ?? core.aiSettings.webSearchEnabled
    }

    func setWebSearchEnabled(_ enabled: Bool, in chat: AIChatState) {
        if chat.agentConfig.isEnabled {
            chat.agentConfig.webSearchEnabled = enabled
            core.chatHistory.saveAgentConfig(chat.agentConfig, for: chat.session.id)
        } else if chat.session.preset != nil {
            chat.webSearchOverride = enabled
        } else {
            chat.webSearchOverride = nil
            core.aiSettings.webSearchEnabled = enabled
        }
    }

    private func webSearch(for chat: AIChatState) -> Bool {
        isWebSearchEnabled(for: chat) && capabilities(for: chat).webSearch
    }

    private func instructions(for chat: AIChatState) -> String? {
        let base: String?
        if let preset = chat.session.preset {
            base = AIInstructions.compose(
                presetInstructions: preset.effectiveInstructions,
                preambleEnabled: core.aiSettings.systemPromptEnabled,
                offersChoices: core.aiSettings.choicesEnabled,
                artifactsEnabled: chat.artifactsEnabled,
                responseLength: core.aiSettings.responseLength,
                model: model(for: chat))
        } else {
            base = AIInstructions.compose(
                userPrompt: core.aiSettings.systemPrompt,
                isEnabled: core.aiSettings.systemPromptEnabled,
                offersChoices: core.aiSettings.choicesEnabled,
                artifactsEnabled: chat.artifactsEnabled,
                responseLength: core.aiSettings.responseLength,
                model: model(for: chat))
        }
        guard chat.agentConfig.isEnabled,
              model(for: chat)?.runsItsOwnTools == false,
              capabilities(for: chat).tools,
              let agentSection = agentInstructions(for: chat)
        else { return base }
        if let base, !base.isEmpty {
            return base + "\n\n" + agentSection
        }
        return agentSection
    }

    private func provider(for chat: AIChatState, scopedTo slug: String?) throws -> any AIProvider {
        if model(for: chat)?.runsItsOwnTools == true {
            return try provider(for: chat, toolServers: toolServers(for: chat, scopedTo: slug))
        }
        let agentContext = chat.agentConfig.isEnabled ? agentExecutionContext(for: chat) : nil
        let tools = capabilities(for: chat).tools
            ? tools(for: chat, scopedTo: slug, agentContext: agentContext)
            : []
        guard !tools.isEmpty else { return try provider(for: chat) }
        let chatID = chat.session.id
        let confirmSystem: @Sendable (AIToolCall) async -> Bool = { [weak self, weak chat] toolCall in
            await self?.confirmSystemTool(toolCall, in: chat) ?? false
        }
        let session = AIToolSession(
            tools: tools, maxCalls: core.aiSettings.toolRounds.limit
        ) { [mcp = core.mcpCoordinator, history = core.chatHistory] call in
            if let agentContext, AgentWorkspaceToolService.isAgentTool(call.name) {
                return await AgentWorkspaceToolService.invoke(call, context: agentContext)
            }
            if AgenticToolService.shared.isAgenticTool(call.name) {
                return await AgenticToolService.shared.invoke(
                    call, historyStore: history, approval: confirmSystem)
            }
            return await mcp.invoke(call, in: chatID)
        }
        if case .openCode? = model(for: chat) {
            return try provider(for: chat, toolSession: session)
        }
        return AIToolLoopProvider(
            base: try provider(for: chat), tools: session.tools, maxRounds: session.maxCalls,
            invoke: session.invoke)
    }

    /// The same narrowing as `tools(for:scopedTo:)`, for a client that starts its own servers.
    private func toolServers(for chat: AIChatState, scopedTo slug: String?) -> AIToolServerSession? {
        guard capabilities(for: chat).tools, chat.toolScope.isEnabled else { return nil }
        let excluded = chat.toolScope.excluded
        let chatID = chat.session.id
        let mcp = core.mcpCoordinator
        return AIToolServerSession(rounds: core.aiSettings.toolRounds.limit) {
            await mcp.toolServers(scopedTo: slug).filter { !excluded.contains($0.handle) }
        } consent: { call in
            await mcp.permit(call, in: chatID)
        }
    }

    /// `@server` narrows a turn further, but never past what the chat's tools menu switched off.
    private func tools(
        for chat: AIChatState,
        scopedTo slug: String?,
        agentContext: AgentExecutionContext? = nil
    ) -> [AITool] {
        var list: [AITool] = []
        if let agentContext {
            list.append(contentsOf: AgentWorkspaceToolService.tools(for: agentContext))
        }
        guard chat.toolScope.isEnabled else { return list }
        let excluded = chat.toolScope.excluded
        let mcpTools = core.mcpCoordinator.tools(scopedTo: slug).filter { tool in
            guard let route = MCPToolName.parse(tool.name) else { return true }
            return !excluded.contains(route.slug)
        }
        list.append(contentsOf: mcpTools)
        if slug == nil || slug == "system" {
            list.append(contentsOf: AgenticToolService.shared.tools)
        }
        return list
    }

    // MARK: - Agent Mode

    func toggleAgentMode(_ enabled: Bool, in chat: AIChatState) {
        chat.agentConfig.isEnabled = enabled
        core.chatHistory.saveAgentConfig(chat.agentConfig, for: chat.session.id)
    }

    func chooseWorkDirectory(for chat: AIChatState) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Select Work Folder")
        panel.message = String(localized: "Choose the workspace folder Agent Mode can inspect and edit.")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                chat.agentConfig.workDirectoryPath = url.path
                chat.agentConfig.isEnabled = true
                core.chatHistory.saveAgentConfig(chat.agentConfig, for: chat.session.id)
            }
        }
    }

    func clearWorkDirectory(in chat: AIChatState) {
        chat.agentConfig.workDirectoryPath = nil
        core.chatHistory.saveAgentConfig(chat.agentConfig, for: chat.session.id)
    }

    func setAgentMemoryEnabled(_ enabled: Bool?, in chat: AIChatState) {
        chat.agentConfig.memoryEnabled = enabled
        core.chatHistory.saveAgentConfig(chat.agentConfig, for: chat.session.id)
    }

    func effectiveAgentMemoryEnabled(for chat: AIChatState) -> Bool {
        chat.agentConfig.memoryEnabled ?? core.aiSettings.agentMemoryEnabled
    }

    private func agentInstructions(for chat: AIChatState) -> String? {
        var sections: [String] = []
        let folder = chat.agentConfig.workDirectoryPath ?? "No work folder selected yet"
        sections.append(
            """
            ## Agent Mode
            Active work folder: \(folder)
            Tools available: Read, Write, Edit, Bash, ListFiles, AskUserQuestion, spawn_subagent\
            \(chat.agentConfig.webSearchEnabled ? ", web_search" : "").
            Read files before editing them. Keep changes scoped cleanly inside the work folder.
            """
        )

        let skills = AgentSkillLoader.loadSkills(workDirectory: chat.agentConfig.workDirectoryURL)
        if !skills.isEmpty {
            let list = skills.prefix(25).map { "- /\($0.slug): \($0.description) (\($0.filePath))" }
                .joined(separator: "\n")
            sections.append("## Available Skills\nRead the matching SKILL.md if a task needs it:\n\(list)")
        }

        if effectiveAgentMemoryEnabled(for: chat),
           let memory = AgentMemoryLoader.loadMemory(workDirectory: chat.agentConfig.workDirectoryURL)
        {
            sections.append("## Workspace Memory (memory/MEMORY.md)\n\(memory)")
        }
        return sections.joined(separator: "\n\n")
    }

    private typealias AgentConfirmFn = @Sendable (AgentToolCapability, String, String) async -> Bool
    private typealias AgentQuestionFn = @Sendable (AgentQuestionPrompt) async -> String
    private typealias AgentSubagentFn = @Sendable (AgentSubagentMode, String, Int) async -> String

    private func agentExecutionContext(for chat: AIChatState) -> AgentExecutionContext {
        let workDir = chat.agentConfig.workDirectoryURL
        let confirmAction: AgentConfirmFn = { [weak self, weak chat] cap, title, detail in
            await self?.confirmAgentCapability(cap, title: title, detail: detail, in: chat) ?? false
        }
        let askQuestion: AgentQuestionFn = { [weak chat] prompt in
            guard let chat else { return "Chat unavailable." }
            return await chat.askAgentQuestion(prompt)
        }
        let runSubagent: AgentSubagentFn = { [weak self, weak chat] mode, task, rounds in
            guard let self, let chat else { return "Subagent unavailable." }
            return await self.executeSubagent(
                mode: mode, task: task, maxRounds: rounds, parentChat: chat, confirm: confirmAction)
        }
        let runWebSearch: @Sendable (String) async -> String = { [weak self] query in
            guard let self else { return "Search unavailable." }
            return await self.runAgentWebSearch(query)
        }
        return AgentExecutionContext(
            chatID: chat.session.id,
            workDirectory: workDir,
            allowSubagents: true,
            allowQuestions: true,
            allowWebSearch: chat.agentConfig.webSearchEnabled,
            isReadOnly: false,
            confirmAction: confirmAction,
            askQuestion: askQuestion,
            runSubagent: runSubagent,
            runWebSearch: runWebSearch
        )
    }

    private func confirmAgentCapability(
        _ capability: AgentToolCapability, title: String, detail: String, in chat: AIChatState?
    ) async -> Bool {
        if let chat, chat.agentApprovedCapabilities.contains(capability.rawValue) {
            return true
        }
        let allowAlways = String(localized: "Always Allow in Chat")
        let answer = await core.choose(
            title: title,
            message: detail,
            symbol: capability == .shellExecution ? "terminal" : "doc.badge.gearshape",
            options: [
                DialogAction(title: allowAlways),
                DialogAction(title: String(localized: "Allow Once")),
                DialogAction(title: String(localized: "Deny"), role: .cancel)
            ],
            defaultIndex: 2
        )
        if answer == 0 {
            chat?.agentApprovedCapabilities.insert(capability.rawValue)
            return true
        }
        return answer == 1
    }

    private func confirmSystemTool(_ call: AIToolCall, in chat: AIChatState?) async -> Bool {
        let approvalKey = "system:\(call.name)"
        if let chat, chat.agentApprovedCapabilities.contains(approvalKey) {
            return true
        }
        let toolTitle = AgenticToolService.shared.tools.first { $0.name == call.name }?.title ?? call.name
        let answer = await core.choose(
            title: String(localized: "Allow System Tool?"),
            message: String(localized: "The model wants to run \(toolTitle) (\(call.name))."),
            symbol: "lock.shield",
            options: [
                DialogAction(title: String(localized: "Always Allow in Chat")),
                DialogAction(title: String(localized: "Allow Once")),
                DialogAction(title: String(localized: "Deny"), role: .cancel)
            ],
            defaultIndex: 2
        )
        if answer == 0 {
            chat?.agentApprovedCapabilities.insert(approvalKey)
            return true
        }
        return answer == 1
    }

    private func executeSubagent(
        mode: AgentSubagentMode,
        task: String,
        maxRounds: Int,
        parentChat: AIChatState,
        confirm: @escaping @Sendable (AgentToolCapability, String, String) async -> Bool
    ) async -> String {
        let childContext = AgentExecutionContext(
            chatID: parentChat.session.id,
            workDirectory: parentChat.agentConfig.workDirectoryURL,
            allowSubagents: false,
            allowQuestions: false,
            allowWebSearch: parentChat.agentConfig.webSearchEnabled,
            isReadOnly: mode == .explore,
            confirmAction: confirm,
            askQuestion: { _ in "Not allowed in subagent." },
            runSubagent: { _, _, _ in "Nested subagents are disabled." },
            runWebSearch: { [weak self] query in
                guard let self else { return "Search unavailable." }
                return await self.runAgentWebSearch(query)
            }
        )
        let subTools = AgentWorkspaceToolService.tools(for: childContext)
        do {
            let base = try provider(for: parentChat)
            let loop = AIToolLoopProvider(base: base, tools: subTools, maxRounds: maxRounds) { call in
                await AgentWorkspaceToolService.invoke(call, context: childContext)
            }
            let folderNote = parentChat.agentConfig.workDirectoryPath ?? "No work folder set"
            let sysPrompt = """
            You are an isolated \(mode.rawValue) subagent operating inside \(folderNote).
            Finish only the delegated task concisely and return structured findings. Do not ask follow-ups.
            """
            let req = AIRequest(
                instructions: sysPrompt,
                messages: [AIMessage(role: .user, text: task)],
                webSearch: false,
                tools: subTools
            )
            var collected = ""
            for try await event in loop.stream(req) {
                if case .text(let delta) = event {
                    collected += delta
                }
            }
            let trimmed = collected.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Subagent finished with no output." : trimmed
        } catch {
            return "Subagent failed: \(error.localizedDescription)"
        }
    }

    private func runAgentWebSearch(_ rawQuery: String) async -> String {
        let provider = core.aiSettings.webSearchProvider
        let key = core.aiSettings.webSearchAPIKey(for: provider) ?? ""
        let resolvedProvider: WebSearchProvider =
            (!provider.requiresAPIKey || !key.isEmpty) ? provider : .duckDuckGo
        do {
            let results = try await WebSearchService().search(
                query: rawQuery,
                provider: resolvedProvider,
                apiKey: key
            )
            guard !results.isEmpty else {
                return "No web search results found for “\(rawQuery)”."
            }
            return results.enumerated().map { idx, item in
                let snippet = item.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                let body = snippet.isEmpty ? "" : "\n\(snippet)"
                return "[\(idx + 1)] \(item.title) — \(item.url.absoluteString)\(body)"
            }.joined(separator: "\n\n")
        } catch {
            return "Web search error: \(error.localizedDescription)"
        }
    }

    var mcpServers: [MCPServer] { core.mcpCoordinator.servers }

    func setToolsEnabled(_ enabled: Bool, in chat: AIChatState) {
        chat.toolScope.isEnabled = enabled
    }

    func artifacts(in chat: AIChatState) -> [ChatArtifactItem] {
        var result: [ChatArtifactItem] = []
        for message in chat.session.messages where message.role == .assistant {
            let blocks = MarkdownBlock.parse(ChatChoices.split(message.text).text, midStream: false)
            for (index, snippet) in MarkdownBlock.codeSnippets(in: blocks).enumerated() {
                guard let kind = ChatArtifactKind.from(language: snippet.language) else { continue }
                result.append(
                    ChatArtifactItem(
                        id: "\(message.id.uuidString)-\(index)", kind: kind, code: snippet.code))
            }
        }
        return result
    }

    func toggleToolServer(_ slug: String, in chat: AIChatState) {
        chat.toolScope.toggle(slug)
    }

    func showMCPSettings() {
        settingsCoordinator.showSettings(tab: .ai)
    }

    func showDictationSettings() {
        settingsCoordinator.showSettings(tab: .dictation)
    }

    /// The server a draft is addressed to, so the composer can show it as a chip while typing.
    func addressedServer(in draft: String) -> MCPServer? {
        MCPComposerAddress.parse(draft, slugs: core.mcpCoordinator.slugs).slug
            .flatMap { core.mcpCoordinator.server(slug: $0) }
    }

    func stopResponse(in chat: AIChatState) {
        chat.cancel()
    }

    func copyLastResponse(in chat: AIChatState) {
        guard let text = chat.lastAssistantText else { return }
        Paster.copyPlainText(text)
    }

    /// What the chat's model can take; the composer offers only what applies.
    func capabilities(for chat: AIChatState) -> AIModelCapabilities {
        let base: AIModelCapabilities
        switch model(for: chat) {
        case .appleIntelligence?: base = .appleIntelligence
        case .localText?: base = .none
        case .codex?: base = .codex
        case .claude?: base = .claudeCommand
        case .openCode(let model, _)?:
            let entry = core.installedAI.status(for: .openCode).models.first { $0.id == model }
            base = AIModelCapabilities(
                images: entry?.acceptsImages == true, documents: false, webSearch: false,
                tools: entry?.supportsTools == true)
        case .grok?, .cursor?:
            base = .none
        case .api(let connection, let model, _)?:
            base = core.aiSettings.connection(id: connection)?.capabilities(for: model)
                ?? AIModelCapabilities.none
        case nil: base = AIModelCapabilities.none
        }

        if base.webSearch
            || !core.aiSettings.webSearchProvider.requiresAPIKey
            || core.aiSettings.hasWebSearchAPIKey(for: core.aiSettings.webSearchProvider)
        {
            return AIModelCapabilities(
                images: base.images,
                documents: base.documents,
                webSearch: true,
                tools: base.tools)
        }
        return base
    }

    /// How much history the chat's route can hold; the on-device window is far smaller.
    func contextBudget(for chat: AIChatState) -> Int {
        model(for: chat)?.isOnDevice == true
            ? AppleIntelligence.contextBudget : ChatSession.defaultTextBudget
    }

    /// The context card's facts; the gauge redraws per flush, so it skips the card's model title.
    func contextReport(for chat: AIChatState, detailed: Bool = true) -> ChatContextReport {
        let session = chat.session
        let budget = contextBudget(for: chat)
        let can = capabilities(for: chat)
        let scope = chat.toolScope
        return ChatContextReport(
            modelTitle: detailed ? selectedModelTitle(for: chat) : "",
            historyBytes: session.historyBytes, budget: budget,
            sentMessages: session.sentMessageCount(textBudget: budget),
            totalMessages: session.historyMessages.count,
            stagedFiles: chat.pendingAttachments.count,
            stagedBytes: chat.pendingAttachments.reduce(0) { $0 + $1.payload.byteCount },
            usage: chat.usage,
            systemPrompt: session.preset != nil || core.aiSettings.systemPromptEnabled,
            webSearch: webSearch(for: chat),
            toolServers: can.tools && scope.isEnabled
                ? mcpServers.count { scope.allows($0.slug) } : 0)
    }

    // MARK: - Attachments

    /// ⌘V stages a file, read off-main; false hands the chord back to the field editor.
    func attachPastedFile(files: [URL], to chat: AIChatState) -> Bool {
        let pasteboard = NSPasteboard.general
        // A copied text selection often carries a TIFF too; only a board with no string is a picture.
        let pasted =
            files.isEmpty && pasteboard.string(forType: .string) == nil
            ? pasteboard.availableType(from: [.png, .tiff]).flatMap { pasteboard.data(forType: $0) }
            : nil
        guard !files.isEmpty || pasted != nil else { return false }
        if let refusal = unattachable(files, in: chat) {
            core.showMessage(refusal.message, tone: .neutral)
            return true
        }
        if pasted != nil, !capabilities(for: chat).images {
            core.showMessage(ChatAttachmentRefusal.imagesUnsupported.message, tone: .neutral)
            return true
        }
        stage(files: files, pasted: pasted, into: chat)
        return true
    }

    /// A drop or the paperclip: the same refusals as a paste, since the route is what decides.
    func attach(files: [URL], to chat: AIChatState) {
        let files = files.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        if let refusal = unattachable(files, in: chat) {
            core.showMessage(refusal.message, tone: .neutral)
            return
        }
        stage(files: files, pasted: nil, into: chat)
    }

    /// An accessory app must activate first, or the panel opens behind the frontmost app.
    func chooseFiles(for chat: AIChatState) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Attach")
        panel.message = String(
            localized: "Choose images, PDFs or text files to send with your next message.")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor [weak self] in
                self?.attach(files: urls, to: chat)
            }
        }
    }

    func clearAttachments(in chat: AIChatState) {
        chat.clearAttachments()
    }

    func removeAttachment(_ id: UUID, in chat: AIChatState) {
        chat.removeAttachment(id)
    }

    /// The first refusal the current route forces, so a paste explains itself rather than dropping.
    private func unattachable(_ files: [URL], in chat: AIChatState) -> ChatAttachmentRefusal? {
        let can = capabilities(for: chat)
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

    /// Files first, raw bytes as fallback; the chord is consumed, never pasting a path.
    private func stage(files: [URL], pasted: Data?, into chat: AIChatState) {
        let generation = chat.stagingGeneration
        Task { [weak self, weak chat] in
            let read = await Task.detached(priority: .userInitiated) {
                () -> [ChatAttachmentReader.Outcome] in
                if !files.isEmpty { return files.map(ChatAttachmentReader.read) }
                return pasted.map { [ChatAttachmentReader.image($0)] } ?? []
            }.value
            guard let self, let chat else { return }
            guard generation == chat.stagingGeneration else {
                core.showMessage(
                    String(localized: "That file was still loading and did not make it into the chat."),
                    tone: .neutral)
                return
            }
            // Stops at the first refusal so a mixed paste says which file it could not take.
            for outcome in read {
                switch outcome {
                case .failed(let refusal):
                    core.showMessage(refusal.message, tone: .neutral)
                    return
                case .staged(let item):
                    let attachment = ChatAttachment(
                        payload: item.payload, name: item.name, preview: item.preview)
                    if let refusal = chat.attach(attachment) {
                        core.showMessage(refusal.message, tone: .neutral)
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
            case .claude, .grok, .openCode, .cursor:
                core.installedAI.status(for: kind).phase == .checking
            }
        }
    }

    var modelGroups: [AIModelOptionGroup] {
        AIModelOption.availableGroups(
            settings: core.aiSettings, subscription: core.chatGPTSubscription,
            installedAI: core.installedAI)
    }

    /// The chat's own model while it is still reachable; otherwise the default a new chat takes.
    func model(for chat: AIChatState) -> AIModelSelection? {
        chats.model(for: chat, defaultModel: core.aiSettings.defaultModel, isReachable: isReachable)
    }

    /// A route removed in Settings falls back to the default rather than failing the chat.
    private func isReachable(_ selection: AIModelSelection) -> Bool {
        switch selection {
        case .appleIntelligence:
            return true
        case .localText(let model):
            return DictationTextModel(rawValue: model)
                .map { DictationLlamaServerManager.resolveGGUFModel(for: $0) != nil } ?? false
        case .api(let connection, let model, _):
            return core.aiSettings.connection(id: connection)?.models.contains(model) == true
        case .codex, .claude, .grok, .openCode, .cursor:
            return selection.source.installedKind.map {
                core.aiSettings.enabledInstalledProviders.contains($0)
            } ?? false
        }
    }

    private func provider(
        for chat: AIChatState, toolServers: AIToolServerSession? = nil,
        toolSession: AIToolSession? = nil
    ) throws -> any AIProvider {
        guard let selection = model(for: chat) else {
            throw AIProviderError.unavailable(String(localized: "Choose a default AI model in Settings."))
        }
        return try AIProviderFactory.make(
            selection: selection, settings: core.aiSettings,
            subscription: core.chatGPTSubscription, installedAI: core.installedAI,
            toolServers: toolServers, toolSession: toolSession)
    }

    /// szcast runs a local server itself only while some live chat's route cannot.
    var everyChatRunsItsOwnTools: Bool {
        chats.everyChatRunsItsOwnTools(
            defaultModel: core.aiSettings.defaultModel, isReachable: isReachable)
    }

    func selectedModelTitle(for chat: AIChatState) -> String {
        modelTitle(of: model(for: chat), among: modelOptions)
    }

    /// Shortened here, not by layout: a flexible label would take the row from the search field.
    func modelTitle(of selected: AIModelSelection?, among options: [AIModelOption]) -> String {
        guard let selected else { return String(localized: "Choose Model") }
        let title = options.first { $0.matches(selected) }?.title ?? selected.model
        guard title.count > Self.maxModelTitleLength else { return title }
        let keep = Self.maxModelTitleLength / 2
        return "\(title.prefix(keep))…\(title.suffix(keep))"
    }

    private static let maxModelTitleLength = 26

    func selectedModelIcon(for chat: AIChatState) -> PopoverMenuIcon {
        modelIcon(of: model(for: chat))
    }

    /// From the selection, not the loaded list: the list arrives after the picker first paints.
    func modelIcon(of selected: AIModelSelection?) -> PopoverMenuIcon {
        switch selected {
        case .appleIntelligence?: return AIModelOption.appleIntelligenceIcon
        case .localText(let model)?: return AIModelOption.icon(AIBrand.resolve(model: model))
        case .codex?: return .asset(AIBrand.openAI.assetName)
        case .claude?: return .asset(AIBrand.claude.assetName)
        case .grok?: return .asset(AIBrand.grok.assetName)
        case .cursor?: return AIModelOption.cursorIcon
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
        core.mcpCoordinator.warmUp()
    }

    /// Fetches the list so the title is a name, and a default can resolve without Settings.
    func warmUpModelList() {
        guard let stored = core.aiSettings.defaultModel else {
            prepareModelSwitcher()
            core.aiSettings.resolveDefaultModel()
            return
        }
        // Only an installed route needs checking; every other one is already settled on disk.
        if stored.source.installedKind != nil { prepareModelSwitcher() }
    }

    /// The chat keeps the pick; the default follows it, so the next new chat starts there too.
    func selectModel(_ option: AIModelOption, in chat: AIChatState) {
        let previous = model(for: chat)
        let selection = AIModelOption.withDefaultEffort(
            option.selection, settings: core.aiSettings,
            subscription: core.chatGPTSubscription, installedAI: core.installedAI)
        chat.setModel(selection)
        core.aiSettings.select(selection)
        if previous?.runsItsOwnTools == true, !selection.runsItsOwnTools {
            core.mcpCoordinator.warmUp()
        }
    }

    func reasoningEfforts(for chat: AIChatState) -> [ChatGPTSubscription.Effort] {
        AIModelOption.efforts(
            for: model(for: chat), settings: core.aiSettings,
            subscription: core.chatGPTSubscription, installedAI: core.installedAI)
    }

    func selectedReasoningTitle(for chat: AIChatState) -> String {
        guard let selected = model(for: chat)?.effort,
            let effort = reasoningEfforts(for: chat).first(where: { $0.id == selected })
        else { return String(localized: "Reasoning") }
        return effort.title
    }

    func selectReasoningEffort(_ effort: ChatGPTSubscription.Effort, in chat: AIChatState) {
        guard let selection = model(for: chat)?.withEffort(effort.id) else { return }
        chat.setModel(selection)
        core.aiSettings.select(selection)
    }

    @discardableResult
    func prepareModelSwitcher() -> Task<Void, Never> {
        core.applyInstalledAILifecycle()
    }

    func showSettings() {
        showSettings(revealing: nil)
    }

    func showChatSettings() {
        showSettings(revealing: .section(.aiChat))
    }

    func showChatPresetSettings() {
        showSettings(revealing: .section(.aiChatPresets))
    }

    func showPromptSettings() {
        showSettings(revealing: .section(.aiChatPrompts))
    }

    private func showSettings(revealing target: SettingsTarget?) {
        if paletteCoordinator.isVisible { paletteCoordinator.hidePalette(restoreFocus: false) }
        settingsCoordinator.showSettings(tab: .ai, revealing: target)
    }

    func availability(for chat: AIChatState) -> String? {
        do {
            _ = try provider(for: chat)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// What the context card lays out; history is counted in bytes, the unit the budget is kept in.
struct ChatContextReport: Equatable {
    let modelTitle: String
    let historyBytes: Int
    let budget: Int
    let sentMessages: Int
    let totalMessages: Int
    let stagedFiles: Int
    let stagedBytes: Int
    let usage: AIUsage?
    let systemPrompt: Bool
    let webSearch: Bool
    let toolServers: Int

    /// The model's own window when the route reported one; otherwise szcast's history budget.
    var fill: Double {
        if let tokens = usage?.contextTokens, let window = usage?.contextWindow, window > 0 {
            return Double(tokens) / Double(window)
        }
        return Double(historyBytes) / Double(max(budget, 1))
    }

    var accessibilitySummary: String {
        let percent = fill.formatted(.percent.precision(.fractionLength(0)))
        return String(localized: "Context \(percent), \(sentMessages) of \(totalMessages) messages sent")
    }
}
