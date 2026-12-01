import Foundation
import Observation
import os

/// Runs debounced, cached emoji search using the model selected in AI Settings.
@MainActor
@Observable
final class EmojiAISearchService {
    struct Route: Sendable {
        let modelKey: String
        let displayName: String
        let run: @Sendable (_ systemPrompt: String, _ userPrompt: String) async throws -> String
    }

    private enum SearchError: LocalizedError {
        case timedOut

        var errorDescription: String? {
            switch self {
            case .timedOut:
                return String(localized: "AI emoji search timed out.")
            }
        }
    }

    private struct CacheKey: Hashable {
        let query: String
        let modelKey: String
    }

    private struct CachedEntry {
        let glyphs: [String]
        let timestamp: Date
    }

    static let autoDebounceDelay = Duration.milliseconds(400)
    static let defaultTimeout = Duration.seconds(12)
    private static let cacheLimit = 100
    private static let cacheTTL: TimeInterval = 1_800
    private static let emptyResultTTL: TimeInterval = 180

    private let index: EmojiIndex
    private let autoDebounce: Duration
    private let timeout: Duration
    @ObservationIgnored private let activeModelKeyProvider: @MainActor () -> String?
    @ObservationIgnored private let routeProvider: @MainActor () -> Route?

    @ObservationIgnored private var cache: [CacheKey: CachedEntry] = [:]
    @ObservationIgnored private let taskBox = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private var inFlightKey: CacheKey?
    @ObservationIgnored private var inFlightForced = false
    @ObservationIgnored private var generation: UInt64 = 0

    private(set) var revision: Int = 0
    private(set) var isSearching = false
    private(set) var activeSearchQuery: String?
    private(set) var activeModelName: String?
    private(set) var lastErrorMessage: String?

    init(
        index: EmojiIndex,
        autoDebounce: Duration = autoDebounceDelay,
        timeout: Duration = defaultTimeout,
        activeModelKeyProvider: @escaping @MainActor () -> String?,
        routeProvider: @escaping @MainActor () -> Route?
    ) {
        self.index = index
        self.autoDebounce = autoDebounce
        self.timeout = timeout
        self.activeModelKeyProvider = activeModelKeyProvider
        self.routeProvider = routeProvider
    }

    deinit {
        taskBox.withLock {
            $0?.cancel()
            $0 = nil
        }
    }

    func isSearching(for query: String) -> Bool {
        let normalized = EmojiSemanticSearchEngine.normalizedQuery(query)
        return isSearching && !normalized.isEmpty && activeSearchQuery == normalized
    }

    /// Reads cached AI catalog entries for `query` under the active AI model without mutating state.
    func cachedEntries(for query: String, limit: Int = 32) -> [EmojiEntry] {
        _ = revision
        let normalized = EmojiSemanticSearchEngine.normalizedQuery(query)
        guard !normalized.isEmpty, let modelKey = activeModelKeyProvider() else { return [] }
        let key = CacheKey(query: normalized, modelKey: modelKey)
        guard let glyphs = cachedGlyphs(for: key), !glyphs.isEmpty else { return [] }
        return index.resolveEntries(for: glyphs, limit: limit)
    }

