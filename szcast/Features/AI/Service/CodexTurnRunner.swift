import Foundation

@MainActor
final class CodexTurnRunner {
    private static let safetyInstructions = """
        You are providing text generation inside szcast. Never execute commands, read local files, \
        inspect the environment, or modify files.
        """
    private static let webSearchInstructions = """
        You may use web search when the answer depends on current or external information. For a \
        follow-up, use the sources already in this conversation and search again when more detail \
        or verification is needed. Find the source yourself rather than asking the user for a link \
        you can search for. Cite a source as a markdown link whose text is the publication's name, \
        never "Read more" or a URL.
        """
    private static let noWebSearchInstructions = "Do not use web search."

    var connect: (@MainActor () async throws -> [ChatGPTSubscription.Model])?
    var onTurnEnded: (@MainActor () -> Void)?

    private struct Conversation {
        let id: UUID
        let threadID: String
        let model: String
        let instructions: String
        let webSearch: Bool
        var messages: [AIMessage]
    }

    private final class Turn {
        let continuation: AIProviderStream.Continuation
        var threadID: String?
        var turnID: String?
        let conversationID: UUID?
        var conversation: Conversation?
        var reply = ""
        var summaryPart: String?

        init(continuation: AIProviderStream.Continuation, conversationID: UUID?) {
            self.continuation = continuation
            self.conversationID = conversationID
        }
    }

    private final class TurnToken: Sendable {}

    private let client: CodexAppServerClient
    private var turns: [ObjectIdentifier: Turn] = [:]
    private var conversations: [UUID: Conversation] = [:]
    private var pendingInterruptThreadIDs: Set<String> = []

    init(client: CodexAppServerClient) {
        self.client = client
    }

    var isActive: Bool { !turns.isEmpty }

    nonisolated func stream(
        _ request: AIRequest, model: String, effort: String?
    ) -> AIProviderStream {
        AIProviderStream { continuation in
            let token = TurnToken()
            let task = Task { [weak self] in
                await self?.startTurn(
                    request, model: model, effort: effort, continuation: continuation, token: token)
            }
            continuation.onTermination = { [weak self] _ in
                task.cancel()
                Task { @MainActor in self?.endTurn(token) }
            }
        }
    }

    private func endTurn(_ token: TurnToken) {
        guard let turn = turns[ObjectIdentifier(token)] else { return }
        interrupt(turn, key: ObjectIdentifier(token))
    }

    func reset() {
        conversations.removeAll()
        for (key, turn) in turns { interrupt(turn, key: key) }
    }

    func discardConversation(id: UUID) {
        conversations[id] = nil
        for turn in turns.values where turn.conversationID == id { turn.conversation = nil }
    }

    func handle(method: String, params: [String: JSONValue]) {
        guard let thread = params["threadId"]?.stringValue else { return }
        if pendingInterruptThreadIDs.contains(thread) {
            handleArmed(method: method, params: params, threadID: thread)
            return
        }
        guard let entry = turns.first(where: { $0.value.threadID == thread }) else { return }
        let key = entry.key
        let turn = entry.value
        let continuation = turn.continuation
        switch method {
        case "item/agentMessage/delta":
            guard let delta = params["delta"]?.stringValue, !delta.isEmpty else { return }
            if turn.conversation != nil { turn.reply += delta }
            continuation.yield(.text(delta))
        // The summary, not raw reasoning: the raw stream is off by default and would repeat it.
        case "item/reasoning/summaryTextDelta":
            guard let delta = params["delta"]?.stringValue, !delta.isEmpty else { return }
            let part = "\(params["itemId"]?.stringValue ?? ""):\(params["summaryIndex"]?.intValue ?? 0)"
            if let previous = turn.summaryPart, previous != part { continuation.yield(.reasoning("\n\n")) }
            turn.summaryPart = part
            continuation.yield(.reasoning(delta))
        case "item/started":
            guard let item = params["item"]?.objectValue else { return }
            switch item["type"]?.stringValue {
            case "webSearch": continuation.yield(.searching(item["query"]?.stringValue))
            case "reasoning": continuation.yield(.thinking)
            default: break
            }
        case "item/completed":
            guard let item = params["item"]?.objectValue else { return }
            switch item["type"]?.stringValue {
            case "webSearch": continuation.yield(.searched(item["query"]?.stringValue))
            default: break
            }
        case "turn/started":
            // Captured eagerly so Stop can interrupt even when the turn/start response never lands.
            if let id = params["turn"]?.objectValue?["id"]?.stringValue { turn.turnID = id }
        case "turn/completed":
            guard let completed = params["turn"]?.objectValue else { return }
            switch completed["status"]?.stringValue {
            case "completed":
                if var conversation = turn.conversation {
                    conversation.messages.append(AIMessage(role: .assistant, text: turn.reply))
                    conversations[conversation.id] = conversation
                }
                continuation.yield(.finished)
                continuation.finish()
            case "failed":
                continuation.finish(
                    throwing: AIProviderError.responseFailed(
                        completed["error"]?.objectValue?["message"]?.stringValue
                            ?? String(localized: "Codex could not finish the response.")))
            default:
                continuation.finish(
                    throwing: AIProviderError.responseFailed(
                        String(localized: "The response was interrupted.")))
            }
            clear(key)
        case "error":
            guard params["willRetry"]?.boolValue != true else { return }
            continuation.finish(
                throwing: AIProviderError.responseFailed(
                    params["error"]?.objectValue?["message"]?.stringValue
                        ?? String(localized: "Codex returned an error.")))
            clear(key)
        default:
            break
        }
    }

