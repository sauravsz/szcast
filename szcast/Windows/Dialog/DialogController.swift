import AppKit
import SwiftUI
#if canImport(SzcastBrowserLinkCore)
import SzcastBrowserLinkCore
#endif

/// szcast's own dialogs; `NSAlert`'s nested run loop would let hotkeys stack them.
@MainActor
final class DialogController: NSObject, NSWindowDelegate {
    private let settings: AppSettings
    private let onPresentationChanged: (Bool) -> Void
    private var panel: DialogPanel?
    private var accessory: DialogAccessory?
    private var continuation: CheckedContinuation<Int, Never>?
    private var recordingToken: UUID?
    private var recordingCleanup: (() -> Void)?
    private var pendingOnPresented: ((DialogPanel) -> Void)?

    init(settings: AppSettings, onPresentationChanged: @escaping (Bool) -> Void) {
        self.settings = settings
        self.onPresentationChanged = onPresentationChanged
    }

    func confirm(
        title: String, message: String?, symbol: String?, tone: DialogTone, confirmTitle: String,
        confirmRole: DialogAction.Role, dismissTitle: String = String(localized: "Cancel")
    ) async -> Bool {
        let request = DialogRequest(
            title: title, message: message, symbol: symbol, tone: tone,
            actions: [
                DialogAction(title: confirmTitle, role: confirmRole),
                DialogAction(title: dismissTitle, role: .cancel)
            ],
            defaultIndex: 0, cancelIndex: 1)
        return await present(request) == 0
    }

    /// More than two ways forward; `options` is in dispatch order and the last one is the cancel.
    func choose(
        title: String, message: String?, symbol: String?, tone: DialogTone,
        options: [DialogAction], defaultIndex: Int
    ) async -> Int {
        let request = DialogRequest(
            title: title, message: message, symbol: symbol, tone: tone, actions: options,
            defaultIndex: defaultIndex, cancelIndex: options.count - 1)
        return await present(request)
    }

    func notice(title: String, message: String, symbol: String, tone: DialogTone) async {
        let request = DialogRequest(
            title: title, message: message, symbol: symbol, tone: tone,
            actions: [DialogAction(title: String(localized: "OK"), role: .cancel)], defaultIndex: 0,
            cancelIndex: 0)
        _ = await present(request)
    }

    /// Something already went wrong, unlike `confirm`; true if recovery was taken.
    func reportFailure(
        title: String, message: String, symbol: String, recovery: String?
    ) async
        -> Bool
    {
        var actions = [DialogAction(title: String(localized: "OK"), role: .cancel)]
        if let recovery { actions.append(DialogAction(title: recovery)) }
        // ↵ lands on the recovery action when there is one to take, not on the OK dismissal.
        let recoveryIndex = recovery == nil ? nil : actions.count - 1
        let request = DialogRequest(
            title: title, message: message, symbol: symbol, tone: .danger,
            actions: actions, defaultIndex: recoveryIndex ?? 0, cancelIndex: 0)
        return await present(request) == recoveryIndex
    }

    func pickVolume(current: Float32) async -> Float32? {
        let volume = VolumeState(level: Double(current))
        let request = DialogRequest(
            title: String(localized: "Set Volume"),
            message: String(localized: "Choose the output volume."), symbol: "speaker.wave.2",
            tone: .neutral,
            actions: [
                DialogAction(title: String(localized: "Set Volume")),
                DialogAction(title: String(localized: "Cancel"), role: .cancel)
            ],
            defaultIndex: 0, cancelIndex: 1, accessory: .volume(volume))
        guard await present(request) == 0 else { return nil }
        return Float32(volume.level)
    }

    func fillSnippetArguments(
        snippetName: String, arguments: [SnippetTemplateEngine.MissingArgument]
    ) async -> [String: String]? {
        let state = SnippetArgumentsState(arguments: arguments)
        let request = DialogRequest(
            title: snippetName, message: nil, symbol: "curlybraces", tone: .neutral,
            actions: [
                DialogAction(title: String(localized: "Expand")),
                DialogAction(title: String(localized: "Cancel"), role: .cancel)
            ],
            defaultIndex: 0, cancelIndex: 1, accessory: .snippetArguments(state))
        guard await present(request) == 0 else { return nil }
        return state.values
    }

