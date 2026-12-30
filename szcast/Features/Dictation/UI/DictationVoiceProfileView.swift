import AppKit
import SwiftUI

@MainActor
private enum VoiceProfileFormatters {
    static let createdDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    static let decimal: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        return f
    }()

    static func words(_ value: Int) -> String {
        decimal.string(from: NSNumber(value: max(0, value))) ?? "\(value)"
    }
}

struct DictationVoiceProfileSheet: View {
    @Environment(\.dismiss) private var dismiss

    let store: DictationVoiceProfileStore
    let metrics: DictationIntelligenceMetrics
    let onRefresh: () -> Void

    @State private var showingShareSheet = false

    private var subtitleText: String {
        if let profile = store.revealedProfile {
            let wordStr = VoiceProfileFormatters.words(store.totalWords)
            return String(localized: "\(profile.archetype.title) · \(wordStr) dictated words")
        }
        let wordsDone = VoiceProfileFormatters.words(store.totalWords)
        let unlockGoal = VoiceProfileFormatters.words(DictationVoiceMilestones.unlockWords)
        return String(localized: "\(wordsDone) / \(unlockGoal) dictated words")
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(DashboardPalette.hairline)
                .frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    DictationVoiceProfileSection(
                        profile: store.revealedProfile,
                        totalWords: store.totalWords,
                        isGenerating: store.isGenerating,
                        nextMilestoneTarget: store.nextMilestoneTarget,
                        wordsRemaining: store.wordsRemainingUntilNextUpdate,
                        progressFraction: store.progressFraction,
                        showsPrivacyFooter: false,
                        onRegenerate: onRefresh
                    )

                    VoiceSpeakingRhythmCard(metrics: metrics)

                    VoiceProfilePrivacyFooter()
                }
                .padding(20)
            }
        }
        .background(DashboardPalette.canvas)
        .frame(
            minWidth: 700,
            idealWidth: 740,
            maxWidth: 780,
            minHeight: 580,
            idealHeight: 670,
            maxHeight: 740
        )
        .environment(\.settingsFontFamily, BundledFontCatalog.plusJakartaSans)
        .onAppear {
            BundledFontCatalog.registerIfNeeded()
        }
        .sheet(isPresented: $showingShareSheet) {
            if let profile = store.revealedProfile {
                DictationVoiceShareSheet(profile: profile)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Voice Profile"))
                    .dashboardJakartaFont(size: 17, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)

                Text(subtitleText)
                    .dashboardJakartaFont(size: 11.5)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if store.isUnlocked {
                DashboardCircleIconButton(
                    systemImage: "arrow.clockwise",
                    helpText: String(localized: "Refresh Voice Profile"),
                    disabled: store.isGenerating,
                    action: onRefresh
                )
            }

            if store.revealedProfile != nil {
                VoiceProfileShareStampButton {
                    showingShareSheet = true
                }
            }

            DashboardSecondaryPillButton(String(localized: "Done")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

private struct VoiceSpeakingRhythmCard: View {
    let metrics: DictationIntelligenceMetrics

    var body: some View {
        SettingsInteractiveCard(isActive: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(String(localized: "SPEAKING RHYTHM & WORKFLOW"))
                        .dashboardJakartaFont(size: 9.5, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(DashboardPalette.muted)

                    Spacer(minLength: 8)

                    let takesText = metrics.totalItems > 0
                        ? String(localized: "\(metrics.totalItems) takes")
                        : String(localized: "Ready")
                    Text(takesText)
                        .dashboardJakartaFont(size: 10, weight: .semibold)
                        .foregroundStyle(DashboardPalette.body)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DashboardPalette.surfaceSoft)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(DashboardPalette.hairline, lineWidth: 1))
                }

                HStack(spacing: 10) {
                    RhythmStatTile(
                        label: String(localized: "PACE"),
                        value: metrics.wordsPerMinute > 0 ? "\(metrics.wordsPerMinute) WPM" : "—",
                        detail: metrics.wordsPerMinute > 0
                            ? String(localized: "\(metrics.speedMultiplier)x typing pace")
                            : String(localized: "Awaiting sample")
                    )

                    RhythmStatTile(
                        label: String(localized: "AVG TAKE"),
                        value: metrics.totalItems > 0 ? "\(metrics.averageSessionDuration)s" : "—",
                        detail: metrics.totalItems > 0
                            ? String(localized: "\(metrics.dailyAverageWords) w/day avg")
                            : String(localized: "No takes yet")
                    )

                    RhythmStatTile(
                        label: String(localized: "POLISHED"),
                        value: VoiceProfileFormatters.words(metrics.fixesCount),
                        detail: String(localized: "\(metrics.fillerWordsPurged) fillers · \(metrics.wordsCorrected) edits")
                    )

                    RhythmStatTile(
                        label: String(localized: "STREAK"),
                        value: "\(metrics.currentStreak)d",
                        detail: String(localized: "Best \(metrics.longestStreak)d")
                    )
                }

                if !metrics.appUsage.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "TOP APPS"))
                            .dashboardJakartaFont(size: 9.5, weight: .bold)
                            .tracking(0.8)
                            .foregroundStyle(DashboardPalette.muted)

                        HStack(spacing: 8) {
                            ForEach(Array(metrics.appUsage.prefix(3))) { entry in
                                HStack(spacing: 7) {
                                    DictationAppIconView(
                                        bundleID: entry.bundleID,
                                        fallbackName: entry.name
                                    )
                                    .frame(width: 16, height: 16)
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                                    Text(entry.name)
                                        .dashboardJakartaFont(size: 11.5, weight: .medium)
                                        .foregroundStyle(DashboardPalette.ink)
                                        .lineLimit(1)

                                    Spacer(minLength: 4)

                                    Text("\(entry.percent)%")
                                        .dashboardJakartaFont(size: 11, weight: .semibold)
                                        .foregroundStyle(DashboardPalette.rausch)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity)
                                .background(DashboardPalette.surfaceSoft)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(DashboardPalette.hairline, lineWidth: 1)
                                )
                            }
                        }
                    }
                }
            }
            .padding(2)
        }
    }
}

