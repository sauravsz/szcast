import Darwin
import Foundation
import Synchronization

/// A local server over its own stdin/stdout, one newline-delimited JSON-RPC message per line.
@MainActor
final class MCPStdioTransport: MCPTransport {
    private struct PendingRequest {
        let continuation: CheckedContinuation<JSONValue, Error>
        let timeout: Task<Void, Never>
    }

    /// Serializes pipe writes/closes and buffers stderr off `@MainActor`.
    private nonisolated final class StdioIO: @unchecked Sendable {
        private static let stderrLimit = 8_192

        private let writeQueue = DispatchQueue(
            label: "com.sauravsz.szcast.mcp.stdio.io", qos: .userInitiated)
        private let stderrCondition = NSCondition()
        private var writer: FileHandle?
        private var writerClosed = false
        private var stderrBuffer = Data()
        private var stderrEOF = false

        init(writer: FileHandle) {
            self.writer = writer
        }

        func write(_ data: Data, onFailure: @escaping @Sendable (Error) -> Void) {
            writeQueue.async {
                guard !self.writerClosed, let writer = self.writer else { return }
                do {
                    try writer.write(contentsOf: data)
                } catch {
                    onFailure(error)
                }
            }
        }

        func closeInput() {
            writeQueue.async {
                guard !self.writerClosed else { return }
                self.writerClosed = true
                try? self.writer?.close()
                self.writer = nil
            }
        }

        func appendStderr(_ data: Data) {
            guard !data.isEmpty else { return }
            stderrCondition.lock()
            stderrBuffer.append(data)
            if stderrBuffer.count > Self.stderrLimit {
                stderrBuffer.removeFirst(stderrBuffer.count - Self.stderrLimit)
            }
            stderrCondition.unlock()
        }

        func markStderrEOF() {
            stderrCondition.lock()
            stderrEOF = true
            stderrCondition.broadcast()
            stderrCondition.unlock()
        }

        func awaitStderrDetail(timeout: TimeInterval) -> String {
            let deadline = Date().addingTimeInterval(timeout)
            stderrCondition.lock()
            while !stderrEOF {
                if !stderrCondition.wait(until: deadline) { break }
            }
            let raw = String(bytes: stderrBuffer, encoding: .utf8)
                ?? String(bytes: stderrBuffer, encoding: .isoLatin1) ?? ""
            let detail = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            stderrBuffer.removeAll(keepingCapacity: false)
            stderrCondition.unlock()
            return detail
        }

        func clearStderr() {
            stderrCondition.lock()
            stderrEOF = true
            stderrBuffer.removeAll(keepingCapacity: false)
            stderrCondition.broadcast()
            stderrCondition.unlock()
        }
    }

    var onNotification: ((String, JSONValue) -> Void)?
    var onExit: ((String) -> Void)?

    private let command: String
    private let arguments: [String]
    private let environment: [String: String]
    private var process: Process?
    private var io: StdioIO?
    private var outputBuffer = Data()
    private var generation = UUID()
    private var nextID = 1
    private var pending: [Int: PendingRequest] = [:]

    /// An unterminated line this long means whatever is talking is not an MCP server.
    private static let outputLimit = 8 * 1_048_576

    init(command: String, arguments: [String], environment: [String: String]) {
        self.command = command
        self.arguments = arguments
        self.environment = environment
    }

    var isRunning: Bool { process?.isRunning == true }

