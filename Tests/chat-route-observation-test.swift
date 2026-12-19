import Foundation

private final class ScriptedStreamProvider: AIProvider, @unchecked Sendable {
    private let events: [AIStreamEvent]
    private let pauseEvery: Int
    private let pauseDuration: Duration
    private let onBeforeFinish: (@Sendable () async -> Void)?

    init(
        events: [AIStreamEvent],
        pauseEvery: Int = 100,
        pauseDuration: Duration = .milliseconds(45),
        onBeforeFinish: (@Sendable () async -> Void)? = nil
    ) {
        self.events = events
        self.pauseEvery = pauseEvery
        self.pauseDuration = pauseDuration
        self.onBeforeFinish = onBeforeFinish
    }

    func stream(_ request: AIRequest) -> AIProviderStream {
        AIProviderStream { continuation in
            let task = Task {
                for (index, event) in events.enumerated() {
                    if Task.isCancelled { break }
                    if case .finished = event, let onBeforeFinish {
                        await onBeforeFinish()
                    }
                    continuation.yield(event)
                    if pauseEvery > 0, (index + 1).isMultiple(of: pauseEvery) {
                        try? await Task.sleep(for: pauseDuration)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private final class StalledMidFlushProvider: AIProvider, @unchecked Sendable {
    private let prefixEvents: [AIStreamEvent]
    private let lock = NSLock()
    private var continuation: AIProviderStream.Continuation?

    init(prefixEvents: [AIStreamEvent]) {
        self.prefixEvents = prefixEvents
    }

    var isSuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return continuation != nil
    }

    func stream(_ request: AIRequest) -> AIProviderStream {
        AIProviderStream { continuation in
            for event in prefixEvents {
                continuation.yield(event)
            }
            self.lock.lock()
            self.continuation = continuation
            self.lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.lock.lock()
                self?.continuation = nil
                self?.lock.unlock()
            }
        }
    }
}

@main
@MainActor
struct ChatRouteObservationTests {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    static func main() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-chat-route-obs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let history = ChatHistoryStore(directory: root)
        let surfaces = AIChatSurfacesState(history: history)
        var defaultModel: AIModelSelection = .appleIntelligence
        var appliedRoutes: [Bool] = []
        let observation = ChatRouteObservation(
            evaluate: {
                surfaces.everyChatRunsItsOwnTools(defaultModel: defaultModel) { _ in true }
            },
            onChangeApply: { value in
                appliedRoutes.append(value)
            }
        )
        observation.start()
        expect(observation.registrations == 1, "baseline registers once")
        expect(observation.applications == 0 && appliedRoutes.isEmpty, "baseline applies zero changes")

        // 1. Stream 1,000 numbered deltas including reasoning/text boundaries through the 40 ms flush path.
        var stream1Events: [AIStreamEvent] = []
        var expectedReasoning1 = ""
        var expectedText1 = ""
        for idx in 0..<200 {
            let chunk = "r\(idx) "
            expectedReasoning1 += chunk
            stream1Events.append(.reasoning(chunk))
        }
        for idx in 0..<600 {
            let chunk = "t\(idx) "
            expectedText1 += chunk
            stream1Events.append(.text(chunk))
        }
        var expectedReasoning2 = ""
        for idx in 600..<700 {
            let chunk = "r\(idx) "
            expectedReasoning2 += chunk
            stream1Events.append(.reasoning(chunk))
        }
        for idx in 700..<1_000 {
            let chunk = idx == 999 ? "t999" : "t\(idx) "
            expectedText1 += chunk
            stream1Events.append(.text(chunk))
        }
        stream1Events.append(.finished)

        let chat = surfaces.window
        var switchedDuringStream = false
        let provider1 = ScriptedStreamProvider(
            events: stream1Events,
            pauseEvery: 150,
            pauseDuration: .milliseconds(50),
            onBeforeFinish: {
                await MainActor.run {
                    if !switchedDuringStream {
                        switchedDuringStream = true
                        chat.setModel(.codex(model: "gpt-5", effort: nil))
                        defaultModel = .codex(model: "gpt-5", effort: nil)
                        surfaces.quickAI.setModel(.codex(model: "gpt-5", effort: nil))
                    }
                }
            }
        )

        expect(chat.send("stream 1", using: provider1), "stream 1 starts")
        let stream1Done = await waitUntil { !chat.isStreaming }
        try? await Task.sleep(for: .milliseconds(60))
        expect(stream1Done, "stream 1 finishes")

        let assistant1 = chat.session.messages.last
        expect(assistant1?.state == .complete, "stream 1 completes cleanly")
        expect(assistant1?.text == expectedText1, "stream 1 preserves exact ordered text")
        expect(assistant1?.reasoning.count == 2, "stream 1 preserves two reasoning/text boundaries")
        if let reasoning = assistant1?.reasoning, reasoning.count == 2 {
            expect(
                reasoning[0].text == expectedReasoning1,
                "first reasoning block matches exact ordered deltas")
            expect(
                reasoning[1].text == expectedReasoning2,
                "second reasoning block matches exact ordered deltas")
        }
        expect(
            assistant1?.text.components(separatedBy: "t999").count == 2,
            "last fragment t999 appears exactly once")
        expect(
            observation.applications == 1 && appliedRoutes == [true],
            "switching routing once produces exactly one changed-route apply (\(observation.applications))")
        expect(
            observation.registrations == 2,
            "streaming 1,000 deltas causes zero flush-driven observer churn (registrations=\(observation.registrations))")

        // 2. Cancel a second stream mid-flush and immediately start a third stream.
        let stalledProvider = StalledMidFlushProvider(prefixEvents: [
            .reasoning("stale-reason "),
            .text("stale-midflush-gen2 ")
        ])
        expect(chat.send("stream 2", using: stalledProvider), "stream 2 starts")
        let stalledSuspended = await waitUntil { stalledProvider.isSuspended }
        expect(stalledSuspended, "stream 2 suspends mid-flush")
        chat.cancel()
        expect(!chat.isStreaming, "cancelled stream 2 settles immediately")

        let stream3Provider = ScriptedStreamProvider(
            events: [.text("fresh-0 "), .text("fresh-1 "), .text("fresh-final"), .finished],
            pauseEvery: 2,
            pauseDuration: .milliseconds(45)
        )
        expect(chat.send("stream 3", using: stream3Provider), "stream 3 starts immediately after cancel")
        let stream3Done = await waitUntil { !chat.isStreaming }
        try? await Task.sleep(for: .milliseconds(60))
        expect(stream3Done, "stream 3 finishes")

        let assistant3 = chat.session.messages.last
        expect(assistant3?.state == .complete, "stream 3 completes cleanly")
        expect(assistant3?.text == "fresh-0 fresh-1 fresh-final", "stream 3 preserves exact text")
        expect(
            assistant3?.text.contains("stale-midflush-gen2") == false
                && assistant3?.reasoning.contains(where: { $0.text.contains("stale-reason") }) == false,
            "stream 3 contains zero old-generation text or reasoning")
        expect(
            chat.routeModel == .codex(model: "gpt-5", effort: nil),
            "routeModel stays synchronized with session.model")

        let registrationsBeforeOpen = observation.registrations
        chat.startNewChat()
        try? await Task.sleep(for: .milliseconds(20))
        expect(chat.routeModel == nil, "startNewChat resets routeModel")
        expect(
            observation.registrations >= registrationsBeforeOpen,
            "clearing session model notifies route observer when model changes")

        observation.stop()
        print(
            "registrations=\(observation.registrations) "
                + "evaluations=\(observation.evaluations) "
                + "applications=\(observation.applications)")
        print("\(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