private struct RhythmStatTile: View {
    let label: String
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .dashboardJakartaFont(size: 9, weight: .bold)
                .tracking(0.6)
                .foregroundStyle(DashboardPalette.muted)
                .lineLimit(1)

            Text(value)
                .dashboardJakartaFont(size: 16, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
                .lineLimit(1)

            Text(detail)
                .dashboardJakartaFont(size: 10.5)
                .foregroundStyle(DashboardPalette.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DashboardPalette.surfaceSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(DashboardPalette.hairline, lineWidth: 1)
        )
    }
}

private struct VoiceProfilePrivacyFooter: View {
    var body: some View {
        Text(
            String(
                localized: "Your dictations are private and only stored locally. Never shared outside this Mac."
            )
        )
        .font(DashboardFonts.plusJakartaSans(size: 11, weight: .regular).italic())
        .foregroundStyle(DashboardPalette.mutedSoft)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 2)
    }
}

struct DictationVoiceProfileSection: View {
    let profile: DictationVoiceProfile?
    let totalWords: Int
    let isGenerating: Bool
    let nextMilestoneTarget: Int
    let wordsRemaining: Int
    let progressFraction: Double
    var showsPrivacyFooter: Bool = true
    let onRegenerate: () -> Void

    @State private var showMilestonePopover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            milestoneProgressBanner

            if let profile, totalWords >= DictationVoiceMilestones.unlockWords {
                unlockedGrid(for: profile)
            } else if totalWords >= DictationVoiceMilestones.unlockWords {
                if isGenerating {
                    generatingPlaceholderCard
                } else {
                    Button("Retry Voice Profile", action: onRegenerate)
                }
            } else {
                lockedUnlockCard
            }

