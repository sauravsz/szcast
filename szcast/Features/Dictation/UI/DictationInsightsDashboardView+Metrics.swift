import AppKit
import AVFoundation
import SwiftUI

// MARK: - Dictation Intelligence Metrics Computation

struct DictationIntelligenceMetrics {
    let totalItems: Int
    let totalWords: Int
    let totalDuration: TimeInterval
    let wordsPerMinute: Int
    let speedMultiplier: String
    let timeSavedFormatted: String
    let fixesCount: Int
    let fillerWordsPurged: Int
    let punctuationInserted: Int
    let wordsCorrected: Int
    let appUsage: [AppWorkflowEntry]
    let currentStreak: Int
    let longestStreak: Int
    let dailyCadence: [DailyVelocityEntry]
    let dailyAverageWords: Int
    let averageSessionDuration: String
    let recentTransformations: [DictationHistoryItem]

    static let empty = DictationIntelligenceMetrics(
        totalItems: 0,
        totalWords: 0,
        totalDuration: 0,
        wordsPerMinute: 0,
        speedMultiplier: "1.0",
        timeSavedFormatted: "<1m",
        fixesCount: 0,
        fillerWordsPurged: 0,
        punctuationInserted: 0,
        wordsCorrected: 0,
        appUsage: [],
        currentStreak: 0,
        longestStreak: 0,
        dailyCadence: [],
        dailyAverageWords: 0,
        averageSessionDuration: "0.0",
        recentTransformations: []
    )

    struct AppWorkflowEntry: Identifiable {
        let id = UUID()
        let name: String
        let bundleID: String?
        let wordCount: Int
        let sessionCount: Int
        let percent: Int
    }

    struct DailyVelocityEntry: Identifiable {
        let id = UUID()
        let date: Date
        let dayLabel: String
        let dateLabel: String
        let wordCount: Int
        let sessionCount: Int
        let isToday: Bool
    }

    private static let fillerTokens: Set<String> = [
        "um", "uh", "er", "ah", "like", "literally", "basically", "actually"
    ]

    private static let punctuationCharacters = CharacterSet(charactersIn: ".,?!;:-—\"'()[]")

    private static let dayAbbreviationFormat = Date.FormatStyle().weekday(.narrow)
    private static let shortDateFormat = Date.FormatStyle().month(.abbreviated).day()

    static func compute(
        from allItems: [DictationHistoryItem],
        window: DashboardTimeWindow = .all
    ) -> DictationIntelligenceMetrics {
        let samples = allItems.map {
            DictationAnalyticsSample(
                id: $0.id,
                createdAt: $0.timestamp,
                duration: $0.duration,
                text: $0.text,
                rawText: $0.rawText,
                appName: $0.appName,
                appBundleID: $0.appBundleID,
                wordCount: $0.wordCount
            )
        }
        return compute(from: samples, recentItems: allItems, window: window)
    }

