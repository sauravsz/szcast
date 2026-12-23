import CryptoKit
import Foundation
import OSLog
import Synchronization

/// Thread-safe O(1) lowercase English dictionary backed by macOS's built-in lexicon.
nonisolated enum DictationCommonEnglishLexicon {
    private static let lowercaseWords: Set<String> = {
        guard let raw = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else {
            return []
        }
        var set = Set<String>()
        set.reserveCapacity(220_000)
        for line in raw.split(whereSeparator: \.isNewline) {
            guard let first = line.first, first.isLowercase else { continue }
            set.insert(String(line))
        }
        return set
    }()

    static func warmUp() {
        _ = lowercaseWords.isEmpty
    }

    static func isCommonWord(_ raw: String) -> Bool {
        let w = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard w.count >= 2, !lowercaseWords.isEmpty else { return false }
        if lowercaseWords.contains(w) { return true }
        if w.hasSuffix("ies"), w.count > 4, lowercaseWords.contains(String(w.dropLast(3)) + "y") { return true }
        if w.hasSuffix("es"), w.count > 3, lowercaseWords.contains(String(w.dropLast(2))) { return true }
        if w.hasSuffix("s"), w.count > 3, lowercaseWords.contains(String(w.dropLast(1))) { return true }
        if w.hasSuffix("ed"), w.count > 4 {
            let base = String(w.dropLast(2))
            if lowercaseWords.contains(base) || lowercaseWords.contains(base + "e") { return true }
        }
        if w.hasSuffix("ing"), w.count > 5 {
            let base = String(w.dropLast(3))
            if lowercaseWords.contains(base) || lowercaseWords.contains(base + "e") { return true }
        }
        if w.hasSuffix("ly"), w.count > 4, lowercaseWords.contains(String(w.dropLast(2))) { return true }
        return false
    }

    static func phoneticKey(_ input: String) -> String {
        var s = input.lowercased()
        for (pair, repl) in [
            ("ph", "f"), ("gh", "g"), ("kn", "n"), ("wr", "r"), ("sh", "x"),
            ("ch", "x"), ("ti", "x"), ("ci", "x"), ("qu", "k")
        ] {
            s = s.replacingOccurrences(of: pair, with: repl)
        }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var out = ""
        for (idx, raw) in s.enumerated() where raw.isLetter {
            let mapped: Character = switch raw {
            case "c", "q": "k"
            case "z": "s"
            case "w": "v"
            case "d": "t"
            case "b": "p"
            case "j": "g"
            default: raw
            }
            if idx > 0 && vowels.contains(mapped) { continue }
            if out.last != mapped { out.append(mapped) }
        }
        return out
    }
}

@MainActor
@Observable
final class DictationWordRepository {
    struct MacVocabularySnapshot: Sendable {
        var appTitles: [String] = []
        var focusedFolderNames: [String] = []
        var focusedFileNames: [String] = []
        var focusedMarkdownTexts: [String] = []
        var folderNames: [String] = []
        var fileNames: [String] = []
        var markdownTexts: [String] = []
        var noteTitlesAndSnippets: [String] = []
        var dictationRecords: [(text: String, bundleID: String?, date: Date)] = []
        var chatTexts: [String] = []
    }

    struct DistilledBatch: Sendable {
        let items: [(canonical: String, source: DictationWordSource, bundleID: String?, seenAt: Date, isFocused: Bool)]
        let focusedKeys: Set<String>
        let scannedAt: Date
    }

