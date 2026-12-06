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
            DashboardPageHeader(
                "System Stats",
                subtitle: "Real-time macOS hardware telemetry for CPU, Memory, Disk, Battery & Network."
            )

            DashboardFeatureSwitchCard(
                anchor: .stats,
                enableTitle: "Enable System Stats",
                enableSubtitle: "Real-time native macOS hardware and resource telemetry (inspired by Stats).",
                isEnabled: $settings.statsEnabled
            )

            if settings.statsEnabled {
                DashboardSettingsCard(anchor: .statsModules, spacing: 12) {
                    LazyVGrid(columns: moduleColumns, spacing: 12) {
                        sensorTile(
                            subtitle: "Overall load, user/system breakdown & cores.",
                            systemImage: "cpu",
                            isOn: $settings.statsCPUEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "CPU Monitoring")
                        }
                        sensorTile(
                            subtitle: "Active, wired, compressed & swap allocations.",
                            systemImage: "memorychip",
                            isOn: $settings.statsRAMEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Memory Monitoring")
                        }
                        sensorTile(
                            subtitle: "Free space & capacity on root and mounted volumes.",
                            systemImage: "internaldrive",
                            isOn: $settings.statsDiskEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Disk Monitoring")
                        }
                        sensorTile(
                            subtitle: "Charge level, AC status, health & time remaining.",
                            systemImage: "battery.100percent",
                            isOn: $settings.statsBatteryEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Battery & Power")
                        }
                        sensorTile(
                            subtitle: "Live download/upload throughput & local IP.",
                            systemImage: "network",
                            isOn: $settings.statsNetworkEnabled
                        ) {
                            SettingsRowTitle(.statsModules, "Network Monitoring")
                        }
                    }
                }

                DashboardSettingsCard(anchor: .statsMenuBar) {
                    menuBarToggle(isOn: $settings.statsCPUMenuBar) {
                        SettingsRowTitle(.statsMenuBar, "Show CPU in Menu Bar")
                    }
                    .disabled(!settings.statsCPUEnabled)
                    DashboardDivider()
                    menuBarToggle(isOn: $settings.statsRAMMenuBar) {
                        SettingsRowTitle(.statsMenuBar, "Show Memory in Menu Bar")
                    }
                    .disabled(!settings.statsRAMEnabled)
                    DashboardDivider()
                    menuBarToggle(isOn: $settings.statsDiskMenuBar) {
                        SettingsRowTitle(.statsMenuBar, "Show Disk in Menu Bar")
                    }
                    .disabled(!settings.statsDiskEnabled)
                    DashboardDivider()
                    menuBarToggle(isOn: $settings.statsBatteryMenuBar) {
                        SettingsRowTitle(.statsMenuBar, "Show Battery in Menu Bar")
                    }
                    .disabled(!settings.statsBatteryEnabled)
                    DashboardDivider()
                    menuBarToggle(isOn: $settings.statsNetworkMenuBar) {
                        SettingsRowTitle(.statsMenuBar, "Show Network in Menu Bar")
                    }
                    .disabled(!settings.statsNetworkEnabled)

                    DashboardDivider()

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            SettingsRowTitle(.statsMenuBar, "Menu bar spacing")
                                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text("Side padding around each item in points.")
                                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        Spacer()
                        Slider(value: $settings.statsMenuBarSpacing, in: 0...12, step: 1)
                            .frame(width: 110)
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
                    }
                }

                DashboardSettingsCard(anchor: .statsPerformance) {
                    DashboardLabeledRow {
                        SettingsRowTitle(.statsPerformance, "Refresh Cadence")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("How often background hardware telemetry is sampled.")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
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
        .onChange(of: settings.statsEnabled) { _, isEnabled in
            if isEnabled {
                StatsMonitor.shared.start(interval: settings.statsRefreshInterval)
                StatsMenuBarManager.shared.syncWithSettings()
            } else {
                StatsMonitor.shared.stop()
                StatsMenuBarManager.shared.removeAll()
            }
        }
        .onChange(of: settings.statsCPUMenuBar) { _, _ in
            StatsMenuBarManager.shared.syncWithSettings()
        }
        .onChange(of: settings.statsRAMMenuBar) { _, _ in
            StatsMenuBarManager.shared.syncWithSettings()
        }
        .onChange(of: settings.statsDiskMenuBar) { _, _ in
            StatsMenuBarManager.shared.syncWithSettings()
        }
        .onChange(of: settings.statsBatteryMenuBar) { _, _ in
            StatsMenuBarManager.shared.syncWithSettings()
        }
        .onChange(of: settings.statsNetworkMenuBar) { _, _ in
            StatsMenuBarManager.shared.syncWithSettings()
        }
        .onChange(of: settings.statsMenuBarSpacing) { _, _ in
            StatsMenuBarManager.shared.syncWithSettings()
        }
        .onChange(of: settings.statsRefreshInterval) { _, newInterval in
            guard settings.statsEnabled else { return }
            StatsMonitor.shared.start(interval: newInterval)
        }
    }

    @ViewBuilder
    private func sensorTile<Title: View>(
        subtitle: LocalizedStringResource,
        systemImage: String,
        isOn: Binding<Bool>,
        @ViewBuilder title: () -> Title
    ) -> some View {
        let titleView = title()
        SettingsInteractiveCard(isActive: isOn.wrappedValue) {
            VStack(alignment: .leading, spacing: 8) {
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
                }
                Text(subtitle)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private func menuBarToggle<Title: View>(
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
        }
    }
}
