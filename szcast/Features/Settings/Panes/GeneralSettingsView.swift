import SwiftUI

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
            DashboardPageHeader(
                "General",
                subtitle: "Startup behavior, search, fallbacks, navigation & permissions."
            )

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
                    Text("Shortcuts still work when the menu bar icon is hidden.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.showInMenuBar)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Automatically check for updates")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("You can still check for updates manually.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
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
                    Text("After the launcher closes.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.popToRootTimeout) {
                        ForEach(PopToRootTimeout.allCases) { timeout in
                            Text(timeout.title).tag(timeout)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalGeneral, "Escape Key Behavior")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("When the search field is empty.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.escapeKeyBehavior) {
                        ForEach(EscapeKeyBehavior.allCases) { behavior in
                            Text(behavior.title).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                // Empty only when TIS fails; one layout still lists, so the row stays put.
                if !inputSources.isEmpty {
                    DashboardDivider()
                    DashboardLabeledRow {
                        SettingsRowTitle(.generalGeneral, "Auto-switch input source")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("While the launcher is open.")
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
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
                }
            }

            HyperKeySettingsSection()

            DashboardSettingsCard(anchor: .generalCalculator) {
                DashboardLabeledRow {
                    SettingsRowTitle(.generalCalculator, "Number format")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("With a decimal comma, use ; to separate arguments.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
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

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalCalculator, "Enable Flight Tracker")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Look up flight status in Root Search and the Flight Tracker widget.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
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
                    Text("Shared by Weather in Root Search and the Weather widget.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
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
                    Text("Shown in the Weather widget when location access is unavailable.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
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
            }

            DashboardSettingsCard(anchor: .generalSearch) {
                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Show suggestions")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Shows your most-used items when the search field is empty.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.launcherShowsSuggestions)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Search sensitivity")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("A lower value allows less exact matches.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.rootSearchSensitivity) {
                        ForEach(SearchSensitivity.allCases) { sensitivity in
                            Text(sensitivity.title).tag(sensitivity)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Adaptive search learning")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Learns patterns across search, files, and commands locally on this Mac.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.adaptiveLearningEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Context-aware ranking")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Adapts results subtly using active app and time of day.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.adaptiveLearningUsesContext)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.adaptiveLearningEnabled)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.generalSearch, "Learned ranking")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Learned privately from the results you pick.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Button("Reset…", role: .destructive) {
                        confirmingRankingReset = true
                    }
                    .buttonStyle(.brandDestructive(compact: true))
                }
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
