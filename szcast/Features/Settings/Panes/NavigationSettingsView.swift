import SwiftUI

/// Moving somewhere — a window, a menu item — rather than changing something. Two features,
/// one switch, so the section stays cohesive inside General.
struct NavigationSectionContent: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(anchor: .generalNavigation, trailingText: nil)

            DashboardFeatureSwitchCard(
                anchor: .generalNavigation,
                enableTitle: "Enable navigation",
                isEnabled: $settings.navigationEnabled
            )

            // No "show in launcher" switch: the per-command checkboxes below already are one.
            FeatureCommandsCard(
                owner: .general, anchor: .generalNavigationCommands,
                excluding: [.searchMenuItems]
            )
            .settingsEnabled(settings.navigationEnabled)

            // The menu-search command sits with the two settings that only it reads.
            DashboardSettingsCard(anchor: .generalMenuSearch) {
                if let entry = CommandCatalog.entry(for: .searchMenuItems) {
                    FeatureCommandRow(entry: entry, anchor: .generalMenuSearch)
                    DashboardDivider()
                }

                DashboardLabeledRow {
                    SettingsRowTitle(.generalMenuSearch, "Show Apple menu items")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.menuSearchShowsAppleMenu)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                SettingsRow(
                    title: "Excluded Applications",
                    anchor: .generalMenuSearch
                ) {
                    EmptyView()
                }

                DisabledApplicationsList(bundleIDs: $settings.menuSearchDisabledApps)
            }
            .settingsEnabled(settings.navigationEnabled)
        }
    }
}