    func manageBrowserSites() async {
        guard let list = BrowserSiteList(bundleID: Bundle.main.bundleIdentifier) else { return }
        let title = String(localized: "Browser Link Websites")
        do {
            let state = ClipboardEditState(text: try list.read().joined(separator: "\n"), label: title)
            var invalid = false
            while true {
                let message = invalid
                    ? String(localized: "Enter up to 128 valid HTTPS websites, one per line.")
                    : String(localized: "One site per line. Touch ID is requested only on listed hosts with sign-in forms.")
                let request = DialogRequest(
                    title: title, message: message, symbol: "globe", tone: invalid ? .danger : .neutral,
                    actions: [
                        DialogAction(title: String(localized: "Save")),
                        DialogAction(title: String(localized: "Cancel"), role: .cancel)
                    ],
                    defaultIndex: 0, cancelIndex: 1, accessory: .clipboardText(state))
                guard await present(request) == 0 else { return }
                if let hosts = BrowserSiteList.parse(state.text) {
                    try list.save(hosts)
                    return
                }
                invalid = true
            }
        } catch {
            await notice(
                title: title, message: String(localized: "Could not update the website list."),
                symbol: "exclamationmark.triangle", tone: .danger)
        }
    }

    func editClipboardText(_ text: String) async -> String? {
        let state = ClipboardEditState(text: text)
        let request = DialogRequest(
            title: String(localized: "Edit Entry"), message: String(localized: "⌘↵ saves."), symbol: nil,
            actions: [
                DialogAction(title: String(localized: "Save")),
                DialogAction(title: String(localized: "Cancel"), role: .cancel)
            ],
            defaultIndex: 0, cancelIndex: 1, accessory: .clipboardText(state))
        guard await present(request) == 0 else { return nil }
        return state.text
    }

