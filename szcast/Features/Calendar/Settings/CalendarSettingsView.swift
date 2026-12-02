import SwiftUI

struct CalendarSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(CalendarStore.self) private var store

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .calendar) {
            DashboardPageHeader(
                "Calendar & My Schedule",
                subtitle: "See upcoming events and join video calls directly from szcast."
            )

            DashboardFeatureSwitchCard(
                anchor: .calendarCalendar,
                enableTitle: "Join meetings from szcast",
                enableSubtitle: enableSubtitle,
                isEnabled: enabledBinding,
                showsInLauncher: $settings.calendarShowInLauncher,
                showsIcon: true,
                showsHeader: false
            )

            DashboardSettingsCard {
                DashboardLabeledRow {
                    SettingsRowTitle(.calendarCalendar, "Upcoming meetings in launcher")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.calendarLauncherLimit) {
                        ForEach(CalendarLauncherLimit.allCases) { limit in
                            Text(limit.title).tag(limit)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
            }
            .settingsEnabled(settings.calendarEnabled && settings.calendarShowInLauncher)

            if settings.calendarEnabled, store.access == .notDetermined {
                DashboardSettingsCard {
                    SettingsRow(
                        title: String(localized: "Calendar access is needed"),
                        subtitle: String(localized: "Needed to read events and find join links.")
                    ) {
                        Button("Allow Calendar Access…") {
                            core.calendarCoordinator.setCalendarEnabled(true)
                        }
                        .buttonStyle(.brandPrimary(compact: true))
                    }
                }
            } else if store.access == .denied {
                DashboardSettingsCard {
                    SettingsRow(
                        title: String(localized: "Calendar access is off"),
                        subtitle: String(localized: "Allow it in Privacy & Security ▸ Calendars.")
                    ) {
                        Button("Open System Settings…") { Permissions.openCalendarSettings() }
                            .buttonStyle(.brandPrimary(compact: true))
                    }
                }
            }

            DashboardSettingsCard(anchor: .calendarJoining) {
                DashboardLabeledRow {
                    SettingsRowTitle(.calendarJoining, "Show the meeting card")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Before and after a meeting starts.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.joinWindowMinutes) {
                        ForEach(JoinWindow.allCases) { window in
                            Text(window.title).tag(window)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarJoining, "Auto Join Meetings")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("As they start.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.autoJoinMeetings)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarJoining, "Only join known meeting services")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.autoJoinNamedProvidersOnly)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.autoJoinMeetings)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarJoining, "Confirm before joining")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.autoJoinConfirms)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.autoJoinMeetings)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarJoining, "Camera Preview")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Before joining a meeting.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.cameraPreview)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarJoining, "Suggest meeting recording")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Offer to start Meeting Notetaker after joining a scheduled call.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.calendarSuggestsMeetingRecording)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                MeetingBrowserPicker(selection: $settings.meetingBrowserBundleID)
            }
            .settingsEnabled(settings.calendarEnabled)

            DashboardSettingsCard(anchor: .calendarMenuBar) {
                DashboardLabeledRow {
                    SettingsRowTitle(.calendarMenuBar, "Calendar in Menu Bar")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Separate from the szcast icon.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.calendarMenuBarDisplay) {
                        ForEach(CalendarMenuBarDisplay.allCases) { display in
                            Text(display.title).tag(display)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarMenuBar, "Days to Show")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("In the menu, My Schedule and launcher search.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.calendarSpan) {
                        ForEach(MeetingSpan.allCases) { span in
                            Text(span.title).tag(span)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarMenuBar, "Show Upcoming Events")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("When the next event appears.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.menuBarEvents) {
                        ForEach(MenuBarEvents.allCases) { lead in
                            Text(lead.title).tag(lead)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarMenuBar, "Only show events with meetings")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.menuBarLinkedEventsOnly)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarMenuBar, "Hide when there are no upcoming events")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.calendarMenuBarHidesWhenEmpty)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.calendarMenuBar, "Hide Current Event")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Once it has started.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.hideCurrentEvent) {
                        ForEach(HideCurrentEvent.allCases) { hide in
                            Text(hide.title).tag(hide)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)
            }
            .settingsEnabled(settings.calendarEnabled)

            FeatureCommandsCard(owner: .calendar, anchor: .calendarCommands)
                .settingsEnabled(settings.calendarEnabled)

            CalendarPickerSection()
                .settingsEnabled(settings.calendarEnabled)
        }
        .releasesFocusOnOutsideClick()
        // The snapshot reloads only while the feature runs, so a Settings grant lands here.
        .onAppear { store.refreshAccess() }
    }

    private var enableSubtitle: LocalizedStringResource {
        switch settings.calendarSpan {
        case .today:
            "Reads today's events for join links. Nothing leaves this Mac."
        case .todayAndTomorrow:
            "Reads today's and tomorrow's events for join links. Nothing leaves this Mac."
        case .nextSevenDays:
            "Reads the next 7 days' events for join links. Nothing leaves this Mac."
        }
    }

    /// Routed through the coordinator so enabling, which is also consent, confirms first.
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.calendarEnabled },
            set: { core.calendarCoordinator.setCalendarEnabled($0) }
        )
    }
}

