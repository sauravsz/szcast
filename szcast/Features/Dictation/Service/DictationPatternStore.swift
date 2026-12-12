import Foundation
import OSLog

/// Silent background learner adapting formatting, spelling, and vocabulary priors from dictation history & edits.
@MainActor
final class DictationPatternStore {
    nonisolated private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationPatterns")

    private let fileURL: URL
    private var state: DictationPatternState
    private var runtimeSnapshot: DictationPatternRuntimeSnapshot
    private var workTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var pendingInputs: [DictationPatternInput] = []
    private var pendingEdits: [(pasted: String, edited: String, bundleID: String?, appName: String?, date: Date)] = []
    private var hasDirtyState = false

    init(fileURL: URL = AppPaths.applicationSupport().appending(path: "dictation-patterns.json")) {
        self.fileURL = fileURL
        if FileManager.default.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(DictationPatternState.self, from: data),
           decoded.schemaVersion == DictationPatternState.currentSchemaVersion
        {
            let sanitized = Self.sanitizeLoadedState(decoded)
            self.state = sanitized.state
            self.runtimeSnapshot = DictationPatternAnalyzer.buildRuntimeSnapshot(from: sanitized.state)
            if sanitized.changed {
                Self.writeState(sanitized.state, to: fileURL)
            }
        } else {
            self.state = DictationPatternState()
            self.runtimeSnapshot = .empty
        }
    }

    var currentSnapshot: DictationPatternRuntimeSnapshot {
        runtimeSnapshot
    }

    // MARK: - Hot-Path Read API (< 0.2ms, zero disk I/O)

    func contextualVocabularyHints(
        forTranscript transcript: String?,
        bundleID: String?,
        maxTerms: Int = 16
    ) -> [String] {
        DictationPatternAnalyzer.contextualVocabularyHints(
            from: runtimeSnapshot,
            transcript: transcript,
            bundleID: bundleID,
            maxTerms: maxTerms
        )
    }

    func adaptedS1Settings(
        base: DictationS1Settings,
        bundleID: String?,
        transcript: String
    ) -> DictationS1Settings {
        DictationPatternAnalyzer.adaptedS1Settings(
            from: runtimeSnapshot,
            base: base,
            bundleID: bundleID,
            transcript: transcript
        )
    }

    func applyLearnedFormatting(
        _ text: String,
        bundleID: String?,
        isRawMode: Bool,
        isCodeOrNotes: Bool
    ) -> String {
        DictationPatternAnalyzer.applyLearnedFormatting(
            text,
            snapshot: runtimeSnapshot,
            bundleID: bundleID,
            isRawMode: isRawMode,
            isCodeOrNotes: isCodeOrNotes
        )
    }

    // MARK: - Background Continuous Ingestion

    func bootstrapFromHistory(_ inputs: [DictationPatternInput]) {
        guard !inputs.isEmpty else { return }
        let sanitized = inputs.map {
            DictationPatternInput(
                recordID: $0.recordID,
                text: Self.stripControlCharacters($0.text, preserveNewlinesAndTabs: true),
                rawText: Self.stripControlCharacters($0.rawText, preserveNewlinesAndTabs: true),
                appBundleID: $0.appBundleID,
                appName: $0.appName,
                createdAt: $0.createdAt
            )
        }
        enqueueInputs(sanitized)
    }

    func ingestDictation(
        recordID: UUID? = nil,
        text: String,
        rawText: String = "",
        appBundleID: String?,
        appName: String? = nil,
        createdAt: Date = Date()
    ) {
        let cleanText = Self.stripControlCharacters(text, preserveNewlinesAndTabs: true)
        let cleanRaw = Self.stripControlCharacters(rawText, preserveNewlinesAndTabs: true)
        let input = DictationPatternInput(
            recordID: recordID,
            text: cleanText,
            rawText: cleanRaw,
            appBundleID: appBundleID,
            appName: appName,
            createdAt: createdAt
        )
        enqueueInputs([input])
    }

