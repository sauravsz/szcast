import AppKit
import SwiftUI

// MARK: - Row 2: Interactive Cadence Histogram

struct SpeechCadenceSectionCard: View {
    let cadence: [DictationIntelligenceMetrics.DailyVelocityEntry]
    let dailyAverage: Int
    let currentStreak: Int
    let subtitle: String

    @State private var hoveredDayID: UUID?

    private var hoveredDay: DictationIntelligenceMetrics.DailyVelocityEntry? {
        guard let hoveredDayID else { return nil }
        return cadence.first { $0.id == hoveredDayID }
    }

    private var maxWords: Int {
        max(50, cadence.map(\.wordCount).max() ?? 50)
    }

    var body: some View {
        DashboardInteractiveCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Speech Cadence & Momentum")
                            .dashboardFont(size: 15.5, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)

                        if let day = hoveredDay {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(DashboardPalette.rausch)
                                    .frame(width: 6, height: 6)
                                Text(
                                    """
                                    \(day.dateLabel) · \(DashboardFormatters.number(day.wordCount)) \
                                    words across \(day.sessionCount) sessions
                                    """
                                )
                                    .dashboardFont(size: 11.5, weight: .semibold)
                                    .foregroundStyle(DashboardPalette.ink)
                                    .lineLimit(1)
                            }
                            .transition(.opacity)
                        } else {
                            Text(subtitle)
                                .dashboardFont(size: 11.5)
                                .foregroundStyle(DashboardPalette.muted)
                                .lineLimit(1)
                                .transition(.opacity)
                        }
                    }
                    .animation(DashboardMetricsMotion.gentle, value: hoveredDayID)

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        CadenceBadgePill(
                            value: "\(DashboardFormatters.number(dailyAverage)) w/d",
                            label: "AVERAGE",
                            accent: DashboardPalette.ink
                        )
                        CadenceBadgePill(
                            value: "\(currentStreak) days",
                            label: "STREAK",
                            accent: currentStreak > 0 ? DashboardPalette.rausch : DashboardPalette.muted
                        )
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                // Bar chart stage with headroom above tallest bar for hover pill
                ZStack(alignment: .bottomLeading) {
                    let barMaxHeight: CGFloat = 62
                    let barSlotHeight: CGFloat = 84
                    let stageHeight: CGFloat = 102
                    let avgOffset = min(barMaxHeight - 4, max(4, CGFloat(dailyAverage) / CGFloat(maxWords) * barMaxHeight))

                    VStack(spacing: 0) {
                        Spacer()
                        HStack(spacing: 6) {
                            Text("AVG")
                                .dashboardFont(size: 8.5, weight: .bold)
                                .foregroundStyle(DashboardPalette.muted.opacity(0.8))
                            DashedHorizontalRule()
                                .stroke(DashboardPalette.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                                .frame(height: 1)
                        }
                        .padding(.bottom, avgOffset + 18)
                    }
                    .frame(height: stageHeight)
                    .allowsHitTesting(false)

                    HStack(alignment: .bottom, spacing: cadence.count > 16 ? 5 : 8) {
                        ForEach(cadence) { day in
                            CadenceBarColumn(
                                day: day,
                                maxWords: maxWords,
                                maxBarHeight: barMaxHeight,
                                barSlotHeight: barSlotHeight,
                                cornerRadius: cadence.count > 16 ? 4 : 6,
                                isHovered: hoveredDayID == day.id,
                                anyBarHovered: hoveredDayID != nil,
                                onHoverChanged: { inside in
                                    hoveredDayID = inside ? day.id : (hoveredDayID == day.id ? nil : hoveredDayID)
                                }
                            )
                        }
                    }
                    .frame(height: stageHeight)
                }
            }
        }
    }
}

