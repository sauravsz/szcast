import Foundation

/// Runs a subprocess with bounded stdout/stderr capture, timeout, SIGKILL escalation, and EOF grace handling.
///
/// Mutable lifecycle state is synchronized by `lock`; `outBuffer` and `errBuffer` synchronize their own storage.
final class BashProcessSession: @unchecked Sendable {
    struct Outcome: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
        let cancelled: Bool
    }

    private struct State {
        var starting = false
        var started = false
        var terminated = false
        var outEOF = false
        var errEOF = false
        var cancelled = false
        var timedOut = false
        var status: Int32 = 0
        var escalationScheduled = false
        var escalationWorkItem: DispatchWorkItem?
        var eofGraceWorkItem: DispatchWorkItem?
        var timeoutTask: Task<Void, Never>?
        var continuation: CheckedContinuation<Outcome, any Error>?
    }

    private let process: Process
    private let outPipe: Pipe
    private let errPipe: Pipe
    private let outBuffer: BoundedPipeBuffer
    private let errBuffer: BoundedPipeBuffer
    private let lock = NSLock()
    private var state = State()

    init(process: Process, outPipe: Pipe, errPipe: Pipe, outLimit: Int, errLimit: Int) {
        self.process = process
        self.outPipe = outPipe
        self.errPipe = errPipe
        outBuffer = BoundedPipeBuffer(limit: outLimit)
        errBuffer = BoundedPipeBuffer(limit: errLimit)
    }

    static func run(
        executable: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        timeout: Int,
        outLimit: Int,
        errLimit: Int
    ) async throws -> Outcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
        }
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let session = BashProcessSession(
            process: process,
            outPipe: outPipe,
            errPipe: errPipe,
            outLimit: outLimit,
            errLimit: errLimit
        )
        return try await withTaskCancellationHandler {
            try await session.run(timeout: timeout)
        } onCancel: {
            session.cancel()
        }
    }

    /// Decodes capped UTF-8 output without failing if the byte limit split a trailing multibyte scalar.
    static func decodeBoundedUTF8(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if let text = String(bytes: data, encoding: .utf8) { return text }
        for drop in 1...min(3, data.count) {
            if let text = String(bytes: data.dropLast(drop), encoding: .utf8) {
                return text
            }
        }
        return String(bytes: data, encoding: .isoLatin1) ?? ""
    }

    func run(timeout: Int) async throws -> Outcome {
        try await withCheckedThrowingContinuation { continuation in
            outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    self?.markOutEOF()
                } else {
                    self?.outBuffer.append(data)
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    self?.markErrEOF()
                } else {
                    self?.errBuffer.append(data)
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
                continuation.resume(
                    returning: Outcome(
                        status: -1, stdout: Data(), stderr: Data(),
                        timedOut: false, cancelled: true))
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
            } else if !state.terminated {
                state.timeoutTask = Task.detached { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    self?.markTimedOut()
                }
            }
            lock.unlock()

            if shouldTerminate {
                terminateWithEscalation()
            }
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
            cont.resume(
                returning: Outcome(
                    status: -1, stdout: Data(), stderr: Data(),
                    timedOut: false, cancelled: true))
        }
    }

    private func markTimedOut() {
        lock.lock()
        guard state.started, !state.terminated, !state.cancelled else {
            lock.unlock()
            return
        }
        state.timedOut = true
        lock.unlock()
        terminateWithEscalation()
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
        let done = state.outEOF && state.errEOF
        let cont = done ? takeContinuationLocked() : nil
        if !done && state.eofGraceWorkItem == nil && state.continuation != nil {
            let work = DispatchWorkItem { [weak self] in self?.finishOnEOFGrace() }
            state.eofGraceWorkItem = work
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + .milliseconds(150), execute: work)
        }
        let outcome = snapshotOutcomeLocked()
        lock.unlock()
        if let cont {
            clearHandlers()
            cont.resume(returning: outcome)
        }
    }

    private func markOutEOF() {
        lock.lock()
        state.outEOF = true
        finishIfReadyLocked()
    }

    private func markErrEOF() {
        lock.lock()
        state.errEOF = true
        finishIfReadyLocked()
    }

    private func finishIfReadyLocked() {
        guard state.terminated, state.outEOF, state.errEOF else {
            lock.unlock()
            return
        }
        state.eofGraceWorkItem?.cancel()
        state.eofGraceWorkItem = nil
        let cont = takeContinuationLocked()
        let outcome = snapshotOutcomeLocked()
        lock.unlock()
        if let cont {
            clearHandlers()
            cont.resume(returning: outcome)
        }
    }

    private func finishOnEOFGrace() {
        lock.lock()
        state.eofGraceWorkItem = nil
        let cont = takeContinuationLocked()
        let outcome = snapshotOutcomeLocked()
        lock.unlock()
        if let cont {
            clearHandlers()
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            cont.resume(returning: outcome)
        }
    }

    private func takeContinuationLocked() -> CheckedContinuation<Outcome, any Error>? {
        let cont = state.continuation
        state.continuation = nil
        return cont
    }

    private func snapshotOutcomeLocked() -> Outcome {
        Outcome(
            status: state.status,
            stdout: outBuffer.contents,
            stderr: errBuffer.contents,
            timedOut: state.timedOut,
            cancelled: state.cancelled
        )
    }

    private func clearHandlers() {
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
    }
}

/// Thread-safe byte accumulator capped at `limit`; all reads and writes are guarded by `lock`.
private final class BoundedPipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()

    init(limit: Int) { self.limit = limit }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        if data.count < limit {
            data.append(contentsOf: chunk.prefix(limit - data.count))
        }
        lock.unlock()
    }

    var contents: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
