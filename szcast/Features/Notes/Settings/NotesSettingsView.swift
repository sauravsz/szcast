import SwiftUI

struct NotesSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .notes) {
            DashboardPageHeader(
                "Notes",
                subtitle: "Plain Markdown scratchpad in a floating panel."
            )

            DashboardFeatureSwitchCard(
                anchor: .notesNotes,
                enableTitle: "Enable Notes",
                enableSubtitle: "Plain Markdown in a floating editor.",
                isEnabled: $settings.notesEnabled
            )

            DashboardSettingsCard(anchor: .notesOptions) {
                DashboardLabeledRow {
                    SettingsRowTitle(.notesOptions, "Render Markdown")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Formats as you type.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.notesRendersMarkdown)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.notesEnabled)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notesOptions, "Show Formatting Bar")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.notesShowsFormattingBar)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.notesEnabled && settings.notesRendersMarkdown)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notesOptions, "Show in Menu Bar")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Right-click the icon to create or search notes.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.notesShowsInMenuBar)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
                .settingsEnabled(settings.notesEnabled)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.notesOptions, "Notes Folder")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text((core.notesStore.notesDirectory.path as NSString).abbreviatingWithTildeInPath)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } control: {
                    HStack(spacing: 8) {
                        if settings.notesFolder != nil {
                            Button(
                                String(localized: "notes-use-default-folder", defaultValue: "Use Default"),
                                action: core.notesCoordinator.resetNotesFolder
                            )
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                        Button("Choose…", action: core.notesCoordinator.chooseNotesFolder)
                            .buttonStyle(.brandSecondary(compact: true))
                    }
                }
            }

            FeatureCommandsCard(owner: .notes, anchor: .notesCommands)
                .settingsEnabled(settings.notesEnabled)
        }
    }
}