    func ingestPostPasteEdit(
        pasted: String,
        edited: String,
        appBundleID: String?,
        appName: String? = nil,
        date: Date = Date()
    ) {
        let cleanPasted = Self.stripControlCharacters(pasted, preserveNewlinesAndTabs: true)
        let cleanEdited = Self.stripControlCharacters(edited, preserveNewlinesAndTabs: true)
        guard !cleanPasted.isEmpty, !cleanEdited.isEmpty, cleanPasted != cleanEdited else { return }
        pendingEdits.append((cleanPasted, cleanEdited, appBundleID, appName, date))
        scheduleProcessing(delayMs: 250)
    }

    /// Synchronously drains pending in-memory updates during graceful app exit (unused in steady state).
    func prepareForTermination() {
        workTask?.cancel()
        workTask = nil
        saveTask?.cancel()
        saveTask = nil

        var changed = false
        if !pendingInputs.isEmpty {
            let batch = pendingInputs
            pendingInputs.removeAll()
            if DictationPatternAnalyzer.ingestHistoryBatch(batch, into: &state) {
                changed = true
            }
        }
        if !pendingEdits.isEmpty {
            let edits = pendingEdits
            pendingEdits.removeAll()
            for item in edits where DictationPatternAnalyzer.ingestPostPasteEdit(
                pasted: item.pasted,
                edited: item.edited,
                appBundleID: item.bundleID,
                appName: item.appName,
                date: item.date,
                into: &state
            ) {
                changed = true
            }
        }
        if changed {
            runtimeSnapshot = DictationPatternAnalyzer.buildRuntimeSnapshot(from: state)
            hasDirtyState = true
        }
        if hasDirtyState {
            Self.writeState(state, to: fileURL)
            hasDirtyState = false
        }
    }

    /// Awaits pending background processing in tests without waiting for debounce timers.
    func flushForTesting() async {
        workTask?.cancel()
        workTask = nil
        saveTask?.cancel()
        saveTask = nil
        await processPendingOffMain(writeImmediately: true)
    }

    private func enqueueInputs(_ inputs: [DictationPatternInput]) {
        pendingInputs.append(contentsOf: inputs)
        scheduleProcessing(delayMs: 350)
    }

