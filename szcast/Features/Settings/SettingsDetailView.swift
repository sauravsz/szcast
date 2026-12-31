import SwiftUI

struct SettingsDetailView: View {
    @Environment(SettingsNavigationState.self) private var navigation
    @Environment(AppSettings.self) private var settings

    // Apply the same limit to scrolling pages, custom panes and fixed tab bars.
    private static let columnWidth: CGFloat = 960

    var body: some View {
        _ = settings.appThemePreset
        _ = settings.settingsFontFamily
        // Not a `TabView`: `NSTabView` re-hosts on selection and breaks the recorder.
        return Group {
            switch navigation.tab {
            case .general: GeneralSettingsView()
            case .appearance: AppearanceSettingsView()
            case .applications: ApplicationsSettingsView()
            case .systemSettings: SystemSettingsSettingsView()
            case .systemActions: SystemActionsSettingsView()
            case .commands: CommandsSettingsView()
            case .quicklinks: QuicklinksSettingsView()
            case .appleShortcuts: AppleShortcutsSettingsView()
            case .ai: AISettingsView()
            case .quickActions: QuickActionsSettingsView()
            case .dictation: DictationSettingsView()
            case .notetaker: NotetakerSettingsView()
            case .modelLibrary: ModelLibrarySettingsView()
            case .fileSearch: FileSearchSettingsView()
            case .notes: NotesSettingsView()
            case .snippets: SnippetsSettingsView()
            case .completion: CompletionSettingsView()
            case .widgets: WidgetsSettingsView()
            case .windowManagement: WindowManagementSettingsView()
            case .displayTweaks: DisplayTweaksSettingsView()
            case .eyeBreaks:
                DashboardSettingsPage(tab: .eyeBreaks) {
                    DashboardPageHeader("Eye Breaks")
                    EyeBreakSettingsSection()
                }
            case .cleanKeyboard: CleanKeyboardSettingsView()
            case .clipboard: ClipboardSettingsView()
            case .emoji: EmojiSettingsView()
            case .calendar: CalendarSettingsView()
            case .extensions: ExtensionsSettingsView()
            case .backup: BackupSettingsView()
            case .changelog: ChangelogSettingsView()
            case .about: AboutView()
            case .totp: TOTPSettingsView()
            case .duckDuckGoEmail: DuckDuckGoEmailSettingsView()
            case .autofill: AutofillSettingsView()
            case .keesz: KeeSZSettingsView()
            case .bitwarden: BitwardenSettingsView()
            case .stats: StatsSettingsView()
            case .systemsReader: SystemsReaderSettingsView()
            case .extendedFeatures: ExtendedFeaturesSettingsView()
            }
        }
        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
        .frame(maxWidth: Self.columnWidth, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DashboardPalette.canvas)
        // One host for every pane, above their scroll views so a callout is never clipped.
        .shortcutRecorderPopoverHost()
    }
}
