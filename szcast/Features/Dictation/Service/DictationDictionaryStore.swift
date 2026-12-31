import AppKit
import Foundation
import OSLog

struct BlockedWordEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let heard: String
    let canonical: String
    let blockedAt: Date

    init(id: UUID = UUID(), heard: String, canonical: String, blockedAt: Date = Date()) {
        self.id = id
        self.heard = heard
        self.canonical = canonical
        self.blockedAt = blockedAt
    }

    var pairKey: String {
        let source = heard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target = canonical.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(source)→\(target)"
    }
}

struct UnblockWordToken: Equatable, Sendable {
    let entry: BlockedWordEntry
    let fileID: UUID
}

@MainActor
@Observable
final class DictationDictionaryStore {
    static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationDictionary")
    private static let enabledPacksDefaultsKey = "dictationEnabledVocabularyPacks"
    private static let commonPackSeededDefaultsKey = "dictationCommonPackSeededV1"
    let fileURL: URL
    let snippetsFileURL: URL
    let blockedWordsFileURL: URL
    let wordRepositoryFileURL: URL
    let explicitWordRepositoryFileURL: Bool
    let repoMergeMarkerURL: URL
    private let defaults: UserDefaults
    var blockedFileID = UUID()
    private(set) var canSaveWords = true
    private(set) var canSaveSnippets = true
    private(set) var canSaveBlockedWords = true
    @ObservationIgnored var deferredSaves = 0
    @ObservationIgnored var needsSaveWords = false
    @ObservationIgnored var needsSaveBlockedWords = false

    func withDeferredSaves<T>(_ body: () throws -> T) rethrows -> T {
        deferredSaves += 1
        defer {
            deferredSaves -= 1
            if deferredSaves == 0 {
                if needsSaveWords {
                    needsSaveWords = false
                    save()
                }
                if needsSaveBlockedWords {
                    needsSaveBlockedWords = false
                    saveBlockedWords()
                }
            }
        }
        return try body()
    }

    private(set) var words: [CustomWord] = [] {
        didSet { invalidateWordCaches() }
    }
    private(set) var blockedWords: [BlockedWordEntry] = [] {
        didSet {
            cachedBlocks = nil
            cachedContextualRecovery = nil
        }
    }
    private(set) var snippets: [DictationSnippet] = [] {
        didSet { cachedSnippetRules = nil }
    }
    var enabledPacks: Set<VocabularyPackType> = [.common, .tech, .brands] {
        didSet {
            saveEnabledPacks()
            invalidatePackCaches()
        }
    }
    var selfLearningEnabled: Bool = true

    // Vocabulary packs storage: pack -> (canonical -> [aliases])
    var packTerms: [VocabularyPackType: [String: [String]]] = [:] {
        didSet { invalidatePackCaches() }
    }
    @ObservationIgnored var cachedManualCustomRules: CompiledRuleSet?
    @ObservationIgnored var cachedLearnedCustomRules: CompiledRuleSet?
    @ObservationIgnored var cachedPackRules: CompiledRuleSet?
    @ObservationIgnored var cachedSnippetRules: CompiledRuleSet?
    @ObservationIgnored var cachedPhoneticTargets: [PhoneticTarget]?
    @ObservationIgnored var cachedKnownCanonicalTerms: (all: Set<String>, multiWordBlock: Set<String>)?
    @ObservationIgnored var cachedProtectedNormalizedKeys: Set<String>?
    @ObservationIgnored var cachedBlocks: [String: Set<String>]?
    @ObservationIgnored var cachedContextualRecovery: (
        candidates: [(canonical: String, aliases: [String])],
        aliasRules: CompiledRuleSet?,
        targets: [PhoneticTarget],
        acronym3Keys: Set<String>,
        minTargetNormLen: Int,
        maxTargetNormLen: Int
    )?
    @ObservationIgnored var englishWordCache: [String: Bool] = [:]
    @ObservationIgnored lazy var spellDocumentTag = NSSpellChecker.uniqueSpellDocumentTag()
    private static let correctionStatsDefaultsKey = "dictationCorrectionHitCounts"
    private(set) var correctionHitCounts: [String: Int] = [:]

    private func invalidateWordCaches() {
        cachedManualCustomRules = nil
        cachedLearnedCustomRules = nil
        cachedPhoneticTargets = nil
        cachedKnownCanonicalTerms = nil
        cachedProtectedNormalizedKeys = nil
        cachedContextualRecovery = nil
    }

    private func invalidatePackCaches() {
        cachedPackRules = nil
        cachedKnownCanonicalTerms = nil
        cachedProtectedNormalizedKeys = nil
        cachedContextualRecovery = nil
    }

