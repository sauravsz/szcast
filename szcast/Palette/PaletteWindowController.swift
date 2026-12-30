import AppKit
import Carbon.HIToolbox
import QuartzCore
import QuickLookUI
import SwiftUI

@MainActor
final class PaletteWindowController: NSObject, NSWindowDelegate {
    private unowned let core: AppCore
    private var panel: PalettePanel?
    private(set) var previousApp: NSRunningApplication?
    /// Our key window at summon time, so hiding hands focus back to Settings, not a stale app.
    private(set) weak var previousOwnWindow: NSWindow?
    private var popToRootTimer: Timer?
    // Reopen beat the timeout, so select the preserved query.
    private var preservedFocusToken: UUID?
    /// Set by a pop to root while hidden and spent by the next show: that screen is already fresh.
    private(set) var isPoppedToRoot = false
    /// Resolved once per show; the top edge is the one that must not drift.
    private var anchor: CGPoint?
    // The laid-out frame's inset, including during synchronous resize callbacks.
    private var renderingOutset: CGFloat = 0
    private var pickerOffset: CGFloat = 0
    private var isPositioningPanel = false
    /// Live only between mouse-down and mouse-up on a drag handle; nil means a move was ours.
    private var drag: DragSession?
    private let dropGuides = PaletteDropGuideController()
    /// ⌘V: `Edit ▸ Paste` claims it before `sendEvent` whenever the board also carries text.
    private var pasteMonitor: Any?
    private var screenParametersToken: NotificationToken?
    /// ⌘esc: the window server claims it, so no keystroke is left for the responder chain to see.
    private lazy var commandEscapeTap = CommandEscapeTap { [weak self] in
        guard let self,
            self.panel?.isKeyWindow == true,
            self.panel?.hasMarkedText != true,
            !self.core.palette.menuOpen,
            !self.core.palette.isControlListOpen
        else { return }
        self.resetToRootFromCommandEscape()
    }

    private struct DragSession {
        var home: CGPoint
        var screenFrame: CGRect
        var visibleFrame: CGRect
        var displayKey: String
        var snap: PalettePlacement.Snap
        var verticalEntryY: CGFloat?
        var lastRawAnchor: CGPoint
        var lastSampleTime: TimeInterval?
        var moved = false
    }

