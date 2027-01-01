import SwiftUI

struct SettingsDetailView: View {
    @Environment(SettingsNavigationState.self) private var navigation
    @Environment(AppSettings.self) private var settings
    // Keep unsaved edits when navigating to another settings pane and back.
    @State private var snippetDraft: SnippetEditorSession?

    // Apply the same limit to scrolling pages, custom panes and fixed tab bars.
    private static let columnWidth: CGFloat = 960

    var body: some View {
        _ = settings.appThemePreset
        _ = settings.settingsFontFamily
        // Not a `TabView`: `NSTabView` re-hosts on selection and breaks the recorder.
        return Group {
            switch navigation.tab {
            case .general:
                GeneralSettingsView()
            case .appearance:
                AppearanceSettingsView()
            case .coreFeatures, .applications, .commands, .systemSettings, .systemActions,
                .appleShortcuts, .quicklinks, .fileSearch, .notes, .windowManagement, .clipboard,
                .emoji:
                CoreFeaturesSettingsView()
            case .dictationAndAI:
                DictationSettingsView()
            case .extensions:
                ExtensionsSettingsView()
            case .snippets:
                SnippetsSettingsView(draft: $snippetDraft)
            case .extendedFeatures:
                ExtendedFeaturesSettingsView()
            case .completion:
                CompletionSettingsView()
            case .displayTweaks:
                DisplayTweaksSettingsView()
            case .cleanKeyboard:
                CleanKeyboardSettingsView()
            case .calendar:
                CalendarSettingsView()
            case .totp:
                TOTPSettingsView()
            case .duckDuckGoEmail:
                DuckDuckGoEmailSettingsView()
            case .autofill:
                AutofillSettingsView()
            case .keesz:
                KeeSZSettingsView()
            case .bitwarden:
                BitwardenSettingsView()
            case .stats:
                StatsSettingsView()
            case .systemsReader:
                SystemsReaderSettingsView()
            case .backup:
                BackupSettingsView()
            case .changelog:
                ChangelogSettingsView()
            case .about:
                AboutView()
            }
        }
        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
        .frame(
            maxWidth: navigation.tab == .snippets ? .infinity : Self.columnWidth,
            maxHeight: .infinity,
            alignment: .top
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DashboardPalette.canvas)
        // One host for every pane, above their scroll views so a callout is never clipped.
        .shortcutRecorderPopoverHost()
    }
}

private struct CoreFeaturesSettingsView: View {
    @Environment(SettingsNavigationState.self) private var navigation

    private var selectedTab: SettingsTab {
        SettingsTab.coreFeatureTabs.contains(navigation.tab)
            ? navigation.tab
            : navigation.lastCoreFeatureTab
    }

    var body: some View {
        VStack(spacing: 0) {
            DashboardTabbedSettingsHeader(
                title: "Core Features",
                tabs: SettingsTab.coreFeatureTabs,
                selected: selectedTab,
                label: \.title
            ) { tab in
                navigation.select(tab)
            }

            Group {
                switch selectedTab {
                case .applications: ApplicationsSettingsView()
                case .clipboard: ClipboardSettingsView()
                case .commands: CommandsSettingsView()
                case .emoji: EmojiSettingsView()
                case .fileSearch: FileSearchSettingsView()
                case .notes: NotesSettingsView()
                case .quicklinks: QuicklinksSettingsView()
                case .windowManagement: WindowManagementSettingsView()
                default: ApplicationsSettingsView()
                }
            }
            .environment(\.isEmbeddedInTabbedSettings, true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(DashboardPalette.canvas)
    }
}