    static func compute(
        from allSamples: [DictationAnalyticsSample],
        recentItems: [DictationHistoryItem] = [],
        window: DashboardTimeWindow = .all
    ) -> DictationIntelligenceMetrics {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let cutoff = window.filterDays.flatMap {
            calendar.date(byAdding: .day, value: -($0 - 1), to: today)
        }

        let samples: [DictationAnalyticsSample]
        if let cutoff {
            samples = allSamples.filter { $0.createdAt >= cutoff }
        } else {
            samples = allSamples
        }

        let totalItems = samples.count
        let totalWords = samples.reduce(0) { $0 + max(0, $1.wordCount) }
        let totalDuration = samples.reduce(0.0) { $0 + $1.duration }

        // Speech Velocity (Words per minute)
        let validWPMItems = samples.filter { $0.duration >= 0.5 && $0.wordCount > 0 }
        let validWords = validWPMItems.reduce(0) { $0 + $1.wordCount }
        let validDuration = validWPMItems.reduce(0.0) { $0 + $1.duration }
        let wpm: Int
        if validDuration > 1.0 && validWords > 0 {
            let rawWpm = Int(round((Double(validWords) / validDuration) * 60.0))
            wpm = max(10, min(300, rawWpm))
        } else {
            wpm = 0
        }

        let speedMultiplier = wpm > 0 ? String(format: "%.1f", Double(wpm) / 45.0) : "1.0"

        // Time Saved vs 45 WPM baseline
        let timeSavedMinutes = max(0, (Double(totalWords) / 45.0) - (totalDuration / 60.0))
        let timeSavedFormatted: String
        if timeSavedMinutes >= 60 {
            timeSavedFormatted = String(format: "%.1fh", timeSavedMinutes / 60.0)
        } else if timeSavedMinutes >= 1 {
            timeSavedFormatted = String(format: "%.0fm", timeSavedMinutes)
        } else {
            timeSavedFormatted = "<1m"
        }

        let avgSecs = totalItems > 0 ? totalDuration / Double(totalItems) : 0
        let averageSessionDuration = String(format: "%.1f", avgSecs)

        // Neural S1-mini / deterministic normalizations
        var fixesCount = 0
        var fillerWordsPurged = 0
        var punctuationInserted = 0
        var wordsCorrected = 0

        for sample in samples {
            let raw = sample.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            let txt = sample.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty && !txt.isEmpty && raw != txt {
                fixesCount += 1
                let rawWords = raw.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                let cleanWords = txt.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }

                let rawFillers = rawWords.filter { fillerTokens.contains($0) }.count
                let cleanFillers = cleanWords.filter { fillerTokens.contains($0) }.count
                fillerWordsPurged += max(0, rawFillers - cleanFillers)

                let rawPunct = raw.unicodeScalars.filter { punctuationCharacters.contains($0) }.count
                let cleanPunct = txt.unicodeScalars.filter { punctuationCharacters.contains($0) }.count
                punctuationInserted += max(0, cleanPunct - rawPunct)

                let countDiff = abs(rawWords.count - cleanWords.count)
                let changedWords = zip(rawWords, cleanWords).filter { $0 != $1 }.count
                wordsCorrected += max(1, countDiff + changedWords)
            }
        }

