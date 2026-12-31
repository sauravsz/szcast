import AppKit
import CryptoKit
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
    private struct BlockedWordsFile: Codable {
        var fileID: UUID
        var entries: [BlockedWordEntry]
    }

    private struct FailableDecodable<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            value = try? T(from: decoder)
        }
    }

    private struct SalvageBlockedWordsFile: Decodable {
        let fileID: UUID?
        let entries: [FailableDecodable<BlockedWordEntry>]

        private enum CodingKeys: String, CodingKey {
            case fileID
            case entries
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.fileID = try? container.decode(UUID.self, forKey: .fileID)
            self.entries = try container.decode([FailableDecodable<BlockedWordEntry>].self, forKey: .entries)
        }
    }

    private struct WordRepoDecisions: Codable {
        let salt: UUID
        let removed: Set<Data>
        let clearEpoch: UUID?

        func digest(_ term: String) -> Data {
            let clean = DictationVocabularyExtractor.sanitizeTerm(term)
                .lowercased()
                .precomposedStringWithCanonicalMapping
            return Data(SHA256.hash(data: Data((salt.uuidString + ":" + clean).utf8)))
        }

        func excludes(_ term: String) -> Bool {
            !removed.isEmpty && removed.contains(digest(term))
        }
    }

    private struct WordRepoSnapshot: Codable {
        let version: Int
        let entries: [DictationWordEntry]
        let decisions: WordRepoDecisions
    }

    private struct RepoMergeMarker: Codable {
        let version: Int
        let mergedAt: Date
        let sourceSHA256: String
        let addedCount: Int
        let mergedAliasesCount: Int
        let sourceEntriesConsidered: Int
    }

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationDictionary")
    private static let enabledPacksDefaultsKey = "dictationEnabledVocabularyPacks"
    private static let commonPackSeededDefaultsKey = "dictationCommonPackSeededV1"
    private let fileURL: URL
    private let snippetsFileURL: URL
    private let blockedWordsFileURL: URL
    private let wordRepositoryFileURL: URL
    private let explicitWordRepositoryFileURL: Bool
    private let repoMergeMarkerURL: URL
    private let defaults: UserDefaults
    private var blockedFileID = UUID()
    private(set) var canSaveWords = true
    private(set) var canSaveSnippets = true
    private(set) var canSaveBlockedWords = true
    @ObservationIgnored private var deferredSaves = 0
    @ObservationIgnored private var needsSaveWords = false
    @ObservationIgnored private var needsSaveBlockedWords = false

    private func withDeferredSaves<T>(_ body: () throws -> T) rethrows -> T {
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
    private var packTerms: [VocabularyPackType: [String: [String]]] = [:] {
        didSet { invalidatePackCaches() }
    }
    @ObservationIgnored private var cachedManualCustomRules: CompiledRuleSet?
    @ObservationIgnored private var cachedLearnedCustomRules: CompiledRuleSet?
    @ObservationIgnored private var cachedPackRules: CompiledRuleSet?
    @ObservationIgnored private var cachedSnippetRules: CompiledRuleSet?
    @ObservationIgnored private var cachedPhoneticTargets: [PhoneticTarget]?
    @ObservationIgnored private var cachedKnownCanonicalTerms: (all: Set<String>, multiWordBlock: Set<String>)?
    @ObservationIgnored private var cachedProtectedNormalizedKeys: Set<String>?
    @ObservationIgnored private var cachedBlocks: [String: Set<String>]?
    @ObservationIgnored private var cachedContextualRecovery: (
        candidates: [(canonical: String, aliases: [String])],
        aliasRules: CompiledRuleSet?,
        targets: [PhoneticTarget],
        acronym3Keys: Set<String>,
        minTargetNormLen: Int,
        maxTargetNormLen: Int
    )?
    @ObservationIgnored private var englishWordCache: [String: Bool] = [:]
    @ObservationIgnored private lazy var spellDocumentTag = NSSpellChecker.uniqueSpellDocumentTag()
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

    private static func sanitizeTerm(_ raw: String) -> String {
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

    private static func stripControlCharactersPreservingNewlinesAndTabs(_ raw: String) -> String {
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
    private func blocksByCanonical() -> [String: Set<String>] {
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

    // MARK: - Word Replacement / Post-Processing

    private struct ReplacementRule {
        let phrase: String
        let canonical: String
    }

    private struct CompiledReplacementRule {
        let regex: NSRegularExpression
        let template: String
        let lowercaseTrigger: String?
        let isIdentity: Bool
    }

    private struct CompiledRuleSet {
        let trieRoot: HotwordTrieNode
        let maxPhraseWords: Int
        let normalizeApostrophes: Bool
        let allowPossessiveStem: Bool
        let regexFallback: [CompiledReplacementRule]
    }

    private final class HotwordTrieNode {
        var children: [String: HotwordTrieNode] = [:]
        var canonical: String?
    }

    private struct PhoneticTarget {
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

    private static func makePhoneticTarget(
        canonical: String,
        normalized: String,
        isShortAcronym: Bool
    ) -> PhoneticTarget? {
        let skeleton = phoneticSkeleton(normalized)
        guard let initial = skeleton.first, !skeleton.isEmpty else { return nil }
        let skeletonChars = Array(skeleton)
        return PhoneticTarget(
            canonical: canonical,
            normalized: normalized,
            normalizedCount: normalized.count,
            foldedChars: acousticFold(normalized),
            skeleton: skeleton,
            skeletonChars: skeletonChars,
            skeletonCount: skeletonChars.count,
            initialGroup: initial,
            isShortAcronym: isShortAcronym
        )
    }

    private static let connectorWords: Set<String> = [
        "a", "an", "and", "at", "by", "for", "from", "in", "into", "of", "off", "on", "or", "per",
        "the", "to", "with"
    ]

    private static let nonMergeFunctionWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "can", "did", "do", "for", "from",
        "had", "has", "have", "he", "her", "his", "i", "if", "in", "into", "is", "it", "its",
        "me", "my", "no", "not", "of", "off", "on", "or", "our", "out", "over", "per", "she",
        "so", "than", "that", "the", "them", "then", "they", "this", "to", "up", "us", "was",
        "we", "were", "what", "when", "who", "why", "will", "with", "you", "your"
    ]

    private func isProtectedEnglishWord(_ lowerWord: String, knownKeys: Set<String>) -> Bool {
        guard !lowerWord.isEmpty else { return false }
        if Self.commonWords.contains(lowerWord) || DictationCommonEnglishLexicon.isCommonWord(lowerWord) {
            return true
        }
        if knownKeys.contains(lowerWord) {
            return false
        }
        if let cached = englishWordCache[lowerWord] {
            return cached
        }
        let known = NSSpellChecker.shared.checkSpelling(
            of: lowerWord,
            startingAt: 0,
            language: "en",
            wrap: false,
            inSpellDocumentWithTag: spellDocumentTag,
            wordCount: nil
        ).location == NSNotFound
        if englishWordCache.count > 4_000 {
            englishWordCache.removeAll(keepingCapacity: true)
        }
        englishWordCache[lowerWord] = known
        return known
    }

    private static let commonWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "do", "for", "from", "go", "he", "her",
        "him", "his", "how", "i", "if", "in", "into", "is", "it", "its", "me", "my", "no", "not",
        "of", "off", "on", "one", "or", "our", "out", "over", "per", "say", "she", "so", "some",
        "than", "that", "the", "them", "then", "they", "this", "to", "two", "up", "us", "use",
        "very", "was", "we", "were", "what", "when", "who", "why", "will", "with", "you", "your",
        "about", "after", "again", "against", "almost", "along", "already", "also", "always", "among",
        "another", "answer", "anyone", "anything", "around", "because", "become", "before", "begin",
        "behind", "being", "below", "between", "better", "black", "bring", "build", "business", "cannot",
        "change", "check", "child", "children", "clean", "clear", "close", "color", "could", "country",
        "course", "create", "doing", "during", "early", "either", "enough", "every", "example", "family",
        "father", "feeling", "first", "follow", "found", "friend", "getting", "given", "going", "great",
        "group", "hand", "happy", "having", "heard", "heart", "helps", "higher", "house", "however",
        "important", "including", "inside", "instead", "interest", "issues", "keep", "keeping", "known",
        "large", "later", "learn", "least", "leave", "letter", "level", "light", "likely", "little",
        "local", "longer", "looking", "making", "maybe", "meaning", "might", "minute", "moment", "money",
        "month", "morning", "mother", "moving", "music", "myself", "name", "nearly", "never", "night",
        "nothing", "number", "often", "order", "other", "others", "outside", "paper", "parts", "party",
        "people", "person", "place", "please", "point", "power", "present", "pretty", "price", "print",
        "problem", "public", "quick", "quiet", "quite", "rather", "really", "reason", "record", "return",
        "right", "running", "school", "second", "seems", "sending", "sense", "several", "should", "shown",
        "shows", "simple", "since", "single", "small", "someone", "something", "sometimes", "sorry", "sound",
        "space", "speak", "special", "start", "state", "still", "story", "study", "stuff", "system",
        "taking", "thanks", "their", "theirs", "there", "these", "thing", "things", "think", "third",
        "those", "though", "thought", "three", "through", "today", "together", "tomorrow", "tonight",
        "total", "trying", "under", "until", "using", "usually", "value", "version", "video", "voice",
        "waiting", "wanted", "water", "where", "whether", "which", "while", "white", "whole", "whose",
        "within", "without", "woman", "women", "words", "working", "works", "world", "would", "write",
        "wrong", "years", "yesterday", "young", "yours", "yourself"
    ]

    private static let possessiveContractionHosts: Set<String> = [
        "he", "she", "it", "that", "there", "here", "what", "when", "where", "who", "how", "why",
        "let", "someone", "anyone", "everyone", "nobody", "something", "nothing", "everything"
    ]

    private static func possessiveStemKey(_ lowerToken: String) -> String? {
        guard lowerToken.hasSuffix("'s") else { return nil }
        let stem = String(lowerToken.dropLast(2))
        guard stem.count >= 2,
              !stem.contains("'"),
              !possessiveContractionHosts.contains(stem)
        else { return nil }
        return stem
    }

    private static func compileRules(
        _ rules: [ReplacementRule],
        normalizeApostrophes: Bool,
        allowPossessiveStem: Bool = false
    ) -> CompiledRuleSet {
        // Build O(n) longest-match prefix trie for word phrases + regex fallback for symbol/non-word phrases.
        let sorted = rules.sorted { $0.phrase.count > $1.phrase.count }
        let root = HotwordTrieNode()
        var maxWords = 1
        var fallback: [CompiledReplacementRule] = []
        let phraseTokenRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9'’]+(?:\s+[A-Za-z0-9'’]+)*$"#)

        for rule in sorted {
            let trimmed = rule.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if phraseTokenRegex?.firstMatch(in: trimmed, range: fullRange) != nil {
                let norm = normalizeApostrophes
                    ? trimmed.replacingOccurrences(of: "’", with: "'").lowercased()
                    : trimmed.lowercased()
                let parts = norm.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !parts.isEmpty else { continue }
                maxWords = max(maxWords, parts.count)
                var node = root
                for part in parts {
                    if let existing = node.children[part] {
                        node = existing
                    } else {
                        let next = HotwordTrieNode()
                        node.children[part] = next
                        node = next
                    }
                }
                if node.canonical == nil {
                    node.canonical = rule.canonical
                }
            } else {
                let escaped = NSRegularExpression.escapedPattern(for: trimmed)
                let body = normalizeApostrophes ? escaped.replacingOccurrences(of: "'", with: "['’]") : escaped
                let pattern = #"\b"# + body + #"\b"#
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let trigger: String? = (!normalizeApostrophes || (!trimmed.contains("'") && !trimmed.contains("’")))
                        ? trimmed.lowercased()
                        : nil
                    fallback.append(
                        CompiledReplacementRule(
                            regex: regex,
                            template: NSRegularExpression.escapedTemplate(for: rule.canonical),
                            lowercaseTrigger: trigger,
                            isIdentity: trimmed.caseInsensitiveCompare(rule.canonical) == .orderedSame
                        )
                    )
                }
            }
        }
        return CompiledRuleSet(
            trieRoot: root,
            maxPhraseWords: maxWords,
            normalizeApostrophes: normalizeApostrophes,
            allowPossessiveStem: allowPossessiveStem,
            regexFallback: fallback
        )
    }

    private static func applyCompiled(_ ruleSet: CompiledRuleSet, to text: String) -> String {
        applyCompiled(ruleSet, to: text, protectedSpans: [], recordWrittenSpans: false).text
    }

    private static func applyCompiled(
        _ ruleSet: CompiledRuleSet,
        to text: String,
        protectedSpans: [NSRange],
        recordWrittenSpans: Bool
    ) -> (text: String, protectedSpans: [NSRange]) {
        guard !text.isEmpty else { return (text, protectedSpans) }
        var result = text
        var trackedProtected = protectedSpans

        var identitySpans: [NSRange] = []
        if !ruleSet.regexFallback.isEmpty {
            let lowerResult = result.lowercased()
            let fullNSRange = NSRange(result.startIndex..<result.endIndex, in: result)
            for rule in ruleSet.regexFallback where rule.isIdentity {
                if let trigger = rule.lowercaseTrigger, !lowerResult.contains(trigger) {
                    continue
                }
                for match in rule.regex.matches(in: result, options: [], range: fullNSRange) {
                    identitySpans.append(match.range)
                }
            }
        }

        // Fast O(tokens * maxPhraseWords) trie scan across word boundaries.
        let tokens = ruleSet.trieRoot.children.isEmpty ? [] : wordTokens(in: result)
        if !tokens.isEmpty {
            let source = result as NSString
            var replacements: [(range: NSRange, replacement: String)] = []
            var idx = 0
            while idx < tokens.count {
                var node: HotwordTrieNode? = ruleSet.trieRoot
                var bestMatch: (endIdx: Int, canonical: String, trimSuffix: Int)?
                var probe = idx
                while probe < tokens.count && (probe - idx) < ruleSet.maxPhraseWords {
                    // ASCII tokenization can skip an entire phrase in another script. Never erase that gap.
                    if probe > idx, !hasWhitespaceOrHyphenGap(
                        in: source, from: tokens[probe - 1].range, to: tokens[probe].range
                    ) { break }
                    let rawTok = tokens[probe].surface
                    let key = ruleSet.normalizeApostrophes
                        ? rawTok.replacingOccurrences(of: "’", with: "'").lowercased()
                        : rawTok.lowercased()
                    if let next = node?.children[key] {
                        node = next
                        if let canon = next.canonical {
                            bestMatch = (probe, canon, 0)
                        }
                        probe += 1
                    } else if ruleSet.allowPossessiveStem,
                              let stemKey = Self.possessiveStemKey(key),
                              let stemNode = node?.children[stemKey],
                              let canon = stemNode.canonical
                    {
                        // Match `"Quentin's"` / `"Quentin’s"` against `"Quentin"` while keeping `'s`/`’s`.
                        bestMatch = (probe, canon, 2)
                        break
                    } else {
                        break
                    }
                }
                if let hit = bestMatch {
                    let rawCombined = NSUnionRange(tokens[idx].range, tokens[hit.endIdx].range)
                    guard rawCombined.length > hit.trimSuffix else {
                        idx += 1
                        continue
                    }
                    let combined = NSRange(
                        location: rawCombined.location,
                        length: rawCombined.length - hit.trimSuffix)
                    let intersectsProtected = trackedProtected.contains {
                        NSIntersectionRange($0, combined).length > 0
                    }
                    let isCoveredByIdentity = identitySpans.contains {
                        NSIntersectionRange($0, combined).length == combined.length
                    }
                    if intersectsProtected || isCoveredByIdentity {
                        idx += 1
                    } else {
                        replacements.append((combined, hit.canonical))
                        idx = hit.endIdx + 1
                    }
                } else {
                    idx += 1
                }
            }
            if !replacements.isEmpty {
                applyTrackedReplacements(
                    replacements,
                    to: &result,
                    protectedSpans: &trackedProtected,
                    recordWrittenSpans: recordWrittenSpans
                )
            }
        }

        if !ruleSet.regexFallback.isEmpty {
            var lowerResult = result.lowercased()
            for rule in ruleSet.regexFallback {
                if let trigger = rule.lowercaseTrigger, !lowerResult.contains(trigger) {
                    continue
                }
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                let matches = rule.regex.matches(in: result, options: [], range: range)
                guard !matches.isEmpty else { continue }
                var ruleReplacements: [(range: NSRange, replacement: String)] = []
                for match in matches {
                    if trackedProtected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                        continue
                    }
                    let replacement = rule.regex.replacementString(
                        for: match, in: result, offset: 0, template: rule.template
                    )
                    ruleReplacements.append((match.range, replacement))
                }
                if !ruleReplacements.isEmpty {
                    applyTrackedReplacements(
                        ruleReplacements,
                        to: &result,
                        protectedSpans: &trackedProtected,
                        recordWrittenSpans: recordWrittenSpans
                    )
                    lowerResult = result.lowercased()
                }
            }
        }
        return (result, trackedProtected)
    }

    private static func applyTrackedReplacements(
        _ replacements: [(range: NSRange, replacement: String)],
        to text: inout String,
        protectedSpans: inout [NSRange],
        recordWrittenSpans: Bool
    ) {
        let mutable = NSMutableString(string: text)
        for rep in replacements.reversed() {
            let replacementLen = (rep.replacement as NSString).length
            let delta = replacementLen - rep.range.length
            let repEnd = NSMaxRange(rep.range)
            if delta != 0 {
                for index in protectedSpans.indices where protectedSpans[index].location >= repEnd {
                    protectedSpans[index].location += delta
                }
            }
            mutable.replaceCharacters(in: rep.range, with: rep.replacement)
            if recordWrittenSpans && replacementLen > 0 {
                protectedSpans.append(NSRange(location: rep.range.location, length: replacementLen))
            }
        }
        text = mutable as String
    }

    private static func compileWordRules(_ entries: [CustomWord]) -> CompiledRuleSet {
        var rules: [ReplacementRule] = []
        for word in entries {
            let canon = word.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !canon.isEmpty else { continue }
            for alias in word.aliases {
                let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    rules.append(ReplacementRule(phrase: clean, canonical: canon))
                }
            }
            rules.append(ReplacementRule(phrase: canon, canonical: canon))
        }
        return compileRules(rules, normalizeApostrophes: true, allowPossessiveStem: true)
    }

    private func manualCustomRules() -> CompiledRuleSet {
        if let cachedManualCustomRules { return cachedManualCustomRules }
        let compiled = Self.compileWordRules(words.filter { !$0.isAutoLearned })
        cachedManualCustomRules = compiled
        return compiled
    }

    private func learnedCustomRules() -> CompiledRuleSet {
        if let cachedLearnedCustomRules { return cachedLearnedCustomRules }
        let compiled = Self.compileWordRules(words.filter { $0.isAutoLearned })
        cachedLearnedCustomRules = compiled
        return compiled
    }

    private func packRules() -> CompiledRuleSet {
        if let cachedPackRules { return cachedPackRules }
        var rules: [ReplacementRule] = []
        for pack in enabledPacks {
            guard let dict = packTerms[pack] else { continue }
            for (canonical, aliases) in dict {
                let canon = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !canon.isEmpty else { continue }
                for alias in aliases {
                    let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        rules.append(ReplacementRule(phrase: clean, canonical: canon))
                    }
                }
                if pack == .brands || canon != canon.lowercased() {
                    rules.append(ReplacementRule(phrase: canon, canonical: canon))
                }
            }
        }
        let compiled = Self.compileRules(rules, normalizeApostrophes: true, allowPossessiveStem: true)
        cachedPackRules = compiled
        return compiled
    }

    private func snippetRules() -> CompiledRuleSet {
        if let cachedSnippetRules { return cachedSnippetRules }
        let rules = snippets.compactMap { snippet -> ReplacementRule? in
            let kw = snippet.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kw.isEmpty else { return nil }
            return ReplacementRule(phrase: kw, canonical: snippet.expansion)
        }
        let compiled = Self.compileRules(rules, normalizeApostrophes: false)
        cachedSnippetRules = compiled
        return compiled
    }

    func applyDictionaryAndPacks(_ text: String) -> String {
        let manualPass = Self.applyCompiled(
            manualCustomRules(),
            to: text,
            protectedSpans: [],
            recordWrittenSpans: true
        )
        let learnedPass = Self.applyCompiled(
            learnedCustomRules(),
            to: manualPass.text,
            protectedSpans: manualPass.protectedSpans,
            recordWrittenSpans: true
        )
        let packPass = Self.applyCompiled(
            packRules(),
            to: learnedPass.text,
            protectedSpans: learnedPass.protectedSpans,
            recordWrittenSpans: false
        )
        return applyPhoneticRecovery(to: packPass.text, protectedSpans: packPass.protectedSpans)
    }

    func promptVocabularyHint(for transcript: String? = nil, maxTerms: Int = 40) -> [String] {
        guard maxTerms > 0 else { return [] }
        let sortedCustom = words.sorted { !$0.isAutoLearned && $1.isAutoLearned }
        var seen = Set<String>()
        var selected: [String] = []
        var totalChars = 0

        func appendTerm(_ raw: String) -> Bool {
            let clean = Self.sanitizeTerm(raw)
            let key = clean.lowercased()
            guard !clean.isEmpty, !seen.contains(key) else { return true }
            guard selected.count < maxTerms, totalChars + clean.count <= 450 else { return false }
            seen.insert(key)
            selected.append(clean)
            totalChars += clean.count + 2
            return true
        }

        let trimmedTranscript = transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedTranscript.isEmpty {
            for word in sortedCustom where !appendTerm(word.canonical) {
                return selected
            }
            return selected
        }

        let transcriptLower = trimmedTranscript.lowercased()
        let tokens = Self.wordTokens(in: trimmedTranscript)
        let tokenNorms = Set(tokens.map(\.normalized).filter { $0.count >= 2 })
        let tokenSkeletons = Set(tokens.map { Self.phoneticSkeleton($0.normalized) }.filter { !$0.isEmpty })
        let tokenSkelChars = tokenSkeletons.filter { $0.count >= 3 }.map { Array($0) }

        func matchesTranscript(_ word: CustomWord) -> Bool {
            var scratch: [Int] = []
            for candidate in [word.canonical] + word.aliases {
                let clean = Self.sanitizeTerm(candidate)
                guard !clean.isEmpty else { continue }
                if clean.count >= 4 && transcriptLower.contains(clean.lowercased()) {
                    return true
                }
                let candNorm = Self.normalizedAlphaNumeric(clean)
                if candNorm.count >= 2 {
                    if tokenNorms.contains(candNorm) { return true }
                    let candSkel = Self.phoneticSkeleton(candNorm)
                    if !candSkel.isEmpty && tokenSkeletons.contains(candSkel) { return true }
                }
                let candTokens = Self.wordTokens(in: clean)
                let singleWord = candTokens.count == 1
                if candTokens.contains(where: { tok in
                    guard !Self.nonMergeFunctionWords.contains(tok.normalized),
                          tok.normalized.count >= 3 || (singleWord && tok.normalized.count >= 2)
                    else { return false }
                    if tokenNorms.contains(tok.normalized) { return true }
                    let skel = Self.phoneticSkeleton(tok.normalized)
                    if !skel.isEmpty && tokenSkeletons.contains(skel) { return true }
                    if skel.count >= 3 {
                        let chars = Array(skel)
                        return tokenSkelChars.contains {
                            abs($0.count - chars.count) <= 1
                                && Self.charEditDistance(chars, $0, rowScratch: &scratch) <= 1
                        }
                    }
                    return false
                }) {
                    return true
                }
            }
            return false
        }

        var transcriptMatching: [CustomWord] = []
        var otherCustom: [CustomWord] = []
        transcriptMatching.reserveCapacity(min(sortedCustom.count, maxTerms))
        otherCustom.reserveCapacity(sortedCustom.count)
        for word in sortedCustom {
            if matchesTranscript(word) {
                transcriptMatching.append(word)
            } else {
                otherCustom.append(word)
            }
        }

        for word in transcriptMatching where !appendTerm(word.canonical) {
            return selected
        }

        for pack in enabledPacks {
            guard let dict = packTerms[pack] else { continue }
            for canonical in dict.keys.sorted() {
                let norm = Self.normalizedAlphaNumeric(canonical)
                guard norm.count >= 4 else { continue }
                let skeleton = Self.phoneticSkeleton(norm)
                if transcriptLower.contains(canonical.lowercased()) || tokenSkeletons.contains(skeleton) {
                    if !appendTerm(canonical) { return selected }
                }
            }
        }

        for word in otherCustom where !appendTerm(word.canonical) {
            return selected
        }
        return selected
    }

    private func phoneticTargets() -> [PhoneticTarget] {
        if let cachedPhoneticTargets { return cachedPhoneticTargets }
        var targets: [PhoneticTarget] = []
        targets.reserveCapacity(words.count)
        var seen = Set<String>()
        for word in words {
            let canon = word.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            let norm = Self.normalizedAlphaNumeric(canon)
            let hasLowercase = canon.unicodeScalars.contains { CharacterSet.lowercaseLetters.contains($0) }
            let upperAndDigitCount = canon.unicodeScalars.filter {
                CharacterSet.uppercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0)
            }.count
            let isShortAcronym = norm.count >= 2 && !Self.commonWords.contains(norm) && (
                (norm.count <= 3 && upperAndDigitCount >= 2) ||
                (!hasLowercase && upperAndDigitCount >= 2 && norm.count <= 6)
            )
            guard norm.count >= 4 || isShortAcronym, seen.insert(norm).inserted else { continue }
            if let target = Self.makePhoneticTarget(canonical: canon, normalized: norm, isShortAcronym: isShortAcronym) {
                targets.append(target)
            }
        }
        cachedPhoneticTargets = targets
        return targets
    }

    private func knownCanonicalTerms() -> (all: Set<String>, multiWordBlock: Set<String>) {
        if let cachedKnownCanonicalTerms { return cachedKnownCanonicalTerms }
        var all = Set(words.map { $0.canonical.lowercased() })
        var multiWordBlock = all
        for pack in enabledPacks {
            guard let dict = packTerms[pack] else { continue }
            for canonical in dict.keys {
                let lower = canonical.lowercased()
                all.insert(lower)
                // Ordinary Everyday English words should not block multi-word custom phrases like "Point of Sale".
                if pack != .common {
                    multiWordBlock.insert(lower)
                }
            }
        }
        let result = (all: all, multiWordBlock: multiWordBlock)
        cachedKnownCanonicalTerms = result
        return result
    }

    private func protectedNormalizedKeys() -> Set<String> {
        if let cachedProtectedNormalizedKeys { return cachedProtectedNormalizedKeys }
        var keys = Set<String>()
        keys.reserveCapacity(words.count + 256)
        for word in words {
            keys.insert(Self.normalizedAlphaNumeric(word.canonical))
        }
        for pack in enabledPacks {
            for canon in (packTerms[pack] ?? [:]).keys {
                keys.insert(Self.normalizedAlphaNumeric(canon))
            }
        }
        cachedProtectedNormalizedKeys = keys
        return keys
    }

    private func applyPhoneticRecovery(to text: String, protectedSpans: [NSRange] = []) -> String {
        guard !text.isEmpty else { return text }
        let targets = phoneticTargets()
        guard !targets.isEmpty else { return text }
        let tokens = Self.wordTokens(in: text)
        guard !tokens.isEmpty else { return text }

        let known = knownCanonicalTerms()
        let source = text as NSString
        var replacements: [(range: NSRange, replacement: String)] = []
        var idx = 0

        while idx < tokens.count {
            var matched: (spanCount: Int, range: NSRange, canonical: String)?

            for span in [3, 2, 1] where idx + span <= tokens.count {
                let slice = tokens[idx..<(idx + span)]
                let combinedNSRange = NSUnionRange(slice[slice.startIndex].range, slice[slice.endIndex - 1].range)
                if protectedSpans.contains(where: { NSIntersectionRange($0, combinedNSRange).length > 0 }) {
                    continue
                }
                if span > 1, !((idx + 1)..<(idx + span)).allSatisfy({
                    Self.hasWhitespaceOrHyphenGap(in: source, from: tokens[$0 - 1].range, to: tokens[$0].range)
                }) { continue }
                let surface = source.substring(with: combinedNSRange)
                let lowerSurface = surface.lowercased()

                let normalizedLower = lowerSurface.replacingOccurrences(of: "’", with: "'")
                if span == 1 && (
                    isProtectedEnglishWord(lowerSurface, knownKeys: known.all)
                        || known.all.contains(lowerSurface)
                        || Self.possessiveStemKey(normalizedLower).map(known.all.contains) == true
                ) {
                    continue
                }
                if span > 1 {
                    let lowerTokens = slice.map { $0.surface.lowercased() }
                    let allCommon = lowerTokens.allSatisfy { Self.commonWords.contains($0) }
                    if allCommon || slice.contains(where: { known.multiWordBlock.contains($0.surface.lowercased()) }) {
                        continue
                    }
                    // Preserve legitimate ordinary phrases like "the house" while allowing phrases such as "Point of Sale".
                    let hasNonConnectorContent = lowerTokens.contains {
                        !Self.commonWords.contains($0) && !Self.connectorWords.contains($0)
                    }
                    guard hasNonConnectorContent else { continue }
                }

                let norm = Self.normalizedAlphaNumeric(surface)
                guard norm.count >= 2 else { continue }
                if let candidate = Self.bestPhoneticMatch(
                    normalizedSurface: norm,
                    isMultiWord: span > 1,
                    targets: targets
                ), !isBlockedPair(heard: surface, canonical: candidate) {
                    matched = (span, combinedNSRange, candidate)
                    break
                }
            }

            if let hit = matched {
                replacements.append((hit.range, hit.canonical))
                idx += hit.spanCount
            } else {
                idx += 1
            }
        }

        guard !replacements.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for item in replacements.reversed() {
            mutable.replaceCharacters(in: item.range, with: item.replacement)
        }
        return mutable as String
    }

    // A Latin fragment inside a mixed-script word or identifier is not a standalone correction.
    private static let tokenRegex = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{M}\p{N}_'’])[A-Za-z0-9'’]+(?![\p{L}\p{M}\p{N}_'’])"#)

    private static func wordTokens(in text: String) -> [(range: NSRange, surface: String, normalized: String)] {
        guard let tokenRegex else { return [] }
        let nsText = text as NSString
        let matches = tokenRegex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        return matches.map { match in
            let surface = nsText.substring(with: match.range)
            return (match.range, surface, normalizedAlphaNumeric(surface))
        }
    }

    private static func normalizedAlphaNumeric(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func phoneticSkeleton(_ normalized: String) -> String {
        var s = normalized
        for (pair, repl) in [
            ("ph", "f"), ("gh", "g"), ("kn", "n"), ("wr", "r"), ("sh", "x"),
            ("ch", "x"), ("ti", "x"), ("ci", "x"), ("qu", "k")
        ] {
            s = s.replacingOccurrences(of: pair, with: repl)
        }
        let mapChar: (Character) -> Character = { ch in
            switch ch {
            case "c", "q": return "k"
            case "z": return "s"
            case "w": return "v"
            case "d": return "t"
            case "b": return "p"
            case "j": return "g"
            default: return ch
            }
        }
        var out = ""
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        for (index, rawChar) in s.enumerated() {
            let mapped = mapChar(rawChar)
            if index > 0 && vowels.contains(mapped) { continue }
            if out.last != mapped { out.append(mapped) }
        }
        return out
    }

    private static func bestPhoneticMatch(
        normalizedSurface: String,
        isMultiWord: Bool,
        targets: [PhoneticTarget],
        tightMultiWord: Bool = false
    ) -> String? {
        let surfaceSkel = phoneticSkeleton(normalizedSurface)
        guard let surfaceInit = surfaceSkel.first, !surfaceSkel.isEmpty else { return nil }
        let surfaceCount = normalizedSurface.count
        let surfaceFolded = acousticFold(normalizedSurface)
        let surfaceSkelChars = Array(surfaceSkel)
        let surfaceSkelCount = surfaceSkelChars.count
        var dpScratch: [Double] = []
        var skelRowScratch: [Int] = []
        var best: (canonical: String, score: Double)?

        for target in targets {
            if target.isShortAcronym {
                if !isMultiWord && surfaceCount == 3 {
                    guard target.normalizedCount == 3 else { continue }
                }
                // Require a tight match for single tokens so “app” never becomes “API”.
                let minLen = isMultiWord ? 2 : max(2, target.normalizedCount)
                guard surfaceCount >= minLen, abs(target.normalizedCount - surfaceCount) <= 3 else { continue }
                let skelMatch = target.skeleton == surfaceSkel
                let dist = acousticEditDistance(surfaceFolded, target.foldedChars, dpScratch: &dpScratch)
                if isMultiWord {
                    guard skelMatch || dist <= 0.6 else { continue }
                } else {
                    guard dist <= 0.45 else { continue }
                }
                guard target.initialGroup == surfaceInit || dist <= 0.45 else { continue }
                let score = 1.0 + (skelMatch ? 0.3 : 0.0) - dist * 0.25
                if best == nil || score > best!.score {
                    best = (target.canonical, score)
                }
                continue
            }

            guard surfaceCount >= 4, abs(target.normalizedCount - surfaceCount) <= 3 else { continue }
            let skelMatch = target.skeleton == surfaceSkel
            if !skelMatch {
                guard abs(surfaceSkelCount - target.skeletonCount) <= 1,
                      charEditDistance(surfaceSkelChars, target.skeletonChars, rowScratch: &skelRowScratch) <= 1
                else { continue }
            }

            let distance = acousticEditDistance(surfaceFolded, target.foldedChars, dpScratch: &dpScratch)
            let maxLen = max(surfaceCount, target.normalizedCount)
            let similarity = 1.0 - distance / Double(max(1, maxLen))
            let maxEdits: Double = isMultiWord
                ? (tightMultiWord ? 1.0 : (skelMatch ? 2.2 : 1.15))
                : (maxLen <= 5 ? 1.0 : (maxLen <= 9 ? 2.0 : 3.0))
            let minSimilarity = isMultiWord
                ? (tightMultiWord ? 0.85 : 0.78)
                : (skelMatch ? 0.58 : 0.72)

            if !isMultiWord && maxLen <= 5 && distance > 0.6 {
                guard target.initialGroup == surfaceInit else { continue }
            }
            guard target.initialGroup == surfaceInit || distance <= 1.0 else { continue }
            guard distance <= maxEdits, similarity >= minSimilarity else { continue }

            let score = similarity + (skelMatch ? 0.25 : 0.0)
            if best == nil || score > best!.score {
                best = (target.canonical, score)
            }
        }
        return best?.canonical
    }

    private static func candidateListsEqual(
        _ lhs: [(canonical: String, aliases: [String])],
        _ rhs: [(canonical: String, aliases: [String])]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for idx in lhs.indices {
            if lhs[idx].canonical != rhs[idx].canonical || lhs[idx].aliases != rhs[idx].aliases {
                return false
            }
        }
        return true
    }

    private static func hasWhitespaceOrHyphenGap(
        in text: NSString,
        from firstRange: NSRange,
        to secondRange: NSRange
    ) -> Bool {
        let gapStart = firstRange.location + firstRange.length
        let gapLen = secondRange.location - gapStart
        guard gapLen > 0, gapStart >= 0, gapStart + gapLen <= text.length else { return false }
        let gap = text.substring(with: NSRange(location: gapStart, length: gapLen))
        return gap.unicodeScalars.allSatisfy { $0 == " " || $0 == "\t" || $0 == "-" }
    }

    /// Recheck the current block list after background ranking, before applying any learned corrections.
    func applyRankedRecovery(to text: String, candidates: [(canonical: String, aliases: [String])]) -> String {
        guard !text.isEmpty, !candidates.isEmpty else { return text }
        guard !blockedWords.isEmpty else { return applyContextualPhoneticRecovery(to: text, candidates: candidates) }
        let blocks = blocksByCanonical()
        let lowerText = text.lowercased()
        let allowed = candidates.compactMap { candidate -> (canonical: String, aliases: [String])? in
            let key = Self.sanitizeTerm(candidate.canonical).lowercased()
            guard let heard = blocks[key] else { return candidate }
            guard !heard.contains(""), !heard.contains(where: { lowerText.contains($0) }) else { return nil }
            let aliases = candidate.aliases.filter { !heard.contains(Self.sanitizeTerm($0).lowercased()) }
            guard candidate.aliases.isEmpty || !aliases.isEmpty else { return nil }
            return (candidate.canonical, aliases)
        }
        return applyContextualPhoneticRecovery(to: text, candidates: allowed)
    }

    /// Applies screen-context and high-confidence Mac-repository phonetic/alias recovery without altering common English words.
    func applyContextualPhoneticRecovery(
        to text: String,
        candidates: [(canonical: String, aliases: [String])]
    ) -> String {
        guard !text.isEmpty, !candidates.isEmpty else { return text }

        let protectedKeys = protectedNormalizedKeys()
        let compiledAliases: CompiledRuleSet?
        let targets: [PhoneticTarget]
        let acronym3Keys: Set<String>
        let minTargetNormLen: Int
        let maxTargetNormLen: Int

        if let cached = cachedContextualRecovery,
           Self.candidateListsEqual(cached.candidates, candidates)
        {
            compiledAliases = cached.aliasRules
            targets = cached.targets
            acronym3Keys = cached.acronym3Keys
            minTargetNormLen = cached.minTargetNormLen
            maxTargetNormLen = cached.maxTargetNormLen
        } else {
            // Apply confirmed repo aliases first via trie, then phonetic recovery for near-miss transcriptions.
            var aliasRules: [ReplacementRule] = []
            // Only reuse the previous list's immutable targets. Rebuild aliases and preserve this request's order.
            var previous: [String: PhoneticTarget] = [:]
            if let cached = cachedContextualRecovery {
                for target in cached.targets.prefix(400) { previous[target.canonical] = target }
            }
            var builtTargets: [PhoneticTarget] = []
            builtTargets.reserveCapacity(candidates.count)
            var builtAcronym3Keys = Set<String>()
            var targetSeen = Set<String>()
            var minLen = Int.max
            var maxLen = 0

            func appendTarget(_ target: PhoneticTarget) {
                builtTargets.append(target)
                if target.isShortAcronym && target.normalizedCount == 3 {
                    builtAcronym3Keys.insert(target.normalized)
                }
                minLen = min(minLen, target.normalizedCount)
                maxLen = max(maxLen, target.normalizedCount)
            }

            for candidate in candidates {
                let clean = Self.sanitizeTerm(candidate.canonical)
                guard !clean.isEmpty else { continue }
                for alias in candidate.aliases {
                    let cleanAlias = Self.sanitizeTerm(alias)
                    if !cleanAlias.isEmpty, !isBlockedPair(heard: cleanAlias, canonical: clean) {
                        aliasRules.append(ReplacementRule(phrase: cleanAlias, canonical: clean))
                    }
                }
                guard !isBlockedWord(clean) else { continue }
                if let target = previous[clean] {
                    if targetSeen.insert(target.normalized).inserted { appendTarget(target) }
                    continue
                }
                let norm = Self.normalizedAlphaNumeric(clean)
                guard norm.count >= 3,
                      !protectedKeys.contains(norm),
                      !Self.commonWords.contains(norm),
                      !DictationCommonEnglishLexicon.isCommonWord(norm),
                      clean.contains(" ") || !DictationVocabularyExtractor.isGenericEnglishTerm(
                          clean,
                          isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
                      ),
                      targetSeen.insert(norm).inserted
                else { continue }
                let hasLowercase = clean.unicodeScalars.contains { CharacterSet.lowercaseLetters.contains($0) }
                let upperAndDigitCount = clean.unicodeScalars.filter {
                    CharacterSet.uppercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0)
                }.count
                let isAcronym = norm.count >= 2 && (
                    (norm.count <= 3 && upperAndDigitCount >= 2) ||
                    (!hasLowercase && upperAndDigitCount >= 2 && norm.count <= 6)
                )
                if let target = Self.makePhoneticTarget(
                    canonical: clean,
                    normalized: norm,
                    isShortAcronym: isAcronym
                ) {
                    appendTarget(target)
                }
            }

            compiledAliases = aliasRules.isEmpty
                ? nil
                : Self.compileRules(aliasRules, normalizeApostrophes: true, allowPossessiveStem: true)
            targets = builtTargets
            acronym3Keys = builtAcronym3Keys
            minTargetNormLen = minLen
            maxTargetNormLen = maxLen
            cachedContextualRecovery = (
                candidates,
                compiledAliases,
                targets,
                acronym3Keys,
                minTargetNormLen,
                maxTargetNormLen
            )
        }

        var result = text
        var confirmed = IndexSet()
        if let compiledAliases {
            let pass = Self.applyCompiled(compiledAliases, to: text, protectedSpans: [], recordWrittenSpans: true)
            result = pass.text
            for span in pass.protectedSpans { confirmed.insert(integersIn: span.location..<NSMaxRange(span)) }
        }
        guard !targets.isEmpty else { return result }

        let tokens = Self.wordTokens(in: result)
        guard !tokens.isEmpty else { return result }

        let nsResult = result as NSString
        func overlapsAlias(_ range: NSRange) -> Bool {
            !confirmed.isEmpty && confirmed.intersects(integersIn: range.location..<NSMaxRange(range))
        }
        var replacements: [(range: NSRange, canonical: String)] = []
        var idx = 0
        while idx < tokens.count {
            if overlapsAlias(tokens[idx].range) {
                idx += 1
                continue
            }
            if idx + 2 < tokens.count,
               !overlapsAlias(NSUnionRange(tokens[idx].range, tokens[idx + 2].range)),
               Self.hasWhitespaceOrHyphenGap(in: nsResult, from: tokens[idx].range, to: tokens[idx + 1].range),
               Self.hasWhitespaceOrHyphenGap(in: nsResult, from: tokens[idx + 1].range, to: tokens[idx + 2].range)
            {
                let n1 = tokens[idx].normalized
                let n2 = tokens[idx + 1].normalized
                let n3 = tokens[idx + 2].normalized
                // Spelled initials must match a known acronym exactly. Never guess a three-letter name.
                if !acronym3Keys.isEmpty, n1.count == 1, n2.count == 1, n3.count == 1,
                   tokens[idx...(idx + 2)].allSatisfy({ $0.surface.count == 1 && $0.surface.first?.isLetter == true }),
                   acronym3Keys.contains(n1 + n2 + n3),
                   let exact = targets.first(where: { $0.isShortAcronym && $0.normalized == n1 + n2 + n3 }) {
                    let range = NSUnionRange(tokens[idx].range, tokens[idx + 2].range)
                    if !isBlockedPair(heard: nsResult.substring(with: range), canonical: exact.canonical) {
                        replacements.append((range, exact.canonical))
                        idx += 3
                        continue
                    }
                }
                let n2Allowed = !Self.nonMergeFunctionWords.contains(n2) || Self.connectorWords.contains(n2)
                if !Self.nonMergeFunctionWords.contains(n1),
                   n2Allowed,
                   !Self.nonMergeFunctionWords.contains(n3)
                {
                    let combined = n1 + n2 + n3
                    let threeWordRange = NSUnionRange(tokens[idx].range, tokens[idx + 2].range)
                    let threeWordSurface = nsResult.substring(with: threeWordRange)
                    if combined.count >= 5,
                       combined.count >= minTargetNormLen - 3,
                       combined.count <= maxTargetNormLen + 3,
                       let match = Self.bestPhoneticMatch(
                           normalizedSurface: combined,
                           isMultiWord: true,
                           targets: targets,
                           tightMultiWord: true
                       ),
                       !isBlockedPair(heard: threeWordSurface, canonical: match),
                       !match.contains(" ")
                           || Self.normalizedAlphaNumeric(match) != combined
                           || match != threeWordSurface
                    {
                        replacements.append((threeWordRange, match))
                        idx += 3
                        continue
                    }
                }
            }

            if idx + 1 < tokens.count,
               !overlapsAlias(NSUnionRange(tokens[idx].range, tokens[idx + 1].range)),
               Self.hasWhitespaceOrHyphenGap(in: nsResult, from: tokens[idx].range, to: tokens[idx + 1].range)
            {
                let n1 = tokens[idx].normalized
                let n2 = tokens[idx + 1].normalized
                if !Self.nonMergeFunctionWords.contains(n1) && !Self.nonMergeFunctionWords.contains(n2) {
                    let combined = n1 + n2
                    let twoWordRange = NSUnionRange(tokens[idx].range, tokens[idx + 1].range)
                    let twoWordSurface = nsResult.substring(with: twoWordRange)
                    if combined.count >= 5,
                       combined.count >= minTargetNormLen - 3,
                       combined.count <= maxTargetNormLen + 3,
                       let match = Self.bestPhoneticMatch(
                           normalizedSurface: combined,
                           isMultiWord: true,
                           targets: targets,
                           tightMultiWord: true
                       ),
                       !isBlockedPair(heard: twoWordSurface, canonical: match),
                       !match.contains(" ")
                           || Self.normalizedAlphaNumeric(match) != combined
                           || match != twoWordSurface
                    {
                        replacements.append((twoWordRange, match))
                        idx += 2
                        continue
                    }
                }
            }

            let tok = tokens[idx]
            let allowThreeCharAcronym = tok.normalized.count == 3
                && (!isProtectedEnglishWord(tok.normalized, knownKeys: protectedKeys)
                    || acronym3Keys.contains(tok.normalized))
            let allowToken = tok.normalized.count >= 4
                ? !isProtectedEnglishWord(tok.normalized, knownKeys: protectedKeys)
                : allowThreeCharAcronym
            if allowToken,
               tok.normalized.count >= minTargetNormLen - 3,
               tok.normalized.count <= maxTargetNormLen + 3,
               !protectedKeys.contains(tok.normalized),
               let match = Self.bestPhoneticMatch(
                   normalizedSurface: tok.normalized,
                   isMultiWord: false,
                   targets: targets
               ),
               !isBlockedPair(heard: tok.surface, canonical: match),
               match != tok.surface
            {
                replacements.append((tok.range, match))
            }
            idx += 1
        }

        guard !replacements.isEmpty else { return result }
        let mutable = NSMutableString(string: result)
        for item in replacements.reversed() {
            mutable.replaceCharacters(in: item.range, with: item.canonical)
        }
        return mutable as String
    }

    /// Folds common phonetic digraphs (`ph->f`, `ck->k`) and geminate repeats in a single zero-intermediate-String pass.
    private static func acousticFold(_ input: String) -> [Character] {
        let chars = Array(input)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let mapped: Character
            if i + 1 < chars.count {
                if chars[i] == "p" && chars[i + 1] == "h" {
                    mapped = "f"
                    i += 2
                } else if chars[i] == "c" && chars[i + 1] == "k" {
                    mapped = "k"
                    i += 2
                } else {
                    mapped = chars[i]
                    i += 1
                }
            } else {
                mapped = chars[i]
                i += 1
            }
            if out.last != mapped {
                out.append(mapped)
            }
        }
        return out
    }

    /// Weighted Damerau-Levenshtein distance reusing a flat 1D scratch buffer to avoid inner-loop heap allocations.
    private static func acousticEditDistance(_ s: [Character], _ t: [Character], dpScratch: inout [Double]) -> Double {
        if s.isEmpty { return Double(t.count) }
        if t.isEmpty { return Double(s.count) }
        let m = s.count
        let n = t.count
        let stride = n + 1
        let needed = (m + 1) * stride
        if dpScratch.count < needed {
            dpScratch = [Double](repeating: 0.0, count: needed)
        }
        for i in 0...m { dpScratch[i * stride] = Double(i) }
        for j in 0...n { dpScratch[j] = Double(j) }

        for i in 1...m {
            let row = i * stride
            let prevRow = (i - 1) * stride
            for j in 1...n {
                let subCost = substitutionCost(s[i - 1], t[j - 1])
                var best = min(
                    dpScratch[prevRow + j] + 1.0,
                    dpScratch[row + j - 1] + 1.0,
                    dpScratch[prevRow + j - 1] + subCost
                )
                if i > 1, j > 1, s[i - 1] == t[j - 2], s[i - 2] == t[j - 1] {
                    best = min(best, dpScratch[(i - 2) * stride + (j - 2)] + 0.55)
                }
                dpScratch[row + j] = best
            }
        }
        return dpScratch[m * stride + n]
    }

    private static func charEditDistance(_ s: [Character], _ t: [Character], rowScratch: inout [Int]) -> Int {
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        let n = t.count
        if rowScratch.count < n + 1 {
            rowScratch = [Int](repeating: 0, count: n + 1)
        }
        for j in 0...n { rowScratch[j] = j }
        for i in 1...s.count {
            var diagPrev = rowScratch[0]
            rowScratch[0] = i
            for j in 1...n {
                let upper = rowScratch[j]
                let left = rowScratch[j - 1]
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                rowScratch[j] = min(upper + 1, left + 1, diagPrev + cost)
                diagPrev = upper
            }
        }
        return rowScratch[n]
    }

    private static func substitutionCost(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0.0 }
        switch (a, b) {
        case ("p", "b"), ("b", "p"),
             ("t", "d"), ("d", "t"),
             ("f", "v"), ("v", "f"),
             ("w", "v"), ("v", "w"),
             ("s", "z"), ("z", "s"),
             ("m", "n"), ("n", "m"):
            return 0.45
        case ("k", _), ("c", _), ("q", _), ("g", _):
            return (b == "k" || b == "c" || b == "q" || b == "g") ? 0.45 : 1.0
        case ("a", _), ("e", _), ("i", _), ("o", _), ("u", _):
            return (b == "a" || b == "e" || b == "i" || b == "o" || b == "u") ? 0.45 : 1.0
        default:
            return 1.0
        }
    }

    /// Extracts code/domain symbols (CamelCase, UPPERCASE acronyms, filenames) from an active window title.
    static func extractContextVocabulary(fromWindowTitle title: String?, maxTerms: Int = 12) -> [String] {
        DictationVocabularyExtractor.extractContextSymbols(fromWindowTitle: title, maxTerms: maxTerms)
    }

    // MARK: - Snippets

    func addSnippet(keyword: String, expansion: String) {
        let cleanKw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKw.isEmpty else { return }
        let snippet = DictationSnippet(keyword: cleanKw, expansion: expansion)
        snippets.append(snippet)
        saveSnippets()
    }

    func deleteSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        saveSnippets()
    }

    func applySnippets(_ text: String) -> String {
        guard !snippets.isEmpty else { return text }
        return Self.applyCompiled(snippetRules(), to: text)
    }

    private func loadSnippets() {
        guard FileManager.default.fileExists(atPath: snippetsFileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: snippetsFileURL)
        } catch {
            canSaveSnippets = false
            Self.logger.error("Failed to read dictation snippets; writes disabled: \(error.localizedDescription)")
            return
        }
        let decoder = JSONDecoder()
        if let list = try? decoder.decode([DictationSnippet].self, from: data) {
            snippets = list
            return
        }
        if let failable = try? decoder.decode([FailableDecodable<DictationSnippet>].self, from: data) {
            let salvaged = failable.compactMap(\.value)
            let backedUp = Self.backupFile(at: snippetsFileURL, tag: "corrupt") != nil
            if !salvaged.isEmpty {
                snippets = salvaged
                if backedUp {
                    saveSnippets()
                } else {
                    canSaveSnippets = false
                }
                Self.logger.error("Salvaged \(salvaged.count)/\(failable.count) dictation snippets after partial decode failure")
                return
            }
        }
        _ = Self.backupFile(at: snippetsFileURL, tag: "corrupt")
        canSaveSnippets = false
        Self.logger.error("Failed to decode dictation snippets; preserving existing file and disabling writes")
    }

    private func saveSnippets() {
        guard canSaveSnippets else { return }
        do {
            let dir = snippetsFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            let data = try encoder.encode(snippets)
            try data.write(to: snippetsFileURL, options: .atomic)
        } catch {
            Self.logger.error("Failed to save dictation snippets: \(error.localizedDescription)")
        }
    }

    // MARK: - Import & Export

    func importFromText(_ content: String) -> Int {
        withDeferredSaves {
            importFromTextBody(content)
        }
    }

    private func importFromTextBody(_ content: String) -> Int {
        let sanitizedContent = Self.stripControlCharactersPreservingNewlinesAndTabs(content)
        var count = 0
        // Check if JSON
        if let data = sanitizedContent.data(using: .utf8) {
            if let decoded = try? JSONDecoder().decode([CustomWord].self, from: data) {
                for word in decoded {
                    let cleanCanon = Self.sanitizeTerm(word.canonical)
                    guard !cleanCanon.isEmpty else { continue }
                    addWord(canonical: cleanCanon, aliases: word.aliases, category: word.category)
                    count += 1
                }
                return count
            }
            // Object wrapper format { "words": [...] }
            struct WordsFileWrapper: Decodable {
                struct RawWord: Decodable {
                    let canonical: String
                    let aliases: [String]?
                    let category: String?
                }
                let words: [RawWord]
            }
            if let wrapper = try? JSONDecoder().decode(WordsFileWrapper.self, from: data) {
                for w in wrapper.words {
                    let cleanCanon = Self.sanitizeTerm(w.canonical)
                    guard !cleanCanon.isEmpty else { continue }
                    addWord(canonical: cleanCanon, aliases: w.aliases ?? [], category: w.category ?? "general")
                    count += 1
                }
                return count
            }
        }

        // Structured RFC-4180 CSV spreadsheet (preferred when structured header or CSV syntax matches)
        if CustomWordsCSV.looksLikeStructuredCSV(sanitizedContent)
            || (sanitizedContent.contains("\"") && sanitizedContent.contains(","))
        {
            if let rows = try? CustomWordsCSV.parse(sanitizedContent), !rows.isEmpty {
                for row in rows {
                    let cleanCanon = Self.sanitizeTerm(row.canonical)
                    guard !cleanCanon.isEmpty else { continue }
                    addWord(canonical: cleanCanon, aliases: row.aliases, category: row.category)
                    count += 1
                }
                return count
            }
        }

        // Plain text or legacy list: one per line
        // ("canonical -> alias1, alias2", "canonical: alias", or CSV "canonical,alias1,alias2")
        let lines = sanitizedContent.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            if trimmed.contains("->") {
                let parts = trimmed.components(separatedBy: "->")
                let canonical = Self.sanitizeTerm(parts[0])
                guard !canonical.isEmpty else { continue }
                let aliases = parts.count > 1
                    ? parts[1].components(separatedBy: ",").map { Self.sanitizeTerm($0) }
                    : []
                addWord(canonical: canonical, aliases: aliases)
                count += 1
            } else if trimmed.contains(":") {
                let parts = trimmed.components(separatedBy: ":")
                let canonical = Self.sanitizeTerm(parts[0])
                guard !canonical.isEmpty else { continue }
                let aliases = parts.count > 1
                    ? parts[1].components(separatedBy: ",").map { Self.sanitizeTerm($0) }
                    : []
                addWord(canonical: canonical, aliases: aliases)
                count += 1
            } else if trimmed.contains(",") {
                let parts = trimmed.components(separatedBy: ",")
                    .map { Self.sanitizeTerm($0) }
                    .filter { !$0.isEmpty }
                if let canonical = parts.first {
                    addWord(canonical: canonical, aliases: Array(parts.dropFirst()))
                    count += 1
                }
            } else {
                let canonical = Self.sanitizeTerm(trimmed)
                guard !canonical.isEmpty else { continue }
                addWord(canonical: canonical)
                count += 1
            }
        }
        return count
    }

    func importFromFile(at url: URL) throws -> Int {
        let content = try String(contentsOf: url, encoding: .utf8)
        if url.pathExtension.lowercased() == "csv" {
            let rows = try CustomWordsCSV.parse(content)
            withDeferredSaves {
                for row in rows {
                    addWord(canonical: row.canonical, aliases: row.aliases, category: row.category)
                }
            }
            return rows.count
        }
        return importFromText(content)
    }

    func exportToJSON(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(words)
        try data.write(to: url, options: .atomic)
    }

    func exportToCSV(to url: URL) throws {
        let csv = CustomWordsCSV.encode(words: words)
        guard let data = csv.data(using: .utf8) else { return }
        try data.write(to: url, options: .atomic)
    }

    func exportToPlainText(to url: URL) throws {
        let lines = words.map { word in
            word.aliases.isEmpty ? word.canonical : "\(word.canonical) -> \(word.aliases.joined(separator: ", "))"
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Persistence

    @discardableResult
    private static func backupFile(at url: URL, tag: String) -> URL? {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        let stamp = Int(Date().timeIntervalSince1970)
        var candidate = dir.appendingPathComponent("\(stem).\(tag)-\(stamp).\(ext)")
        var suffix = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem).\(tag)-\(stamp)-\(suffix).\(ext)")
            suffix += 1
        }
        do {
            try fm.copyItem(at: url, to: candidate)
            return candidate
        } catch {
            logger.error("Failed to back up \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    private func loadBlockedWords() {
        guard FileManager.default.fileExists(atPath: blockedWordsFileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: blockedWordsFileURL)
        } catch {
            canSaveBlockedWords = false
            Self.logger.error("Failed to read blocked words; writes disabled: \(error.localizedDescription)")
            return
        }
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(BlockedWordsFile.self, from: data) {
            blockedFileID = file.fileID
            blockedWords = file.entries.sorted { $0.blockedAt > $1.blockedAt }
            return
        }
        if let partial = try? decoder.decode(SalvageBlockedWordsFile.self, from: data) {
            let salvaged = partial.entries.compactMap(\.value)
            let backedUp = Self.backupFile(at: blockedWordsFileURL, tag: "corrupt") != nil
            if partial.entries.isEmpty || !salvaged.isEmpty {
                blockedFileID = partial.fileID ?? UUID()
                blockedWords = salvaged.sorted { $0.blockedAt > $1.blockedAt }
                if backedUp {
                    saveBlockedWords()
                } else {
                    canSaveBlockedWords = false
                }
                Self.logger.error(
                    "Salvaged \(salvaged.count)/\(partial.entries.count) blocked words after partial decode failure")
                return
            }
        }
        _ = Self.backupFile(at: blockedWordsFileURL, tag: "corrupt")
        canSaveBlockedWords = false
        Self.logger.error("Failed to decode blocked words; preserving existing file and disabling writes")
    }

    private func saveBlockedWords() {
        guard canSaveBlockedWords else { return }
        if deferredSaves > 0 {
            needsSaveBlockedWords = true
            return
        }
        do {
            let dir = blockedWordsFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            let file = BlockedWordsFile(fileID: blockedFileID, entries: blockedWords)
            let data = try encoder.encode(file)
            try data.write(to: blockedWordsFileURL, options: .atomic)
        } catch {
            Self.logger.error("Failed to save blocked words: \(error.localizedDescription)")
        }
    }

    private static func sanitizeLoadedWords(_ decoded: [CustomWord]) -> (words: [CustomWord], didMutate: Bool) {
        var didMutate = false
        var cleaned: [CustomWord] = []
        cleaned.reserveCapacity(decoded.count)

        for var word in decoded {
            let cleanCanonical = sanitizeTerm(word.canonical)
            guard !cleanCanonical.isEmpty else {
                didMutate = true
                continue
            }

            var seenAliases = Set<String>()
            var cleanAliases: [String] = []
            var hadRawAliasDrop = false
            for alias in word.aliases {
                let cleanAlias = sanitizeTerm(alias)
                guard !cleanAlias.isEmpty else {
                    didMutate = true
                    hadRawAliasDrop = true
                    continue
                }
                if seenAliases.insert(cleanAlias.lowercased()).inserted {
                    cleanAliases.append(cleanAlias)
                } else {
                    didMutate = true
                }
            }

            if word.isAutoLearned {
                // Only scrub case-only identity aliases; keep previously-saved pairs intact across heuristic updates.
                let canonicalLower = cleanCanonical.lowercased()
                let filteredAliases = cleanAliases.filter { $0.lowercased() != canonicalLower }
                let strippedIdentity = filteredAliases.count != cleanAliases.count
                if strippedIdentity {
                    cleanAliases = filteredAliases
                    didMutate = true
                }
                if cleanAliases.isEmpty && (strippedIdentity || hadRawAliasDrop || !word.aliases.isEmpty) {
                    didMutate = true
                    continue
                }
            }

            let rawCategory = sanitizeTerm(word.category)
            let cleanCategory = rawCategory.isEmpty ? "general" : rawCategory
            if cleanCanonical != word.canonical
                || cleanAliases != word.aliases
                || cleanCategory != word.category
            {
                didMutate = true
                word.canonical = cleanCanonical
                word.aliases = cleanAliases
                word.category = cleanCategory
            }
            cleaned.append(word)
        }

        return (cleaned, didMutate)
    }

    private func loadWords() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            canSaveWords = false
            Self.logger.error("Failed to read custom words; writes disabled: \(error.localizedDescription)")
            return
        }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode([CustomWord].self, from: data) {
            let sanitized = Self.sanitizeLoadedWords(decoded)
            words = sanitized.words
            if sanitized.didMutate {
                if Self.backupFile(at: fileURL, tag: "legacy") != nil {
                    save()
                } else {
                    canSaveWords = false
                }
            }
            return
        }
        if let failable = try? decoder.decode([FailableDecodable<CustomWord>].self, from: data) {
            let salvaged = failable.compactMap(\.value)
            let backedUp = Self.backupFile(at: fileURL, tag: "corrupt") != nil
            if !salvaged.isEmpty {
                words = Self.sanitizeLoadedWords(salvaged).words
                if backedUp {
                    save()
                } else {
                    canSaveWords = false
                }
                Self.logger.error("Salvaged \(salvaged.count)/\(failable.count) custom words after partial decode failure")
                return
            }
        }
        _ = Self.backupFile(at: fileURL, tag: "corrupt")
        canSaveWords = false
        Self.logger.error("Failed to decode custom words; preserving existing file and disabling writes")
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func writeAtomically(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stage = dir.appending(path: UUID().uuidString + ".tmp")
        guard FileManager.default.createFile(
            atPath: stage.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: stage) }
        let handle = try FileHandle(forWritingTo: stage)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(stage.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private func mergeWordRepositoryIfNeeded() {
        guard canSaveWords, canSaveBlockedWords else { return }
        let fm = FileManager.default
        let wordsPath = Self.canonicalPath(fileURL)
        let snippetsPath = Self.canonicalPath(snippetsFileURL)
        let blockedPath = Self.canonicalPath(blockedWordsFileURL)
        let markerPath = Self.canonicalPath(repoMergeMarkerURL)
        guard markerPath != wordsPath, markerPath != snippetsPath, markerPath != blockedPath else {
            Self.logger.error("Aborting repo merge due to aliased marker path")
            return
        }

        if fm.fileExists(atPath: repoMergeMarkerURL.path) {
            guard let markerData = try? Data(contentsOf: repoMergeMarkerURL),
                  let marker = try? JSONDecoder().decode(RepoMergeMarker.self, from: markerData),
                  marker.version == 1,
                  marker.sourceSHA256.count == 64,
                  marker.addedCount >= 0,
                  marker.mergedAliasesCount >= 0,
                  marker.sourceEntriesConsidered >= 0
            else {
                Self.logger.error("Repo merge marker is unreadable or invalid; failing closed")
                return
            }
            return
        }

        let sourceURL: URL
        if fm.fileExists(atPath: wordRepositoryFileURL.path) {
            sourceURL = wordRepositoryFileURL
        } else if !explicitWordRepositoryFileURL,
                  Bundle.main.bundleIdentifier == "com.sauravsz.szcast"
        {
            let legacy = fm.homeDirectoryForCurrentUser
                .appending(path: "Library/Application Support/szcast/dictation-word-repo-v2.json")
            guard fm.fileExists(atPath: legacy.path) else { return }
            sourceURL = legacy
        } else {
            return
        }

        let sourcePath = Self.canonicalPath(sourceURL)
        guard sourcePath != wordsPath,
              sourcePath != snippetsPath,
              sourcePath != blockedPath,
              sourcePath != markerPath
        else {
            Self.logger.error("Aborting repo merge due to aliased repository path")
            return
        }

        let sourceData: Data
        do {
            sourceData = try Data(contentsOf: sourceURL)
        } catch {
            Self.logger.error("Failed to read word repository for merge: \(error.localizedDescription)")
            return
        }
        guard let snapshot = try? JSONDecoder().decode(WordRepoSnapshot.self, from: sourceData),
              snapshot.version == 2,
              snapshot.decisions.removed.allSatisfy({ $0.count == 32 })
        else {
            Self.logger.error("Word repository is corrupt or unsupported version; skipping merge")
            return
        }
        guard !snapshot.entries.isEmpty else { return }

        let sourceSHA256 = SHA256.hash(data: sourceData).map { String(format: "%02x", $0) }.joined()
        let workspaceSources: Set<DictationWordSource> = [.markdown, .folder, .file]
        var mergedWords = words
        var canonicalIndex: [String: Int] = [:]
        canonicalIndex.reserveCapacity(mergedWords.count)
        for (idx, word) in mergedWords.enumerated() {
            let key = Self.sanitizeTerm(word.canonical).lowercased()
            if !key.isEmpty, canonicalIndex[key] == nil {
                canonicalIndex[key] = idx
            }
        }

        var didChange = false
        var addedCount = 0
        var mergedAliasesCount = 0
        var sourceEntriesConsidered = 0

        for entry in snapshot.entries {
            guard !entry.sources.isEmpty else { continue }
            let nonWorkspaceSources = entry.sources.subtracting(workspaceSources)
            let effectiveSources: Set<DictationWordSource>
            if !nonWorkspaceSources.isEmpty {
                effectiveSources = nonWorkspaceSources
            } else if entry.editLearnCount > 0 && !entry.aliases.isEmpty {
                effectiveSources = [.learned]
            } else {
                continue
            }

            let cleanCanonical = DictationVocabularyExtractor.sanitizeTerm(entry.canonical)
            let canonicalLower = cleanCanonical.lowercased()
            guard !cleanCanonical.isEmpty,
                  cleanCanonical.rangeOfCharacter(from: .letters) != nil,
                  !snapshot.decisions.excludes(cleanCanonical),
                  !isBlockedWord(cleanCanonical),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(cleanCanonical),
                  !DictationVocabularyExtractor.looksLikeSecretValue(cleanCanonical)
            else { continue }

            var cleanAliases: [String] = []
            var seenAliasKeys = Set<String>()
            for rawAlias in entry.aliases {
                let cleanAlias = DictationVocabularyExtractor.sanitizeTerm(rawAlias)
                let aliasLower = cleanAlias.lowercased()
                guard !cleanAlias.isEmpty,
                      aliasLower != canonicalLower,
                      !snapshot.decisions.excludes(cleanAlias),
                      !isBlockedPair(heard: cleanAlias, canonical: cleanCanonical),
                      !DictationVocabularyExtractor.isSensitiveTextOrPath(cleanAlias),
                      !DictationVocabularyExtractor.looksLikeSecretValue(cleanAlias),
                      seenAliasKeys.insert(aliasLower).inserted
                else { continue }
                cleanAliases.append(cleanAlias)
            }

            guard entry.editLearnCount > 0 || effectiveSources.contains(.learned) || !cleanAliases.isEmpty,
                  !nonWorkspaceSources.isEmpty || (entry.editLearnCount > 0 && !cleanAliases.isEmpty)
            else { continue }
            sourceEntriesConsidered += 1

            if let existingIdx = canonicalIndex[canonicalLower] {
                var existing = mergedWords[existingIdx]
                var existingAliasKeys = Set(existing.aliases.map { Self.sanitizeTerm($0).lowercased() })
                var entryChanged = false
                for alias in cleanAliases {
                    let aliasLower = alias.lowercased()
                    if let ownerIdx = canonicalIndex[aliasLower], ownerIdx != existingIdx {
                        continue
                    }
                    if existingAliasKeys.insert(aliasLower).inserted {
                        existing.aliases.append(alias)
                        mergedAliasesCount += 1
                        entryChanged = true
                    }
                }
                if existing.isAutoLearned {
                    existing.isAutoLearned = false
                    entryChanged = true
                }
                if entryChanged {
                    mergedWords[existingIdx] = existing
                    didChange = true
                }
            } else {
                let filteredAliases = cleanAliases.filter { canonicalIndex[$0.lowercased()] == nil }
                let category = effectiveSources.contains(.app)
                    ? "tech"
                    : (effectiveSources.contains(.learned) ? "learned" : "general")
                let newWord = CustomWord(
                    canonical: cleanCanonical,
                    aliases: filteredAliases,
                    category: category,
                    isAutoLearned: false,
                    createdAt: entry.lastSeenAt
                )
                canonicalIndex[canonicalLower] = mergedWords.count
                mergedWords.append(newWord)
                addedCount += 1
                didChange = true
            }
        }

        if didChange {
            if fm.fileExists(atPath: fileURL.path),
               Self.backupFile(at: fileURL, tag: "pre-repo-merge") == nil
            {
                Self.logger.error("Aborting repo merge because pre-merge backup failed")
                return
            }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted]
                let data = try encoder.encode(mergedWords)
                try Self.writeAtomically(data, to: fileURL)
            } catch {
                Self.logger.error("Failed to persist merged custom words: \(error.localizedDescription)")
                return
            }
            withDeferredSaves {
                words = mergedWords
            }
        }

        do {
            let marker = RepoMergeMarker(
                version: 1,
                mergedAt: Date(),
                sourceSHA256: sourceSHA256,
                addedCount: addedCount,
                mergedAliasesCount: mergedAliasesCount,
                sourceEntriesConsidered: sourceEntriesConsidered
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            let markerData = try encoder.encode(marker)
            try Self.writeAtomically(markerData, to: repoMergeMarkerURL)
        } catch {
            Self.logger.error("Failed to persist repo merge marker: \(error.localizedDescription)")
        }
    }

    private func save() {
        guard canSaveWords else { return }
        if deferredSaves > 0 {
            needsSaveWords = true
            return
        }
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            let data = try encoder.encode(words)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.logger.error("Failed to save custom words: \(error.localizedDescription)")
        }
    }

    // MARK: - Pack Data Loader

    func loadedTermsCount(for pack: VocabularyPackType) -> Int {
        packTerms[pack]?.count ?? 0
    }

    private static func packResourceName(for pack: VocabularyPackType) -> String {
        switch pack {
        case .aiMl: return "ai-ml"
        default: return pack.rawValue
        }
    }

    private func loadPacks() {
        let bundlePacksURL = Bundle.main.url(forResource: "Packs", withExtension: nil)
            ?? Bundle.main.resourceURL?.appendingPathComponent("Packs")

        let devTreeURL: URL? = {
            let currentFile = URL(fileURLWithPath: #filePath)
            // #filePath: .../szcast/Features/Dictation/Service/DictationDictionaryStore.swift
            let root = currentFile
                .deletingLastPathComponent() // Service
                .deletingLastPathComponent() // Dictation
                .deletingLastPathComponent() // Features
                .deletingLastPathComponent() // szcast
            return root.appendingPathComponent("Resources/Packs")
        }()

        let appSupportPacksURL = AppPaths.applicationSupport().appendingPathComponent("Packs")

        for pack in VocabularyPackType.allCases {
            var loaded = false
            let resourceName = Self.packResourceName(for: pack)
            let filename = "\(resourceName).json"

            let candidates: [URL?] = [
                bundlePacksURL?.appendingPathComponent(filename),
                Bundle.main.url(forResource: resourceName, withExtension: "json", subdirectory: "Packs"),
                Bundle.main.url(forResource: resourceName, withExtension: "json"),
                devTreeURL?.appendingPathComponent(filename),
                appSupportPacksURL.appendingPathComponent(filename)
            ]

            for candidate in candidates.compactMap({ $0 }) {
                if FileManager.default.fileExists(atPath: candidate.path),
                   let data = try? Data(contentsOf: candidate),
                   let dict = try? JSONDecoder().decode([String: [String]].self, from: data),
                   !dict.isEmpty {
                    packTerms[pack] = dict
                    loaded = true
                    Self.logger.info("Loaded \(dict.count) terms for pack '\(pack.rawValue)' from \(candidate.path)")
                    break
                }
            }

            if !loaded {
                packTerms[pack] = [:]
                Self.logger.warning("Vocabulary pack '\(pack.rawValue)' (\(filename)) not found in bundle or disk")
            }
        }
    }
}
