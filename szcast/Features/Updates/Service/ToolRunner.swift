import Foundation

/// Drained as it arrives, so a tool outwriting the pipe buffer cannot wedge.
enum ToolRunner {
    struct Result: Sendable {
        let status: Int32
        let output: String

        var succeeded: Bool { status == 0 }

        /// The tail, which is where a tool puts the actual error.
        var tail: String {
            let lines = output.split(separator: "\n").suffix(8)
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? String(localized: "no output") : text
        }
    }

    private static let maxOutputBytes = 1_048_576

    /// A nil `timeout` never kills: the tool may be waiting on a person rather than wedged.
    static func run(
        _ executable: URL, _ arguments: [String], timeout: TimeInterval? = 120
    ) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let collector = OutputCollector(maxBytes: maxOutputBytes)
        let session = ToolProcessSession(process: process, pipe: pipe, collector: collector)

        return try await withTaskCancellationHandler {
            try await session.run(timeout: timeout)
        } onCancel: {
            session.cancel()
        }
    }
}

private final class ToolProcessSession: @unchecked Sendable {
    private struct State {
        var starting = false
        var started = false
        var terminated = false
        var pipeEOF = false
        var cancelled = false
        var status: Int32 = 0
        var escalationScheduled = false
        var escalationWorkItem: DispatchWorkItem?
        var eofGraceWorkItem: DispatchWorkItem?
        var timeoutTask: Task<Void, Never>?
        var continuation: CheckedContinuation<ToolRunner.Result, any Error>?
    }

    private let process: Process
    private let pipe: Pipe
    private let collector: OutputCollector
    private let lock = NSLock()
    private var state = State()

    init(process: Process, pipe: Pipe, collector: OutputCollector) {
        self.process = process
        self.pipe = pipe
        self.collector = collector
    }

    func run(timeout: TimeInterval?) async throws -> ToolRunner.Result {
        try await withCheckedThrowingContinuation { continuation in
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    self?.markPipeEOF()
                } else {
                    self?.collector.absorb(data)
                }
            }
            process.terminationHandler = { [weak self] finished in
                self?.markTerminated(status: finished.terminationStatus)
            }

            lock.lock()
            if state.cancelled || Task.isCancelled {
                state.cancelled = true
                lock.unlock()
                clearHandlers()
                continuation.resume(throwing: CancellationError())
                return
            }
            state.starting = true
            state.continuation = continuation
            lock.unlock()

            do {
                try process.run()
            } catch {
                clearHandlers()
                lock.lock()
                state.starting = false
                let cont = takeContinuationLocked()
                lock.unlock()
                cont?.resume(throwing: error)
                return
            }

            lock.lock()
            state.starting = false
            state.started = true
            let shouldTerminate = (state.cancelled || Task.isCancelled) && !state.terminated
            if shouldTerminate {
                state.cancelled = true
            } else if !state.terminated, let timeout {
                state.timeoutTask = Task.detached { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    self?.markTimedOut()
                }
            }
            lock.unlock()

            if shouldTerminate { terminateWithEscalation() }
        }
    }

    func cancel() {
        lock.lock()
        state.cancelled = true
        state.timeoutTask?.cancel()
        state.timeoutTask = nil
        let shouldTerminate = state.started && !state.terminated
        let ready = !state.starting && !state.started
        let cont = ready ? takeContinuationLocked() : nil
        lock.unlock()

        if shouldTerminate { terminateWithEscalation() }
        if let cont {
            clearHandlers()
            cont.resume(throwing: CancellationError())
        }
    }

    private func markTimedOut() {
        lock.lock()
        let shouldTerminate = state.started && !state.terminated && !state.cancelled
        lock.unlock()
        if shouldTerminate { terminateWithEscalation() }
    }

    private func terminateWithEscalation() {
        lock.lock()
        guard state.started, !state.terminated, !state.escalationScheduled else {
            lock.unlock()
            return
        }
        state.escalationScheduled = true
        let pid = process.processIdentifier
        let work = DispatchWorkItem { [weak self] in
            self?.escalateKill(pid: pid)
        }
        state.escalationWorkItem = work
        lock.unlock()

        if process.isRunning { process.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + .milliseconds(300), execute: work)
    }

    private func escalateKill(pid: pid_t) {
        lock.lock()
        let shouldKill = !state.terminated && process.isRunning && pid > 0
        lock.unlock()
        if shouldKill { _ = kill(pid, SIGKILL) }
    }

    private func markTerminated(status: Int32) {
        lock.lock()
        state.terminated = true
        state.status = status
        state.timeoutTask?.cancel()
        state.timeoutTask = nil
        state.escalationWorkItem?.cancel()
        state.escalationWorkItem = nil
        let done = state.pipeEOF
        let cont = done ? takeContinuationLocked() : nil
        if !done && state.eofGraceWorkItem == nil && state.continuation != nil {
            let work = DispatchWorkItem { [weak self] in self?.finishOnEOFGrace() }
            state.eofGraceWorkItem = work
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + .milliseconds(150), execute: work)
        }
        let cancelled = state.cancelled
        lock.unlock()

        if let cont {
            clearHandlers()
            resume(cont, cancelled: cancelled, status: status)
        }
    }

    private func markPipeEOF() {
        lock.lock()
        state.pipeEOF = true
        guard state.terminated else {
            lock.unlock()
            return
        }
        state.eofGraceWorkItem?.cancel()
        state.eofGraceWorkItem = nil
        let cont = takeContinuationLocked()
        let cancelled = state.cancelled
        let status = state.status
        lock.unlock()

        if let cont {
            clearHandlers()
            resume(cont, cancelled: cancelled, status: status)
        }
    }

    private func finishOnEOFGrace() {
        lock.lock()
        state.eofGraceWorkItem = nil
        let cont = takeContinuationLocked()
        let cancelled = state.cancelled
        let status = state.status
        lock.unlock()

        if let cont {
            clearHandlers()
            try? pipe.fileHandleForReading.close()
            resume(cont, cancelled: cancelled, status: status)
        }
    }

    private func resume(
        _ continuation: CheckedContinuation<ToolRunner.Result, any Error>,
        cancelled: Bool,
        status: Int32
    ) {
        if cancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            continuation.resume(returning: ToolRunner.Result(status: status, output: collector.text))
        }
    }

    private func takeContinuationLocked() -> CheckedContinuation<ToolRunner.Result, any Error>? {
        let cont = state.continuation
        state.continuation = nil
        return cont
    }

    private func clearHandlers() {
        pipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
    }
}

/// Read from the pipe's queue and the caller, so the lock is load-bearing.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var buffer = Data()
    private var truncated = false

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        var slice = buffer
        var needsTrim = truncated
        if slice.count > maxBytes {
            slice = Data(slice.suffix(maxBytes))
            needsTrim = true
        }
        if needsTrim {
            while let first = slice.first, (first & 0xC0) == 0x80 {
                slice.removeFirst()
            }
        }
        // Latin-1 cannot fail, so other encodings still reach the user.
        return String(bytes: slice, encoding: .utf8)
            ?? String(bytes: slice, encoding: .isoLatin1) ?? ""
    }

    /// Buffers bytes with a bounded tail so oversized output cannot exhaust memory.
    func absorb(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        buffer.append(data)
        if buffer.count > maxBytes * 2 {
            buffer.removeFirst(buffer.count - maxBytes)
            truncated = true
        }
        lock.unlock()
    }
}
