import SwiftUI

/// Commands a link from outside may run unasked; removing one makes its next link ask again.
struct AllowedDeepLinksSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let links = core.deepLinkCoordinator.allowedLinks
        DashboardSettingsCard {
            HStack {
                SettingsRowTitle(.generalPermissions, "Deeplinks")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Spacer()
                if !links.isEmpty {
                    Text(verbatim: "\(links.count)")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }
            if links.isEmpty {
                Text("None. A link from another app or a web page asks before it runs a command.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } else {
                Text("Links run these commands without asking.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            }
            ForEach(Array(links.enumerated()), id: \.element.id) { index, link in
                if index > 0 {
                    DashboardDivider()
                }
                HStack(spacing: 12) {
                    Text(verbatim: link.name)
                        .foregroundStyle(DashboardPalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Button {
                        core.deepLinkCoordinator.revoke(link)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(DashboardPalette.mutedSoft)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ask before a link runs \(link.name)")
                }
            }
        }
    }
}