        // App workflow breakdown (including per-app session count)
        var appWordMap: [String: (bundleID: String?, words: Int, sessions: Int)] = [:]
        for sample in samples {
            let name: String
            if let appName = sample.appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = appName
            } else {
                name = "System Input"
            }
            let cur = appWordMap[name] ?? (bundleID: sample.appBundleID, words: 0, sessions: 0)
            appWordMap[name] = (
                bundleID: cur.bundleID ?? sample.appBundleID,
                words: cur.words + max(0, sample.wordCount),
                sessions: cur.sessions + 1
            )
        }

        let sortedApps = appWordMap.sorted { $0.value.words > $1.value.words }
        var appUsage: [AppWorkflowEntry] = []
        for entry in sortedApps.prefix(5) {
            let percent = totalWords > 0 ? Int(round(Double(entry.value.words) / Double(totalWords) * 100.0)) : 0
            appUsage.append(AppWorkflowEntry(
                name: entry.key,
                bundleID: entry.value.bundleID,
                wordCount: entry.value.words,
                sessionCount: entry.value.sessions,
                percent: max(1, percent)
            ))
        }

        // Streaks always reflect full lifetime cadence for continuity
        var allDayCounts: [Date: (words: Int, sessions: Int)] = [:]
        for sample in allSamples {
            let day = calendar.startOfDay(for: sample.createdAt)
            let cur = allDayCounts[day] ?? (words: 0, sessions: 0)
            allDayCounts[day] = (words: cur.words + max(0, sample.wordCount), sessions: cur.sessions + 1)
        }

        var currentStreak = 0
        var testDay = today
        if (allDayCounts[testDay]?.words ?? 0) == 0,
           let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
           (allDayCounts[yesterday]?.words ?? 0) > 0 {
            testDay = yesterday
        }
        while (allDayCounts[testDay]?.words ?? 0) > 0 {
            currentStreak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: testDay) else { break }
            testDay = prev
        }

        let sortedDays = allDayCounts.keys.sorted()
        var longestStreak = 0
        var runStreak = 0
        var prevDate: Date?
        for d in sortedDays {
            if let prev = prevDate,
               let nextDay = calendar.date(byAdding: .day, value: 1, to: prev),
               calendar.isDate(d, inSameDayAs: nextDay) {
                runStreak += 1
            } else {
                runStreak = 1
            }
            prevDate = d
            if runStreak > longestStreak { longestStreak = runStreak }
        }
        if currentStreak > longestStreak { longestStreak = currentStreak }

        // Cadence bars over selected window (14 days default, 7 days for 7D)
        let cadenceDays = window.cadenceDays
        let dayAbbrFormatter = dayAbbreviationFormat
        let shortFormatter = shortDateFormat
        var dailyCadence: [DailyVelocityEntry] = []
        var totalWindowWords = 0

        for offset in (0..<cadenceDays).reversed() {
            if let date = calendar.date(byAdding: .day, value: -offset, to: today) {
                let stats = allDayCounts[date] ?? (words: 0, sessions: 0)
                let isToday = offset == 0
                totalWindowWords += stats.words
                dailyCadence.append(DailyVelocityEntry(
                    date: date,
                    dayLabel: isToday ? "Today" : dayAbbrFormatter.format(date),
                    dateLabel: shortFormatter.format(date),
                    wordCount: stats.words,
                    sessionCount: stats.sessions,
                    isToday: isToday
                ))
            }
        }

        let dailyAverageWords = cadenceDays > 0 ? (totalWindowWords / cadenceDays) : 0
        let recentTransformations: [DictationHistoryItem]
        if !recentItems.isEmpty {
            let filteredRecent = cutoff.map { cutoff in
                recentItems.filter { $0.timestamp >= cutoff }
            } ?? recentItems
            recentTransformations = Array(filteredRecent.prefix(3))
        } else {
            recentTransformations = samples.prefix(3).map {
                DictationHistoryItem(
                    id: $0.id,
                    timestamp: $0.createdAt,
                    text: $0.text,
                    rawText: $0.rawText,
                    duration: $0.duration,
                    appName: $0.appName,
                    appBundleID: $0.appBundleID
                )
            }
        }

        return DictationIntelligenceMetrics(
            totalItems: totalItems,
            totalWords: totalWords,
            totalDuration: totalDuration,
            wordsPerMinute: wpm,
            speedMultiplier: speedMultiplier,
            timeSavedFormatted: timeSavedFormatted,
            fixesCount: fixesCount,
            fillerWordsPurged: fillerWordsPurged,
            punctuationInserted: punctuationInserted,
            wordsCorrected: wordsCorrected,
            appUsage: appUsage,
            currentStreak: currentStreak,
            longestStreak: longestStreak,
            dailyCadence: dailyCadence,
            dailyAverageWords: dailyAverageWords,
            averageSessionDuration: averageSessionDuration,
            recentTransformations: recentTransformations
        )
    }
}

// MARK: - Dictation Audio Player

private final class AudioPlayerDelegateBridge: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    let generation: UInt64
    let onFinish: @Sendable (UInt64) -> Void

    init(generation: UInt64, onFinish: @escaping @Sendable (UInt64) -> Void) {
        self.generation = generation
        self.onFinish = onFinish
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish(generation)
    }
}

@MainActor
@Observable
final class DictationAudioPlayer {
    private var player: AVAudioPlayer?
    private var delegateBridge: AudioPlayerDelegateBridge?
    private var playbackGeneration: UInt64 = 0
    private(set) var playingID: UUID?

    func toggle(id: UUID, url: URL) {
        if playingID == id {
            stop()
            return
        }
        stop()
        playbackGeneration &+= 1
        let gen = playbackGeneration
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            let bridge = AudioPlayerDelegateBridge(generation: gen) { [weak self] finishedGen in
                Task { @MainActor [weak self] in
                    guard let self, self.playbackGeneration == finishedGen else { return }
                    self.stop()
                }
            }
            p.delegate = bridge
            p.prepareToPlay()
            guard p.play() else {
                playingID = nil
                return
            }
            delegateBridge = bridge
            player = p
            playingID = id
        } catch {
            delegateBridge = nil
            playingID = nil
        }
    }

    func stop() {
        playbackGeneration &+= 1
        player?.delegate = nil
        player?.stop()
        player = nil
        delegateBridge = nil
        playingID = nil
    }
}
