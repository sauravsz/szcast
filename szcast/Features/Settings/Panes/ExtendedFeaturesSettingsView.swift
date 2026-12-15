import SwiftUI

struct ExtendedFeaturesSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation
    @Environment(AppCore.self) private var core

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        DashboardSettingsPage(tab: .extendedFeatures) {
            DashboardPageHeader(
                "Extended Features",
                subtitle: "Optional power tools and integrations. Disabled features are dormant and removed from the launcher."
            )

            DashboardAnchorHeader(
                anchor: .extendedFeatures,
                trailingText: "\(enabledCount) of 10 active"
            )
            .overlay(alignment: .leading) {
                SettingsRowTitle(.extendedFeatures, "Extended Features Hub")
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                // 1. Apple Shortcuts
                featureCard(
                    title: "Apple Shortcuts",
                    subtitle: "Run Siri and Shortcuts app automations directly from the launcher.",
                    systemImage: "square.2.layers.3d",
                    isOn: Binding(
                        get: { settings.appleShortcutsEnabled },
                        set: {
                            settings.appleShortcutsEnabled = $0
                            core.appleShortcutCoordinator.refresh()
                        }
                    ),
                    targetTab: .appleShortcuts
                )

                // 2. Calendar & Meetings
                featureCard(
                    title: "Calendar & Meetings",
                    subtitle: "Menu bar countdown, schedule browser, and one-click meeting joining.",
                    systemImage: "calendar",
                    isOn: Binding(
                        get: { settings.calendarEnabled },
                        set: {
                            settings.calendarEnabled = $0
                            core.calendarCoordinator.applyEnabled()
                        }
                    ),
                    targetTab: .calendar
                )

                // 3. Clean Keyboard Mode
                featureCard(
                    title: "Clean Keyboard Mode",
                    subtitle: "Temporarily locks all keyboard inputs so keys can be safely wiped down.",
                    systemImage: "keyboard",
                    isOn: Binding(
                        get: { settings.cleanKeyboardEnabled },
                        set: {
                            settings.cleanKeyboardEnabled = $0
                            core.applyExtendedFeaturesPresence()
                        }
                    ),
                    targetTab: .cleanKeyboard
                )

                // 4. Display Tweaks & Gamma Control
                featureCard(
                    title: "Display Tweaks & Gamma Control",
                    subtitle: "Direct GPU transfer curves, 3-point calibration, and OLED contrast tuning.",
                    systemImage: "sun.max",
                    isOn: Binding(
                        get: { settings.displayTweaksEnabled },
                        set: {
                            settings.displayTweaksEnabled = $0
                            if $0 {
                                DisplayTweaksService.shared.applyGammaSet(
                                    settings.displayTweaksGammaSet,
                                    displayID: settings.displayTweaksDisplayID
                                )
                            } else {
                                DisplayTweaksService.shared.restoreGamma()
                            }
                        }
                    ),
                    targetTab: .displayTweaks
                )

                // 5. DuckDuckGo Email
                featureCard(
                    title: "DuckDuckGo Email",
                    subtitle: "Generate disposable private email forwarding aliases on demand.",
                    systemImage: "envelope.badge.shield.half.filled",
                    isOn: Binding(
                        get: { settings.duckDuckGoEmailEnabled },
                        set: {
                            settings.duckDuckGoEmailEnabled = $0
                            core.applyExtendedFeaturesPresence()
                        }
                    ),
                    targetTab: .duckDuckGoEmail
                )

                // 6. TOTP (2FA)
                featureCard(
                    title: "TOTP (2FA)",
                    subtitle: "Offline TOTP, HOTP & Steam authenticator with encrypted storage and universal import.",
                    systemImage: "key.fill",
                    isOn: Binding(
                        get: { settings.totpEnabled },
                        set: {
                            settings.totpEnabled = $0
                            core.applyExtendedFeaturesPresence()
                        }
                    ),
                    targetTab: .totp
                )

                // 7. KeeSZ
                featureCard(
                    title: "KeeSZ",
                    subtitle: "Offline password database search and autofill.",
                    systemImage: "lock.fill",
                    isOn: Binding(
                        get: { settings.keeszEnabled },
                        set: {
                            settings.keeszEnabled = $0
                            core.applyExtendedFeaturesPresence()
                        }
                    ),
                    targetTab: .keesz
                )

                // 8. Bitwarden
                featureCard(
                    title: "Bitwarden",
                    subtitle: "Bitwarden & self-hosted Vaultwarden access with offline cache & Touch ID.",
                    systemImage: "shield.lefthalf.filled",
                    isOn: Binding(
                        get: { settings.bitwardenEnabled },
                        set: {
                            settings.bitwardenEnabled = $0
                            core.applyExtendedFeaturesPresence()
                        }
                    ),
                    targetTab: .bitwarden
                )

                // 8. System Stats
                featureCard(
                    title: "System Stats",
                    subtitle: "Real-time hardware monitor for CPU, RAM, Disk, Battery & Network.",
                    systemImage: "gauge.with.needle",
                    isOn: Binding(
                        get: { settings.statsEnabled },
                        set: {
                            settings.statsEnabled = $0
                            if $0 {
                                StatsMonitor.shared.start(interval: settings.statsRefreshInterval)
                            } else {
                                StatsMonitor.shared.stop()
                            }
                            StatsMenuBarManager.shared.syncWithSettings()
                            core.applyExtendedFeaturesPresence()
                        }
                    ),
                    targetTab: .stats
                )

                // 9. Systems Reader
                featureCard(
                    title: "Systems Reader",
                    subtitle: "Save browser tabs, URLs, clipboard links, and selections via API key.",
                    systemImage: "bookmark.fill",
                    isOn: Binding(
                        get: { settings.systemsReaderEnabled },
                        set: {
                            settings.systemsReaderEnabled = $0
                            core.applyExtendedFeaturesPresence()
                        }
                    ),
                    targetTab: .systemsReader
                )
            }
        }
    }

    private var enabledCount: Int {
        [
            settings.appleShortcutsEnabled,
            settings.calendarEnabled,
            settings.cleanKeyboardEnabled,
            settings.displayTweaksEnabled,
            settings.duckDuckGoEmailEnabled,
            settings.totpEnabled,
            settings.keeszEnabled,
            settings.bitwardenEnabled,
            settings.statsEnabled,
            settings.systemsReaderEnabled
        ].filter(\.self).count
    }

    @ViewBuilder
    private func featureCard(
        title: String,
        subtitle: String,
        systemImage: String,
        isOn: Binding<Bool>,
        targetTab: SettingsTab
    ) -> some View {
        SettingsInteractiveCard(isActive: isOn.wrappedValue) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    SettingsTabIcon(
                        systemImage: systemImage,
                        tint: isOn.wrappedValue ? DashboardPalette.rausch : DashboardPalette.muted
                    )
                    Text(title)
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Toggle("", isOn: isOn)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                Text(subtitle)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(2)
                    .frame(minHeight: 32, alignment: .topLeading)

                HStack {
                    DashboardStatusBadge(
                        text: isOn.wrappedValue ? String(localized: "Enabled") : String(localized: "Dormant"),
                        style: isOn.wrappedValue ? .greenSoft : .neutral
                    )
                    Spacer(minLength: 0)
                    if isOn.wrappedValue {
                        DashboardSecondaryPillButton("Configure") {
                            navigation.select(targetTab)
                        }
                    }
                }
            }
        }
    }
}
