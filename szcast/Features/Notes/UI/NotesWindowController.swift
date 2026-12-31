import AppKit
import SwiftUI
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

@MainActor
final class NotesWindowController: NSObject, NSWindowDelegate {
    private static let frameAutosaveName = "Notes Window"

    private unowned let coordinator: NotesCoordinator
    private var panel: NotesPanel?
    private weak var editor: NoteTextView?
    private var editorObservers: [NotificationToken] = []
    private var titleObservation: ObservationSubscription<String?>?
    private var fitTask: Task<Void, Never>?
    private var liveResizeStartHeight: CGFloat?
    private var previousApp: NSRunningApplication?
    private weak var previousOwnWindow: NSWindow?
    private var focusGeneration = 0

    init(coordinator: NotesCoordinator) {
        self.coordinator = coordinator
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(focusEditor: Bool) {
        let panel = ensurePanel()
        panel.applyThemeAppearance(Theme.activePreset)
        if !panel.isVisible { captureFocusTarget() }
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        scheduleFit()
        seatTrafficLights(in: panel)
        // The corner is clipped in SwiftUI, so the shadow has to be recut from what was drawn.
        panel.invalidateShadow()
        if focusEditor {
            self.focusEditor(in: panel)
        } else {
            focusGeneration &+= 1
        }
    }

    func hide(restoreFocus: Bool) {
        focusGeneration &+= 1
        editor?.dismissCompletions()
        let restore = restoreFocus && !userMovedOn
        InheritedKey.suppress { panel?.orderOut(nil) }
        guard restore else { return }
        if let previousOwnWindow, previousOwnWindow.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            previousOwnWindow.makeKeyAndOrderFront(nil)
        } else {
            previousApp?.activate()
        }
    }

    func restoreFocus() {
        guard let panel, panel.isVisible else { return }
        panel.makeKeyAndOrderFront(nil)
        focusEditor(in: panel)
    }

    func editorReady(_ textView: NoteTextView) {
        editor = textView
        observeLayout(of: textView)
        scheduleFit()
        guard let panel, panel.isVisible else { return }
        focusEditor(in: panel)
    }

    func focusEditor() {
        guard let panel, panel.isVisible else { return }
        focusEditor(in: panel)
    }