            if DictationVoiceTrait.next(after: totalWords) != nil {
                SettingsInteractiveCard(isActive: false) {
                    VStack(spacing: 12) {
                        ForEach(DictationVoiceTrait.allCases, id: \.rawValue) { trait in
                            if totalWords < trait.threshold {
                                HStack {
                                    Label(trait.title, systemImage: "lock")
                                    Spacer()
                                    let target = VoiceProfileFormatters.words(trait.threshold)
                                    Text(String(localized: "\(target) words"))
                                        .monospacedDigit()
                                }
                                .dashboardJakartaFont(size: 12, weight: .medium)
                                .foregroundStyle(DashboardPalette.muted)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            }

            if showsPrivacyFooter {
                VoiceProfilePrivacyFooter()
            }
        }
    }

    // MARK: - Milestone Progress Banner

    private var milestoneProgressBanner: some View {
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DashboardPalette.surfaceSoft)
                        .frame(height: 5)
                    Capsule()
                        .fill(DashboardPalette.rausch)
                        .frame(
                            width: geo.size.width * CGFloat(progressFraction),
                            height: 5
                        )
                        .animation(.easeOut(duration: 0.3), value: progressFraction)
                }
            }
            .frame(height: 5)

            HStack(spacing: 8) {
                let wordsDone = VoiceProfileFormatters.words(totalWords)
                let target = VoiceProfileFormatters.words(nextMilestoneTarget)
                Text(String(localized: "\(wordsDone) / \(target) dictated words"))
                    .dashboardJakartaFont(size: 11, weight: .medium)
                    .foregroundStyle(DashboardPalette.muted)

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    let remStr = VoiceProfileFormatters.words(wordsRemaining)
                    if let next = DictationVoiceTrait.next(after: totalWords) {
                        Text(String(localized: "\(next.title) in \(remStr) words"))
                            .dashboardJakartaFont(size: 11, weight: .medium)
                            .foregroundStyle(DashboardPalette.muted)
                    } else {
                        Text(String(localized: "Next update in \(remStr) more words"))
                            .dashboardJakartaFont(size: 11, weight: .medium)
                            .foregroundStyle(DashboardPalette.muted)
                    }

                    Button {
                        showMilestonePopover.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .dashboardJakartaFont(size: 12, weight: .medium)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "How Your Voice refreshes"))
                    .accessibilityLabel(String(localized: "How Your Voice refreshes"))
                    .popover(isPresented: $showMilestonePopover, arrowEdge: .bottom) {
                        milestoneInfoPopover
                    }
                }
            }
        }
    }

    private var milestoneInfoPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Local Voice Milestones"))
                .dashboardJakartaFont(size: 12.5, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            Text(
                String(
                    localized: """
                    Your first trait appears at 5,000 dictated words. Each additional 5,000 words reveals \
                    another trait. Once all six are visible, your profile refreshes every 5,000 words.
                    """
                )
            )
            .dashboardJakartaFont(size: 11)
            .foregroundStyle(DashboardPalette.body)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                let targetStr = VoiceProfileFormatters.words(nextMilestoneTarget)
                Text(String(localized: "Current target: \(targetStr) words"))
                    .dashboardJakartaFont(size: 10.5, weight: .medium)
                    .foregroundStyle(DashboardPalette.muted)

                Spacer()

                if totalWords >= DictationVoiceMilestones.unlockWords {
                    Button {
                        showMilestonePopover = false
                        onRegenerate()
                    } label: {
                        let btnTitle = isGenerating
                            ? String(localized: "Updating...")
                            : String(localized: "Refresh Now")
                        Text(btnTitle)
                            .dashboardJakartaFont(size: 11, weight: .semibold)
                    }
                    .disabled(isGenerating)
                }
            }
        }
        .padding(14)
        .frame(width: 280)
        .background(DashboardPalette.surfaceCard)
    }

    // MARK: - Unlocked Profile Layout

    @ViewBuilder
    private func unlockedGrid(for profile: DictationVoiceProfile) -> some View {
        VoiceProfileHeroCard(
            profile: profile,
            isGenerating: isGenerating,
            maskPersonalWords: false
        )

        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 12) {
                if totalWords >= DictationVoiceTrait.catchphrase.threshold {
                    VoiceSignalMicroCard(
                        label: String(localized: "CATCHPHRASE"),
                        value: profile.catchphrase ?? String(localized: "Still emerging"),
                        secondary: profile.catchphraseCount >= 2 ? "\(profile.catchphraseCount)x" : nil,
                        isPlaceholder: profile.catchphrase == nil,
                        isMasked: false
                    )
                }
                if totalWords >= DictationVoiceTrait.vocabulary.threshold {
                    VoiceSignalMicroCard(
                        label: String(localized: "MOST USED WORD"),
                        value: profile.mostUsedWord ?? String(localized: "Building vocabulary"),
                        secondary: profile.mostUsedWordCount >= 2 ? "\(profile.mostUsedWordCount)x" : nil,
                        isPlaceholder: profile.mostUsedWord == nil,
                        isMasked: false
                    )
                }
                if totalWords >= DictationVoiceTrait.corrections.threshold {
                    VoiceSignalMicroCard(
                        label: String(localized: "MOST CORRECTED WORD"),
                        value: profile.mostCorrectedWord ?? String(localized: "No edits tracked yet"),
                        secondary: correctedBadgeText(for: profile),
                        isPlaceholder: profile.mostCorrectedWord == nil,
                        isMasked: false
                    )
                }
            }
            .frame(maxWidth: .infinity)

            if totalWords >= DictationVoiceTrait.peakActivity.threshold {
                VoicePeakTimePlaceCard(profile: profile)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func correctedBadgeText(for profile: DictationVoiceProfile) -> String? {
        guard profile.mostCorrectedWord != nil else { return nil }
        if let rawFrom = profile.mostCorrectedFrom, !rawFrom.isEmpty {
            return String(localized: "from \(rawFrom)")
        }
        return profile.mostCorrectedCount >= 2 ? "\(profile.mostCorrectedCount)x" : nil
    }

    // MARK: - Locked & Generating States

    private var generatingPlaceholderCard: some View {
        SettingsInteractiveCard(isActive: false) {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "Building your Voice Profile locally..."))
                        .dashboardJakartaFont(size: 14, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        String(
                            localized: """
                            Analyzing spoken cadence, recurring catchphrases, and workflows on-device.
                            """
                        )
                    )
                    .dashboardJakartaFont(size: 11.5)
                    .foregroundStyle(DashboardPalette.muted)
                }
                Spacer()
            }
            .padding(.vertical, 12)
        }
    }

    private var lockedUnlockCard: some View {
        SettingsInteractiveCard(isActive: false) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "Unlock Your Voice Profile"))
                        .dashboardJakartaFont(size: 26, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)

                    Text(String(localized: "MILESTONE PROGRESS"))
                        .dashboardJakartaFont(size: 9.5, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(DashboardPalette.muted)

                    let remStr = VoiceProfileFormatters.words(wordsRemaining)
                    Text(String(localized: "Dictate \(remStr) more words to reveal your speaking style."))
                    .dashboardJakartaFont(size: 13)
                    .foregroundStyle(DashboardPalette.body)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                VoiceArchetypeArtwork(archetype: .taskJuggler)
                    .frame(width: 106, height: 106)
                    .opacity(0.85)
            }
            .padding(6)
        }
    }
}

