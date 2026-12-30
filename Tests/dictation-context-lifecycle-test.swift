import Foundation

@main
@MainActor
struct DictationContextLifecycleTest {
    typealias Rank = DictationContextRanking
    typealias Policy = DictationSourcePolicy
    typealias Index = DictationContextIndex
    typealias Gate = DictationContextGate
    enum Failure: Error { case assertion(String) }

    @MainActor
    private final class Owner {
        var now = ContinuousClock.now
        weak var slot: DictationContextLookup?
        var state: Gate? {
            didSet { slot?.update(state) }
        }

        func select(_ request: Rank.Request) {
            state = Gate(request: request, enabled: true, instant: false, raw: false, secure: false,
                         sensitive: false, screenAllowed: true, usedOCR: false, ocrAllowed: false,
                         deadline: now.advanced(by: .milliseconds(300)))
        }
    }

    @MainActor
    private final class Probe {
        var starts: [UUID] = []
        var active = 0
        var peak = 0
        var stalled: UUID?
        var sawClosed = false
        let barrier = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()

        func lookup(_ index: Index, _ context: Policy.ActiveDocumentContext, _ tokens: [String],
                    _ request: Rank.Request) async throws -> Rank.Evidence? {
            starts.append(request.query)
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            let result: Rank.Evidence?
            do {
                result = try await index.shadowEvidence(for: context, tokens: tokens, request: request)
            } catch {
                if let failure = error as? Index.Failure, failure == .closed { sawClosed = true }
                if request.query == stalled { barrier.continuation.finish() }
                throw error
            }
            if request.query == stalled {
                await withCheckedContinuation { pause in
                    barrier.continuation.yield(pause)
                    barrier.continuation.finish()
                }
            }
            return result
        }
    }

    static func expect(_ passed: Bool, _ reason: String) throws {
        guard passed else { throw Failure.assertion(reason) }
    }

