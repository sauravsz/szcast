import AppKit
import SwiftUI

// MARK: - Hero Card 1: Total Words Spoken (Primary Hero)

struct TotalWordsHeroCard: View {
    let metrics: DictationIntelligenceMetrics

    var body: some View {
        DashboardInteractiveCard(highlightBorderOnHover: true) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 8) {
                    Text(String(localized: "TOTAL WORDS SPOKEN"))
                        .dashboardFont(size: 10, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    HStack(spacing: 4) {
                        Image(systemName: metrics.currentStreak > 0 ? "flame.fill" : "mic.fill")
                            .dashboardFont(size: 9.5, weight: .semibold)
                            .foregroundStyle(
                                metrics.currentStreak > 0
                                    ? DashboardPalette.activeFlame
                                    : DashboardPalette.muted
                            )
                        Text(
                            metrics.currentStreak > 0
                                ? String(localized: "\(metrics.currentStreak)d streak")
                                : String(localized: "Ready")
                        )
                        .dashboardFont(size: 10.5, weight: .semibold)
                        .foregroundStyle(
                            metrics.currentStreak > 0
                                ? DashboardPalette.activeFlame
                                : DashboardPalette.muted
                        )
                        .lineLimit(1)
                        .fixedSize()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(DashboardPalette.surfaceSoft)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(DashboardPalette.hairline, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(DashboardFormatters.number(metrics.totalWords))
                            .dashboardFont(size: 48, weight: .bold)
                            .tracking(-1.6)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)

                        Text(String(localized: "words"))
                            .dashboardFont(size: 15, weight: .medium)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                    }

                    let spokenText = DashboardFormatters.duration(metrics.totalDuration)
                    Text(String(localized: "\(metrics.totalItems) takes · \(spokenText) spoken"))
                    .dashboardFont(size: 12.5, weight: .medium)
                    .foregroundStyle(DashboardPalette.body)
                    .lineLimit(1)
                }

                DashboardDivider()

                HStack(spacing: 16) {
                    HeroSubMetric(
                        label: String(localized: "TIME SAVED"),
                        value: metrics.timeSavedFormatted
                    )

                    Spacer(minLength: 0)

                    HeroSubMetric(
                        label: String(localized: "AVG TAKE"),
                        value: "\(metrics.averageSessionDuration)s"
                    )

                    Spacer(minLength: 0)

                    HeroSubMetric(
                        label: String(localized: "DAILY AVG"),
                        value: DashboardFormatters.number(metrics.dailyAverageWords)
                    )

                    Spacer(minLength: 0)

                    HeroSubMetric(
                        label: String(localized: "BEST STREAK"),
                        value: "\(metrics.longestStreak)d"
                    )
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Total words spoken"))
        .accessibilityValue(
            String(
                localized: "\(DashboardFormatters.number(metrics.totalWords)) words across \(metrics.totalItems) takes"
            )
        )
    }
}

private struct HeroSubMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .dashboardFont(size: 9, weight: .bold)
                .tracking(0.6)
                .foregroundStyle(DashboardPalette.muted)
                .lineLimit(1)
            Text(value)
                .dashboardFont(size: 15, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(DashboardPalette.ink)
                .lineLimit(1)
        }
    }
}

// MARK: - Secondary Right Card 1: Speaking Pace

struct SpeakingPaceTileCard: View {
    let metrics: DictationIntelligenceMetrics
    @State private var isComparingHover = false

    private var wpmGain: Int {
        max(0, metrics.wordsPerMinute - 45)
    }

