import SwiftUI

struct NavigationSectionContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(anchor: .generalNavigation, trailingText: nil)

            // No "show in launcher" switch: the per-command checkboxes below already are one.
            FeatureCommandsCard(
                owner: .general, anchor: .generalNavigationCommands,
                excluding: [.searchMenuItems]
            )

            DashboardSettingsCard(anchor: .generalMenuSearch) {
                if let entry = CommandCatalog.entry(for: .searchMenuItems) {
                    FeatureCommandRow(entry: entry, anchor: .generalMenuSearch)
                }
            }
        }
    }
}