// MARK: - Editorial Hero & Signal Cards

struct VoiceProfileHeroCard: View {
    let profile: DictationVoiceProfile
    var isGenerating: Bool = false
    var maskPersonalWords: Bool = false

    private var sourceLabel: String {
        switch profile.generationSource {
        case .localGGUF:
            return String(localized: "Crafted by Local Model")
        case .appleIntelligence:
            return String(localized: "Crafted by Apple Intelligence")
        case .onDeviceTemplate:
            return String(localized: "Computed On-Device")
        }
    }

    var body: some View {
        SettingsInteractiveCard(isActive: false) {
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(profile.archetype.title)
                            .dashboardJakartaFont(size: 28, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                            .lineLimit(1)

                        if isGenerating {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(String(localized: "VOICE PROFILE"))
                            .dashboardJakartaFont(size: 9.5, weight: .bold)
                            .tracking(0.8)
                            .foregroundStyle(DashboardPalette.muted)

                        DashboardStatusBadge(text: sourceLabel, style: .neutral)
                    }

                    Text(profile.profileBlurb)
                        .dashboardJakartaFont(size: 13.5)
                        .foregroundStyle(DashboardPalette.body)
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .blur(radius: maskPersonalWords ? 4 : 0)
                        .animation(.easeOut(duration: 0.16), value: maskPersonalWords)
                }

                Spacer(minLength: 10)

                VoiceArchetypeArtwork(archetype: profile.archetype)
                    .frame(width: 112, height: 112)
            }
            .padding(6)
        }
    }
}

