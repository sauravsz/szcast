import AppKit
import os

extension AppCore {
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

    func reportSettingsFileIssues(_ issues: [SettingsFileIssue]) {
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
    nonisolated static func intervalDescription(_ interval: TimeInterval) -> String {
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

    func recordHotKeySignal(itemKey: String, scope: LearningScope = .launcher) {
        learningStore.recordInteraction(
            scope: scope, itemKey: itemKey, query: nil, signal: .hotkey,
            context: currentLearningContext())
    }

    func updateLauncherPlayback(visible: Bool) {
        if visible {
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
    }

    func configureSnippetFolder(
        isCreating: Bool,
        parentPath: String? = nil,
        folder: SnippetFolder? = nil
    ) async -> (name: String, metadata: SnippetFolderMetadata)? {
        await dialogs.configureSnippetFolder(
            isCreating: isCreating, parentPath: parentPath, folder: folder)
    }

    func runWorkflowAIPrompt(_ prompt: String) async throws -> String {
        guard settings.aiEnabled else {
            throw AIProviderError.unavailable(
                String(localized: "AI is turned off. Enable it in szcast Settings."))
        }
        aiSettings.resolveDefaultModel()
        guard let selection = aiSettings.defaultModel else {
            throw AIProviderError.unavailable(
                String(localized: "No default text model configured."))
        }
        let provider = try AIProviderFactory.make(
            selection: selection,
            settings: aiSettings,
            subscription: chatGPTSubscription,
            installedAI: installedAI,
            guardrails: .permissiveContentTransformations
        )
        let req = AIRequest(
            instructions: "Respond concisely with only the requested output.",
            messages: [AIMessage(role: .user, text: prompt)],
            maxOutputTokens: AIRequest.defaultMaxOutputTokens,
            timeoutInterval: 30
        )
        var text = ""
        for try await event in provider.stream(req) {
            try Task.checkCancellation()
            if case .text(let chunk) = event { text += chunk }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AIProviderError.responseFailed(String(localized: "The model returned nothing."))
        }
        return trimmed
    }
}
