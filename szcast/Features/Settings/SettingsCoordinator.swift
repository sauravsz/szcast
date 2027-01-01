import SwiftUI

/// Settings' lifecycle, independent of the palette: neither surface opens or closes the other.
@MainActor
final class SettingsCoordinator {
    private let window: AppWindowController
    /// Environment injection only — never for state this type owns.
    private unowned let core: AppCore
    /// The open window's session; the window's chrome and view tree own it, so this self-nils.
    private weak var navigation: SettingsNavigationState?
    /// The same session owns its transient editor stack; no panel survives the Settings window.
    private weak var editorPresenter: SettingsEditorPresenter?

    init(core: AppCore) {
        self.core = core
        window = AppWindowController(
            title: String(localized: "Settings"),
            contentSize: Theme.Size.settingsWindow,
            minimumSize: CGSize(width: 840, height: 600),
            resizable: true,
            autosaveName: "SettingsWindow",
            activation: core.activationPolicy
        )
    }

    /// A fresh window mounts on `tab`; an open one navigates to it, recording the jump in history.
    /// A nil `tab` only reveals the window, so re-opening a minimised one keeps the pane it was on.
    func showSettings(
        tab: SettingsTab? = nil,
        revealing target: SettingsTarget? = nil,
        dictationSection: DictationSettingsSection? = nil
    ) {
        core.usageCounter.recordUse()
        Task.detached(priority: .utility) { SettingsSearchCatalog.prewarm() }
        if window.focus() {
            if let destination = target?.tab ?? tab {
                navigation?.select(destination, revealing: target, dictationSection: dictationSection)
            } else if let dictationSection {
                navigation?.select(.dictationAndAI, dictationSection: dictationSection)
            }
            return
        }
        let initialTab = target?.tab ?? tab ?? (dictationSection != nil ? .dictationAndAI : .general)
        let navigation = SettingsNavigationState(
            tab: initialTab, revealing: target, dictationSection: dictationSection)
        let editorPresenter = SettingsEditorPresenter(core: core, navigation: navigation)
        self.navigation = navigation
        self.editorPresenter = editorPresenter
        let hosting = NSHostingController(
            rootView: SettingsRootView().settingsEnvironment(
                core: core, navigation: navigation, editorPresenter: editorPresenter))
        // Keep the window's size authoritative: an unconstrained fill would drive the frame.
        hosting.sizingOptions = []
        // The back/forward chevrons, the pane title and the sidebar's search field all ride on it.
        hosting.sceneBridgingOptions = [.toolbars, .title]
        window.show(chrome: SettingsWindowChrome(settings: core.settings)) { hosting }
        editorPresenter.attach(to: hosting.view.window)
    }

    func showAbout() {
        showSettings(tab: .about)
    }

    func showChangelog() {
        if let url = URL(string: "https://github.com/sauravsz/szcast/releases") {
            NSWorkspace.shared.open(url)
        }
    }

    func showBackupSettings() {
        showSettings(tab: .backup)
    }

    /// ⌘Q and the window's close button land here; the app itself keeps running.
    func closeSettings() {
        editorPresenter?.dismissAll()
        window.close()
    }

    func focusExisting() -> Bool {
        window.focus()
    }
}
