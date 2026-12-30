import SwiftUI

struct StatsSettingsView: View {
    @Environment(AppSettings.self) private var settings

    private let moduleColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .stats) {
            DashboardPageHeader("System Stats")

            DashboardFeatureSwitchCard(
                anchor: .stats,
                enableTitle: "Enable System Stats",
                isEnabled: $settings.statsEnabled
            )

            if settings.statsEnabled {
                DashboardSettingsCard(anchor: .statsModules, spacing: 12) {
                    LazyVGrid(columns: moduleColumns, spacing: 12) {
                        sensorTile(
                            systemImage: "cpu",
                            accessibilityTitle: "CPU Monitoring",
                            isOn: $settings.statsCPUEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "CPU Monitoring")
                        }
                        sensorTile(
                            systemImage: "memorychip",
                            accessibilityTitle: "Memory Monitoring",
                            isOn: $settings.statsRAMEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Memory Monitoring")
                        }
                        sensorTile(
                            systemImage: "internaldrive",
                            accessibilityTitle: "Disk Monitoring",
                            isOn: $settings.statsDiskEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Disk Monitoring")
                        }
                        sensorTile(
                            systemImage: "battery.100percent",
                            accessibilityTitle: "Battery & Power",
                            isOn: $settings.statsBatteryEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Battery & Power")
                        }
                        sensorTile(
                            systemImage: "network",
                            accessibilityTitle: "Network Monitoring",
                            isOn: $settings.statsNetworkEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Network Monitoring")
                        }
                    }
                }

                DashboardSettingsCard(anchor: .statsMenuBar) {
                    menuBarToggle(
                        accessibilityTitle: "Show CPU in Menu Bar",
                        isOn: $settings.statsCPUMenuBar
                    ) {
                        SettingsRowTitle(.statsMenuBar, "Show CPU in Menu Bar")
                    }
                    .disabled(!settings.statsCPUEnabled)
                    DashboardDivider()
                    menuBarToggle(
                        accessibilityTitle: "Show Memory in Menu Bar",
                        isOn: $settings.statsRAMMenuBar
                    ) {
                        SettingsRowTitle(.statsMenuBar, "Show Memory in Menu Bar")
                    }
                    .disabled(!settings.statsRAMEnabled)
                    DashboardDivider()
                    menuBarToggle(
                        accessibilityTitle: "Show Disk in Menu Bar",
                        isOn: $settings.statsDiskMenuBar
                    ) {
                        SettingsRowTitle(.statsMenuBar, "Show Disk in Menu Bar")
                    }
                    .disabled(!settings.statsDiskEnabled)
                    DashboardDivider()
                    menuBarToggle(
                        accessibilityTitle: "Show Battery in Menu Bar",
                        isOn: $settings.statsBatteryMenuBar
                    ) {
                        SettingsRowTitle(.statsMenuBar, "Show Battery in Menu Bar")
                    }
                    .disabled(!settings.statsBatteryEnabled)
                    DashboardDivider()
                    menuBarToggle(
                        accessibilityTitle: "Show Network in Menu Bar",
                        isOn: $settings.statsNetworkMenuBar
                    ) {
                        SettingsRowTitle(.statsMenuBar, "Show Network in Menu Bar")
                    }
                    .disabled(!settings.statsNetworkEnabled)

                    DashboardDivider()

                    HStack(spacing: 12) {
                        SettingsRowTitle(.statsMenuBar, "Menu bar spacing")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Spacer()
                        Slider(value: $settings.statsMenuBarSpacing, in: 0...12, step: 1)
                            .frame(width: 110)
                            .accessibilityLabel("Menu bar spacing")
                        Stepper(
                            value: $settings.statsMenuBarSpacing,
                            in: 0...12,
                            step: 1
                        ) {
                            Text(verbatim: "\(Int(settings.statsMenuBarSpacing.rounded())) pt")
                                .monospacedDigit()
                                .foregroundStyle(DashboardPalette.ink)
                                .frame(minWidth: 36, alignment: .trailing)
                        }
                        .accessibilityLabel("Menu bar spacing")
                    }
                }

                DashboardSettingsCard(anchor: .statsPerformance) {
                    DashboardLabeledRow {
                        SettingsRowTitle(.statsPerformance, "Refresh Cadence")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    } control: {
                        HStack(spacing: 6) {
                            ForEach([1.0, 2.0, 3.0, 5.0], id: \.self) { interval in
                                let selected = settings.statsRefreshInterval == interval
                                Button("\(Int(interval))s") {
                                    settings.statsRefreshInterval = interval
                                }
                                .buttonStyle(.plain)
                                .dashboardFont(size: 12, weight: selected ? .semibold : .medium)
                                .foregroundStyle(
                                    selected ? DashboardPalette.selectedSegmentInk : DashboardPalette.body
                                )
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(
                                        selected ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft
                                    )
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        selected ? DashboardPalette.selectedSegmentBg : DashboardPalette.hairline,
                                        lineWidth: 1
                                    )
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sensorTile<Title: View>(
        systemImage: String,
        accessibilityTitle: LocalizedStringKey,
        isOn: Binding<Bool>,
        @ViewBuilder title: () -> Title
    ) -> some View {
        let titleView = title()
        SettingsInteractiveCard(isActive: isOn.wrappedValue) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .dashboardFont(size: 13, weight: .semibold)
                    .foregroundStyle(isOn.wrappedValue ? DashboardPalette.rausch : DashboardPalette.muted)
                titleView
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                    .accessibilityLabel(accessibilityTitle)
            }
        }
    }

    @ViewBuilder
    private func menuBarToggle<Title: View>(
        accessibilityTitle: LocalizedStringKey,
        isOn: Binding<Bool>,
        @ViewBuilder title: () -> Title
    ) -> some View {
        let titleView = title()
        DashboardLabeledRow {
            titleView
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
        } control: {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
                .accessibilityLabel(accessibilityTitle)
        }
    }
}
