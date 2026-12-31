import Foundation
import UniformTypeIdentifiers

struct InstalledCLIProvider: AIProvider {
    private let runner: InstalledCLITurnRunner

    @MainActor
    init(
        kind: InstalledAIKind, executable: URL?, model: String, effort: String?, workspace: URL,
        launch: InstalledAILaunch = InstalledAILaunch()
    ) {
        runner = InstalledCLITurnRunner(
            kind: kind, executable: executable, model: model, effort: effort,
            workspace: workspace, launch: launch)
    }

    func stream(_ request: AIRequest) -> AIProviderStream {
        runner.stream(request)
    }
}

@MainActor
private final class InstalledCLITurnRunner {
    private static let safetyInstructions = """
        You are generating text inside szcast. Do not invoke tools, read files, inspect the \
        environment, access external resources, or modify anything. Use only the conversation and \
        instructions in this request.
        """

    private static var maximumPartialLineBytes: Int {
        if let raw = ProcessInfo.processInfo.environment["TC_INSTALLED_MAX_LINE_BYTES"],
            let value = Int(raw), value > 0
        {
            return value
        }
        return 8 * 1_048_576
    }

    private final class TurnToken: Sendable {}

    private let kind: InstalledAIKind
    private let configuredExecutable: URL?
    private let model: String
    private let effort: String?
    private let workspace: URL
    private let launch: InstalledAILaunch

    private var token: TurnToken?
    private var process: Process?
    private var continuation: AIProviderStream.Continuation?
    private var outputBuffer = Data()
    private var errorBuffer = Data()
    private var turnSessionID: String?
    /// Every file is the turn's own and private: its prompt and its pictures.
    private var privateFiles: [URL] = []
    private var activeExecutable: URL?
    private var exitStatus: Int32?
    private var outputClosed = false
    private var input: FileHandle?
    /// Serial queue preserves line order without pinning cooperative pool threads on full pipes.
    private static let ioQueue = DispatchQueue(
        label: "com.sauravsz.szcast.installed-cli.io",
        qos: .userInitiated
    )
    nonisolated private static let cleanupQueue = DispatchQueue(
        label: "com.sauravsz.szcast.installed-cli.cleanup",
        qos: .utility,
        attributes: .concurrent
    )

    init(
        kind: InstalledAIKind, executable: URL?, model: String, effort: String?, workspace: URL,
        launch: InstalledAILaunch
    ) {
        self.kind = kind
        self.launch = launch
        configuredExecutable = executable
        self.model = model
        self.effort = effort
        self.workspace = workspace
    }

    nonisolated func stream(_ request: AIRequest) -> AIProviderStream {
        AIProviderStream { continuation in
            let token = TurnToken()
            let task = Task { [weak self] in
                await self?.start(request, continuation: continuation, token: token)
            }
            continuation.onTermination = { [weak self] _ in
                task.cancel()
                Task { @MainActor in self?.cancel(token) }
            }
        }
    }

    private func start(
        _ request: AIRequest, continuation: AIProviderStream.Continuation, token: TurnToken
    ) async {
        guard kind != .codex else {
            continuation.finish(
                throwing: AIProviderError.unavailable(
                    String(localized: "Codex requires its app-server adapter.")))
            return
        }
        guard
            request.messages.contains(where: {
                $0.role == .user
                    && (!$0.images.isEmpty
                        || !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            })
        else {
            continuation.finish(
                throwing: AIProviderError.unavailable(
                    String(localized: "There is no user message to send.")))
            return
        }
        let resolvedExecutable: URL?
        switch launch.command() {
        case .executable(let url):
            resolvedExecutable = url
        case .missing(let path):
            continuation.finish(
                throwing: AIProviderError.unavailable(
                    InstalledAILaunch.missingCommandMessage(path)))
            return
        case .automatic:
            if let configuredExecutable {
                resolvedExecutable = configuredExecutable
            } else {
                resolvedExecutable = await ExecutableLocator.locate(
                    kind.command, extraHomePaths: kind.extraExecutablePaths)
            }
        }
        guard let executable = resolvedExecutable else {
            continuation.finish(
                throwing: AIProviderError.unavailable(
                    String(localized: "Install \(kind.title) before using this model.")))
            return
        }
        if Task.isCancelled {
            continuation.finish(throwing: CancellationError())
            return
        }
        cancelActiveTurn()
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: workspace.path)
        } catch {
            continuation.finish(
                throwing: AIProviderError.unavailable(
                    String(localized: "szcast could not prepare its private AI workspace.")))
            return
        }

