import AppKit
import SwiftUI

enum WrappedWallpaperStyle: String, CaseIterable, Identifiable {
    case dark = "Dark"
    case light = "Light"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return String(localized: "Dark")
        case .light: return String(localized: "Light")
        }
    }
}

private enum WrappedTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case dictation = "Dictation"
    case launcher = "Launcher"
    case wallpaper = "Wallpaper"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return String(localized: "Overview")
        case .dictation: return String(localized: "Dictation")
        case .launcher: return String(localized: "Launcher")
        case .wallpaper: return String(localized: "Wallpaper")
        }
    }
}

struct WrappedView: View {
    let report: WrappedReport
    let onSaveWallpaper: (WrappedWallpaperStyle) -> Void
    let onSetDesktop: (WrappedWallpaperStyle) -> Void

    @State private var tab: WrappedTab = .overview
    @State private var wallpaperStyle: WrappedWallpaperStyle = .dark

    private let accent = Color(red: 1.0, green: 0.298, blue: 0.431) // #FF4C6E
    private let bgDark = Color(red: 0.078, green: 0.078, blue: 0.086) // #141416
    private let cardDark = Color(red: 0.110, green: 0.110, blue: 0.122)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Color.white.opacity(0.08))
            Group {
                switch tab {
                case .overview: overviewTab
                case .dictation: dictationTab
                case .launcher: launcherTab
                case .wallpaper: wallpaperTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(24)
        }
        .background(bgDark)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("WRAPPED \(String(report.year))")
                    .dashboardFont(size: 11, weight: .bold)
                    .tracking(1.6)
                    .foregroundStyle(accent)
                Text(report.personaTitle)
                    .dashboardFont(size: 22, weight: .semibold)
                    .foregroundStyle(.white)
            }
            Spacer()
            HStack(spacing: 4) {
                ForEach(WrappedTab.allCases) { item in
                    Button {
                        tab = item
                    } label: {
                        Text(item.title)
                            .dashboardFont(size: 12, weight: .medium)
                            .foregroundStyle(tab == item ? .black : Color.white.opacity(0.72))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(tab == item ? Color.white : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var overviewTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(report.personaTagline)
                .dashboardFont(size: 14)
                .foregroundStyle(Color.white.opacity(0.68))

            HStack(spacing: 14) {
                heroMetric(
                    eyebrow: "WORDS DICTATED",
                    value: report.dictationWords.formatted(),
                    detail: "\(report.dictationTakes.formatted()) takes",
                    highlighted: true)
                heroMetric(
                    eyebrow: "TIME SAVED",
                    value: report.formattedTimeSaved,
                    detail: "vs 45 WPM typing")
                heroMetric(
                    eyebrow: "LONGEST STREAK",
                    value: "\(report.longestStreakDays)d",
                    detail: "\(report.activeDays) active days")
            }

            HStack(spacing: 14) {
                compactMetric(label: "AVG PACE", value: "\(report.averageWPM) WPM")
                compactMetric(label: "PEAK HOUR", value: report.peakHourLabel)
                compactMetric(label: "NOTES", value: report.notesCount.formatted())
                compactMetric(label: "SNIPPETS", value: report.snippetsCount.formatted())
            }

            Spacer(minLength: 0)

            HStack {
                Text("100% computed locally on this Mac.")
                    .dashboardFont(size: 11.5)
                    .foregroundStyle(Color.white.opacity(0.45))
                Spacer()
                Button("Create Wallpaper") {
                    tab = .wallpaper
                }
                .buttonStyle(.plain)
                .dashboardFont(size: 12.5, weight: .semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(accent))
            }
        }
    }

    private var dictationTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                compactMetric(label: "BUSIEST MONTH", value: report.busiestMonth)
                compactMetric(label: "PEAK PACE", value: "\(report.peakWPM) WPM")
                compactMetric(
                    label: "AUDIO TIME",
                    value: String(format: "%.0f min", report.dictationMinutes))
            }

            monthlyChart

            if !report.topDictationApps.isEmpty {
                topListCard(title: "TOP DICTATION APPS", items: report.topDictationApps)
            } else {
                emptyRow("No app-tagged dictation takes yet in \(report.year).")
            }
        }
    }

    private var launcherTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                compactMetric(
                    label: "TRACKED ITEMS", value: report.launcherTrackedItems.formatted())
                compactMetric(label: "NOTES SAVED", value: report.notesCount.formatted())
                compactMetric(label: "SNIPPETS", value: report.snippetsCount.formatted())
                compactMetric(
                    label: "CLIPBOARD CACHED", value: report.clipboardCachedCount.formatted())
            }

            if !report.topLauncherItems.isEmpty {
                topListCard(title: "MOST USED IN LAUNCHER", items: report.topLauncherItems)
            } else {
                emptyRow("No ranked launcher opens recorded yet in \(report.year).")
            }
        }
    }

    private var wallpaperTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Theme", selection: $wallpaperStyle) {
                    ForEach(WrappedWallpaperStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                Spacer()
                Button("Save PNG…") {
                    onSaveWallpaper(wallpaperStyle)
                }
                .buttonStyle(.plain)
                .dashboardFont(size: 12.5, weight: .medium)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.12)))

                Button("Set Desktop Wallpaper") {
                    onSetDesktop(wallpaperStyle)
                }
                .buttonStyle(.plain)
                .dashboardFont(size: 12.5, weight: .semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(accent))
            }

            WrappedWallpaperCanvas(report: report, style: wallpaperStyle)
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
        }
    }

    private var monthlyChart: some View {
        let maxWords = max(1, report.monthlyWords.map(\.words).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            Text("WORDS BY MONTH")
                .dashboardFont(size: 10, weight: .bold)
                .tracking(1.1)
                .foregroundStyle(Color.white.opacity(0.5))
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(report.monthlyWords) { entry in
                    VStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(entry.words > 0 ? accent : Color.white.opacity(0.08))
                            .frame(
                                maxWidth: .infinity,
                                minHeight: 4,
                                maxHeight: max(4, CGFloat(entry.words) / CGFloat(maxWords) * 90))
                        Text(entry.label)
                            .dashboardFont(size: 9.5)
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 112, alignment: .bottom)
        }
        .padding(16)
        .background(cardDark)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func heroMetric(
        eyebrow: String, value: String, detail: String, highlighted: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(eyebrow)
                .dashboardFont(size: 10, weight: .bold)
                .tracking(1.1)
                .foregroundStyle(highlighted ? accent : Color.white.opacity(0.5))
            Text(value)
                .dashboardFont(size: 34, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .dashboardFont(size: 12)
                .foregroundStyle(Color.white.opacity(0.58))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardDark)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    highlighted ? accent.opacity(0.42) : Color.white.opacity(0.08),
                    lineWidth: 1)
        )
    }

    private func compactMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .dashboardFont(size: 9.5, weight: .bold)
                .tracking(0.9)
                .foregroundStyle(Color.white.opacity(0.48))
            Text(value)
                .dashboardFont(size: 18, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardDark)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func topListCard(title: String, items: [WrappedTopItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .dashboardFont(size: 10, weight: .bold)
                .tracking(1.1)
                .foregroundStyle(Color.white.opacity(0.5))
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.title)
                            .dashboardFont(size: 13, weight: .medium)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                        Text(item.metric)
                            .dashboardFont(size: 12)
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.6))
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule()
                                .fill(accent)
                                .frame(width: max(4, geo.size.width * CGFloat(item.share)))
                        }
                    }
                    .frame(height: 4)
                }
            }
        }
        .padding(16)
        .background(cardDark)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .dashboardFont(size: 13)
            .foregroundStyle(Color.white.opacity(0.5))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(28)
            .background(cardDark)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Resolution-independent editorial poster rendered live and exported at 2880×1800 PNG.