    /// Schedules an AI emoji lookup automatically on weak local matches or immediately when `forceAI` is set.
    func scheduleIfNeeded(query: String, localMatchCount: Int, forceAI: Bool) {
        let normalized = EmojiSemanticSearchEngine.normalizedQuery(query)
        guard !normalized.isEmpty else {
            cancel()
            return
        }

        let shouldRun =
            forceAI
            || (normalized.count >= EmojiSemanticSearchEngine.minimumAutoAIQueryLength
                && localMatchCount < EmojiSemanticSearchEngine.weakLocalMatchThreshold)

        guard shouldRun else {
            cancelInFlight(clearError: true)
            return
        }

        guard let route = routeProvider() else {
            cancelInFlight(clearError: false)
            if forceAI {
                lastErrorMessage = String(localized: "Select an AI model in AI Settings to use AI emoji search.")
                revision &+= 1
            } else if lastErrorMessage != nil {
                lastErrorMessage = nil
                revision &+= 1
            }
            return
        }

        let key = CacheKey(query: normalized, modelKey: route.modelKey)
        if cachedGlyphs(for: key) != nil {
            cancelInFlight(clearError: true)
            return
        }

        if inFlightKey == key, (!forceAI || inFlightForced) {
            return
        }

        cancelCurrentTask()
        generation &+= 1
        let expectedGeneration = generation
        inFlightKey = key
        inFlightForced = forceAI
        isSearching = true
        activeSearchQuery = normalized
        activeModelName = route.displayName
        lastErrorMessage = nil

        let systemPrompt = EmojiSemanticSearchEngine.systemPrompt()
        let userPrompt = EmojiSemanticSearchEngine.userPrompt(for: normalized)
        let debounceDelay = forceAI ? Duration.zero : autoDebounce
        let timeoutDuration = timeout

        let task = Task { [weak self] in
            if debounceDelay > .zero {
                try? await Task.sleep(for: debounceDelay)
            }
            guard !Task.isCancelled, let self else { return }

            do {
                let raw = try await Self.runWithTimeout(timeoutDuration) {
                    try await route.run(systemPrompt, userPrompt)
                }
                guard !Task.isCancelled else { return }
                self.finishSuccess(
                    rawResponse: raw,
                    key: key,
                    expectedGeneration: expectedGeneration
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.finishFailure(
                    message: error.localizedDescription,
                    key: key,
                    isForced: forceAI,
                    expectedGeneration: expectedGeneration
                )
            }
        }
        taskBox.withLock { $0 = task }
    }

    func cancel() {
        cancelInFlight(clearError: true)
    }

    private func finishSuccess(
        rawResponse: String,
        key: CacheKey,
        expectedGeneration: UInt64
    ) {
        guard generation == expectedGeneration, inFlightKey == key else { return }
        let candidates = EmojiSemanticSearchEngine.extractGlyphCandidates(from: rawResponse)
        let resolvedGlyphs = index.resolveEntries(for: candidates).map(\.glyph)
        storeCache(resolvedGlyphs, for: key)
        inFlightKey = nil
        inFlightForced = false
        isSearching = false
        activeSearchQuery = nil
        lastErrorMessage = nil
        revision &+= 1
    }

    private func finishFailure(
        message: String,
        key: CacheKey,
        isForced: Bool,
        expectedGeneration: UInt64
    ) {
        guard generation == expectedGeneration, inFlightKey == key else { return }
        inFlightKey = nil
        inFlightForced = false
        isSearching = false
        activeSearchQuery = nil
        lastErrorMessage = isForced ? message : nil
        revision &+= 1
    }

    private func cancelInFlight(clearError: Bool) {
        cancelCurrentTask()
        generation &+= 1
        let hadState = isSearching || activeSearchQuery != nil || (clearError && lastErrorMessage != nil)
        inFlightKey = nil
        inFlightForced = false
        isSearching = false
        activeSearchQuery = nil
        if clearError {
            lastErrorMessage = nil
        }
        if hadState {
            revision &+= 1
        }
    }

    private func cancelCurrentTask() {
        taskBox.withLock {
            $0?.cancel()
            $0 = nil
        }
    }

    private func cachedGlyphs(for key: CacheKey) -> [String]? {
        guard let entry = cache[key] else { return nil }
        let age = Date().timeIntervalSince(entry.timestamp)
        let allowedTTL = entry.glyphs.isEmpty ? Self.emptyResultTTL : Self.cacheTTL
        guard age < allowedTTL else {
            cache.removeValue(forKey: key)
            return nil
        }
        return entry.glyphs
    }

    private func storeCache(_ glyphs: [String], for key: CacheKey) {
        if cache.count >= Self.cacheLimit, cache[key] == nil,
           let oldestKey = cache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key
        {
            cache.removeValue(forKey: oldestKey)
        }
        cache[key] = CachedEntry(glyphs: glyphs, timestamp: Date())
    }

    private nonisolated static func runWithTimeout(
        _ duration: Duration,
        operation: @escaping @Sendable () async throws -> String
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: duration)
                throw SearchError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw CancellationError()
            }
            return first
        }
    }
}