    private nonisolated static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "WordRepository")
    static let defaultMaxEntries: Int? = nil
    static let defaultCacheCap = 50_000

    // The user store is independent of the disposable context index and its rebuild lifecycle.
    private nonisolated struct Snapshot: Codable, Sendable {
        let version: Int
        let entries: [DictationWordEntry]
        let decisions: Decisions
    }

    private nonisolated struct Decisions: Codable, Sendable {
        let salt: UUID
        var removed: Set<Data>
        var clearEpoch: UUID?

        func digest(_ term: String) -> Data {
            let clean = DictationVocabularyExtractor.sanitizeTerm(term).lowercased().precomposedStringWithCanonicalMapping
            return Data(SHA256.hash(data: Data((salt.uuidString + ":" + clean).utf8)))
        }

        func excludes(_ term: String) -> Bool {
            !removed.isEmpty && removed.contains(digest(term))
        }
    }

    private nonisolated struct MigrationMarker: Codable, Sendable {
        let version: Int
    }

    private let fileURL: URL
    private let legacyMigrationURL: URL?
    private let maxEntries: Int?
    private(set) var storageUnavailable = false
    private(set) var savingDecision = false
    @ObservationIgnored private var decisions = Decisions(salt: UUID(), removed: [], clearEpoch: nil)
    @ObservationIgnored private var needsLegacyMigrationMarker = false
    @ObservationIgnored private var pendingDecision: UUID?
    @ObservationIgnored private var writeObserver: Task<Void, Never>?
    private nonisolated static let workspaceSources: Set<DictationWordSource> = [.markdown, .folder, .file]
    @ObservationIgnored private var canWrite = true
    private var acceptsInput: Bool { isEnabled && !storageUnavailable && !savingDecision }
    private var entryIndexByID: [String: Int] = [:]

    private(set) var entries: [DictationWordEntry] = []
    private(set) var sourceCounts: [DictationWordSource: Int] = [:]
    private(set) var focusedCount: Int = 0
    private(set) var lastRefreshedAt: Date?
    private(set) var isRefreshing = false

    var isEnabled: Bool = true {
        didSet {
            if oldValue && !isEnabled { withdrawWorkspace() }
        }
    }

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private let snapshotQueue: DispatchQueue
    private nonisolated final class WeakQueue: @unchecked Sendable {
        weak var queue: DispatchQueue?
        init(_ queue: DispatchQueue) { self.queue = queue }
    }
    private nonisolated static let snapshotQueues = Mutex<[URL: WeakQueue]>([:])

    private nonisolated static func sharedSnapshotQueue(for url: URL) -> DispatchQueue {
        let key = url.standardizedFileURL
        return snapshotQueues.withLock { map in
            map = map.filter { $0.value.queue != nil }
            if let existing = map[key]?.queue { return existing }
            let created = DispatchQueue(label: "szcast.dictation.word-snapshots", qos: .utility)
            map[key] = WeakQueue(created)
            return created
        }
    }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var invalidationEpoch: UInt64 = 0
    @ObservationIgnored private var cachedPhoneticKeys: [String: String] = [:]

    // Cache only lexical facts. Transcript, screen, app, blocked words and scores are per request.
    private nonisolated struct MatchToken: Sendable {
        let word: String
        let prefix: Substring
        let skeleton: String

        init(_ word: String, skeleton: String) {
            self.word = word
            prefix = word.prefix(3)
            self.skeleton = skeleton
        }

        static func prepare(_ word: String) -> Self {
            Self(word, skeleton: DictationCommonEnglishLexicon.phoneticKey(word))
        }
    }

    private nonisolated struct PreparedWord: Sendable {
        let canonical: String
        let aliases: [String]
        let tokens: [MatchToken]
        let aliasTokens: [MatchToken]
        let allowsRecovery: Bool
        let isGeneric: Bool
        let hasUppercase: Bool

        func matches(_ entry: DictationWordEntry) -> Bool {
            canonical == entry.canonical && aliases == entry.aliases
        }
    }

    private typealias RecoveryIndex = [String: PreparedWord]
    @ObservationIgnored private var recoveryIndex: RecoveryIndex = [:]
    @ObservationIgnored private var recoveryRevision: UInt64 = 0
    @ObservationIgnored private var preparedRevision: UInt64?
    @ObservationIgnored private var preparation: Task<Void, Never>?

    private func discardRecoveryIndex() {
        recoveryRevision &+= 1
        preparation?.cancel()
        preparation = nil
        preparedRevision = nil
        recoveryIndex.removeAll()
        cachedPhoneticKeys.removeAll()
    }

    /// Run while recording. A change to frequency or app affinity does not retokenize a spelling.
    func prewarmRecoveryIndex() {
        guard acceptsInput, !entries.isEmpty, preparation == nil, preparedRevision != recoveryRevision else { return }
        let revision = recoveryRevision
        let snapshot = entries
        let previous = recoveryIndex
        preparation = Task { [weak self] in
            let updated = await Self.prepareWords(snapshot, reusing: previous)
            guard !Task.isCancelled, let self else { return }
            preparation = nil
            // Every lookup also checks the spelling and aliases, including after a concurrent edit.
            recoveryIndex = updated
            preparedRevision = revision
        }
    }

    @concurrent
    private nonisolated static func prepareWords(
        _ entries: [DictationWordEntry], reusing previous: RecoveryIndex
    ) async -> RecoveryIndex {
        // Never cap the vocabulary itself. Overflow and oversized alias sets take the uncached path.
        let limit = 12_000
        var result: RecoveryIndex = [:]
        result.reserveCapacity(min(entries.count, limit))
        for entry in entries.prefix(limit) {
            guard !Task.isCancelled else { return [:] }
            if let word = previous[entry.id], word.matches(entry) {
                result[entry.id] = word
                continue
            }
            guard entry.aliases.count <= 8, entry.aliases.allSatisfy({ $0.utf8.count <= 128 }),
                  entry.canonical.utf8.count <= 192 else { continue }
            let tokens = distinctiveWordTokens(from: entry.id)
            let aliasTokens = entry.aliases.flatMap { distinctiveWordTokens(from: $0) }
            guard tokens.count + aliasTokens.count <= 16 else { continue }
            result[entry.id] = PreparedWord(
                canonical: entry.canonical, aliases: entry.aliases,
                tokens: tokens.map(MatchToken.prepare), aliasTokens: aliasTokens.map(MatchToken.prepare),
                allowsRecovery: allowsRecovery(entry.canonical), isGeneric: isGenericForRecovery(entry.canonical),
                hasUppercase: entry.canonical.contains(where: \.isUppercase))
        }
        return result
    }

    private func phoneticKeyCached(for id: String) -> String {
        if let cached = cachedPhoneticKeys[id] { return cached }
        if cachedPhoneticKeys.count > Self.defaultCacheCap {
            cachedPhoneticKeys.removeAll(keepingCapacity: true)
        }
        let key = DictationCommonEnglishLexicon.phoneticKey(id)
        cachedPhoneticKeys[id] = key
        return key
    }

    convenience init() {
        let root = AppPaths.applicationSupport()
        self.init(fileURL: root.appending(path: "dictation-word-repo-v2.json"),
                  legacyURL: root.appending(path: "dictation-word-repo.json"))
    }

    init(
        fileURL: URL, maxEntries: Int? = DictationWordRepository.defaultMaxEntries, legacyURL: URL? = nil
    ) {
        self.fileURL = fileURL
        self.legacyMigrationURL = legacyURL.map { _ in fileURL.appendingPathExtension("legacy-migrated") }
        self.maxEntries = maxEntries.map { max(200, $0) }
        self.snapshotQueue = Self.sharedSnapshotQueue(for: fileURL)
        loadFromDisk(legacyURL: legacyURL)
    }

    /// Invalidate publication first, including a suspended provider that ignores cancellation.
    func invalidatePendingWork() {
        invalidationEpoch &+= 1
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
        discardRecoveryIndex()
    }

    func prepareForTermination() {
        invalidatePendingWork()
        saveTask?.cancel()
        saveTask = nil
        // Flush after all earlier snapshots, including any write already in progress.
        guard canWrite else { return }
        let snapshot = currentSnapshot
        let markerURL = needsLegacyMigrationMarker ? legacyMigrationURL : nil
        let saved = snapshotQueue.sync { [fileURL] in
            Self.writeSnapshot(snapshot, to: fileURL, migrationMarkerURL: markerURL)
        }
        finishDecision(pendingDecision, saved: saved, wroteMarker: markerURL != nil)
    }

    func count(for source: DictationWordSource) -> Int {
        sourceCounts[source] ?? 0
    }

    // MARK: - Live Context & Continuous Learning

    func ingestScreenContext(_ context: DictationScreenContext, now: Date = Date()) {
        guard acceptsInput, !context.terms.isEmpty else { return }
        var changed = false
        for term in context.terms.prefix(32) where upsertTerm(
            canonical: term,
            source: .screen,
            bundleID: context.bundleID,
            alias: nil,
            incrementSeen: 1,
            incrementConfirm: 0,
            incrementEdit: 0,
            seenAt: now
        ) {
            changed = true
        }
        if changed {
            finishMutation()
        }
    }

    func learnCorrection(
        original: String,
        corrected: String,
        bundleID: String? = nil,
        now: Date = Date()
    ) {
        guard acceptsInput else { return }
        let origClean = DictationVocabularyExtractor.sanitizeTerm(original)
        let corrClean = DictationVocabularyExtractor.sanitizeTerm(corrected)
        guard !origClean.isEmpty, !corrClean.isEmpty,
              origClean != corrClean,
              !DictationVocabularyExtractor.isSensitiveTextOrPath(corrClean),
              !DictationVocabularyExtractor.looksLikeSecretValue(corrClean)
        else { return }
        if origClean.caseInsensitiveCompare(corrClean) != .orderedSame {
            guard DictationVocabularyExtractor.isPlausibleLearnedCorrection(
                original: origClean,
                corrected: corrClean
            ) else { return }
        }

        let commonWordCheck: @Sendable (String) -> Bool = { DictationCommonEnglishLexicon.isCommonWord($0) }
        if origClean.caseInsensitiveCompare(corrClean) == .orderedSame,
           !corrClean.contains(" "),
           DictationVocabularyExtractor.isGenericEnglishTerm(
               corrClean,
               isCommonEnglishWord: commonWordCheck
           )
        {
            return
        }

        _ = upsertTerm(
            canonical: corrClean,
            source: .learned,
            bundleID: bundleID,
            alias: origClean.caseInsensitiveCompare(corrClean) == .orderedSame ? nil : origClean,
            incrementSeen: 1,
            incrementConfirm: 1,
            incrementEdit: 1,
            seenAt: now
        )
        finishMutation()
    }

    func recordDictationOutcome(
        transcript: String,
        finalText: String,
        screenContext: DictationScreenContext?,
        appBundleID: String?,
        now: Date = Date()
    ) {
        guard acceptsInput else { return }
        let cleanFinal = DictationVocabularyExtractor.stripControlCharacters(finalText)
        guard !cleanFinal.isEmpty else { return }

        var changed = false
        var confirmedIndices = Set<Int>()
        let lowerFinalRaw = cleanFinal.lowercased()
        let alnumTokens = lowerFinalRaw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let normalizedSentence = " \(alnumTokens.joined(separator: " ")) "

        // 1. Reinforce screen-context and existing repo terms present in finalized text.
        if let screenTerms = screenContext?.terms {
            let paddedRaw = " \(lowerFinalRaw) "
            for rawTerm in screenTerms {
                let term = DictationVocabularyExtractor.sanitizeTerm(rawTerm)
                guard !term.isEmpty else { continue }
                let lowerTerm = term.lowercased()
                let termAlnum = lowerTerm
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let matches = paddedRaw.contains(" \(lowerTerm) ")
                    || (!termAlnum.isEmpty && normalizedSentence.contains(" \(termAlnum) "))
                    || (term.count >= 5 && cleanFinal.localizedCaseInsensitiveContains(term))
                guard matches else { continue }
                if upsertTerm(
                    canonical: term,
                    source: .screen,
                    bundleID: appBundleID,
                    alias: nil,
                    incrementSeen: 1,
                    incrementConfirm: 1,
                    incrementEdit: 0,
                    seenAt: now
                ) {
                    if let idx = entryIndexByID[lowerTerm] {
                        confirmedIndices.insert(idx)
                    }
                    changed = true
                }
            }
        }

        func reinforceEntry(at idx: Int) {
            guard confirmedIndices.insert(idx).inserted else { return }
            entries[idx].confirmationCount += 1
            entries[idx].lastSeenAt = max(entries[idx].lastSeenAt, now)
            if let appBundleID, !entries[idx].appBundleIDs.contains(appBundleID) {
                appendBundleID(appBundleID, toIndex: idx)
            }
            changed = true
        }

        // Boost existing repo words confirmed in final text (1-word, dotted tech, and multi-word phrases).
        let edgeTrimChars = CharacterSet.punctuationCharacters.union(.symbols)
        let surfaceTokens = lowerFinalRaw
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: edgeTrimChars) }
            .filter { !$0.isEmpty }

        var candidateKeys: [String] = []
        candidateKeys.reserveCapacity(alnumTokens.count * 3 + surfaceTokens.count * 3)
        for idx in surfaceTokens.indices {
            if surfaceTokens[idx].count >= 2 {
                candidateKeys.append(surfaceTokens[idx])
            }
            if idx + 1 < surfaceTokens.count {
                candidateKeys.append("\(surfaceTokens[idx]) \(surfaceTokens[idx + 1])")
            }
            if idx + 2 < surfaceTokens.count {
                candidateKeys.append(
                    "\(surfaceTokens[idx]) \(surfaceTokens[idx + 1]) \(surfaceTokens[idx + 2])"
                )
            }
        }
        for idx in alnumTokens.indices {
            if alnumTokens[idx].count >= 2 {
                candidateKeys.append(alnumTokens[idx])
            }
            if idx + 1 < alnumTokens.count {
                candidateKeys.append("\(alnumTokens[idx]) \(alnumTokens[idx + 1])")
            }
            if idx + 2 < alnumTokens.count {
                candidateKeys.append("\(alnumTokens[idx]) \(alnumTokens[idx + 1]) \(alnumTokens[idx + 2])")
            }
        }

        for key in candidateKeys {
            if let idx = entryIndexByID[key] {
                reinforceEntry(at: idx)
            }
        }

        if alnumTokens.count >= 2 {
            var checkedMultiWord = 0
            for idx in entries.indices {
                let entry = entries[idx]
                guard entry.id.contains(" "),
                      entry.sources.contains(.markdown) || entry.sources.contains(.folder)
                else { continue }
                checkedMultiWord += 1
                if checkedMultiWord > 400 { break }
                guard !confirmedIndices.contains(idx) else { continue }
                let entryAlnum = entry.id
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !entryAlnum.isEmpty && normalizedSentence.contains(" \(entryAlnum) ") {
                    reinforceEntry(at: idx)
                }
            }
        }

        // 2. Harvest new distinctive domain/proper terms from finalized dictation text.
        for term in DictationVocabularyExtractor.extractDistinctiveTerms(
            from: cleanFinal,
            maxTerms: 24,
            isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
        )
        where upsertTerm(
            canonical: term,
            source: .history,
            bundleID: appBundleID,
            alias: nil,
            incrementSeen: 1,
            incrementConfirm: 0,
            incrementEdit: 0,
            seenAt: now
        ) {
            changed = true
        }

        if changed {
            finishMutation()
        }
    }

    // MARK: - Prompt & Acoustic Candidate Selection

    func relevantTerms(
        forTranscript transcript: String? = nil,
        activeBundleID: String? = nil,
        screenTerms: [String] = [],
        customWords: [CustomWord] = [],
        maxTerms: Int = 40,
        now: Date = Date()
    ) -> [String] {
        guard maxTerms > 0 else { return [] }

        var out: [String] = []
        var seen = Set<String>()

        func appendIfUnique(_ term: String) -> Bool {
            let clean = DictationVocabularyExtractor.sanitizeTerm(term)
            guard !clean.isEmpty else { return out.count < maxTerms }
            let key = clean.lowercased()
            guard seen.insert(key).inserted else { return out.count < maxTerms }
            out.append(clean)
            return out.count < maxTerms
        }

        let hasRepoEntries = acceptsInput && !entries.isEmpty
        let repoReservedSlots = hasRepoEntries ? maxTerms / 2 : 0
        let preRepoLimit = max(0, maxTerms - repoReservedSlots)

        let transcriptLowerTokens: Set<String> = {
            guard let transcript, !transcript.isEmpty else { return [] }
            return Set(
                transcript.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 2 }
            )
        }()
        let transcriptPrefix3s = Set(transcriptLowerTokens.filter { $0.count >= 3 }.map { $0.prefix(3) })
        let transcriptSkeletons: Set<String> = Set(
            transcriptLowerTokens.filter { $0.count >= 3 }
                .map { DictationCommonEnglishLexicon.phoneticKey($0) }
                .filter { $0.count >= 2 }
        )

        // 1. Live screen-context words lead (capped so repo & custom words keep budget).
        for term in screenTerms.prefix(10) {
            if out.count >= preRepoLimit { break }
            if !appendIfUnique(term) { return out }
        }

        // 2. High-priority custom words matching transcript (or ordered custom words if no transcript).
        let prioritizedCustom: [CustomWord] = {
            guard !transcriptLowerTokens.isEmpty else {
                return customWords.sorted { !$0.isAutoLearned && $1.isAutoLearned }
            }
            return customWords.filter { word in
                Self.termMatchesTranscript(
                    canonical: word.canonical,
                    aliases: word.aliases,
                    transcriptTokens: transcriptLowerTokens,
                    transcriptPrefix3s: transcriptPrefix3s,
                    transcriptSkeletons: transcriptSkeletons
                )
            }
            .sorted { !$0.isAutoLearned && $1.isAutoLearned }
        }()

        var customAdded = 0
        for word in prioritizedCustom {
            if customAdded >= 10 || out.count >= preRepoLimit { break }
            let before = out.count
            if !appendIfUnique(word.canonical) { return out }
            if out.count > before { customAdded += 1 }
        }

        if hasRepoEntries {
            // 3. Score remaining repo entries by relevance + multi-word/prefix/acoustic overlap.
            let scored = entries.compactMap { entry -> (canonical: String, score: Double)? in
                guard !seen.contains(entry.id) else { return nil }
                var score = entry.relevanceScore(activeBundleID: activeBundleID, now: now)
                if !transcriptLowerTokens.isEmpty {
                    let cached = recoveryIndex[entry.id].flatMap { $0.matches(entry) ? $0 : nil }
                    let tokens = cached?.tokens ?? Self.distinctiveWordTokens(from: entry.id).map {
                        MatchToken($0, skeleton: phoneticKeyCached(for: $0))
                    }
                    var exactHits = 0
                    var prefixHits = 0
                    var skelHits = 0
                    for token in tokens {
                        if transcriptLowerTokens.contains(token.word) {
                            exactHits += 1
                        } else {
                            let tokPrefix = token.prefix
                            let hasPrefix = (tokPrefix.count == 3 && transcriptPrefix3s.contains(tokPrefix))
                                || (tokPrefix.count < 3 && transcriptLowerTokens.contains { $0.hasPrefix(tokPrefix) })
                            if hasPrefix {
                                prefixHits += 1
                            } else {
                                let entrySkel = token.skeleton
                                if entrySkel.count >= 2, transcriptSkeletons.contains(entrySkel) {
                                    skelHits += 1
                                }
                            }
                        }
                    }
                    if exactHits > 0 {
                        score += 7.0 + min(4.0, Double(exactHits - 1) * 2.0)
                    } else if prefixHits > 0 {
                        score += 6.0 + min(3.0, Double(prefixHits - 1) * 1.5)
                    } else if skelHits > 0 {
                        score += 5.5 + min(2.5, Double(skelHits - 1) * 1.2)
                    }
                    let aliasHit: Bool
                    if let cached {
                        aliasHit = cached.aliasTokens.contains { transcriptLowerTokens.contains($0.word) }
                    } else {
                        aliasHit = entry.aliases.contains { alias in
                            Self.distinctiveWordTokens(from: alias).contains { transcriptLowerTokens.contains($0) }
                        }
                    }
                    if aliasHit { score += 8.0 }
                }
                return (entry.canonical, score)
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.canonical.count < rhs.canonical.count
            }

            for item in scored where !appendIfUnique(item.canonical) {
                return out
            }
        }

        // Backfill remaining capacity with custom words only after WordRepository had its turn.
        if out.count < maxTerms {
            for word in customWords where !appendIfUnique(word.canonical) {
                break
            }
        }
        return out
    }

    private nonisolated static func distinctiveWordTokens(from text: String) -> [String] {
        let parts = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let distinctive = parts.filter { $0.count >= 3 && !DictationVocabularyExtractor.isStopWord($0) }
        return distinctive.isEmpty ? parts : distinctive
    }

    private nonisolated static func termMatchesTranscript(
        canonical: String,
        aliases: [String],
        transcriptTokens: Set<String>,
        transcriptPrefix3s: Set<Substring>,
        transcriptSkeletons: Set<String>
    ) -> Bool {
        for candidate in [canonical] + aliases {
            for tok in distinctiveWordTokens(from: candidate) {
                if transcriptTokens.contains(tok) { return true }
                if tok.count >= 3 && transcriptPrefix3s.contains(tok.prefix(3)) { return true }
                let skel = DictationCommonEnglishLexicon.phoneticKey(tok)
                if skel.count >= 2 && transcriptSkeletons.contains(skel) { return true }
            }
        }
        return false
    }

    private nonisolated static func allowsRecovery(_ term: String) -> Bool {
        guard !term.isEmpty, !DictationVocabularyExtractor.isSensitiveTextOrPath(term),
              !DictationVocabularyExtractor.looksLikeSecretValue(term) else { return false }
        return term.count >= 4 || (term.count == 3 && !term.contains(where: \.isLowercase)
            && term.filter(\.isUppercase).count >= 2)
    }

    private nonisolated static func isGenericForRecovery(_ term: String) -> Bool {
        if term.contains(where: \.isLowercase) && term.dropFirst().contains(where: \.isUppercase) { return false }
        let parts = term.contains(" ") ? term.split(whereSeparator: \.isWhitespace).map(String.init) : [term]
        return parts.allSatisfy {
            DictationVocabularyExtractor.isGenericEnglishTerm(
                $0, isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) })
        }
    }

    /// Uncached reference for comparison against the recording-time index.
    func acousticRecoveryCandidates(
        for activeBundleID: String?,
        screenTerms: [String],
        transcript: String? = nil,
        maxCount: Int = 400,
        blockedKeys: Set<String> = [], now: Date = Date()
    ) -> [(canonical: String, aliases: [String])] {
        Self.recoveryCandidates(
            entries: acceptsInput ? entries : [], index: [:], for: activeBundleID, screenTerms: screenTerms,
            transcript: transcript, maxCount: maxCount, blockedKeys: blockedKeys, now: now)
    }

    func rankedRecoveryCandidates(
        for activeBundleID: String?, screenTerms: [String], transcript: String,
        useRepository: Bool = true, maxCount: Int = 400, blockedKeys: Set<String> = [], now: Date = Date()
    ) async -> [(canonical: String, aliases: [String])] {
        guard !Task.isCancelled, maxCount > 0 else { return [] }
        let includeWords = useRepository && acceptsInput && !entries.isEmpty
        let epoch = invalidationEpoch
        if includeWords {
            if recoveryIndex.isEmpty { prewarmRecoveryIndex() }
            if let preparation { await preparation.value }
        }
        guard !Task.isCancelled, !includeWords || (isEnabled && epoch == invalidationEpoch) else { return [] }
        let revision = recoveryRevision
        let result = await Self.rankOffMain(
            entries: includeWords ? entries : [], index: includeWords ? recoveryIndex : [:],
            for: activeBundleID, screenTerms: screenTerms, transcript: transcript,
            maxCount: maxCount, blockedKeys: blockedKeys, now: now)
        guard !Task.isCancelled, !includeWords || revision == recoveryRevision else { return [] }
        return result
    }

    @concurrent
    private nonisolated static func rankOffMain(
        entries: [DictationWordEntry], index: RecoveryIndex, for activeBundleID: String?, screenTerms: [String],
        transcript: String, maxCount: Int, blockedKeys: Set<String>, now: Date
    ) async -> [(canonical: String, aliases: [String])] {
        recoveryCandidates(
            entries: entries, index: index, for: activeBundleID, screenTerms: screenTerms,
            transcript: transcript, maxCount: maxCount, blockedKeys: blockedKeys, now: now)
    }

    private nonisolated static func recoveryCandidates(
        entries: [DictationWordEntry], index: RecoveryIndex, for activeBundleID: String?, screenTerms: [String],
        transcript: String?, maxCount: Int, blockedKeys: Set<String>, now: Date
    ) -> [(canonical: String, aliases: [String])] {
        guard maxCount > 0, !Task.isCancelled else { return [] }
        var candidates: [(canonical: String, aliases: [String], priority: Double)] = []
        var seen = Set<String>()
        let capacity = min(entries.count, 12_000) + min(screenTerms.count, 28)
        candidates.reserveCapacity(capacity)
        seen.reserveCapacity(capacity)

        func add(_ canonical: String, aliases: [String], priority: Double, preparedKey: String? = nil) {
            let trimmed = preparedKey == nil ? DictationVocabularyExtractor.sanitizeTerm(canonical) : canonical
            guard preparedKey != nil || allowsRecovery(trimmed) else { return }
            let key = preparedKey ?? trimmed.lowercased()
            guard blockedKeys.isEmpty || (!blockedKeys.contains(key) && !blockedKeys.contains("→\(key)")) else { return }
            guard seen.insert(key).inserted else { return }
            let filteredAliases = aliases.filter { alias in
                let cleanAlias = DictationVocabularyExtractor.sanitizeTerm(alias).lowercased()
                return !cleanAlias.isEmpty && !blockedKeys.contains("\(cleanAlias)→\(key)")
            }
            candidates.append((trimmed, filteredAliases, priority))
        }

        for rawTerm in screenTerms.prefix(28) {
            let cleanTerm = DictationVocabularyExtractor.sanitizeTerm(rawTerm)
            guard !cleanTerm.isEmpty else { continue }
            if !cleanTerm.contains(" "),
               DictationVocabularyExtractor.isGenericEnglishTerm(
                   cleanTerm,
                   isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
               )
            {
                continue
            }
            add(cleanTerm, aliases: [], priority: 100.0)
        }

        let transcriptTokens: Set<String> = {
            guard !entries.isEmpty, let transcript, !transcript.isEmpty else { return [] }
            let words = transcript.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 2 }
            var combined = Set(words)
            for idx in 0..<words.count {
                if idx + 1 < words.count {
                    combined.insert(words[idx] + words[idx + 1])
                }
                if idx + 2 < words.count {
                    combined.insert(words[idx] + words[idx + 1] + words[idx + 2])
                }
            }
            return combined
        }()
        let transcriptPrefix3s = Set(transcriptTokens.filter { $0.count >= 3 }.map { $0.prefix(3) })
        let transcriptSkeletons = Set(
            transcriptTokens.filter { $0.count >= 3 }
                .map { DictationCommonEnglishLexicon.phoneticKey($0) }
                .filter { $0.count >= 2 }
        )

        func matchesToken(_ token: MatchToken) -> Bool {
            transcriptTokens.contains(token.word)
                || (token.prefix.count == 3 && transcriptPrefix3s.contains(token.prefix))
                || (token.skeleton.count >= 2 && transcriptSkeletons.contains(token.skeleton))
        }

        if !entries.isEmpty {
            for entry in entries {
                guard !Task.isCancelled else { return [] }
                let cached = index[entry.id].flatMap { $0.matches(entry) ? $0 : nil }
                if cached?.allowsRecovery == false { continue }
                let isStrongLearned = entry.editLearnCount >= 1 || entry.confirmationCount >= 2
                    || entry.sources.contains(.learned)
                let isAffineHighSignal = (activeBundleID.map { entry.appBundleIDs.contains($0) } ?? false)
                    && entry.seenCount >= 2
                let isRepeatedAppOrNote = (entry.sources.contains(.app) || entry.sources.contains(.note))
                    && entry.seenCount >= 2
                    && (cached?.hasUppercase ?? entry.canonical.contains(where: \.isUppercase))
                let isDistinctiveFolder = entry.sources.contains(.folder) && entry.seenCount >= 2
                let isFocusedDistinctive = entry.isFocused
                let isMarkdownEntry = entry.sources.contains(.markdown)
                guard isStrongLearned || isAffineHighSignal || isRepeatedAppOrNote
                        || isDistinctiveFolder || isFocusedDistinctive || isMarkdownEntry else { continue }

                if entry.editLearnCount == 0, cached?.isGeneric ?? isGenericForRecovery(entry.canonical) { continue }
                var priority = entry.relevanceScore(activeBundleID: activeBundleID, now: now)
                if !transcriptTokens.isEmpty {
                    let matches: Bool
                    if let cached {
                        matches = cached.tokens.contains(where: matchesToken)
                            || cached.aliasTokens.contains(where: matchesToken)
                    } else {
                        matches = termMatchesTranscript(
                            canonical: entry.canonical, aliases: entry.aliases, transcriptTokens: transcriptTokens,
                            transcriptPrefix3s: transcriptPrefix3s, transcriptSkeletons: transcriptSkeletons)
                    }
                    if matches { priority += 25.0 }
                }
                add(entry.canonical, aliases: entry.aliases, priority: priority, preparedKey: cached == nil ? nil : entry.id)
            }
        }

        guard !Task.isCancelled else { return [] }
        candidates.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.canonical < rhs.canonical
        }
        return candidates.prefix(maxCount).map { ($0.canonical, $0.aliases) }
    }

    // MARK: - Mac-Wide Metadata & In-App Harvester

    func refreshIfNeeded(
        minimumInterval: TimeInterval = 300,
        sourceProvider: @escaping @MainActor () async -> MacVocabularySnapshot
    ) {
        guard acceptsInput, decisions.clearEpoch == nil, refreshTask == nil else { return }
        if let lastRefreshedAt, Date().timeIntervalSince(lastRefreshedAt) < minimumInterval {
            return
        }
        triggerRefresh(sourceProvider: sourceProvider)
    }

    @discardableResult
    func refreshNow(
        resumeAfterClear: Bool = false, sourceProvider: @escaping @MainActor () async -> MacVocabularySnapshot
    ) -> Task<Void, Never>? {
        guard acceptsInput, decisions.clearEpoch == nil || resumeAfterClear else { return nil }
        if resumeAfterClear, decisions.clearEpoch != nil {
            decisions.clearEpoch = nil
            scheduleSave()
        }
        refreshTask?.cancel()
        triggerRefresh(sourceProvider: sourceProvider)
        return refreshTask
    }

    private func triggerRefresh(sourceProvider: @escaping @MainActor () async -> MacVocabularySnapshot) {
        refreshGeneration &+= 1
        let gen = refreshGeneration
        isRefreshing = true
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.refreshGeneration == gen {
                    self.isRefreshing = false
                    self.refreshTask = nil
                }
            }
            guard !Task.isCancelled, self.refreshGeneration == gen, self.isEnabled else { return }
            let snapshot = await sourceProvider()
            guard !Task.isCancelled, self.refreshGeneration == gen, self.isEnabled else { return }
            let batch = await Self.extractForRefresh(snapshot)
            guard !Task.isCancelled, self.refreshGeneration == gen, self.isEnabled else { return }
            self.ingestDistilledBatch(batch)
        }
    }

    @concurrent
    private nonisolated static func extractForRefresh(_ snapshot: MacVocabularySnapshot) async -> DistilledBatch {
        extractBatch(from: snapshot)
    }

    func ingestMacMetadataSnapshot(_ snapshot: MacVocabularySnapshot, now: Date = Date()) {
        guard acceptsInput, decisions.clearEpoch == nil else { return }
        let batch = Self.extractBatch(from: snapshot, now: now)
        ingestDistilledBatch(batch)
    }

    func ingestDistilledBatch(_ batch: DistilledBatch) {
        guard acceptsInput, decisions.clearEpoch == nil, !Task.isCancelled else { return }
        var changed = false
        for idx in entries.indices where entries[idx].isFocused {
            if !batch.focusedKeys.contains(entries[idx].id) {
                entries[idx].isFocused = false
                changed = true
            }
        }

        struct AggregatedItem {
            var canonical: String
            var sources: Set<DictationWordSource>
            var bundleIDs: [String]
            var seenAt: Date
            var count: Int
            var isFocused: Bool
        }

        var aggregated: [String: AggregatedItem] = [:]
        aggregated.reserveCapacity(batch.items.count)
        var orderedKeys: [String] = []
        var orderedSet = Set<String>()

        for item in batch.items {
            let trimmed = DictationVocabularyExtractor.sanitizeTerm(item.canonical)
            guard trimmed.count >= 2, trimmed.count <= 48,
                  trimmed.rangeOfCharacter(from: .letters) != nil,
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed),
                  !DictationVocabularyExtractor.looksLikeSecretValue(trimmed)
            else { continue }
            if !trimmed.contains(" ") {
                let isNoiseOrGeneric = DictationVocabularyExtractor.isGenericEnglishTerm(
                    trimmed,
                    isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
                ) || DictationVocabularyExtractor.looksLikeNoiseOrHashToken(trimmed)
                if isNoiseOrGeneric {
                    continue
                }
            }
            let key = trimmed.lowercased()
            guard !decisions.excludes(key) else { continue }
            let fromWorkspace = Self.workspaceSources.contains(item.source)
            let focused = fromWorkspace && (item.isFocused || batch.focusedKeys.contains(key))
            if let previous = aggregated[key], previous.sources.isDisjoint(with: Self.workspaceSources) == fromWorkspace {
                if fromWorkspace { continue }
                aggregated[key] = nil
            }
            if var existing = aggregated[key] {
                existing.canonical = DictationVocabularyExtractor.preferredSpelling(
                    existing: existing.canonical,
                    incoming: trimmed
                )
                existing.sources.insert(item.source)
                if let bundleID = item.bundleID, !bundleID.isEmpty, !existing.bundleIDs.contains(bundleID) {
                    existing.bundleIDs.append(bundleID)
                }
                if item.seenAt > existing.seenAt { existing.seenAt = item.seenAt }
                existing.count += 1
                if focused { existing.isFocused = true }
                aggregated[key] = existing
            } else {
                if orderedSet.insert(key).inserted { orderedKeys.append(key) }
                aggregated[key] = AggregatedItem(
                    canonical: trimmed,
                    sources: [item.source],
                    bundleIDs: item.bundleID.flatMap { $0.isEmpty ? nil : [$0] } ?? [],
                    seenAt: item.seenAt,
                    count: 1,
                    isFocused: focused
                )
            }
        }

        for key in orderedKeys {
            guard let item = aggregated[key] else { continue }
            if let idx = entryIndexByID[key] {
                var entry = entries[idx]
                let existingIndependent = entry.sources.isDisjoint(with: Self.workspaceSources)
                let incomingIndependent = item.sources.isDisjoint(with: Self.workspaceSources)
                if existingIndependent && !incomingIndependent { continue }
                if !existingIndependent && incomingIndependent {
                    entry = DictationWordEntry(id: key, canonical: item.canonical, sources: [], aliases: [],
                                               seenCount: 0, confirmationCount: 0, editLearnCount: 0,
                                               appBundleIDs: [], lastSeenAt: item.seenAt)
                }
                let oldCanonical = entry.canonical
                let oldSources = entry.sources
                let oldSeenCount = entry.seenCount
                let oldFocused = entry.isFocused
                let oldLastSeen = entry.lastSeenAt
                let oldBundles = entry.appBundleIDs

                entry.canonical = DictationVocabularyExtractor.preferredSpelling(
                    existing: entry.canonical,
                    incoming: item.canonical
                )
                let newSources = entry.sources.union(item.sources)
                let addedSourceCount = newSources.subtracting(entry.sources).count
                entry.sources = newSources
                entry.seenCount = max(entry.seenCount + addedSourceCount, item.count)
                if item.isFocused { entry.isFocused = true }
                if addedSourceCount > 0 || (item.sources.contains(.history) && item.seenAt > entry.lastSeenAt) {
                    entry.lastSeenAt = max(entry.lastSeenAt, item.seenAt)
                }
                entries[idx] = entry
                for bundleID in item.bundleIDs where !entry.appBundleIDs.contains(bundleID) {
                    appendBundleID(bundleID, toIndex: idx)
                }
                let updated = entries[idx]
                if updated.canonical != oldCanonical
                    || updated.sources != oldSources
                    || updated.seenCount != oldSeenCount
                    || updated.isFocused != oldFocused
                    || updated.lastSeenAt != oldLastSeen
                    || updated.appBundleIDs != oldBundles
                {
                    changed = true
                }
            } else {
                let created = DictationWordEntry(
                    id: key,
                    canonical: item.canonical,
                    sources: item.sources,
                    aliases: [],
                    seenCount: max(1, item.count),
                    confirmationCount: 0,
                    editLearnCount: 0,
                    appBundleIDs: Array(item.bundleIDs.prefix(6)),
                    lastSeenAt: item.seenAt,
                    isFocused: item.isFocused
                )
                entryIndexByID[key] = entries.count
                entries.append(created)
                changed = true
            }
        }

        lastRefreshedAt = batch.scannedAt
        if changed {
            finishMutation()
        }
    }

    nonisolated static func extractBatch(
        from snapshot: MacVocabularySnapshot,
        now: Date = Date(),
        isCommonEnglishWord: @escaping @Sendable (String) -> Bool = { DictationCommonEnglishLexicon.isCommonWord($0) }
    ) -> DistilledBatch {
        var collected: [(canonical: String, source: DictationWordSource, bundleID: String?, seenAt: Date, isFocused: Bool)] = []
        collected.reserveCapacity(4_096)
        var focusedKeys = Set<String>()

        // 1. User-focused folders and their contained filenames lead without arbitrary truncation.
        var focusedFolderSeen = Set<String>()
        for folderName in snapshot.focusedFolderNames {
            if Task.isCancelled { break }
            for term in DictationVocabularyExtractor.extractFilenameTerms(
                from: folderName, isDirectory: true, isCommonEnglishWord: isCommonEnglishWord
            ) where focusedFolderSeen.insert(term.lowercased()).inserted {
                focusedKeys.insert(term.lowercased())
                collected.append((term, .folder, nil, now, true))
            }
        }

        var focusedFileSeen = Set<String>()
        for fileName in snapshot.focusedFileNames {
            if Task.isCancelled { break }
            for term in DictationVocabularyExtractor.extractFilenameTerms(
                from: fileName, isDirectory: false, isCommonEnglishWord: isCommonEnglishWord
            ) where focusedFileSeen.insert(term.lowercased()).inserted {
                focusedKeys.insert(term.lowercased())
                collected.append((term, .file, nil, now, true))
            }
        }

        // Focused Obsidian/Markdown file contents.
        for mdText in snapshot.focusedMarkdownTexts {
            if Task.isCancelled { break }
            for term in DictationVocabularyExtractor.extractMarkdownTerms(
                from: mdText, maxTerms: 60, isCommonEnglishWord: isCommonEnglishWord
            ) {
                focusedKeys.insert(term.lowercased())
                collected.append((term, .markdown, nil, now, true))
            }
        }

        // 2. Installed Mac apps & tools.
        for rawApp in snapshot.appTitles {
            if Task.isCancelled { break }
            let trimmed = DictationVocabularyExtractor.sanitizeTerm(rawApp)
            guard !trimmed.isEmpty,
                  !DictationVocabularyExtractor.isSensitiveApp(bundleID: nil, appName: trimmed),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed)
            else { continue }
            let hasCamelCase = trimmed.contains(where: \.isLowercase)
                && trimmed.dropFirst().contains(where: \.isUppercase)
            let isAllowedAppTitle = trimmed.contains(" ")
                ? (!isCommonEnglishWord(trimmed.lowercased()) || hasCamelCase)
                : (!DictationVocabularyExtractor.isGenericEnglishTerm(
                    trimmed,
                    isCommonEnglishWord: isCommonEnglishWord
                ) && !DictationVocabularyExtractor.looksLikeNoiseOrHashToken(trimmed))
            if trimmed.count >= 2 && trimmed.count <= 40 && isAllowedAppTitle {
                collected.append((trimmed, .app, nil, now, false))
            }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(
                from: trimmed, maxTerms: 4, isCommonEnglishWord: isCommonEnglishWord
            ) {
                collected.append((term, .app, nil, now, false))
            }
        }

        // 3. Mac folder names across the entire system (higher signal for projects, courses & topics).
        var folderTermSeen = focusedFolderSeen
        for folderName in snapshot.folderNames {
            if Task.isCancelled { break }
            for term in DictationVocabularyExtractor.extractFilenameTerms(
                from: folderName, isDirectory: true, isCommonEnglishWord: isCommonEnglishWord
            ) where folderTermSeen.insert(term.lowercased()).inserted {
                collected.append((term, .folder, nil, now, false))
            }
        }

        // 4. Mac filenames across the entire system (metadata only — zero file contents touched).
        var fileTermSeen = focusedFileSeen
        for fileName in snapshot.fileNames {
            if Task.isCancelled { break }
            for term in DictationVocabularyExtractor.extractFilenameTerms(
                from: fileName, isDirectory: false, isCommonEnglishWord: isCommonEnglishWord
            ) where fileTermSeen.insert(term.lowercased()).inserted {
                collected.append((term, .file, nil, now, false))
            }
        }

        // 5. Obsidian / Markdown notes (metadata + content when enabled by user).
        for mdText in snapshot.markdownTexts {
            if Task.isCancelled { break }
            for term in DictationVocabularyExtractor.extractMarkdownTerms(
                from: mdText, maxTerms: 60, isCommonEnglishWord: isCommonEnglishWord
            ) {
                collected.append((term, .markdown, nil, now, false))
            }
        }

        // 6. In-app Notes & Snippets.
        for noteText in snapshot.noteTitlesAndSnippets {
            if Task.isCancelled { break }
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(noteText) else { continue }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(
                from: noteText, maxTerms: 16, isCommonEnglishWord: isCommonEnglishWord
            ) {
                collected.append((term, .note, nil, now, false))
            }
        }

        // 7. Dictation & Meeting transcripts.
        for record in snapshot.dictationRecords {
            if Task.isCancelled { break }
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(record.text) else { continue }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(
                from: record.text, maxTerms: 16, isCommonEnglishWord: isCommonEnglishWord
            ) {
                collected.append((term, .history, record.bundleID, record.date, false))
            }
        }

        // 8. AI Chat titles & recent non-sensitive snippets.
        for chatText in snapshot.chatTexts {
            if Task.isCancelled { break }
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(chatText) else { continue }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(
                from: chatText, maxTerms: 16, isCommonEnglishWord: isCommonEnglishWord
            ) {
                collected.append((term, .chat, nil, now, false))
            }
        }

        return DistilledBatch(items: collected, focusedKeys: focusedKeys, scannedAt: now)
    }

    // MARK: - Inspection & Maintenance

    func promoteEntry(_ entry: DictationWordEntry, to dictionaryStore: DictationDictionaryStore) {
        dictionaryStore.addWord(
            canonical: entry.canonical,
            aliases: entry.aliases,
            category: entry.sources.contains(.app) ? "tech" : "general",
            isAutoLearned: false
        )
    }

    func removeEntry(id: String) {
        guard let index = entryIndexByID[id], canWrite else { return }
        invalidatePendingWork()
        let removed = entries.remove(at: index)
        let digest = decisions.digest(removed.canonical)
        decisions.removed.insert(digest)
        for i in entries.indices { entries[i].aliases.removeAll(where: decisions.excludes) }
        rebuildIndexes()
        enqueueCurrentSnapshot(decision: true)
    }

    func clear() {
        guard canWrite else { return }
        invalidatePendingWork()
        entries.removeAll()
        rebuildIndexes()
        lastRefreshedAt = nil
        decisions.clearEpoch = UUID()
        enqueueCurrentSnapshot(decision: true)
    }

    // Preserve workspace-only entries only when learned with aliases; retain non-workspace sources and metadata on mixed entries.
    func withdrawWorkspace() {
        invalidatePendingWork()
        let filtered = entries.compactMap(Self.independentEvidence)
        let changed = filtered != entries
        entries = filtered
        lastRefreshedAt = nil
        rebuildIndexes()
        if changed, canWrite {
            enqueueCurrentSnapshot()
        }
    }

    private nonisolated static func independentEvidence(_ entry: DictationWordEntry) -> DictationWordEntry? {
        guard !entry.sources.isEmpty else { return nil }
        guard !entry.sources.isDisjoint(with: workspaceSources) else { return entry }
        let survivingSources = entry.sources.subtracting(workspaceSources)
        if !survivingSources.isEmpty {
            return DictationWordEntry(
                id: entry.id,
                canonical: entry.canonical,
                sources: survivingSources,
                aliases: entry.aliases,
                seenCount: entry.seenCount,
                confirmationCount: entry.confirmationCount,
                editLearnCount: entry.editLearnCount,
                appBundleIDs: entry.appBundleIDs,
                lastSeenAt: entry.lastSeenAt,
                isFocused: entry.isFocused
            )
        }
        guard entry.editLearnCount > 0, !entry.aliases.isEmpty else { return nil }
        return DictationWordEntry(
            id: entry.id, canonical: entry.canonical, sources: [.learned], aliases: entry.aliases,
            seenCount: 1, confirmationCount: 0, editLearnCount: entry.editLearnCount, appBundleIDs: [],
            lastSeenAt: Date(timeIntervalSinceReferenceDate: 0), isFocused: false)
    }

    // MARK: - Internals

    private func upsertTerm(
        canonical: String,
        source: DictationWordSource,
        bundleID: String?,
        alias: String?,
        incrementSeen: Int,
        incrementConfirm: Int,
        incrementEdit: Int,
        seenAt: Date,
        isFocused: Bool = false
    ) -> Bool {
        let trimmed = DictationVocabularyExtractor.sanitizeTerm(canonical)
        guard trimmed.count >= 2, trimmed.count <= 48,
              trimmed.rangeOfCharacter(from: .letters) != nil,
              !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed),
              !DictationVocabularyExtractor.looksLikeSecretValue(trimmed)
        else { return false }

        if incrementEdit == 0, !trimmed.contains(" ") {
            let isNoiseOrGeneric = DictationVocabularyExtractor.isGenericEnglishTerm(
                trimmed,
                isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
            ) || DictationVocabularyExtractor.looksLikeNoiseOrHashToken(trimmed)
            if isNoiseOrGeneric {
                return false
            }
        }

        let key = trimmed.lowercased()
        guard !decisions.excludes(key) else { return false }
        let sanitizedAlias = alias.map { DictationVocabularyExtractor.sanitizeTerm($0) }
        if let sanitizedAlias, decisions.excludes(sanitizedAlias) { return false }
        if let idx = entryIndexByID[key] {
            var entry = entries[idx]
            if !entry.sources.isDisjoint(with: Self.workspaceSources), !Self.workspaceSources.contains(source) {
                entry = DictationWordEntry(id: key, canonical: trimmed, sources: [], aliases: [],
                                           seenCount: 0, confirmationCount: 0, editLearnCount: 0,
                                           appBundleIDs: [], lastSeenAt: seenAt)
            }
            entry.canonical = DictationVocabularyExtractor.preferredSpelling(existing: entry.canonical, incoming: trimmed)
            entry.sources.insert(source)
            entry.seenCount += incrementSeen
            entry.confirmationCount += incrementConfirm
            entry.editLearnCount += incrementEdit
            if isFocused { entry.isFocused = true }
            if seenAt > entry.lastSeenAt { entry.lastSeenAt = seenAt }
            if let alias = sanitizedAlias,
               !alias.isEmpty,
               alias.caseInsensitiveCompare(entry.canonical) != .orderedSame,
               !entry.aliases.contains(where: { $0.caseInsensitiveCompare(alias) == .orderedSame })
            {
                entry.aliases.append(alias)
            }
            entries[idx] = entry
            if let bundleID, !bundleID.isEmpty {
                appendBundleID(bundleID, toIndex: idx)
            }
            return true
        }

        let cleanAliases: [String] = {
            guard let alias = sanitizedAlias,
                  !alias.isEmpty,
                  alias.caseInsensitiveCompare(trimmed) != .orderedSame
            else { return [] }
            return [alias]
        }()
        let bundles = bundleID.flatMap { $0.isEmpty ? nil : [$0] } ?? []
        let created = DictationWordEntry(
            id: key,
            canonical: trimmed,
            sources: [source],
            aliases: cleanAliases,
            seenCount: max(1, incrementSeen),
            confirmationCount: max(0, incrementConfirm),
            editLearnCount: max(0, incrementEdit),
            appBundleIDs: bundles,
            lastSeenAt: seenAt,
            isFocused: isFocused
        )
        entryIndexByID[key] = entries.count
        entries.append(created)
        return true
    }

    private func appendBundleID(_ bundleID: String, toIndex idx: Int) {
        var list = entries[idx].appBundleIDs
        if let existingIdx = list.firstIndex(of: bundleID) {
            list.remove(at: existingIdx)
        }
        list.insert(bundleID, at: 0)
        if list.count > 6 { list = Array(list.prefix(6)) }
        entries[idx].appBundleIDs = list
    }

    private func finishMutation() {
        pruneIfNeeded()
        entries.sort { lhs, rhs in
            if lhs.editLearnCount != rhs.editLearnCount { return lhs.editLearnCount > rhs.editLearnCount }
            if lhs.isFocused != rhs.isFocused { return lhs.isFocused }
            if lhs.confirmationCount != rhs.confirmationCount { return lhs.confirmationCount > rhs.confirmationCount }
            return lhs.lastSeenAt > rhs.lastSeenAt
        }
        rebuildIndexes()
        scheduleSave()
    }

    private func pruneIfNeeded() {
        guard let maxEntries, entries.count > maxEntries else { return }
        let now = Date()
        entries.sort { lhs, rhs in
            let lhsProtected = lhs.editLearnCount > 0 || lhs.isFocused
                || lhs.sources.contains(.learned) || lhs.sources.contains(.screen)
            let rhsProtected = rhs.editLearnCount > 0 || rhs.isFocused
                || rhs.sources.contains(.learned) || rhs.sources.contains(.screen)
            if lhsProtected != rhsProtected { return lhsProtected }
            return lhs.relevanceScore(activeBundleID: nil, now: now) > rhs.relevanceScore(activeBundleID: nil, now: now)
        }
        let targetCount = maxEntries >= 10_000 ? Int(Double(maxEntries) * 0.88) : maxEntries
        discardRecoveryIndex()
        entries = Array(entries.prefix(targetCount))
    }

    private func rebuildIndexes() {
        recoveryRevision &+= 1
        var index: [String: Int] = [:]
        index.reserveCapacity(entries.count)
        var counts: [DictationWordSource: Int] = [:]
        var focused = 0
        for (idx, entry) in entries.enumerated() {
            index[entry.id] = idx
            if entry.isFocused { focused += 1 }
            for src in entry.sources {
                counts[src, default: 0] += 1
            }
        }
        entryIndexByID = index
        sourceCounts = counts
        focusedCount = focused
    }

    // MARK: - Persistence

    private func loadFromDisk(legacyURL: URL?) {
        do {
            let fileStd = fileURL.standardizedFileURL
            if let legacyURL {
                let legacyStd = legacyURL.standardizedFileURL
                guard legacyStd != fileStd else { throw CocoaError(.fileReadCorruptFile) }
                if let legacyMigrationURL {
                    let markerStd = legacyMigrationURL.standardizedFileURL
                    guard markerStd != fileStd, markerStd != legacyStd else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
            }
            let decoder = JSONDecoder()
            let loaded = try snapshotQueue.sync { [fileURL, legacyMigrationURL] () throws -> (
                marker: Data?, file: Data?, legacy: Data?
            ) in
                let marker = try legacyMigrationURL.flatMap { try Self.readIfPresent($0) }
                let file = try Self.readIfPresent(fileURL)
                let legacy = (file == nil && marker == nil)
                    ? try legacyURL.flatMap { try Self.readIfPresent($0) }
                    : nil
                return (marker, file, legacy)
            }
            var hasMigrationMarker = false
            if let markerData = loaded.marker {
                let marker = try decoder.decode(MigrationMarker.self, from: markerData)
                guard marker.version == 2 else { throw CocoaError(.fileReadCorruptFile) }
                hasMigrationMarker = true
            }
            needsLegacyMigrationMarker = legacyMigrationURL != nil && !hasMigrationMarker

            if let data = loaded.file {
                if let saved = try? decoder.decode(Snapshot.self, from: data) {
                    guard saved.version == 2, saved.decisions.removed.allSatisfy({ $0.count == 32 }) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    decisions = saved.decisions
                    restore(saved.entries.compactMap(Self.independentEvidence))
                    if needsLegacyMigrationMarker { enqueueLegacyMarkerWrite() }
                } else if legacyURL == nil {
                    // Seeded fixtures use a trusted input array, never the app migration path.
                    restore(try decoder.decode([DictationWordEntry].self, from: data))
                } else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            } else if !hasMigrationMarker, let data = loaded.legacy {
                let original = try decoder.decode([DictationWordEntry].self, from: data)
                restore(original.compactMap(Self.independentEvidence))
                enqueueCurrentSnapshot(decision: true)
            }
        } catch {
            canWrite = false
            storageUnavailable = true
            Self.logger.error("Word repository unavailable; preserving existing files")
        }
    }

    private nonisolated static func readIfPresent(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func restore(_ decoded: [DictationWordEntry]) {
        // Scrub control bytes, empty/NUL-only legacy entries, ALL-CAPS/common English words, and noise tokens.
        var didMutate = false
        var cleaned: [DictationWordEntry] = []
        cleaned.reserveCapacity(decoded.count)
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(decoded.count)

        for var entry in decoded {
            let cleanCanonical = DictationVocabularyExtractor.sanitizeTerm(entry.canonical)
            guard !cleanCanonical.isEmpty, !decisions.excludes(cleanCanonical),
                  cleanCanonical.rangeOfCharacter(from: .letters) != nil,
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(cleanCanonical),
                  !DictationVocabularyExtractor.looksLikeSecretValue(cleanCanonical)
            else {
                didMutate = true
                continue
            }

            let isLearnedOnly = entry.sources.contains(.learned) && entry.sources.count == 1
            var seenAliases = Set<String>()
            var cleanAliases: [String] = []
            for rawAlias in entry.aliases {
                let cleanAlias = DictationVocabularyExtractor.sanitizeTerm(rawAlias)
                guard !cleanAlias.isEmpty, !decisions.excludes(cleanAlias),
                      cleanAlias.caseInsensitiveCompare(cleanCanonical) != .orderedSame,
                      seenAliases.insert(cleanAlias.lowercased()).inserted
                else {
                    didMutate = true
                    continue
                }
                cleanAliases.append(cleanAlias)
            }

            if isLearnedOnly && cleanAliases.isEmpty && (entry.editLearnCount == 0 || !entry.aliases.isEmpty) {
                didMutate = true
                continue
            }

            let isProtectedLearned = entry.editLearnCount > 0 && !cleanAliases.isEmpty
            if !isProtectedLearned {
                guard cleanCanonical.count >= 2, cleanCanonical.count <= 48 else {
                    didMutate = true
                    continue
                }
                if !cleanCanonical.contains(" ") {
                    if DictationVocabularyExtractor.isGenericEnglishTerm(
                        cleanCanonical,
                        isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
                    ) {
                        didMutate = true
                        continue
                    }
                    if DictationVocabularyExtractor.looksLikeNoiseOrHashToken(cleanCanonical) {
                        didMutate = true
                        continue
                    }
                }
            }

            let cleanID = cleanCanonical.lowercased()
            if cleanID != entry.id || cleanCanonical != entry.canonical || cleanAliases != entry.aliases {
                didMutate = true
                entry.id = cleanID
                entry.canonical = cleanCanonical
                entry.aliases = cleanAliases
            }

            if let existingIdx = indexByID[cleanID] {
                didMutate = true
                var merged = cleaned[existingIdx]
                merged.canonical = DictationVocabularyExtractor.preferredSpelling(
                    existing: merged.canonical,
                    incoming: entry.canonical
                )
                merged.sources.formUnion(entry.sources)
                for alias in entry.aliases
                where !merged.aliases.contains(where: { $0.caseInsensitiveCompare(alias) == .orderedSame }) {
                    merged.aliases.append(alias)
                }
                merged.seenCount += entry.seenCount
                merged.confirmationCount += entry.confirmationCount
                merged.editLearnCount += entry.editLearnCount
                merged.isFocused = merged.isFocused || entry.isFocused
                if entry.lastSeenAt > merged.lastSeenAt { merged.lastSeenAt = entry.lastSeenAt }
                for bundleID in entry.appBundleIDs
                where !merged.appBundleIDs.contains(bundleID) && merged.appBundleIDs.count < 6 {
                    merged.appBundleIDs.append(bundleID)
                }
                cleaned[existingIdx] = merged
            } else {
                indexByID[cleanID] = cleaned.count
                cleaned.append(entry)
            }
        }

        if let maxEntries, cleaned.count > maxEntries {
            entries = Array(cleaned.prefix(maxEntries))
            didMutate = true
        } else {
            entries = cleaned
        }
        rebuildIndexes()
        if didMutate {
            scheduleSave()
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            self?.enqueueCurrentSnapshot()
        }
    }

    private var currentSnapshot: Snapshot { Snapshot(version: 2, entries: entries, decisions: decisions) }

    private func enqueueCurrentSnapshot(decision: Bool = false) {
        let markerURL = needsLegacyMigrationMarker ? legacyMigrationURL : nil
        enqueueDiskTask(decision: decision, writesMarker: markerURL != nil) { [snapshot = currentSnapshot, fileURL] in
            Self.writeSnapshot(snapshot, to: fileURL, migrationMarkerURL: markerURL)
        }
    }

    private func enqueueLegacyMarkerWrite() {
        if saveTask != nil {
            enqueueCurrentSnapshot()
            return
        }
        guard let markerURL = legacyMigrationURL else { return }
        enqueueDiskTask(decision: false, writesMarker: true) {
            Self.writeMigrationMarker(to: markerURL)
        }
    }

    private func enqueueDiskTask(
        decision: Bool,
        writesMarker: Bool,
        work: @escaping @Sendable () -> Bool
    ) {
        guard canWrite else { return }
        saveTask?.cancel()
        saveTask = nil
        let ticket = UUID()
        pendingDecision = ticket
        if decision { savingDecision = true }
        let result = AsyncStream<Bool>.makeStream()
        snapshotQueue.async {
            result.continuation.yield(work())
            result.continuation.finish()
        }
        writeObserver = Task { [weak self] in
            for await saved in result.stream {
                self?.finishDecision(ticket, saved: saved, wroteMarker: writesMarker)
            }
        }
    }

    private func finishDecision(_ ticket: UUID?, saved: Bool, wroteMarker: Bool = false) {
        if saved, wroteMarker { needsLegacyMigrationMarker = false }
        guard ticket == pendingDecision else { return }
        pendingDecision = nil
        savingDecision = false
        storageUnavailable = !saved
        if !saved { invalidatePendingWork() }
    }

    // The single owner must drain submitted writes before handing off this file to another owner.
    func drainSnapshotWrites() async {
        await writeObserver?.value
    }

    private nonisolated static func writeSnapshot(
        _ snapshot: Snapshot,
        to url: URL,
        migrationMarkerURL: URL? = nil
    ) -> Bool {
        do {
            let persisted = Snapshot(version: snapshot.version, entries: snapshot.entries.compactMap(independentEvidence),
                                     decisions: snapshot.decisions)
            let data = try JSONEncoder().encode(persisted)
            try writeAtomically(data, to: url)
            if let migrationMarkerURL {
                let marker = try JSONEncoder().encode(MigrationMarker(version: 2))
                try writeAtomically(marker, to: migrationMarkerURL)
            }
            return true
        } catch {
            logger.error("Unable to persist word repository; automatic refresh suspended")
            return false
        }
    }

    private nonisolated static func writeMigrationMarker(to url: URL) -> Bool {
        do {
            let marker = try JSONEncoder().encode(MigrationMarker(version: 2))
            try writeAtomically(marker, to: url)
            return true
        } catch {
            logger.error("Unable to persist word repository; automatic refresh suspended")
            return false
        }
    }

    private nonisolated static func writeAtomically(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stage = dir.appending(path: UUID().uuidString + ".tmp")
        guard FileManager.default.createFile(atPath: stage.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: stage) }
        let handle = try FileHandle(forWritingTo: stage)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(stage.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
