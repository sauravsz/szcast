import AppKit
import Carbon.HIToolbox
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

    /// Executes the tool call safely and returns an `AIToolResult`. Fails closed when `approval` is absent.
    func invoke(
        _ call: AIToolCall,
        historyStore: ChatHistoryStore?,
        approval: (@Sendable (AIToolCall) async -> Bool)? = nil
    ) async -> AIToolResult {
        guard isAgenticTool(call.name) else {
            return .failure(call.id, String(localized: "Unknown tool \(call.name)"))
        }
        guard let approval, await approval(call) else {
            return .failure(call.id, String(localized: "Tool execution denied."))
        }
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
    private func resolveTargetApp() -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let current = NSWorkspace.shared.frontmostApplication,
           current.processIdentifier != ownPID, !current.isTerminated {
            return current
        }
        if let external = externalAppProvider?(), !external.isTerminated {
            return external
        }
        return NSWorkspace.shared.frontmostApplication
    }

    @MainActor
    private func sensitiveContextReason(for app: NSRunningApplication?) -> String? {
        if IsSecureEventInputEnabled() {
            return "Blocked while Secure Input is active."
        }
        if let app, DictationVocabularyExtractor.isSensitiveApp(
            bundleID: app.bundleIdentifier, appName: app.localizedName
        ) {
            return "Blocked for sensitive application."
        }
        return nil
    }

    @MainActor
    private func readActiveWindow(callID: String) async -> AIToolResult {
        guard let frontApp = resolveTargetApp() else {
            return .failure(callID, "No active application found.")
        }
        if let reason = sensitiveContextReason(for: frontApp) {
            return .failure(callID, reason)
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
        if let reason = await MainActor.run(body: { sensitiveContextReason(for: resolveTargetApp()) }) {
            return .failure(callID, reason)
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast_ocr_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let outcome: BashProcessSession.Outcome
        do {
            outcome = try await BashProcessSession.run(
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
        if let reason = sensitiveContextReason(for: resolveTargetApp()) {
            return .failure(callID, reason)
        }
        let pasteboard = NSPasteboard.general
        let sensitiveTypes: Set<NSPasteboard.PasteboardType> = [
            NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
            NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        ]
        if let types = pasteboard.types, types.contains(where: sensitiveTypes.contains) {
            return .failure(callID, "Blocked concealed or transient clipboard content.")
        }
        if let string = pasteboard.string(forType: .string), !string.isEmpty {
            return AIToolResult(callID: callID, content: string, isError: false)
        }
        return AIToolResult(callID: callID, content: "Clipboard is empty or contains non-text content.", isError: false)
    }

    private func fetchWebpage(call: AIToolCall) async -> AIToolResult {
        guard let data = call.arguments.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlString = json["url"] as? String,
              let url = URL(string: urlString),
              EphemeralHTTP.isPublicHTTPURL(url)
        else {
            return .failure(call.id, "Invalid or blocked URL argument.")
        }

        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent")

        do {
            let (data, _) = try await EphemeralHTTP.fetchBoundedData(
                for: request, maxBytes: 2_000_000, timeout: 15)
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

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ranked: [ChatConversation]
        if trimmed.isEmpty {
            ranked = matches
        } else {
            let titleHits = matches.filter {
                $0.displayTitle.localizedCaseInsensitiveContains(trimmed)
                    || $0.preview.localizedCaseInsensitiveContains(trimmed)
            }
            let titleIDs = Set(titleHits.map(\.id))
            ranked = titleHits + matches.filter { !titleIDs.contains($0.id) }
        }

        let formatted = ranked.prefix(5).map { conv in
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
            let outcome = try await BashProcessSession.run(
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
            let output = BashProcessSession.decodeBoundedUTF8(outcome.stdout)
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