        let prompt = prompt(for: request)
        let images = request.messages.last { $0.role == .user }?.images ?? []
        var files: [URL] = []
        var grokPrompt: URL?
        if kind == .grok {
            let url = workspace.appending(path: "szcast-prompt-\(UUID().uuidString).txt")
            do {
                try await Self.writePrivateFile(Data(prompt.utf8), to: url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                Self.remove(files)
                continuation.finish(
                    throwing: AIProviderError.unavailable(
                        String(localized: "szcast could not write its private AI prompt.")))
                return
            }
            grokPrompt = url
            files.append(url)
        }
        var attachments: [URL] = []
        if kind == .openCode, !images.isEmpty {
            do {
                attachments = try await Self.writeAttachments(images, in: workspace)
            } catch is CancellationError {
                Self.remove(files)
                continuation.finish(throwing: CancellationError())
                return
            } catch {
                Self.remove(files)
                continuation.finish(
                    throwing: AIProviderError.unavailable(
                        String(localized: "szcast could not write its private image attachments.")))
                return
            }
            files += attachments
        }

        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executable
        process.currentDirectoryURL = workspace
        process.environment = environment(for: executable)
        process.standardInput = kind == .grok ? FileHandle.nullDevice : stdin
        process.arguments = arguments(promptFile: grokPrompt, attachments: attachments)
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                Task { @MainActor in self?.didCloseOutput(token: token) }
                return
            }
            Task { @MainActor in self?.consume(data, token: token) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in self?.consumeError(data, token: token) }
        }
        // Strong on purpose: the runner must outlive its provider to tear the turn down on exit.
        process.terminationHandler = { [self] process in
            let status = process.terminationStatus
            Task { @MainActor in self.didExit(status: status, token: token) }
        }
        if Task.isCancelled {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            Self.remove(files)
            continuation.finish(throwing: CancellationError())
            return
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            Self.remove(files)
            continuation.finish(
                throwing: AIProviderError.responseFailed(
                    String(localized: "\(kind.title) could not start: \(error.localizedDescription)")))
            return
        }
        privateFiles = files
        self.process = process
        activeExecutable = executable
        self.token = token
        exitStatus = nil
        outputClosed = false
        self.continuation = continuation
        guard kind != .grok else { return }
        input = stdin.fileHandleForWriting
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard kind == .claude else {
            write(Data(prompt.utf8), closing: true)
            return
        }
        guard let line = Self.claudeUserMessage(prompt, images: images) else {
            fail(String(localized: "szcast could not frame the request for \(kind.title)."))
            return
        }
        write(line, closing: true)
    }

    /// The single user message a Claude `stream-json` turn sends on stdin.
    private static func claudeUserMessage(_ text: String, images: [AIImage] = []) -> Data? {
        let pictures: [[String: Any]] = images.map { image in
            [
                "type": "image",
                "source": [
                    "type": "base64", "media_type": image.mimeType,
                    "data": image.data.base64EncodedString()
                ]
            ]
        }
        let content: Any = images.isEmpty ? text : pictures + [["type": "text", "text": text]]
        var line = try? JSONSerialization.data(
            withJSONObject: ["type": "user", "message": ["role": "user", "content": content]])
        line?.append(0x0A)
        return line
    }

    /// A pipe write past the buffer blocks until the child drains it, so never on the main actor.
    private func write(_ data: Data, closing: Bool) {
        guard let input else { return }
        if closing { self.input = nil }
        Self.ioQueue.async {
            try? input.write(contentsOf: data)
            if closing { try? input.close() }
        }
    }

    /// Created `0600`: `createFile` writes a `0644` temporary first and restricts it after.
    nonisolated private static func writePrivateFile(_ data: Data, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            cleanupQueue.async {
                let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
                guard descriptor >= 0 else {
                    continuation.resume(throwing: CocoaError(.fileWriteUnknown))
                    return
                }
                let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                do {
                    try file.write(contentsOf: data)
                    try file.close()
                    continuation.resume()
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// OpenCode reads an image's type from its file extension.
    nonisolated private static func writeAttachments(
        _ images: [AIImage], in workspace: URL
    ) async throws -> [URL] {
        var urls: [URL] = []
        do {
            for image in images {
                try Task.checkCancellation()
                let ext = UTType(mimeType: image.mimeType)?.preferredFilenameExtension ?? "png"
                let url = workspace.appending(path: "szcast-image-\(UUID().uuidString).\(ext)")
                urls.append(url)
                try await writePrivateFile(image.data, to: url)
            }
        } catch {
            remove(urls)
            throw error
        }
        return urls
    }

    nonisolated private static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    private func arguments(promptFile: URL?, attachments: [URL]) -> [String] {
        switch kind {
        case .claude:
            var result = [
                "-p",
                "--model", model,
                "--input-format", "stream-json",
                "--output-format", "stream-json",
                "--thinking-display", "summarized",
                "--verbose",
                "--include-partial-messages",
                "--no-session-persistence",
                "--disable-slash-commands",
                "--tools", "",
                "--no-chrome",
                "--system-prompt", Self.safetyInstructions,
                "--disallowedTools", "*",
                "--max-turns", "1"
            ] + InstalledAIManager.claudeWithoutMCPArguments
            if let effort { result += ["--effort", effort] }
            return result
        case .openCode:
            return [
                "run", "--standalone",
                "--format", "json",
                "--thinking",
                "--agent", InstalledAIKind.openCodeAgent,
                "--model", effort.map { model + "#" + $0 } ?? model,
                // A set title spares the turn a second model call to name its session.
                "--title", "szcast"
            ] + attachments.flatMap { ["--file", $0.path] }
        case .grok:
            var result = [
                "--prompt-file", promptFile?.path ?? "",
                "--output-format", "streaming-messages-json",
                "--include-partial-messages",
                "--model", model,
                "--max-turns", "1",
                "--no-subagents",
                "--disable-web-search",
                "--no-plan",
                "--permission-mode", "dontAsk",
                "--tools", "",
                "--deny", "*",
                "--disallowed-tools", "Agent",
                // strict refuses to start if /var/run/docker.sock is a symlink.
                "--sandbox", "workspace",
                "--verbatim",
                "--cwd", workspace.path,
                "--rules", Self.safetyInstructions
            ]
            if let effort { result += ["--effort", effort] }
            return result
        case .cursor:
            return [
                "-p",
                "--mode", "ask",
                "--trust",
                "--workspace", workspace.path,
                "--model", model,
                "--output-format", "stream-json",
                "--stream-partial-output"
            ]
        case .pi:
            var result = [
                "--print",
                "--mode", "json",
                "--no-session",
                "--no-tools",
                "--no-mcp",
                "--no-extensions",
                "--no-skills",
                "--no-prompt-templates",
                "--no-themes",
                "--no-context-files",
                "--model", model
            ]
            if let effort {
                let mapped = effort == AIConnection.ReasoningOptions.noEffort ? "off" : effort
                if ["off", "minimal", "low", "medium", "high", "xhigh", "max"].contains(mapped) {
                    result += ["--thinking", mapped]
                }
            }
            return result
        case .codex:
            return []
        }
    }

    /// OpenCode takes its directory from `PWD` ahead of the real working directory.
    private func environment(for executable: URL) -> [String: String] {
        ExecutableLocator.environment(
            running: executable, adding: ["PWD": workspace.path],
            inherited: launch.inherited(for: kind)
        ).merging(kind.managedEnvironment) { _, managed in managed }
    }

    private func prompt(for request: AIRequest) -> String {
        var sections = [Self.safetyInstructions]
        if let instructions = request.instructions?.trimmingCharacters(in: .whitespacesAndNewlines),
            !instructions.isEmpty
        {
            sections.append("Instructions:\n" + instructions)
        }
        for message in request.messages {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let role: String
            switch message.role {
            case .system: role = "System instructions"
            case .user: role = "User"
            case .assistant: role = "Assistant"
            case .tool: role = "Tool result"
            }
            sections.append(role + ":\n" + text)
        }
        return sections.joined(separator: "\n\n")
    }

    private func consume(_ data: Data, token: TurnToken) {
        guard self.token === token else { return }
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            if line.count > Self.maximumPartialLineBytes {
                fail(String(localized: "\(kind.title) returned an oversized response."))
                return
            }
            outputBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            apply(InstalledAIStreamDecoder.decode(Data(line), kind: kind), token: token)
        }
        if outputBuffer.count > Self.maximumPartialLineBytes {
            fail(String(localized: "\(kind.title) returned an oversized response."))
        }
    }

    private func apply(_ frame: InstalledAIStreamFrame, token: TurnToken) {
        if let sessionID = frame.sessionID { turnSessionID = sessionID }
        for event in frame.events { continuation?.yield(event) }
        if let error = frame.error {
            fail(error)
        } else if frame.completed {
            finish()
            write(Data(), closing: true)
        }
    }

    private func finish() {
        continuation?.yield(.finished)
        continuation?.finish()
        continuation = nil
    }

    private func consumeError(_ data: Data, token: TurnToken) {
        guard self.token === token else { return }
        errorBuffer.append(data)
        if errorBuffer.count > 16_384 { errorBuffer.removeFirst(errorBuffer.count - 16_384) }
    }

    private func didExit(status: Int32, token: TurnToken) {
        guard self.token === token else { return }
        exitStatus = status
        // Its last line can still be in the pipe, and that line may be the answer.
        guard !kind.finishesAtExit || outputClosed else { return }
        settle(status)
    }

    private func didCloseOutput(token: TurnToken) {
        guard self.token === token else { return }
        outputClosed = true
        if let exitStatus { settle(exitStatus) }
    }

    private func settle(_ status: Int32) {
        if status == 0, kind.finishesAtExit {
            finish()
        } else if continuation != nil {
            let detail = (String(bytes: errorBuffer, encoding: .utf8) ?? "")
                .replacingOccurrences(
                    of: "\u{001B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = String(localized: "\(kind.title) exited with status \(status).")
            fail(detail.isEmpty ? fallback : detail)
        }
        deleteTurnSession()
        cleanup()
    }

    private func fail(_ message: String) {
        continuation?.finish(throwing: AIProviderError.responseFailed(message))
        continuation = nil
        process?.terminate()
    }

    private func cancel(_ token: TurnToken) {
        guard self.token === token else { return }
        cancelActiveTurn()
    }

    private func cancelActiveTurn() {
        continuation?.finish(throwing: CancellationError())
        continuation = nil
        process?.terminate()
        outputBuffer.removeAll(keepingCapacity: false)
        errorBuffer.removeAll(keepingCapacity: false)
        removePrivateFiles()
    }

    private func removePrivateFiles() {
        Self.remove(privateFiles)
        privateFiles = []
    }

    private func deleteTurnSession() {
        guard let sessionID = turnSessionID else { return }
        turnSessionID = nil
        switch kind {
        case .openCode, .grok:
            guard let executable = activeExecutable else { return }
            let arguments =
                kind == .grok
                ? ["sessions", "delete", sessionID]
                : ["session", "delete", sessionID, "--standalone"]
            let workspace = workspace
            let environment = environment(for: executable)
            Self.cleanupQueue.async {
                Self.deleteCLISession(
                    arguments: arguments, executable: executable, workspace: workspace,
                    environment: environment)
            }
        case .cursor:
            let root = Self.cursorChatsRoot()
            Self.cleanupQueue.async { Self.deleteCursorChat(sessionID, root: root) }
        case .claude, .codex, .pi:
            break
        }
    }

    nonisolated private static func deleteCLISession(
        arguments: [String], executable: URL, workspace: URL, environment: [String: String]
    ) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workspace
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.runObservingExit().wait()
    }

    /// The CLI has no delete-chat; chats live under `~/.cursor/chats/<workspace>/<id>`.
    nonisolated private static func deleteCursorChat(_ sessionID: String, root: URL) {
        let fm = FileManager.default
        guard let workspaces = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        for workspace in workspaces {
            try? fm.removeItem(
                at: workspace.appending(path: sessionID, directoryHint: .isDirectory))
        }
    }

    private static func cursorChatsRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["TC_CURSOR_CHATS_ROOT"],
            !override.isEmpty
        {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(
            path: ".cursor/chats", directoryHint: .isDirectory)
    }

    private func cleanup() {
        process?.terminationHandler = nil
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (process?.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        token = nil
        continuation = nil
        outputBuffer.removeAll(keepingCapacity: false)
        errorBuffer.removeAll(keepingCapacity: false)
        turnSessionID = nil
        exitStatus = nil
        outputClosed = false
        removePrivateFiles()
        activeExecutable = nil
        write(Data(), closing: true)
    }
}
