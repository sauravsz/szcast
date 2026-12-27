import AppKit
import SwiftUI

/// Dark charcoal/graphite Bitwarden vault theme paired with Bitwarden blue (#175DDC) accents.
enum BitwardenPalette {
    static let windowFill = Color(red: 0.082, green: 0.088, blue: 0.100)
    static let surfaceElevated = Color(red: 0.118, green: 0.125, blue: 0.142)
    static let surfaceInput = Color(red: 0.150, green: 0.158, blue: 0.178)
    static let rowSelected = Color(red: 0.090, green: 0.365, blue: 0.863).opacity(0.24)
    static let borderSubtle = Color.white.opacity(0.085)
    static let borderStrong = Color.white.opacity(0.14)
    static let accent = Color(red: 0.090, green: 0.365, blue: 0.863) // #175DDC
    static let accentSoft = Color(red: 0.090, green: 0.365, blue: 0.863).opacity(0.16)
    static let accentMutedText = Color(red: 0.56, green: 0.74, blue: 1.00)
    static let success = Color(red: 0.30, green: 0.78, blue: 0.50)
    static let danger = Color(red: 0.92, green: 0.36, blue: 0.34)
    static let warning = Color(red: 0.95, green: 0.72, blue: 0.25)
    static let textPrimary = Color.white.opacity(0.92)
    static let textSecondary = Color.white.opacity(0.62)
    static let textMuted = Color.white.opacity(0.42)
}

struct BitwardenPillButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case danger
        case subtle
    }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(foreground)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(background.opacity(configuration.isPressed ? 0.78 : 1.0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var foreground: Color {
        switch kind {
        case .primary: .white
        case .secondary: BitwardenPalette.textPrimary
        case .danger: BitwardenPalette.danger
        case .subtle: BitwardenPalette.textSecondary
        }
    }

    private var background: Color {
        switch kind {
        case .primary: BitwardenPalette.accent
        case .secondary: BitwardenPalette.surfaceInput
        case .danger: BitwardenPalette.danger.opacity(0.14)
        case .subtle: Color.white.opacity(0.04)
        }
    }

    private var borderColor: Color {
        switch kind {
        case .primary: Color.white.opacity(0.16)
        case .secondary: BitwardenPalette.borderStrong
        case .danger: BitwardenPalette.danger.opacity(0.35)
        case .subtle: BitwardenPalette.borderSubtle
        }
    }
}

/// Bitwarden Vault palette screen supporting login, 2FA, offline unlock, Touch ID, and full CRUD.
@MainActor
struct BitwardenScreen: PaletteScreen {
    @Bindable var service: BitwardenService
    let core: AppCore
    @Bindable var vm: PaletteState

    var rows: [BitwardenItem] {
        service.isUnlocked && !service.isFormActive ? service.filteredItems : []
    }

    var primaryActionTitle: String {
        guard let item = targetItem(at: vm.selection) else {
            return String(localized: "Copy Username")
        }
        if item.type == .card { return String(localized: "Copy Card Number") }
        if item.username.isEmpty && !item.notes.isEmpty { return String(localized: "Copy Notes") }
        return String(localized: "Copy Username")
    }

    var hidesSearchField: Bool {
        !service.isUnlocked || service.isFormActive || service.resumedItem != nil
    }

    func hasPrimaryAction(at selection: Int) -> Bool {
        service.isUnlocked && !service.isFormActive && targetItem(at: selection) != nil
    }

    func hasActions(at selection: Int) -> Bool {
        service.isUnlocked && !service.isFormActive
    }

    func activate(at selection: Int) {
        guard let item = targetItem(at: selection) else { return }
        if item.type == .card, let number = item.card?.number, !number.isEmpty {
            service.copyCardNumber(for: item)
        } else if !item.username.isEmpty {
            service.copyUsername(for: item)
        } else if !item.notes.isEmpty {
            service.copyPlainValue(item.notes, label: String(localized: "Notes"))
        }
    }

    func secondary(at selection: Int) -> Bool {
        guard let item = targetItem(at: selection) else { return false }
        if !item.password.isEmpty {
            service.copyPassword(for: item)
            return true
        }
        if let code = item.card?.code, !code.isEmpty {
            service.copyCardCode(for: item)
            return true
        }
        if !item.notes.isEmpty {
            service.copyPlainValue(item.notes, label: String(localized: "Notes"))
            return true
        }
        return false
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        false
    }

    func move(_ delta: Int, axis: PaletteAxis, from selection: Int) -> Int? {
        guard axis == .vertical, !rows.isEmpty else { return nil }
        let next = max(0, min(rows.count - 1, selection + delta))
        service.selectItem(rows[next])
        return next
    }

    func headerAccessory(
        at selection: Int, focus: FocusState<String?>.Binding
    ) -> PaletteHeaderAccessory? {
        nil
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        guard service.isUnlocked, !service.isFormActive else { return nil }
        let item = targetItem(at: selection)
        var menuItems: [PopoverMenuItem] = []

        if let item {
            if !item.username.isEmpty {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy Username"),
                        systemImage: "person.fill",
                        shortcut: "⌘B"
                    ) { service.copyUsername(for: item) })
            }
            if !item.password.isEmpty {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy Password"),
                        systemImage: "key.fill",
                        shortcut: "⌘C"
                    ) { service.copyPassword(for: item) })
            }
            if item.totpConfig != nil {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy 2FA Code"),
                        systemImage: "clock.badge.checkmark",
                        shortcut: "⌘T"
                    ) { service.copyTotpCode(for: item) })
            }
            if !item.uris.isEmpty {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Open Website"),
                        systemImage: "globe",
                        shortcut: "⌘U"
                    ) { service.openPrimaryURL(for: item) })
            }
            if !item.isInTrash {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Edit Item"),
                        systemImage: "pencil",
                        startsSection: true,
                        shortcut: "⌘E"
                    ) { service.openEditor(for: item) })
            }
        }

        menuItems.append(
            PopoverMenuItem(
                title: String(localized: "New Item"),
                systemImage: "plus",
                startsSection: true,
                shortcut: "⌘N"
            ) { service.beginCreateItem() })
        menuItems.append(
            PopoverMenuItem(
                title: String(localized: "Sync Vault"),
                systemImage: "arrow.triangle.2.circlepath",
                shortcut: "⌘R"
            ) { Task { _ = await service.syncNow() } })
        menuItems.append(
            PopoverMenuItem(
                title: String(localized: "Lock Vault"),
                systemImage: "lock.fill",
                shortcut: "⌘L"
            ) { service.lockVault() })

        if service.resumedItem != nil {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Back to List"),
                    systemImage: "chevron.left",
                    startsSection: true,
                    shortcut: "Esc"
                ) { service.clearResumedItem() })
        }

        return PopoverMenuContent(header: String(localized: "Bitwarden"), items: menuItems)
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(BitwardenPaletteContainerView(service: service, core: core, vm: vm))
    }

    private func targetItem(at selection: Int) -> BitwardenItem? {
        if let resumed = service.resumedItem { return resumed }
        if let sel = service.selectedItem { return sel }
        let items = rows
        guard items.indices.contains(selection) else { return items.first }
        return items[selection]
    }

    static func activeItem(service: BitwardenService, selection: Int = 0) -> BitwardenItem? {
        if let resumed = service.resumedItem { return resumed }
        if let sel = service.selectedItem { return sel }
        let items = service.filteredItems
        guard !items.isEmpty else { return nil }
        let clamped = min(max(selection, 0), items.count - 1)
        return items[clamped]
    }
}