    func editEmojiKeywords(glyph: String, name: String, currentKeywords: [String]) async -> [String]? {
        let state = EmojiKeywordInputState(glyph: glyph, emojiName: name, initialKeywords: currentKeywords)
        let request = DialogRequest(
            title: String(localized: "Custom Keywords"),
            message: String(localized: "Assign custom keywords for \(glyph) \(name.capitalized) to find it faster in search."),
            symbol: nil,
            tone: .neutral,
            actions: [
                DialogAction(title: String(localized: "Save")),
                DialogAction(title: String(localized: "Cancel"), role: .cancel)
            ],
            defaultIndex: 0, cancelIndex: 1, accessory: .emojiKeywords(state))
        guard await present(request) == 0 else { return nil }
        return state.text
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    func configureSnippetFolder(
        isCreating: Bool,
        parentPath: String? = nil,
        folder: SnippetFolder? = nil
    ) async -> (name: String, metadata: SnippetFolderMetadata)? {
        let state = SnippetFolderConfigState(
            isCreating: isCreating,
            parentPath: parentPath,
            name: folder?.name ?? "",
            keywordPrefix: folder?.keywordPrefix ?? "",
            icon: folder?.icon ?? "",
            isEnabled: folder?.isEnabled ?? true)
        let title = isCreating
            ? String(localized: "New Snippet Folder")
            : String(localized: "Configure Folder")
        let message: String? = if let parentPath, !parentPath.isEmpty {
            String(localized: "Inside \(parentPath.split(separator: "/").joined(separator: " / ")).")
        } else {
            nil
        }
        let request = DialogRequest(
            title: title,
            message: message,
            symbol: "folder.fill",
            tone: .neutral,
            actions: [
                DialogAction(title: isCreating ? String(localized: "Create") : String(localized: "Save")),
                DialogAction(title: String(localized: "Cancel"), role: .cancel)
            ],
            defaultIndex: 0,
            cancelIndex: 1,
            accessory: .snippetFolderConfig(state))
        guard await present(request) == 0 else { return nil }
        let trimmedName = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let metadata = SnippetFolderMetadata(
            isEnabled: state.isEnabled,
            keywordPrefix: state.keywordPrefix,
            icon: state.icon)
        return (trimmedName, metadata)
    }

    func promptAlias(entry: AppEntry, currentAlias: String?) async -> (saved: Bool, alias: String?) {
        let suggested = suggestedAlias(for: entry)
        let placeholder = suggested.isEmpty ? "e.g. \(entry.name.prefix(1).lowercased())" : "e.g. \(suggested)"
        let state = AliasInputState(
            initialText: currentAlias ?? "",
            placeholder: placeholder,
            entryName: entry.name
        )
        var actions = [
            DialogAction(title: String(localized: "Save")),
            DialogAction(title: String(localized: "Cancel"), role: .cancel)
        ]
        let hasCurrent = currentAlias != nil && !currentAlias!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasCurrent {
            actions.append(DialogAction(title: String(localized: "Remove Alias"), role: .destructive))
        }
        let request = DialogRequest(
            title: String(localized: "Set Alias"),
            message: String(localized: "Type a short keyword to trigger or find “\(entry.name)” in search."),
            symbol: "character",
            tone: .neutral,
            actions: actions,
            defaultIndex: 0,
            cancelIndex: 1,
            accessory: .aliasInput(state)
        )
        let chosen = await present(request)
        if chosen == 0 {
            return (true, state.text.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if hasCurrent && chosen == 2 {
            return (true, "")
        } else {
            return (false, nil)
        }
    }

    private func suggestedAlias(for entry: AppEntry) -> String {
        let words = entry.name.split(separator: " ")
        if words.count > 1 {
            return words.compactMap { $0.first.map(String.init) }.joined().lowercased()
        } else if let first = entry.name.first {
            return String(first).lowercased()
        }
        return ""
    }

    func recordHotKey(entry: AppEntry, action: HotKeyAction, hotKeys: HotKeyManager) async {
        guard continuation == nil, hotKeys.recordingAction == nil else { return }
        let initialBinding = hotKeys.binding(for: action)
        let state = HotKeyRecordState(
            entry: entry,
            action: action,
            initialBinding: initialBinding,
            capture: hotKeys.capture
        )
        var actions: [DialogAction] = []
        if initialBinding != nil {
            actions.append(DialogAction(title: String(localized: "Clear Hotkey"), role: .destructive))
        }
        actions.append(DialogAction(title: String(localized: "Cancel"), role: .cancel))

        let request = DialogRequest(
            title: String(localized: "Record Hotkey"),
            message: String(localized: "Press shortcut keys to assign to “\(entry.name)”. Delete to clear, Esc to cancel."),
            symbol: "keyboard",
            tone: .neutral,
            actions: actions,
            defaultIndex: actions.count - 1,
            cancelIndex: actions.count - 1,
            accessory: .hotKeyRecord(state)
        )

        let token = UUID()
        recordingToken = token
        let chosen = await present(request) { [weak self] presentedPanel in
            guard let self, self.recordingToken == token, hotKeys.recordingAction == nil else { return }
            hotKeys.recordingAction = action
            if let contentView = presentedPanel.contentView {
                hotKeys.capture.setActiveRecorderView(contentView)
                self.recordingCleanup = {
                    hotKeys.capture.clearActiveRecorderView(contentView)
                    if hotKeys.recordingAction == action {
                        hotKeys.recordingAction = nil
                    }
                }
            } else {
                self.recordingCleanup = {
                    if hotKeys.recordingAction == action {
                        hotKeys.recordingAction = nil
                    }
                }
            }
            self.observeRecordingEnd(
                action: action, hotKeys: hotKeys, cancelIndex: request.cancelIndex, token: token)
        }
        if initialBinding != nil && chosen == 0, hotKeys.binding(for: action) == initialBinding {
            hotKeys.setBinding(nil, for: action)
        }
    }

    private func observeRecordingEnd(
        action: HotKeyAction, hotKeys: HotKeyManager, cancelIndex: Int, token: UUID
    ) {
        withObservationTracking {
            _ = hotKeys.recordingAction
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.recordingToken == token, self.continuation != nil else { return }
                if hotKeys.recordingAction == action {
                    self.observeRecordingEnd(
                        action: action, hotKeys: hotKeys, cancelIndex: cancelIndex, token: token)
                } else {
                    self.finish(cancelIndex)
                }
            }
        }
    }

    private func present(
        _ request: DialogRequest, onPresented: ((DialogPanel) -> Void)? = nil
    ) async -> Int {
        guard continuation == nil else { return request.cancelIndex }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            onPresentationChanged(true)
            let width =
                switch request.accessory {
                case nil, .volume: metrics.size.dialogCompactWidth
                case .snippetArguments(let arguments) where arguments.asksOnlyForChoices:
                    metrics.size.dialogCompactWidth
                case .snippetArguments, .clipboardText: metrics.size.dialogWidth
                case .aliasInput, .hotKeyRecord, .emojiKeywords, .snippetFolderConfig:
                    max(metrics.size.dialogCompactWidth, metrics.scaled(340))
                }
            let content = hostingView(
                DialogView(
                    request: request, width: width,
                    onChoose: { [weak self] index in
                        self?.finish(index)
                    }),
                width: width, minHeight: 0)
            let panel = DialogPanel(content: content, cornerRadius: metrics.radius.dialog)
            panel.applyThemeAppearance(settings.appThemePreset)
            panel.handlesArrowKeys = request.accessory?.claimsArrowKeys ?? false
            panel.handlesTabKey = request.accessory?.claimsTabKey ?? false
            panel.acceptsLineBreaks = request.accessory?.acceptsLineBreaks ?? false
            panel.delegate = self
            panel.onKey = { [weak self] key in
                guard let self else { return }
                switch key {
                case .cancel:
                    finish(request.cancelIndex)
                case .confirm:
                    finish(request.defaultIndex)
                case .increment, .decrement:
                    // Keying the slider lands on the same values Volume Up/Down produce.
                    guard case .volume(let volume) = request.accessory else { return }
                    volume.level = VolumeLevel.stepped(volume.level, up: key == .increment)
                case .tab, .backtab:
                    guard case .snippetArguments(let arguments) = request.accessory else { return }
                    arguments.moveFocus(backwards: key == .backtab)
                }
            }
            self.panel = panel
            accessory = request.accessory
            pendingOnPresented = onPresented
            place(panel)
            // Non-activating like the palette: key focus without pulling the user out.
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            if panel.isKeyWindow {
                firePendingOnPresented(for: panel)
            }
        }
    }

    private func finish(_ index: Int) {
        guard let continuation else { return }
        self.continuation = nil
        recordingToken = nil
        pendingOnPresented = nil
        let cleanup = recordingCleanup
        recordingCleanup = nil
        let closing = panel
        panel = nil
        accessory = nil
        closing?.delegate = nil
        closing?.onKey = nil
        closing?.orderOut(nil)
        cleanup?()
        onPresentationChanged(false)
        continuation.resume(returning: index)
    }

    private var metrics: InterfaceMetrics { settings.paletteMetrics }

    private func hostingView(_ view: some View, width: CGFloat, minHeight: CGFloat) -> NSView {
        let hosting = NSHostingView(
            rootView: AnyView(
                view
                    .environment(\.metrics, metrics)
                    .environment(\.usesPaletteTooltips, true)
                    .modifier(DialogThemeScope(settings: settings))
                    .motionScope()))
        // Measure at the fixed width first: the message wraps, so height follows width.
        hosting.setFrameSize(NSSize(width: width, height: minHeight))
        let fitted = hosting.fittingSize
        hosting.setFrameSize(NSSize(width: width, height: max(fitted.height, minHeight)))
        return hosting
    }

    private func place(_ panel: NSPanel) {
        guard let visible = NSScreen.underCursor?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(
            NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2 + visible.height * Self.centerLift))
    }

