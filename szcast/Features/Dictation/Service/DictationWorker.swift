import Darwin
import Foundation
import Synchronization

final class DictationWorker: Sendable {
    private struct LifecycleState: Sendable {
        var terminated = false
        var exited = false
        var ioActive = false
        var closeRequested = false
        var handlesClosed = false
    }

    let id = UUID()
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let exit: ProcessExit
    private let startTimestamp: (UInt64, UInt64)?
    private let state = Mutex(LifecycleState())
    private let queue = DispatchQueue(label: "com.sauravsz.szcast.dictation-worker", qos: .userInitiated)

    init(executable: URL = DictationWorker.executable, arguments: [String] = []) throws {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(.EIO)
        }
        self.exit = try process.runObservingExit()
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = output.fileHandleForReading
        self.startTimestamp = Self.processStartTimestamp(pid: process.processIdentifier)
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
    }

    private static func processStartTimestamp(pid: pid_t) -> (UInt64, UInt64)? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid)
        else { return nil }
        return (info.pbi_start_tvsec, info.pbi_start_tvusec)
    }

    static var executable: URL {
        Bundle.main.bundleURL.appending(
            path: "Contents/Helpers/\(executableName).app/Contents/MacOS/\(executableName)")
    }

    private static var executableName: String {
        #if DEBUG
            "szcast Dev Dictation"
        #else
            "szcast Dictation"
        #endif
    }

    func transcribeTimed(
        _ samples: [Float], request: DictationWire.Request,
        onReady: @escaping @MainActor @Sendable () -> Void
    ) async throws -> TimedTranscript {
        try Task.checkCancellation()
        let validCount = samples.count == request.sampleCount && (
            request.prewarmOnly
                ? samples.isEmpty
                : (1...DictationWire.maximumSamples).contains(samples.count)
        )
        guard validCount else {
            throw DictationWire.Failure.unavailable
        }
        // Cold CoreML/ANE specialization can exceed 60s on first load; only bound inference once `.ready` arrives.
        let prepareTimeoutSeconds = 240
        let inferenceTimeoutSeconds = 60 + samples.count / DictationWire.sampleRate * 2
        let prepareDeadline = Task.detached(priority: .utility) {
            do { try await Task.sleep(for: .seconds(prepareTimeoutSeconds)) } catch { return }
            self.terminate()
        }
        let inferenceDeadline = Mutex<Task<Void, Never>?>(nil)
        defer {
            prepareDeadline.cancel()
            inferenceDeadline.withLock { $0?.cancel() }
        }
        return try await withTaskCancellationHandler {
            let responses = AsyncThrowingStream<DictationWire.Response, Error>(
                bufferingPolicy: .bufferingOldest(2)
            ) { continuation in
                queue.async {
                    self.state.withLock { $0.ioActive = true }
                    defer {
                        let shouldClose = self.state.withLock { s -> Bool in
                            s.ioActive = false
                            if s.closeRequested && !s.handlesClosed {
                                s.handlesClosed = true
                                return true
                            }
                            return false
                        }
                        if shouldClose {
                            try? self.input.close()
                            try? self.output.close()
                        }
                    }
                    do {
                        try DictationWire.write(request, to: self.input)
                        guard
                            let ready = try DictationWire.read(
                                DictationWire.Response.self, from: self.output),
                            ready.id == request.id, ready.status == .ready
                        else {
                            throw DictationWire.Failure.unavailable
                        }
                        prepareDeadline.cancel()
                        inferenceDeadline.withLock { slot in
                            slot = Task.detached(priority: .utility) {
                                do { try await Task.sleep(for: .seconds(inferenceTimeoutSeconds)) } catch { return }
                                self.terminate()
                            }
                        }
                        continuation.yield(ready)
                        if !samples.isEmpty {
                            try samples.withUnsafeBytes { try self.input.write(contentsOf: $0) }
                        }
                        guard
                            let result = try DictationWire.read(
                                DictationWire.Response.self, from: self.output),
                            result.id == request.id, result.status == .result
                        else {
                            throw DictationWire.Failure.unavailable
                        }
                        continuation.yield(result)
                        continuation.finish()
                    } catch {
                        self.terminate()
                        continuation.finish(throwing: error)
                    }
                }
            }
            var finalResponse: DictationWire.Response?
            for try await response in responses {
                if response.status == .ready { await onReady() }
                if response.status == .result { finalResponse = response }
            }
            try Task.checkCancellation()
            guard let finalResponse else { throw DictationWire.Failure.unavailable }
            return TimedTranscript(
                text: finalResponse.text,
                words: finalResponse.words,
                segments: finalResponse.segments,
                timings: finalResponse.timings
            )
        } onCancel: {
            self.terminate()
        }
    }

    var isRunning: Bool {
        process.isRunning
    }

    func terminate() {
        let (shouldSignal, shouldCloseNow) = state.withLock { s -> (Bool, Bool) in
            let signal = !s.terminated && !s.exited
            s.terminated = true
            s.closeRequested = true
            var closeNow = false
            if !s.ioActive && !s.handlesClosed {
                s.handlesClosed = true
                closeNow = true
            }
            return (signal, closeNow)
        }
        if shouldSignal {
            let p = process
            let pid = p.processIdentifier
            let expectedStart = startTimestamp
            if p.isRunning {
                p.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
                    let alreadyExited = self.state.withLock { $0.exited }
                    guard !alreadyExited, p.isRunning, pid > 1 else { return }
                    if let expectedStart,
                       let currentStart = Self.processStartTimestamp(pid: pid),
                       currentStart != expectedStart
                    {
                        return
                    }
                    kill(pid, SIGKILL)
                }
            }
        }
        if shouldCloseNow {
            try? input.close()
            try? output.close()
        }
    }

    func stop() async {
        terminate()
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                self.exit.wait()
                self.state.withLock { $0.exited = true }
                continuation.resume()
            }
        }
    }
}