private struct CadenceBadgePill: View {
    let value: String
    let label: String
    let accent: Color

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value)
                .dashboardFont(size: 12.5, weight: .bold)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(accent)
            Text(label)
                .dashboardFont(size: 8, weight: .bold)
                .tracking(0.5)
                .foregroundStyle(DashboardPalette.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct CadenceBarColumn: View {
    let day: DictationIntelligenceMetrics.DailyVelocityEntry
    let maxWords: Int
    let maxBarHeight: CGFloat
    let barSlotHeight: CGFloat
    let cornerRadius: CGFloat
    let isHovered: Bool
    let anyBarHovered: Bool
    let onHoverChanged: (Bool) -> Void

    private var barHeight: CGFloat {
        guard day.wordCount > 0 else { return 5 }
        return max(10, CGFloat(day.wordCount) / CGFloat(maxWords) * maxBarHeight)
    }

    private var barFill: Color {
        if isHovered { return DashboardPalette.rausch }
        if day.isToday { return DashboardPalette.rausch.opacity(0.92) }
        if day.wordCount > 0 { return DashboardPalette.rausch.opacity(0.46) }
        return DashboardPalette.hairline
    }

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottom) {
                Color.clear.frame(height: barSlotHeight)

                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(barFill)
                    .frame(height: barHeight)
                    .scaleEffect(x: isHovered ? 1.12 : 1.0, y: isHovered ? 1.07 : 1.0, anchor: .bottom)
                    .opacity(anyBarHovered && !isHovered ? 0.55 : 1.0)
                    .overlay(alignment: .top) {
                        if isHovered {
                            Text(DashboardFormatters.number(day.wordCount))
                                .dashboardFont(size: 10, weight: .bold)
                                .foregroundStyle(DashboardPalette.ink)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(DashboardPalette.surfaceCard)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(DashboardPalette.hairlineHover, lineWidth: 1))
                                .shadow(color: DashboardPalette.hoverShadow, radius: 4, y: 2)
                                .fixedSize()
                                .offset(y: -22)
                                .allowsHitTesting(false)
                        }
                    }
            }

            Text(day.dayLabel)
                .dashboardFont(size: 9.5, weight: (isHovered || day.isToday) ? .bold : .medium)
                .foregroundStyle(
                    isHovered ? DashboardPalette.rausch : (day.isToday ? DashboardPalette.ink : DashboardPalette.muted)
                )
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .onHover(perform: onHoverChanged)
    }
}

private struct DashedHorizontalRule: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

// MARK: - Row 3 Left: Desktop Workflow

struct DesktopWorkflowCard: View {
    let entries: [DictationIntelligenceMetrics.AppWorkflowEntry]

    var body: some View {
        DashboardInteractiveCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Desktop Application Workflow")
                        .dashboardFont(size: 15.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Spacer()
                    Text("\(entries.count) APPS")
                        .dashboardFont(size: 9.5, weight: .bold)
                        .tracking(0.5)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DashboardPalette.surfaceSoft)
                        .clipShape(Capsule())
                }

                if entries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "macwindow")
                            .dashboardFont(size: 22)
                            .foregroundStyle(DashboardPalette.muted)
                        Text("No application telemetry yet.")
                            .dashboardFont(size: 12, weight: .medium)
                            .foregroundStyle(DashboardPalette.body)
                        Text("Dictate inside Obsidian, iTerm2, Xcode, or Slack to build your desktop map.")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            WorkflowAppRow(entry: entry, isTopApp: index == 0)
                        }
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }
}

private struct WorkflowAppRow: View {
    let entry: DictationIntelligenceMetrics.AppWorkflowEntry
    let isTopApp: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 11) {
            DictationAppIconView(bundleID: entry.bundleID, fallbackName: entry.name)
                .frame(width: 24, height: 24)
                .scaleEffect(isHovered ? 1.08 : 1.0)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.name)
                        .dashboardFont(size: 12.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        if isHovered {
                            Text("\(entry.sessionCount) sessions")
                                .dashboardFont(size: 10.5, weight: .medium)
                                .foregroundStyle(DashboardPalette.muted)
                                .transition(.opacity)
                        }
                        Text("\(DashboardFormatters.number(entry.wordCount)) w")
                            .dashboardFont(size: 11.5, weight: .bold)
                            .foregroundStyle(DashboardPalette.ink)
                        Text("\(entry.percent)%")
                            .dashboardFont(size: 10.5, weight: .semibold)
                            .foregroundStyle(isHovered || isTopApp ? DashboardPalette.rausch : DashboardPalette.muted)
                    }
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(DashboardPalette.hairline.opacity(0.6))
                            .frame(height: isHovered ? 6 : 4.5)
                        let barWidth = max(10, geo.size.width * CGFloat(entry.percent) / 100.0)
                        Capsule()
                            .fill(
                                (isTopApp || isHovered)
                                    ? DashboardPalette.rausch
                                    : DashboardPalette.muted.opacity(0.65)
                            )
                            .frame(width: barWidth, height: isHovered ? 6 : 4.5)
                    }
                }
                .frame(height: 6)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHovered ? DashboardPalette.surfaceSoft : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isHovered ? DashboardPalette.hairline : .clear, lineWidth: 1)
        )
        .scaleEffect(isHovered ? 1.015 : 1.0)
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Row 3 Right: Recent Transformations Feed

