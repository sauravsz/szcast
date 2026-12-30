import SwiftUI

/// A category's master switch stays available while its list is disabled.
struct LauncherCategorySwitchSection: View {
    let kind: AppEntry.Kind
    let anchor: SettingsAnchor
    /// Spelled out by the caller, so it is the very string its search entry carries.
    let title: LocalizedStringResource

    @Environment(VisibilityStore.self) private var visibility

    var body: some View {
        DashboardFeatureSwitchCard(
            anchor: anchor,
            enableTitle: title,
            isEnabled: Binding(
                get: { visibility.isKindEnabled(kind) },
                set: { visibility.setKindEnabled($0, for: kind) }
            ),
            showsHeader: false
        )
    }
}

/// One category's Settings list; never filters by visibility, so hidden rows stay listed.
struct LauncherItemsSection: View {
    let kind: AppEntry.Kind
    let anchor: SettingsAnchor
    let searchPrompt: LocalizedStringResource
    var emptyMessage: LocalizedStringResource = "Nothing here yet."

    @Environment(AppIndex.self) private var appIndex
    @Environment(VisibilityStore.self) private var visibility
    @Environment(SettingsNavigationState.self) private var navigation
    @State private var query = ""

    private var entries: [AppEntry] {
        let scoped = appIndex.apps.filter { $0.kind == kind && $0.settingsOwner == nil }
        guard !query.isEmpty else { return scoped }
        // Membership only: score order would move the row being edited out from under the caret.
        let matched = Set(appIndex.matches(query).map(\.id))
        return scoped.filter { matched.contains($0.id) }
    }

    var body: some View {
        let enabled = visibility.isKindEnabled(kind)
        DashboardSettingsCard(
            anchor: anchor,
            trailingText: "\(entries.count)"
        ) {
            DashboardSearchPill(
                searchPrompt.resolved(),
                text: $query,
                clearAccessibilityLabel: String(localized: "Clear search")
            )
            DashboardDivider()
            LauncherItemsList(
                entries: entries, query: query, isEnabled: enabled,
                emptyMessage: emptyMessage, anchor: anchor)
        }
        .settingsEnabled(enabled)
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            guard case .row(anchor, let name) = request?.target,
                  !entries.contains(where: { $0.name == name }),
                  !query.isEmpty
            else { return }
            query = ""
        }
    }
}

struct LauncherItemsList: View {
    let entries: [AppEntry]
    let query: String
    let isEnabled: Bool
    var emptyMessage: LocalizedStringResource = "Nothing here yet."
    var anchor: SettingsAnchor?

    @Environment(AppSettings.self) private var settings
    @Environment(VisibilityStore.self) private var visibility
    @Environment(AliasStore.self) private var aliases
    @Environment(HotKeyManager.self) private var hotKeys
    @Environment(SettingsNavigationState.self) private var navigation
    @Environment(\.shortcutDeepLink) private var shortcutDeepLink
    @State private var recorderFrame: CGRect?

    var body: some View {
        if entries.isEmpty {
            Text(query.isEmpty ? emptyMessage : "No matches for “\(query)”.")
                .dashboardFont(size: 13)
                .foregroundStyle(DashboardPalette.muted)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
        } else if entries.first?.kind != .application && entries.first?.kind != .appleShortcut {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    DashboardDivider()
                }
                LauncherItemRow(entry: entry, anchor: anchor)
            }
        } else {
            // One row holding the table: a container would realize every row if unvirtualized.
            LauncherItemsTable(
                entries: entries, isEnabled: isEnabled,
                settings: settings, visibility: visibility, aliases: aliases,
                hotKeys: hotKeys, navigation: navigation, shortcutDeepLink: shortcutDeepLink,
                anchor: anchor, recorderFrame: $recorderFrame
            )
            .overlay(alignment: .topLeading) { recorderStandIn }
        }
    }

    /// The open recorder's anchor can't leave its hosted row, so this republishes its bounds here.
    @ViewBuilder
    private var recorderStandIn: some View {
        if let recorderFrame {
            Color.clear
                .frame(width: recorderFrame.width, height: recorderFrame.height)
                .anchorPreference(key: ShortcutRecorderAnchorKey.self, value: .bounds) { $0 }
                .position(x: recorderFrame.midX, y: recorderFrame.midY)
                .allowsHitTesting(false)
        }
    }
}

/// One launcher item's row; a table cell hosts it and hands it new entries as the list scrolls.
struct LauncherItemRow: View {
    let entry: AppEntry
    var anchor: SettingsAnchor?
    @Environment(VisibilityStore.self) private var visibility

    var body: some View {
        SettingsRow(
            title: entry.name,
            subtitle: entry.subtitle,
            labelOpacity: visibility.isItemVisible(entry) ? 1 : 0.45,
            anchor: anchor
        ) {
            // Keyed so a reused cell seeds the new entry's icon on its first frame.
            AppIconView(app: entry)
                .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
                .id(entry.iconKey)
        } trailing: {
            AliasField(entry: entry)
            if let action = entry.hotKeyAction {
                ShortcutRecorder(action: action)
            }
            Toggle("", isOn: itemBinding)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .tint(DashboardPalette.switchTint)
                .launcherVisibilityHelp()
                .accessibilityLabel("Show \(entry.name) in launcher")
        }
    }

    private var itemBinding: Binding<Bool> {
        Binding(
            get: { visibility.isItemVisible(entry) },
            set: { visibility.setItemVisible($0, for: entry) }
        )
    }
}
