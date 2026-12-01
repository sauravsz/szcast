import SwiftUI

/// Moving somewhere — a window, a menu item — rather than changing something. Two features,
/// one switch, so the pane lives here rather than inside either of them.
struct NavigationSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .navigation) {
            DashboardPageHeader(
                "Navigation",
                subtitle: "Switch windows quickly and search active app menu bar commands."
            )

            DashboardFeatureSwitchCard(
                anchor: .navigationNavigation,
                enableTitle: "Enable navigation",
                enableSubtitle: "Switch windows and search menu bar items.",
                isEnabled: $settings.navigationEnabled
            )

            // No "show in launcher" switch: the per-command checkboxes below already are one.
            FeatureCommandsCard(
                owner: .navigation, anchor: .navigationCommands,
                excluding: [.searchMenuItems]
            )
            .settingsEnabled(settings.navigationEnabled)

            // The menu-search command sits with the two settings that only it reads.
            DashboardSettingsCard(anchor: .navigationMenuSearch) {
                if let entry = CommandCatalog.entry(for: .searchMenuItems) {
                    FeatureCommandRow(entry: entry)
                    DashboardDivider()
                }

                DashboardLabeledRow {
                    SettingsRowTitle(.navigationMenuSearch, "Show Apple menu items")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.menuSearchShowsAppleMenu)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                DashboardDivider()

                SettingsRow(
                    title: "Excluded Applications",
                    subtitle: String(localized: "Their menus are never searched."),
                    anchor: .navigationMenuSearch
                ) {
                    EmptyView()
                }

                DisabledApplicationsList(bundleIDs: $settings.menuSearchDisabledApps)
            }
            .settingsEnabled(settings.navigationEnabled)
        }
    }
}