struct RecentTransformationsCard: View {
    let items: [DictationHistoryItem]
    let historyStore: DictationHistoryStore
    let audioPlayer: DictationAudioPlayer

    var body: some View {
        DashboardInteractiveCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Recent Normalizations")
                        .dashboardFont(size: 15.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Spacer()
                    Text("CLICK TO INSPECT")
                        .dashboardFont(size: 9.5, weight: .bold)
                        .tracking(0.5)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DashboardPalette.surfaceSoft)
                        .clipShape(Capsule())
                }

                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .dashboardFont(size: 22)
                            .foregroundStyle(DashboardPalette.muted)
                        Text("No recent captures yet.")
                            .dashboardFont(size: 12, weight: .medium)
                            .foregroundStyle(DashboardPalette.body)
                        Text("Your raw voice transcripts and S1-mini polished prose will appear here.")
                            .dashboardFont(size: 11)
                            .foregroundStyle(DashboardPalette.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    VStack(spacing: 8) {
                        ForEach(items) { item in
                            TransformationFeedRow(
                                item: item,
                                audioURL: historyStore.audioURL(for: item),
                                isPlayingAudio: audioPlayer.playingID == item.id,
                                onToggleAudio: { url in audioPlayer.toggle(id: item.id, url: url) }
                            )
                        }
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }
}

private struct TransformationFeedRow: View {
    let item: DictationHistoryItem
    let audioURL: URL?
    let isPlayingAudio: Bool
    let onToggleAudio: (URL) -> Void

    @State private var isHovered = false
    @State private var isExpanded = false
    @State private var showingRaw = false
    @State private var copiedRow = false
    @State private var copyFeedbackTask: Task<Void, Never>?

    private var hasDiff: Bool {
        !item.rawText.isEmpty && item.rawText != item.text
    }

    private var displayText: String {
        (showingRaw && !item.rawText.isEmpty) ? item.rawText : item.text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                DictationAppIconView(bundleID: item.appBundleID, fallbackName: item.appName ?? "System")
                    .frame(width: 16, height: 16)

                Text(item.appName ?? "System")
                    .dashboardFont(size: 11.5, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)

                if showingRaw {
                    Text("RAW")
                        .dashboardFont(size: 8.5, weight: .bold)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(DashboardPalette.rawAmber.opacity(0.18))
                        .foregroundStyle(DashboardPalette.rawAmber)
                        .clipShape(Capsule())
                } else if hasDiff {
                    Text("POLISHED")
                        .dashboardFont(size: 8.5, weight: .bold)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(DashboardPalette.rauschSoft)
                        .foregroundStyle(DashboardPalette.rausch)
                        .clipShape(Capsule())
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    if let audioURL {
                        CircleMiniActionButton(
                            systemImage: isPlayingAudio ? "stop.fill" : "play.fill",
                            tint: isPlayingAudio ? DashboardPalette.rausch : DashboardPalette.ink,
                            help: isPlayingAudio
                                ? String(localized: "Stop playback")
                                : String(localized: "Play original dictation audio")
                        ) {
                            onToggleAudio(audioURL)
                        }
                    }

                    if hasDiff {
                        CircleMiniActionButton(
                            systemImage: "arrow.triangle.2.circlepath",
                            tint: showingRaw ? DashboardPalette.rawAmber : DashboardPalette.ink,
                            help: showingRaw
                                ? String(localized: "Show polished text")
                                : String(localized: "Show original raw ASR")
                        ) {
                            withAnimation(DashboardMetricsMotion.gentle) {
                                showingRaw.toggle()
                            }
                        }
                    }

                    CircleMiniActionButton(
                        systemImage: copiedRow ? "checkmark" : "doc.on.doc",
                        tint: copiedRow ? DashboardPalette.liveGreen : DashboardPalette.ink,
                        help: String(localized: "Copy text")
                    ) {
                        Paster.copyPlainText(displayText)
                        withAnimation(DashboardMetricsMotion.pop) { copiedRow = true }
                        copyFeedbackTask?.cancel()
                        copyFeedbackTask = Task {
                            try? await Task.sleep(for: .seconds(1.4))
                            guard !Task.isCancelled else { return }
                            withAnimation(DashboardMetricsMotion.gentle) { copiedRow = false }
                        }
                    }
                }
                .opacity(isHovered || isPlayingAudio || isExpanded ? 1.0 : 0.65)

                Text(DashboardFormatters.relativeTime(from: item.timestamp))
                    .dashboardFont(size: 10)
                    .foregroundStyle(DashboardPalette.muted)
            }

