import Darwin.Mach
import os

/// Coarse permanent intervals; free at runtime unless an Instruments session is attached.
enum Signposts {
    private static let signposter = OSSignposter(
        subsystem: "com.sauravsz.szcast.perf", category: "Performance")

    /// Own the `defer`: `withIntervalSignpost` skips its end event when the wrapped work throws.
    static func interval<T>(_ name: StaticString, around work: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return try work()
    }

    static func interval<T>(
        _ name: StaticString, around work: () async throws -> T
    ) async rethrows
        -> T
    {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return try await work()
    }

    /// Current process physical footprint in bytes, or nil if Mach task_vm_info is unavailable.
    static func residentFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS, info.phys_footprint >= 0 else { return nil }
        return UInt64(info.phys_footprint)
    }
}

/// Content-free resource attribution category (never stores keys, titles, queries, paths, or prompts).
enum ResourceSourceKind: String, Sendable, CaseIterable {
    case hiddenIdle
    case appIndexScan
    case fileIndexScan
    case dictationContextScan
    case paletteCycle
    case fileSearchQuery
    case iconCache
    case statsTelemetry
    case statsDetail
    case extensionWidget
    case aiChatStream
    case dictationModel
    case dictationWordRepo
}

/// Immutable point-in-time counter sample for Phase 5 demand attribution.
struct ResourceDemandSample: Sendable, Equatable {
    let tick: Int
    let sourceKind: ResourceSourceKind
    let starts: Int
    let completions: Int
    let cancelled: Int
    let cancelRequested: Int
    let inFlight: Int
    let queued: Int
    let publishes: Int
    let residentBytes: UInt64?

    /// Conservation check: every started operation is completed, terminally cancelled, or in flight.
    var isBalanced: Bool {
        starts >= 0
            && completions >= 0
            && cancelled >= 0
            && cancelRequested >= 0
            && inFlight >= 0
            && queued >= 0
            && publishes >= 0
            && starts == completions + cancelled + inFlight
    }
}

/// Thread-safe counter bucket separating cancellation requests from terminal cancellation acknowledgements.
final class ResourceDemandCounter: @unchecked Sendable {
    private struct State: Sendable {
        var starts = 0
        var completions = 0
        var cancelled = 0
        var cancelRequested = 0
        var inFlight = 0
        var queued = 0
        var publishes = 0
    }

    let sourceKind: ResourceSourceKind
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(sourceKind: ResourceSourceKind) {
        self.sourceKind = sourceKind
    }

    func setQueued(_ count: Int) {
        state.withLock { $0.queued = max(0, count) }
    }

    func recordStart(consumingQueued: Bool = false) {
        state.withLock {
            $0.starts += 1
            $0.inFlight += 1
            if consumingQueued, $0.queued > 0 {
                $0.queued -= 1
            }
        }
    }

    func recordPublish() {
        state.withLock { $0.publishes += 1 }
    }

    func requestCancel() {
        state.withLock { $0.cancelRequested += 1 }
    }

    func recordCompletion() {
        state.withLock {
            guard $0.inFlight > 0 else { return }
            $0.inFlight -= 1
            $0.completions += 1
        }
    }

    func recordTerminalCancel() {
        state.withLock {
            guard $0.inFlight > 0 else { return }
            $0.inFlight -= 1
            $0.cancelled += 1
        }
    }

    func sample(tick: Int, residentBytes: UInt64? = nil) -> ResourceDemandSample {
        state.withLock {
            ResourceDemandSample(
                tick: tick,
                sourceKind: sourceKind,
                starts: $0.starts,
                completions: $0.completions,
                cancelled: $0.cancelled,
                cancelRequested: $0.cancelRequested,
                inFlight: $0.inFlight,
                queued: $0.queued,
                publishes: $0.publishes,
                residentBytes: residentBytes
            )
        }
    }
}