    init(core: AppCore) {
        self.core = core
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleApplicationDidResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil)
        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleScreenParametersDidChange() }
        }
        screenParametersToken = NotificationToken(screenObserver, center: .default)
    }

    private func handleScreenParametersDidChange() {
        anchor = nil
        guard isVisible, let panel else { return }
        positionPanel(panel)
    }

    private func shouldSuppressAutoDismiss(hasModalWindow: Bool) -> Bool {
        PalettePlacement.shouldSuppressAutoDismiss(
            isVisible: isVisible,
            isShowingDialog: core.isShowingDialog,
            isCapturingSelection: core.isCapturingSelection,
            isMenuOpen: core.palette.menuOpen,
            keyWindowIsMenuPanel: NSApp.keyWindow is MenuPanel,
            isQuickLookVisible: QuickLookCoordinator.shared.isVisible,
            keyWindowIsQuickLook: NSApp.keyWindow is QLPreviewPanel,
            isAuthenticating: core.keeSZService.isAuthenticatingTouchID
                || core.bitwardenService.isAuthenticatingTouchID,
            isShowingExternalPicker: core.totpStore.isPresentingExternalPicker,
            hasModalWindow: hasModalWindow)
    }

    @objc private func handleApplicationDidResignActive(_ notification: Notification) {
        guard !shouldSuppressAutoDismiss(hasModalWindow: NSApp.modalWindow != nil) else { return }
        core.paletteCoordinator.hidePalette(restoreFocus: false)
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Where the panel sits in screen coordinates, so an overlay drawn under it can avoid it.
    var visibleFrame: CGRect? { panel.flatMap { $0.isVisible ? $0.frame : nil } }

    /// The palette's own view, for AppKit UI that must be anchored to it rather than drawn.
    var anchorView: NSView? { panel?.isVisible == true ? panel?.contentView : nil }

    /// What the palette covered when it was summoned, for anything it expands into on dismissal.
    var previousTarget: InjectionTarget? {
        InjectionTarget.behindPalette(ownWindow: previousOwnWindow, app: previousApp)
    }

    func show() {
        core.usageCounter.recordUse()
        Signposts.interval("PaletteWindowController.show") {
            isPoppedToRoot = false
            let selectQuery = preservedFocusToken == core.palette.focusToken
            preservedFocusToken = nil
            let token = UUID()
            core.palette.focusToken = token
            // Summoned over one of our own windows: there is no external paste or focus target.
            let frontmost = FrontmostApp.current
            let ownPID = NSRunningApplication.current.processIdentifier
            if !((core.palette.mode == .bitwarden || core.palette.mode == .keesz)
                && isVisible && frontmost?.processIdentifier == ownPID) {
                previousApp = frontmost?.processIdentifier == ownPID ? nil : frontmost
            }
            core.autofillCoordinator.paletteWillShow(target: previousApp)
            // Recorded even when another app is frontmost: our panels take key without activating.
            let key = NSApp.keyWindow
            // A mode switch re-shows the palette while it holds key; keep what it recorded then.
            if key !== panel, !(key is MenuPanel) { previousOwnWindow = key }
            // Once per summon, and from `previousApp`, so the label names the paste target.
            core.palette.pasteTarget = PasteTarget(app: previousApp)
            let panel = ensurePanel()
            // Undo a sink a modal left behind, unless one is still up.
            if NSApp.modalWindow == nil { panel.level = .palette }
            applyAppearance()
            // Open disarmed: a pointer already over a row must not highlight it.
            core.palette.disarmHoverHighlight(pointerAt: NSEvent.mouseLocation)
            // Re-resolve the anchor now, then hold it so resizes never move the window.
            anchor = nil
            // Size and place before ordering front, so a compact summon never flashes.
            let wasVisible = panel.isVisible
            positionPanel(panel)
            // Flush first-mount layout off-screen, so the safe-area settle isn't visible.
            if !wasVisible {
                panel.contentView?.layoutSubtreeIfNeeded()
            }
            core.inputSourceSwitcher.beginSession(
                preferredInputSourceID: core.settings.autoSwitchInputSourceID)
            // Events go stale while the palette is closed, and the countdown only ticks while up.
            core.calendarCoordinator.paletteDidShow()
            core.palette.noteVisible(true)
            core.clipboardStore.setTextSearchActive(true)
            // Non-activating, so summoning never raises our own aux windows behind it.
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            // Select before the first key can edit the query, never on a later key transition.
            if selectQuery, core.palette.acceptsFocus(token), !core.palette.isEditingField,
                !core.palette.mode.isNativeEditor, !core.palette.query.isEmpty,
                let editor = panel.firstResponder as? NSTextView,
                editor.string == core.palette.query, !editor.hasMarkedText()
            {
                panel.selectAllFieldEditorText()
            }
            // A never-activated login item can drop the first key request, so re-assert.
            guard !panel.isKeyWindow else { return }
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let self, let panel, panel.isVisible, !panel.isKeyWindow,
                    self.core.palette.acceptsFocus(token), !self.core.isShowingDialog,
                    NSApp.modalWindow == nil, !QuickLookCoordinator.shared.isVisible
                else { return }
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    // Isolated so teardown may touch the main-actor monitor; the block is already weak.
    isolated deinit {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        screenParametersToken = nil
    }

    /// The character a bare-⌘ chord names, through the ASCII layout so an IME cannot move it.
    private static func commandCharacter(from event: NSEvent) -> String? {
        guard !event.isARepeat,
            event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
        else { return nil }
        return ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
    }

    private static func commandShiftCharacter(from event: NSEvent) -> String? {
        guard !event.isARepeat,
            event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command, .shift]
        else { return nil }
        return ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
    }

    /// Shift is allowed, since ⌘+ is a shifted = on most layouts; the base key decides.
    private static func emojiGridZoom(from event: NSEvent) -> EmojiGridZoom? {
        guard !event.isARepeat, event.modifierFlags.isDisjoint(with: [.option, .control]) else {
            return nil
        }
        switch ASCIIKeyboardLayout.character(for: event) {
        case "0": return .actualSize
        case "=", "+": return .zoomIn
        case "-": return .zoomOut
        default: return nil
        }
    }

    private var shortcutSurface: PaletteShortcutRouter.Surface {
        switch core.palette.mode {
        case .launcher: .launcher
        case .ai: .ai
        case .keesz: .keesz
        case .bitwarden: .bitwarden
        case .emoji: .emoji
        default: .other
        }
    }

    private var hasSelectedFieldText: Bool {
        ((panel?.firstResponder as? NSTextView)?.selectedRange().length ?? 0) > 0
    }

    private var activePanelWidth: CGFloat {
        PalettePlacement.activePanelWidth(
            isCompact: core.autofillCoordinator.compactProvider != nil,
            compactWidth: metrics.scaled(552),
            expandedWidth: metrics.size.panelWidth)
    }

    /// A local monitor sees keys before menu dispatch (`Edit ▸ Copy`/`Paste`); returning nil swallows them.
    private func installPasteMonitor() {
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true,
                let character = Self.commandCharacter(from: event)
            else { return event }
            let marked = self.panel?.hasMarkedText == true
            if character == "v" {
                guard PaletteShortcutRouter.pasteAction(
                    surface: self.shortcutSurface,
                    isRepeat: event.isARepeat,
                    hasMarkedText: marked,
                    menuOpen: self.core.palette.menuOpen,
                    isControlListOpen: self.core.palette.isControlListOpen,
                    isEditingField: self.core.palette.isEditingField,
                    hasSelectedText: self.hasSelectedFieldText,
                    hasFileURLs: true
                ) == .attachFile
                else { return event }
                let files = PasteboardFiles.urls(on: .general)
                guard !files.isEmpty else { return event }
                return self.attachPastedFile(files: files) ? nil : event
            }
            if self.handleKeeSZShortcut(
                character: character, isRepeat: event.isARepeat, hasMarkedText: marked)
                || self.handleBitwardenShortcut(
                    character: character, shift: false, isRepeat: event.isARepeat,
                    hasMarkedText: marked)
            {
                return nil
            }
            return event
        }
    }

    private func handleKeeSZShortcut(
        character: String, isRepeat: Bool, hasMarkedText: Bool
    ) -> Bool {
        let service = core.keeSZService
        let target = service.isConfigured && service.isUnlocked && !service.isFormActive
            ? KeeSZScreen.activeEntry(
                service: service, query: core.palette.query, selection: core.palette.selection)
            : nil
        guard let action = PaletteShortcutRouter.vaultAction(
            surface: shortcutSurface,
            character: character,
            shift: false,
            isRepeat: isRepeat,
            hasMarkedText: hasMarkedText,
            menuOpen: core.palette.menuOpen,
            isControlListOpen: core.palette.isControlListOpen,
            isUnlocked: service.isUnlocked,
            isConfigured: service.isConfigured,
            isFormActive: service.isFormActive,
            isPickingLogin: service.isPickingLogin,
            hasSelectedText: hasSelectedFieldText,
            hasTarget: target != nil
        ) else { return false }
        switch action {
        case .manageBrowserSites:
            Task { @MainActor [weak self] in await self?.core.dialogs.manageBrowserSites() }
        case .newItem:
            service.beginCreateEntry()
        case .lockVault:
            service.lockVault()
        case .autofill:
            guard let target else { return false }
            service.requestAutofill(for: target)
        case .copyPassword:
            guard let target else { return false }
            service.handleShortcutCopyPassword(entry: target)
        case .copyTOTP:
            guard let target else { return false }
            service.handleShortcutCopyTOTP(entry: target)
        case .copyUsername:
            guard let target else { return false }
            service.handleShortcutCopyUsername(entry: target)
        case .openURL:
            guard let target else { return false }
            service.handleShortcutOpenURL(entry: target)
        case .editItem:
            guard let target else { return false }
            service.beginEditEntry(target)
        case .syncNow, .toggleRevealSecrets:
            return false
        }
        return true
    }

    private func handleBitwardenShortcut(
        character: String, shift: Bool, isRepeat: Bool, hasMarkedText: Bool
    ) -> Bool {
        let service = core.bitwardenService
        let target = service.isUnlocked && !service.isFormActive && service.pendingReprompt == nil
            ? BitwardenScreen.activeItem(service: service, selection: core.palette.selection)
            : nil
        guard let action = PaletteShortcutRouter.vaultAction(
            surface: shortcutSurface,
            character: character,
            shift: shift,
            isRepeat: isRepeat,
            hasMarkedText: hasMarkedText,
            menuOpen: core.palette.menuOpen,
            isControlListOpen: core.palette.isControlListOpen,
            isUnlocked: service.isUnlocked,
            isFormActive: service.isFormActive,
            hasPendingReprompt: service.pendingReprompt != nil,
            isPickingLogin: service.isPickingLogin,
            hasSelectedText: hasSelectedFieldText,
            hasTarget: target != nil
        ) else { return false }
        switch action {
        case .newItem:
            service.beginCreateItem()
        case .lockVault:
            service.lockVault()
        case .syncNow:
            Task { @MainActor in _ = await service.syncNow() }
        case .autofill:
            guard let target else { return false }
            service.requestAutofill(for: target)
        case .copyPassword:
            guard let target else { return false }
            service.copyPassword(for: target)
        case .copyTOTP:
            guard let target else { return false }
            service.copyTotpCode(for: target)
        case .copyUsername:
            guard let target else { return false }
            service.copyUsername(for: target)
        case .openURL:
            guard let target else { return false }
            service.openPrimaryURL(for: target)
        case .editItem:
            guard let target else { return false }
            service.openEditor(for: target)
        case .toggleRevealSecrets:
            guard let target else { return false }
            service.toggleRevealSecrets(for: target)
        case .manageBrowserSites:
            return false
        }
        return true
    }

    /// Read once here: ⌘V is a keystroke path, and both routes want the same answer.
    private func attachPastedFile(files: [URL]) -> Bool {
        switch core.palette.mode {
        case .ai: return core.quickAICoordinator.attachPastedFile(files: files)
        case .launcher: return core.quickAICoordinator.attachPastedFileFromLauncher(files: files)
        default: return false
        }
    }

    func hide(restoreFocus: Bool) {
        // A hide and re-show can coalesce into one SwiftUI visibility update.
        panel?.onDismissMenu?()
        InheritedKey.suppress { panel?.orderOut(nil) }
        // Never rebuild a full vault while the picker is still on screen.
        core.autofillCoordinator.closePicker()
        commandEscapeTap.disable()
        core.inputSourceSwitcher.endSession()
        core.calendarCoordinator.paletteDidHide()
        core.roomCoordinator.paletteDidHide()
        core.onLauncherHiddenForWidgets()
        StatsMonitor.shared.isDashboardActive = false
        core.palette.noteVisible(false)
        core.clipboardStore.setTextSearchActive(false)
        // Forms are transient, and stale composition would swallow later Escape keys.
        if core.totpStore.isFormActive { core.totpStore.cancelActiveFlow() }
        core.palette.isComposing = false
        // Drop the anchor, so the next summon re-resolves for the screen in use then.
        anchor = nil
        // The guides must never outlive the panel they point at.
        drag = nil
        dropGuides.hide()
        // Drop the multi-MB preview bitmaps, so idle RAM returns near baseline.
        ImageThumbnail.purgePreviews()
        FilePreviewThumbnail.purgePreviews()
        IconCache.purgeFitted()
        schedulePopToRoot()
        guard restoreFocus else { return }
        // Our own window first: it is still open, and activating another app would bury it.
        if let own = previousOwnWindow, own.isVisible {
            own.makeKeyAndOrderFront(nil)
        } else {
            previousApp?.activate()
        }
    }

    private func schedulePopToRoot() {
        guard !core.extensions.isSigningIn else { return }
        if core.keeSZService.resumedEntry != nil || core.bitwardenService.resumedItem != nil { return }
        popToRootTimer?.invalidate()
        let timeout = core.settings.popToRootTimeout
        guard timeout != .immediately, core.palette.mode != .totp else {
            popToRoot()
            return
        }
        popToRootTimer = Timer.scheduledTimer(
            withTimeInterval: timeout.interval, repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.popToRootTimer = nil
                self.popToRoot()
            }
        }
    }

    /// The screen only: a conversation is not a typed query, and `Opens To` decides its lifetime.
    private func popToRoot() {
        core.fileSearch.cancel()
        core.palette.prepare(mode: .launcher)
        isPoppedToRoot = true
    }

    /// Skip the Pop to Root Search delay, for a close that means to reset as well as hide.
    func popToRootNow() {
        if core.keeSZService.resumedEntry != nil {
            core.keeSZService.clearResumedEntry()
        }
        if core.bitwardenService.resumedItem != nil {
            core.bitwardenService.clearResumedItem()
        }
        popToRootTimer?.invalidate()
        popToRootTimer = nil
        popToRoot()
    }

    /// True while a hidden palette keeps its screen: a reset is pending, or a sign-in holds it.
    func consumePreservedState() -> Bool {
        if core.keeSZService.resumedEntry != nil || core.bitwardenService.resumedItem != nil {
            preservedFocusToken = core.palette.focusToken
            return true
        }
        guard let timer = popToRootTimer else { return core.extensions.isSigningIn }
        timer.invalidate()
        popToRootTimer = nil
        preservedFocusToken = core.palette.focusToken
        return true
    }

    @discardableResult
    func pasteKeepingWindowOpen(_ item: ClipboardItem, store: ClipboardStore) -> Bool {
        Paster.pasteInPlace(item, store: store, into: previousApp)
    }

    func pasteStringKeepingWindowOpen(_ text: String) {
        Paster.pasteStringInPlace(text, into: previousApp)
    }

    // MARK: - NSWindowDelegate

    /// Not for a dialog or a modal: hiding tears down a running command.
    func windowDidResignKey(_ notification: Notification) {
        commandEscapeTap.disable()
        let hasModalWindow = NSApp.modalWindow != nil
        if shouldSuppressAutoDismiss(hasModalWindow: hasModalWindow) {
            if isVisible, hasModalWindow,
                !core.palette.menuOpen, !(NSApp.keyWindow is MenuPanel),
                !core.isShowingDialog, !core.isCapturingSelection,
                !QuickLookCoordinator.shared.isVisible, !(NSApp.keyWindow is QLPreviewPanel)
            {
                panel?.level = .normal
            }
            return
        }
        core.paletteCoordinator.hidePalette(restoreFocus: false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        commandEscapeTap.enable()
        panel?.level = .palette
        let token = core.palette.focusToken
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isKeyWindow,
                self.core.palette.acceptsFocus(token)
            else { return }
            // A re-summon leaves first responder where it was, so neither of these gets an event.
            panel.trackComposition()
            if !panel.hasMarkedText, let context = panel.fieldEditorContext {
                core.inputSourceSwitcher.applySession(to: context)
            }
        }
    }

    /// A drag re-anchors the session, so the next resize grows from where the user left it.
    func windowDidMove(_ notification: Notification) {
        guard !isPositioningPanel, let panel else { return }
        let moved = PalettePlacement.anchor(
            of: panel.frame, outset: renderingOutset, horizontalOffset: pickerOffset)
        guard moved != anchor else { return }
        guard drag != nil else { anchor = moved; return }
        let snapped = trackDrag(to: moved)
        anchor = snapped
        if snapped != moved {
            let contentSize = panel.frame.insetBy(dx: renderingOutset, dy: renderingOutset).size
            panel.setFrameOrigin(
                PalettePlacement.frame(
                    at: snapped, size: contentSize, outset: renderingOutset, horizontalOffset: pickerOffset).origin)
        }
    }

    // MARK: - Dragging

    /// A press on a drag handle passed the slop that makes it a drag; the guides follow the move.
    func beginDrag() {
        guard let panel, let screen = panel.screen ?? targetScreen() else { return }
        let home = defaultAnchor(on: screen)
        let current = PalettePlacement.anchor(
            of: panel.frame, outset: renderingOutset, horizontalOffset: pickerOffset)
        let candidate = PalettePlacement.snapped(
            current, home: home, visibleFrame: screen.visibleFrame,
            expandedHeight: metrics.size.panelHeight,
            within: Theme.Size.paletteSnapDistance, previous: nil, speed: 0)
        // Mere proximity must not latch a fast drag before its first move.
        let pixel = 1 / screen.backingScaleFactor
        let restingSnap = PalettePlacement.Snap(
            anchor: current,
            centeredX: candidate.centeredX && abs(candidate.anchor.x - current.x) <= pixel,
            height: abs(candidate.anchor.y - current.y) <= pixel ? candidate.height : nil)
        drag = DragSession(
            home: home, screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
            displayKey: screen.displayKey, snap: restingSnap,
            lastRawAnchor: current, lastSampleTime: nil)
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    /// The home detent restores the default; other drops remember their display-relative position.
    func endDrag() {
        let session = drag
        drag = nil
        dropGuides.hide()
        guard let session, session.moved, let anchor else { return }
        if session.snap.centeredX && session.snap.height == .home {
            core.settings.setPalettePosition(nil, on: session.displayKey, expandedCenter: false)
            return
        }
        core.settings.setPalettePosition(
            PalettePlacement.offset(of: anchor, on: session.visibleFrame), on: session.displayKey,
            expandedCenter: session.snap.centeredX && session.snap.height == .expandedCenter)
    }

    /// Snap live, with height detents available only on the centre line.
    private func trackDrag(to moved: CGPoint) -> CGPoint {
        guard var session = drag else { return moved }
        let now = ProcessInfo.processInfo.systemUptime
        let travel = hypot(moved.x - session.lastRawAnchor.x, moved.y - session.lastRawAnchor.y)
        let elapsed = session.lastSampleTime.map { now - $0 } ?? 1.0 / 60
        let speed = travel / max(elapsed, 0.001)
        session.lastRawAnchor = moved
        session.lastSampleTime = now
        let isCompact = core.autofillCoordinator.compactProvider != nil
        let width = activePanelWidth
        var sampleAnchor = moved
        if let screen = panel?.screen, screen.frame != session.screenFrame {
            let oldOffset = pickerOffset
            let newOffset = isCompact
                ? PalettePlacement.pickerOffset(
                    from: moved, panelWidth: metrics.size.panelWidth,
                    pickerWidth: width, in: screen.visibleFrame)
                : 0
            pickerOffset = newOffset
            sampleAnchor = CGPoint(x: moved.x + oldOffset - newOffset, y: moved.y)
            session.screenFrame = screen.frame
            session.visibleFrame = screen.visibleFrame
            session.displayKey = screen.displayKey
            session.home = defaultAnchor(on: screen)
            session.snap = PalettePlacement.Snap(anchor: sampleAnchor, centeredX: false, height: nil)
            session.verticalEntryY = nil
        }
        let snap = PalettePlacement.snapped(
            sampleAnchor, home: session.home, visibleFrame: session.visibleFrame,
            expandedHeight: metrics.size.panelHeight, within: Theme.Size.paletteSnapDistance,
            previous: session.snap, speed: speed)
        let enteredVertical = snap.centeredX && !session.snap.centeredX
        let enteredHome = snap.height == .home && session.snap.height != .home
        if enteredVertical { session.verticalEntryY = sampleAnchor.y }
        if let verticalEntryY = session.verticalEntryY,
            !snap.centeredX || abs(sampleAnchor.y - verticalEntryY) > Theme.Size.dropGuideCombinedFlashTolerance
        {
            session.verticalEntryY = nil
        }
        if enteredVertical || (snap.height != nil && snap.height != session.snap.height) {
            NSHapticFeedbackManager.defaultPerformer.perform(
                .alignment, performanceTime: .drawCompleted)
        }
        let homeOffset = isCompact
            ? PalettePlacement.pickerOffset(
                from: session.home, panelWidth: metrics.size.panelWidth,
                pickerWidth: width, in: session.visibleFrame)
            : 0
        let guideHome = CGPoint(x: session.home.x + homeOffset, y: session.home.y)
        let guideDragged = CGPoint(x: snap.anchor.x + pickerOffset, y: snap.anchor.y)
        if session.moved {
            dropGuides.move(
                home: guideHome, width: width,
                screenFrame: session.screenFrame, dragged: guideDragged)
        } else {
            dropGuides.show(
                home: guideHome, width: width,
                screenFrame: session.screenFrame, dragged: guideDragged)
        }
        if enteredHome {
            dropGuides.flash(session.verticalEntryY == nil ? .horizontal : .both)
            session.verticalEntryY = nil
        } else if enteredVertical {
            dropGuides.flash(.vertical)
        }
        session.snap = snap
        session.moved = true
        drag = session
        return snap.anchor
    }

    // MARK: - Private

    private func ensurePanel() -> PalettePanel {
        if let panel { return panel }
        let root = RootPaletteView().paletteEnvironment(core)
        let panel = PalettePanel(rootView: root)
        panel.delegate = self
        panel.paletteState = core.palette
        panel.appearance = core.settings.appThemePreset.forcedAppearance
        // The switch is scoped to the palette's own editing context, never applied globally.
        panel.onFieldEditorFocused = { [weak self] context in
            self?.core.inputSourceSwitcher.applySession(to: context)
        }
        // Backspace takes Escape's back step but never closes: a root screen falls to the launcher.
        panel.onBareBackspace = { [weak self] in
            guard let core = self?.core, core.palette.query.isEmpty else { return false }
            // A form field owns the key: the text it deletes is the field's, not a query's.
            if core.palette.isEditingField
                || (core.palette.mode == .bitwarden
                    && (core.bitwardenService.isFormActive || core.bitwardenService.pendingReprompt != nil))
                || (core.palette.mode == .keesz && core.keeSZService.isFormActive)
                || (core.palette.mode == .totp && core.totpStore.isFormActive)
            {
                return false
            }
            if core.palette.mode == .extensionCommand {
                core.extensionCoordinator.exitExtensionScreen()
                return true
            }
            if core.palette.mode == .ai, core.quickAICoordinator.removeLastAttachment() {
                return true
            }
            if core.palette.mode == .snippets, core.palette.popSnippetFolder() {
                return true
            }
            return core.palette.goBackOrReturnToRoot()
        }
        installPasteMonitor()
        panel.onEscape = { [weak self] in
            self?.handleEscape() ?? false
        }
        panel.onToggleShortcut = { [weak self] event in
            guard let self else { return false }
            if let shortcut = self.core.hotKeys.binding(for: .togglePalette)?.shortcut,
                let eventShortcut = KeyShortcut(keyCode: Int(event.keyCode), modifierFlags: event.modifierFlags),
                shortcut == eventShortcut
            {
                self.core.paletteCoordinator.hidePalette()
                return true
            }
            return false
        }
        // Handled at the panel: the field editor or a missing main menu eats these first.
        panel.onCommandShortcut = { [weak self] event in
            guard let self else { return false }
            let marked = (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true
            if event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter {
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                let isVaultForm =
                    (core.palette.mode == .keesz && core.keeSZService.isFormActive
                        && core.keeSZService.editorDraft != nil)
                    || (core.palette.mode == .bitwarden && core.bitwardenService.isFormActive
                        && (core.bitwardenService.editorDraft != nil
                            || core.bitwardenService.activeFormMode == .createFolder))
                let isFormEditor = core.palette.mode.isNativeEditor || isVaultForm
                let handled = core.palette.routePanelReturn(
                    markedText: marked,
                    commandOnly: modifiers == .command,
                    isRepeat: event.isARepeat,
                    isFormEditor: isFormEditor
                ) { [weak self, core] in
                    switch core.palette.mode {
                    case .quicklinkEditor:
                        let editor = core.quicklinkCoordinator
                        return (editor.editor?.canSave == true, { editor.saveQuicklink() })
                    case .snippetEditor:
                        let editor = core.snippetCoordinator
                        return (editor.editor?.canSave == true, { editor.requestSnippetSave() })
                    case .eventEditor:
                        let calendar = core.calendarCoordinator
                        return (calendar.editor?.draft.isValid == true, { calendar.saveEvent() })
                    case .customCommandEditor:
                        let commands = core.customCommandCoordinator
                        return (commands.editor?.canSave == true, { commands.saveCustomCommand() })
                    case .systemsReaderSave:
                        let reader = core.systemsReaderService
                        return (reader.activeDraft?.canSubmit == true, { reader.submitActiveDraft() })
                    case .keesz where core.keeSZService.isFormActive:
                        guard let draft = core.keeSZService.editorDraft else { return nil }
                        let service = core.keeSZService
                        return (true, { Task { @MainActor in _ = await service.saveEntryDraft(draft) } })
                    case .bitwarden where core.bitwardenService.isFormActive:
                        let service = core.bitwardenService
                        if service.editorDraft != nil {
                            return (service.canWrite, { Task { @MainActor in _ = await service.saveDraft() } })
                        }
                        guard service.activeFormMode == .createFolder else { return nil }
                        return (
                            service.canWrite,
                            {
                                self?.panel?.firstResponder?.doCommand(
                                    by: #selector(NSResponder.insertNewline(_:)))
                            })
                    default: return nil
                    }
                }
                if let handled { return handled }
            }
            guard PaletteShortcutRouter.canHandleCommandShortcut(
                isRepeat: event.isARepeat, hasMarkedText: marked)
            else { return false }
            if self.core.palette.mode == .emoji, let zoom = Self.emojiGridZoom(from: event) {
                self.core.palette.noteEmojiGridZoom(zoom)
                return true
            }
            if self.core.palette.mode == .keesz,
                let character = Self.commandCharacter(from: event),
                self.handleKeeSZShortcut(
                    character: character, isRepeat: event.isARepeat, hasMarkedText: marked)
            {
                return true
            }
            if self.core.palette.mode == .bitwarden,
                let character = Self.commandCharacter(from: event),
                self.handleBitwardenShortcut(
                    character: character, shift: false, isRepeat: event.isARepeat,
                    hasMarkedText: marked)
            {
                return true
            }
            if self.handleLauncherWidgetShortcut(event: event, hasMarkedText: marked) {
                return true
            }
            if self.core.palette.mode == .bitwarden,
                let character = Self.commandShiftCharacter(from: event),
                self.handleBitwardenShortcut(
                    character: character, shift: true, isRepeat: event.isARepeat,
                    hasMarkedText: marked)
            {
                return true
            }
            if let shiftCharacter = Self.commandShiftCharacter(from: event), shiftCharacter == "p" {
                self.core.palette.notePinChord()
                return true
            }
            guard let character = Self.commandCharacter(from: event) else { return false }
            if let index = FavoriteSlots.index(forKeyCode: event.keyCode) {
                self.core.palette.noteFavoriteSlot(index)
                return true
            }
            switch character {
            // Stop. Swallowed on every screen, since ⌘. only ever means cancel to a search field.
            case ".":
                self.core.palette.noteStopChord()
                return true
            case "w":
                self.core.paletteCoordinator.hidePalette()
                return true
            default:
                return false
            }
        }
        self.panel = panel
        return panel
    }

    private func resetToRootFromCommandEscape() {
        switch core.palette.mode {
        case .customCommandEditor:
            core.customCommandCoordinator.cancelCustomCommandEditing()
        case .eventEditor:
            core.calendarCoordinator.cancelEventEditing()
        case .quicklinkEditor:
            core.quicklinkCoordinator.cancelQuicklinkEditing()
        case .snippetEditor:
            core.snippetCoordinator.cancelSnippetEditing()
        case .totp where core.totpStore.isFormActive:
            core.totpStore.cancelActiveFlow()
        case .keesz:
            if core.keeSZService.isFormActive { core.keeSZService.cancelFormFlow() }
            if core.keeSZService.resumedEntry != nil { core.keeSZService.clearResumedEntry() }
            if core.keeSZService.autofillPicker != nil { core.autofillCoordinator.closePicker() }
        case .bitwarden:
            if core.bitwardenService.pendingReprompt != nil { core.bitwardenService.cancelReprompt() }
            if core.bitwardenService.isFormActive { core.bitwardenService.cancelForm() }
            if core.bitwardenService.resumedItem != nil { core.bitwardenService.clearResumedItem() }
            if core.bitwardenService.autofillPicker != nil { core.autofillCoordinator.closePicker() }
        default:
            break
        }
        core.palette.noteEditingField(false)
        core.palette.prepare(mode: .launcher)
    }

    /// Handles bare Escape before AppKit responders can swallow it, matching `RootPaletteView`.
    private func handleEscape() -> Bool {
        let marked = panel?.hasMarkedText == true
        if marked {
            core.palette.isComposing = true
        } else if core.palette.isComposing {
            core.palette.isComposing = false
        }
        let mode = core.palette.mode
        let isNativeEditor = mode.isNativeEditor
        let hasPendingReprompt = mode == .bitwarden && core.bitwardenService.pendingReprompt != nil
        let isFormActive =
            (mode == .totp && core.totpStore.isFormActive)
            || (mode == .keesz && core.keeSZService.isFormActive)
            || (mode == .bitwarden && core.bitwardenService.isFormActive)
        let hasResumedItem =
            (mode == .keesz && core.keeSZService.resumedEntry != nil)
            || (mode == .bitwarden && core.bitwardenService.resumedItem != nil)
        let isPickingLogin =
            (mode == .keesz && core.keeSZService.autofillPicker != nil
                && core.keeSZService.isPickingLogin)
            || (mode == .bitwarden && core.bitwardenService.autofillPicker != nil
                && core.bitwardenService.isPickingLogin)
        let effectiveQuery =
            (mode == .bitwarden && !core.bitwardenService.isUnlocked) || isNativeEditor
            ? "" : core.palette.query
        let canGoBack = core.palette.canGoBack
            || (mode == .snippets && core.palette.snippetFolderPath != nil)
        let compactRootExpanded = core.settings.compactMode
            && mode == .launcher
            && core.paletteCoordinator.presentation == .expanded

        switch PaletteEscapeAction.resolve(
            menuOpen: core.palette.menuOpen,
            menuQuery: core.palette.menuQuery,
            argumentFocused: false,
            query: effectiveQuery,
            mode: mode,
            canGoBack: canGoBack,
            behavior: core.settings.escapeKeyBehavior,
            compactRootExpanded: compactRootExpanded,
            isComposing: marked,
            isControlListOpen: core.palette.isControlListOpen,
            isEditingField: core.palette.isEditingField,
            hasPendingReprompt: hasPendingReprompt,
            isFormActive: isFormActive,
            hasResumedItem: hasResumedItem,
            isPickingLogin: isPickingLogin,
            isNativeEditor: isNativeEditor
        ) {
        case .passThroughToIME, .clearMenuQuery, .closeMenu, .leaveArgumentField:
            return false
        case .dismissControlList:
            core.palette.dismissControlList()
            return true
        case .cancelReprompt:
            core.bitwardenService.cancelReprompt()
            return true
        case .cancelForm:
            switch mode {
            case .totp: core.totpStore.cancelActiveFlow()
            case .keesz: core.keeSZService.cancelFormFlow()
            case .bitwarden: core.bitwardenService.cancelForm()
            default: break
            }
            return true
        case .clearResumedItem:
            switch mode {
            case .keesz: core.keeSZService.clearResumedEntry()
            case .bitwarden: core.bitwardenService.clearResumedItem()
            default: break
            }
            return true
        case .closeAutofillPicker:
            core.autofillCoordinator.closePicker()
            if mode == .keesz {
                core.keeSZService.activeFilter = .all
            } else if mode == .bitwarden {
                core.bitwardenService.setFilter(.logins)
            }
            core.palette.query = ""
            core.palette.selection = 0
            return true
        case .cancelNativeEditor:
            switch mode {
            case .customCommandEditor: core.customCommandCoordinator.cancelCustomCommandEditing()
            case .eventEditor: core.calendarCoordinator.cancelEventEditing()
            case .quicklinkEditor: core.quicklinkCoordinator.cancelQuicklinkEditing()
            case .snippetEditor: core.snippetCoordinator.cancelSnippetEditing()
            default: break
            }
            return true
        case .clearQuery:
            core.palette.query = ""
            return true
        case .exitExtensionScreen:
            core.extensionCoordinator.exitExtensionScreen()
            return true
        case .goBack:
            if mode == .snippets, core.palette.popSnippetFolder() {
                return true
            }
            if mode == .systemsReaderSave, core.palette.pop() {
                return true
            }
            if !core.palette.goBackOrReturnToRoot() {
                core.paletteCoordinator.hidePalette()
            }
            return true
        case .collapsePalette:
            core.palette.query = ""
            core.palette.forceExpanded = false
            return true
        case .hidePalette:
            core.paletteCoordinator.hidePalette()
            if mode == .systemsReaderSave {
                core.palette.noteEditingField(false)
            }
            if core.settings.escapeKeyBehavior == .closeAndPopToRoot {
                core.paletteCoordinator.popToRootNow()
            }
            return true
        }
    }

    /// Resize to the given state, top edge anchored; applied even while hidden.
    func syncPaletteSize() {
        guard let panel else { return }
        positionPanel(panel)
    }

    /// A new width invalidates the placement the cached anchor encoded, so re-resolve it.
    func applyInterfaceSize() {
        anchor = nil
        syncPaletteSize()
    }

    /// Re-apply forced dark appearance for dark-only presets like `Studio Dark`.
    func applyAppearance() {
        panel?.appearance = core.settings.appThemePreset.forcedAppearance
    }

    /// Size to height and place against the session anchor, so the list grows downward.
    private func positionPanel(_ panel: NSPanel) {
        let wasFresh = anchor == nil
        guard let sessionAnchor = resolveAnchor() else { return }
        let presentation = core.paletteCoordinator.presentation
        let size = metrics.size
        let picker = core.autofillCoordinator.compactProvider != nil
        let width = activePanelWidth
        let height = picker ? metrics.scaled(354) : presentation.height(in: metrics)
        let placementAnchor: CGPoint
        pickerOffset = 0
        if presentation == .expanded,
            let screen = (!wasFresh && panel.isVisible ? panel.screen : nil) ?? targetScreen()
        {
            if picker {
                pickerOffset = PalettePlacement.pickerOffset(
                    from: sessionAnchor, panelWidth: size.panelWidth, pickerWidth: width, in: screen.visibleFrame)
            }
            placementAnchor = PalettePlacement.clampedExpandedAnchor(
                sessionAnchor, panelHeight: height, in: screen.visibleFrame)
        } else {
            placementAnchor = sessionAnchor
        }
        renderingOutset = presentation.renderingOutset
        let frame = PalettePlacement.frame(
            at: placementAnchor, size: CGSize(width: width, height: height),
            outset: renderingOutset, horizontalOffset: pickerOffset)
        if panel.frame != frame {
            isPositioningPanel = true
            defer { isPositioningPanel = false }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(frame, display: !panel.isVisible)
            CATransaction.commit()
        }
    }

    /// The display to anchor to; never `NSScreen.main`, which follows the focused window.
    private func targetScreen() -> NSScreen? {
        core.settings.openOnCursorScreen ? NSScreen.underCursor : NSScreen.primary
    }

    /// Cached until hide, so both placements read one `visibleFrame`; a drag outranks the setting.
    private func resolveAnchor() -> CGPoint? {
        if let anchor { return anchor }
        let resolved = targetScreen().flatMap { restoredAnchor(on: $0) ?? defaultAnchor(on: $0) }
        anchor = resolved
        return resolved
    }

    /// This display's own corner, unless too little of the bar would stay grabbable.
    private func restoredAnchor(on screen: NSScreen) -> CGPoint? {
        guard let offset = core.settings.palettePosition(on: screen.displayKey) else { return nil }
        let stored = PalettePlacement.anchor(for: offset, on: screen.visibleFrame)
        let position =
            core.settings.paletteExpandedCenterDisplays.contains(screen.displayKey)
            ? CGPoint(
                x: defaultAnchor(on: screen).x,
                y: PalettePlacement.expandedCenterY(
                    in: screen.visibleFrame, expandedHeight: metrics.size.panelHeight))
            : stored
        return PalettePlacement.restored(
            position,
            graspable: CGSize(width: metrics.size.panelWidth, height: metrics.size.compactHeight),
            visibleFrame: screen.visibleFrame,
            minimumVisible: Theme.Size.paletteMinimumVisible)
    }

    private func defaultAnchor(on screen: NSScreen) -> CGPoint {
        PalettePlacement.defaultAnchor(
            in: screen.visibleFrame, width: metrics.size.panelWidth,
            topMarginFraction: Theme.Size.paletteTopMarginFraction)
    }

    private func handleLauncherWidgetShortcut(event: NSEvent, hasMarkedText: Bool) -> Bool {
        let slots = core.rootWidgetStore.visibleSlots()
        guard PaletteShortcutRouter.canHandleLauncherWidgetShortcut(
            surface: shortcutSurface,
            query: core.palette.query,
            isCompactBar: core.paletteCoordinator.presentation == .compactBar,
            isRepeat: event.isARepeat,
            hasMarkedText: hasMarkedText,
            menuOpen: core.palette.menuOpen,
            isControlListOpen: core.palette.isControlListOpen,
            hasWidgets: !slots.isEmpty
        ) else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let char =
            ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
        let digitIndex: Int? = {
            if let idx = FavoriteSlots.index(forKeyCode: event.keyCode) { return idx }
            return event.keyCode == 29 ? 9 : nil
        }()

        if mods == [.command, .shift], event.specialKey == .upArrow {
            core.palette.noteWidgetAction(.selectSlot(0))
            return true
        }
        if mods == [.command, .shift], event.specialKey == .downArrow,
            core.palette.selectedWidgetIndex != nil
        {
            core.palette.noteWidgetAction(.selectSlot(-1))
            return true
        }
        if mods == [.command, .option], let digitIndex {
            if core.palette.selectedWidgetIndex != nil {
                core.palette.noteWidgetAction(.activateItem(digitIndex))
                return true
            }
            if slots.indices.contains(digitIndex) {
                core.palette.noteWidgetAction(.selectSlot(digitIndex))
                return true
            }
        }
        guard core.palette.selectedWidgetIndex != nil else { return false }

        if mods == .command, let digitIndex {
            core.palette.noteWidgetAction(.activateItem(digitIndex))
            return true
        }
        if mods == [.command, .option], event.specialKey == .leftArrow {
            core.palette.noteWidgetAction(.reorder(-1))
            return true
        }
        if mods == [.command, .option], event.specialKey == .rightArrow {
            core.palette.noteWidgetAction(.reorder(1))
            return true
        }
        if mods == .command || mods == [.command, .shift], char == "+" || char == "=" {
            core.palette.noteWidgetAction(.resize(1))
            return true
        }
        if mods == .command, char == "-" {
            core.palette.noteWidgetAction(.resize(-1))
            return true
        }
        if mods == [.command, .shift], char == "," {
            core.palette.noteWidgetAction(.configure)
            return true
        }
        if mods == .command, char == "r" {
            core.palette.noteWidgetAction(.refresh)
            return true
        }
        if mods == .command, event.specialKey == .downArrow {
            core.palette.noteWidgetAction(.selectSlot(-1))
            return true
        }
        return false
    }

    private var metrics: InterfaceMetrics { core.settings.interfaceSize.metrics }
}

extension NSScreen {
    /// Survives a replug; the display ID is a session-only fallback.
    fileprivate var displayKey: String {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        guard let id = number?.uint32Value else { return "primary" }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
            let string = CFUUIDCreateString(nil, uuid) as String?
        else { return String(id) }
        return string.lowercased()
    }
}
