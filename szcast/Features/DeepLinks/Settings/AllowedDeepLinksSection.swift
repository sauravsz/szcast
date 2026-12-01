import SwiftUI

/// Commands a link from outside may run unasked; removing one makes its next link ask again.
struct AllowedDeepLinksSection: View {
    @Environment(AppCore.self) private var core

    var body: some View {
        let links = core.deepLinkCoordinator.allowedLinks
        DashboardSettingsCard(
            anchor: .generalDeepLinks,
            trailingText: links.isEmpty ? nil : "\(links.count)",
            footer: "Commands you chose Always Allow for when a link asked to run them."
        ) {
            if links.isEmpty {
                Text("None. A link from another app or a web page asks before it runs a command.")
                    .dashboardFont(size: 13)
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
