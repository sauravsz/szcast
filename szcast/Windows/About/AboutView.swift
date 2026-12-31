import AppKit
import SwiftUI

struct AboutView: View {
    @Environment(AppCore.self) private var core
    @Environment(SettingsNavigationState.self) private var navigation

    private static var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return String(localized: "Version \(short) (\(build))")
    }

    private var currentShortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    // Cached, and read from the bundle: the app icon is generic until LaunchServices registers.
    @MainActor private static let appIcon: NSImage = {
        if let name = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String,
            let url = Bundle.main.url(forResource: name, withExtension: "icns"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSApp.applicationIconImage
    }()

    private static let iconSize: CGFloat = 88

    var body: some View {
        _ = core.settings.appThemePreset
        return VStack(spacing: 0) {
            DashboardSettingsPage(tab: .about) {
                hero
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .settingsAnchor(.aboutAbout)

                changelogSection
                links
            }

            DashboardDivider()
            footer
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(DashboardPalette.canvas)
        }
        .background(DashboardPalette.canvas)
    }

    private var hero: some View {
        VStack(spacing: 16) {
            Image(nsImage: Self.appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .shadow(color: DashboardPalette.hoverShadow, radius: 12, y: 6)

            VStack(spacing: 8) {
                Text(Bundle.main.appDisplayName)
                    .dashboardFont(size: 28, weight: .bold)
                    .foregroundStyle(DashboardPalette.ink)
                Text(Self.version)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DashboardPalette.muted)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(DashboardPalette.surfaceSoft))
                    .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
                Text("A native macOS launcher built for productivity. Fast, lightweight, and open source.")
                    .dashboardFont(size: 14)
                    .foregroundStyle(DashboardPalette.body)
                    .multilineTextAlignment(.center)
                Button {
                    core.updateCoordinator.checkForUpdates()
                } label: {
                    SettingsRowTitle(.aboutAbout, "Check for Updates")
                }
                .buttonStyle(.brandPrimary)
                .padding(.top, 4)
            }
        }
    }

    private var changelogSection: some View {
        DashboardSettingsCard(title: "Updates & Changes") {
            Button {
                navigation.select(.changelog)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .dashboardFont(size: 14, weight: .medium)
                        .foregroundStyle(DashboardPalette.rausch)
                    Text("Changelog & Version History")
                        .dashboardFont(size: 13, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Spacer(minLength: 12)
                    DashboardStatusBadge(text: "v\(currentShortVersion)", style: .neutral)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DashboardPalette.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var links: some View {
        DashboardSettingsCard(anchor: .aboutLinks) {
            ForEach(Array(AboutLink.all.enumerated()), id: \.element.id) { index, link in
                if index > 0 {
                    DashboardDivider()
                }
                AboutLinkRow(link: link)
            }
        }
    }

    private var footer: some View {
        Text("© 2026 szcast · Released under AGPL-3.0")
            .dashboardFont(size: 12)
            .foregroundStyle(DashboardPalette.muted)
    }
}

private struct AboutLink: Identifiable {
    enum Glyph {
        case symbol(String)
        /// A brand mark from the asset catalog; SF Symbols ships no such logo.
        case brand(String)
    }

    let id: String
    let glyph: Glyph
    let title: String
    let detail: String
    let url: URL

    static let all: [AboutLink] = [
        AboutLink(
            id: "website", glyph: .symbol("globe"), title: String(localized: "Website"),
            detail: "szcast.vercel.app",
            url: URL(string: "https://szcast.vercel.app")!),
        AboutLink(
            id: "documentation", glyph: .symbol("book"), title: String(localized: "Documentation"),
            detail: "szcast-docs.vercel.app",
            url: URL(string: "https://szcast-docs.vercel.app")!),
        AboutLink(
            id: "github", glyph: .brand("BrandGitHub"), title: "GitHub",
            detail: "github.com/sauravsz/szcast",
            url: URL(string: "https://github.com/sauravsz/szcast")!),
        AboutLink(
            id: "acknowledgements", glyph: .symbol("doc.text"), title: String(localized: "Acknowledgements"),
            detail: "NOTICE.md",
            url: URL(string: "https://github.com/sauravsz/szcast/blob/main/NOTICE.md")!),
    ]
}

private struct AboutLinkRow: View {
    let link: AboutLink

    @State private var hovered = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(link.url)
        } label: {
            HStack(spacing: 12) {
                glyph
                    .foregroundStyle(DashboardPalette.ink)
                Text(link.title)
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Spacer(minLength: 12)
                Text(link.detail)
                    .dashboardFont(size: 12)
                    .foregroundStyle(hovered ? DashboardPalette.legalLink : DashboardPalette.muted)
                    .lineLimit(1)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(hovered ? DashboardPalette.legalLink : DashboardPalette.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    @ViewBuilder
    private var glyph: some View {
        switch link.glyph {
        case .symbol(let name):
            Image(systemName: name)
                .dashboardFont(size: 13, weight: .medium)
        case .brand(let name):
            // Brand marks paint edge to edge, so they sit under the symbol box to match.
            Image(name)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
        }
    }
}
