import AppKit
import SwiftUI

struct KeePassXCSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var databasePath: String = ""
    @State private var keyfilePath: String = ""
    @State private var customCliPath: String = ""
    @State private var passwordInput: String = ""
    @State private var statusMessage: String?
    @FocusState private var passwordFocused: Bool
    @FocusState private var cliFocused: Bool
    @AppStorage("keepassxc.windowResumption") private var windowResumptionEnabled: Bool = true

    private var service: KeePassXCService { core.keepassXCService }

    private var vaultStatusBadge: (title: String, style: DashboardStatusBadge.Style) {
        if !service.isConfigured {
            return ("Needs Setup", .neutral)
        }
        if let err = service.errorMessage, !err.isEmpty {
            return ("Error", .amberSoft)
        }
        if !service.entries.isEmpty {
            return ("Unlocked · \(service.entries.count) items", .greenSoft)
        }
        if service.requiresTouchIDUnlock {
            return ("Locked (Touch ID)", .amberSoft)
        }
        if service.isUnlocked {
            return ("Ready", .greenSoft)
        }
        return ("Locked", .neutral)
    }

    var body: some View {
        DashboardSettingsPage(tab: .keepassxc) {
            DashboardPageHeader(
                "KeeSZ Vault",
                subtitle: "Offline KeePass database search, TOTP retrieval, and Touch ID unlock."
            )

            DashboardSettingsCard(anchor: .keepassxcDatabase) {
                vaultHeroBanner

                DashboardDivider()

                SettingsRow(
                    title: "Database (.kdbx)",
                    subtitle: databasePath.isEmpty ? "No database chosen" : databasePath
                ) {
                    Button("Browse…") {
                        browseForDatabase()
                    }
                    .buttonStyle(.airbnbSecondary(compact: true))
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
                        .buttonStyle(.airbnbSecondary(compact: true))

                        if !keyfilePath.isEmpty {
                            Button("Clear") {
                                keyfilePath = ""
                                service.keyfilePath = ""
                            }
                            .buttonStyle(.airbnbTertiaryLink)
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
                    SettingsRowTitle(.keepassxcDatabase, "Window resumption")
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

            FeatureCommandsCard(owner: .keepassxc, anchor: .keepassxcCommands)

            DashboardSettingsCard(anchor: .keepassxcKeePassXC) {
                shortcutRow(
                    title: "Copy Password",
                    subtitle: "Copies secret to clipboard and dismisses launcher.",
                    symbol: "key.fill",
                    shortcut: "⌘C"
                )
                DashboardDivider()
                shortcutRow(
                    title: "Copy TOTP",
                    subtitle: "Copies 2FA digits and dismisses launcher.",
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
            }

            DashboardSettingsCard(title: "CLI Integration") {
                cliBinaryBlock
            }
        }
        .task {
            databasePath = service.databasePath
            keyfilePath = service.keyfilePath
            customCliPath = service.customCliPath
        }
    }

    private var vaultHeroBanner: some View {
        let badge = vaultStatusBadge
        return HStack(spacing: 14) {
            VaultEmblem(size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text("KeeSZ Password Manager")
                    .dashboardFont(size: 14, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Offline credentials and TOTP retrieval via keepassxc-cli with macOS Keychain storage.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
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
                    service.hasStoredPassword ? "Saved in Keychain (enter new to update)…" : "Enter master password…",
                    text: $passwordInput
                )
                .dashboardTextInput(isFocused: passwordFocused, compact: true)
                .focused($passwordFocused)
                .frame(maxWidth: .infinity)

                Button(service.hasStoredPassword ? "Update" : "Save") {
                    service.masterPassword = passwordInput
                    statusMessage = "Saved to Keychain."
                }
                .buttonStyle(.airbnbInk(compact: true))
                .disabled(passwordInput.isEmpty)

                if service.hasStoredPassword {
                    Button("Clear") {
                        service.masterPassword = nil
                        passwordInput = ""
                        statusMessage = "Removed."
                    }
                    .buttonStyle(.airbnbSecondary(compact: true))
                }
            }
        }
    }

    private var cliBinaryBlock: some View {
        let resolved = service.resolveCliPath()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CLI Binary Path")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(resolved ?? "Not found (brew install keepassxc)")
                        .font(.caption.monospaced())
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                DashboardStatusBadge(
                    text: resolved != nil ? String(localized: "Ready") : String(localized: "Missing"),
                    style: resolved != nil ? .greenSoft : .amberSoft
                )
            }

            HStack(spacing: 8) {
                TextField("/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli", text: $customCliPath)
                    .font(.caption.monospaced())
                    .dashboardTextInput(isFocused: cliFocused, compact: true)
                    .focused($cliFocused)
                    .frame(maxWidth: .infinity)

                Button("Apply") {
                    service.customCliPath = customCliPath
                }
                .buttonStyle(.airbnbInk(compact: true))
            }
        }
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
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.init(filenameExtension: "kdbx")].compactMap { $0 }
        panel.prompt = "Choose Database"

        if panel.runModal() == .OK, let url = panel.url {
            databasePath = url.path
            service.databasePath = url.path
        }
    }

    private func browseForKeyfile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Keyfile"

        if panel.runModal() == .OK, let url = panel.url {
            keyfilePath = url.path
            service.keyfilePath = url.path
        }
    }
}