    /// A thread Stop already dropped, watched only for the turn ID that Stop lacked.
    private func handleArmed(
        method: String, params: [String: JSONValue], threadID: String
    ) {
        switch method {
        case "turn/started":
            guard let id = params["turn"]?.objectValue?["id"]?.stringValue else { return }
            interruptOnce(threadID: threadID, turnID: id)
        case "turn/completed", "error":
            pendingInterruptThreadIDs.remove(threadID)
        default:
            break
        }
    }

    private func startTurn(
        _ request: AIRequest,
        model: String,
        effort: String?,
        continuation: AIProviderStream.Continuation,
        token: TurnToken
    ) async {
        guard
            let promptIndex = request.messages.lastIndex(where: {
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
        let key = ObjectIdentifier(token)
        var tookOwnership = false
        do {
            let models = try await connect?() ?? []
            try Task.checkCancellation()
            guard !model.isEmpty else {
                throw AIProviderError.unavailable(
                    String(localized: "No Codex model is available for this account."))
            }
            if let id = request.conversationID,
                turns.values.contains(where: { $0.conversationID == id })
            {
                throw AIProviderError.unavailable(
                    String(localized: "A reply is already running for this chat."))
            }
            let turn = Turn(continuation: continuation, conversationID: request.conversationID)
            turns[key] = turn
            tookOwnership = true

            guard models.isEmpty || models.contains(where: { $0.id == model }) else {
                throw AIProviderError.unavailable(
                    "\(model) is no longer available. Choose another model in Settings.")
            }

            try await prepareThread(
                for: request, promptIndex: promptIndex, model: model, turn: turn, key: key)
            guard turns[key] === turn, !Task.isCancelled, let threadID = turn.threadID else { return }
            var turnParameters: [String: Any] = [
                "threadId": threadID,
                "model": model,
                "approvalPolicy": "never",
                "sandboxPolicy": ["type": "readOnly", "networkAccess": false],
                "input": turnInput(for: request.messages[promptIndex])
            ]
            if let effort { turnParameters["effort"] = effort }
            let turnTask = Task { [client] in
                try await client.request(
                    method: "turn/start", params: turnParameters)
            }
            let turnID = try await turnTask.value["turn"]?.objectValue?["id"]?.stringValue
            guard turns[key] === turn, !Task.isCancelled else {
                if turns[key] === turn { interrupt(turn, key: key) }
                if let turnID { interruptOnce(threadID: threadID, turnID: turnID) }
                return
            }
            if let turnID { turn.turnID = turnID }
        } catch is CancellationError {
            if tookOwnership {
                endTurn(token)
            } else if turns.isEmpty {
                // A pre-ownership Stop still skipped `endTurn`, so the idle timer must re-arm here.
                onTurnEnded?()
            }
        } catch {
            continuation.finish(throwing: ChatGPTSubscriptionManager.userFacing(error))
            if let turn = turns[key] {
                interrupt(turn, key: key)
            } else if !tookOwnership, turns.isEmpty {
                onTurnEnded?()
            }
        }
    }

    private func prepareThread(
        for request: AIRequest, promptIndex: Int, model: String, turn: Turn, key: ObjectIdentifier
    ) async throws {
        let instructions = developerInstructions(for: request)
        let history = request.messages[..<promptIndex].filter { $0.role != .system }.map {
            AIMessage(role: $0.role, text: $0.text)
        }
        let previous = request.conversationID.flatMap { conversations.removeValue(forKey: $0) }
        if let previous, previous.model == model, previous.instructions == instructions,
            previous.webSearch == request.webSearch, previous.messages == history
        {
            turn.threadID = previous.threadID
            turn.conversation = previous
        } else {
            let threadResponse = try await client.request(
                method: "thread/start",
                params: [
                    "model": model,
                    "cwd": client.workspace.path,
                    "approvalPolicy": "never",
                    "sandbox": "read-only",
                    "ephemeral": true,
                    "config": ["web_search": request.webSearch ? "live" : "disabled"],
                    "developerInstructions": instructions
                ])
            guard let threadID = threadResponse["thread"]?.objectValue?["id"]?.stringValue else {
                throw CodexAppServerClient.ClientError.requestFailed(
                    String(localized: "Codex returned no generation thread."))
            }
            guard turns[key] === turn, !Task.isCancelled else { return }
            turn.threadID = threadID

            let items = historyItems(from: request.messages[..<promptIndex])
            if !items.isEmpty {
                _ = try await client.request(
                    method: "thread/inject_items",
                    params: ["threadId": threadID, "items": items])
            }
            if let id = request.conversationID {
                turn.conversation = Conversation(
                    id: id, threadID: threadID, model: model, instructions: instructions,
                    webSearch: request.webSearch, messages: history)
            }
        }
        guard turns[key] === turn, !Task.isCancelled else { return }
        if request.messages.contains(where: { !$0.images.isEmpty || !$0.documents.isEmpty }) {
            turn.conversation = nil
        }
        turn.conversation?.messages.append(
            AIMessage(role: .user, text: request.messages[promptIndex].text))
    }

    private func developerInstructions(for request: AIRequest) -> String {
        let requestInstructions =
            ([request.instructions]
            + request.messages.compactMap {
                $0.role == .system ? $0.text : nil
            }).compactMap { value -> String? in
                guard let value else { return nil }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        let tools = request.webSearch
            ? "The only tools you may use are web search."
            : "Never invoke tools or access external resources. Use only the request content supplied by szcast."
        let search = request.webSearch ? Self.webSearchInstructions : Self.noWebSearchInstructions
        return ([Self.safetyInstructions, tools, search] + requestInstructions).joined(separator: "\n\n")
    }

    private func turnInput(for message: AIMessage) -> [[String: Any]] {
        var input: [[String: Any]] = []
        if !message.text.isEmpty { input.append(["type": "text", "text": message.text]) }
        input += message.images.map { ["type": "image", "url": $0.dataURL] }
        return input
    }

    private func historyItems(from messages: ArraySlice<AIMessage>) -> [[String: Any]] {
        messages.compactMap { message in
            guard message.role != .system,
                !message.images.isEmpty
                    || !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            let role = message.role == .user ? "user" : "assistant"
            let contentType = message.role == .user ? "input_text" : "output_text"
            var content: [[String: Any]] = []
            if !message.text.isEmpty { content.append(["type": contentType, "text": message.text]) }
            content += message.images.map { ["type": "input_image", "image_url": $0.dataURL] }
            return ["type": "message", "role": role, "content": content]
        }
    }

    private func interrupt(_ turn: Turn, key: ObjectIdentifier) {
        clear(key)
        guard let threadID = turn.threadID else { return }
        guard let turnID = turn.turnID else {
            // Stop beat the ID: arm the thread rather than lose the turn the server still runs.
            pendingInterruptThreadIDs.insert(threadID)
            return
        }
        interrupt(threadID: threadID, turnID: turnID)
    }

    /// Either naming of the turn may arrive first; disarming keeps a Stop from firing twice.
    private func interruptOnce(threadID: String, turnID: String) {
        guard pendingInterruptThreadIDs.remove(threadID) != nil else { return }
        interrupt(threadID: threadID, turnID: turnID)
    }

    private func interrupt(threadID: String, turnID: String) {
        Task { [weak self] in
            _ = try? await self?.client.request(
                method: "turn/interrupt", params: ["threadId": threadID, "turnId": turnID])
        }
    }

    /// Finishing ends a stream the server abandoned; the last live turn ending re-arms idle shutdown.
    private func clear(_ key: ObjectIdentifier) {
        guard let turn = turns.removeValue(forKey: key) else { return }
        turn.continuation.finish(
            throwing: AIProviderError.responseFailed(
                String(localized: "The Codex connection was interrupted.")))
        if turns.isEmpty { onTurnEnded?() }
    }
}
