import Foundation
import Synchronization

@MainActor
final class CodexAppServerClient {
    enum ClientError: LocalizedError {
        case executableMissing
        case launchFailed(String)
        case processExited(String)
        case requestFailed(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .executableMissing:
                return String(localized: "Install the Codex CLI to use your Codex account.")
            case .launchFailed(let detail): return String(localized: "Codex could not start: \(detail)")
            case .processExited(let detail), .requestFailed(let detail): return detail
            case .timedOut: return String(localized: "Codex did not respond in time.")
            }
        }
    }

    private struct PendingRequest {
        let continuation: CheckedContinuation<[String: JSONValue], Error>
        let timeout: Task<Void, Never>
        var write: CodexInputWriter.Write?
    }

    var onNotification: ((String, [String: JSONValue]) -> Void)?
    var onExit: ((String) -> Void)?
    /// The reader's command path and variables, asked at each launch so an edit takes the next one.
    var launchSettings: () -> InstalledAILaunch = { InstalledAILaunch() }

    private let codexHome: URL?
    let workspace: URL
    private(set) var executable: URL?
    private var process: Process?
    private var processID: UUID?
    private var input: CodexInputWriter?
    private var outputBuffer = Data()
    private var stderrBuffer = Data()
    private var nextID = 1
    private var pending: [Int: PendingRequest] = [:]
    private var pendingLaunch: (id: UUID, task: Task<Void, Error>)?
    private var generation = 0

    init(codexHome: URL? = nil, workspace: URL) {
        self.codexHome = codexHome
        self.workspace = workspace
    }

    /// Process-scoped, never written to the reader's config; `plugins=false` drops plugin servers.
    nonisolated private static let configurationFlags = [
        "-c", "check_for_update_on_startup=false",
        "-c", "features.apps=false",
        "-c", "features.plugins=false",
        "-c", "features.remote_plugin=false",
        "-c", "features.plugin_sharing=false",
        "-c", "features.shell_tool=false",
        "-c", "features.unified_exec=false",
        "-c", "features.browser_use=false",
        "-c", "features.in_app_browser=false",
        "-c", "features.computer_use=false",
        "-c", "features.image_generation=false",
        "-c", "features.multi_agent=false",
        "-c", "features.hooks=false",
        "-c", "features.workspace_dependencies=false",
        "-c", "memories.use_memories=false"
    ]

    /// The reader's own servers, read under the app-server's flags; `nil` when that fails.
    nonisolated static func foreignServerNames(
        executable: URL, workspace: URL, codexHome: URL?,
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) async -> [String]? {
        var environment = ExecutableLocator.environment(running: executable, inherited: inherited)
        if let codexHome { environment["CODEX_HOME"] = codexHome.path }
        let result = await InstalledAIProbe.run(
            executable: executable, arguments: configurationFlags + ["mcp", "list", "--json"],
            workspace: workspace, environment: environment)
        guard result.status == 0 else { return nil }
        guard let entries = JSONValue(data: Data(result.output.utf8))?.arrayValue else { return nil }
        var names: [String] = []
        for entry in entries {
            guard let name = entry.objectValue?["name"]?.stringValue else { return nil }
            names.append(name)
        }
        return names
    }

    var isRunning: Bool { process?.isRunning == true }

    /// One launch at a time, handshake included.
    func start() async throws {
        let generation = self.generation
        if let pending = pendingLaunch {
            return try await pending.task.value
        }
        if isRunning { return }
        let id = UUID()
        let task = Task {
            defer { if pendingLaunch?.id == id { pendingLaunch = nil } }
            try await launch(since: generation)
        }
        pendingLaunch = (id, task)
        try await task.value
    }

    /// A status check joins whatever launch is pending or running.
    func startForCheck() async throws {
        let generation = self.generation
        while let pending = pendingLaunch {
            _ = await pending.task.result
            try checkStillWanted(since: generation)
        }
        if isRunning { return }
        try await start()
    }

    private func checkStillWanted(since generation: Int) throws {
        try Task.checkCancellation()
        try checkNotStopped(since: generation)
    }

    private func launch(since generation: Int) async throws {
        let settings = launchSettings()
        let executable: URL
        switch settings.command() {
        case .executable(let url):
            executable = url
        case .missing(let path):
            throw ClientError.launchFailed(InstalledAILaunch.missingCommandMessage(path))
        case .automatic:
            guard let found = await ExecutableLocator.locate("codex") else {
                throw ClientError.executableMissing
            }
            executable = found
        }
        self.executable = executable
        let inherited = settings.inherited(for: .codex)
        try checkNotStopped(since: generation)
        if isRunning {
            stop(error: ClientError.processExited(String(localized: "Codex stopped.")))
        }
        do {
            try FileManager.default.createDirectory(
                at: workspace, withIntermediateDirectories: true)
            if let codexHome {
                try FileManager.default.createDirectory(
                    at: codexHome, withIntermediateDirectories: true)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: codexHome.path)
            }
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: workspace.path)
        } catch {
            throw ClientError.launchFailed(
                String(localized: "Its private support folder could not be prepared."))
        }

        // Disable the user's own external Codex MCP servers so they cannot run inside szcast turns.
        guard
            let foreign = await Self.foreignServerNames(
                executable: executable, workspace: workspace, codexHome: codexHome,
                inherited: inherited)
        else {
            throw ClientError.launchFailed(
                String(
                    localized: """
                        szcast could not read which MCP servers your Codex configuration runs, so it \
                        could not keep them out of the chat. Run \u{201C}codex mcp list\u{201D} in \
                        Terminal to see why.
                        """))
        }
        try checkNotStopped(since: generation)
        if let name = foreign.first(where: { $0.contains(".") || $0.contains("=") }) {
            throw ClientError.launchFailed(
                String(
                    localized: """
                        Your Codex MCP server \u{201C}\(name)\u{201D} cannot be kept out of a szcast \
                        chat, because a dot or an equals sign in its name cannot be addressed. Rename it \
                        in your Codex configuration.
                        """))
        }
        let disableFlags = foreign.flatMap { ["-c", "mcp_servers.\($0).enabled=false"] }
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executable
        process.arguments = Self.configurationFlags + disableFlags + ["app-server"]
        process.currentDirectoryURL = workspace
        var environment = ExecutableLocator.environment(
            running: executable, adding: [:], inherited: inherited)
        // Tests can isolate app-server state; production deliberately inherits the user's Codex home.
        if let codexHome { environment["CODEX_HOME"] = codexHome.path }
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in self?.consumeOutput(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in self?.consumeStderr(data) }
        }
        let launchID = UUID()
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor in self?.didExit(launchID, status: status) }
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
            try? stdin.fileHandleForWriting.close()
            throw ClientError.launchFailed(error.localizedDescription)
        }
        self.process = process
        processID = launchID
        // A server that dies mid-write must fail the write, not SIGPIPE szcast.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        input = CodexInputWriter(stdin.fileHandleForWriting)

        // A failed handshake would otherwise leave `isRunning` true on an uninitialized server.
        do {
            _ = try await request(
                method: "initialize",
                params: [
                    "clientInfo": [
                        "name": "szcast",
                        "title": "szcast",
                        "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
                            ?? "0"
                    ],
                    "capabilities": ["experimentalApi": false]
                ])
            try send(CodexAppServerProtocol.notification(method: "initialized"))
        } catch {
            stop(error: ClientError.processExited(String(localized: "Codex stopped.")))
            throw error
        }
    }

    func request(
        method: String, params: [String: Any] = [:], timeout: Duration = .seconds(15)
    ) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        guard isRunning else {
            throw ClientError.processExited(String(localized: "Codex is not running."))
        }
        let id = nextID
        nextID += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.timeoutRequest(id)
                }
                pending[id] = PendingRequest(continuation: continuation, timeout: timeoutTask)
                let failed: @MainActor @Sendable (Error) -> Void = { [weak self] error in
                    self?.finishRequest(id, with: .failure(error))
                }
                do {
                    pending[id]?.write = try send(
                        CodexAppServerProtocol.request(id: id, method: method, params: params),
                        ifFailed: failed)
                } catch {
                    failed(error)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.finishRequest(id, with: .failure(CancellationError()))
            }
        }
    }

    func stop() {
        generation += 1
        stop(error: ClientError.processExited(String(localized: "Codex stopped.")))
    }

    /// A `stop` that landed while a launch was reading the list outranks the launch.
    private func checkNotStopped(since generation: Int) throws {
        guard generation == self.generation else {
            throw ClientError.processExited(String(localized: "Codex stopped."))
        }
    }

    /// Closing stdin is the clean exit — the server leaves on EOF — then `SIGTERM` and `SIGKILL`.
    private func stop(error: ClientError) {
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
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                let needsKill = exited.withLock { !$0 && process.isRunning }
                if needsKill {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                }
                closeOnce()
            }
        }
    }

    @discardableResult
    private func send(
        _ data: Data, ifFailed failed: (@MainActor @Sendable (Error) -> Void)? = nil
    ) throws -> CodexInputWriter.Write {
        guard let input else {
            throw ClientError.processExited(String(localized: "Codex is not running."))
        }
        return input.write(data) { error in
            guard let failed else { return }
            Task { @MainActor in failed(error) }
        }
    }

    private func consumeOutput(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            outputBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            handle(CodexAppServerProtocol.parse(Data(line)))
        }
        // An unterminated multi-megabyte line means whatever is talking is not the app server.
        guard outputBuffer.count > Self.outputLimit else { return }
        let message = String(
            localized: "Codex sent an unterminated oversized response and was disconnected.")
        onExit?(message)
        stop(error: ClientError.processExited(message))
    }

    private static let outputLimit = 8 * 1_048_576

    private func handle(_ message: CodexAppServerProtocol.Message) {
        switch message {
        case .response(let id, let result):
            finishRequest(id, with: .success(result))
        case .failure(let id, let message):
            finishRequest(id, with: .failure(ClientError.requestFailed(message)))
        case .notification(let method, let params):
            onNotification?(method, params)
        case .request(let id, let method, _):
            declineServerRequest(id: id, method: method)
        case .invalid:
            break
        }
    }

    private func declineServerRequest(id: CodexAppServerProtocol.RequestID, method: String) {
        let result: [String: Any]
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            result = ["decision": "cancel"]
        case "item/permissions/requestApproval":
            result = [
                "permissions": [
                    "fileSystem": ["entries": []],
                    "network": ["enabled": false]
                ]
            ]
        case "tool/requestUserInput":
            result = ["answers": [:]]
        case "mcpServer/elicitation/request":
            result = ["action": "decline"]
        default:
            _ = try? send(
                CodexAppServerProtocol.errorResponse(
                    id: id, message: "szcast does not expose Codex tools."))
            return
        }
        _ = try? send(CodexAppServerProtocol.response(id: id, result: result))
    }

    private func consumeStderr(_ data: Data) {
        stderrBuffer.append(data)
        if stderrBuffer.count > 8_192 { stderrBuffer.removeFirst(stderrBuffer.count - 8_192) }
    }

    private func timeoutRequest(_ id: Int) {
        finishRequest(id, with: .failure(ClientError.timedOut))
    }

    private func finishRequest(_ id: Int, with result: Result<[String: JSONValue], Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.write?.cancel()
        request.timeout.cancel()
        request.continuation.resume(with: result)
    }

    /// A process this client already replaced or stopped has nothing left to tear down.
    private func didExit(_ exited: UUID, status: Int32) {
        guard exited == processID else { return }
        let detail = (String(bytes: stderrBuffer, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let message = detail.isEmpty ? String(localized: "Codex exited with status \(status).") : detail
        onExit?(message)
        cleanup(error: ClientError.processExited(message))
    }

    private func cleanup(error: Error, keepTerminationHandler: Bool = false) {
        let requests = pending
        pending.removeAll()
        for request in requests.values {
            request.write?.cancel()
            request.timeout.cancel()
            request.continuation.resume(throwing: error)
        }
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
        input?.close()
        process = nil
        processID = nil
        input = nil
        outputBuffer.removeAll(keepingCapacity: false)
        stderrBuffer.removeAll(keepingCapacity: false)
    }
}

/// A server that stops reading must block this queue, never the main actor and its timeouts.
private final class CodexInputWriter: Sendable {
    final class Write: Sendable {
        private let data: Mutex<Data?>

        init(_ data: Data) {
            self.data = Mutex(data)
        }

        func take() -> Data? {
            data.withLock { value in
                defer { value = nil }
                return value
            }
        }

        func cancel() {
            data.withLock { $0 = nil }
        }
    }

    private let handle: FileHandle
    private let queue = DispatchQueue(label: "com.sauravsz.szcast.codex-input")

    init(_ handle: FileHandle) {
        self.handle = handle
    }

    func write(_ data: Data, failed: @escaping @Sendable (Error) -> Void) -> Write {
        let write = Write(data)
        queue.async { [handle] in
            guard let data = write.take() else { return }
            do {
                try handle.write(contentsOf: data)
            } catch {
                failed(error)
            }
        }
        return write
    }

    func close() {
        queue.async { [handle] in try? handle.close() }
    }
}
