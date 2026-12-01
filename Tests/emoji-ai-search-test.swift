import Foundation
import os

@main
@MainActor
struct EmojiAISearchTests {
    enum DummyError: LocalizedError {
        case offline

        var errorDescription: String? { "Network offline" }
    }

    final class MockState: @unchecked Sendable {
        private struct Snapshot {
            var currentModel = "model-a"
            var callCount = 0
            var shouldFail = false
        }

        private let lock = OSAllocatedUnfairLock(initialState: Snapshot())

        var currentModel: String {
            get { lock.withLock { $0.currentModel } }
            set { lock.withLock { $0.currentModel = newValue } }
        }

        var callCount: Int {
            lock.withLock { $0.callCount }
        }

        var shouldFail: Bool {
            get { lock.withLock { $0.shouldFail } }
            set { lock.withLock { $0.shouldFail = newValue } }
        }

        func recordCallAndCheckShouldFail() -> (model: String, shouldFail: Bool) {
            lock.withLock {
                $0.callCount += 1
                return ($0.currentModel, $0.shouldFail)
            }
        }
    }

    static var failures = 0
    static var passes = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        print("Testing AI-backed Emoji Search...")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let frequent = FrequentEmojiStore(fileURL: tempDir.appendingPathComponent("frequent.json"))
        let index = EmojiIndex()
        await index.load()
        expect(index.isLoaded, "EmojiIndex loads built-in catalog")

        // 1. Query normalization & think-tag stripping
        expect(
            EmojiSemanticSearchEngine.normalizedQuery(" :Monday   Blues: ") == "monday blues",
            "Colon wrapping and extra whitespace are normalized"
        )

        let rawResponse = """
            <think>Thinking through vibes and options... rocket, fireworks, celebration.</think>
            1. 🥳 **Party**
            2. 🎉
            - 👩🏻‍💻 + 🚀
            * 💯 # + ☕️ 1️⃣
            • "unused prose" — 😀
            """
        let candidates = EmojiSemanticSearchEngine.extractGlyphCandidates(from: rawResponse)
        expect(candidates.contains("🥳"), "Extracts party face")
        expect(candidates.contains("🎉"), "Extracts party popper")
        expect(candidates.contains("👩‍💻"), "Strips skin-tone modifier from ZWJ technologist")
        expect(candidates.contains("🚀"), "Extracts rocket")
        expect(candidates.contains("💯"), "Extracts 100")
        expect(candidates.contains("☕️"), "Extracts coffee with VS16")
        expect(candidates.contains("1️⃣"), "Keeps multi-scalar keycap sequence")
        expect(!candidates.contains("*"), "Rejects markdown asterisk bullet")
        expect(!candidates.contains("#"), "Rejects bare ASCII hash")
        expect(!candidates.contains("+"), "Rejects bare ASCII plus")
        expect(!candidates.contains("•"), "Rejects typographic bullet")
        expect(!candidates.contains("—"), "Rejects em dash")
        expect(!candidates.contains("1"), "Rejects numbered list digit")

        let unclosedThink = "<think>Still thinking 🤬😡"
        expect(
            EmojiSemanticSearchEngine.extractGlyphCandidates(from: unclosedThink).isEmpty,
            "Unclosed think tag content is ignored"
        )

        // 2. Catalog validation & VS16 resolution
        let resolved = index.resolveEntries(for: ["☕️", "🧪", "notanemoji", "☕", "🥳"])
        expect(
            resolved.map(\.glyph) == ["☕", "🧪", "🥳"],
            "VS16 coffee resolves to catalog entry and deduplicates without bogus entries"
        )

        // 3. Blending order (single unified Results flow)
        let localSample = index.resolveEntries(for: ["🔥"])
        let aiSample = index.resolveEntries(for: ["🥳", "🔥", "🎉"])
        let fallbackSample = index.resolveEntries(for: ["✨", "🔥"])

        let autoBlend = EmojiSemanticSearchEngine.blendResults(
            local: localSample,
            ai: aiSample,
            semanticFallback: fallbackSample,
            preferAI: false,
            limit: 10
        )
        expect(
            autoBlend.map(\.glyph) == ["🔥", "🥳", "🎉", "✨"],
            "Auto-fallback keeps strong local match first then appends deduplicated AI & fallback hits"
        )