    private func scheduleProcessing(delayMs: Int) {
        workTask?.cancel()
        workTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            await self.processPendingOffMain(writeImmediately: false)
        }
    }

    private func processPendingOffMain(writeImmediately: Bool) async {
        guard !pendingInputs.isEmpty || !pendingEdits.isEmpty else { return }
        let inputsBatch = pendingInputs
        let editsBatch = pendingEdits
        pendingInputs.removeAll(keepingCapacity: true)
        pendingEdits.removeAll(keepingCapacity: true)
        let currentState = state

        let result = await Task.detached(priority: .utility) { () -> (
            updated: DictationPatternState,
            snapshot: DictationPatternRuntimeSnapshot,
            changed: Bool
        ) in
            var working = currentState
            var changed = false
            if !inputsBatch.isEmpty,
               DictationPatternAnalyzer.ingestHistoryBatch(inputsBatch, into: &working)
            {
                changed = true
            }
            for item in editsBatch where DictationPatternAnalyzer.ingestPostPasteEdit(
                pasted: item.pasted,
                edited: item.edited,
                appBundleID: item.bundleID,
                appName: item.appName,
                date: item.date,
                into: &working
            ) {
                changed = true
            }
            guard changed else { return (working, .empty, false) }
            let rebuilt = DictationPatternAnalyzer.buildRuntimeSnapshot(from: working)
            return (working, rebuilt, true)
        }.value

        guard result.changed else { return }
        state = result.updated
        runtimeSnapshot = result.snapshot
        hasDirtyState = true

        if writeImmediately {
            let finalState = state
            let destination = fileURL
            await Task.detached(priority: .utility) {
                Self.writeState(finalState, to: destination)
            }.value
            hasDirtyState = false
        } else {
            scheduleSave()
        }
    }

    private func scheduleSave() {
        let snapshotToWrite = state
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled else { return }
            let destination = self.fileURL
            await Task.detached(priority: .utility) {
                Self.writeState(snapshotToWrite, to: destination)
            }.value
            self.hasDirtyState = false
        }
    }

    nonisolated private static func containsControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    nonisolated private static func stripControlCharacters(
        _ text: String,
        preserveNewlinesAndTabs: Bool
    ) -> String {
        let hasDisallowed = text.unicodeScalars.contains { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return false }
            if preserveNewlinesAndTabs, scalar == "\n" || scalar == "\r" || scalar == "\t" {
                return false
            }
            return true
        }
        guard hasDisallowed else { return text }
        let filtered = text.unicodeScalars.filter { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return true }
            return preserveNewlinesAndTabs && (scalar == "\n" || scalar == "\r" || scalar == "\t")
        }
        return String(String.UnicodeScalarView(filtered))
    }

    nonisolated private static func sanitizeLoadedState(
        _ decoded: DictationPatternState
    ) -> (state: DictationPatternState, changed: Bool) {
        var state = decoded
        var changed = false

        var cleanPhrases: [String: DictationPhrasePattern] = [:]
        cleanPhrases.reserveCapacity(decoded.phrasePatterns.count)
        for (key, pattern) in decoded.phrasePatterns {
            let srcTrim = pattern.sourcePhrase.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefTrim = pattern.preferredPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
            if containsControlCharacters(key)
                || containsControlCharacters(pattern.sourcePhrase)
                || containsControlCharacters(pattern.preferredPhrase)
                || srcTrim.isEmpty
                || prefTrim.isEmpty
                || srcTrim == prefTrim
                || !DictationPatternAnalyzer.isPlausiblePhrasePattern(source: srcTrim, preferred: prefTrim)
            {
                changed = true
                continue
            }
            cleanPhrases[key] = pattern
        }
        state.phrasePatterns = cleanPhrases

        var cleanHabits: [String: DictationSpellingHabit] = [:]
        cleanHabits.reserveCapacity(decoded.spellingHabits.count)
        for (habitKey, var habit) in decoded.spellingHabits {
            if containsControlCharacters(habitKey) {
                changed = true
                continue
            }
            var cleanVariants: [String: Int] = [:]
            for (variant, count) in habit.variantCounts {
                if containsControlCharacters(variant)
                    || variant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    changed = true
                    continue
                }
                cleanVariants[variant] = count
            }
            if let preferred = habit.explicitPreferred,
               containsControlCharacters(preferred)
               || preferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                habit.explicitPreferred = nil
                changed = true
            }
            if cleanVariants.isEmpty {
                changed = true
                continue
            }
            habit.variantCounts = cleanVariants
            cleanHabits[habitKey] = habit
        }
        state.spellingHabits = cleanHabits

        var cleanGlobalTerms: [String: Int] = [:]
        for (term, count) in decoded.globalTerms {
            if containsControlCharacters(term) {
                changed = true
                continue
            }
            cleanGlobalTerms[term] = count
        }
        state.globalTerms = cleanGlobalTerms

        for (bundleKey, var stats) in decoded.appStats {
            var cleanRecent: [String: Int] = [:]
            var statsChanged = false
            for (term, count) in stats.recentTerms {
                if containsControlCharacters(term) {
                    statsChanged = true
                    continue
                }
                cleanRecent[term] = count
            }
            if statsChanged {
                stats.recentTerms = cleanRecent
                state.appStats[bundleKey] = stats
                changed = true
            }
        }

        var cleanCooccurrence: [String: [String: Int]] = [:]
        for (trigger, related) in decoded.cooccurrence {
            if containsControlCharacters(trigger) {
                changed = true
                continue
            }
            var cleanRelated: [String: Int] = [:]
            for (neighbor, count) in related {
                if containsControlCharacters(neighbor) {
                    changed = true
                    continue
                }
                cleanRelated[neighbor] = count
            }
            if cleanRelated.isEmpty {
                changed = true
                continue
            }
            cleanCooccurrence[trigger] = cleanRelated
        }
        state.cooccurrence = cleanCooccurrence

        return (state, changed)
    }

    nonisolated private static func writeState(_ state: DictationPatternState, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            logger.debug("Pattern persistence skipped: \(error.localizedDescription)")
        }
    }
}
