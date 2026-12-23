import Foundation

/// Lightweight projection of a single dictation session for Voice Profile & Usage analytics.
struct DictationAnalyticsSample: Identifiable, Codable, Sendable, Hashable {
    let id: UUID
    let createdAt: Date
    let duration: TimeInterval
    let text: String
    let rawText: String
    let appName: String?
    let appBundleID: String?
    let wordCount: Int
}

enum DictationVoiceArchetype: String, Codable, CaseIterable, Sendable, Hashable {
    case taskJuggler
    case architect
    case rewriteSpecialist
    case ideaMachine
    case wordsmith
    case speedDemon
    case nightOwl
    case earlyBird

    var title: String {
        switch self {
        case .taskJuggler: return String(localized: "Task Juggler")
        case .architect: return String(localized: "Systems Architect")
        case .rewriteSpecialist: return String(localized: "Rewrite Specialist")
        case .ideaMachine: return String(localized: "Idea Machine")
        case .wordsmith: return String(localized: "Wordsmith")
        case .speedDemon: return String(localized: "Speed Demon")
        case .nightOwl: return String(localized: "Night Owl")
        case .earlyBird: return String(localized: "Dawn Builder")
        }
    }

    var systemSymbol: String {
        switch self {
        case .taskJuggler: return "checklist"
        case .architect: return "terminal"
        case .rewriteSpecialist: return "wand.and.stars"
        case .ideaMachine: return "sparkles"
        case .wordsmith: return "text.quote"
        case .speedDemon: return "bolt.fill"
        case .nightOwl: return "moon.stars.fill"
        case .earlyBird: return "sunrise.fill"
        }
    }
}

enum DictationVoiceGenerationSource: String, Codable, Sendable, Hashable {
    case localGGUF
    case appleIntelligence
    case onDeviceTemplate
}

struct DictationVoiceSignals: Sendable, Equatable {
    let totalWords: Int
    let totalSessions: Int
    let averageWPM: Int
    let archetype: DictationVoiceArchetype
    let catchphrase: String?
    let catchphraseCount: Int
    let mostUsedWord: String?
    let mostUsedWordCount: Int
    let mostCorrectedWord: String?
    let mostCorrectedFrom: String?
    let mostCorrectedCount: Int
    let peakWeekdayIndex: Int      // 1...7 (Calendar weekday)
    let peakHour: Int              // 0...23
    let peakTimeDisplay: String    // e.g. "Wednesday at 11pm"
    let peakAppName: String?
    let peakAppBundleID: String?
    let topicPhrases: [String]     // Safe sanitized noun/gerund phrases (e.g. "managing Obsidian vaults")
    let topApps: [String]
}

struct DictationVoiceProfile: Codable, Sendable, Equatable {
    let createdAt: Date
    var updatedAt: Date
    var wordsAtGeneration: Int
    var nextMilestoneWords: Int
    var archetype: DictationVoiceArchetype
    var profileBlurb: String
    var peakTimeTitle: String
    var peakPlaceBlurb: String
    var peakAppName: String?
    var peakAppBundleID: String?
    var catchphrase: String?
    var catchphraseCount: Int
    var mostUsedWord: String?
    var mostUsedWordCount: Int
    var mostCorrectedWord: String?
    var mostCorrectedFrom: String?
    var mostCorrectedCount: Int
    var topicPhrases: [String]
    var generationSource: DictationVoiceGenerationSource
}

enum DictationVoiceMilestones {
    static let unlockWords = 150
    static let stableWords = 500
    static let hysteresisMargin = 0.15
    private static let steppedThresholds = [150, 500, 1_500, 3_000, 6_000, 10_000]

    static func isEarlyRead(totalWords: Int) -> Bool {
        totalWords >= unlockWords && totalWords < stableWords
    }

    static func nextTarget(afterWords totalWords: Int) -> Int {
        for threshold in steppedThresholds where threshold > totalWords {
            return threshold
        }
        let beyond = max(0, totalWords - 10_000)
        let stepCount = (beyond / 10_000) + 1
        return 10_000 + stepCount * 10_000
    }

    static func previousFloor(forTarget target: Int) -> Int {
        if target <= unlockWords { return 0 }
        if let idx = steppedThresholds.firstIndex(of: target), idx > 0 {
            return steppedThresholds[idx - 1]
        }
        if target > 10_000 {
            return max(10_000, target - 10_000)
        }
        return unlockWords
    }

    static func progressFraction(totalWords: Int, nextTarget: Int) -> Double {
        let floor = previousFloor(forTarget: nextTarget)
        let span = max(1, nextTarget - floor)
        let covered = max(0, totalWords - floor)
        return min(1.0, max(0.02, Double(covered) / Double(span)))
    }

    static func shouldRefresh(totalWords: Int, existingProfile: DictationVoiceProfile?) -> Bool {
        guard totalWords >= unlockWords else { return false }
        guard let existingProfile else { return true }
        return totalWords >= existingProfile.nextMilestoneWords
    }
}
