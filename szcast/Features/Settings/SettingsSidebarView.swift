import SwiftUI

struct SettingsSidebarView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation
    @Environment(\.settingsEditorPresenter) private var editorPresenter
    @Environment(\.appearsActive) private var appearsActive
    @State private var query = ""
    @State private var highlighted: SettingsSearchEntry.ID?
    @State private var searching = false

    private var results: [SettingsSearchEntry] {
        SettingsSearchCatalog.results(for: query).compactMap { entry in
            if entry.tab == .completion && !settings.contextualCompletionEnabled {
                return SettingsSearchEntry(group: .extendedFeatures, "Contextual Completion")
            }
            if entry.tab == .stats && !settings.statsEnabled {
                return SettingsSearchEntry(group: .extendedFeatures, "System Stats")
            }
            if entry.tab == .autofill && !(settings.keeszEnabled || settings.bitwardenEnabled) {
                return SettingsSearchEntry(group: .extendedFeatures, "Autofill")
            }
            return Self.isTabVisible(entry.tab, in: settings) ? entry : nil
        }
    }

    static func isTabVisible(_ tab: SettingsTab, in settings: AppSettings) -> Bool {
        switch tab {
        case .totp: return settings.totpEnabled
        case .autofill: return settings.keeszEnabled || settings.bitwardenEnabled
        case .keesz: return settings.keeszEnabled
        case .bitwarden: return settings.bitwardenEnabled
        case .duckDuckGoEmail: return settings.duckDuckGoEmailEnabled
        case .systemsReader: return settings.systemsReaderEnabled
        case .displayTweaks: return settings.displayTweaksEnabled
        case .calendar: return settings.calendarEnabled
        case .cleanKeyboard: return settings.cleanKeyboardEnabled
        case .completion: return settings.contextualCompletionEnabled
        case .stats: return settings.statsEnabled
        default: return true
        }
    }

    private var enabledExtendedTabs: [SettingsTab] {
        SettingsTab.extendedFeatureTabs
            .filter { $0 != .extendedFeatures && Self.isTabVisible($0, in: settings) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var displayedSidebarTabs: [SettingsTab] {
        SettingsTab.sidebarTabs.flatMap { tab in
            tab == .extendedFeatures ? [tab] + enabledExtendedTabs : [tab]
        }
    }

    private var selectedSidebarTab: SettingsTab {
        displayedSidebarTabs.contains(navigation.tab) ? navigation.tab : navigation.tab.sidebarTab
    }

    var body: some View {
        _ = settings.appThemePreset
        _ = settings.settingsFontFamily
        return VStack(spacing: 0) {
            if query.isEmpty {
                browse
            } else {
                found
            }
        }
        .searchable(text: $query, isPresented: $searching, placement: .sidebar, prompt: "Search")
        .onChange(of: navigation.externalNavigationToken) { _, _ in
            query = ""
            highlighted = nil
        }
        .onExitCommand { query = "" }
        .background(focusShortcut)
        .background(sectionStepShortcuts)
    }

    private func stepTab(by delta: Int) {
        guard editorPresenter?.hasActivePresentation != true else { return }
        guard let next = SettingsNavigationState.adjacentTab(
            from: selectedSidebarTab, delta: delta, in: displayedSidebarTabs
        ) else { return }
        navigation.select(next)
    }

    private func sidebarRow(_ tab: SettingsTab) -> some View {
        let isSelected = selectedSidebarTab == tab
        return Label {
            Text(tab.title)
                .dashboardFont(size: 13, weight: isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? DashboardPalette.ink : DashboardPalette.body)
        } icon: {
            SettingsTabIcon(
                systemImage: tab.systemImage,
                tint: appearsActive
                    ? (isSelected ? DashboardPalette.rausch : Theme.Colors.settingsIconInk)
                    : DashboardPalette.muted)
        }
        .id(tab)
        .tag(tab)
        .settingsSidebarRowHighlight(isSelected: isSelected, appearsActive: appearsActive)
    }

    private var browse: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                ForEach(displayedSidebarTabs) { tab in
                    sidebarRow(tab)
                }
            }
            .listStyle(.sidebar)
            // Pin the style before mounting; the implicit sidebar style paints icons a frame late.
            .labelStyle(.titleAndIcon)
            .onChange(of: selectedSidebarTab) { _, tab in
                proxy.scrollTo(tab)
            }
        }
    }

    @ViewBuilder private var found: some View {
        if results.isEmpty {
            // Greedy: a finite max height here becomes a constraint that shrinks the whole window.
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // A second `List`, so result IDs and `SettingsTab` never share a selection namespace.
            List(selection: $highlighted) {
                Section("Results") {
                    ForEach(results) { entry in
                        SettingsSearchResultRow(
                            entry: entry,
                            isSelected: highlighted == entry.id,
                            appearsActive: appearsActive
                        )
                        .tag(entry.id)
                        .settingsSidebarRowHighlight(
                            isSelected: highlighted == entry.id, appearsActive: appearsActive)
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: highlighted) { _, id in
                guard let entry = results.first(where: { $0.id == id }) else { return }
                navigation.select(entry.tab, revealing: entry.target, fromSearch: true)
            }
        }
    }

    private var sectionStepShortcuts: some View {
        Group {
            Button("Previous Settings Section") { stepTab(by: -1) }
                .keyboardShortcut("1", modifiers: .command)
            Button("Next Settings Section") { stepTab(by: 1) }
                .keyboardShortcut("2", modifiers: .command)
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// ⌘F with no menu item to hang it on; zero-sized so it only ever contributes the shortcut.
    private var focusShortcut: some View {
        Button("Search Settings") { searching = true }
            .keyboardShortcut("f", modifiers: .command)
            .buttonStyle(.plain)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }

    /// `List` hands back an optional selection; routing it through `select` records history.
    private var selection: Binding<SettingsTab?> {
        Binding(
            get: { selectedSidebarTab },
            set: {
                guard let tab = $0, tab != selectedSidebarTab else { return }
                navigation.select(tab)
            }
        )
    }
}

private struct SettingsSearchResultRow: View {
    let entry: SettingsSearchEntry
    let isSelected: Bool
    let appearsActive: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(entry.title)
                    .dashboardFont(size: 13, weight: isSelected ? .semibold : .regular)
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? DashboardPalette.ink : DashboardPalette.body)
                Text(entry.breadcrumb)
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } icon: {
            SettingsTabIcon(
                systemImage: entry.tab.systemImage,
                tint: appearsActive
                    ? (isSelected ? DashboardPalette.rausch : Theme.Colors.settingsIconInk)
                    : DashboardPalette.muted)
        }
        // Centred, not first-baseline: the tile sits against a two-line title and breadcrumb.
        .labelStyle(CenteredLabelStyle())
    }
}

private struct CenteredLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center) {
            configuration.icon
            configuration.title
        }
    }
}