    /// Optical centering: an exactly centred dialog reads low, as the palette would.
    private static let centerLift: CGFloat = 0.08
    private func firePendingOnPresented(for panel: DialogPanel) {
        guard self.panel === panel, let callback = pendingOnPresented else { return }
        pendingOnPresented = nil
        callback(panel)
    }

    // MARK: - NSWindowDelegate

    /// After AppKit's own first-responder pick, which a view's focus request can't outlast.
    func windowDidBecomeKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        firePendingOnPresented(for: panel)
        // A text field must be made first responder by AppKit; SwiftUI's request for one is lost.
        if case .snippetArguments(let arguments) = accessory,
            arguments.arguments.first?.options.isEmpty == false
        {
            arguments.focusFirstArgument()
        } else {
            panel.focusFirstTextField()
        }
    }

    /// Click-away resolves as a dismissal rather than leaving an orphaned dialog behind.
    func windowDidResignKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel, panel.isVisible else { return }
        panel.onKey?(.cancel)
    }
}

private struct DialogThemeScope: ViewModifier {
    let settings: AppSettings

    func body(content: Content) -> some View {
        let preset = settings.appThemePreset
        content
            .environment(\.paletteThemePreset, preset)
            .environment(\.themeTokens, ThemeTokens.tokens(for: preset))
            .preferredColorScheme(ThemeAppearancePolicy.colorScheme(for: preset))
    }
}