            Text(displayText)
                .dashboardFont(size: 12, weight: showingRaw ? .regular : .medium)
                .foregroundStyle(showingRaw ? DashboardPalette.muted : DashboardPalette.body)
                .lineLimit(isExpanded ? 6 : 2)
                .fixedSize(horizontal: false, vertical: true)

            if isExpanded && hasDiff {
                VStack(alignment: .leading, spacing: 4) {
                    Text(showingRaw ? "POLISHED OUTPUT" : "RAW SPOKEN INPUT")
                        .dashboardFont(size: 8.5, weight: .bold)
                        .tracking(0.5)
                        .foregroundStyle(DashboardPalette.muted)
                    Text(showingRaw ? item.text : item.rawText)
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(4)
                }
                .padding(.top, 4)
                .transition(.opacity)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHovered || isExpanded ? DashboardPalette.surfaceCard : DashboardPalette.surfaceSoft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isHovered || isExpanded ? DashboardPalette.hairlineHover : DashboardPalette.hairline.opacity(0.7),
                    lineWidth: 1
                )
        )
        .scaleEffect(isHovered ? 1.015 : 1.0)
        .offset(y: isHovered ? -1.5 : 0)
        .shadow(
            color: isHovered ? DashboardPalette.hoverShadow : .clear,
            radius: isHovered ? 6 : 0,
            y: isHovered ? 3 : 0
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
        .accessibilityAction {
            withAnimation(DashboardMetricsMotion.pop) {
                isExpanded.toggle()
            }
        }
        .onTapGesture {
            withAnimation(DashboardMetricsMotion.pop) {
                isExpanded.toggle()
            }
        }
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
        .onDisappear { copyFeedbackTask?.cancel() }
    }
}

private struct CircleMiniActionButton: View {
    let systemImage: String
    let tint: Color
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    private var actionButton: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .dashboardFont(size: 9.5, weight: .semibold)
                .foregroundStyle(isHovered ? DashboardPalette.rausch : tint)
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(isHovered ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceCard)
                )
                .overlay(Circle().stroke(DashboardPalette.hairline, lineWidth: 1))
                .scaleEffect(isHovered ? 1.12 : 1.0)
        }
        .buttonStyle(.plain)
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
    }

    var body: some View {
        if help.isEmpty {
            actionButton
        } else {
            actionButton
                .help(help)
                .accessibilityLabel(help)
        }
    }
}

// MARK: - Cached Native App Icon View

struct DictationAppIconView: View {
    let bundleID: String?
    let fallbackName: String

    var body: some View {
        if let bundleID,
           !bundleID.isEmpty,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        {
            let icon = IconCache.icon(forFile: appURL.path)
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high).scaledToFit()
        } else {
            Image(systemName: Self.fallbackSymbol(for: fallbackName))
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(DashboardPalette.muted)
        }
    }

    static func fallbackSymbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("iterm") || lower.contains("terminal") || lower.contains("warp") { return "terminal.fill" }
        if lower.contains("xcode") || lower.contains("code") || lower.contains("cursor") { return "hammer.fill" }
        if lower.contains("chrome") || lower.contains("safari") || lower.contains("arc") || lower.contains("brave") {
            return "globe"
        }
        if lower.contains("slack") || lower.contains("discord") || lower.contains("message") {
            return "bubble.left.and.bubble.right.fill"
        }
        if lower.contains("notes") || lower.contains("word") || lower.contains("doc") || lower.contains("obsidian") {
            return "doc.text.fill"
        }
        if lower.contains("mail") || lower.contains("outlook") { return "envelope.fill" }
        return "app.fill"
    }
}
