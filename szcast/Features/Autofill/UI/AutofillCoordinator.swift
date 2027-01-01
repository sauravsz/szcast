import AppKit
import SwiftUI

@MainActor
final class AutofillCoordinator {
    private struct Login {
        let name: String
        let username: String
        let password: String
        let totpConfig: KdbxTotpParser.Config?
    }

    private unowned let core: AppCore
    private let clipboard = AutofillClipboard()
    private var operation: Task<Void, Never>?
    private var operationID: UUID?
    private var detection: Task<Void, Never>?
    private var detectionID: UUID?
    private var siteCheck: Task<Void, Never>?
    private var siteCheckID: UUID?
    private var explicitPicker = false
    private var activeProvider: AutofillProvider?

    init(core: AppCore) { self.core = core }

    // Keep unlock, account details and editor surfaces at their normal size.
    var compactProvider: AutofillProvider? {
        guard let provider = provider(for: core.palette.mode), canOpenPicker(for: provider) else { return nil }
        switch provider {
        case .bitwarden:
            let service = core.bitwardenService
            return service.isUnlocked && service.isPickingLogin ? provider : nil
        case .keesz:
            let service = core.keeSZService
            return service.isUnlocked && service.isPickingLogin ? provider : nil
        }
    }

    func openPicker() {
        guard operation == nil else { return }
        let provider = core.settings.autofillProvider
        guard core.isAutofillProviderEnabled(provider) else {
            core.settingsCoordinator.showSettings(tab: .autofill)
            let name = provider.displayName
            core.showMessage(
                String(localized: "Enable \(name) or choose another Autofill provider in Settings."),
                tone: .danger)
            return
        }
        guard canOpenPicker(for: provider) else { return }
        if core.paletteCoordinator.isShowing(mode(for: provider)) && activeProvider == provider {
            return
        }
        explicitPicker = true
        defer { explicitPicker = false }
        core.paletteCoordinator.showPalette(mode: mode(for: provider), seeding: "")
    }

    func paletteWillShow(target: NSRunningApplication?) {
        closePicker()
        guard let provider = provider(for: core.palette.mode),
              core.isAutofillProviderEnabled(provider),
              canOpenPicker(for: provider) else { return }
        let browser = AutofillBrowser(rawValue: target?.bundleIdentifier ?? "")
        let automatic = provider == core.settings.autofillProvider && browser != nil && core.palette.query.isEmpty
        guard explicitPicker || automatic else { return }
        let wasUnlocked = isUnlocked(for: provider)
        enforceAutoLock(for: provider)
        guard !wasUnlocked || (isUnlocked(for: provider) && canOpenPicker(for: provider)) else {
            closePicker()
            return
        }
        activeProvider = provider
        setPicker(.resolving, on: provider)
        core.palette.selection = 0
        guard let target else {
            setPicker(.unavailable, on: provider)
            return
        }
        let id = UUID()
        detectionID = id
        detection = Task { [weak self] in
            defer {
                if let self, self.detectionID == id {
                    self.detectionID = nil
                    self.detection = nil
                }
            }
            guard !Task.isCancelled else { return }
            let site = await AutofillTarget.suggestion(for: target)
            guard let self, self.detectionID == id, !Task.isCancelled, activeProvider == provider,
                  core.isAutofillProviderEnabled(provider),
                  core.paletteCoordinator.isShowing(mode(for: provider)),
                  core.paletteCoordinator.targetApp == target,
                  currentPicker(on: provider) == .resolving else { return }
            setPicker(site.map(AutofillPicker.matches) ?? .unavailable, on: provider)
            if provider != .bitwarden || !AutofillPicker.isSearching(core.palette.query) {
                core.palette.selection = 0
            }
        }
    }

    static let addSiteShortcut = "⇧⌘U"

    func addSiteAction(
        for provider: AutofillProvider, edit: @escaping @MainActor (String) -> Void
    ) -> PopoverMenuItem? {
        guard activeProvider == provider, let origin = currentPicker(on: provider)?.webOrigin,
              let app = core.paletteCoordinator.targetApp else { return nil }
        return PopoverMenuItem(
            title: String(localized: "Add Current Site to Login"), icon: .symbol("globe"),
            shortcut: Self.addSiteShortcut, detail: origin
        ) { [weak self] in
            guard let self, activeProvider == provider, currentPicker(on: provider)?.webOrigin == origin else { return }
            siteCheck?.cancel()
            let id = UUID()
            siteCheckID = id
            siteCheck = Task { [weak self] in
                defer {
                    if let self, self.siteCheckID == id {
                        self.siteCheckID = nil
                        self.siteCheck = nil
                    }
                }
                guard !Task.isCancelled else { return }
                let page = await AutofillTarget.suggestion(for: app)
                guard let self, self.siteCheckID == id, !Task.isCancelled, activeProvider == provider,
                      core.isAutofillProviderEnabled(provider), core.paletteCoordinator.isShowing(mode(for: provider)),
                      core.paletteCoordinator.targetApp == app, currentPicker(on: provider)?.webOrigin == origin else { return }
                guard case .web(let url)? = page, AutofillDestination.origin(url) == origin else {
                    core.showMessage(String(localized: "The active page changed. Reopen Autofill Login."), tone: .danger)
                    return
                }
                edit(origin)
            }
        }
    }

