import SwiftUI

struct QuicklinksSettingsView: View {
    @Environment(QuicklinkStore.self) private var store
    @Environment(QuicklinkCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings
    @State private var query = ""

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .quicklinks) {
            DashboardPageHeader(
                "Quicklinks",
                subtitle: "Open saved web links, deep searches, and parameterized URLs from the launcher."
            ) {
                Button {
                    coordinator.editQuicklink(nil)
                } label: {
                    Label("Add Quicklink", systemImage: "plus")
                }
                .buttonStyle(.brandPrimary(compact: true))
                .disabled(!settings.quicklinksEnabled)
            }

            DashboardFeatureSwitchCard(
                anchor: .quicklinksQuicklinks,
                enableTitle: "Enable quicklinks",
                enableSubtitle: "Open saved links and searches from the launcher.",
                isEnabled: $settings.quicklinksEnabled,
                showsInLauncher: $settings.quicklinksShowInLauncher,
                showsIcon: true,
                showsHeader: false
            )

            Group {
                if !store.isAvailable { storageNotice }
                FeatureCommandsCard(owner: .quicklinks, anchor: .quicklinksCommands)
                library
                behaviour
                transfer
            }
            .settingsEnabled(settings.quicklinksEnabled)
        }
    }

    // MARK: - Sections

    private var storageNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DashboardPalette.errorText)
            Text("Changes can't be saved: the database couldn't be opened. Its file is untouched.")
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
        }
        .dashboardSurfaceCard(
            padding: 14,
            background: DashboardPalette.surfaceSoft,
            stroke: DashboardPalette.errorText.opacity(0.4)
        )
    }

    @ViewBuilder
    private var library: some View {
        DashboardSettingsCard(
            anchor: .quicklinksQuicklinks,
            trailingText: "\(results.count)"
        ) {
            if !store.quicklinks.isEmpty {
                DashboardSearchPill(
                    "Search quicklinks…",
                    text: $query,
                    clearAccessibilityLabel: String(localized: "Clear quicklinks search")
                )
                DashboardDivider()
            }
            if results.isEmpty {
                Text(
                    store.quicklinks.isEmpty
                        ? "No quicklinks yet."
                        : "No quicklink matches “\(query)”."
                )
                .dashboardFont(size: 13)
                .foregroundStyle(DashboardPalette.muted)
            } else {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, quicklink in
                    if index > 0 {
                        DashboardDivider()
                    }
                    QuicklinkSettingsRow(
                        quicklink: quicklink,
                        isEnabled: Binding(
                            get: { quicklink.isEnabled },
                            set: {
                                coordinator.setQuicklinkEnabled($0, id: quicklink.id)
                            }),
                        onEdit: { coordinator.editQuicklink(quicklink) },
                        onDelete: {
                            Task { await coordinator.deleteQuicklink(id: quicklink.id, alwaysConfirm: true) }
                        })
                }
            }
            DashboardDivider()
            Button {
                coordinator.editQuicklink(nil)
            } label: {
                SettingsRowTitle(.quicklinksQuicklinks, "Add Quicklink")
            }
            .buttonStyle(.brandPrimary(compact: true))
        }
    }

    private var behaviour: some View {
        @Bindable var settings = settings
        return DashboardSettingsCard(anchor: .quicklinksBehaviour) {
            DashboardLabeledRow {
                SettingsRowTitle(.quicklinksBehaviour, "Open in a new window")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Where the app supports it.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $settings.quicklinkOpensNewWindow)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.quicklinksBehaviour, "Pass selected text as argument")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Fills the first argument when a shortcut opens the quicklink.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $settings.quicklinkPassesSelectedText)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.quicklinksBehaviour, "Confirm before deleting")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("From the launcher's Actions menu.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $settings.quicklinkConfirmsBeforeDelete)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.quicklinksBehaviour, "Automatically fetch favicons")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Download website icons for web quicklinks.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Toggle("", isOn: $settings.quicklinkAutoFetchFavicons)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
        }
    }

    private var transfer: some View {
        DashboardSettingsCard(anchor: .quicklinksImportExport) {
            DashboardLabeledRow {
                SettingsRowTitle(.quicklinksImportExport, "Import quicklinks")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("From a JSON file; duplicates are skipped.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Button("Import…") { Task { await coordinator.importQuicklinks() } }
                    .buttonStyle(.brandSecondary(compact: true))
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.quicklinksImportExport, "Export quicklinks")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("To a JSON file.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Button("Export…") { Task { await coordinator.exportQuicklinks() } }
                    .buttonStyle(.brandSecondary(compact: true))
                    .disabled(store.quicklinks.isEmpty)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.quicklinksImportExport, "Fetch all favicons")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Download website icons for all saved web quicklinks.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Button("Fetch All Favicons") { coordinator.fetchAllFavicons() }
                    .buttonStyle(.brandSecondary(compact: true))
                    .disabled(store.quicklinks.isEmpty)
            }
        }
    }

    /// The store already publishes display order, so filtering keeps pins at the top.
    private var results: [Quicklink] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return store.quicklinks }
        return store.quicklinks.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.link.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

private struct QuicklinkSettingsRow: View {
    let quicklink: Quicklink
    @Binding var isEnabled: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(QuicklinkCoordinator.self) private var coordinator

    var body: some View {
        SettingsRow(title: quicklink.name, subtitle: quicklink.link) {
            EntryIconView(source: quicklink.iconSource)
                .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
        } trailing: {
            if quicklink.isPinned {
                Image(systemName: "pin.fill")
                    .foregroundStyle(.secondary)
                    .help("Pinned to the top")
            }
            if !quicklink.showsInRootSearch {
                Image(systemName: "eye.slash")
                    .foregroundStyle(.secondary)
                    .help("Hidden from root search")
            }

            // An alias only reaches the ranker through the root-search slice, so it dims with it.
            AliasField(key: quicklink.entryID, name: quicklink.name)
                .settingsEnabled(quicklink.isEnabled && quicklink.showsInRootSearch)

            // A disabled quicklink's shortcut fires into the funnel's refusal, so it dims too.
            ShortcutRecorder(action: .quicklink(id: quicklink.id))
                .settingsEnabled(quicklink.isEnabled)

            if QuicklinkFaviconService.extractHost(from: quicklink.link) != nil {
                Button {
                    coordinator.fetchFavicon(for: quicklink.id)
                } label: {
                    Image(systemName: quicklink.iconPath != nil ? "arrow.clockwise" : "globe")
                }
                .buttonStyle(.plain)
                .help(quicklink.iconPath != nil ? "Refresh Favicon" : "Fetch Favicon")
                .accessibilityLabel("Fetch Favicon for \(quicklink.name)")
            }

            Button(action: onEdit) {
                Image(systemName: "pencil")
            }
            .buttonStyle(.plain)
            .help("Edit Quicklink")
            .accessibilityLabel("Edit \(quicklink.name)")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Delete Quicklink")
            .accessibilityLabel("Delete \(quicklink.name)")

            Toggle("", isOn: $isEnabled)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .tint(DashboardPalette.switchTint)
                .help("Enabled")
                .accessibilityLabel("Enable \(quicklink.name)")
        }
    }
}