private struct BitwardenPaletteContainerView: View {
    @Bindable var service: BitwardenService
    let core: AppCore
    @Bindable var vm: PaletteState

    var body: some View {
        ZStack {
            BitwardenPalette.windowFill.ignoresSafeArea()
            contentView
            if service.pendingReprompt != nil {
                BitwardenRepromptOverlay(service: service)
            }
        }
        .foregroundStyle(BitwardenPalette.textPrimary)
        .onAppear {
            service.handlePaletteOpen()
            if service.searchQuery != vm.query {
                service.searchQuery = vm.query
            }
        }
        .onChange(of: vm.query) { _, next in
            if service.searchQuery != next {
                service.searchQuery = next
            }
        }
        .onChange(of: service.searchQuery) { _, next in
            if vm.query != next {
                vm.query = next
            }
        }
    }

    @ViewBuilder
    private var contentView: some View {
        if service.isUnlocked {
            unlockedContent
        } else {
            BitwardenUnlockView(service: service, core: core)
        }
    }

    @ViewBuilder
    private var unlockedContent: some View {
        switch service.activeFormMode {
        case .createFolder:
            BitwardenNewFolderView(service: service)
        case .createItem, .editItem:
            BitwardenItemEditorView(service: service)
        case .none:
            if let resumed = service.resumedItem {
                BitwardenResumedCard(
                    item: resumed,
                    service: service,
                    onShowAll: { service.clearResumedItem() })
            } else {
                BitwardenSplitVaultView(service: service)
            }
        }
    }
}

// MARK: - Unlock & Sign-In View

private struct BitwardenUnlockView: View {
    @Bindable var service: BitwardenService
    let core: AppCore

    @State private var passwordInput: String = ""
    @State private var apiClientIDInput: String = ""
    @State private var apiClientSecretInput: String = ""
    @State private var twoFactorCodeInput: String = ""
    @State private var rememberTwoFactor: Bool = true
    private enum FocusField: Hashable {
        case serverURL, email, clientID, clientSecret, password, twoFactorCode
    }

