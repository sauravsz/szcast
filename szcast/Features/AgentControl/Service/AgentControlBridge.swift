import Darwin
import Foundation
import os
#if canImport(SzcastAgentControlCore)
import SzcastAgentControlCore
#endif

/// Hardened owner-only `AF_UNIX` server bridging `szcast-cli` requests to an async handler.
public final class AgentControlBridge: Sendable {
    public typealias RequestHandler = @Sendable (AgentControlRequest) async -> AgentControlResponse

    public let channel: AgentControlChannel
    public let socketURL: URL
    public let auditLogURL: URL?
    public let maxConcurrentClients: Int
    public let readTimeoutSeconds: Int

    private let handler: RequestHandler
    private let acceptQueue = DispatchQueue(label: "com.sauravsz.szcast.agent-control.accept", qos: .utility)
    private let clientQueue = DispatchQueue(
        label: "com.sauravsz.szcast.agent-control.clients",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private struct MutableState: Sendable {
        var listenFD: Int32 = -1
        var running = false
        var activeClients = 0
        var auditLoggingEnabled = false
        var auditBuffer = AgentControlAuditRingBuffer()
    }

    private let state = OSAllocatedUnfairLock(initialState: MutableState())

    public init(
        channel: AgentControlChannel,
        socketURL: URL,
        auditLogURL: URL? = nil,
        auditLoggingEnabled: Bool = false,
        maxConcurrentClients: Int = AgentControlIPC.maxConcurrentClients,
        readTimeoutSeconds: Int = AgentControlIPC.defaultReadTimeoutSeconds,
        handler: @escaping RequestHandler
    ) {
        self.channel = channel
        self.socketURL = socketURL
        self.auditLogURL = auditLogURL
        self.maxConcurrentClients = max(1, maxConcurrentClients)
        self.readTimeoutSeconds = max(1, readTimeoutSeconds)
        self.handler = handler
        if auditLoggingEnabled {
            self.state.withLock { $0.auditLoggingEnabled = true }
        }
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        state.withLock { $0.running }
    }

    public func setAuditLoggingEnabled(_ enabled: Bool) {
        state.withLock { $0.auditLoggingEnabled = enabled }
    }

    public func recentAuditEntries(limit: Int = 20) -> [AgentControlAuditEntry] {
        state.withLock { $0.auditBuffer.recent(limit: limit) }
    }

    public func auditEntryCount() -> Int {
        state.withLock { $0.auditBuffer.count }
    }

    public func clearAuditEntries() {
        state.withLock { $0.auditBuffer.clear() }
    }

    /// Opens the owner-only `0700`/`0600` socket and begins accepting peer-verified clients.
    public func start() throws {
        let alreadyRunning = state.withLock { $0.running }
        if alreadyRunning { return }

        let listenFD = try AgentControlIPC.openListeningSocket(
            at: socketURL,
            backlog: Int32(maxConcurrentClients)
        )
        let started = state.withLock { current -> Bool in
            guard !current.running else { return false }
            current.listenFD = listenFD
            current.running = true
            return true
        }
        guard started else {
            Darwin.close(listenFD)
            return
        }

        acceptQueue.async { [weak self] in
            self?.runAcceptLoop(listenFD: listenFD)
        }
    }

    /// Stops accepting connections, closes the listening socket, and safely unlinks `ctl.sock`.
    public func stop() {
        let fdToClose: Int32 = state.withLock { current in
            guard current.running || current.listenFD >= 0 else { return -1 }
            current.running = false
            let fd = current.listenFD
            current.listenFD = -1
            return fd
        }
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
        _ = try? AgentControlIPC.removeSocketIfOwned(at: socketURL)
    }

    private func runAcceptLoop(listenFD: Int32) {
        while isRunning {
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let polled = Darwin.poll(&pfd, 1, 50)
            if polled <= 0 { continue }

            var addr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let clientFD = Darwin.accept(listenFD, &addr, &len)
            if clientFD < 0 {
                if !isRunning { break }
                continue
            }

            AgentControlIPC.disableSigpipe(fd: clientFD)
            AgentControlIPC.applySocketTimeout(fd: clientFD, seconds: readTimeoutSeconds)

            guard AgentControlIPC.isSameUser(fd: clientFD) else {
                Darwin.close(clientFD)
                continue
            }

            let admitted = state.withLock { current -> Bool in
                guard current.activeClients < maxConcurrentClients else { return false }
                current.activeClients += 1
                return true
            }
            guard admitted else {
                let err = AgentControlError(
                    code: .rateLimited,
                    message: "Too many concurrent Agent CLI requests (limit \(maxConcurrentClients)).",
                    suggestedFix: "Back off briefly and retry."
                )
                let resp = AgentControlResponse.failure(
                    id: UUID().uuidString,
                    channel: channel,
                    command: "cli",
                    error: err
                )
                writeResponse(resp, to: clientFD)
                Darwin.shutdown(clientFD, SHUT_WR)
                var discard = [UInt8](repeating: 0, count: 256)
                _ = Darwin.recv(clientFD, &discard, discard.count, MSG_DONTWAIT)
                Darwin.close(clientFD)
                continue
            }

            clientQueue.async { [weak self] in
                guard let self else {
                    Darwin.close(clientFD)
                    return
                }
                self.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer {
            Darwin.close(fd)
            state.withLock { current in
                current.activeClients = max(0, current.activeClients - 1)
            }
        }

        // Distinguish silent `isSocketAlive()` probes (immediate EOF before 4-byte header) from real requests.
        guard let header = AgentControlIPC.readExact(fd: fd, count: 4) else {
            return
        }
        let startTime = Date()
        let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard length > 0 else {
            let resp = AgentControlResponse.failure(
                id: UUID().uuidString,
                channel: channel,
                command: "cli",
                error: AgentControlError(
                    code: .invalidInput,
                    message: "Empty request frame.",
                    suggestedFix: "Send a valid length-prefixed JSON request via szcast-cli."
                )
            )
            recordAudit(command: "cli", response: resp, startTime: startTime, client: nil)
            writeResponse(resp, to: fd)
            return
        }
        guard length <= AgentControlIPC.maxRequestBytes else {
            let resp = AgentControlResponse.failure(
                id: UUID().uuidString,
                channel: channel,
                command: "cli",
                error: AgentControlError(
                    code: .rateLimited,
                    message: "Request frame is \(length) bytes (max \(AgentControlIPC.maxRequestBytes)).",
                    suggestedFix: "Reduce payload size below \(AgentControlIPC.maxRequestBytes) bytes."
                )
            )
            recordAudit(command: "cli", response: resp, startTime: startTime, client: nil)
            writeResponse(resp, to: fd)
            return
        }
        guard let body = AgentControlIPC.readExact(fd: fd, count: length) else {
            return
        }
        guard let request = try? JSONDecoder().decode(AgentControlRequest.self, from: body) else {
            let resp = AgentControlResponse.failure(
                id: UUID().uuidString,
                channel: channel,
                command: "cli",
                error: AgentControlError(
                    code: .invalidInput,
                    message: "Malformed JSON request.",
                    suggestedFix: "Invoke commands through szcast-cli or verify the wire schema."
                )
            )
            recordAudit(command: "cli", response: resp, startTime: startTime, client: nil)
            writeResponse(resp, to: fd)
            return
        }

        // Reject wire protocol mismatches before invoking any app handler.
        guard request.version == AgentControlProtocol.version else {
            let resp = AgentControlResponse.failure(
                id: request.id,
                channel: channel,
                command: request.command,
                dryRun: request.dryRun,
                error: AgentControlError(
                    code: .protocolMismatch,
                    message: "Wire version \(request.version) does not match app version \(AgentControlProtocol.version).",
                    suggestedFix: "Run 'szcast-cli doctor' and update ~/.local/bin/szcast-cli."
                )
            )
            recordAudit(command: request.command, response: resp, startTime: startTime, client: request.client)
            writeResponse(resp, to: fd)
            return
        }

        // Defense-in-depth hard deny check on server side even if caller bypassed the CLI.
        if AgentControlCatalog.isHardDenied(request.command) ||
            (request.command == "command.run" &&
                request.args["target"]?.stringValue.map(AgentControlCatalog.isHardDenied) == true) {
            let resp = AgentControlResponse.failure(
                id: request.id,
                channel: channel,
                command: request.command,
                dryRun: request.dryRun,
                error: AgentControlError(
                    code: .hardDenied,
                    message: "'\(request.command)' is permanently blocked by security policy.",
                    suggestedFix: "Use the szcast app UI directly."
                )
            )
            recordAudit(command: request.command, response: resp, startTime: startTime, client: request.client)
            writeResponse(resp, to: fd)
            return
        }

        let timeoutSeconds = clampedTimeoutSeconds(request.timeoutMs)
        let response = executeWithTimeout(request: request, timeoutSeconds: timeoutSeconds)
        recordAudit(command: request.command, response: response, startTime: startTime, client: request.client)
        writeResponse(response, to: fd)
    }

    private func clampedTimeoutSeconds(_ timeoutMs: Int?) -> Int {
        guard let timeoutMs else { return AgentControlIPC.defaultCommandTimeoutSeconds }
        let seconds = max(1, (timeoutMs + 999) / 1000)
        return min(seconds, AgentControlIPC.maxCommandTimeoutSeconds)
    }

    private func executeWithTimeout(request: AgentControlRequest, timeoutSeconds: Int) -> AgentControlResponse {
        let semaphore = DispatchSemaphore(value: 0)
        let resultBox = OSAllocatedUnfairLock<AgentControlResponse?>(initialState: nil)
        let task = Task { [handler] in
            let response = await handler(request)
            resultBox.withLock { current in
                if current == nil { current = response }
            }
            semaphore.signal()
        }

        let waitResult = semaphore.wait(timeout: .now() + .seconds(timeoutSeconds))
        if waitResult == .timedOut {
            task.cancel()
            return AgentControlResponse.failure(
                id: request.id,
                channel: channel,
                command: request.command,
                dryRun: request.dryRun,
                error: AgentControlError(
                    code: .timeout,
                    message: "Command '\(request.command)' timed out after \(timeoutSeconds)s.",
                    suggestedFix: "Retry with a larger --timeout or check app responsiveness."
                )
            )
        }
        return resultBox.withLock { $0 } ?? AgentControlResponse.failure(
            id: request.id,
            channel: channel,
            command: request.command,
            dryRun: request.dryRun,
            error: AgentControlError(
                code: .internalError,
                message: "Command handler completed without a response.",
                suggestedFix: "Retry or inspect szcast logs."
            )
        )
    }

    private func writeResponse(_ response: AgentControlResponse, to fd: Int32) {
        if let frame = try? AgentControlIPC.encodeFrame(response, limit: AgentControlIPC.maxResponseBytes) {
            _ = AgentControlIPC.writeAll(fd: fd, data: frame)
            return
        }
        let oversized = AgentControlResponse.failure(
            id: response.id,
            channel: channel,
            command: response.command,
            dryRun: response.dryRun,
            error: AgentControlError(
                code: .rateLimited,
                message: "Response exceeded \(AgentControlIPC.maxResponseBytes) bytes.",
                suggestedFix: "Lower --limit or project fewer keys with --fields."
            )
        )
        if let frame = try? AgentControlIPC.encodeFrame(oversized, limit: AgentControlIPC.maxResponseBytes) {
            _ = AgentControlIPC.writeAll(fd: fd, data: frame)
        }
    }

    private func recordAudit(
        command: String,
        response: AgentControlResponse,
        startTime: Date,
        client: String?
    ) {
        let durationMs = Int(Date().timeIntervalSince(startTime) * 1000)
        let entry = AgentControlAuditEntry(
            timestamp: startTime,
            command: command,
            ok: response.ok,
            errorCode: response.error?.code,
            exitCode: response.exitCode.rawValue,
            durationMs: durationMs,
            dryRun: response.dryRun,
            client: client
        )
        let writeFile: Bool = state.withLock { current in
            current.auditBuffer.append(entry)
            return current.auditLoggingEnabled
        }
        if writeFile, let auditLogURL {
            _ = AgentControlAuditLogWriter.append(entry, to: auditLogURL)
        }
    }
}