        let forcedBlend = EmojiSemanticSearchEngine.blendResults(
            local: localSample,
            ai: aiSample,
            semanticFallback: fallbackSample,
            preferAI: true,
            limit: 10
        )
        expect(
            forcedBlend.map(\.glyph) == ["🥳", "🔥", "🎉", "✨"],
            "Explicit Tab mode puts AI matches first in deduplicated order"
        )

        // 4. Async service: gating, debounce, force-AI, model-keyed cache, and error recovery
        let state = MockState()

        let service = EmojiAISearchService(
            index: index,
            autoDebounce: .milliseconds(25),
            timeout: .seconds(2),
            activeModelKeyProvider: { state.currentModel },
            routeProvider: {
                let modelSnapshot = state.currentModel
                return EmojiAISearchService.Route(
                    modelKey: modelSnapshot,
                    displayName: modelSnapshot,
                    run: { _, userPrompt in
                        let (_, shouldFail) = state.recordCallAndCheckShouldFail()
                        if shouldFail { throw DummyError.offline }
                        if modelSnapshot == "model-a" {
                            return userPrompt.contains("monday") ? "😩 ☕ 💀" : "🥳 🎉"
                        }
                        return "🚀 ✨ 💡"
                    }
                )
            }
        )

        // Strong local match (>= 3) skips auto AI call
        service.scheduleIfNeeded(query: "smile", localMatchCount: 10, forceAI: false)
        try? await Task.sleep(for: .milliseconds(60))
        expect(state.callCount == 0, "Strong local match suppresses automatic AI query")

        // Short query (< 3 chars) skips auto AI call
        service.scheduleIfNeeded(query: "hi", localMatchCount: 0, forceAI: false)
        try? await Task.sleep(for: .milliseconds(60))
        expect(state.callCount == 0, "Sub-3-char query suppresses automatic AI query")

        // Weak match triggers auto AI call after debounce and caches result
        service.scheduleIfNeeded(query: "monday blues", localMatchCount: 0, forceAI: false)
        try? await Task.sleep(for: .milliseconds(90))
        expect(state.callCount == 1, "Weak >=3-char match invokes selected AI model once")
        let mondayEntries = service.cachedEntries(for: "monday blues")
        expect(mondayEntries.map(\.glyph) == ["😩", "☕", "💀"], "Cached AI entries match model output")

        // Re-scheduling cached query for same model avoids extra call
        service.scheduleIfNeeded(query: "Monday   Blues", localMatchCount: 0, forceAI: true)
        try? await Task.sleep(for: .milliseconds(40))
        expect(state.callCount == 1, "Normalized cache hit avoids duplicate AI calls")

        // Switching selected model in AI uses new model instead of stale cache
        state.currentModel = "model-b"
        service.scheduleIfNeeded(query: "monday blues", localMatchCount: 0, forceAI: true)
        try? await Task.sleep(for: .milliseconds(40))
        expect(state.callCount == 2, "Switching active model bypasses previous model cache")
        expect(
            service.cachedEntries(for: "monday blues").map(\.glyph) == ["🚀", "✨", "💡"],
            "Cached results track the newly selected model"
        )

        // Failed auto search stays silent and does not cache failure; Tab retry succeeds
        state.shouldFail = true
        service.scheduleIfNeeded(query: "deploy friday", localMatchCount: 0, forceAI: false)
        try? await Task.sleep(for: .milliseconds(80))
        expect(service.lastErrorMessage == nil, "Auto fallback error stays silent")

        service.scheduleIfNeeded(query: "deploy friday", localMatchCount: 0, forceAI: true)
        try? await Task.sleep(for: .milliseconds(40))
        expect(service.lastErrorMessage == "Network offline", "Forced Tab failure surfaces error")

        state.shouldFail = false
        service.scheduleIfNeeded(query: "deploy friday", localMatchCount: 0, forceAI: true)
        try? await Task.sleep(for: .milliseconds(40))
        expect(
            service.lastErrorMessage == nil && !service.cachedEntries(for: "deploy friday").isEmpty,
            "Transient failures are not cached and retry cleanly"
        )

        // Keep frequent param exercised
        expect(index.localTextResults("smile", frequent: frequent).count >= 3, "Local text hits stay strong")

        if failures > 0 {
            print("FAILED: \(failures) failures in emoji-ai-search-test")
            exit(1)
        }
        print("PASSED: All \(passes) assertions passed")
    }
}
