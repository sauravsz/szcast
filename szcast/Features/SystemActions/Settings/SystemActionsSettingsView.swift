import SwiftUI

struct SystemActionsSettingsView: View {
    var body: some View {
        DashboardSettingsPage(tab: .systemActions) {
            DashboardPageHeader(
                "System Actions",
                subtitle: "Lock Screen, Sleep, Trash, Volume, Dark Mode, and system controls."
            )

            LauncherCategorySwitchSection(
                kind: .systemAction, anchor: .systemActionsSystemActions,
                title: "Enable System Actions")

            LauncherItemsSection(
                kind: .systemAction,
                anchor: .systemActionsSystemActions,
                searchPrompt: "Search system actions…",
                emptyMessage: LocalizedStringResource(
                    "system-actions-empty", defaultValue: "Nothing here yet."))
        }
        .releasesFocusOnOutsideClick()
    }
}
