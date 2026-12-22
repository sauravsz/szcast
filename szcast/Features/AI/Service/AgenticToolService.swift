import AppKit
import CoreGraphics
import Foundation
import Vision

/// Native macOS system tools callable by models in Agentic Mode.
final class AgenticToolService: Sendable {
    static let shared = AgenticToolService()

    private init() {}

    /// The list of native system tools available for agentic turns.
    var tools: [AITool] {
        [
            AITool(
                name: "read_active_window",
                description:
                    "Inspects the currently active macOS application and frontmost window, returning the "
                    + "application name, bundle identifier, window title, and visible/selected text if accessible.",
                parameters: JSONValue([
                    "type": "object",
                    "properties": [:] as [String: Any],
                ]),
                origin: "System",
                title: String(localized: "Active Window")
            ),
            AITool(
                name: "read_screen_ocr",
                description:
                    "Captures a screenshot of the main display and runs Apple Vision neural OCR to "
                    + "recognize and extract all text currently displayed on screen.",
                parameters: JSONValue([
                    "type": "object",
                    "properties": [:] as [String: Any],
                ]),
                origin: "System",
                title: String(localized: "Screen OCR")
            ),
            AITool(
                name: "read_clipboard",
                description: "Reads the current text or URL stored in the macOS system clipboard.",
                parameters: JSONValue([
                    "type": "object",
                    "properties": [:] as [String: Any],
                ]),
                origin: "System",
                title: String(localized: "Clipboard")
            ),
            AITool(
                name: "fetch_webpage",
                description: "Fetches a webpage via HTTP/HTTPS and converts its HTML contents into clean readable markdown/text.",
                parameters: JSONValue([
                    "type": "object",
                    "properties": [
                        "url": [
                            "type": "string",
                            "description": "The full HTTP or HTTPS URL to fetch",
                        ]
                    ],
                    "required": ["url"],
                ]),
                origin: "System",
                title: String(localized: "Webpage Reader")
            ),
            AITool(
                name: "search_chat_history",
                description: "Searches past chat sessions and messages stored locally in szcast for matching keywords or topics.",
                parameters: JSONValue([
                    "type": "object",
                    "properties": [
                        "query": [
                            "type": "string",
                            "description": "The search terms to query in chat history",
                        ]
                    ],
                    "required": ["query"],
                ]),
                origin: "System",
                title: String(localized: "Chat History")
            ),
            AITool(
                name: "search_files",
                description: "Searches local files on macOS by file name using the system Spotlight index.",
                parameters: JSONValue([
                    "type": "object",
                    "properties": [
                        "query": [
                            "type": "string",
                            "description": "The file name or pattern to search for",
                        ]
                    ],
                    "required": ["query"],
                ]),
                origin: "System",
                title: String(localized: "Search Files")
            ),
        ]
    }

    /// Checks if a tool call targets one of our native system tools.
    func isAgenticTool(_ name: String) -> Bool {
        tools.contains { $0.name == name }
    }

    /// Executes the tool call safely and returns an `AIToolResult`.
    func invoke(_ call: AIToolCall, historyStore: ChatHistoryStore?) async -> AIToolResult {
        switch call.name {
        case "read_active_window":
            return await readActiveWindow(callID: call.id)
        case "read_screen_ocr":
            return await readScreenOCR(callID: call.id)
        case "read_clipboard":
            return await readClipboard(callID: call.id)
        case "fetch_webpage":
            return await fetchWebpage(call: call)
        case "search_chat_history":
            return await searchChatHistory(call: call, historyStore: historyStore)
        case "search_files":
            return await searchFiles(call: call)
        default:
            return .failure(call.id, String(localized: "Unknown tool \(call.name)"))
        }
    }

    /// Supplies the last external frontmost app while szcast's Quick AI or AI Chat window holds focus.
    @MainActor var externalAppProvider: (@MainActor () -> NSRunningApplication?)?

    // MARK: - Tool Implementations

