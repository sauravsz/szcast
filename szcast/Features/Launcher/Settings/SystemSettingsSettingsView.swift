import SwiftUI

struct SystemSettingsSettingsView: View {
    var body: some View {
        DashboardSettingsPage(tab: .systemSettings) {
            DashboardPageHeader(
                "System Settings",
                subtitle: "Open macOS Settings panes straight from the launcher."
            )

            LauncherCategorySwitchSection(
                kind: .systemSettings, anchor: .systemSettingsSystemSettings,
                title: "Enable System Settings")

            LauncherItemsSection(
                kind: .systemSettings,
                anchor: .systemSettingsSystemSettings,
                searchPrompt: "Search System Settings…",
                emptyMessage: LocalizedStringResource(
                    "system-settings-empty", defaultValue: "Nothing here yet."))
        }
        .releasesFocusOnOutsideClick()
    }
}