    func addSiteFromBrowserAction(
        for provider: AutofillProvider, edit: @escaping @MainActor (String) -> Void
    ) -> PopoverMenuItem? {
        guard activeProvider == nil,
              let app = core.paletteCoordinator.targetApp,
              let bundle = app.bundleIdentifier,
              AutofillBrowser(rawValue: bundle) != nil
        else { return nil }
        return PopoverMenuItem(
            title: String(localized: "Add Current Site to Login"), icon: .symbol("globe"),
            shortcut: Self.addSiteShortcut
        ) { [weak self] in
            guard let self else { return }
            siteCheck?.cancel()
            let id = UUID()
            siteCheckID = id
            siteCheck = Task { [weak self] in
                defer {
                    if let self, self.siteCheckID == id {
                        self.siteCheckID = nil
                        self.siteCheck = nil
                    }
                }
                guard !Task.isCancelled else { return }
                let page = await AutofillTarget.suggestion(for: app)
                guard let self, self.siteCheckID == id, !Task.isCancelled,
                      core.isAutofillProviderEnabled(provider),
                      core.paletteCoordinator.isShowing(mode(for: provider)),
                      core.paletteCoordinator.targetApp == app else { return }
                guard case .web(let url)? = page, let origin = AutofillDestination.origin(url) else {
                    core.showMessage(
                        String(localized: "Couldn’t verify an HTTPS website in the active browser."),
                        tone: .danger)
                    return
                }
                edit(origin)
            }
        }
    }

    func closePicker() {
        siteCheckID = nil
        siteCheck?.cancel()
        siteCheck = nil
        detectionID = nil
        detection?.cancel()
        detection = nil
        guard let provider = activeProvider else { return }
        activeProvider = nil
        setPicker(nil, on: provider)
    }

    func stop() {
        closePicker()
        operationID = nil
        operation?.cancel()
        operation = nil
        clipboard.clearIfOwned()
    }

    func request(id: String, revision: String?, generation: UUID) {
        guard let target = verifiedTarget(for: .bitwarden) else { return }
        guard let name = core.bitwardenService.authorizedLogin(
            id: id, revision: revision, generation: generation, destination: target.destination)?.name else {
            core.showMessage(String(localized: "No matching login URI for \(target.destination.label)."), tone: .danger)
            return
        }
        fill(provider: .bitwarden, target: target.target, app: target.app, expectedName: name) { [weak self] in
            guard let self,
                  let item = core.bitwardenService.authorizedLogin(
                    id: id, revision: revision, generation: generation, destination: target.destination)
            else { return nil }
            return Login(name: item.name, username: item.username, password: item.password, totpConfig: item.totpConfig)
        }
    }

    func requestAutoType(id: String, revision: String?, generation: UUID, pressReturn: Bool = false) {
        guard let target = verifiedTarget(for: .bitwarden) else { return }
        guard let preview = core.bitwardenService.authorizedLogin(
            id: id, revision: revision, generation: generation, destination: target.destination)
        else {
            core.showMessage(String(localized: "No matching login URI for \(target.destination.label)."), tone: .danger)
            return
        }
        if case .failure = CredentialAutoTypePlan.build(
            username: preview.username, password: preview.password, pressReturn: pressReturn)
        {
            core.showMessage(
                String(localized: "Auto-Type refuses credentials with control characters or newlines."),
                tone: .danger)
            return
        }
        autoType(
            provider: .bitwarden, target: target.target, app: target.app,
            expectedName: preview.name, pressReturn: pressReturn
        ) { [weak self] in
            guard let self,
                  let item = core.bitwardenService.authorizedLogin(
                    id: id, revision: revision, generation: generation, destination: target.destination)
            else { return nil }
            return Login(name: item.name, username: item.username, password: item.password, totpConfig: item.totpConfig)
        }
    }

    func requestKeeSZ(id: String, modified: Date?, generation: UInt64) {
        guard let target = verifiedTarget(for: .keesz) else { return }
        guard let name = core.keeSZService.authorizedEntry(
            id: id, modified: modified, generation: generation, destination: target.destination)?.title else {
            core.showMessage(String(localized: "No matching login URI for \(target.destination.label)."), tone: .danger)
            return
        }
        fill(provider: .keesz, target: target.target, app: target.app, expectedName: name) { [weak self] in
            guard let self,
                  let entry = core.keeSZService.authorizedEntry(
                    id: id, modified: modified, generation: generation, destination: target.destination)
            else { return nil }
            return Login(name: entry.title, username: entry.username, password: entry.password, totpConfig: entry.totpConfig)
        }
    }