    func connect() async throws {
        if isRunning { return }
        guard let executable = await ExecutableLocator.locate(command) else {
            throw MCPTransportError.launchFailed(
                String(localized: "`\(command)` was not found on this Mac."))
        }
        // A second caller may have started it during the lookup.
        if isRunning { return }
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.environment = ExecutableLocator.environment(running: executable, adding: environment)
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let expectedGeneration = UUID()
        generation = expectedGeneration
        let channel = StdioIO(writer: stdin.fileHandleForWriting)
        let stdoutHandle = stdout.fileHandleForReading
        let stderrHandle = stderr.fileHandleForReading

        stdoutHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in
                guard self?.generation == expectedGeneration else { return }
                self?.consumeOutput(data)
            }
        }
        stderrHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                channel.markStderrEOF()
            } else {
                channel.appendStderr(data)
            }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let detail = channel.awaitStderrDetail(timeout: 0.25)
                stdoutHandle.readabilityHandler = nil
                stderrHandle.readabilityHandler = nil
                Task { @MainActor in
                    self?.didExit(
                        status: status, detail: detail, expectedGeneration: expectedGeneration)
                }
            }
        }
        do {
            try process.run()
        } catch {
            stdoutHandle.readabilityHandler = nil
            stderrHandle.readabilityHandler = nil
            try? stdoutHandle.close()
            try? stderrHandle.close()
            channel.clearStderr()
            channel.closeInput()
            throw MCPTransportError.launchFailed(error.localizedDescription)
        }
        self.process = process
        // A server that dies mid-write must fail the write, not SIGPIPE szcast.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        io = channel
    }

    func request(_ method: String, _ params: [String: Any]?) async throws -> JSONValue {
        try Task.checkCancellation()
        guard isRunning else { throw MCPTransportError.notRunning }
        let id = nextID
        nextID += 1
        let timeout: Duration = method == "tools/call" ? .seconds(60) : .seconds(15)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let watchdog = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.finish(id, with: .failure(MCPTransportError.timedOut))
                }
                pending[id] = PendingRequest(continuation: continuation, timeout: watchdog)
                do {
                    try send(
                        MCPProtocol.request(
                            id: id, method: method, params: params, newlineTerminated: true),
                        requestID: id)
                } catch {
                    finish(id, with: .failure(error))
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finish(id, with: .failure(CancellationError())) }
        }
    }

    func notify(_ method: String, _ params: [String: Any]?) throws {
        try send(MCPProtocol.notification(method: method, params: params, newlineTerminated: true))
    }

    func close() {
        stop(error: MCPTransportError.notRunning)
    }

    /// Closing stdin is the clean exit; `SIGTERM` then `SIGKILL` backstop any wedged server.
    private func stop(error: Error) {
        guard let process else { return }
        let outHandle = (process.standardOutput as? Pipe)?.fileHandleForReading
        let errHandle = (process.standardError as? Pipe)?.fileHandleForReading
        let closed = Mutex(false)
        let closeOnce: @Sendable () -> Void = {
            if closed.withLock({ let was = $0; $0 = true; return !was }) {
                outHandle?.readabilityHandler = nil
                errHandle?.readabilityHandler = nil
                try? outHandle?.close()
                try? errHandle?.close()
            }
        }
        let exited = Mutex(!process.isRunning)
        process.terminationHandler = { _ in
            exited.withLock { $0 = true }
            closeOnce()
        }
        cleanup(error: error, keepTerminationHandler: true)
        if exited.withLock({ $0 }) {
            closeOnce()
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
            let stillRunning = exited.withLock { !$0 && process.isRunning }
            guard stillRunning else {
                closeOnce()
                return
            }
            _ = Darwin.kill(process.processIdentifier, SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                let needsKill = exited.withLock { !$0 && process.isRunning }
                if needsKill {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                }
                closeOnce()
            }
        }
    }

    private func send(_ data: Data, requestID: Int? = nil) throws {
        guard isRunning, let io else { throw MCPTransportError.notRunning }
        let expectedGeneration = generation
        io.write(data) { [weak self] error in
            guard let requestID else { return }
            Task { @MainActor [weak self] in
                guard self?.generation == expectedGeneration else { return }
                self?.finish(requestID, with: .failure(error))
            }
        }
    }

    private func consumeOutput(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            outputBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            handle(MCPProtocol.parse(Data(line)))
        }
        guard outputBuffer.count > Self.outputLimit else { return }
        let message = String(
            localized: "The server sent an unterminated oversized response and was disconnected.")
        onExit?(message)
        stop(error: MCPTransportError.requestFailed(message))
    }

    private func handle(_ message: MCPProtocol.Message) {
        switch message {
        case .response(let id, let result):
            finish(id, with: .success(result))
        case .failure(let id, let message):
            finish(id, with: .failure(MCPTransportError.requestFailed(message)))
        case .notification(let method, let params):
            onNotification?(method, params)
        case .request(let id, _):
            try? send(MCPProtocol.decline(id: id, newlineTerminated: true))
        case .invalid:
            break
        }
    }

    private func finish(_ id: Int, with result: Result<JSONValue, Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.continuation.resume(with: result)
    }

    private func didExit(status: Int32, detail: String, expectedGeneration: UUID) {
        guard generation == expectedGeneration else { return }
        let message =
            detail.isEmpty ? String(localized: "The server exited with status \(status).") : detail
        // Pending calls are failed before the owner hears, or closing would overwrite the reason.
        cleanup(error: MCPTransportError.requestFailed(message))
        onExit?(message)
    }

    private func cleanup(error: Error, keepTerminationHandler: Bool = false) {
        generation = UUID()
        if !keepTerminationHandler {
            process?.terminationHandler = nil
        }
        if let outHandle = (process?.standardOutput as? Pipe)?.fileHandleForReading {
            outHandle.readabilityHandler = nil
            if !keepTerminationHandler { try? outHandle.close() }
        }
        if let errHandle = (process?.standardError as? Pipe)?.fileHandleForReading {
            errHandle.readabilityHandler = nil
            if !keepTerminationHandler { try? errHandle.close() }
        }
        io?.clearStderr()
        io?.closeInput()
        io = nil
        process = nil
        outputBuffer.removeAll(keepingCapacity: false)
        let requests = pending
        pending.removeAll()
        for request in requests.values {
            request.timeout.cancel()
            request.continuation.resume(throwing: error)
        }
    }
}