    init(
        fileURL: URL = AppPaths.applicationSupport().appending(path: "dictation-words.json"),
        snippetsFileURL: URL = AppPaths.applicationSupport().appending(path: "dictation-snippets.json"),
        blockedWordsFileURL: URL? = nil,
        wordRepositoryFileURL: URL? = nil,
        repoMergeMarkerURL: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.fileURL = fileURL
        self.snippetsFileURL = snippetsFileURL
        self.blockedWordsFileURL = blockedWordsFileURL
            ?? fileURL.deletingLastPathComponent().appending(path: "dictation-blocked-words.json")
        self.explicitWordRepositoryFileURL = wordRepositoryFileURL != nil
        self.wordRepositoryFileURL = wordRepositoryFileURL
            ?? fileURL.deletingLastPathComponent().appending(path: "dictation-word-repo-v2.json")
        self.repoMergeMarkerURL = repoMergeMarkerURL
            ?? fileURL.appendingPathExtension("repo-merged")
        self.defaults = defaults
        if let saved = defaults.stringArray(forKey: Self.enabledPacksDefaultsKey) {
            var loaded = Set(saved.compactMap { VocabularyPackType(rawValue: $0) })
            if !defaults.bool(forKey: Self.commonPackSeededDefaultsKey) {
                loaded.insert(.common)
                defaults.set(true, forKey: Self.commonPackSeededDefaultsKey)
                defaults.set(loaded.map(\.rawValue).sorted(), forKey: Self.enabledPacksDefaultsKey)
            }
            self.enabledPacks = loaded
        } else {
            self.enabledPacks = [.common, .tech, .brands]
            defaults.set(true, forKey: Self.commonPackSeededDefaultsKey)
        }
        if let stats = defaults.dictionary(forKey: Self.correctionStatsDefaultsKey) as? [String: Int] {
            var cleanedStats: [String: Int] = [:]
            var didMutateStats = false
            for (rawKey, count) in stats {
                guard count > 0 else {
                    didMutateStats = true
                    continue
                }
                let parts = rawKey.components(separatedBy: "→")
                guard parts.count == 2 else {
                    didMutateStats = true
                    continue
                }
                let orig = Self.sanitizeTerm(parts[0])
                let corr = Self.sanitizeTerm(parts[1])
                let rawHadControl = rawKey.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
                guard !rawHadControl,
                      !orig.isEmpty,
                      !corr.isEmpty,
                      orig != corr
                else {
                    didMutateStats = true
                    continue
                }
                let normalizedKey = "\(orig.lowercased())→\(corr)"
                if normalizedKey != rawKey {
                    didMutateStats = true
                }
                cleanedStats[normalizedKey, default: 0] += count
            }
            self.correctionHitCounts = cleanedStats
            if didMutateStats {
                defaults.set(stats, forKey: Self.correctionStatsDefaultsKey + ".legacyBackup")
                defaults.set(cleanedStats, forKey: Self.correctionStatsDefaultsKey)
            }
        }
        loadPacks()
        loadWords()
        loadBlockedWords()
        mergeWordRepositoryIfNeeded()
        loadSnippets()
    }

    private func saveEnabledPacks() {
        let keys = enabledPacks.map(\.rawValue)
        defaults.set(keys, forKey: Self.enabledPacksDefaultsKey)
    }

    // MARK: - Sanitization

