import SwiftUI
#if canImport(SzcastCalcCore)
import SzcastCalcCore
#endif

struct GeneralSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation
    private var launcherRanking: LauncherRankingStore { core.launcherRanking }
    @State private var confirmingRankingReset = false
    @State private var inputSources: [InputSourceSwitcher.Option] = []

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .general) {
            DashboardPageHeader("General")

            DashboardSettingsCard(anchor: .generalGeneral) {
                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Language")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.language) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(verbatim: language.title).tag(language)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Launch at login")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Show in menu bar")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.showInMenuBar)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .help("Shortcuts still work when hidden.")

                DashboardDivider()

                DashboardLabeledRow {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsRowTitle(.generalGeneral, "Share daily usage count")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("Sends a random installation ID and app version once per active day. No vault or activity details.")
                            .dashboardFont(size: 11.5)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                } control: {
                    Toggle("Share daily usage count", isOn: $settings.usageCountEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Automatically check for updates")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.automaticallyCheckForUpdates)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Pop to Root Search")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.popToRootTimeout) {
                        ForEach(PopToRootTimeout.allCases) { timeout in
                            Text(timeout.title).tag(timeout)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .help("After the launcher closes.")

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Escape Key Behavior")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.escapeKeyBehavior) {
                        ForEach(EscapeKeyBehavior.allCases) { behavior in
                            Text(behavior.title).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .help("When the search field is empty.")

                // Empty only when TIS fails; one layout still lists, so the row stays put.
                if !inputSources.isEmpty {
                    DashboardDivider()
                    DashboardLabeledRow {
                        SettingsRowTitle(.generalGeneral, "Auto-switch input source")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    } control: {
                        Picker("", selection: $settings.autoSwitchInputSourceID) {
                            Text("None").tag(nil as String?)
                            ForEach(inputSources) { source in
                                Text(source.title).tag(Optional(source.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 180)
                    }
                    .help("While the launcher is open.")
                }
            }

            HyperKeySettingsSection()

            DashboardSettingsCard(anchor: .generalCalculator) {
                DashboardLabeledRow {
                    SettingsRowTitle(.generalCalculator, "Number format")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.calcNumberStyle) {
                        ForEach(CalcNumberStyle.allCases) { style in
                            let sample = core.regionNumberFormat.format(for: style).localized("1,234,567.89")
                            Text(verbatim: "\(style.title) (\(sample))").tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
                .help("With a decimal comma, use ; to separate arguments.")

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalCalculator, "Enable Flight Tracker")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.flightTrackerEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
            }

            DashboardSettingsCard(anchor: .generalWeather) {
                DashboardLabeledRow {
                    SettingsRowTitle(.generalWeather, "Temperature unit")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.weatherUseFahrenheit) {
                        Text("Celsius (°C)").tag(false)
                        Text("Fahrenheit (°F)").tag(true)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 160)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalWeather, "Default weather city")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    TextField(
                        "",
                        text: $settings.weatherDefaultCity,
                        prompt: Text(String(localized: "e.g. San Francisco"))
                    )
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
                .help("Fallback when location access is unavailable.")
            }

            DashboardSettingsCard(anchor: .generalSearch) {
                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Show suggestions")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.launcherShowsSuggestions)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .help("Most-used items when search is empty.")

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Search sensitivity")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.rootSearchSensitivity) {
                        ForEach(SearchSensitivity.allCases) { sensitivity in
                            Text(sensitivity.title).tag(sensitivity)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .help("Lower allows less exact matches.")

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Adaptive search learning")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.adaptiveLearningEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .help("Learns patterns locally on this Mac.")

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Context-aware ranking")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.adaptiveLearningUsesContext)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .help("Uses active app and time of day.")
                .settingsEnabled(settings.adaptiveLearningEnabled)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Learned ranking")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Button("Reset…", role: .destructive) {
                        confirmingRankingReset = true
                    }
                    .buttonStyle(.brandDestructive(compact: true))
                }
                .help("Learned locally from selected results.")
            }

            FallbacksSectionContent()

            NavigationSectionContent()

            PermissionsSectionContent()

            AllowedDeepLinksSection()
        }
        .confirmationDialog(
            "Reset learned launcher ranking?",
            isPresented: $confirmingRankingReset,
            titleVisibility: .visible
        ) {
            Button("Reset Ranking", role: .destructive) {
                launcherRanking.resetAll()
                core.learningStore.reset()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("szcast will relearn your preferred results as you use the launcher.")
        }
        .onAppear(perform: refreshInputSources)
        .onReceive(
            DistributedNotificationCenter.default().publisher(
                for: InputSourceSwitcher.sourcesDidChange)
        ) { _ in
            refreshInputSources()
        }
    }

    private func refreshInputSources() {
        inputSources = core.inputSourceSwitcher.options(selecting: settings.autoSwitchInputSourceID)
    }
}
