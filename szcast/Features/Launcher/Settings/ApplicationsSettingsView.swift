import SwiftUI

struct ApplicationsSettingsView: View {
    var body: some View {
        DashboardSettingsPage(tab: .applications) {
            DashboardPageHeader(
                "Applications",
                subtitle: "Choose search folders and assign aliases or hotkeys to installed apps."
            )

            LauncherCategorySwitchSection(
                kind: .application, anchor: .applicationsApplications,
                title: "Enable Applications")

            SearchScopesSection()

            LauncherItemsSection(
                kind: .application,
                anchor: .applicationsApplications,
                searchPrompt: "Search applications…",
                emptyMessage: LocalizedStringResource("applications-empty", defaultValue: "Nothing here yet.")
            )
        }
        .releasesFocusOnOutsideClick()
    }

}
