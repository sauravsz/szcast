import AppKit
import SwiftUI

struct KeePassXCSettingsView: View {
    @Environment(AppCore.self) private var core
    @State private var databasePath: String = ""
    @State private var keyfilePath: String = ""
    @State private var customCliPath: String = ""
    @State private var passwordInput: String = ""
    @State private var statusMessage: String?
    @AppStorage("keepassxc.windowResumption") private var windowResumptionEnabled: Bool = true

    private var service: KeePassXCService { core.keepassXCService }

    private var vaultStatusBadge: (title: String, fill: Color, ink: Color) {
        if !service.isConfigured {
            return ("Needs Setup", VaultPalette.graphite, VaultPalette.silver)
        }
        if let err = service.errorMessage, !err.isEmpty {
            return ("Error", Color.orange.opacity(0.22), Color.orange)
        }
        if !service.entries.isEmpty {
            return ("Unlocked • \(service.entries.count) items", VaultPalette.amber, VaultPalette.onAmber)
        }
        if service.requiresTouchIDUnlock {
            return ("Locked (Touch ID)", VaultPalette.graphite, VaultPalette.amber)
        }
        if service.isUnlocked {
            return ("Ready", VaultPalette.amber, VaultPalette.onAmber)
        }
        return ("Locked", VaultPalette.graphite, VaultPalette.silver)
    }

    var body: some View {
        Form {
            Section {
                vaultHeroBanner

                SettingsRow(
                    title: "Database (.kdbx)",
                    subtitle: databasePath.isEmpty ? "No database chosen" : databasePath
                ) {
                    Button("Browse…") {
                        browseForDatabase()
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                }

                SettingsRow(
                    title: "Keyfile (optional)",
                    subtitle: keyfilePath.isEmpty ? "None" : keyfilePath
                ) {
                    HStack(spacing: 8) {
                        Button("Browse…") {
                            browseForKeyfile()
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))

                        if !keyfilePath.isEmpty {
                            Button("Clear") {
                                keyfilePath = ""
                                service.keyfilePath = ""
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.red)
                        }
                    }
                }

                vaultPasswordBlock

                Toggle(
                    isOn: Binding(
                        get: { service.touchIDEnabled },
                        set: { service.touchIDEnabled = $0 }
                    )
                ) {
                    Text("Unlock with Touch ID")
                    Text(
                        service.isTouchIDAvailable
                            ? "Authenticate once per session with Touch ID instead of typing your password."
                            : "Touch ID is unavailable on this Mac; stored Keychain password unlocks automatically."
                    )
                }
                .disabled(!service.isTouchIDAvailable)

                Toggle(isOn: $windowResumptionEnabled) {
                    SettingsRowTitle(.keepassxcDatabase, "Window resumption")
                    Text("Reopening szcast (⌥Space) immediately restores your open entry.")
                }
            } header: {
                SettingsSectionHeader(.keepassxcDatabase)
            }

            FeatureCommandsSection(owner: .keepassxc, anchor: .keepassxcCommands)

            Section {
                shortcutRow(
                    title: "Copy Password",
                    subtitle: "Copies secret to clipboard and dismisses launcher.",
                    symbol: "key.fill",
                    tint: VaultPalette.vividBlue,
                    shortcut: "⌘C"
                )
                shortcutRow(
                    title: "Copy TOTP",
                    subtitle: "Copies 2FA digits and dismisses launcher.",
                    symbol: "clock.badge.checkmark",
                    tint: VaultPalette.amber,
                    shortcut: "⌘T"
                )
                shortcutRow(
                    title: "Copy Username",
                    subtitle: "Copies account username or email.",
                    symbol: "person.fill",
                    tint: VaultPalette.silver,
                    shortcut: "⌘B"
                )
                shortcutRow(
                    title: "Open URL",
                    subtitle: "Opens website in your default browser.",
                    symbol: "safari",
                    tint: VaultPalette.vividBlue,
                    shortcut: "⌘U"
                )
            } header: {
                SettingsSectionHeader(.keepassxcKeePassXC)
            }

            Section {
                cliBinaryBlock
            } header: {
                Text("CLI Integration")
            }
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.keepassxc)
        .task {
            databasePath = service.databasePath
            keyfilePath = service.keyfilePath
            customCliPath = service.customCliPath
        }
    }

    private var vaultHeroBanner: some View {
        let badge = vaultStatusBadge
        return HStack(spacing: 14) {
            VaultEmblem(size: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text("KeePassXC Password Manager")
                    .font(.headline.weight(.semibold))
                    .tracking(-0.2)
                    .foregroundStyle(VaultPalette.strongWhite)
                Text("Offline credentials and TOTP retrieval via keepassxc-cli with macOS Keychain storage.")
                    .font(.caption)
                    .foregroundStyle(VaultPalette.silver)
            }

            Spacer(minLength: 10)

            Text(badge.title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(badge.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(badge.fill)
                .clipShape(Capsule())
        }
        .padding(14)
        .background(VaultPalette.charcoal)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(VaultPalette.amber.opacity(0.35), lineWidth: 1)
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
                        .font(.body.weight(.medium))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if service.hasStoredPassword {
                    Text("Keychain Active")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VaultPalette.onAmber)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(VaultPalette.amber)
                        .clipShape(Capsule())
                }
            }

            HStack(spacing: 8) {
                SecureField(
                    service.hasStoredPassword ? "Saved in Keychain (enter new to update)…" : "Enter master password…",
                    text: $passwordInput
                )
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(VaultPalette.charcoal)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(VaultPalette.strongHairline, lineWidth: 1)
                    )

                Button(service.hasStoredPassword ? "Update" : "Save") {
                    service.masterPassword = passwordInput
                    statusMessage = "Saved to Keychain."
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
                .disabled(passwordInput.isEmpty)

                if service.hasStoredPassword {
                    Button("Clear") {
                        service.masterPassword = nil
                        passwordInput = ""
                        statusMessage = "Removed."
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var cliBinaryBlock: some View {
        let resolved = service.resolveCliPath()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CLI Binary Path")
                        .font(.body.weight(.medium))
                    Text(resolved ?? "Not found (brew install keepassxc)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text(resolved != nil ? "Ready" : "Missing")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(resolved != nil ? VaultPalette.onAmber : VaultPalette.silver)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(resolved != nil ? VaultPalette.amber : VaultPalette.graphite)
                    .clipShape(Capsule())
            }

            HStack(spacing: 8) {
                TextField("/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli", text: $customCliPath)
                    .textFieldStyle(.plain)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(VaultPalette.charcoal)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(VaultPalette.strongHairline, lineWidth: 1)
                    )

                Button("Apply") {
                    service.customCliPath = customCliPath
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
            }
        }
        .padding(.vertical, 4)
    }

    private func shortcutRow(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        shortcut: String
    ) -> some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(VaultPalette.graphite)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } trailing: {
            VaultKeyCap(text: shortcut)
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
