import AppKit
import AVFoundation
import SwiftUI

// MARK: - Motion & Formatting Helpers

enum DashboardMetricsMotion {
    static let pop = Animation.spring(response: 0.24, dampingFraction: 0.78)
    static let gentle = Animation.easeOut(duration: 0.16)
}

@MainActor
enum DashboardFormatters {
    static let decimal: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    static func number(_ value: Int) -> String {
        decimal.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func duration(_ secs: TimeInterval) -> String {
        if secs < 60 { return String(format: "%.0fs", secs) }
        let mins = Int(secs / 60)
        let rem = Int(secs.truncatingRemainder(dividingBy: 60))
        return "\(mins)m \(rem)s"
    }

    static func relativeTime(from date: Date) -> String {
        relative.localizedString(for: date, relativeTo: Date())
    }
}

enum DashboardTimeWindow: String, CaseIterable, Identifiable {
    case all = "All"
    case fourteenDays = "14D"
    case sevenDays = "7D"

    var id: String { rawValue }

    var cadenceDays: Int {
        switch self {
        case .all: return 14
        case .fourteenDays: return 14
        case .sevenDays: return 7
        }
    }

    var filterDays: Int? {
        switch self {
        case .all: return nil
        case .fourteenDays: return 14
        case .sevenDays: return 7
        }
    }