    @State private var showPasswordLoginForm: Bool = false
    @FocusState private var focusedField: FocusField?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerBanner

                if service.canAttemptTouchIDUnlock() && !showPasswordLoginForm && service.pendingTwoFactor == nil {
                    touchIDCard
                } else {
                    signInCard
                }
            }
            .padding(20)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if apiClientIDInput.isEmpty && apiClientSecretInput.isEmpty {
                let creds = service.loadSavedAPIKeyCredentials()
                apiClientIDInput = creds.clientID
                apiClientSecretInput = creds.clientSecret
            }
            focusedField = service.canAttemptTouchIDUnlock() ? nil : .password
        }
        .onChange(of: focusedField) { _, field in
            core.palette.noteEditingField(field != nil)
        }
        .onDisappear {
            core.palette.noteEditingField(false)
        }
    }

    private var headerBanner: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(BitwardenPalette.accentSoft)
                    .frame(width: 42, height: 42)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(BitwardenPalette.accent.opacity(0.4), lineWidth: 1)
                    )
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Bitwarden Vault"))
                    .font(.system(size: 16, weight: .semibold))
                Text(subtitleText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if service.hasCachedOfflineVault {
                Text(String(localized: "Offline Ready"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.success)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(BitwardenPalette.success.opacity(0.14)))
            }
        }
    }

    private var subtitleText: String {
        if !service.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(service.email) · \(service.serverPreset.displayName)"
        }
        return String(localized: "Connect to Bitwarden or self-hosted Vaultwarden.")
    }

    private var touchIDCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "touchid")
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(BitwardenPalette.accentMutedText)
                .padding(.top, 6)

            Text(String(localized: "Unlock Bitwarden with Touch ID"))
                .font(.system(size: 14, weight: .semibold))

            if let touchIDError = service.touchIDErrorMessage {
                Text(touchIDError)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BitwardenPalette.danger)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button {
                    Task { _ = await service.unlockWithTouchID() }
                } label: {
                    Label(String(localized: "Touch ID Unlock"), systemImage: "touchid")
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                .disabled(service.isAuthenticatingTouchID || service.isLoading)

                Button {
                    showPasswordLoginForm = true
                    focusedField = .password
                } label: {
                    Text(String(localized: "Use Master Password"))
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BitwardenPalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1)
        )
    }

    private var signInCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Server & Auth Method pickers
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Server"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                    Picker("", selection: $service.serverPreset) {
                        ForEach(BitwardenServerPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Login Method"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                    Picker("", selection: $service.authMethod) {
                        ForEach(BitwardenAuthMethod.allCases) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            }

            if service.serverPreset == .custom {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Vaultwarden / Custom Server URL"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                    TextField("https://vaultwarden.example.com", text: $service.customServerURL)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($focusedField, equals: .serverURL)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Account Email"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                TextField("you@example.com", text: $service.email)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($focusedField, equals: .email)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
            }

            if service.authMethod == .apiKey {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "API Client ID"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                    TextField("user.xxxxxxxx-xxxx-...", text: $apiClientIDInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .focused($focusedField, equals: .clientID)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "API Client Secret"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                    RevealableSecureField(
                        title: String(localized: "API Client Secret"),
                        text: $apiClientSecretInput,
                        prompt: Text("client_secret"))
                    .focused($focusedField, equals: .clientSecret)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Master Password"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                RevealableSecureField(
                    title: String(localized: "Master Password"),
                    text: $passwordInput,
                    prompt: Text(String(localized: "Enter master password")))
                .focused($focusedField, equals: .password)
                .onSubmit { submitUnlock() }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))
            }

            if let challenge = service.pendingTwoFactor {
                twoFactorSection(challenge: challenge)
            }

            if let errorMessage = service.errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BitwardenPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    submitUnlock()
                } label: {
                    if service.isLoading {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(String(localized: "Unlocking…"))
                        }
                    } else {
                        Text(service.pendingTwoFactor != nil
                            ? String(localized: "Verify & Unlock")
                            : String(localized: "Unlock Vault"))
                    }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                .disabled(service.isLoading || passwordInput.isEmpty)

                if service.hasCachedOfflineVault {
                    Button(String(localized: "Unlock Offline")) {
                        Task { _ = await service.unlockFromOfflineCache(masterPassword: passwordInput) }
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    .disabled(service.isLoading || passwordInput.isEmpty)
                }

                Spacer(minLength: 0)

                if service.canAttemptTouchIDUnlock() {
                    Button {
                        showPasswordLoginForm = false
                        Task { _ = await service.unlockWithTouchID() }
                    } label: {
                        Image(systemName: "touchid")
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                    .help(String(localized: "Unlock with Touch ID"))
                }

                Button(String(localized: "Settings")) {
                    core.settingsCoordinator.showSettings(tab: .bitwarden)
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BitwardenPalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func twoFactorSection(challenge: BitwardenTwoFactorChallenge) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(challenge.isNewDeviceVerification
                    ? String(localized: "New Device Email Verification")
                    : String(localized: "Two-Step Verification"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.warning)
                Spacer(minLength: 0)
                if challenge.providers.count > 1 {
                    Picker("", selection: $service.selectedTwoFactorProvider) {
                        ForEach(challenge.providers) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            }

            if !service.selectedTwoFactorProvider.isCodeSupported {
                Text(String(localized: "Switch 2FA method or use Personal API Key in Settings for Passkey/Duo accounts."))
                    .font(.system(size: 11))
                    .foregroundStyle(BitwardenPalette.textSecondary)
            } else {
                TextField(String(localized: "6-digit or email verification code"), text: $twoFactorCodeInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .focused($focusedField, equals: .twoFactorCode)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.warning.opacity(0.45), lineWidth: 1))
                    .onSubmit { submitUnlock() }

                if !challenge.isNewDeviceVerification {
                    Toggle(String(localized: "Remember this device for 30 days"), isOn: $rememberTwoFactor)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(BitwardenPalette.warning.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(BitwardenPalette.warning.opacity(0.28), lineWidth: 1)
        )
    }

    private func submitUnlock() {
        let code = twoFactorCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = service.pendingTwoFactor != nil ? service.selectedTwoFactorProvider : nil
        Task {
            let ok = await service.unlock(
                masterPassword: passwordInput,
                apiClientID: service.authMethod == .apiKey ? apiClientIDInput : nil,
                apiClientSecret: service.authMethod == .apiKey ? apiClientSecretInput : nil,
                twoFactorCode: code.isEmpty ? nil : code,
                twoFactorProvider: provider,
                rememberTwoFactor: rememberTwoFactor)
            if ok {
                passwordInput = ""
                twoFactorCodeInput = ""
            }
        }
    }
}

// MARK: - Split Vault View

private struct BitwardenSplitVaultView: View {
    @Bindable var service: BitwardenService

    var body: some View {
        VStack(spacing: 0) {
            topActionBar
            if service.needsRefresh {
                syncWarningBanner
            }
            Divider().overlay(BitwardenPalette.borderSubtle)
            VaultColumns(divider: BitwardenPalette.borderSubtle) {
                sidebarColumn
            } list: {
                itemListColumn
            } inspector: {
                inspectorColumn
            }
        }
    }

    private var topActionBar: some View {
        HStack(spacing: 8) {
            Label {
                Text(service.activeFilter.title)
                    .font(.system(size: 12, weight: .semibold))
            } icon: {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }

            if service.isOfflineSession || service.needsRefresh {
                Text(service.isOfflineSession ? String(localized: "Offline · Read only") : String(localized: "Sync required"))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.warning)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(BitwardenPalette.warning.opacity(0.16)))
            }

            Spacer(minLength: 0)
            Menu {
                Picker("Sort by", selection: $service.order) {
                    ForEach(BitwardenOrder.allCases, id: \.self) { order in
                        Text(order.title).tag(order)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .fixedSize().accessibilityLabel("Sort items")
            .help("Search with name:, user:, site:, folder:, is:favorite or has:passkey")

            Button {
                Task { _ = await service.syncNow() }
            } label: {
                if service.isSyncing {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text(String(localized: "Syncing…"))
                    }
                } else {
                    Label(String(localized: "Sync"), systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .disabled(service.isSyncing || service.isSaving)
            .help(String(localized: "Sync Vault (⌘R)"))

            Button {
                service.beginCreateItem()
            } label: {
                Label(String(localized: "New Item"), systemImage: "plus")
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            .disabled(!service.canWrite)
            .help(String(localized: "New Item (⌘N)"))

            Button {
                service.lockVault()
            } label: {
                Label(String(localized: "Lock"), systemImage: "lock.fill")
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(BitwardenPalette.surfaceElevated.opacity(0.6))
    }

    private var syncWarningBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(BitwardenPalette.warning)
            Text(service.errorMessage ?? String(localized: "Sync failed. Editing is paused until the vault syncs."))
                .font(.system(size: 11))
                .foregroundStyle(BitwardenPalette.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(String(localized: "Retry")) {
                Task { _ = await service.syncNow() }
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            .disabled(service.isSyncing || service.isSaving)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(BitwardenPalette.warning.opacity(0.1))
    }

    private var sidebarColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                filterRow(.all, icon: "tray.full.fill", count: service.activeItemsCount)
                filterRow(.favorites, icon: "star.fill", count: service.favoritesCount)
                filterRow(.totp, icon: "clock.badge.checkmark", count: service.totpItemsCount)

                sectionLabel(String(localized: "Types"))
                filterRow(.logins, icon: "key.fill", count: countType(.login))
                filterRow(.notes, icon: "note.text", count: countType(.secureNote))
                filterRow(.cards, icon: "creditcard.fill", count: countType(.card))
                filterRow(.identities, icon: "person.text.rectangle.fill", count: countType(.identity))

                HStack {
                    sectionLabel(String(localized: "Folders"))
                    Spacer(minLength: 0)
                    Button {
                        service.beginCreateFolder()
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!service.canWrite)
                    .help(String(localized: "Create Folder"))
                }

                ForEach(service.folders) { folder in
                    filterRow(
                        .folder(folder.id, folder.name),
                        icon: "folder.fill",
                        count: service.folderItemCount(folder.id))
                    .contextMenu {
                        Button("Rename Folder…") { service.beginCreateFolder(renaming: folder) }
                            .disabled(!service.canWrite)
                        Button("Delete Folder…", role: .destructive) {
                            Task { await service.deleteFolder(folder) }
                        }
                        .disabled(!service.canWrite)
                    }
                }

                if !service.organizationNames.isEmpty {
                    sectionLabel(String(localized: "Organizations"))
                    ForEach(service.organizationNames.keys.sorted(), id: \.self) { id in
                        filterRow(.organization(id, service.organizationNames[id] ?? id), icon: "building.2",
                                  count: service.items.filter { !$0.isInTrash && $0.organizationId == id }.count)
                    }
                }
                if !service.collections.isEmpty {
                    sectionLabel(String(localized: "Collections"))
                    ForEach(service.collections) { collection in
                        filterRow(.collection(collection.id, collection.name), icon: "square.stack",
                                  count: service.items.filter { !$0.isInTrash && $0.collectionIds.contains(collection.id) }.count)
                    }
                }

                Divider()
                    .overlay(BitwardenPalette.borderSubtle)
                    .padding(.vertical, 6)

                filterRow(.trash, icon: "trash.fill", count: service.trashedItemsCount)
            }
            .padding(8)
        }
    }

    private func countType(_ type: BitwardenItem.ItemType) -> Int {
        service.items.filter { !$0.isInTrash && $0.type == type }.count
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(BitwardenPalette.textMuted)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 3)
    }

    private func filterRow(_ filter: BitwardenFilter, icon: String, count: Int) -> some View {
        VaultFilterRow(
            name: filter.title, symbol: icon, count: count, selected: service.activeFilter == filter,
            highlight: BitwardenPalette.rowSelected
        ) { service.setFilter(filter) }
    }

    private var itemListColumn: some View {
        Group {
            if service.filteredItems.isEmpty {
                VaultEmptyState(symbol: "magnifyingglass", title: "No matching items")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(service.filteredItems) { item in
                                BitwardenListRow(
                                    item: item,
                                    isSelected: service.selectedItem?.id == item.id)
                                .id(item.id)
                                .onTapGesture {
                                    service.selectItem(item)
                                }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: service.selectedItem?.id) { _, id in
                        if let id {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var inspectorColumn: some View {
        if let item = service.selectedItem {
            BitwardenInspectorView(item: item, service: service)
        } else {
            VaultEmptyState(symbol: "shield.lefthalf.filled", title: "Select an item to view details")
        }
    }
}

private struct BitwardenListRow: View {
    let item: BitwardenItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? BitwardenPalette.accentSoft : BitwardenPalette.surfaceElevated)
                    .frame(width: 28, height: 28)
                Image(systemName: item.type.symbolName)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isSelected ? BitwardenPalette.accentMutedText : BitwardenPalette.textSecondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                    if item.hasPasskey {
                        Image(systemName: "person.badge.key").accessibilityLabel("Has a passkey")
                            .help("Passkey stored in Bitwarden. Use Bitwarden to sign in.")
                    }
                    if item.favorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(BitwardenPalette.warning)
                    }
                    if item.reprompt {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 9))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                    }
                }
                Text(item.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.totpConfig != nil {
                Image(systemName: "clock.badge.checkmark")
                    .font(.system(size: 10.5))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? BitwardenPalette.rowSelected : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Inspector View

private struct BitwardenInspectorView: View {
    let item: BitwardenItem
    @Bindable var service: BitwardenService

    var body: some View {
        let revealed = service.isRevealed(item)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                inspectorHeader(revealed: revealed)

                if item.reprompt && !revealed {
                    repromptBanner
                }

                if item.hasPasskey {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.key")
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                        Text(String(localized: "Passkey stored in Bitwarden. Use Bitwarden to sign in."))
                            .font(.system(size: 11))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(BitwardenPalette.accentSoft)
                    )
                }

                switch item.type {
                case .login:
                    loginFields(revealed: revealed)
                case .secureNote:
                    EmptyView()
                case .card:
                    cardFields(revealed: revealed)
                case .identity:
                    identityFields(revealed: revealed)
                }

                if let config = item.totpConfig {
                    BitwardenTotpCard(
                        config: config,
                        onCopy: { service.copyTotpCode(for: item) })
                }

                if !item.fields.isEmpty {
                    customFieldsSection(revealed: revealed)
                }

                if !item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    notesSection
                }

                inspectorFooterActions
            }
            .padding(16)
        }
    }

    private func inspectorHeader(revealed: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(BitwardenPalette.accentSoft)
                    .frame(width: 36, height: 36)
                Image(systemName: item.type.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 15, weight: .semibold))
                    if item.organizationId != nil {
                        Text(String(localized: "Org"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(BitwardenPalette.accentSoft))
                    }
                }
                Text(item.folderName ?? item.type.displayName)
                    .font(.system(size: 11))
                    .foregroundStyle(BitwardenPalette.textSecondary)
            }
            Spacer(minLength: 0)

            Button {
                service.toggleRevealSecrets(for: item)
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .help(String(localized: "Reveal or Hide Secrets (⌘⇧R)"))

            Button {
                Task { _ = await service.toggleFavorite(for: item) }
            } label: {
                Image(systemName: item.favorite ? "star.fill" : "star")
                    .foregroundStyle(item.favorite ? BitwardenPalette.warning : BitwardenPalette.textSecondary)
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .disabled(!service.canWrite || item.isInTrash)
            .help(String(localized: "Toggle Favorite"))
        }
    }

    private var repromptBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(BitwardenPalette.accentMutedText)
            Text(String(localized: "Master password reprompt enabled for this item."))
                .font(.system(size: 11))
                .foregroundStyle(BitwardenPalette.textSecondary)
            Spacer(minLength: 0)
            Button(String(localized: "Verify")) {
                service.toggleRevealSecrets(for: item)
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(BitwardenPalette.accentSoft)
        )
    }

    @ViewBuilder
    private func loginFields(revealed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !item.username.isEmpty {
                    fieldCard(
                    label: String(localized: "Username"),
                    value: item.username,
                    shortcutHint: "⌘B",
                    onCopy: { service.copyUsername(for: item) })
            }
            if !item.password.isEmpty {
                fieldCard(
                    label: String(localized: "Password"),
                    value: revealed ? item.password : String(repeating: "•", count: min(16, max(8, item.password.count))),
                    isMonospaced: true,
                    shortcutHint: "⌘C",
                    onCopy: { service.copyPassword(for: item) })
            }
            ForEach(Array(item.uris.enumerated()), id: \.offset) { idx, uriItem in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(idx == 0 ? String(localized: "Website") : String(localized: "URI \(idx + 1)"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(BitwardenPalette.textMuted)
                        Text(uriItem.uri)
                            .font(.system(size: 12))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button(String(localized: "Open")) {
                        let raw = uriItem.uri.trimmingCharacters(in: .whitespacesAndNewlines)
                        let normalized = raw.contains("://") ? raw : "https://\(raw)"
                        if let url = URL(string: normalized),
                           let scheme = url.scheme?.lowercased(),
                           scheme == "http" || scheme == "https"
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                    Button(String(localized: "Copy")) {
                        service.copyPlainValue(uriItem.uri, label: String(localized: "URL"))
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(BitwardenPalette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
            }
        }
    }

    @ViewBuilder
    private func cardFields(revealed: Bool) -> some View {
        if let card = item.card {
            VStack(alignment: .leading, spacing: 8) {
                if !card.cardholderName.isEmpty {
                    fieldCard(label: String(localized: "Cardholder"), value: card.cardholderName) {
                        service.copyPlainValue(card.cardholderName, label: String(localized: "Cardholder"))
                    }
                }
                if !card.number.isEmpty {
                    let masked = card.number.count > 4
                        ? "•••• •••• •••• \(card.number.suffix(4))"
                        : "••••"
                    fieldCard(
                        label: card.brand.isEmpty ? String(localized: "Card Number") : "\(card.brand) Number",
                        value: revealed ? card.number : masked,
                        isMonospaced: true) {
                        service.copyCardNumber(for: item)
                    }
                }
                if !card.expMonth.isEmpty || !card.expYear.isEmpty {
                    let exp = "\(card.expMonth)/\(card.expYear)"
                    fieldCard(label: String(localized: "Expiration"), value: exp) {
                        service.copyPlainValue(exp, label: String(localized: "Expiration"))
                    }
                }
                if !card.code.isEmpty {
                    fieldCard(
                        label: String(localized: "Security Code (CVV)"),
                        value: revealed ? card.code : "•••",
                        isMonospaced: true) {
                        service.copyCardCode(for: item)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func identityFields(revealed: Bool) -> some View {
        if let identity = item.identity {
            let publicPairs: [(String, String)] = [
                (String(localized: "Full Name"), identity.fullName),
                (String(localized: "Username"), identity.username),
                (String(localized: "Company"), identity.company),
                (String(localized: "Email"), identity.email),
                (String(localized: "Phone"), identity.phone),
                (String(localized: "Address"), [
                    identity.address1, identity.address2, identity.city,
                    identity.state, identity.postalCode, identity.country
                ].filter { !$0.isEmpty }.joined(separator: ", "))
            ].filter { !$0.1.isEmpty }
            let sensitivePairs: [(String, String)] = [
                (String(localized: "SSN"), identity.ssn),
                (String(localized: "Passport Number"), identity.passportNumber),
                (String(localized: "License Number"), identity.licenseNumber)
            ].filter { !$0.1.isEmpty }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(publicPairs.enumerated()), id: \.offset) { _, pair in
                    fieldCard(label: pair.0, value: pair.1) {
                        service.copyPlainValue(pair.1, label: pair.0)
                    }
                }
                ForEach(Array(sensitivePairs.enumerated()), id: \.offset) { _, pair in
                    fieldCard(
                        label: pair.0,
                        value: revealed ? pair.1 : "••••••••",
                        isMonospaced: true) {
                        service.copySensitiveIdentityValue(pair.1, label: pair.0, item: item)
                    }
                }
            }
        }
    }

    private func customFieldsSection(revealed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Custom Fields"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(BitwardenPalette.textSecondary)
            ForEach(Array(item.fields.enumerated()), id: \.offset) { index, field in
                let display = (field.isProtected && !revealed)
                    ? "••••••••"
                    : field.value
                fieldCard(
                    label: field.name.isEmpty ? String(localized: "Field") : field.name,
                    value: display,
                    isMonospaced: field.isProtected) {
                    service.copyCustomField(item: item, index: index)
                }
            }
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(localized: "Notes"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                Spacer(minLength: 0)
                Button(String(localized: "Copy")) {
                    service.copyPlainValue(item.notes, label: String(localized: "Notes"))
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            }
            Text(item.notes)
                .font(.system(size: 12))
                .foregroundStyle(BitwardenPalette.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(BitwardenPalette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        }
    }

    private var inspectorFooterActions: some View {
        HStack(spacing: 8) {
            if item.isInTrash {
                Button(String(localized: "Restore")) {
                    Task { _ = await service.restoreItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                .disabled(service.isSaving)

                Button(String(localized: "Delete Permanently")) {
                    Task { _ = await service.deleteItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .danger))
                .disabled(service.isSaving)
            } else {
                Button {
                    service.openEditor(for: item)
                } label: {
                    Label(String(localized: "Edit (⌘E)"), systemImage: "pencil")
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))

                Spacer(minLength: 0)

                Button(String(localized: "Move to Trash")) {
                    Task { _ = await service.deleteItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .danger))
                .disabled(service.isSaving)
            }
        }
        .disabled(!service.canWrite)
        .padding(.top, 4)
    }

    private func fieldCard(
        label: String,
        value: String,
        isMonospaced: Bool = false,
        shortcutHint: String? = nil,
        onCopy: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(BitwardenPalette.textMuted)
                Text(value)
                    .font(.system(size: 12.5, design: isMonospaced ? .monospaced : .default))
                    .textSelection(.enabled)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let shortcutHint {
                Text(shortcutHint)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(BitwardenPalette.textMuted)
            }
            Button(String(localized: "Copy"), action: onCopy)
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
    }
}

private struct BitwardenTotpCard: View {
    let config: KdbxTotpParser.Config
    let onCopy: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let token = KdbxTotpParser.tokenInfo(for: config, at: context.date)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Authenticator Code (TOTP)"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textMuted)
                    Text(formattedCode(token.currentCode))
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(BitwardenPalette.accentMutedText)
                }
                Spacer(minLength: 0)
                Text("\(token.timeRemaining)s")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        token.timeRemaining <= 5 ? BitwardenPalette.danger : BitwardenPalette.textSecondary)
                Text("⌘T")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(BitwardenPalette.textMuted)
                Button(String(localized: "Copy"), action: onCopy)
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(BitwardenPalette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BitwardenPalette.accent.opacity(0.3), lineWidth: 1))
        }
    }

    private func formattedCode(_ raw: String) -> String {
        guard raw.count == 6 else { return raw }
        return "\(raw.prefix(3)) \(raw.suffix(3))"
    }
}

// MARK: - Resumed Quick View & Helpers

private struct BitwardenResumedCard: View {
    let item: BitwardenItem
    @Bindable var service: BitwardenService
    let onShowAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: item.type.symbolName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 15, weight: .semibold))
                    Text(item.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
                Spacer(minLength: 0)
                Button(String(localized: "All Items"), action: onShowAll)
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            }

            HStack(spacing: 8) {
                if !item.username.isEmpty || !(item.identity?.email.isEmpty ?? true) {
                    Button(String(localized: "Copy Username (⌘B)")) {
                        service.copyUsername(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if !item.password.isEmpty {
                    Button(String(localized: "Copy Password (⌘C)")) {
                        service.copyPassword(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.totpConfig != nil {
                    Button(String(localized: "Copy 2FA (⌘T)")) {
                        service.copyTotpCode(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.type == .card, let number = item.card?.number, !number.isEmpty {
                    Button(String(localized: "Copy Card Number")) {
                        service.copyCardNumber(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if item.type == .card, let code = item.card?.code, !code.isEmpty {
                    Button(String(localized: "Copy CVV")) {
                        service.copyCardCode(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.type == .secureNote, !item.notes.isEmpty {
                    Button(String(localized: "Copy Notes")) {
                        service.copyPlainValue(item.notes, label: String(localized: "Notes"))
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if !item.uris.isEmpty {
                    Button(String(localized: "Open URL (⌘U)")) {
                        service.openPrimaryURL(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                }
            }
        }
        .padding(18)
        .frame(maxWidth: 520)
        .background(RoundedRectangle(cornerRadius: 12).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BitwardenNewFolderView: View {
    @Bindable var service: BitwardenService
    @Environment(PaletteState.self) private var palette
    @State private var folderName: String = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(service.renamingFolder == nil ? String(localized: "New Bitwarden Folder") : String(localized: "Rename Folder"))
                .font(.system(size: 15, weight: .semibold))
            TextField(String(localized: "Folder name"), text: $folderName)
                .textFieldStyle(.plain)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))
                .focused($nameFocused)
                .onSubmit { save() }

            HStack {
                Button(String(localized: "Cancel")) { service.cancelForm() }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                Spacer(minLength: 0)
                Button(service.renamingFolder == nil ? String(localized: "Create Folder") : String(localized: "Rename")) {
                    save()
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !service.canWrite)
            }
        }
        .padding(18)
        .frame(maxWidth: 400)
        .background(RoundedRectangle(cornerRadius: 12).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            folderName = service.renamingFolder?.name ?? ""
            nameFocused = true
        }
        .onChange(of: nameFocused) { _, focused in
            palette.noteEditingField(focused)
        }
        .onDisappear {
            palette.noteEditingField(false)
        }
    }

    private func save() {
        Task { _ = await service.createFolder(name: folderName) }
    }
}

private struct BitwardenRepromptOverlay: View {
    @Bindable var service: BitwardenService
    @Environment(PaletteState.self) private var palette
    @State private var masterPasswordInput: String = ""
    @State private var failedAttempt: Bool = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.60).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(BitwardenPalette.accentMutedText)
                    Text(String(localized: "Master Password Reprompt"))
                        .font(.system(size: 14, weight: .semibold))
                }
                if let pending = service.pendingReprompt {
                    Text(String(localized: "Re-enter your master password to access \"\(pending.itemName)\"."))
                        .font(.system(size: 12))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
                RevealableSecureField(
                    title: String(localized: "Master Password"),
                    text: $masterPasswordInput,
                    prompt: Text(String(localized: "Master Password")))
                .focused($focused)
                .onSubmit { verify() }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))

                if failedAttempt {
                    Text(String(localized: "Incorrect master password."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(BitwardenPalette.danger)
                }

                HStack {
                    Button(String(localized: "Cancel")) { service.cancelReprompt() }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    Spacer(minLength: 0)
                    Button(String(localized: "Verify")) { verify() }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                        .disabled(masterPasswordInput.isEmpty)
                }
            }
            .padding(18)
            .frame(maxWidth: 380)
            .background(RoundedRectangle(cornerRadius: 12).fill(BitwardenPalette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))
        }
        .onAppear { focused = true }
        .onChange(of: focused) { _, isFocused in
            palette.noteEditingField(isFocused)
        }
        .onDisappear {
            palette.noteEditingField(false)
        }
    }

    private func verify() {
        let ok = service.submitReprompt(masterPassword: masterPasswordInput)
        if ok {
            masterPasswordInput = ""
            failedAttempt = false
        } else {
            failedAttempt = true
        }
    }
}