struct VoiceSignalMicroCard: View {
    let label: String
    let value: String
    var secondary: String?
    var isPlaceholder: Bool = false
    var isMasked: Bool = false

    var body: some View {
        SettingsInteractiveCard(isActive: false) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(value)
                        .dashboardJakartaFont(size: 22, weight: .semibold)
                        .foregroundStyle(isPlaceholder ? DashboardPalette.muted : DashboardPalette.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .blur(radius: isMasked && !isPlaceholder ? 7 : 0)
                        .animation(.easeOut(duration: 0.16), value: isMasked)

                    Spacer(minLength: 6)

                    if let secondary, !secondary.isEmpty {
                        Text(secondary)
                            .dashboardJakartaFont(size: 10.5, weight: .medium)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1)
                            .blur(radius: isMasked && !isPlaceholder ? 5 : 0)
                    }
                }

                Text(label)
                    .dashboardJakartaFont(size: 9.5, weight: .bold)
                    .tracking(0.8)
                    .foregroundStyle(DashboardPalette.muted)
            }
            .padding(2)
        }
    }
}

struct VoicePeakTimePlaceCard: View {
    let profile: DictationVoiceProfile

    var body: some View {
        SettingsInteractiveCard(isActive: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    peakAppBadge
                    Spacer()
                    if let appName = profile.peakAppName, !appName.isEmpty {
                        DashboardStatusBadge(text: appName, style: .neutral)
                    }
                }

                Text(profile.peakTimeTitle)
                    .dashboardJakartaFont(size: 26, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Text(String(localized: "YOUR PEAK TIME & PLACE"))
                    .dashboardJakartaFont(size: 9.5, weight: .bold)
                    .tracking(0.8)
                    .foregroundStyle(DashboardPalette.muted)

                if !profile.peakPlaceBlurb.isEmpty {
                    Text(profile.peakPlaceBlurb)
                        .dashboardJakartaFont(size: 13.5)
                        .foregroundStyle(DashboardPalette.body)
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if !profile.topicPhrases.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(profile.topicPhrases.prefix(3), id: \.self) { phrase in
                            Text(phrase)
                                .dashboardJakartaFont(size: 10, weight: .medium)
                                .foregroundStyle(DashboardPalette.muted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(DashboardPalette.surfaceSoft)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule().stroke(DashboardPalette.hairline, lineWidth: 1)
                                )
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(4)
        }
    }

    @ViewBuilder
    private var peakAppBadge: some View {
        let appIcon: NSImage? = {
            guard let bundleID = profile.peakAppBundleID,
                  let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            else { return nil }
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }()

        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DashboardPalette.surfaceSoft)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(DashboardPalette.hairline, lineWidth: 1)
                )

            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "globe")
                    .dashboardJakartaFont(size: 15, weight: .medium)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
        .frame(width: 38, height: 38)
    }
}

// MARK: - Editorial Vector Archetype Spot Illustrations

struct VoiceArchetypeArtwork: View {
    let archetype: DictationVoiceArchetype

    var body: some View {
        ZStack {
            Circle()
                .fill(DashboardPalette.rauschSoft.opacity(0.65))
                .frame(width: 96, height: 96)

            switch archetype {
            case .taskJuggler:
                taskJugglerIllustration
            case .architect:
                architectIllustration
            case .rewriteSpecialist:
                rewriteIllustration
            case .ideaMachine:
                ideaIllustration
            case .wordsmith:
                wordsmithIllustration
            case .speedDemon:
                speedIllustration
            case .nightOwl:
                nightOwlIllustration
            case .earlyBird:
                earlyBirdIllustration
            }
        }
    }