    private func verifiedTarget(for provider: AutofillProvider)
        -> (app: NSRunningApplication, target: AutofillTarget, destination: AutofillDestination)?
    {
        guard operation == nil, core.isAutofillProviderEnabled(provider),
              core.paletteCoordinator.isShowing(mode(for: provider)) else { return nil }
        guard let app = core.paletteCoordinator.targetApp else {
            core.showMessage(String(localized: "Focus a supported login form and allow Accessibility access."), tone: .danger)
            return nil
        }
        let target: AutofillTarget
        switch AutofillTarget.captureResult(app) {
        case .success(let captured):
            target = captured
        case .failure(let failure):
            core.showMessage(Self.message(for: failure), tone: .danger)
            return nil
        }
        if let picker = currentPicker(on: provider), picker != .matches(target.destination) {
            core.showMessage(String(localized: "The active page changed. Reopen Autofill Login."), tone: .danger)
            return nil
        }
        return (app, target, target.destination)
    }

    private static func message(for failure: AutofillCaptureFailure) -> String {
        switch failure {
        case .accessibilityDenied:
            String(localized: "Allow Accessibility access for szcast in System Settings.")
        case .untrustedApp:
            String(localized: "This app or browser couldn’t be verified for Autofill.")
        case .unverifiedPage:
            String(localized: "Couldn’t verify the active HTTPS page URL.")
        case .ambiguousForm:
            String(localized: "Multiple login or password fields found on this page.")
        case .noLoginForm:
            String(localized: "No editable login form found. Focus the username or password field.")
        }
    }

