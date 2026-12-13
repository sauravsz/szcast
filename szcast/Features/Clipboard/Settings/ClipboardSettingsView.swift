import SwiftUI
import UniformTypeIdentifiers

struct ClipboardSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var confirmingClear = false

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .clipboard) {
            DashboardPageHeader(
                "Clipboard History",
                subtitle: "Keep copied items, links, images, and PDFs indexed privately on this Mac."
            )

            DashboardFeatureSwitchCard(
                anchor: .clipboardClipboard,
                enableTitle: "Enable Clipboard History",
                enableSubtitle: "Keep copied items ready to reuse.",
                isEnabled: $settings.clipboardEnabled
            )

            FeatureCommandsCard(owner: .clipboard, anchor: .clipboardCommands)
                .settingsEnabled(settings.clipboardEnabled)

            DashboardSettingsCard(anchor: .clipboardHistory) {
                DashboardLabeledRow {
                    SettingsRowTitle(.clipboardHistory, "Keep history for")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.clipboardRetention) {
                        ForEach(ClipboardRetention.allCases) { retention in
                            Text(retention.title).tag(retention)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.clipboardHistory, "Search text in images and PDFs")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Recognized on this Mac while idle.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.clipboardTextSearchEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.clipboardHistory, "Fetch website previews for links")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Show title, summary, and preview image for copied URLs.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.clipboardFetchLinkPreviews)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.clipboardHistory, "Default action")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("↵ does this, and Paste takes its shortcut.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.clipboardDefaultAction) {
                        ForEach(ClipboardDefaultAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
            }
            .settingsEnabled(settings.clipboardEnabled)

            DisabledApplicationsSection(
                bundleIDs: $settings.clipboardDisabledApps,
                anchor: .clipboardDisabledApplications,
                footer: String(localized: "Copies from these apps aren't recorded.")
            )
            .settingsEnabled(settings.clipboardEnabled)

            DashboardSettingsCard {
                DashboardLabeledRow {
                    SettingsRowTitle(.clipboardDisabledApplications, "Clear history")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Removes every entry except pinned ones.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Button("Clear…", role: .destructive) { confirmingClear = true }
                        .buttonStyle(.brandDestructive(compact: true))
                }
            }
        }
        .confirmationDialog(
            "Clear clipboard history?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                core.clipboardCoordinator.clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }
}