    private var taskJugglerIllustration: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 0.97, green: 0.95, blue: 0.90))
                .frame(width: 56, height: 68)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.black.opacity(0.18), lineWidth: 1)
                )
                .rotationEffect(.degrees(-14))
                .offset(x: -6, y: 2)

            VStack(alignment: .leading, spacing: 6) {
                checklistLine(color: Color(red: 0.12, green: 0.62, blue: 0.42), width: 28)
                checklistLine(color: Color(red: 0.12, green: 0.62, blue: 0.42), width: 24)
                checklistLine(color: DashboardPalette.rausch, width: 20)
            }
            .rotationEffect(.degrees(-14))
            .offset(x: -6, y: 2)

            Circle()
                .fill(DashboardPalette.rausch)
                .frame(width: 26, height: 26)
                .overlay(
                    Image(systemName: "checkmark")
                        .dashboardJakartaFont(size: 12, weight: .bold)
                        .foregroundStyle(.white)
                )
                .offset(x: 24, y: 22)

            Image(systemName: "pencil")
                .dashboardJakartaFont(size: 20, weight: .semibold)
                .foregroundStyle(DashboardPalette.rawAmber)
                .rotationEffect(.degrees(18))
                .offset(x: 22, y: -26)
        }
    }

    private func checklistLine(color: Color, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Capsule()
                .fill(Color.black.opacity(0.65))
                .frame(width: width, height: 3)
        }
    }

    private var architectIllustration: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DashboardPalette.rausch.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .frame(width: 68, height: 68)
                .rotationEffect(.degrees(8))

            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    nodePill
                    nodePill
                }
                nodePill
            }

            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .dashboardJakartaFont(size: 16, weight: .bold)
                .foregroundStyle(DashboardPalette.ink)
                .offset(y: -2)
        }
    }

    private var nodePill: some View {
        Circle()
            .fill(DashboardPalette.rausch)
            .frame(width: 12, height: 12)
            .overlay(Circle().stroke(DashboardPalette.surfaceCard, lineWidth: 2))
    }

    private var rewriteIllustration: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 0.97, green: 0.95, blue: 0.90))
                .frame(width: 58, height: 66)
                .rotationEffect(.degrees(-8))

            Text("Aa")
                .dashboardJakartaFont(size: 22, weight: .semibold)
                .foregroundStyle(Color.black.opacity(0.8))
                .offset(x: -4, y: -2)

            Image(systemName: "wand.and.stars")
                .dashboardJakartaFont(size: 22, weight: .semibold)
                .foregroundStyle(DashboardPalette.rausch)
                .offset(x: 24, y: 20)
        }
    }

    private var ideaIllustration: some View {
        ZStack {
            Circle()
                .stroke(DashboardPalette.rawAmber.opacity(0.35), lineWidth: 1.5)
                .frame(width: 72, height: 72)

            Image(systemName: "lightbulb.max.fill")
                .dashboardJakartaFont(size: 36, weight: .regular)
                .foregroundStyle(DashboardPalette.rawAmber)

            Image(systemName: "sparkles")
                .dashboardJakartaFont(size: 16, weight: .bold)
                .foregroundStyle(DashboardPalette.rausch)
                .offset(x: 24, y: -22)
        }
    }

    private var wordsmithIllustration: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 0.96, green: 0.94, blue: 0.89))
                .frame(width: 66, height: 54)
                .rotationEffect(.degrees(-5))

            Image(systemName: "book.pages.fill")
                .dashboardJakartaFont(size: 32, weight: .medium)
                .foregroundStyle(DashboardPalette.rausch)
        }
    }

    private var speedIllustration: some View {
        ZStack {
            VStack(spacing: 6) {
                Capsule().fill(DashboardPalette.rausch.opacity(0.35)).frame(width: 48, height: 3)
                Capsule().fill(DashboardPalette.rausch.opacity(0.55)).frame(width: 62, height: 3)
                Capsule().fill(DashboardPalette.rausch.opacity(0.35)).frame(width: 42, height: 3)
            }
            .offset(x: -8)

            Image(systemName: "bolt.fill")
                .dashboardJakartaFont(size: 36, weight: .bold)
                .foregroundStyle(DashboardPalette.rausch)
                .offset(x: 10)
        }
    }

    private var nightOwlIllustration: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.16, green: 0.17, blue: 0.28))
                .frame(width: 76, height: 76)

            Image(systemName: "moon.stars.fill")
                .dashboardJakartaFont(size: 34, weight: .regular)
                .foregroundStyle(DashboardPalette.rawAmber)
        }
    }

    private var earlyBirdIllustration: some View {
        ZStack {
            Image(systemName: "sunrise.fill")
                .dashboardJakartaFont(size: 38, weight: .regular)
                .foregroundStyle(DashboardPalette.activeFlame)
        }
    }
}