    static func sanitizeTerm(_ raw: String) -> String {
        let hasControl = raw.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        let stripped: String
        if hasControl {
            stripped = String(
                String.UnicodeScalarView(
                    raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
                )
            )
        } else {
            stripped = raw
        }
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripControlCharactersPreservingNewlinesAndTabs(_ raw: String) -> String {
        let hasDisallowed = raw.unicodeScalars.contains { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return false }
            return scalar != "\n" && scalar != "\r" && scalar != "\t"
        }
        guard hasDisallowed else { return raw }
        let filtered = raw.unicodeScalars.filter { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return true }
            return scalar == "\n" || scalar == "\r" || scalar == "\t"
        }
        return String(String.UnicodeScalarView(filtered))
    }

    // MARK: - Word Management

    func addWord(
        canonical: String,
        aliases: [String] = [],
        category: String = "general",
        isAutoLearned: Bool = false,
        allowEmptyAliases: Bool = false
    ) {
        let trimmed = Self.sanitizeTerm(canonical)
        guard !trimmed.isEmpty else { return }
        let rawCategory = Self.sanitizeTerm(category)
        let cleanCategory = rawCategory.isEmpty ? "general" : rawCategory
        if let index = words.firstIndex(where: { $0.canonical.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            var existing = words[index]
            if isAutoLearned && existing.isAutoLearned
                && existing.canonical != trimmed
                && existing.canonical.caseInsensitiveCompare(trimmed) == .orderedSame
            {
                existing.canonical = trimmed
            }
            var set = Set(existing.aliases.map { $0.lowercased() })
            for alias in aliases {
                let clean = Self.sanitizeTerm(alias)
                guard !clean.isEmpty else { continue }
                if isAutoLearned && clean.caseInsensitiveCompare(trimmed) == .orderedSame {
                    continue
                }
                if !set.contains(clean.lowercased()) {
                    existing.aliases.append(clean)
                    set.insert(clean.lowercased())
                }
            }
            if !isAutoLearned && existing.isAutoLearned {
                existing.isAutoLearned = false
                if existing.category == "learned" && cleanCategory != "learned" {
                    existing.category = cleanCategory
                }
            }
            words[index] = existing
        } else {
            var seen = Set<String>()
            var cleanAliases: [String] = []
            for alias in aliases {
                let clean = Self.sanitizeTerm(alias)
                guard !clean.isEmpty else { continue }
                if isAutoLearned && clean.caseInsensitiveCompare(trimmed) == .orderedSame {
                    continue
                }
                if seen.insert(clean.lowercased()).inserted {
                    cleanAliases.append(clean)
                }
            }
            if isAutoLearned && cleanAliases.isEmpty && !allowEmptyAliases {
                return
            }
            let newWord = CustomWord(
                canonical: trimmed,
                aliases: cleanAliases,
                category: cleanCategory,
                isAutoLearned: isAutoLearned
            )
            words.insert(newWord, at: 0)
        }
        save()
    }

    func promoteAutoLearnedWord(id: UUID) {
        guard let index = words.firstIndex(where: { $0.id == id }) else { return }
        var updated = words[index]
        updated.isAutoLearned = false
        if updated.category == "learned" {
            updated.category = "general"
        }
        words[index] = updated
        save()
    }

    func removeWord(id: UUID) {
        words.removeAll { $0.id == id }
        save()
    }

    func clearAutoLearned() {
        words.removeAll { $0.isAutoLearned }
        save()
    }

    // MARK: - Self-Learning Dictionary

    func learnCorrection(original: String, corrected: String) {
        guard selfLearningEnabled else { return }
        let origClean = Self.sanitizeTerm(original)
        let corrClean = Self.sanitizeTerm(corrected)
        guard !origClean.isEmpty, !corrClean.isEmpty, origClean != corrClean else { return }
        let isPureCasing = origClean.caseInsensitiveCompare(corrClean) == .orderedSame
        if isPureCasing, !corrClean.contains(" "),
           DictationVocabularyExtractor.isGenericEnglishTerm(
               corrClean,
               isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
           )
        {
            return
        }
        guard DictationVocabularyExtractor.isPlausibleLearnedCorrection(original: origClean, corrected: corrClean) else { return }
        guard !isBlockedPair(heard: origClean, canonical: corrClean) else { return }
        let statKey = "\(origClean.lowercased())→\(corrClean)"
        correctionHitCounts[statKey, default: 0] += 1
        defaults.set(correctionHitCounts, forKey: Self.correctionStatsDefaultsKey)
        addWord(
            canonical: corrClean,
            aliases: [origClean],
            category: "learned",
            isAutoLearned: true,
            allowEmptyAliases: isPureCasing
        )
    }

    // MARK: - Blocked Words List (with Undo & fileID safety)

    // An empty heard spelling blocks the entire canonical, not just a single alias.
    func blocksByCanonical() -> [String: Set<String>] {
        if let cachedBlocks { return cachedBlocks }
        var index: [String: Set<String>] = [:]
        for entry in blockedWords {
            let key = Self.sanitizeTerm(entry.canonical).lowercased()
            guard !key.isEmpty else { continue }
            index[key, default: []].insert(Self.sanitizeTerm(entry.heard).lowercased())
        }
        cachedBlocks = index
        return index
    }

    func isBlockedPair(heard: String, canonical: String) -> Bool {
        guard !blockedWords.isEmpty,
              let blocked = blocksByCanonical()[Self.sanitizeTerm(canonical).lowercased()] else { return false }
        return blocked.contains("") || blocked.contains(Self.sanitizeTerm(heard).lowercased())
    }

    func isBlockedWord(_ word: String) -> Bool {
        isBlockedPair(heard: "", canonical: word)
    }

    func blockAllAliases(for word: CustomWord) {
        withDeferredSaves {
            let cleanAliases = word.aliases
                .map { Self.sanitizeTerm($0) }
                .filter { !$0.isEmpty }
            if cleanAliases.isEmpty {
                blockWord(heard: "", canonical: word.canonical)
            } else {
                for alias in cleanAliases {
                    blockWord(heard: alias, canonical: word.canonical)
                }
            }
        }
    }

    func blockWord(heard: String, canonical: String) {
        let cleanHeard = Self.sanitizeTerm(heard)
        let cleanCanonical = Self.sanitizeTerm(canonical)
        guard !cleanCanonical.isEmpty else { return }

        let entry = BlockedWordEntry(heard: cleanHeard, canonical: cleanCanonical)
        if !blockedWords.contains(where: { $0.pairKey == entry.pairKey }) {
            blockedWords.insert(entry, at: 0)
            saveBlockedWords()
        }

        // Remove matching auto-learned rule or matching alias immediately so it stops rewriting.
        var wordsChanged = false
        words = words.compactMap { word in
            guard word.canonical.caseInsensitiveCompare(cleanCanonical) == .orderedSame else {
                return word
            }
            if cleanHeard.isEmpty {
                wordsChanged = true
                return nil
            }
            var updated = word
            let before = updated.aliases.count
            updated.aliases.removeAll { $0.caseInsensitiveCompare(cleanHeard) == .orderedSame }
            if updated.aliases.count != before { wordsChanged = true }
            if updated.isAutoLearned && updated.aliases.count != before && updated.aliases.isEmpty {
                wordsChanged = true
                return nil
            }
            return updated
        }
        if wordsChanged { save() }
    }

    func unblockWord(id: UUID) -> UnblockWordToken? {
        guard let idx = blockedWords.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = blockedWords.remove(at: idx)
        let token = UnblockWordToken(entry: removed, fileID: blockedFileID)
        saveBlockedWords()
        return token
    }

    @discardableResult
    func restoreUnblockedWord(_ token: UnblockWordToken) -> Bool {
        guard token.fileID == blockedFileID else { return false }
        if !blockedWords.contains(where: { $0.pairKey == token.entry.pairKey }) {
            blockedWords.insert(token.entry, at: 0)
            saveBlockedWords()
        }
        return true
    }

    func clearBlockedWords() {
        blockedWords.removeAll()
        blockedFileID = UUID()
        canSaveBlockedWords = true
        saveBlockedWords()
    }

    /// Detects single-word or short multi-word manual spelling fixes between pasted text and post-edit field text.
    static func detectEditedWordPairs(original: String, edited: String) -> [(original: String, corrected: String)] {
        DictationVocabularyExtractor.detectEditedWordPairs(original: original, edited: edited)
            .map { ($0.original, $0.corrected) }
    }

    /// Detects a single-word manual fix between pasted dictation text and post-edit text in the target field.
    static func detectEditedWordPair(original: String, edited: String) -> (original: String, corrected: String)? {
        detectEditedWordPairs(original: original, edited: edited).first
    }

    // MARK: - Rule & Phonetic Data Types

    struct ReplacementRule {
        let phrase: String
        let canonical: String
    }

    struct CompiledReplacementRule {
        let regex: NSRegularExpression
        let template: String
        let lowercaseTrigger: String?
        let isIdentity: Bool
    }

    struct CompiledRuleSet {
        let trieRoot: HotwordTrieNode
        let maxPhraseWords: Int
        let normalizeApostrophes: Bool
        let allowPossessiveStem: Bool
        let regexFallback: [CompiledReplacementRule]
    }

    final class HotwordTrieNode {
        var children: [String: HotwordTrieNode] = [:]
        var canonical: String?
    }

    struct PhoneticTarget {
        let canonical: String
        let normalized: String
        let normalizedCount: Int
        let foldedChars: [Character]
        let skeleton: String
        let skeletonChars: [Character]
        let skeletonCount: Int
        let initialGroup: Character
        let isShortAcronym: Bool
    }

    // MARK: - Internal Extension Mutators

    func setWords(_ value: [CustomWord]) { words = value }
    func setBlockedWords(_ value: [BlockedWordEntry]) { blockedWords = value }
    func setSnippets(_ value: [DictationSnippet]) { snippets = value }
    func setCanSaveWords(_ value: Bool) { canSaveWords = value }
    func setCanSaveSnippets(_ value: Bool) { canSaveSnippets = value }
    func setCanSaveBlockedWords(_ value: Bool) { canSaveBlockedWords = value }
}
