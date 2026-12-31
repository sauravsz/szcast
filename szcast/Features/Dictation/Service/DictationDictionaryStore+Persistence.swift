import CryptoKit
import Foundation
import OSLog

extension DictationDictionaryStore {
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

    // MARK: - Snippets

    func addSnippet(keyword: String, expansion: String) {
        let cleanKw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKw.isEmpty else { return }
        let snippet = DictationSnippet(keyword: cleanKw, expansion: expansion)
        var updated = snippets
        updated.append(snippet)
        setSnippets(updated)
        saveSnippets()
    }

    func deleteSnippet(_ id: UUID) {
        var updated = snippets
        updated.removeAll { $0.id == id }
        setSnippets(updated)
        saveSnippets()
    }

    func applySnippets(_ text: String) -> String {
        guard !snippets.isEmpty else { return text }
        return Self.applyCompiled(snippetRules(), to: text)
    }

    func loadSnippets() {
        guard FileManager.default.fileExists(atPath: snippetsFileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: snippetsFileURL)
        } catch {
            setCanSaveSnippets(false)
            Self.logger.error("Failed to read dictation snippets; writes disabled: \(error.localizedDescription)")
            return
        }
        let decoder = JSONDecoder()
        if let list = try? decoder.decode([DictationSnippet].self, from: data) {
            setSnippets(list)
            return
        }
        if let failable = try? decoder.decode([FailableDecodable<DictationSnippet>].self, from: data) {
            let salvaged = failable.compactMap(\.value)
            let backedUp = Self.backupFile(at: snippetsFileURL, tag: "corrupt") != nil
            if !salvaged.isEmpty {
                setSnippets(salvaged)
                if backedUp {
                    saveSnippets()
                } else {
                    setCanSaveSnippets(false)
                }
                Self.logger.error("Salvaged \(salvaged.count)/\(failable.count) dictation snippets after partial decode failure")
                return
            }
        }
        _ = Self.backupFile(at: snippetsFileURL, tag: "corrupt")
        setCanSaveSnippets(false)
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

    func loadBlockedWords() {
        guard FileManager.default.fileExists(atPath: blockedWordsFileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: blockedWordsFileURL)
        } catch {
            setCanSaveBlockedWords(false)
            Self.logger.error("Failed to read blocked words; writes disabled: \(error.localizedDescription)")
            return
        }
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(BlockedWordsFile.self, from: data) {
            blockedFileID = file.fileID
            setBlockedWords(file.entries.sorted { $0.blockedAt > $1.blockedAt })
            return
        }
        if let partial = try? decoder.decode(SalvageBlockedWordsFile.self, from: data) {
            let salvaged = partial.entries.compactMap(\.value)
            let backedUp = Self.backupFile(at: blockedWordsFileURL, tag: "corrupt") != nil
            if partial.entries.isEmpty || !salvaged.isEmpty {
                blockedFileID = partial.fileID ?? UUID()
                setBlockedWords(salvaged.sorted { $0.blockedAt > $1.blockedAt })
                if backedUp {
                    saveBlockedWords()
                } else {
                    setCanSaveBlockedWords(false)
                }
                Self.logger.error(
                    "Salvaged \(salvaged.count)/\(partial.entries.count) blocked words after partial decode failure")
                return
            }
        }
        _ = Self.backupFile(at: blockedWordsFileURL, tag: "corrupt")
        setCanSaveBlockedWords(false)
        Self.logger.error("Failed to decode blocked words; preserving existing file and disabling writes")
    }

    func saveBlockedWords() {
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

    func loadWords() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            setCanSaveWords(false)
            Self.logger.error("Failed to read custom words; writes disabled: \(error.localizedDescription)")
            return
        }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode([CustomWord].self, from: data) {
            let sanitized = Self.sanitizeLoadedWords(decoded)
            setWords(sanitized.words)
            if sanitized.didMutate {
                if Self.backupFile(at: fileURL, tag: "legacy") != nil {
                    save()
                } else {
                    setCanSaveWords(false)
                }
            }
            return
        }
        if let failable = try? decoder.decode([FailableDecodable<CustomWord>].self, from: data) {
            let salvaged = failable.compactMap(\.value)
            let backedUp = Self.backupFile(at: fileURL, tag: "corrupt") != nil
            if !salvaged.isEmpty {
                setWords(Self.sanitizeLoadedWords(salvaged).words)
                if backedUp {
                    save()
                } else {
                    setCanSaveWords(false)
                }
                Self.logger.error("Salvaged \(salvaged.count)/\(failable.count) custom words after partial decode failure")
                return
            }
        }
        _ = Self.backupFile(at: fileURL, tag: "corrupt")
        setCanSaveWords(false)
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

    func mergeWordRepositoryIfNeeded() {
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
                setWords(mergedWords)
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

    func save() {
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

    func loadPacks() {
        let bundlePacksURL = Bundle.main.url(forResource: "Packs", withExtension: nil)
            ?? Bundle.main.resourceURL?.appendingPathComponent("Packs")

        let devTreeURL: URL? = {
            let currentFile = URL(fileURLWithPath: #filePath)
            // #filePath: .../szcast/Features/Dictation/Service/DictationDictionaryStore+Persistence.swift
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