    private func fill(
        provider: AutofillProvider,
        target: AutofillTarget,
        app: NSRunningApplication,
        expectedName: String,
        authorize: @escaping @MainActor () -> Login?
    ) {
        let session = core.palette.focusToken
        let initialChangeCount = clipboard.changeCount
        let deadline = ContinuousClock.now + .seconds(45)
        let opID = UUID()
        operationID = opID
        operation = Task { [weak self] in
            defer {
                if let self, self.operationID == opID {
                    self.operationID = nil
                    self.operation = nil
                }
            }
            guard let self, !Task.isCancelled, self.operationID == opID else { return }
            guard ContinuousClock.now < deadline,
                  core.isAutofillProviderEnabled(provider),
                  core.paletteCoordinator.isShowing(mode(for: provider)),
                  core.palette.focusToken == session, core.paletteCoordinator.targetApp == app else { return }
            core.paletteCoordinator.hidePalette()
            // `hidePalette()` calls `popToRoot()` synchronously when Pop to Root is Immediately,
            // which legitimately bumps `focusToken`; track post-hide transitions instead.
            let postHideSession = core.palette.focusToken
            for _ in 0..<20 {
                guard !Task.isCancelled, self.operationID == opID,
                      !core.paletteCoordinator.isVisible else { return }
                let active = NSWorkspace.shared.frontmostApplication
                if active == app || (active != nil && active != NSRunningApplication.current) { break }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            guard !Task.isCancelled, self.operationID == opID,
                  !core.paletteCoordinator.isVisible,
                  core.palette.focusToken == postHideSession else { return }
            guard ContinuousClock.now < deadline, NSWorkspace.shared.frontmostApplication == app,
                  core.isAutofillProviderEnabled(provider),
                  let item = authorize(),
                  item.name == expectedName, target.fill(username: item.username, password: item.password) else {
                core.showMessage(String(localized: "Autofill stopped. Check the form and try again."), tone: .danger)
                return
            }
            if target.hasPassword, let config = item.totpConfig {
                clipboard.copyIfUnchanged(since: initialChangeCount) {
                    KdbxTotpParser.tokenInfo(for: config, at: Date()).currentCode
                }
            }
        }
    }

    private func autoType(
        provider: AutofillProvider,
        target: AutofillTarget,
        app: NSRunningApplication,
        expectedName: String,
        pressReturn: Bool,
        authorize: @escaping @MainActor () -> Login?
    ) {
        let session = core.palette.focusToken
        let deadline = ContinuousClock.now + .seconds(45)
        let opID = UUID()
        operationID = opID
        operation = Task { [weak self] in
            defer {
                if let self, self.operationID == opID {
                    self.operationID = nil
                    self.operation = nil
                }
            }
            guard let self, !Task.isCancelled, self.operationID == opID else { return }
            guard ContinuousClock.now < deadline,
                  core.isAutofillProviderEnabled(provider),
                  core.paletteCoordinator.isShowing(mode(for: provider)),
                  core.palette.focusToken == session, core.paletteCoordinator.targetApp == app else { return }
            core.paletteCoordinator.hidePalette()
            let postHideSession = core.palette.focusToken
            for _ in 0..<20 {
                guard !Task.isCancelled, self.operationID == opID,
                      !core.paletteCoordinator.isVisible else { return }
                let active = NSWorkspace.shared.frontmostApplication
                if active == app || (active != nil && active != NSRunningApplication.current) { break }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            guard !Task.isCancelled, self.operationID == opID,
                  !core.paletteCoordinator.isVisible,
                  core.palette.focusToken == postHideSession else { return }
            guard ContinuousClock.now < deadline, NSWorkspace.shared.frontmostApplication == app,
                  core.isAutofillProviderEnabled(provider),
                  let item = authorize(),
                  item.name == expectedName,
                  case .success(let plan) = CredentialAutoTypePlan.build(
                    username: item.username, password: item.password, pressReturn: pressReturn),
                  await target.typeCredentials(plan)
            else {
                core.showMessage(
                    String(localized: "Auto-Type stopped. Check the active login form and try again."),
                    tone: .danger)
                return
            }
        }
    }

    private func canOpenPicker(for provider: AutofillProvider) -> Bool {
        switch provider {
        case .bitwarden:
            !core.bitwardenService.isFormActive && core.bitwardenService.pendingReprompt == nil
        case .keesz:
            !core.keeSZService.isFormActive
        }
    }

    private func isUnlocked(for provider: AutofillProvider) -> Bool {
        switch provider {
        case .bitwarden: core.bitwardenService.isUnlocked
        case .keesz: core.keeSZService.isUnlocked
        }
    }

    private func enforceAutoLock(for provider: AutofillProvider) {
        switch provider {
        case .bitwarden: core.bitwardenService.enforceAutoLockDeadlineIfNeeded()
        case .keesz: core.keeSZService.enforceAutoLockDeadlineIfNeeded()
        }
    }

    private func currentPicker(on provider: AutofillProvider) -> AutofillPicker? {
        switch provider {
        case .bitwarden: core.bitwardenService.autofillPicker
        case .keesz: core.keeSZService.autofillPicker
        }
    }

    private func setPicker(_ state: AutofillPicker?, on provider: AutofillProvider) {
        switch provider {
        case .bitwarden: core.bitwardenService.setAutofillPicker(state)
        case .keesz: core.keeSZService.setAutofillPicker(state)
        }
    }

    private func mode(for provider: AutofillProvider) -> PaletteMode {
        switch provider {
        case .bitwarden: .bitwarden
        case .keesz: .keesz
        }
    }

    private func provider(for mode: PaletteMode) -> AutofillProvider? {
        switch mode {
        case .bitwarden: .bitwarden
        case .keesz: .keesz
        default: nil
        }
    }
}

struct AutofillSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    private var selectedProvider: AutofillProvider { settings.autofillProvider }
    private var isSelectedEnabled: Bool { core.isAutofillProviderEnabled(selectedProvider) }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .autofill) {
            DashboardPageHeader(
                "Autofill",
                subtitle: "Choose which vault handles Autofill Login and its global shortcut."
            )

            DashboardSettingsCard(anchor: .autofillProvider) {
                DashboardLabeledRow {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsRowTitle(.autofillProvider, "Autofill Provider")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("Opens directly when you trigger Autofill Login.")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } control: {
                    Picker(String(localized: "Autofill Provider"), selection: $settings.autofillProvider) {
                        ForEach(AutofillProvider.allCases) { provider in
                            Text(verbatim: provider.displayName).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                if !isSelectedEnabled {
                    DashboardDivider()
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.orange)
                            .accessibilityHidden(true)
                        Text(selectedProvider == .keesz
                            ? "KeeSZ is currently turned off."
                            : "Bitwarden is currently turned off.")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                        Spacer(minLength: 8)
                        Button(selectedProvider == .keesz
                            ? String(localized: "Enable KeeSZ")
                            : String(localized: "Enable Bitwarden")) {
                            switch selectedProvider {
                            case .bitwarden: settings.bitwardenEnabled = true
                            case .keesz: settings.keeszEnabled = true
                            }
                            core.applyExtendedFeaturesPresence()
                        }
                        .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))
                    }
                }

                DashboardDivider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Type to search all logins.")
                    Text("Return fills a matching login or opens another login for review.")
                    Text("Save the exact HTTPS site or macosapp://bundle.id on the login.")
                    Text(
                        """
                        If a 2FA code is available, Autofill copies it to the clipboard and clears it \
                        after 30 seconds unless you copy something else.
                        """
                    )
                }
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            }

            FeatureCommandsCard(owner: .autofill, anchor: .autofillCommands)
        }
    }
}
