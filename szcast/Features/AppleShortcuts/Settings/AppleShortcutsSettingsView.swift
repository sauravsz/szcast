import SwiftUI

struct AppleShortcutsSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(AppIndex.self) private var appIndex
    @Environment(SettingsNavigationState.self) private var navigation
    @State private var query = ""

    private var entries: [AppEntry] {
        let entries = core.appleShortcutCoordinator.entries
        guard !query.isEmpty else { return entries }
        // Membership only: score order would move the row being edited out from under the caret.
        let matched = Set(appIndex.matches(query).map(\.id))
        return entries.filter { matched.contains($0.id) }
    }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .appleShortcuts) {
            DashboardPageHeader("Apple Shortcuts")

            DashboardFeatureSwitchCard(
                anchor: .appleShortcutsAppleShortcuts,
                enableTitle: "Enable Apple Shortcuts",
                isEnabled: $settings.appleShortcutsEnabled
            )

            if settings.appleShortcutsEnabled {
                library
            }
        }
        .releasesFocusOnOutsideClick()
        // Shortcuts can change while Settings sits closed, so the pane reads them fresh.
        .task(id: settings.appleShortcutsEnabled) { core.appleShortcutCoordinator.refresh() }
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            guard case .row(.appleShortcutsShortcuts, let name) = request?.target,
                  !entries.contains(where: { $0.name == name }),
                  !query.isEmpty
            else { return }
            query = ""
        }
    }

    @ViewBuilder
    private var library: some View {
        DashboardSettingsCard(
            anchor: .appleShortcutsShortcuts,
            trailingText: "\(entries.count)"
        ) {
            DashboardSearchPill(
                "Search shortcuts…",
                text: $query,
                clearAccessibilityLabel: String(localized: "Clear shortcut search")
            )
            DashboardDivider()
            LauncherItemsList(
                entries: entries, query: query, isEnabled: true,
                emptyMessage: LocalizedStringResource(
                    "apple-shortcuts-empty", defaultValue: "Nothing here yet."),
                anchor: .appleShortcutsShortcuts)
        }

        DashboardSettingsCard {
            DashboardLabeledRow {
                Text("Apple Shortcuts App")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Button("Open Shortcuts") { core.appleShortcutCoordinator.openShortcutsApp() }
                    .buttonStyle(.brandSecondary)
            }
        }
    }
}
