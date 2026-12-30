import Foundation
import OSLog
import Synchronization

/// Silent background learner adapting formatting, spelling, and vocabulary priors from dictation history & edits.
@MainActor
final class DictationPatternStore {
    nonisolated private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationPatterns")

    private nonisolated final class WeakQueue: @unchecked Sendable {
        weak var queue: DispatchQueue?
        init(_ queue: DispatchQueue) { self.queue = queue }
    }
    private nonisolated static let writeQueues = Mutex<[URL: WeakQueue]>([:])

    private nonisolated static func sharedWriteQueue(for url: URL) -> DispatchQueue {
        let key = url.standardizedFileURL
        return writeQueues.withLock { map in
            map = map.filter { $0.value.queue != nil }
            if let existing = map[key]?.queue { return existing }
            let created = DispatchQueue(label: "szcast.dictation.patterns", qos: .utility)
            map[key] = WeakQueue(created)
            return created
        }
    }

    private let fileURL: URL
    private let writeQueue: DispatchQueue
    private var state: DictationPatternState
    private var runtimeSnapshot: DictationPatternRuntimeSnapshot
    private var workTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var pendingWriteObserver: Task<Void, Never>?
    private var pendingInputs: [DictationPatternInput] = []
    private var pendingEdits: [(pasted: String, edited: String, bundleID: String?, appName: String?, date: Date)] = []
    private var inFlightInputs: [DictationPatternInput] = []
    private var inFlightEdits: [(pasted: String, edited: String, bundleID: String?, appName: String?, date: Date)] = []
    private var stateEpoch: UInt64 = 0
    private var isTerminating = false
    private var saveGeneration: UInt64 = 0
    private(set) var hasDirtyState = false
    private(set) var canWrite = true

    init(fileURL: URL = AppPaths.applicationSupport().appending(path: "dictation-patterns.json")) {
        self.fileURL = fileURL
        let queue = Self.sharedWriteQueue(for: fileURL)
        self.writeQueue = queue
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            self.state = DictationPatternState()
            self.runtimeSnapshot = .empty
            return
        }
        let readResult: Result<Data, Error> = queue.sync {
            Result { try Data(contentsOf: fileURL) }
        }
        guard case .success(let data) = readResult else {
            self.canWrite = false
            self.state = DictationPatternState()
            self.runtimeSnapshot = .empty
            Self.logger.error("Failed to read dictation patterns; preserving existing file and disabling writes")
            return
        }
        guard let decoded = try? JSONDecoder().decode(DictationPatternState.self, from: data),
              decoded.schemaVersion == DictationPatternState.currentSchemaVersion
        else {
            _ = Self.backupCorruptFile(at: fileURL)
            self.canWrite = false
            self.state = DictationPatternState()
            self.runtimeSnapshot = .empty
            Self.logger.error("Unrecognized or corrupt dictation patterns; backed up file and disabled writes")
            return
        }
        let sanitized = Self.sanitizeLoadedState(decoded)
        self.state = sanitized.state
        self.runtimeSnapshot = DictationPatternAnalyzer.buildRuntimeSnapshot(from: sanitized.state)
        if sanitized.changed {
            let saved = queue.sync {
                Self.writeState(sanitized.state, to: fileURL)
            }
            if !saved {
                self.hasDirtyState = true
            }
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
        isTerminating = true
        stateEpoch &+= 1
        workTask?.cancel()
        workTask = nil
        saveTask?.cancel()
        saveTask = nil

        var changed = false
        let combinedInputs = inFlightInputs + pendingInputs
        inFlightInputs.removeAll()
        pendingInputs.removeAll()
        if !combinedInputs.isEmpty,
           DictationPatternAnalyzer.ingestHistoryBatch(combinedInputs, into: &state)
        {
            changed = true
        }
        let combinedEdits = inFlightEdits + pendingEdits
        inFlightEdits.removeAll()
        pendingEdits.removeAll()
        if !combinedEdits.isEmpty {
            for item in combinedEdits where DictationPatternAnalyzer.ingestPostPasteEdit(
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
            saveGeneration &+= 1
            hasDirtyState = true
        }
        guard canWrite else { return }
        if hasDirtyState {
            let generation = saveGeneration
            let snapshot = state
            let destination = fileURL
            let saved = writeQueue.sync {
                Self.writeState(snapshot, to: destination)
            }
            if saved, generation == saveGeneration {
                hasDirtyState = false
            }
        }
    }

    /// Awaits pending background processing in tests without waiting for debounce timers.
    func flushForTesting() async {
        guard !isTerminating else { return }
        workTask?.cancel()
        workTask = nil
        saveTask?.cancel()
        saveTask = nil
        await processPendingOffMain(writeImmediately: true)
        if hasDirtyState, canWrite {
            await writeNow(snapshot: state, generation: saveGeneration)
        } else {
            await pendingWriteObserver?.value
        }
    }

    private func enqueueInputs(_ inputs: [DictationPatternInput]) {
        guard !isTerminating else { return }
        pendingInputs.append(contentsOf: inputs)
        scheduleProcessing(delayMs: 350)
    }

    private func scheduleProcessing(delayMs: Int) {
        guard !isTerminating else { return }
        workTask?.cancel()
        workTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled, !self.isTerminating else { return }
            await self.processPendingOffMain(writeImmediately: false)
        }
    }

