import AppKit
import SwiftUI

struct KeeSZSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var databasePath: String = ""
    @State private var keyfilePath: String = ""
    @State private var passwordInput: String = ""
    @State private var statusMessage: String?
    @State private var showCreateVaultPanel: Bool = false
    @State private var showChangePasswordPanel: Bool = false
    @State private var newVaultName: String = "Passwords"
    @State private var newVaultPassword: String = ""
    @State private var newVaultConfirm: String = ""
    @State private var newVaultCipher: KdbxVault.Cipher = .aes256
    @State private var newVaultKdf: KeeSZService.KdfPreset = .argon2idStandard
    @State private var updatedMasterPassword: String = ""
    @State private var updatedMasterConfirm: String = ""
    @State private var securityMessage: String?
    @FocusState private var passwordFocused: Bool
    @AppStorage("keesz.windowResumption") private var windowResumptionEnabled: Bool = true

    private var service: KeeSZService { core.keeSZService }

    private var vaultStatusBadge: (title: String, style: DashboardStatusBadge.Style) {
        if !service.isConfigured {
            return ("Needs Setup", .neutral)
        }
        if let err = service.errorMessage, !err.isEmpty {
            return ("Error", .amberSoft)
        }
        if service.isUnlocked {
            return ("Unlocked · \(service.activeEntries.count) items", .greenSoft)
        }
        if service.requiresTouchIDUnlock {
            return ("Locked (Touch ID)", .amberSoft)
        }
        return ("Locked", .neutral)
    }

    var body: some View {
        DashboardSettingsPage(tab: .keesz) {
            DashboardPageHeader(
                "KeeSZ Vault",
                subtitle: "Native offline .kdbx password manager with Touch ID and Keychain storage."
            )

            DashboardSettingsCard(anchor: .keeszDatabase) {
                vaultHeroBanner

                DashboardDivider()

                SettingsRow(
                    title: "Database (.kdbx / .kdb)",
                    subtitle: databasePath.isEmpty ? "No database chosen" : databasePath
                ) {
                    HStack(spacing: 8) {
                        Button("Browse…") {
                            browseForDatabase()
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button(showCreateVaultPanel ? "Hide" : "Create New…") {
                            showCreateVaultPanel.toggle()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }

                if showCreateVaultPanel {
                    DashboardDivider()
                    inlineCreateDatabaseSection
                }

                DashboardDivider()

                SettingsRow(
                    title: "Keyfile (optional)",
                    subtitle: keyfilePath.isEmpty ? "None" : keyfilePath
                ) {
                    HStack(spacing: 8) {
                        Button("Browse…") {
                            browseForKeyfile()
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button("Generate…") {
                            generateKeyfile()
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        if !keyfilePath.isEmpty {
                            Button("Clear") {
                                keyfilePath = ""
                                service.keyfilePath = ""
                            }
                            .buttonStyle(.brandTertiaryLink)
                            .foregroundStyle(DashboardPalette.errorText)
                        }
                    }
                }

                DashboardDivider()

                vaultPasswordBlock

                DashboardDivider()

                DashboardLabeledRow {
                    Text("Unlock with Touch ID")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        service.isTouchIDAvailable
                            ? "Authenticate once per session with Touch ID instead of typing your password."
                            : "Touch ID is unavailable on this Mac; stored Keychain password unlocks automatically."
                    )
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { service.touchIDEnabled },
                            set: { service.touchIDEnabled = $0 }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .disabled(!service.isTouchIDAvailable)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.keeszDatabase, "Window resumption")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Reopening szcast (⌥Space) immediately restores your open entry.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $windowResumptionEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            DashboardSettingsCard(title: "Vault Security & Encryption") {
                securityAndEncryptionBlock
            }

            FeatureCommandsCard(owner: .keesz, anchor: .keeszCommands)

            DashboardSettingsCard(anchor: .keeszVault) {
                shortcutRow(
                    title: "Autofill Login",
                    subtitle: "Fills the focused form with the selected login.",
                    symbol: "rectangle.and.pencil.and.ellipsis",
                    shortcut: "⌘F"
                )
                DashboardDivider()
                shortcutRow(
                    title: "Copy Password",
                    subtitle: "Copies secret with concealment markers and dismisses launcher.",
                    symbol: "key.fill",
                    shortcut: "⌘C"
                )
                DashboardDivider()
                shortcutRow(
                    title: "Copy TOTP",
                    subtitle: "Computes and copies 2FA digits and dismisses launcher.",
                    symbol: "clock.badge.checkmark",
                    shortcut: "⌘T"
                )
                DashboardDivider()
                shortcutRow(
                    title: "Copy Username",
                    subtitle: "Copies account username or email.",
                    symbol: "person.fill",
                    shortcut: "⌘B"
                )
                DashboardDivider()
                shortcutRow(
                    title: "Open URL",
                    subtitle: "Opens website in your default browser.",
                    symbol: "safari",
                    shortcut: "⌘U"
                )
                DashboardDivider()
                shortcutRow(
                    title: "New / Edit Entry",
                    subtitle: "Creates or edits entries natively inside your .kdbx database.",
                    symbol: "square.and.pencil",
                    shortcut: "⌘N / ⌘E"
                )
                DashboardDivider()
                shortcutRow(
                    title: "Lock Vault",
                    subtitle: "Clears decrypted database from memory immediately.",
                    symbol: "lock.fill",
                    shortcut: "⌘L"
                )
            }
        }
        .onAppear {
            databasePath = service.databasePath
            keyfilePath = service.keyfilePath
        }
    }

    private var vaultHeroBanner: some View {
        let badge = vaultStatusBadge
        return HStack(spacing: 12) {
            VaultEmblem(size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text("KeeSZ")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Native Swift .kdbx password manager with Touch ID and encrypted Keychain storage.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            DashboardStatusBadge(text: badge.title, style: badge.style)
        }
        .padding(12)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.subcardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DashboardPalette.subcardCornerRadius, style: .continuous)
                .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
        )
    }

    private var inlineCreateDatabaseSection: some View {
        let canCreate = !newVaultPassword.isEmpty && newVaultPassword == newVaultConfirm && !service.isSaving
        return VStack(alignment: .leading, spacing: 10) {
            Text("Create New KDBX 4 Database")
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            HStack(spacing: 8) {
                TextField("Vault name (e.g. Passwords)", text: $newVaultName)
                    .dashboardTextInput(isFocused: false, compact: true)
                Picker("", selection: $newVaultCipher) {
                    ForEach(KdbxVault.Cipher.allCases, id: \.self) { cipher in
                        Text(cipher.displayName).tag(cipher)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
                Picker("", selection: $newVaultKdf) {
                    ForEach(KeeSZService.KdfPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 185)
            }

            HStack(spacing: 8) {
                SecureField("Master password…", text: $newVaultPassword)
                    .dashboardTextInput(isFocused: false, compact: true)
                SecureField("Confirm password…", text: $newVaultConfirm)
                    .dashboardTextInput(isFocused: false, compact: true)
                Button("Generate") {
                    let generated = KdbxPasswordGenerator.generate(config: .init(mode: .random, length: 22))
                    newVaultPassword = generated
                    newVaultConfirm = generated
                    service.copyToPasteboard(generated, conceal: true)
                    statusMessage = "Generated password copied to clipboard."
                }
                .buttonStyle(.brandSecondary(compact: true))
            }

            HStack {
                if !newVaultConfirm.isEmpty && newVaultPassword != newVaultConfirm {
                    Text("Passwords do not match.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.errorText)
                }
                Spacer()
                Button("Choose Save Location & Create…") {
                    let base = newVaultName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let defaultName = base.isEmpty ? "Passwords.kdbx" : "\(base).kdbx"
                    guard let destURL = KeeSZPanels.saveNewDatabase(defaultName: defaultName) else {
                        return
                    }
                    let pwd = newVaultPassword
                    let name = newVaultName
                    let cipher = newVaultCipher
                    let kdf = newVaultKdf
                    let kfURL = keyfilePath.isEmpty ? nil : URL(fileURLWithPath: keyfilePath)
                    Task { @MainActor in
                        let ok = await service.createVault(
                            at: destURL,
                            name: name,
                            password: pwd,
                            cipher: cipher,
                            kdfPreset: kdf,
                            keyfileURL: kfURL,
                            storeInKeychain: true)
                        if ok {
                            databasePath = service.databasePath
                            newVaultPassword = ""
                            newVaultConfirm = ""
                            showCreateVaultPanel = false
                            statusMessage = "Created and unlocked."
                        }
                    }
                }
                .buttonStyle(.brandInk(compact: true))
                .disabled(!canCreate)
            }
        }
        .padding(12)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.subcardCornerRadius, style: .continuous))
    }

    private var vaultPasswordBlock: some View {
        let subtitle = statusMessage ?? (service.hasStoredPassword
            ? "Stored securely in Keychain for instant access."
            : (service.hasKeyfile ? "Database unlocked via keyfile." : "Enter your master password to unlock."))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Master password")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(subtitle)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer()

                if service.hasStoredPassword {
                    DashboardStatusBadge(text: String(localized: "Keychain Active"), style: .greenSoft)
                }
            }

            HStack(spacing: 8) {
                SecureField(
                    service.hasStoredPassword
                        ? "Saved in Keychain (enter new to update)…"
                        : "Enter master password…",
                    text: $passwordInput
                )
                .dashboardTextInput(isFocused: passwordFocused, compact: true)
                .focused($passwordFocused)
                .frame(maxWidth: .infinity)

                Button(service.hasStoredPassword ? "Update" : "Save") {
                    service.masterPassword = passwordInput
                    statusMessage = "Saved to Keychain."
                }
                .buttonStyle(.brandInk(compact: true))
                .disabled(passwordInput.isEmpty)

                if service.hasStoredPassword {
                    Button("Clear") {
                        service.masterPassword = nil
                        passwordInput = ""
                        statusMessage = "Removed."
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }

    private var securityAndEncryptionBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardLabeledRow {
                Text("Auto-lock vault after idle")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Locks on short timeouts or Mac sleep; 24 hours keeps unlocked across short sleep.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker(
                    "",
                    selection: Binding(
                        get: { service.autoLockMinutes },
                        set: { service.autoLockMinutes = $0 }
                    )
                ) {
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("60 minutes").tag(60)
                    Text("24 hours (1 day)").tag(1440)
                    Text("Never").tag(0)
                }
                .labelsHidden()
                .frame(width: 170)
            }

            DashboardDivider()

            DashboardLabeledRow {
                Text("Clear clipboard after copying secret")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Clears concealed passwords and 2FA codes if clipboard is unchanged.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker(
                    "",
                    selection: Binding(
                        get: { service.clearClipboardSeconds },
                        set: { service.clearClipboardSeconds = $0 }
                    )
                ) {
                    Text("30 seconds").tag(30)
                    Text("45 seconds").tag(45)
                    Text("60 seconds").tag(60)
                    Text("Off").tag(0)
                }
                .labelsHidden()
                .frame(width: 140)
            }

            if let summary = service.vaultSummary {
                DashboardDivider()

                SettingsRow(
                    title: "\(summary.formatLabel) · \(summary.cipherName)",
                    subtitle: "\(summary.kdfDescription) · \(summary.groupCount) folders · \(summary.recycleBinCount) in bin"
                ) {
                    HStack(spacing: 8) {
                        if summary.canUpgradeToKdbx4 {
                            Button("Upgrade to KDBX 4") {
                                Task { @MainActor in
                                    if await service.upgradeToKdbx4() {
                                        securityMessage = "Upgraded vault to KDBX 4 (Argon2id)."
                                    }
                                }
                            }
                            .buttonStyle(.brandInk(compact: true))
                        }

                        Button(showChangePasswordPanel ? "Hide" : "Change Password…") {
                            showChangePasswordPanel.toggle()
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button("Backup…") {
                            exportBackup()
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button("Lock Now") {
                            service.lockVault()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }

                if let securityMessage {
                    Text(securityMessage)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }

                if showChangePasswordPanel {
                    changeMasterPasswordBlock
                }
            } else if service.isConfigured {
                DashboardDivider()
                HStack(spacing: 8) {
                    Text(
                        """
                        Unlock your vault in the Launcher to manage encryption, upgrade KDBX format, \
                        change the master password, or export backups.
                        """
                    )
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                    Spacer()
                    if let summaryPath = service.databasePath.isEmpty ? nil : service.databasePath,
                       FileManager.default.fileExists(atPath: summaryPath) {
                        Button("Backup…") {
                            exportBackup()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }
            }
        }
    }

    private var changeMasterPasswordBlock: some View {
        let canSave = !updatedMasterPassword.isEmpty && updatedMasterPassword == updatedMasterConfirm && !service.isSaving
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SecureField("New master password…", text: $updatedMasterPassword)
                    .dashboardTextInput(isFocused: false, compact: true)
                SecureField("Confirm new password…", text: $updatedMasterConfirm)
                    .dashboardTextInput(isFocused: false, compact: true)
                Button("Re-encrypt Vault") {
                    let pwd = updatedMasterPassword
                    Task { @MainActor in
                        if await service.changeMasterCredentials(
                            newPassword: pwd,
                            newKeyfilePath: nil,
                            clearKeyfile: false) {
                            updatedMasterPassword = ""
                            updatedMasterConfirm = ""
                            showChangePasswordPanel = false
                            securityMessage = "Master password updated and vault re-encrypted."
                        }
                    }
                }
                .buttonStyle(.brandInk(compact: true))
                .disabled(!canSave)
            }
            if !updatedMasterConfirm.isEmpty && updatedMasterPassword != updatedMasterConfirm {
                Text("New passwords do not match.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.errorText)
            }
        }
        .padding(10)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.subcardCornerRadius, style: .continuous))
    }

    private func shortcutRow(
        title: String,
        subtitle: String,
        symbol: String,
        shortcut: String
    ) -> some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(DashboardPalette.ink)
                .frame(width: 26, height: 26)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )
        } trailing: {
            Text(shortcut)
                .font(.caption.weight(.semibold).monospaced())
                .foregroundStyle(DashboardPalette.ink)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )
        }
    }

    private func browseForDatabase() {
        if let url = KeeSZPanels.chooseDatabase() {
            databasePath = url.path
            service.databasePath = url.path
        }
    }

    private func browseForKeyfile() {
        if let url = KeeSZPanels.chooseKeyfile() {
            keyfilePath = url.path
            service.keyfilePath = url.path
        }
    }

    private func generateKeyfile() {
        guard let url = KeeSZPanels.saveNewKeyfile() else { return }
        do {
            try service.generateKeyfile(at: url, attachToCurrentConfig: true)
            keyfilePath = service.keyfilePath
            statusMessage = "Keyfile created and attached."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func exportBackup() {
        let name = URL(fileURLWithPath: service.databasePath).lastPathComponent
        guard let dest = KeeSZPanels.saveNewDatabase(
            defaultName: name.isEmpty ? "KeeSZ-Backup.kdbx" : name) else {
            return
        }
        do {
            try service.exportBackupCopy(to: dest)
            securityMessage = "Backup exported to \(dest.lastPathComponent)."
        } catch {
            securityMessage = error.localizedDescription
        }
    }
}
