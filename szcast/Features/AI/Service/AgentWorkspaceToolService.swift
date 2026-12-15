import Foundation

enum AgentToolName: String, CaseIterable, Sendable {
    case read = "Read"
    case write = "Write"
    case edit = "Edit"
    case bash = "Bash"
    case listFiles = "ListFiles"
    case askUserQuestion = "AskUserQuestion"
    case spawnSubagent = "spawn_subagent"
    case webSearch = "web_search"
}

enum AgentToolCapability: String, Sendable {
    case readOutsideWorkspace
    case writeFiles
    case shellExecution
}

struct AgentExecutionContext: Sendable {
    let chatID: UUID
    let workDirectory: URL?
    let allowSubagents: Bool
    let allowQuestions: Bool
    let allowWebSearch: Bool
    let isReadOnly: Bool
    let confirmAction: @Sendable (
        _ capability: AgentToolCapability,
        _ title: String,
        _ detail: String
    ) async -> Bool
    let askQuestion: @Sendable (AgentQuestionPrompt) async -> String
    let runSubagent: @Sendable (
        _ mode: AgentSubagentMode,
        _ task: String,
        _ maxRounds: Int
    ) async -> String
    let runWebSearch: @Sendable (_ query: String) async -> String
}

/// Native Agent Mode tools (`Read`, `Write`, `Edit`, `Bash`, `AskUserQuestion`, `spawn_subagent`).
enum AgentWorkspaceToolService {
    static let origin = "Agent"
    private static let maxReadLines = 400
    private static let defaultReadLines = 200
    private static let maxShellSeconds = 60
    private static let maxOutputBytes = 24_576

    static func tools(for context: AgentExecutionContext) -> [AITool] {
        var list: [AITool] = [readTool, listFilesTool]
        if !context.isReadOnly {
            list.append(contentsOf: [writeTool, editTool, bashTool])
        }
        if context.allowQuestions {
            list.append(askQuestionTool)
        }
        if context.allowSubagents {
            list.append(subagentTool)
        }
        if context.allowWebSearch {
            list.append(webSearchTool)
        }
        return list
    }

    static func isAgentTool(_ name: String) -> Bool {
        AgentToolName(rawValue: name) != nil
    }

    static func invoke(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        switch AgentToolName(rawValue: call.name) {
        case .read:
            return await executeRead(call, context: context)
        case .listFiles:
            return await executeListFiles(call, context: context)
        case .write:
            guard !context.isReadOnly else { return .failure(call.id, "Write is disabled in explore mode.") }
            return await executeWrite(call, context: context)
        case .edit:
            guard !context.isReadOnly else { return .failure(call.id, "Edit is disabled in explore mode.") }
            return await executeEdit(call, context: context)
        case .bash:
            guard !context.isReadOnly else { return .failure(call.id, "Bash is disabled in explore mode.") }
            return await executeBash(call, context: context)
        case .askUserQuestion:
            guard context.allowQuestions else {
                return .failure(call.id, "AskUserQuestion is unavailable inside subagents.")
            }
            return await executeAskQuestion(call, context: context)
        case .spawnSubagent:
            guard context.allowSubagents else {
                return .failure(call.id, "Subagents cannot spawn nested subagents.")
            }
            return await executeSubagent(call, context: context)
        case .webSearch:
            guard context.allowWebSearch else {
                return .failure(call.id, "Agent web search is disabled for this chat.")
            }
            return await executeWebSearch(call, context: context)
        case nil:
            return .failure(call.id, "Unknown agent tool: \(call.name)")
        }
    }

    // MARK: - Tool Schemas