    var cadenceSubtitle: String {
        switch self {
        case .all, .fourteenDays: return "Daily spoken words over the last 14 days"
        case .sevenDays: return "Daily spoken words over the last 7 days"
        }
    }
}

// MARK: - Main Dashboard View

/// Dictation Intelligence Dashboard uniting tactile editorial clarity with szcast's
/// adaptive desktop chrome, scoped leaf hover states, and precomputed metrics.
struct DictationInsightsDashboardView: View {
    @Environment(DictationCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings

    @State private var selectedWindow: DashboardTimeWindow = .all
    @State private var cachedMetrics: DictationIntelligenceMetrics = .empty
    @State private var cachedLifetimeMetrics: DictationIntelligenceMetrics = .empty
    @State private var cachedLifetimeMutationCount: Int?
    @State private var copiedNotice = false
    @State private var showingClearConfirmation = false
    @State private var showingVoiceProfileSheet = false
    @State private var audioPlayer = DictationAudioPlayer()
    @State private var copyResetTask: Task<Void, Never>?

    private struct MetricsCacheKey: Equatable {
        let mutationCount: Int
        let window: DashboardTimeWindow
    }

    private var cacheKey: MetricsCacheKey {
        MetricsCacheKey(
            mutationCount: coordinator.historyStore.store.mutationCount,
            window: selectedWindow
        )
    }

    private var engineSummary: String {
        let asrName: String
        switch settings.dictationTranscriptionProvider {
        case .local: asrName = settings.dictationModel.variantTitle
        case .cloud: asrName = settings.dictationCloudSpeechProvider.title
        }

        let polishName: String
        if settings.dictationS1Enabled {
            polishName = settings.dictationPolishProvider.shortTitle
        } else {
            polishName = "Raw STT"
        }

        return "\(asrName) · \(polishName)"
    }

    var body: some View {
        _ = settings.appThemePreset
        let vpStore = coordinator.voiceProfileStore
        return GeometryReader { bounds in
            let pairLayout = bounds.size.width >= 750
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                : AnyLayout(VStackLayout(spacing: 16))
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    headerBand
                    TotalWordsHeroCard(metrics: cachedMetrics)

                    VoiceProfileSummaryCard(
                        profile: vpStore.revealedProfile,
                        totalWords: vpStore.totalWords,
                        wordsRemaining: vpStore.wordsRemainingUntilNextUpdate,
                        progressFraction: vpStore.progressFraction,
                        isGenerating: vpStore.isGenerating
                    ) {
                        coordinator.refreshVoiceProfileIfEligible()
                        showingVoiceProfileSheet = true
                    }

                    SpeechCadenceSectionCard(
                        cadence: cachedMetrics.dailyCadence,
                        dailyAverage: cachedMetrics.dailyAverageWords,
                        currentStreak: cachedMetrics.currentStreak,
                        subtitle: selectedWindow.cadenceSubtitle
                    )

                    pairLayout {
                        SpeakingPaceTileCard(metrics: cachedMetrics)
                        CleanupImpactTileCard(
                            metrics: cachedMetrics,
                            s1Enabled: settings.dictationS1Enabled,
                            polishProvider: settings.dictationPolishProvider
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    pairLayout {
                        DesktopWorkflowCard(entries: cachedMetrics.appUsage)
                        RecentTransformationsCard(
                            items: cachedMetrics.recentTransformations,
                            historyStore: coordinator.historyStore,
                            audioPlayer: audioPlayer
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            BundledFontCatalog.registerIfNeeded()
            refreshDashboardData()
        }
        .onChange(of: cacheKey) { _, _ in
            refreshDashboardData()
        }
        .onDisappear {
            copyResetTask?.cancel()
            audioPlayer.stop()
        }
        .confirmationDialog(
            "Clear Dictation Analytics",
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All History", role: .destructive) {
                coordinator.historyStore.clearAll()
                coordinator.voiceProfileStore.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently clear all recorded dictation history and reset intelligence telemetry.")
        }
        .sheet(isPresented: $showingVoiceProfileSheet) {
            DictationVoiceProfileSheet(
                store: coordinator.voiceProfileStore,
                metrics: cachedLifetimeMetrics,
                onRefresh: {
                    coordinator.refreshVoiceProfileIfEligible(force: true)
                }
            )
        }
    }

    private func refreshDashboardData() {
        let mutationCount = coordinator.historyStore.store.mutationCount
        recomputeMetrics(mutationCount: mutationCount)
        let count = coordinator.historyStore.store.totalDictationWordCount()
        coordinator.voiceProfileStore.updateWordCount(count)
        coordinator.refreshVoiceProfileIfEligible()
    }

    private func recomputeMetrics(mutationCount: Int) {
        let store = coordinator.historyStore.store
        let samples = store.dictationAnalyticsSamples(limit: 5_000)
        let recent = store.all(kind: .dictation, limit: 8).map { $0.toHistoryItem() }
        let computed = DictationIntelligenceMetrics.compute(
            from: samples,
            recentItems: recent,
            window: selectedWindow
        )
        let lifetime: DictationIntelligenceMetrics
        if selectedWindow == .all {
            lifetime = computed
            cachedLifetimeMutationCount = mutationCount
        } else if cachedLifetimeMutationCount == mutationCount {
            lifetime = cachedLifetimeMetrics
        } else {
            lifetime = DictationIntelligenceMetrics.compute(
                from: samples,
                recentItems: recent,
                window: .all
            )
            cachedLifetimeMutationCount = mutationCount
        }
        withAnimation(DashboardMetricsMotion.gentle) {
            cachedMetrics = computed
            cachedLifetimeMetrics = lifetime
        }
    }

    // MARK: - Header & Pill Navigation Bar

    private var headerBand: some View {
        HStack(alignment: .center, spacing: 12) {
            EngineStatusChip(isEnabled: settings.dictationEnabled, summary: engineSummary)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    ForEach(DashboardTimeWindow.allCases) { window in
                        TimeWindowPillButton(
                            title: window.rawValue,
                            isSelected: selectedWindow == window
                        ) {
                            selectedWindow = window
                        }
                    }
                }
                .padding(2)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(Capsule())

                hairlineDivider

                RauschActionOrbButton(copiedNotice: copiedNotice) {
                    copyShareSummary()
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(DashboardPalette.surfaceCard)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(DashboardPalette.hairline, lineWidth: 1))
            .fixedSize(horizontal: true, vertical: false)

            CircleOverflowMenuButton {
                showingClearConfirmation = true
            }
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(DashboardPalette.hairline)
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
    }

    private func copyShareSummary() {
        let m = cachedMetrics
        let totalWordsLine = "\(DashboardFormatters.number(m.totalWords)) words across "
            + "\(m.totalItems) takes (\(DashboardFormatters.duration(m.totalDuration)) spoken)"
        let summary = """
        # szcast Dictation Intelligence (\(selectedWindow.rawValue))
        - Pipeline: \(engineSummary)
        - Total Words: \(totalWordsLine)
        - Speaking Pace: \(m.wordsPerMinute > 0 ? "\(m.wordsPerMinute) WPM (\(m.speedMultiplier)x typing pace)" : "Awaiting data")
        - Time Saved: \(m.timeSavedFormatted) vs 45 WPM typing
        - Cleanup Impact: \(m.fixesCount) takes polished (\(m.fillerWordsPurged) fillers purged, \(m.wordsCorrected) edits)
        - Streak: \(m.currentStreak)d active (Best: \(m.longestStreak)d)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary, forType: .string)
        withAnimation(DashboardMetricsMotion.pop) { copiedNotice = true }
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(DashboardMetricsMotion.gentle) { copiedNotice = false }
        }
    }
}
