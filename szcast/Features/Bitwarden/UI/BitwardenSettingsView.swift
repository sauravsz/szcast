import SwiftUI

struct BitwardenSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    @State private var apiClientID: String = ""
    @State private var apiClientSecret: String = ""
    @State private var connectionStatusText: String?
    @State private var connectionSucceeded: Bool = false
    @State private var isTestingConnection: Bool = false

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
                LabeledContent(String(localized: "Server")) {
                    Picker("", selection: $service.serverPreset) {
                        ForEach(BitwardenServerPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }

                if service.serverPreset == .custom {
                    DashboardDivider()
                    LabeledContent(String(localized: "Vaultwarden / Server URL")) {
                        TextField("https://vaultwarden.example.com", text: $service.customServerURL)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                }

                DashboardDivider()

                LabeledContent(String(localized: "Authentication")) {
                    Picker("", selection: $service.authMethod) {
                        ForEach(BitwardenAuthMethod.allCases) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }

                DashboardDivider()

                LabeledContent(String(localized: "Account Email")) {
                    TextField("you@example.com", text: $service.email)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }

                if service.authMethod == .apiKey {
                    DashboardDivider()
                    LabeledContent(String(localized: "API Client ID")) {
                        TextField("user.xxxxxxxx-...", text: $apiClientID)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 240)
                    }
                    DashboardDivider()
                    LabeledContent(String(localized: "API Client Secret")) {
                        RevealableSecureField(
                            title: String(localized: "API Client Secret"),
                            text: $apiClientSecret,
                            prompt: Text("client_secret"))
                        .frame(width: 240)
                    }
                    HStack {
                        Spacer(minLength: 0)
                        Button(String(localized: "Save API Key")) {
                            do {
                                try service.saveAPIKeyCredentials(
                                    clientID: apiClientID, clientSecret: apiClientSecret)
                                connectionSucceeded = true
                                connectionStatusText = String(localized: "API key saved in sealed vault.")
                            } catch {
                                connectionSucceeded = false
                                connectionStatusText = error.localizedDescription
                            }
                        }
                        .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))
                        .disabled(apiClientID.isEmpty || apiClientSecret.isEmpty)
                    }
                }

                DashboardDivider()

                HStack(spacing: 10) {
                    Button {
                        testServerConnection()
                    } label: {
                        if isTestingConnection {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(String(localized: "Test Server"))
                        }
                    }
                    .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))
                    .disabled(isTestingConnection || service.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if service.isUnlocked {
                        Button(String(localized: "Sync Now")) {
                            Task { _ = await service.syncNow() }
                        }
                        .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))
                        .disabled(service.isSyncing)

                        Button(String(localized: "Lock Vault")) {
                            service.lockVault()
                        }
                        .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))
                    }

                    Spacer(minLength: 0)

                    if service.hasCachedOfflineVault || service.hasStoredPassword || service.hasStoredAPIKey {
                        Button(String(localized: "Sign Out & Clear Cache")) {
                            service.signOut()
                            apiClientID = ""
                            apiClientSecret = ""
                            connectionStatusText = nil
                        }
                        .buttonStyle(DashboardActionButtonStyle(kind: .destructive, compact: true))
                    }
                }

                if let status = connectionStatusText {
                    Text(status)
                        .dashboardFont(size: 11.5)
                        .foregroundStyle(connectionSucceeded ? Color.green : Color.red)
                }

                if let lastSync = service.lastSyncDate {
                    Text(String(localized: "Last synced: \(lastSync.formatted(date: .abbreviated, time: .shortened))"))
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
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
                    .frame(width: 170)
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
                    .frame(width: 150)
                }
            }

            FeatureCommandsCard(owner: .bitwarden, anchor: .bitwardenCommands)

            DashboardSettingsCard(title: "Keyboard Shortcuts") {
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
            let creds = service.loadSavedAPIKeyCredentials()
            apiClientID = creds.clientID
            apiClientSecret = creds.clientSecret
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
                return (String(localized: "Configured"), .amberSoft)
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

    private func testServerConnection() {
        isTestingConnection = true
        connectionStatusText = nil
        Task {
            let result = await service.testConnection()
            isTestingConnection = false
            switch result {
            case .success(let kdf):
                connectionSucceeded = true
                connectionStatusText = String(localized: "Reachable · \(kdf.displayName)")
            case .failure(let error):
                connectionSucceeded = false
                connectionStatusText = error.localizedDescription
            }
        }
    }
}