struct WrappedWallpaperCanvas: View {
    let report: WrappedReport
    let style: WrappedWallpaperStyle

    private var isDark: Bool { style == .dark }
    private var canvas: Color {
        isDark ? Color(red: 0.078, green: 0.078, blue: 0.086)
            : Color(red: 0.976, green: 0.976, blue: 0.980)
    }
    private var ink: Color {
        isDark ? .white : Color(red: 0.098, green: 0.098, blue: 0.114)
    }
    private var muted: Color {
        isDark ? Color.white.opacity(0.55) : Color(red: 0.37, green: 0.37, blue: 0.41)
    }
    private var accent: Color {
        isDark ? Color(red: 1.0, green: 0.298, blue: 0.431)
            : Color(red: 0.812, green: 0.039, blue: 0.212)
    }
    private var cardBg: Color {
        isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)
    }

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / 1440.0, geo.size.height / 900.0)
            ZStack {
                canvas
                RadialGradient(
                    colors: [accent.opacity(isDark ? 0.24 : 0.10), .clear],
                    center: .topTrailing,
                    startRadius: 20 * s,
                    endRadius: 680 * s)
                RadialGradient(
                    colors: [accent.opacity(isDark ? 0.12 : 0.05), .clear],
                    center: .bottomLeading,
                    startRadius: 10 * s,
                    endRadius: 520 * s)

                VStack(alignment: .leading, spacing: 36 * s) {
                    HStack {
                        Text("SZCAST · WRAPPED \(String(report.year))")
                            .font(.system(size: 18 * s, weight: .bold))
                            .tracking(3.0 * s)
                            .foregroundStyle(accent)
                        Spacer()
                        Text(report.personaTitle.uppercased())
                            .font(.system(size: 16 * s, weight: .semibold))
                            .tracking(2.0 * s)
                            .foregroundStyle(muted)
                    }

                    Spacer()

                    VStack(alignment: .leading, spacing: 14 * s) {
                        Text(report.dictationWords.formatted())
                            .font(.system(size: 152 * s, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text("words spoken without touching the keyboard.")
                            .font(.system(size: 32 * s, weight: .medium))
                            .foregroundStyle(muted)
                    }

                    HStack(spacing: 24 * s) {
                        posterStat("TIME SAVED", report.formattedTimeSaved, scale: s)
                        posterStat("AVG PACE", "\(report.averageWPM) WPM", scale: s)
                        posterStat("BEST STREAK", "\(report.longestStreakDays) days", scale: s)
                        posterStat("NOTES", report.notesCount.formatted(), scale: s)
                    }

                    Spacer()

                    HStack {
                        Text("Peak hour \(report.peakHourLabel) · Busiest month \(report.busiestMonth)")
                            .font(.system(size: 18 * s, weight: .medium))
                            .foregroundStyle(muted)
                        Spacer()
                        Text("Local. Private. Fast.")
                            .font(.system(size: 18 * s, weight: .semibold))
                            .foregroundStyle(ink.opacity(0.75))
                    }
                }
                .padding(84 * s)
            }
        }
    }

    private func posterStat(_ label: String, _ value: String, scale s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8 * s) {
            Text(label)
                .font(.system(size: 13 * s, weight: .bold))
                .tracking(1.6 * s)
                .foregroundStyle(muted)
            Text(value)
                .font(.system(size: 38 * s, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(ink)
        }
        .padding(.horizontal, 24 * s)
        .padding(.vertical, 20 * s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 18 * s, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18 * s, style: .continuous)
                .strokeBorder(ink.opacity(0.08), lineWidth: max(1, s))
        )
    }
}
