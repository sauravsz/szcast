import Foundation

/// Local shadow evidence only. No scanner, default storage, provider payload or insertion path.
@MainActor
final class DictationContextLookup {
    typealias Rank = DictationContextRanking
    typealias Context = DictationSourcePolicy.ActiveDocumentContext
    typealias Lookup = @Sendable (Context, [String], Rank.Request) async throws -> Rank.Evidence?

    private struct Job: Sendable {
        let request: Rank.Request
        let context: Context
        let tokens: [String]
    }

    private var state: DictationContextGate?
    private let now: @MainActor () -> ContinuousClock.Instant
    private let lookup: Lookup
    private var worker: Task<Void, Never>?
    private var pending: Job?
    private var ready: Rank.Evidence?

    init(
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        lookup: @escaping Lookup
    ) {
        self.now = now
        self.lookup = lookup
    }

    deinit { worker?.cancel() }

    // The recording owner must publish every transition, including revocation and index writes.
    func update(_ next: DictationContextGate?) {
        guard state != next else { return }
        invalidateContext()
        state = next
    }

    private func accepts(_ request: Rank.Request) -> Bool {
        state?.accepts(request, now: now()) == true
    }

    // Work belongs to the recording, not the transient task that submits it.
    func cancel(_ request: Rank.Request) {
        if state?.request == request { invalidateContext() }
    }

    func startLookup(_ request: Rank.Request, context: Context, tokens: [String]) {
        guard state?.request == request else { return }
        discardWork()
        guard !Task.isCancelled else { return invalidateContext() }
        guard accepts(request), context.descriptor != nil, context.documentURLString != nil,
              !tokens.isEmpty, tokens.count <= Rank.tokenLimit,
              tokens.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }) else { return }
        let job = Job(request: request, context: context, tokens: tokens)
        if worker == nil {
            launch(job)
        } else {
            pending = job
        }
    }

    private func launch(_ job: Job) {
        worker = Task { [weak self, lookup] in
            var evidence: Rank.Evidence?
            if !Task.isCancelled, self?.accepts(job.request) == true {
                evidence = try? await lookup(job.context, job.tokens, job.request)
            }
            guard let self else { return }
            worker = nil
            if !Task.isCancelled, evidence?.request == job.request, accepts(job.request) {
                ready = evidence
            }
            let next = pending
            pending = nil
            if let next, accepts(next.request) { launch(next) }
        }
    }

    /// Nonblocking check for whether an active or queued lookup belongs to `request`.
    func isPendingOrRunning(_ request: Rank.Request) -> Bool {
        state?.request == request && ready == nil && (worker != nil || pending != nil)
    }

    /// Nonblocking and single use. The caller falls back immediately when no result is ready.
    func takeReady(_ request: Rank.Request) -> Rank.Evidence? {
        guard state?.request == request else { return nil }
        guard !Task.isCancelled, accepts(request) else {
            invalidateContext()
            return nil
        }
        guard ready?.request == request else { return nil }
        defer { ready = nil }
        return ready
    }

    func invalidateContext() {
        state = nil
        discardWork()
    }

    private func discardWork() {
        ready = nil
        pending = nil
        // Keep ownership until completion even if the underlying provider ignores cancellation.
        worker?.cancel()
    }

    /// Fixture and teardown barrier only. Never call from a recognition or insertion deadline.
    func drain() async {
        while let worker { await worker.value }
    }
}