    private func processPendingOffMain(writeImmediately: Bool) async {
        guard !isTerminating, !pendingInputs.isEmpty || !pendingEdits.isEmpty else { return }
        let startEpoch = stateEpoch
        let inputsBatch = pendingInputs
        let editsBatch = pendingEdits
        inFlightInputs.append(contentsOf: inputsBatch)
        inFlightEdits.append(contentsOf: editsBatch)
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
            guard changed, !Task.isCancelled else { return (working, .empty, false) }
            let rebuilt = DictationPatternAnalyzer.buildRuntimeSnapshot(from: working)
            return (working, rebuilt, true)
        }.value

        // Drop stale detached results if termination or a newer flush/commit bumped the epoch.
        guard !Task.isCancelled, !isTerminating, stateEpoch == startEpoch else { return }
        inFlightInputs.removeAll(keepingCapacity: true)
        inFlightEdits.removeAll(keepingCapacity: true)
        guard result.changed else { return }
        stateEpoch &+= 1
        state = result.updated
        runtimeSnapshot = result.snapshot
        saveGeneration &+= 1
        hasDirtyState = true

        if writeImmediately {
            await writeNow(snapshot: state, generation: saveGeneration)
        } else {
            scheduleSave()
        }
    }

    private func scheduleSave() {
        guard canWrite, !isTerminating else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled, !self.isTerminating else { return }
            self.enqueueWrite(snapshot: self.state, generation: self.saveGeneration)
        }
    }

    private func enqueueWrite(snapshot: DictationPatternState, generation: UInt64) {
        guard canWrite, !isTerminating else { return }
        let destination = fileURL
        let result = AsyncStream<Bool>.makeStream()
        writeQueue.async {
            result.continuation.yield(Self.writeState(snapshot, to: destination))
            result.continuation.finish()
        }
        pendingWriteObserver = Task { @MainActor [weak self] in
            for await saved in result.stream {
                guard let self else { return }
                if saved, generation == self.saveGeneration {
                    self.hasDirtyState = false
                }
            }
        }
    }

    private func writeNow(snapshot: DictationPatternState, generation: UInt64) async {
        guard canWrite, !isTerminating else { return }
        let destination = fileURL
        let saved = await withCheckedContinuation { continuation in
            writeQueue.async {
                continuation.resume(returning: Self.writeState(snapshot, to: destination))
            }
        }
        if saved, generation == saveGeneration {
            hasDirtyState = false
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

    @discardableResult
    nonisolated private static func backupCorruptFile(at url: URL) -> URL? {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        let stamp = Int(Date().timeIntervalSince1970)
        var candidate = dir.appendingPathComponent("\(stem).corrupt-\(stamp).\(ext)")
        var suffix = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem).corrupt-\(stamp)-\(suffix).\(ext)")
            suffix += 1
        }
        do {
            try fm.copyItem(at: url, to: candidate)
            return candidate
        } catch {
            logger.error("Failed to back up corrupt pattern store: \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    nonisolated private static func writeState(_ state: DictationPatternState, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            logger.debug("Pattern persistence skipped: \(error.localizedDescription)")
            return false
        }
    }
}