    var body: some View {
        DashboardInteractiveCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 6) {
                    Text(String(localized: "SPEAKING PACE"))
                        .dashboardFont(size: 9.5, weight: .bold)
                        .tracking(0.7)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .dashboardFont(size: 8.5, weight: .bold)
                            .foregroundStyle(DashboardPalette.rausch)
                        Text(metrics.wordsPerMinute > 0 ? "\(metrics.speedMultiplier)x" : String(localized: "Ready"))
                            .dashboardFont(size: 10, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(DashboardPalette.surfaceSoft)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(DashboardPalette.hairline, lineWidth: 1))
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(metrics.wordsPerMinute > 0 ? "\(metrics.wordsPerMinute)" : "—")
                        .dashboardFont(size: 28, weight: .bold)
                        .tracking(-0.7)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(DashboardPalette.ink)

                    Text("WPM")
                        .dashboardFont(size: 11, weight: .semibold)
                        .foregroundStyle(DashboardPalette.muted)

                    Spacer(minLength: 4)

                    Text(
                        isComparingHover && wpmGain > 0
                            ? "+\(wpmGain) WPM"
                            : String(localized: "vs 45 typing")
                    )
                    .dashboardFont(size: 10.5, weight: .semibold)
                    .foregroundStyle(isComparingHover ? DashboardPalette.rausch : DashboardPalette.muted)
                    .lineLimit(1)
                    .fixedSize()
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(DashboardPalette.surfaceSoft)
                            .frame(height: 5)
                        Capsule()
                            .fill(DashboardPalette.muted.opacity(0.40))
                            .frame(width: max(6, geo.size.width * (45.0 / 240.0)), height: 5)
                        let ratio = CGFloat(min(metrics.wordsPerMinute, 240)) / 240.0
                        if metrics.wordsPerMinute > 0 {
                            Capsule()
                                .fill(DashboardPalette.rausch)
                                .frame(width: max(8, geo.size.width * ratio), height: 5)
                        }
                    }
                }
                .frame(height: 5)
            }
        }
        .animation(DashboardMetricsMotion.gentle, value: isComparingHover)
        .onHover { isComparingHover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Speaking pace"))
        .accessibilityValue(
            metrics.wordsPerMinute > 0
                ? String(localized: "\(metrics.wordsPerMinute) words per minute, \(metrics.speedMultiplier) times typing speed")
                : String(localized: "No data yet")
        )
    }
}

// MARK: - Row 3: Dedicated Dynamic Voice Profile Card

struct VoiceProfileSummaryCard: View {
    let profile: DictationVoiceProfile?
    let totalWords: Int
    let wordsRemaining: Int
    let progressFraction: Double
    let isGenerating: Bool
    let onOpen: () -> Void

    @State private var isHovered = false

    private var isUnlocked: Bool {
        totalWords >= DictationVoiceMilestones.unlockWords
    }

    private var accessibilityPrompt: String {
        if let profile, isUnlocked {
            return String(localized: "Open \(profile.archetype.title) Voice Profile")
        }
        return String(localized: "Open Voice Profile")
    }

    private var headlineText: String {
        if let profile, isUnlocked {
            return profile.archetype.title
        }
        if isUnlocked && isGenerating {
            return String(localized: "Building...")
        }
        if isUnlocked {
            return String(localized: "Voice Profile")
        }
        return String(localized: "Unlock Your Voice Profile")
    }

    private var subtitleText: String {
        if let profile, isUnlocked {
            return profile.profileBlurb
        }
        if isUnlocked {
            return String(localized: "Analyzing spoken cadence, recurring catchphrases, and workflows on-device.")
        }
        return String(localized: "Your speaking style appears at 5,000 words. A new trait follows every 5,000 words.")
    }

