import Foundation
import OSLog

@MainActor
@Observable
final class DictationWordRepository {
    struct MacVocabularySnapshot: Sendable {
        var appTitles: [String] = []
        var fileNames: [String] = []
        var noteTitlesAndSnippets: [String] = []
        var dictationRecords: [(text: String, bundleID: String?, date: Date)] = []
        var chatTexts: [String] = []
    }

    struct DistilledBatch: Sendable {
        let items: [(canonical: String, source: DictationWordSource, bundleID: String?, seenAt: Date)]
        let scannedAt: Date
    }

    private nonisolated static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "WordRepository")
    static let defaultMaxEntries = 4_000
    private static let trimTargetCount = 3_400

    private let fileURL: URL
    private let maxEntries: Int
    private var entryIndexByID: [String: Int] = [:]

    private(set) var entries: [DictationWordEntry] = []
    private(set) var sourceCounts: [DictationWordSource: Int] = [:]
    private(set) var lastRefreshedAt: Date?
    private(set) var isRefreshing = false

    var isEnabled: Bool = true

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(
        fileURL: URL = AppPaths.applicationSupport().appending(path: "dictation-word-repo.json"),
        maxEntries: Int = DictationWordRepository.defaultMaxEntries
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(200, maxEntries)
        loadFromDisk()
    }

    func prepareForTermination() {
        refreshTask?.cancel()
        refreshTask = nil
        saveTask?.cancel()
        saveTask = nil
        writeSnapshotSync(entries)
    }

    func count(for source: DictationWordSource) -> Int {
        sourceCounts[source] ?? 0
    }

    // MARK: - Live Context & Continuous Learning

    func ingestScreenContext(_ context: DictationScreenContext, now: Date = Date()) {
        guard isEnabled, !context.terms.isEmpty else { return }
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
        guard isEnabled else { return }
        let origClean = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let corrClean = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !origClean.isEmpty, !corrClean.isEmpty,
              !DictationVocabularyExtractor.isSensitiveTextOrPath(corrClean),
              !DictationVocabularyExtractor.looksLikeSecretValue(corrClean)
        else { return }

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
        guard isEnabled else { return }
        var changed = false

        // 1. Reinforce screen-context and existing repo terms present in finalized text.
        let lowerFinal = " \(finalText.lowercased()) "
        if let screenTerms = screenContext?.terms {
            for term in screenTerms where lowerFinal.contains(" \(term.lowercased()) ")
                || finalText.localizedCaseInsensitiveContains(term)
            {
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
                    changed = true
                }
            }
        }

        // Boost existing repo words confirmed in final text (e.g. from phonetic recovery or ASR).
        let finalTokens = Set(
            finalText.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 }
        )
        for token in finalTokens {
            if let idx = entryIndexByID[token] {
                entries[idx].confirmationCount += 1
                entries[idx].lastSeenAt = max(entries[idx].lastSeenAt, now)
                if let appBundleID, !entries[idx].appBundleIDs.contains(appBundleID) {
                    appendBundleID(appBundleID, toIndex: idx)
                }
                changed = true
            }
        }

        // 2. Harvest new distinctive domain/proper terms from finalized dictation text.
        for term in DictationVocabularyExtractor.extractDistinctiveTerms(from: finalText, maxTerms: 24)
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
            let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return out.count < maxTerms }
            let key = clean.lowercased()
            guard seen.insert(key).inserted else { return out.count < maxTerms }
            out.append(clean)
            return out.count < maxTerms
        }

        // 1. Live screen-context words lead (capped so repo & custom words keep budget).
        for term in screenTerms.prefix(16) where !appendIfUnique(term) {
            return out
        }

        // 2. High-priority explicit/auto-learned custom words matching transcript or most recent.
        for word in customWords.prefix(16) where !appendIfUnique(word.canonical) {
            return out
        }

        guard isEnabled, !entries.isEmpty else { return out }

        let transcriptLowerTokens: Set<String> = {
            guard let transcript, !transcript.isEmpty else { return [] }
            return Set(
                transcript.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 3 }
            )
        }()

        // 3. Score remaining repo entries by relevance + transcript prefix/acoustic overlap.
        let scored = entries.compactMap { entry -> (canonical: String, score: Double)? in
            guard !seen.contains(entry.id) else { return nil }
            var score = entry.relevanceScore(activeBundleID: activeBundleID, now: now)
            if !transcriptLowerTokens.isEmpty {
                let prefix3 = String(entry.id.prefix(3))
                if transcriptLowerTokens.contains(where: { tok in
                    tok == entry.id || tok.hasPrefix(prefix3) || entry.id.hasPrefix(String(tok.prefix(3)))
                }) {
                    score += 6.0
                }
                for alias in entry.aliases where transcriptLowerTokens.contains(alias.lowercased()) {
                    score += 8.0
                }
            }
            return (entry.canonical, score)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.canonical.count < rhs.canonical.count
        }

        for item in scored where !appendIfUnique(item.canonical) {
            break
        }
        return out
    }

    /// Returns high-confidence screen + learned/confirmed repo terms safe for phonetic spell recovery.
    func acousticRecoveryCandidates(
        for activeBundleID: String?,
        screenTerms: [String],
        maxCount: Int = 120
    ) -> [(canonical: String, aliases: [String])] {
        var candidates: [(canonical: String, aliases: [String], priority: Double)] = []
        var seen = Set<String>()

        func add(_ canonical: String, aliases: [String], priority: Double) {
            let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed),
                  !DictationVocabularyExtractor.looksLikeSecretValue(trimmed)
            else { return }
            let isAcronym = trimmed.count >= 3 && trimmed.count <= 8 && trimmed.allSatisfy(\.isUppercase)
            guard isAcronym || trimmed.count >= 4 else { return }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { return }
            candidates.append((trimmed, aliases, priority))
        }

        for term in screenTerms.prefix(28) {
            add(term, aliases: [], priority: 100.0)
        }

        if isEnabled {
            for entry in entries {
                let isStrongLearned = entry.editLearnCount >= 1 || entry.confirmationCount >= 2
                    || entry.sources.contains(.learned)
                let isAffineHighSignal = activeBundleID.map { entry.appBundleIDs.contains($0) } ?? false
                    && entry.seenCount >= 2
                let isRepeatedAppOrNote = (entry.sources.contains(.app) || entry.sources.contains(.note))
                    && entry.seenCount >= 2
                    && (entry.canonical.first?.isUppercase == true || entry.canonical.contains(where: \.isUppercase))

                guard isStrongLearned || isAffineHighSignal || isRepeatedAppOrNote else { continue }
                add(entry.canonical, aliases: entry.aliases, priority: entry.relevanceScore(activeBundleID: activeBundleID))
            }
        }

        return candidates
            .sorted { $0.priority > $1.priority }
            .prefix(maxCount)
            .map { ($0.canonical, $0.aliases) }
    }

    // MARK: - Mac-Wide Metadata & In-App Harvester

    func refreshIfNeeded(
        minimumInterval: TimeInterval = 300,
        sourceProvider: @escaping @MainActor () async -> MacVocabularySnapshot
    ) {
        guard isEnabled, refreshTask == nil else { return }
        if let lastRefreshedAt, Date().timeIntervalSince(lastRefreshedAt) < minimumInterval {
            return
        }
        triggerRefresh(sourceProvider: sourceProvider)
    }

    func refreshNow(sourceProvider: @escaping @MainActor () async -> MacVocabularySnapshot) {
        guard isEnabled else { return }
        refreshTask?.cancel()
        triggerRefresh(sourceProvider: sourceProvider)
    }

    private func triggerRefresh(sourceProvider: @escaping @MainActor () async -> MacVocabularySnapshot) {
        isRefreshing = true
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRefreshing = false
                self.refreshTask = nil
            }
            let snapshot = await sourceProvider()
            guard !Task.isCancelled, self.isEnabled else { return }
            let batch = await Task.detached(priority: .utility) {
                Self.extractBatch(from: snapshot)
            }.value
            guard !Task.isCancelled, self.isEnabled else { return }
            self.ingestDistilledBatch(batch)
        }
    }

    func ingestMacMetadataSnapshot(_ snapshot: MacVocabularySnapshot, now: Date = Date()) {
        guard isEnabled else { return }
        let batch = Self.extractBatch(from: snapshot, now: now)
        ingestDistilledBatch(batch)
    }

    func ingestDistilledBatch(_ batch: DistilledBatch) {
        guard isEnabled else { return }
        var changed = false
        for item in batch.items where upsertTerm(
            canonical: item.canonical,
            source: item.source,
            bundleID: item.bundleID,
            alias: nil,
            incrementSeen: 1,
            incrementConfirm: 0,
            incrementEdit: 0,
            seenAt: item.seenAt
        ) {
            changed = true
        }
        lastRefreshedAt = batch.scannedAt
        if changed {
            finishMutation()
        }
    }

    nonisolated static func extractBatch(
        from snapshot: MacVocabularySnapshot,
        now: Date = Date()
    ) -> DistilledBatch {
        var collected: [(canonical: String, source: DictationWordSource, bundleID: String?, seenAt: Date)] = []
        collected.reserveCapacity(1_024)

        // 1. Installed Mac apps & tools.
        var appCount = 0
        for rawApp in snapshot.appTitles where appCount < 350 {
            let trimmed = rawApp.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !DictationVocabularyExtractor.isSensitiveApp(bundleID: nil, appName: trimmed),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed)
            else { continue }
            if trimmed.count >= 2 && trimmed.count <= 40 {
                collected.append((trimmed, .app, nil, now))
                appCount += 1
            }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(from: trimmed, maxTerms: 4) {
                collected.append((term, .app, nil, now))
                appCount += 1
            }
        }

        // 2. Mac filenames & folder names (metadata only — zero file contents touched).
        var fileTermSeen = Set<String>()
        var fileCount = 0
        for fileName in snapshot.fileNames where fileCount < 1_200 {
            for term in DictationVocabularyExtractor.extractFilenameTerms(from: fileName)
            where fileTermSeen.insert(term.lowercased()).inserted {
                collected.append((term, .file, nil, now))
                fileCount += 1
                if fileCount >= 1_200 { break }
            }
        }

        // 3. In-app Notes & Snippets.
        var noteCount = 0
        for noteText in snapshot.noteTitlesAndSnippets where noteCount < 600 {
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(noteText) else { continue }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(from: noteText, maxTerms: 16) {
                collected.append((term, .note, nil, now))
                noteCount += 1
                if noteCount >= 600 { break }
            }
        }

        // 4. Dictation & Meeting transcripts.
        var historyCount = 0
        for record in snapshot.dictationRecords where historyCount < 800 {
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(record.text) else { continue }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(from: record.text, maxTerms: 16) {
                collected.append((term, .history, record.bundleID, record.date))
                historyCount += 1
                if historyCount >= 800 { break }
            }
        }

        // 5. AI Chat titles & recent non-sensitive snippets.
        var chatCount = 0
        for chatText in snapshot.chatTexts where chatCount < 600 {
            guard !DictationVocabularyExtractor.isSensitiveTextOrPath(chatText) else { continue }
            for term in DictationVocabularyExtractor.extractDistinctiveTerms(from: chatText, maxTerms: 16) {
                collected.append((term, .chat, nil, now))
                chatCount += 1
                if chatCount >= 600 { break }
            }
        }

        return DistilledBatch(items: collected, scannedAt: now)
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
        entries.removeAll { $0.id == id }
        rebuildIndexes()
        scheduleSave()
    }

    func clear() {
        entries.removeAll()
        rebuildIndexes()
        lastRefreshedAt = nil
        scheduleSave()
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
        seenAt: Date
    ) -> Bool {
        let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 48,
              trimmed.rangeOfCharacter(from: .letters) != nil,
              !DictationVocabularyExtractor.isSensitiveTextOrPath(trimmed),
              !DictationVocabularyExtractor.looksLikeSecretValue(trimmed)
        else { return false }

        let key = trimmed.lowercased()
        if let idx = entryIndexByID[key] {
            var entry = entries[idx]
            entry.canonical = DictationVocabularyExtractor.preferredSpelling(existing: entry.canonical, incoming: trimmed)
            entry.sources.insert(source)
            entry.seenCount += incrementSeen
            entry.confirmationCount += incrementConfirm
            entry.editLearnCount += incrementEdit
            if seenAt > entry.lastSeenAt { entry.lastSeenAt = seenAt }
            if let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines),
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
            guard let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines),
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
            lastSeenAt: seenAt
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
        rebuildIndexes()
        entries.sort { lhs, rhs in
            if lhs.editLearnCount != rhs.editLearnCount { return lhs.editLearnCount > rhs.editLearnCount }
            if lhs.confirmationCount != rhs.confirmationCount { return lhs.confirmationCount > rhs.confirmationCount }
            return lhs.lastSeenAt > rhs.lastSeenAt
        }
        rebuildIndexes()
        scheduleSave()
    }

    private func pruneIfNeeded() {
        guard entries.count > maxEntries else { return }
        let now = Date()
        entries.sort { lhs, rhs in
            lhs.relevanceScore(activeBundleID: nil, now: now) > rhs.relevanceScore(activeBundleID: nil, now: now)
        }
        entries = Array(entries.prefix(min(Self.trimTargetCount, maxEntries)))
    }

    private func rebuildIndexes() {
        var index: [String: Int] = [:]
        index.reserveCapacity(entries.count)
        var counts: [DictationWordSource: Int] = [:]
        for (idx, entry) in entries.enumerated() {
            index[entry.id] = idx
            for src in entry.sources {
                counts[src, default: 0] += 1
            }
        }
        entryIndexByID = index
        sourceCounts = counts
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([DictationWordEntry].self, from: data)
        else { return }
        entries = Array(decoded.prefix(maxEntries))
        rebuildIndexes()
    }

    private func scheduleSave() {
        let snapshot = entries
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, !Task.isCancelled else { return }
            await Task.detached(priority: .utility) { [url = self.fileURL] in
                Self.writeSnapshot(snapshot, to: url)
            }.value
        }
    }

    private func writeSnapshotSync(_ snapshot: [DictationWordEntry]) {
        Self.writeSnapshot(snapshot, to: fileURL)
    }

    private nonisolated static func writeSnapshot(_ snapshot: [DictationWordEntry], to url: URL) {
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            logger.error("Failed to save dictation word repository: \(error.localizedDescription)")
        }
    }
}