    private static var readTool: AITool {
        AITool(
            name: AgentToolName.read.rawValue,
            description: "Read a UTF-8 file inside the work folder with 1-based line numbers.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "file_path": .object([
                        "type": .string("string"),
                        "description": .string("Relative or absolute file path.")
                    ]),
                    "offset": .object([
                        "type": .string("integer"),
                        "description": .string("1-based starting line number (optional).")
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "description": .string("Maximum lines to read (default 200, max 400).")
                    ])
                ]),
                "required": .array([.string("file_path")])
            ]),
            origin: origin,
            title: "Read"
        )
    }

    private static var listFilesTool: AITool {
        AITool(
            name: AgentToolName.listFiles.rawValue,
            description: "List relative file paths inside the work folder.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "prefix": .object([
                        "type": .string("string"),
                        "description": .string("Optional relative path prefix filter.")
                    ])
                ]),
                "required": .array([])
            ]),
            origin: origin,
            title: "ListFiles"
        )
    }

    private static var writeTool: AITool {
        AITool(
            name: AgentToolName.write.rawValue,
            description: "Write or overwrite a file inside the work folder (asks user approval).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "file_path": .object([
                        "type": .string("string"),
                        "description": .string("Target path inside the work folder.")
                    ]),
                    "content": .object([
                        "type": .string("string"),
                        "description": .string("Complete UTF-8 file contents to write.")
                    ])
                ]),
                "required": .array([.string("file_path"), .string("content")])
            ]),
            origin: origin,
            title: "Write"
        )
    }

    private static var editTool: AITool {
        AITool(
            name: AgentToolName.edit.rawValue,
            description: "Replace exact string occurrences in a work folder file (asks user approval).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "file_path": .object(["type": .string("string"), "description": .string("Target file path.")]),
                    "old_string": .object(["type": .string("string"), "description": .string("Exact text to match.")]),
                    "new_string": .object(["type": .string("string"), "description": .string("Replacement text.")]),
                    "replace_all": .object(["type": .string("boolean"), "description": .string("Replace every match.")])
                ]),
                "required": .array([.string("file_path"), .string("old_string"), .string("new_string")])
            ]),
            origin: origin,
            title: "Edit"
        )
    }

    private static var bashTool: AITool {
        AITool(
            name: AgentToolName.bash.rawValue,
            description: "Execute a zsh shell command inside the work folder (always asks user approval).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "command": .object([
                        "type": .string("string"),
                        "description": .string("Shell command to execute.")
                    ]),
                    "timeout_seconds": .object([
                        "type": .string("integer"),
                        "description": .string("Optional timeout in seconds (1-60, default 30).")
                    ])
                ]),
                "required": .array([.string("command")])
            ]),
            origin: origin,
            title: "Bash"
        )
    }

    private static var askQuestionTool: AITool {
        AITool(
            name: AgentToolName.askUserQuestion.rawValue,
            description: "Ask the user an interactive multiple-choice or freeform clarification question.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "question": .object(["type": .string("string"), "description": .string("Prompt for the user.")]),
                    "options": .object([
                        "type": .string("array"),
                        "description": .string("Suggested answer labels."),
                        "items": .object(["type": .string("string")])
                    ]),
                    "allow_multiple": .object(["type": .string("boolean")]),
                    "allow_custom": .object(["type": .string("boolean")])
                ]),
                "required": .array([.string("question")])
            ]),
            origin: origin,
            title: "AskUserQuestion"
        )
    }

    private static var subagentTool: AITool {
        AITool(
            name: AgentToolName.spawnSubagent.rawValue,
            description: "Delegate a scoped subtask to an isolated subagent ('explore' read-only or 'general-purpose').",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "task": .object(["type": .string("string"), "description": .string("Self-contained subtask prompt.")]),
                    "mode": .object([
                        "type": .string("string"),
                        "enum": .array([.string("explore"), .string("general-purpose")])
                    ]),
                    "max_rounds": .object(["type": .string("integer")])
                ]),
                "required": .array([.string("task")])
            ]),
            origin: origin,
            title: "Subagent"
        )
    }

    private static var webSearchTool: AITool {
        AITool(
            name: AgentToolName.webSearch.rawValue,
            description: "Search the web when Agent Mode web search is enabled.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("Search query.")])
                ]),
                "required": .array([.string("query")])
            ]),
            origin: origin,
            title: "Web Search"
        )
    }

    // MARK: - Executors

    private static func executeRead(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let args = decodeArgs(call.arguments),
              let rawPath = args["file_path"] as? String
        else { return .failure(call.id, "Missing file_path.") }

        guard let target = AgentPathSafety.canonicalize(rawPath, relativeTo: context.workDirectory) else {
            return .failure(call.id, "Cannot resolve path without an active work folder.")
        }
        guard !AgentPathSafety.isForbiddenSensitivePath(target.path) else {
            return .failure(call.id, "Access to sensitive credential paths is blocked.")
        }

        if let workDir = context.workDirectory {
            if !AgentPathSafety.isWithin(target, directory: workDir)
                || hasDanglingSymlinkEscape(rawPath: rawPath, relativeTo: workDir)
            {
                let allowed = await context.confirmAction(
                    .readOutsideWorkspace,
                    String(localized: "Read file outside work folder?"),
                    target.path
                )
                guard allowed else { return .failure(call.id, "User declined reading outside the work folder.") }
            }
        } else {
            let allowed = await context.confirmAction(
                .readOutsideWorkspace,
                String(localized: "Read file from disk?"),
                target.path
            )
            guard allowed else { return .failure(call.id, "User declined reading \(target.lastPathComponent).") }
        }

        let maxReadBytes = 2 * 1024 * 1024
        if let attrs = try? FileManager.default.attributesOfItem(atPath: target.path),
           let size = (attrs[.size] as? NSNumber)?.intValue,
           size > maxReadBytes
        {
            return .failure(call.id, "File exceeds the 2 MB read safety limit (\(size) bytes).")
        }

        guard let data = try? Data(contentsOf: target),
              let text = String(data: data, encoding: .utf8)
        else { return .failure(call.id, "Unable to read UTF-8 file at \(target.path).") }

        let lines = text.components(separatedBy: .newlines)
        let offset = max(1, (args["offset"] as? Int) ?? 1)
        let requestedLimit = (args["limit"] as? Int) ?? defaultReadLines
        let limit = min(max(1, requestedLimit), maxReadLines)
        let startIndex = min(offset - 1, lines.count)
        let endIndex = min(startIndex + limit, lines.count)

        let numbered = (startIndex..<endIndex).map { idx in
            "\(idx + 1)\t\(lines[idx])"
        }.joined(separator: "\n")
        let header = endIndex < lines.count
            ? "[\(target.lastPathComponent): lines \(startIndex + 1)-\(endIndex) of \(lines.count)]\n"
            : "[\(target.lastPathComponent): \(lines.count) lines]\n"
        return AIToolResult(
            callID: call.id,
            content: AgentSkillLoader.capUTF8(header + numbered, limit: maxOutputBytes),
            isError: false
        )
    }

    private static func executeListFiles(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let workDir = context.workDirectory else {
            return .failure(call.id, "Select a work folder before listing workspace files.")
        }
        let args = decodeArgs(call.arguments)
        let prefix = (args?["prefix"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var files = WorkDirectoryFileIndex.listRelativeFiles(in: workDir)
        if !prefix.isEmpty {
            files = files.filter { $0.hasPrefix(prefix) || $0.localizedCaseInsensitiveContains(prefix) }
        }
        if files.isEmpty {
            return AIToolResult(callID: call.id, content: "No matching files found.", isError: false)
        }
        return AIToolResult(callID: call.id, content: files.prefix(250).joined(separator: "\n"), isError: false)
    }

    private static func executeWrite(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let args = decodeArgs(call.arguments),
              let rawPath = args["file_path"] as? String,
              let content = args["content"] as? String
        else { return .failure(call.id, "Missing file_path or content.") }

        guard let workDir = context.workDirectory else {
            return .failure(call.id, "Select a work folder before writing files.")
        }
        guard let target = AgentPathSafety.canonicalize(rawPath, relativeTo: workDir),
              AgentPathSafety.isWithin(target, directory: workDir),
              !AgentPathSafety.isForbiddenSensitivePath(target.path),
              !hasDanglingSymlinkEscape(rawPath: rawPath, relativeTo: workDir)
        else {
            return .failure(call.id, "Refused writing outside the work folder or into a protected path.")
        }

        let lines = content.components(separatedBy: .newlines).count
        let allowed = await context.confirmAction(
            .writeFiles,
            String(localized: "Write \(target.lastPathComponent)?"),
            "\(target.path)\n\(lines) line(s), \(content.utf8.count) byte(s)"
        )
        guard allowed else { return .failure(call.id, "User declined writing \(target.lastPathComponent).") }

        do {
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: target, options: .atomic)
            return AIToolResult(callID: call.id, content: "Wrote \(lines) line(s) to \(target.path).", isError: false)
        } catch {
            return .failure(call.id, "Write failed: \(error.localizedDescription)")
        }
    }

    private static func executeEdit(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let args = decodeArgs(call.arguments),
              let rawPath = args["file_path"] as? String,
              let oldString = args["old_string"] as? String,
              let newString = args["new_string"] as? String
        else { return .failure(call.id, "Missing file_path, old_string, or new_string.") }
        guard !oldString.isEmpty else { return .failure(call.id, "old_string cannot be empty.") }

        guard let workDir = context.workDirectory else {
            return .failure(call.id, "Select a work folder before editing files.")
        }
        guard let target = AgentPathSafety.canonicalize(rawPath, relativeTo: workDir),
              AgentPathSafety.isWithin(target, directory: workDir),
              !AgentPathSafety.isForbiddenSensitivePath(target.path),
              !hasDanglingSymlinkEscape(rawPath: rawPath, relativeTo: workDir)
        else {
            return .failure(call.id, "Refused editing outside the work folder or a protected path.")
        }
        guard let data = try? Data(contentsOf: target),
              let source = String(data: data, encoding: .utf8)
        else { return .failure(call.id, "File does not exist or is not valid UTF-8: \(target.path)") }

        let occurrences = countOccurrences(of: oldString, in: source)
        let replaceAll = (args["replace_all"] as? Bool) ?? false
        guard occurrences > 0 else {
            return .failure(call.id, "old_string was not found in \(target.lastPathComponent).")
        }
        if occurrences > 1, !replaceAll {
            return .failure(
                call.id,
                "old_string matched \(occurrences) locations; pass replace_all=true or a more specific block."
            )
        }

        let count = replaceAll ? occurrences : 1
        let summary =
            "\(target.path)\nReplace \(count) occurrence(s):\n- \(oldString.prefix(120))\n+ \(newString.prefix(120))"
        let allowed = await context.confirmAction(
            .writeFiles,
            String(localized: "Edit \(target.lastPathComponent)?"),
            summary
        )
        guard allowed else { return .failure(call.id, "User declined editing \(target.lastPathComponent).") }

        let updated: String
        if replaceAll {
            updated = source.replacingOccurrences(of: oldString, with: newString)
        } else if let range = source.range(of: oldString) {
            var copy = source
            copy.replaceSubrange(range, with: newString)
            updated = copy
        } else {
            updated = source
        }
        do {
            try Data(updated.utf8).write(to: target, options: .atomic)
            return AIToolResult(
                callID: call.id,
                content: "Edited \(target.lastPathComponent) (\(replaceAll ? occurrences : 1) replacement(s)).",
                isError: false
            )
        } catch {
            return .failure(call.id, "Edit failed: \(error.localizedDescription)")
        }
    }

    private static func executeBash(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let args = decodeArgs(call.arguments),
              let command = args["command"] as? String,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .failure(call.id, "Missing command.") }

        guard !AgentPathSafety.containsForbiddenSensitiveCommand(command) else {
            return .failure(call.id, "Shell commands targeting Keychain, KeeSZ vaults, or TOTP secrets are blocked.")
        }

        let cwd = context.workDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let allowed = await context.confirmAction(
            .shellExecution,
            String(localized: "Run shell command?"),
            "Folder: \(cwd.path)\n\n\(command)"
        )
        guard allowed else { return .failure(call.id, "User declined shell execution.") }

        let requestedTimeout = (args["timeout_seconds"] as? Int) ?? 30
        let timeout = min(max(1, requestedTimeout), maxShellSeconds)

        do {
            let outcome = try await runShellCommand(command, cwd: cwd, timeout: timeout)
            if outcome.cancelled {
                return .failure(call.id, "Shell command cancelled.")
            }
            let outText = decodeBoundedUTF8(outcome.stdout)
            let errText = decodeBoundedUTF8(outcome.stderr)
            var combined = "exit_code: \(outcome.status)"
            if outcome.timedOut { combined += " (timed out after \(timeout)s)" }
            if !outText.isEmpty { combined += "\nstdout:\n\(outText)" }
            if !errText.isEmpty { combined += "\nstderr:\n\(errText)" }
            let bounded = AgentSkillLoader.capUTF8(combined, limit: maxOutputBytes)
            return AIToolResult(
                callID: call.id,
                content: bounded,
                isError: outcome.timedOut || outcome.status != 0
            )
        } catch {
            return .failure(call.id, "Failed to start shell: \(error.localizedDescription)")
        }
    }

    private struct ProcessOutcome: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
        let cancelled: Bool
    }

    private static func runShellCommand(
        _ command: String, cwd: URL, timeout: Int
    ) async throws -> ProcessOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = cwd
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let session = BashProcessSession(
            process: process,
            outPipe: outPipe,
            errPipe: errPipe,
            outLimit: 65_536,
            errLimit: 32_768
        )
        return try await withTaskCancellationHandler {
            try await session.run(timeout: timeout)
        } onCancel: {
            session.cancel()
        }
    }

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

    private final class BashProcessSession: @unchecked Sendable {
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
            var continuation: CheckedContinuation<ProcessOutcome, any Error>?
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

        func run(timeout: Int) async throws -> ProcessOutcome {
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
                        returning: ProcessOutcome(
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
                    returning: ProcessOutcome(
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

        private func takeContinuationLocked() -> CheckedContinuation<ProcessOutcome, any Error>? {
            let cont = state.continuation
            state.continuation = nil
            return cont
        }

        private func snapshotOutcomeLocked() -> ProcessOutcome {
            ProcessOutcome(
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

    private static func executeAskQuestion(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let args = decodeArgs(call.arguments),
              let question = args["question"] as? String,
              !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .failure(call.id, "Missing question text.") }

        var options: [AgentQuestionPrompt.Option] = []
        if let strings = args["options"] as? [String] {
            options = strings.enumerated().map { idx, label in
                AgentQuestionPrompt.Option(id: "\(idx)", label: label, description: nil)
            }
        } else if let objects = args["options"] as? [[String: Any]] {
            options = objects.enumerated().compactMap { idx, dict in
                guard let label = dict["label"] as? String, !label.isEmpty else { return nil }
                return AgentQuestionPrompt.Option(
                    id: "\(idx)", label: label, description: dict["description"] as? String)
            }
        }

        let prompt = AgentQuestionPrompt(
            id: UUID(),
            chatID: context.chatID,
            question: question,
            options: options,
            allowMultiple: (args["allow_multiple"] as? Bool) ?? false,
            allowCustomText: (args["allow_custom"] as? Bool) ?? true
        )
        let answer = await context.askQuestion(prompt)
        return AIToolResult(callID: call.id, content: answer, isError: false)
    }

    private static func executeSubagent(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let args = decodeArgs(call.arguments),
              let task = args["task"] as? String,
              !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .failure(call.id, "Missing subagent task description.") }

        let mode = AgentSubagentMode(parsing: args["mode"] as? String)
        let maxRounds = min(max(1, (args["max_rounds"] as? Int) ?? 8), 12)
        let output = await context.runSubagent(mode, task, maxRounds)
        return AIToolResult(callID: call.id, content: output, isError: false)
    }

    private static func executeWebSearch(_ call: AIToolCall, context: AgentExecutionContext) async -> AIToolResult {
        guard let args = decodeArgs(call.arguments),
              let query = args["query"] as? String,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .failure(call.id, "Missing search query.") }

        let results = await context.runWebSearch(query)
        return AIToolResult(callID: call.id, content: results, isError: false)
    }

    // MARK: - Helpers

    private static func decodeArgs(_ raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    private static func decodeBoundedUTF8(_ data: Data) -> String {
        if let text = String(bytes: data, encoding: .utf8) { return text }
        for drop in 1...min(3, data.count) {
            if let text = String(bytes: data.dropLast(drop), encoding: .utf8) {
                return text
            }
        }
        return String(bytes: data, encoding: .isoLatin1) ?? ""
    }

    private static func hasDanglingSymlinkEscape(rawPath: String, relativeTo workDir: URL) -> Bool {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let baseRoot = workDir.standardizedFileURL.resolvingSymlinksInPath()
        let rawRoot = workDir.standardizedFileURL
        let rawURL = (expanded as NSString).isAbsolutePath
            ? URL(fileURLWithPath: expanded).standardizedFileURL
            : rawRoot.appendingPathComponent(expanded).standardizedFileURL
        let rawPathText = rawURL.path
        let relativePath: String
        if rawPathText.hasPrefix(baseRoot.path + "/") {
            relativePath = String(rawPathText.dropFirst(baseRoot.path.count + 1))
        } else if rawPathText.hasPrefix(rawRoot.path + "/") {
            relativePath = String(rawPathText.dropFirst(rawRoot.path.count + 1))
        } else {
            return false
        }
        var probe = baseRoot
        let fm = FileManager.default
        for component in relativePath.split(separator: "/") {
            probe.appendPathComponent(String(component))
            guard let linkDest = try? fm.destinationOfSymbolicLink(atPath: probe.path) else {
                continue
            }
            let resolvedDest = (linkDest as NSString).isAbsolutePath
                ? URL(fileURLWithPath: linkDest).standardizedFileURL
                : probe.deletingLastPathComponent().appendingPathComponent(linkDest)
                    .standardizedFileURL
            if !AgentPathSafety.isWithin(resolvedDest, directory: baseRoot)
                || AgentPathSafety.isForbiddenSensitivePath(resolvedDest.path)
            {
                return true
            }
        }
        return false
    }
}