    func moveToTopRight() {
        guard let panel, let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let inset: CGFloat = 40
        let destination = NoteWindowPlacement.topRight(panel.frame, in: visible, inset: inset)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(Theme.Duration.enter)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(destination, display: false)
        }
    }

    /// The bar's buttons never take focus, but the editor is re-seated in case anything else did.
    func format(_ action: NoteEditAction) {
        guard let panel, panel.isVisible, let editor else { return }
        if panel.firstResponder !== editor { panel.makeFirstResponder(editor) }
        editor.format(action)
    }

    func presentHeadingMenu(_ menu: NoteHeadingMenuWindowController) {
        guard let panel, panel.isVisible else { return }
        menu.show(above: panel)
    }

    /// Only this controller knows the host window, so handing it over stays its job.
    func presentSwitcher(_ switcher: NoteSwitcherWindowController) {
        guard let panel, panel.isVisible else { return }
        focusGeneration &+= 1
        switcher.show(under: panel)
    }

    func toggleActionsMenu(_ menu: NoteActionsMenuWindowController, items: [NoteActionMenuItem]) {
        guard let panel, panel.isVisible else { return }
        focusGeneration &+= 1
        menu.toggle(under: panel, items: items)
    }

    func showFindBar() {
        editor?.find(.showFindInterface)
    }

    func fitOnHeightChange() {
        scheduleFit()
    }

    func reloadEditorStyles() {
        guard let coordinator = editor?.editing as? NoteEditorView.Coordinator else { return }
        coordinator.renderer.reset()
    }

    func unfoldAllSections() {
        guard let coordinator = editor?.editing as? NoteEditorView.Coordinator else { return }
        coordinator.renderer.unfoldAll()
        if self.coordinator.fitsWindowToNote { scheduleFit() }
    }

    func shareText(_ text: String) {
        guard let view = editor ?? panel?.contentView else { return }
        let picker = NSSharingServicePicker(items: [text])
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    // MARK: - NSWindowDelegate

    /// The red button and ⌘W both arrive here, so closing is one path and never destroys state.
    func windowWillClose(_ notification: Notification) {
        coordinator.hide()
    }

    func windowDidResignKey(_ notification: Notification) {
        focusGeneration &+= 1
        editor?.dismissCompletions()
        coordinator.closeHeadingMenu()
        coordinator.flushAutosaveIfNoConflict()
    }

    /// `contentMinSize` alone leaks frames below it; AppKit takes whatever this returns verbatim.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(
            width: max(frameSize.width, Theme.Size.noteWindow.width),
            height: max(frameSize.height, Theme.Size.noteWindow.height))
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel else { return }
        seatTrafficLights(in: panel)
    }

    func windowDidUpdate(_ notification: Notification) {
        guard let panel else { return }
        seatTrafficLights(in: panel)
    }

    // MARK: - Private

    /// Typing fits before the frame draws, or the caret scrolls first and the text bounces back.
    private func observeLayout(of textView: NoteTextView) {
        guard let storage = textView.textStorage, let clipView = textView.enclosingScrollView?.contentView
        else { return }
        editorObservers = [
            observe(NSText.didChangeNotification, from: textView) { $0.fitToEditor() },
            observe(NSTextStorage.didProcessEditingNotification, from: storage) { $0.scheduleFit() },
            observe(NSView.frameDidChangeNotification, from: clipView) { $0.scheduleFit() }
        ]
    }

    private func observe(
        _ name: Notification.Name, from object: AnyObject,
        perform: @escaping @MainActor (NotesWindowController) -> Void
    ) -> NotificationToken {
        let center = NotificationCenter.default
        return NotificationToken(
            center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    perform(self)
                }
            },
            center: center)
    }

    /// Undo, note switches and the bars change layout mid-edit, so they fit once the edit is done.
    private func scheduleFit() {
        guard fitTask == nil else { return }
        fitTask = Task { [weak self] in
            guard let self else { return }
            fitTask = nil
            fitToEditor()
        }
    }

    func fitToEditor() {
        guard coordinator.fitsWindowToNote, let panel, panel.isVisible, !panel.inLiveResize,
            let editor, let clipView = editor.enclosingScrollView?.contentView,
            let visibleFrame = (panel.screen ?? NSScreen.main)?.visibleFrame
        else { return }
        let textHeight = editor.textHeight(upTo: Theme.Size.noteWindowMaxHeight)
        let frame = NoteWindowPlacement.fitting(
            panel.frame,
            toHeight: panel.frame.height - clipView.bounds.height + textHeight,
            within: Theme.Size.noteWindow.height...Theme.Size.noteWindowMaxHeight,
            in: visibleFrame)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func ensurePanel() -> NotesPanel {
        if let panel { return panel }
        let preset = Theme.activePreset
        let root = NotesView()
            .environment(coordinator)
            .environment(\.paletteThemePreset, preset)
            .environment(\.themeTokens, ThemeTokens.tokens(for: preset))
            .preferredColorScheme(ThemeAppearancePolicy.colorScheme(for: preset))
            .motionScope()
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        let panel = NotesPanel(
            content: hosting,
            size: Theme.Size.noteWindow,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            acceptsMain: true)
        panel.applyThemeAppearance(preset)
        // A title-bar accessory drops AppKit off its centred-title layout, so `NotesView` draws it.
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        // `.automatic` draws a hairline the moment the editor scrolls under the bar.
        panel.titlebarSeparatorStyle = .none
        panel.contentMinSize = Theme.Size.noteWindow
        panel.delegate = self
        panel.onEscape = { [weak self, weak coordinator] in
            if self?.editor?.isCompletionVisible == true {
                self?.editor?.dismissCompletions()
            } else if self?.editor?.enclosingScrollView?.isFindBarVisible == true {
                self?.editor?.find(.hideFindInterface)
            } else {
                coordinator?.handleEscape()
            }
        }
        panel.onMouseDown = { [weak coordinator] in coordinator?.noteWindowMouseDown() }
        panel.onDeleteChord = { [weak coordinator] in coordinator?.handleDeleteShortcut() ?? false }
        panel.onKeyEquivalent = { [weak coordinator] event in
            Self.handleWindowShortcut(event, coordinator: coordinator)
        }
        panel.commandChords = [
            "n": { [weak coordinator] in coordinator?.createNote() },
            "p": { [weak coordinator] in coordinator?.searchNotes() },
            "k": { [weak coordinator] in coordinator?.toggleActionsMenu() },
            "o": { [weak coordinator] in coordinator?.openNotesFolder() },
            "f": { [weak self] in self?.editor?.find(.showFindInterface) },
            "w": { [weak panel] in panel?.performClose(nil) }
        ]
        panel.optionCommandChords = [
            "t": { [weak coordinator] in coordinator?.toggleFormattingBar() }
        ]
        panel.setFrameAutosaveName(Self.frameAutosaveName)
        if !panel.setFrameUsingName(Self.frameAutosaveName) { panel.center() }
        // An autosaved frame can sit below the floor, so it is clamped on the way back in.
        panel.setContentSize(
            CGSize(
                width: max(panel.frame.width, Theme.Size.noteWindow.width),
                height: max(panel.frame.height, Theme.Size.noteWindow.height)))
        if let close = panel.standardWindowButton(.closeButton) {
            close.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(trafficLightFrameDidChange),
                name: NSView.frameDidChangeNotification, object: close)
        }
        self.panel = panel
        observeTitle()
        return panel
    }

    /// Idempotent, because AppKit re-seats the lights on a resize and on every title assignment.
    private func seatTrafficLights(in window: NSWindow) {
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap(window.standardWindowButton)
        guard let leading = buttons.first, let band = leading.superview?.bounds.height else {
            return
        }
        // Centred in the drawn band, not AppKit's shorter one, and clamped so none is clipped.
        let size = leading.frame.height
        let y = max(0, band - size - (Theme.Size.noteTitlebar - size) / 2)
        let shift = Theme.Size.noteTrafficLightInset - leading.frame.minX
        guard shift != 0 || leading.frame.origin.y != y else { return }
        for button in buttons {
            button.frame.origin.x += shift
            button.frame.origin.y = y
        }
    }

    @objc private func trafficLightFrameDidChange(_ notification: Notification) {
        // AppKit can finish laying out the traffic lights after posting the frame change.
        Task { @MainActor [weak self] in
            guard let self, let panel else { return }
            seatTrafficLights(in: panel)
        }
    }

    private func observeTitle() {
        titleObservation?.stop()
        panel?.title = coordinator.activeTitle
        let sub = ObservationSubscription(
            read: { [weak self] () -> String? in
                self?.coordinator.activeTitle
            },
            onChange: { [weak self] title in
                guard let self, let title, let panel = self.panel else { return }
                panel.title = title
                self.seatTrafficLights(in: panel)
            })
        sub.start()
        titleObservation = sub
    }

    private var userMovedOn: Bool {
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return frontmost != NSRunningApplication.current.processIdentifier
            && frontmost != previousApp?.processIdentifier
    }

    private func captureFocusTarget() {
        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.processIdentifier == NSRunningApplication.current.processIdentifier {
            previousApp = nil
            if let keyWindow = NSApp.keyWindow, keyWindow !== panel {
                previousOwnWindow = keyWindow
            }
        } else {
            previousApp = frontmost
            previousOwnWindow = nil
        }
    }

    private static func handleWindowShortcut(_ event: NSEvent, coordinator: NotesCoordinator?) -> Bool {
        guard let coordinator else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch modifiers {
        case .command:
            switch key {
            case "[":
                coordinator.selectPreviousNote()
                return true
            case "]":
                coordinator.selectNextNote()
                return true
            case "=", "+":
                coordinator.increaseFontSize()
                return true
            case "-":
                coordinator.decreaseFontSize()
                return true
            case "0":
                coordinator.resetFontSize()
                return true
            case ",":
                coordinator.openNotesSettings()
                return true
            case "d" where !coordinator.isSwitcherPresented:
                coordinator.duplicateActiveNote()
                return true
            default:
                return false
            }
        case [.command, .shift]:
            switch key {
            case "=", "+":
                coordinator.increaseFontSize()
                return true
            case "r":
                coordinator.renameActiveNote()
                return true
            case "l":
                coordinator.createQuicklinkForActiveNote()
                return true
            default:
                return false
            }
        case [.command, .option]:
            if key == "l" {
                coordinator.copyActiveNoteDeeplink()
                return true
            }
            return false
        case [.command, .shift, .option]:
            if key == "d" {
                coordinator.deleteActiveNoteImmediately()
                return true
            }
            return false
        default:
            return false
        }
    }

    private func focusEditor(in panel: NotesPanel) {
        guard let editor else { return }
        focusGeneration &+= 1
        let generation = focusGeneration
        panel.makeFirstResponder(editor)
        Task { @MainActor [weak self, weak panel, weak editor] in
            await Task.yield()
            guard let self, generation == self.focusGeneration,
                let panel, panel.isVisible, panel.isKeyWindow,
                let editor, editor.window === panel
            else { return }
            panel.makeFirstResponder(editor)
        }
    }
}
