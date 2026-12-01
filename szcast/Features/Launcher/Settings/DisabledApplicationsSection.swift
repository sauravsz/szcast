import SwiftUI

/// The excluded-apps control: one row per exclusion, then the picker that adds another. The caller
/// owns the label above it, so a pane can seat the list beside the command the exclusions belong to.
struct DisabledApplicationsList: View {
    @Binding var bundleIDs: [String]

    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(bundleIDs.enumerated()), id: \.element) { index, bundleID in
                if index > 0 {
                    DashboardDivider()
                }
                DisabledAppRow(bundleID: bundleID) {
                    bundleIDs.removeAll { $0 == bundleID }
                }
            }

            Button("Add Application…") { picking = true }
                .buttonStyle(.airbnbSecondary(compact: true))
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    AppPickerPopover(excluded: Set(bundleIDs)) { bundleID in
                        bundleIDs.append(bundleID)
                        picking = false
                    }
                }
        }
    }
}

struct DisabledApplicationsSection: View {
    @Binding var bundleIDs: [String]
    let anchor: SettingsAnchor
    let footer: String

    var body: some View {
        DashboardSettingsCard(
            anchor: anchor,
            trailingText: bundleIDs.isEmpty ? nil : "\(bundleIDs.count)",
            footer: LocalizedStringResource(stringLiteral: footer)
        ) {
            DisabledApplicationsList(bundleIDs: $bundleIDs)
        }
    }
}

/// One excluded app; only the bundle ID is stored, so name and icon resolve on the fly.
private struct DisabledAppRow: View {
    let bundleID: String
    let onRemove: () -> Void

    @Environment(AppIndex.self) private var appIndex
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let (name, icon) = AppPresentation.resolve(bundleID: bundleID, in: appIndex)
        HStack(spacing: Theme.Spacing.lg) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
            Text(name)
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
                .lineLimit(1)
            Spacer(minLength: 12)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(DashboardPalette.mutedSoft)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop excluding \(name)")
        }
    }
}