    @MainActor
    private func readActiveWindow(callID: String) async -> AIToolResult {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontApp: NSRunningApplication? = {
            if let current = NSWorkspace.shared.frontmostApplication,
               current.processIdentifier != ownPID, !current.isTerminated {
                return current
            }
            if let external = externalAppProvider?(), !external.isTerminated {
                return external
            }
            return NSWorkspace.shared.frontmostApplication
        }()
        guard let frontApp else {
            return .failure(callID, "No active application found.")
        }
        let appName = frontApp.localizedName ?? "Unknown App"
        let bundleID = frontApp.bundleIdentifier ?? "Unknown Bundle ID"
        let pid = frontApp.processIdentifier

        // Find active window title from CoreGraphics window list
        var windowTitle = "Unknown Window"
        let windowFlags: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        if let windowList = CGWindowListCopyWindowInfo(windowFlags, kCGNullWindowID) as? [[String: Any]] {
            for info in windowList {
                if let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid {
                    if let title = info[kCGWindowName as String] as? String, !title.isEmpty {
                        windowTitle = title
                        break
                    }
                }
            }
        }

        // Read selection via AccessibilityText (handles standard AX + web/range fallbacks) first.
        var visibleTextSnippet = ""
        if case .text(let selStr) = AccessibilityText.read(in: frontApp) {
            visibleTextSnippet = "\nSelected Text:\n\(selStr.prefix(4000))"
        } else {
            let appElement = AXUIElementCreateApplication(pid)
            var focusedElementValue: CFTypeRef?
            let focusedResult = AXUIElementCopyAttributeValue(
                appElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue)
            if focusedResult == .success,
               let focusedElement = focusedElementValue,
               CFGetTypeID(focusedElement) == AXUIElementGetTypeID() {
                let axElement = unsafeDowncast(focusedElement, to: AXUIElement.self)
                var textValue: CFTypeRef?
                if AXUIElementCopyAttributeValue(axElement, kAXValueAttribute as CFString, &textValue) == .success,
                   let fullStr = textValue as? String, !fullStr.isEmpty {
                    visibleTextSnippet = "\nFocused Element Text:\n\(fullStr.prefix(2000))"
                }
            }
        }

        let content = """
        Application: \(appName)
        Bundle ID: \(bundleID)
        Window Title: \(windowTitle)\(visibleTextSnippet)
        """
        return AIToolResult(callID: callID, content: content, isError: false)
    }

    private func readScreenOCR(callID: String) async -> AIToolResult {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast_ocr_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let outcome: ProcessOutcome
        do {
            outcome = try await Self.runBoundedProcess(
                executable: URL(fileURLWithPath: "/usr/sbin/screencapture"),
                arguments: ["-x", tempURL.path],
                timeout: 15,
                outLimit: 16_384,
                errLimit: 16_384
            )
        } catch {
            return .failure(callID, "Unable to capture screen display image.")
        }
        if outcome.cancelled {
            return .failure(callID, "Screen capture cancelled.")
        }
        if outcome.timedOut {
            return .failure(callID, "Screen capture timed out.")
        }

        guard outcome.status == 0,
              let image = NSImage(contentsOf: tempURL),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            return .failure(callID, "Unable to capture screen display image.")
        }

