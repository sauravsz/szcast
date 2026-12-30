import SwiftUI

struct BitwardenSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    private var service: BitwardenService { core.bitwardenService }

    var body: some View {
        @Bindable var service = service
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .bitwarden) {
            DashboardSettingsCard {
                DashboardAnchorHeader(anchor: .bitwardenVault) {
                    HStack(spacing: 8) {
                        statusBadge
                        Toggle("", isOn: $settings.bitwardenEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(DashboardPalette.switchTint)
                            .controlSize(.small)
                            .accessibilityLabel(String(localized: "Bitwarden Vault"))
                    }
                }
                Text(
                    String(
                        localized: "Unlock Bitwarden or Vaultwarden in the palette with Touch ID, offline caching, and 2FA."
                    )
                )
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DashboardSettingsCard(anchor: .bitwardenAccount) {
                if service.isUnlocked {
                    connectedAccountContent
                } else {
                    BitwardenSignInView(service: service, core: core, presentation: .settings)
                    if service.hasCachedOfflineVault || service.hasStoredPassword || service.hasStoredAPIKey {
                        DashboardDivider()
                        HStack {
                            if let lastSync = service.lastSyncDate {
                                let formatted = lastSync.formatted(date: .abbreviated, time: .shortened)
                                Text(String(localized: "Last synced: \(formatted)"))
                                    .dashboardFont(size: 11)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            Spacer(minLength: 0)
                            Button(String(localized: "Sign Out & Clear Cache")) {
                                service.signOut()
                            }
                            .buttonStyle(DashboardActionButtonStyle(kind: .destructive, compact: true))
                        }
                    }
                }
            }

            DashboardSettingsCard(title: "Security & Behavior") {
                DashboardToggleRow(
                    isOn: $service.touchIDEnabled,
                    subtitle: String(localized: "Store an encrypted unlock credential locally so Touch ID unlocks your vault.")) {
                    Text(String(localized: "Unlock with Touch ID"))
                }

                DashboardDivider()

                DashboardToggleRow(
                    isOn: $service.resumeOnReopen,
                    subtitle: String(localized: "Reopen directly onto your last selected Bitwarden item while unlocked.")) {
                    Text(String(localized: "Resume Last Item on Reopen"))
                }

                DashboardDivider()

                LabeledContent(String(localized: "Auto-Lock Timeout")) {
                    Picker("", selection: $service.autoLockMinutes) {
                        Text(String(localized: "5 minutes")).tag(5)
                        Text(String(localized: "10 minutes")).tag(10)
                        Text(String(localized: "30 minutes")).tag(30)
                        Text(String(localized: "1 hour")).tag(60)
                        Text(String(localized: "24 hours (1 day)")).tag(1440)
                        Text(String(localized: "Never")).tag(0)
                    }
                    .labelsHidden()
                    .frame(minWidth: 170, maxWidth: 240)
                }

                DashboardDivider()

                LabeledContent(String(localized: "Clear Copied Secrets After")) {
                    Picker("", selection: $service.clearClipboardSeconds) {
                        Text(String(localized: "15 seconds")).tag(15)
                        Text(String(localized: "30 seconds")).tag(30)
                        Text(String(localized: "1 minute")).tag(60)
                        Text(String(localized: "Never")).tag(0)
                    }
                    .labelsHidden()
                    .frame(minWidth: 150, maxWidth: 220)
                }
            }

            FeatureCommandsCard(owner: .bitwarden, anchor: .bitwardenCommands)

            DashboardSettingsCard(title: "Keyboard Shortcuts") {
                shortcutRow(String(localized: "Autofill Login"), keys: "⌘ F")
                Text("In Autofill Login, select a matching login and press Return to fill it.")
                    .foregroundStyle(DashboardPalette.muted)
                Text("Focus the form, select the login in Bitwarden, then press ⌘F.")
                    .foregroundStyle(DashboardPalette.muted)
                shortcutRow(String(localized: "Copy Username"), keys: "⌘ B")
                DashboardDivider()
                shortcutRow(String(localized: "Copy Password"), keys: "⌘ C")
                DashboardDivider()
                shortcutRow(String(localized: "Copy 2FA Code (TOTP)"), keys: "⌘ T")
                DashboardDivider()
                shortcutRow(String(localized: "Open Website URL"), keys: "⌘ U")
                DashboardDivider()
                shortcutRow(String(localized: "New Vault Item"), keys: "⌘ N")
                DashboardDivider()
                shortcutRow(String(localized: "Edit Selected Item"), keys: "⌘ E")
                DashboardDivider()
                shortcutRow(String(localized: "Sync Vault"), keys: "⌘ R")
                DashboardDivider()
                shortcutRow(String(localized: "Lock Vault"), keys: "⌘ L")
            }
        }
        .onAppear {
            service.refreshCredentialPresence()
        }
    }

    private var connectedAccountContent: some View {
        let email = service.email.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Signed in as \(email)"))
                    .dashboardFont(size: 13, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text(service.activeServerLabel)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }

            if let lastSync = service.lastSyncDate {
                Text(String(localized: "Last synced: \(lastSync.formatted(date: .abbreviated, time: .shortened))"))
                    .dashboardFont(size: 11)
                    .foregroundStyle(DashboardPalette.muted)
            }

            DashboardDivider()

            HStack(spacing: 10) {
                Button(String(localized: "Open Bitwarden")) {
                    core.paletteCoordinator.showPalette(mode: .bitwarden)
                }
                .buttonStyle(DashboardActionButtonStyle(kind: .primary, compact: true))

                Button(String(localized: "Sync Now")) {
                    Task { _ = await service.syncNow() }
                }
                .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))
                .disabled(service.isSyncing)

                Button(String(localized: "Lock Vault")) {
                    service.lockVault()
                }
                .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))

                Spacer(minLength: 0)

                Button(String(localized: "Sign Out & Clear Cache")) {
                    service.signOut()
                }
                .buttonStyle(DashboardActionButtonStyle(kind: .destructive, compact: true))
            }
        }
    }

    private var statusBadge: some View {
        let state: (String, DashboardStatusBadge.Style) = {
            if !settings.bitwardenEnabled {
                return (String(localized: "Disabled"), .neutral)
            }
            if service.isUnlocked {
                return (String(localized: "Unlocked"), .greenSoft)
            }
            if service.hasCachedOfflineVault {
                return (String(localized: "Cached Offline"), .greenSoft)
            }
            if service.hasAccountConfigured {
                return (String(localized: "Not signed in"), .amberSoft)
            }
            return (String(localized: "Not Configured"), .neutral)
        }()
        return DashboardStatusBadge(text: state.0, style: state.1)
    }

    private func shortcutRow(_ title: String, keys: String) -> some View {
        HStack {
            Text(title)
                .dashboardFont(size: 13)
                .foregroundStyle(DashboardPalette.ink)
            Spacer(minLength: 0)
            Text(keys)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(DashboardPalette.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(DashboardPalette.hairlineSoft)
                )
        }
    }
}