    var body: some View {
        Button(action: onOpen) {
            DashboardInteractiveCard(highlightBorderOnHover: true) {
                HStack(alignment: .center, spacing: 16) {
                    leadingArtwork

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(String(localized: "VOICE PROFILE"))
                                .dashboardFont(size: 9.5, weight: .bold)
                                .tracking(0.8)
                                .foregroundStyle(DashboardPalette.muted)
                                .lineLimit(1)

                            statusPill
                        }

                        HStack(alignment: .center, spacing: 8) {
                            Text(headlineText)
                                .dashboardFont(size: 18, weight: .semibold)
                                .foregroundStyle(DashboardPalette.ink)
                                .lineLimit(1)

                            if isGenerating && profile != nil {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                        }

                        Text(subtitleText)
                            .dashboardFont(size: 12)
                            .foregroundStyle(DashboardPalette.body)
                            .lineSpacing(2)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)

                        ProgressView(value: progressFraction)
                            .progressViewStyle(.linear)
                            .tint(DashboardPalette.rausch)
                            .accessibilityLabel("Voice Profile progress")
                        Text(progressLabel)
                            .dashboardFont(size: 11, weight: .medium)
                            .foregroundStyle(DashboardPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    trailingOpenBadge
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .help(accessibilityPrompt)
        .accessibilityLabel(accessibilityPrompt)
        .accessibilityValue(progressLabel)
    }

    @ViewBuilder
    private var leadingArtwork: some View {
        if let profile, isUnlocked {
            VoiceArchetypeArtwork(archetype: profile.archetype)
                .frame(width: 96, height: 96)
                .scaleEffect(64.0 / 96.0)
                .frame(width: 64, height: 64)
        } else if isUnlocked && isGenerating {
            ZStack {
                Circle()
                    .fill(DashboardPalette.rauschSoft.opacity(0.65))
                    .frame(width: 64, height: 64)
                ProgressView()
                    .controlSize(.small)
            }
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(DashboardPalette.rausch)
                .frame(width: 64, height: 64)
                .background(DashboardPalette.rauschSoft, in: Circle())
        }
    }

    private var progressLabel: String {
        let remaining = DashboardFormatters.number(wordsRemaining)
        if let next = DictationVoiceTrait.next(after: totalWords) {
            return String(localized: "\(next.title) in \(remaining) words")
        }
        return String(localized: "Next update in \(remaining) more words")
    }

    private var statusPill: some View {
        let traits = DictationVoiceTrait.allCases
        let unlocked = traits.filter { totalWords >= $0.threshold }.count
        return DashboardStatusBadge(
            text: String(localized: "\(unlocked) of \(traits.count) traits"),
            style: .neutral
        )
    }

    private var trailingOpenBadge: some View {
        HStack(spacing: 5) {
            if let profile, isUnlocked {
                Image(systemName: profile.archetype.systemSymbol)
                    .dashboardFont(size: 9.5, weight: .bold)
                    .foregroundStyle(DashboardPalette.rausch)
            }
            Text(String(localized: "Voice Profile"))
                .dashboardFont(size: 11, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
                .lineLimit(1)
                .fixedSize()
            Image(systemName: "chevron.right")
                .dashboardFont(size: 8.5, weight: .bold)
                .foregroundStyle(isHovered ? DashboardPalette.rausch : DashboardPalette.muted)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(isHovered ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft)
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(
                isHovered ? DashboardPalette.rausch.opacity(0.45) : DashboardPalette.hairline,
                lineWidth: 1
            )
        )
    }
}

// MARK: - Secondary Right Card 2: Cleanup Impact

struct CleanupImpactTileCard: View {
    let metrics: DictationIntelligenceMetrics
    let s1Enabled: Bool
    let polishProvider: DictationPolishProvider

    private var daemonLabel: String {
        guard s1Enabled else { return String(localized: "Raw") }
        switch polishProvider {
        case .localS1: return String(localized: "Local")
        case .aiDefault: return String(localized: "szcast AI")
        case .ollama: return String(localized: "Ollama")
        case .appleIntelligence: return String(localized: "Apple AI")
        case .groq: return String(localized: "Groq")
        }
    }

    var body: some View {
        DashboardInteractiveCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 6) {
                    Text(String(localized: "CLEANUP IMPACT"))
                        .dashboardFont(size: 9.5, weight: .bold)
                        .tracking(0.7)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Circle()
                            .fill(s1Enabled ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                            .frame(width: 6, height: 6)
                        Text(daemonLabel)
                            .dashboardFont(size: 10, weight: .semibold)
                            .foregroundStyle(DashboardPalette.body)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(DashboardPalette.surfaceSoft)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(DashboardPalette.hairline, lineWidth: 1))
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(DashboardFormatters.number(metrics.fixesCount))
                        .dashboardFont(size: 28, weight: .bold)
                        .tracking(-0.7)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(DashboardPalette.ink)

                    Text(String(localized: "polished"))
                        .dashboardFont(size: 11, weight: .medium)
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                }

                HStack(spacing: 12) {
                    HeroSubMetric(
                        label: String(localized: "FILLERS"),
                        value: DashboardFormatters.number(metrics.fillerWordsPurged)
                    )
                    Spacer(minLength: 0)
                    HeroSubMetric(
                        label: String(localized: "PUNCT"),
                        value: DashboardFormatters.number(metrics.punctuationInserted)
                    )
                    Spacer(minLength: 0)
                    HeroSubMetric(
                        label: String(localized: "EDITS"),
                        value: DashboardFormatters.number(metrics.wordsCorrected)
                    )
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Cleanup impact"))
        .accessibilityValue(
            String(
                localized:
                    """
                    \(metrics.fixesCount) takes polished, \(metrics.fillerWordsPurged) fillers purged, \
                    \(metrics.wordsCorrected) edits
                    """
            )
        )
    }
}
