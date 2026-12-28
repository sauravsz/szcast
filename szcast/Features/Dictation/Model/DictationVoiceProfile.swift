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

enum DictationVoiceTrait: Int, CaseIterable, Sendable {
    case archetype = 1
    case catchphrase
    case vocabulary
    case corrections
    case peakActivity
    case topics

    var threshold: Int { rawValue * DictationVoiceMilestones.unlockWords }

    var title: String {
        switch self {
        case .archetype: String(localized: "Speaking style")
        case .catchphrase: String(localized: "Catchphrase")
        case .vocabulary: String(localized: "Most used word")
        case .corrections: String(localized: "Most corrected word")
        case .peakActivity: String(localized: "Peak time and app")
        case .topics: String(localized: "Recurring topics")
        }
    }

    static func next(after words: Int) -> Self? {
        allCases.first { words < $0.threshold }
    }
}

extension DictationVoiceProfile {
    /// Both the live profile and its share image use this projection. Generated prose
    /// can mention several signals at once, so keep it out until the final reveal.
    func revealed(at words: Int) -> Self? {
        guard words >= DictationVoiceTrait.archetype.threshold else { return nil }
        var result = self
        if words < DictationVoiceTrait.catchphrase.threshold {
            result.catchphrase = nil
            result.catchphraseCount = 0
        }
        if words < DictationVoiceTrait.vocabulary.threshold {
            result.mostUsedWord = nil
            result.mostUsedWordCount = 0
        }
        if words < DictationVoiceTrait.corrections.threshold {
            result.mostCorrectedWord = nil
            result.mostCorrectedFrom = nil
            result.mostCorrectedCount = 0
        }
        if words < DictationVoiceTrait.peakActivity.threshold {
            result.peakTimeTitle = ""
            result.peakAppName = nil
            result.peakAppBundleID = nil
        }
        if words < DictationVoiceTrait.topics.threshold {
            result.topicPhrases = []
            result.peakPlaceBlurb = ""
            result.profileBlurb = archetype.summary
        }
        return result
    }
}

private extension DictationVoiceArchetype {
    var summary: String {
        switch self {
        case .taskJuggler: String(localized: "You move between tasks in short bursts of dictation.")
        case .architect: String(localized: "You use dictation to work through technical ideas.")
        case .rewriteSpecialist: String(localized: "You refine your wording as you go.")
        case .ideaMachine: String(localized: "You capture ideas in quick, frequent takes.")
        case .wordsmith: String(localized: "You tend to develop a thought in one long take.")
        case .speedDemon: String(localized: "You speak at a brisk pace.")
        case .nightOwl: String(localized: "You tend to dictate later in the day.")
        case .earlyBird: String(localized: "You tend to dictate early in the day.")
        }
    }
}

enum DictationVoiceMilestones {
    static let unlockWords = 5_000
    static let stableWords = 500  // Analyzer hysteresis, independent of profile visibility.
    static let hysteresisMargin = 0.15

    static func nextTarget(afterWords totalWords: Int) -> Int {
        let words = max(0, totalWords)
        let remaining = unlockWords - words % unlockWords
        return words + min(remaining, Int.max - words)
    }

    static func progressFraction(totalWords: Int, nextTarget: Int) -> Double {
        let floor = max(0, nextTarget - unlockWords)
        return min(1, Double(max(0, max(0, totalWords) - floor)) / Double(unlockWords))
    }

    static func shouldRefresh(totalWords: Int, existingProfile: DictationVoiceProfile?) -> Bool {
        guard totalWords >= unlockWords else { return false }
        guard let existingProfile else { return true }
        // Older profiles persisted a different schedule. Migrate once, without losing history.
        let target = nextTarget(afterWords: existingProfile.wordsAtGeneration)
        return existingProfile.wordsAtGeneration < unlockWords
            || existingProfile.nextMilestoneWords != target || totalWords >= target
    }
}