        do {
            guard !Task.isCancelled else { return .failure(callID, "Screen capture cancelled.") }
            guard let result = try await ScreenCaptureService.processImage(cgImage, mode: .textOCR) else {
                return AIToolResult(callID: callID, content: "No readable text detected on screen.", isError: false)
            }
            return AIToolResult(callID: callID, content: result.rawText, isError: false)
        } catch {
            return .failure(callID, "OCR processing error: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func readClipboard(callID: String) -> AIToolResult {
        if let string = NSPasteboard.general.string(forType: .string), !string.isEmpty {
            return AIToolResult(callID: callID, content: string, isError: false)
        }
        return AIToolResult(callID: callID, content: "Clipboard is empty or contains non-text content.", isError: false)
    }

    private func fetchWebpage(call: AIToolCall) async -> AIToolResult {
        guard let data = call.arguments.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlString = json["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return .failure(call.id, "Invalid URL argument.")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                (200...299).contains(httpResponse.statusCode)
            else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                return .failure(call.id, "HTTP request failed with status code \(code)")
            }
            guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                return .failure(call.id, "Unable to decode webpage response as text.")
            }
            let stripped = Self.cleanHTML(html)
            let capped = String(stripped.prefix(16_384))
            return AIToolResult(callID: call.id, content: capped, isError: false)
        } catch {
            return .failure(call.id, "Failed to fetch webpage: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func searchChatHistory(call: AIToolCall, historyStore: ChatHistoryStore?) -> AIToolResult {
        guard let historyStore else {
            return .failure(call.id, "Chat history store is unavailable.")
        }
        guard let data = call.arguments.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? String, !query.isEmpty
        else {
            return .failure(call.id, "Missing search query argument.")
        }

        let matches = historyStore.search(query)
        if matches.isEmpty {
            return AIToolResult(callID: call.id, content: "No past chat conversations found matching '\(query)'.", isError: false)
        }

        let formatted = matches.prefix(5).map { conv in
            """
            - Title: \(conv.title)
              Date: \(conv.updatedAt.formatted(date: .abbreviated, time: .shortened))
              Preview: \(conv.preview)
            """
        }.joined(separator: "\n\n")

        return AIToolResult(callID: call.id, content: formatted, isError: false)
    }

    private func searchFiles(call: AIToolCall) async -> AIToolResult {
        guard let data = call.arguments.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawQuery = json["query"] as? String
        else {
            return .failure(call.id, "Missing search query argument.")
        }
        let query = rawQuery
            .replacingOccurrences(of: #"[\r\n\0]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return .failure(call.id, "Missing search query argument.")
        }

        let arguments: [String]
        if query.hasPrefix("-") {
            let escaped = query
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            arguments = ["kMDItemFSName == '*\(escaped)*'cd"]
        } else {
            arguments = ["-name", query]
        }

        do {
            let outcome = try await Self.runBoundedProcess(
                executable: URL(fileURLWithPath: "/usr/bin/mdfind"),
                arguments: arguments,
                timeout: 15,
                outLimit: 65_536,
                errLimit: 16_384
            )
            if outcome.cancelled {
                return .failure(call.id, "File search cancelled.")
            }
            if outcome.timedOut {
                return .failure(call.id, "File search timed out.")
            }
            let output = Self.decodeBoundedUTF8(outcome.stdout)
            guard !output.isEmpty else {
                return AIToolResult(callID: call.id, content: "No files found.", isError: false)
            }

            let lines = output.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !AgentPathSafety.isForbiddenSensitivePath($0) }

            if lines.isEmpty {
                return AIToolResult(callID: call.id, content: "No files found matching '\(query)'.", isError: false)
            }

            let top = lines.prefix(15).joined(separator: "\n")
            return AIToolResult(callID: call.id, content: "Found files:\n\(top)", isError: false)
        } catch {
            return .failure(call.id, "File search failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Bounded Process Runner

    private struct ProcessOutcome: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
        let cancelled: Bool
    }

    private static func runBoundedProcess(
        executable: URL,
        arguments: [String],
        timeout: Int,
        outLimit: Int,
        errLimit: Int
    ) async throws -> ProcessOutcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let session = BoundedProcessSession(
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

    private final class BoundedProcessSession: @unchecked Sendable {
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

    private static func decodeBoundedUTF8(_ data: Data) -> String {
        if let text = String(bytes: data, encoding: .utf8) { return text }
        for drop in 1...min(3, data.count) {
            if let text = String(bytes: data.dropLast(drop), encoding: .utf8) {
                return text
            }
        }
        return String(bytes: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: - HTML Cleaner

    private static func cleanHTML(_ html: String) -> String {
        var text = html
        // Remove script and style tags and contents
        text = text.replacingOccurrences(of: "(?is)<script.*?</script>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?is)<style.*?</style>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?is)<!--.*?-->", with: "", options: .regularExpression)

        // Convert common block elements to newlines
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</?(p|div|tr|li|h[1-6])[^>]*>", with: "\n", options: .regularExpression)

        // Strip remaining HTML tags
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        // Decode common HTML entities
        let entities = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
            "&quot;": "\"", "&#39;": "'", "&apos;": "'",
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }

        // Collapse multiple blank lines
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