private struct MeetingBrowserPicker: View {
    @Binding var selection: String?
    @Environment(AppSettings.self) private var settings
    @State private var browsers: [MeetingLauncher.Browser] = []

    var body: some View {
        DashboardLabeledRow {
            SettingsRowTitle(.calendarJoining, "Open Meeting Links In")
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            Text("When no meeting app handles the link.")
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
        } control: {
            Picker("", selection: installedSelection) {
                Text("Default Browser").tag(String?.none)
                Divider()
                ForEach(browsers) { browser in
                    Text(browser.name).tag(Optional(browser.id))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 200)
        }
        .onAppear { browsers = MeetingLauncher.installedBrowsers() }
    }

    /// A browser since removed reads as the default, which is what joining falls back to.
    private var installedSelection: Binding<String?> {
        Binding(
            get: { browsers.contains { $0.id == selection } ? selection : nil },
            set: { selection = $0 }
        )
    }
}

/// Machine-local by nature, so these live on the store and never travel in a backup.
private struct CalendarPickerSection: View {
    @Environment(CalendarStore.self) private var store
    @State private var query = ""

    private var calendars: [MeetingCalendar] {
        guard !query.isEmpty else { return store.calendars }
        return store.calendars.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.accountName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        DashboardSettingsCard(
            anchor: .calendarCalendars,
            trailingText: calendars.isEmpty ? nil : "\(calendars.count)"
        ) {
            DashboardSearchPill(
                "Search calendars…",
                text: $query,
                clearAccessibilityLabel: String(localized: "Clear calendar search")
            )

            DashboardDivider()

            if calendars.isEmpty {
                Text(emptyMessage)
                    .dashboardFont(size: 13)
                    .foregroundStyle(DashboardPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
            } else {
                ForEach(Array(calendars.enumerated()), id: \.element.id) { index, calendar in
                    if index > 0 {
                        DashboardDivider()
                    }
                    CalendarRow(calendar: calendar)
                }
            }
        }
    }

    private var emptyMessage: String {
        if !query.isEmpty { return String(localized: "No matches for “\(query)”.") }
        return store.access == .granted
            ? String(localized: "No calendars on this Mac.") : String(localized: "Nothing to show yet.")
    }
}

private struct CalendarRow: View {
    let calendar: MeetingCalendar
    @Environment(CalendarStore.self) private var store

    var body: some View {
        SettingsRow(title: calendar.title, subtitle: calendar.accountName) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .tint(DashboardPalette.switchTint)
                .accessibilityLabel("Include \(calendar.title) in meetings")
        }
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { store.isEnabled(calendar) },
            set: { store.setEnabled($0, for: calendar) }
        )
    }
}