    static func main() async throws {
        guard let tmp = ProcessInfo.processInfo.environment["TMPDIR"], tmp.hasPrefix("/") else {
            throw Failure.assertion("Use an isolated absolute TMPDIR")
        }
        guard let resolvedTmp = realpath(tmp, nil) else {
            throw Failure.assertion("Unable to resolve TMPDIR")
        }
        let resolvedPath = String(cString: resolvedTmp)
        free(resolvedTmp)
        let dir = URL(filePath: resolvedPath, directoryHint: .isDirectory).appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let root = Policy.ApprovedRoot(id: .init(rawValue: "SyntheticRoot"), kind: .aiosWorkspace,
                                       rawPath: "/example/FixtureWorkspace", resolvedPath: "/example/FixtureWorkspace")
        let environment = Policy.Environment(namespace: .init(bytes: Data(repeating: 42, count: 32)), roots: [root])
        let instant = Date(timeIntervalSince1970: 1_765_000_000)
        let descriptor = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: root.id,
            relativeComponents: ["AIOS — 1. Projects", "Aurora", "Plan.md"],
            fileIdentity: .init(volumeID: "FixtureVolume", fileNumber: 7), size: 64, modifiedAt: instant,
            policyRevision: 1, accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false))
        let context = Policy.ActiveDocumentContext(
            documentURLString: root.rawPath + "/" + descriptor.relativeComponents.joined(separator: "/"),
            descriptor: descriptor)
        let index = Index(configuration: .init(url: url, environment: environment, settings: .init(),
                                               extractionVersion: 1, phoneticKey: { $0 }, clock: { instant }))
        let owner = Owner()
        let probe = Probe()
        let slot = DictationContextLookup(now: { owner.now }) { context, tokens, request in
            try await probe.lookup(index, context, tokens, request)
        }
        owner.slot = slot
        let recording = UUID()
        let target = UUID()
        func request(_ generation: Int64) -> Rank.Request {
            .init(recording: recording, target: target, query: UUID(), policyRevision: 1, generation: generation)
        }
        let tokens = Rank.tokens(from: "CedarDesk")
        let denied = request(0)
        let exclusions: [(inout Gate) -> Void] = [
            { $0.enabled = false }, { $0.instant = true }, { $0.raw = true }, { $0.secure = true },
            { $0.sensitive = true }, { $0.screenAllowed = false }, { $0.usedOCR = true }
        ]
        for exclude in exclusions {
            owner.select(denied)
            guard var state = owner.state else { throw Failure.assertion("Missing state") }
            exclude(&state)
            owner.state = state
            slot.startLookup(denied, context: context, tokens: tokens)
            await slot.drain()
        }
        owner.select(denied)
        slot.startLookup(denied, context: .init(documentURLString: nil), tokens: tokens)
        await slot.drain()
        try expect(probe.starts.isEmpty && !FileManager.default.fileExists(atPath: url.path), "Denied paths opened index")

        try await index.replace(descriptor, terms: [.init("CedarDesk")], scanID: 1)
        let generation = try await index.snapshot().generation
        let first = request(generation)
        let middle = request(generation)
        let latest = request(generation)
        probe.stalled = first.query
        owner.select(first)
        slot.startLookup(first, context: context, tokens: tokens)
        var pauses = probe.barrier.stream.makeAsyncIterator()
        guard let resume = await pauses.next() else { throw Failure.assertion("Missing barrier") }
        let immediate = slot.takeReady(first)
        for next in [middle, latest] {
            owner.select(next)
            slot.startLookup(next, context: context, tokens: tokens)
        }
        resume.resume()
        await slot.drain()
        try expect(immediate == nil && probe.peak == 1, "No second wait or overlapping lookup")
        try expect(probe.starts == [first.query, latest.query], "Only the latest replacement can start")
        try expect(slot.takeReady(first) == nil, "Stale lookup consumed another request")
        slot.cancel(first)
        let hits = slot.takeReady(latest)?.hits ?? []
        try expect(hits.contains { $0.spelling == "CedarDesk" }, "Latest lookup did not reach the real index")
        try expect(slot.takeReady(latest) == nil, "Result consumed twice")

        let staleStates = [
            Rank.Request(recording: UUID(), target: target, query: latest.query, policyRevision: 1, generation: generation),
            Rank.Request(recording: recording, target: UUID(), query: latest.query, policyRevision: 1, generation: generation),
            request(generation),
            Rank.Request(recording: recording, target: target, query: latest.query, policyRevision: 2, generation: generation),
            Rank.Request(recording: recording, target: target, query: latest.query, policyRevision: 1, generation: generation + 1)
        ]
        for stale in staleStates {
            owner.select(latest)
            slot.startLookup(latest, context: context, tokens: tokens)
            await slot.drain()
            owner.select(stale)
            try expect(slot.takeReady(latest) == nil, "Changed identity exposed old evidence")
            owner.select(latest)
            try expect(slot.takeReady(latest) == nil, "Returning to an old identity revived stale evidence")
        }
        for change in exclusions {
            owner.select(latest)
            slot.startLookup(latest, context: context, tokens: tokens)
            await slot.drain()
            guard var state = owner.state else { throw Failure.assertion("Missing current state") }
            change(&state)
            owner.state = state
            try expect(slot.takeReady(latest) == nil, "Revoked context disclosed evidence")
            owner.select(latest)
            try expect(slot.takeReady(latest) == nil, "Re-enabling revived a discarded result")
        }
        owner.select(latest)
        slot.startLookup(latest, context: context, tokens: tokens)
        await slot.drain()
        owner.state?.enabled = false
        owner.state?.enabled = true
        try expect(slot.takeReady(latest) == nil, "Intervening revocation revived unread evidence")
        slot.startLookup(latest, context: context, tokens: tokens)
        await slot.drain()
        let consumer = Task { @MainActor in slot.takeReady(latest) }
        consumer.cancel()
        let cancelled = await consumer.value
        try expect(cancelled == nil && slot.takeReady(latest) == nil, "Cancelled reader left evidence available")
        owner.select(latest)
        slot.startLookup(latest, context: context, tokens: tokens)
        await slot.drain()
        owner.now = owner.now.advanced(by: .milliseconds(300))
        try expect(slot.takeReady(latest) == nil, "Deadline must be exclusive")
        owner.select(latest)
        slot.startLookup(latest, context: context, tokens: tokens)
        slot.invalidateContext()
        await slot.drain()
        try expect(slot.takeReady(latest) == nil, "Cancellation leaked a pending result")
        owner.select(latest)
        slot.startLookup(latest, context: context, tokens: tokens)
        await slot.drain()
        try await index.replace(descriptor, terms: [.init("CedarDraft")], scanID: 2)
        let advanced = try await index.snapshot().generation
        try expect(advanced != generation, "Expected independent generation advance")
        let fresh = Rank.Request(recording: recording, target: target, query: latest.query,
                                 policyRevision: 1, generation: advanced)
        owner.select(fresh)
        try expect(slot.takeReady(latest) == nil && slot.takeReady(fresh) == nil,
                   "Independent generation advance must discard unread prior evidence")
        owner.select(latest)
        slot.startLookup(latest, context: context, tokens: tokens)
        await slot.drain()
        try expect(slot.takeReady(latest) == nil, "Stale index generation reached the owner")
        owner.select(fresh)
        slot.startLookup(fresh, context: context, tokens: Rank.tokens(from: "CedarDraft"))
        await slot.drain()
        try expect(slot.takeReady(fresh)?.hits.contains { $0.spelling == "CedarDraft" } == true, "Fresh read failed")
        await index.close()
        slot.startLookup(fresh, context: context, tokens: Rank.tokens(from: "CedarDraft"))
        await slot.drain()
        try expect(probe.sawClosed && slot.takeReady(fresh) == nil, "Unavailable store must return no evidence")
        print("Dictation context lifecycle passed: denied=7 overlap=0 stale=0 duplicates=0")
    }
}
