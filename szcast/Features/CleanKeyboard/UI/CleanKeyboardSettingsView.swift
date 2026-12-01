import SwiftUI

struct CleanKeyboardSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @State private var cleanService = CleanKeyboardService.shared
    @AppStorage("cleanKeyboard.defaultDuration") private var defaultDuration: Int = 60

    var body: some View {
        DashboardSettingsPage(tab: .cleanKeyboard) {
            DashboardPageHeader(
                "Clean Keyboard",
                subtitle: "Temporarily locks physical keys so you can clean your keyboard safely."
            )

            DashboardSettingsCard(anchor: .cleanKeyboardCleanKeyboard) {
                SettingsRow(
                    title: "Clean Keyboard Mode",
                    subtitle: "Temporarily locks your physical keyboard so you can safely clean keys without accidental input."
                ) {
                    SettingsTabIcon(
                        systemImage: "keyboard",
                        tint: DashboardPalette.rausch,
                        size: Theme.Size.settingsRowIcon * 1.5
                    )
                } trailing: {
                    Button("Start Cleaning Mode") {
                        cleanService.startCleaning(duration: defaultDuration)
                    }
                    .buttonStyle(.airbnbPrimary)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.cleanKeyboardCleanKeyboard, "Default cleaning duration")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("How long keyboard inputs stay locked.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $defaultDuration) {
                        Text("30 seconds").tag(30)
                        Text("60 seconds (1 minute)").tag(60)
                        Text("90 seconds").tag(90)
                        Text("120 seconds (2 minutes)").tag(120)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
            }

            FeatureCommandsCard(owner: .cleanKeyboard, anchor: .cleanKeyboardCommands)

            DashboardSettingsCard(
                anchor: .cleanKeyboardSafety,
                footer: "Requires Accessibility permission to block keystrokes during cleaning."
            ) {
                SettingsRow(
                    title: "Hold Escape for 3 seconds",
                    subtitle: "Press and hold the Escape key continuously until the cleaning lock releases."
                ) {
                    Image(systemName: "lock.open")
                        .foregroundStyle(DashboardPalette.muted)
                        .frame(width: SettingsListMetrics.iconSize)
                } trailing: {
                    DashboardStatusBadge(text: String(localized: "Primary"), style: .neutral)
                }

                DashboardDivider()

                SettingsRow(
                    title: "Emergency Chord: ⌃U",
                    subtitle: "Press Control + U at any time to immediately cancel keyboard lock."
                ) {
                    Image(systemName: "bolt.shield")
                        .foregroundStyle(DashboardPalette.muted)
                        .frame(width: SettingsListMetrics.iconSize)
                } trailing: {
                    Text("⌃U")
                        .font(.caption.weight(.semibold).monospaced())
                        .foregroundStyle(DashboardPalette.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(DashboardPalette.surfaceSoft))
                        .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
                }
            }
        }
    }
}
