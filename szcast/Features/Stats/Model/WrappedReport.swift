import Foundation

struct WrappedTopItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let metric: String
    let share: Double
}

struct WrappedMonthCount: Identifiable, Equatable, Sendable {
    let id: Int
    let label: String
    let words: Int
}

/// Annual usage recap built strictly from real local data stored on this Mac.
struct WrappedReport: Equatable, Sendable {
    static let typingBaselineWPM = 45.0

    let year: Int
    let dictationWords: Int
    let dictationTakes: Int
    let dictationMinutes: Double
    let averageWPM: Int
    let peakWPM: Int
    let timeSavedMinutes: Int
    let longestStreakDays: Int
    let activeDays: Int
    let busiestMonth: String
    let peakHourLabel: String
    let monthlyWords: [WrappedMonthCount]
    let topDictationApps: [WrappedTopItem]
    let topLauncherItems: [WrappedTopItem]
    let launcherTrackedItems: Int
    let notesCount: Int
    let snippetsCount: Int
    let clipboardCachedCount: Int
    let personaTitle: String
    let personaTagline: String

    var hasActivity: Bool {
        dictationTakes > 0 || launcherTrackedItems > 0 || notesCount > 0 || snippetsCount > 0
    }

    var formattedTimeSaved: String {
        if timeSavedMinutes >= 60 {
            let hours = timeSavedMinutes / 60
            let mins = timeSavedMinutes % 60
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(max(0, timeSavedMinutes))m"
    }

    static func build(
        year: Int = 2026,
        dictationItems: [DictationHistoryItem],
        launcherVisits: [String: LauncherVisit],
        launcherNames: [String: String],
        notesCount: Int,
        snippetsCount: Int,
        clipboardCachedCount: Int,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> WrappedReport {
        let yearItems = dictationItems.filter {
            calendar.component(.year, from: $0.timestamp) == year
        }

        let totalWords = yearItems.reduce(0) { $0 + max(0, $1.wordCount) }
        let totalDuration = yearItems.reduce(0.0) { $0 + max(0, $1.duration) }
        let totalMinutes = totalDuration / 60.0
        let avgWPM: Int =
            totalDuration >= 5.0
            ? Int((Double(totalWords) / totalMinutes).rounded())
            : 0

        let peakWPM = yearItems.compactMap { item -> Int? in
            guard item.duration >= 3.0, item.wordCount >= 6 else { return nil }
            let wpm = Double(item.wordCount) / (item.duration / 60.0)
            guard wpm <= 320 else { return nil }
            return Int(wpm.rounded())
        }.max() ?? avgWPM

        let typingMinutes = Double(totalWords) / typingBaselineWPM
        let savedMinutes = max(0, Int((typingMinutes - totalMinutes).rounded()))

        // Active days & longest streak
        var daySet = Set<Date>()
        var monthTotals = [Int: Int]()
        var hourTotals = [Int: Int]()
        var appWords = [String: Int]()

        for item in yearItems {
            let day = calendar.startOfDay(for: item.timestamp)
            daySet.insert(day)
            let month = calendar.component(.month, from: item.timestamp)
            monthTotals[month, default: 0] += max(0, item.wordCount)
            let hour = calendar.component(.hour, from: item.timestamp)
            hourTotals[hour, default: 0] += max(0, item.wordCount)
            let app = (item.appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !app.isEmpty {
                appWords[app, default: 0] += max(0, item.wordCount)
            }
        }

        let sortedDays = daySet.sorted()
        var bestStreak = 0
        var run = 0
        var previous: Date?
        for day in sortedDays {
            if let prev = previous,
                let next = calendar.date(byAdding: .day, value: 1, to: prev),
                calendar.isDate(next, inSameDayAs: day)
            {
                run += 1
            } else {
                run = 1
            }
            bestStreak = max(bestStreak, run)
            previous = day
        }

        let symbols = calendar.shortMonthSymbols
        let monthlySeries: [WrappedMonthCount] = (1...12).map { month in
            let label = symbols.indices.contains(month - 1) ? symbols[month - 1] : "\(month)"
            return WrappedMonthCount(id: month, label: label, words: monthTotals[month] ?? 0)
        }
        let busiestMonthEntry = monthlySeries.max { $0.words < $1.words }
        let busiestMonth =
            (busiestMonthEntry?.words ?? 0) > 0 ? (busiestMonthEntry?.label ?? "—") : "—"

        let peakHour = hourTotals.max { $0.value < $1.value }?.key
        let peakHourLabel: String = {
            guard let peakHour else { return "—" }
            let period = peakHour < 12 ? "AM" : "PM"
            let display = peakHour % 12 == 0 ? 12 : peakHour % 12
            return "\(display) \(period)"
        }()

        let maxAppWords = max(1, appWords.values.max() ?? 1)
        let topApps = appWords
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5)
            .map { name, words in
                WrappedTopItem(
                    id: name,
                    title: name,
                    metric: "\(words.formatted()) words",
                    share: Double(words) / Double(maxAppWords))
            }

        let scoredLauncher: [(key: String, title: String, score: Double)] = launcherVisits.compactMap {
            key, visit in
            guard calendar.component(.year, from: visit.openedAt) == year else { return nil }
            let score = LauncherRankingStore.frecency(anchor: visit.anchor, at: now)
            let resolved = launcherNames[key] ?? fallbackName(for: key)
            return (key, resolved, score)
        }.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 { return lhs.score > rhs.score }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        let maxScore = max(1.0, scoredLauncher.first?.score ?? 1.0)
        let topLauncher = scoredLauncher.prefix(5).map { entry in
            WrappedTopItem(
                id: entry.key,
                title: entry.title,
                metric: "\(Int(entry.score.rounded())) pts",
                share: entry.score / maxScore)
        }

        let persona = classifyPersona(
            words: totalWords,
            takes: yearItems.count,
            avgWPM: avgWPM,
            notesCount: notesCount,
            snippetsCount: snippetsCount,
            launcherCount: scoredLauncher.count)

        return WrappedReport(
            year: year,
            dictationWords: totalWords,
            dictationTakes: yearItems.count,
            dictationMinutes: totalMinutes,
            averageWPM: avgWPM,
            peakWPM: peakWPM,
            timeSavedMinutes: savedMinutes,
            longestStreakDays: bestStreak,
            activeDays: daySet.count,
            busiestMonth: busiestMonth,
            peakHourLabel: peakHourLabel,
            monthlyWords: monthlySeries,
            topDictationApps: topApps,
            topLauncherItems: topLauncher,
            launcherTrackedItems: scoredLauncher.count,
            notesCount: notesCount,
            snippetsCount: snippetsCount,
            clipboardCachedCount: clipboardCachedCount,
            personaTitle: persona.title,
            personaTagline: persona.tagline)
    }

    private static func fallbackName(for key: String) -> String {
        if let tail = key.split(separator: ":").last, !tail.isEmpty {
            return String(tail)
                .replacingOccurrences(of: "-", with: " ")
                .capitalized
        }
        return URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
    }

    private static func classifyPersona(
        words: Int,
        takes: Int,
        avgWPM: Int,
        notesCount: Int,
        snippetsCount: Int,
        launcherCount: Int
    ) -> (title: String, tagline: String) {
        if words >= 10_000 && avgWPM >= 120 {
            return ("Rapid Thinker", "High-speed voice output across the year.")
        }
        if words >= 5_000 {
            return ("Voice-First Builder", "Thousands of words captured without typing.")
        }
        if snippetsCount >= 20 && launcherCount >= 10 {
            return ("Shortcut Operator", "Built for zero-friction repetition.")
        }
        if notesCount >= 15 {
            return ("Quiet Archivist", "Steady notes and local knowledge capture.")
        }
        if takes > 0 || launcherCount > 0 || notesCount > 0 || snippetsCount > 0 {
            return ("Momentum Starter", "Early signal collected locally on this Mac.")
        }
        return ("Fresh Slate", "Use szcast in 2026 to fill your recap.")
    }
}
