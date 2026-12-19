import Foundation
import Observation

@MainActor
@Observable
final class AIChatState {
    private(set) var session = ChatSession() {
        didSet {
            if routeModel != session.model {
                routeModel = session.model
            }
        }
    }
    /// Mirrored separately so route observers do not re-register on every streaming text flush.
    private(set) var routeModel: AIModelSelection?
    private(set) var isStreaming = false
    private(set) var isThinking = false
    private(set) var notice: String?
    /// Files staged for the next message; they go out with whatever is typed next.
    private(set) var pendingAttachments: [ChatAttachment] = []
    /// The window's unsent text; Quick AI's lives in the palette query instead.
    var draft = ""
    /// This chat's tools menu; a new chat starts with every connected server on.
    var toolScope = ChatToolScope()
    /// Lightweight per-chat toggle prompting fenced html/svg/mermaid previews without bloated system prompts.
    var artifactsEnabled = false
    /// Per-chat override for web search; nil inherits the active Assistant or global default.
    var webSearchOverride: Bool?
    /// Per-chat Agent Mode workspace configuration.
    var agentConfig = ChatAgentConfiguration()
    /// Pending `AskUserQuestion` card rendered in AI Chat while a tool turn awaits input.
    var agentPendingQuestion: AgentQuestionPrompt?
    @ObservationIgnored var agentApprovedCapabilities: Set<String> = []
    @ObservationIgnored private var agentQuestionContinuation: CheckedContinuation<String, Never>?

    /// Every path that consumes or drops the staged images moves this on, so a late decode knows
    @ObservationIgnored private(set) var stagingGeneration = 0
    /// True while the current selection chip came from auto-capture on summon rather than manual staging.
    @ObservationIgnored private(set) var hasAutoCapturedSelection = false

    private let history: ChatHistoryStore
    @ObservationIgnored private var replyTask: Task<Void, Never>?
    @ObservationIgnored private var replyGeneration = 0
    /// Deltas buffered between flushes, so the transcript re-renders per cadence, not per token.
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingReasoning = ""
    /// When the reply's latest stretch of thinking began, so its fold can say for how long.
    @ObservationIgnored private var reasoningStartedAt: Date?
    /// Told when a reply ends whole, which is when a chat has something to be named by.
    @ObservationIgnored var onReplyFinished: (@MainActor (AIChatState) -> Void)?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var lastFlush = ContinuousClock().now

    private static let flushInterval: Duration = .milliseconds(40)

    init(history: ChatHistoryStore) {
        self.history = history
    }

    @discardableResult
    func send(
        _ input: String, using provider: any AIProvider, model: AIModelSelection? = nil,
        webSearch: Bool = false, instructions: String? = nil,
        contextBudget: Int = ChatSession.defaultTextBudget, toolScope: String? = nil
    ) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingAttachments.isEmpty, !isStreaming else { return false }
        notice = nil
        session.append(
            ChatMessage(
                role: .user, text: text, images: pendingAttachments.compactMap(\.image),
                documents: pendingAttachments.compactMap(\.document), toolScope: toolScope))
        clearStaging()
        if let model { session.model = model }
        startReply(
            using: provider, webSearch: webSearch, instructions: instructions,
            contextBudget: contextBudget)
        return true
    }

    /// The chat's own route from now on; a saved chat records it at once, a new one on first send.
    func setModel(_ model: AIModelSelection) {
        session.model = model
        history.setModel(model, id: session.id)
    }

    /// Only an empty chat takes one; nil hands the chat back to the default model and every tool.
    @discardableResult
    func usePreset(_ preset: ChatPreset?) -> Bool {
        guard session.messages.isEmpty, !isStreaming else { return false }
        session.preset = preset?.stamp
        applyAssistantBaseline(preset?.stamp)
        return true
    }

    var hasAssistantDivergence: Bool {
        guard let stamp = session.preset else { return false }
        if session.model != stamp.model { return true }
        if toolScope != stamp.toolScope { return true }
        if artifactsEnabled != stamp.artifactsEnabled { return true }
        if webSearchOverride != stamp.webSearchEnabled { return true }
        if agentConfig.isEnabled != stamp.agentModeEnabled { return true }
        if let baselineDir = stamp.preferredWorkDirectoryPath,
           agentConfig.workDirectoryPath != baselineDir
        {
            return true
        }
        return false
    }

    /// Restores model, tool scope, search, artifacts, and Agent defaults from the Assistant.
    func resetToAssistant(_ livePreset: ChatPreset?) {
        guard !isStreaming, session.preset != nil else { return }
        if let livePreset {
            session.preset = livePreset.stamp
        }
        applyAssistantBaseline(session.preset)
    }

    private func applyAssistantBaseline(_ stamp: ChatPreset.Stamp?) {
        session.model = stamp?.model
        toolScope = stamp?.toolScope ?? ChatToolScope()
        artifactsEnabled = stamp?.artifactsEnabled ?? false
        webSearchOverride = stamp?.webSearchEnabled
        agentConfig.isEnabled = stamp?.agentModeEnabled ?? false
        if let dir = stamp?.preferredWorkDirectoryPath, !dir.isEmpty {
            agentConfig.workDirectoryPath = dir
        } else if !agentConfig.isEnabled {
            agentConfig.workDirectoryPath = nil
        }
    }

    /// An empty chat follows its preset's edits and deletion; a started one keeps its stamp.
    func followPreset(id: UUID, to preset: ChatPreset?) {
        guard session.preset?.presetID == id else { return }
        usePreset(preset)
    }

    /// Asks again for the last reply; the question and its attachments go out as they first did.
    @discardableResult
    func regenerate(
        using provider: any AIProvider, model: AIModelSelection? = nil, webSearch: Bool = false,
        instructions: String? = nil, contextBudget: Int = ChatSession.defaultTextBudget
    ) -> Bool {
        guard !isStreaming, session.dropTrailingReply() else { return false }
        notice = nil
        if let model { session.model = model }
        startReply(
            using: provider, webSearch: webSearch, instructions: instructions,
            contextBudget: contextBudget)
        return true
    }

    private func startReply(
        using provider: any AIProvider, webSearch: Bool, instructions: String?, contextBudget: Int
    ) {
        let request = AIRequest(
            instructions: instructions,
            messages: session.requestMessages(textBudget: contextBudget), webSearch: webSearch,
            conversationID: session.id)
        session.append(ChatMessage(role: .assistant, text: "", state: .streaming))
        session.preset?.toolScope = toolScope
        isStreaming = true
        isThinking = false
        reasoningStartedAt = nil
        history.save(session)
        history.saveAgentConfig(agentConfig, for: session.id)

        replyGeneration += 1
        let generation = replyGeneration
        replyTask = Task { [weak self, provider] in
            do {
                for try await event in provider.stream(request) {
                    guard let self, !Task.isCancelled, self.replyGeneration == generation else {
                        return
                    }
                    self.receive(event)
                }
                guard let self, !Task.isCancelled, self.replyGeneration == generation,
                    self.isStreaming
                else { return }
                self.finishLast(
                    state: .failed, fallback: String(localized: "The response ended unexpectedly."))
            } catch {
                guard let self, !Task.isCancelled, self.replyGeneration == generation,
                    self.isStreaming
                else { return }
                self.finishLast(state: .failed, fallback: error.localizedDescription)
            }
        }
    }

    func report(_ message: String) {
        notice = message
    }

    /// Refused, not truncated: the composer is the last place an oversized turn can be explained.
    @discardableResult
    func attach(_ attachment: ChatAttachment) -> ChatAttachmentRefusal? {
        // Deliberately not de-duped: pasting the same file twice means you wanted it twice.
        guard pendingAttachments.count < AIAttachmentBudget.maxCount else { return .count }
        guard
            AIAttachmentBudget.admits(
                images: pendingAttachments.compactMap(\.image),
                documents: pendingAttachments.compactMap(\.document),
                addingBytes: attachment.payload.byteCount)
        else { return .size }
        pendingAttachments.append(attachment)
        return nil
    }

    var stagedSelection: ChatAttachment? {
        pendingAttachments.first(where: \.isSelection)
    }

    var stagedSelectionText: String? {
        stagedSelection?.selectionText
    }

    /// Auto-captured selection refreshes on every summon; only files or explicit picks pin a chat open.
    var hasPersistentStaging: Bool {
        pendingAttachments.contains { !$0.isSelection }
            || (stagedSelection != nil && !hasAutoCapturedSelection)
    }

    @discardableResult
    func stageSelection(_ raw: String, sourceAppName: String? = nil) -> ChatAttachmentRefusal? {
        guard let attachment = ChatAttachment.selection(raw, sourceAppName: sourceAppName) else {
            return nil
        }
        pendingAttachments.removeAll(where: \.isSelection)
        hasAutoCapturedSelection = false
        return attach(attachment)
    }

    /// Replaces any prior auto-captured selection on summon; clears it if the frontmost app has none now.
    func replaceAutoSelection(_ raw: String?, sourceAppName: String? = nil) {
        replaceAutoSelection(with: raw.flatMap { ChatAttachment.selection($0, sourceAppName: sourceAppName) })
    }

    /// Replaces the auto-captured selection chip while preserving its non-persistent status.
    func replaceAutoSelection(with attachment: ChatAttachment?) {
        guard !isStreaming else { return }
        guard let attachment, attachment.isSelection else {
            if hasAutoCapturedSelection {
                pendingAttachments.removeAll(where: \.isSelection)
                hasAutoCapturedSelection = false
            }
            return
        }
        pendingAttachments.removeAll(where: \.isSelection)
        if attach(attachment) == nil {
            hasAutoCapturedSelection = true
        }
    }

    /// Transfers an auto-captured selection chip out of this chat without leaving a stale duplicate.
    func takeAutoCapturedSelection() -> ChatAttachment? {
        guard hasAutoCapturedSelection, let selection = stagedSelection else { return nil }
        removeSelection()
        return selection
    }

    func removeSelection() {
        pendingAttachments.removeAll(where: \.isSelection)
        hasAutoCapturedSelection = false
    }

    func removeAttachment(_ id: UUID) {
        if pendingAttachments.first(where: { $0.id == id })?.isSelection == true {
            hasAutoCapturedSelection = false
        }
        pendingAttachments.removeAll { $0.id == id }
    }

    @discardableResult
    func removeLastAttachment() -> Bool {
        guard let last = pendingAttachments.popLast() else { return false }
        if last.isSelection { hasAutoCapturedSelection = false }
        return true
    }

    func clearAttachments() {
        clearStaging()
    }

    private func clearStaging() {
        pendingAttachments = []
        hasAutoCapturedSelection = false
        stagingGeneration += 1
    }

    func cancel() {
        submitAgentQuestionAnswer("Cancelled.")
        replyGeneration += 1
        replyTask?.cancel()
        replyTask = nil
        guard isStreaming else {
            discardPendingText()
            return
        }
        finishLast(state: .failed, fallback: String(localized: "Cancelled"))
    }

    func startNewChat() {
        cancel()
        clearSession()
    }

    func askAgentQuestion(_ prompt: AgentQuestionPrompt) async -> String {
        if let pending = agentQuestionContinuation {
            agentQuestionContinuation = nil
            agentPendingQuestion = nil
            pending.resume(returning: "Superseded by another question.")
        }
        return await withCheckedContinuation { continuation in
            agentQuestionContinuation = continuation
            agentPendingQuestion = prompt
        }
    }

    func submitAgentQuestionAnswer(_ answer: String) {
        agentPendingQuestion = nil
        if let continuation = agentQuestionContinuation {
            agentQuestionContinuation = nil
            continuation.resume(returning: answer)
        }
    }

    /// A preset's tools belong to its chat, so the plain chat after it starts with every server on.
    private func clearSession() {
        submitAgentQuestionAnswer("Chat cleared.")
        agentApprovedCapabilities = []
        if session.preset != nil { toolScope = ChatToolScope() }
        artifactsEnabled = false
        webSearchOverride = nil
        agentConfig = ChatAgentConfiguration()
        session = ChatSession()
        notice = nil
        clearStaging()
    }

    /// Staged images belong to the conversation they were picked in; leaving it drops them.
    @discardableResult
    func open(id: UUID) -> Bool {
        if session.id == id, !session.messages.isEmpty { return true }
        guard let loaded = history.session(id: id) else { return false }
        submitAgentQuestionAnswer("Switched conversation.")
        agentApprovedCapabilities = []
        let leavesPreset = session.preset != nil
        cancel()
        session = loaded
        artifactsEnabled = loaded.preset?.artifactsEnabled ?? false
        webSearchOverride = loaded.preset?.webSearchEnabled
        let savedAgent = history.agentConfig(for: id)
        if let savedAgent {
            agentConfig = savedAgent
        } else if let preset = loaded.preset, preset.agentModeEnabled {
            agentConfig = ChatAgentConfiguration(
                isEnabled: true,
                workDirectoryPath: preset.preferredWorkDirectoryPath,
                webSearchEnabled: preset.webSearchEnabled ?? false
            )
        } else {
            agentConfig = ChatAgentConfiguration()
        }
        if let preset = loaded.preset {
            toolScope = preset.toolScope
        } else if leavesPreset {
            toolScope = ChatToolScope()
        }
        notice = nil
        clearStaging()
        return true
    }

    func delete(id: UUID) {
        if session.id == id {
            cancel()
            clearSession()
        }
        history.remove(id: id)
    }

    /// The latest reply's report, so a reopened chat still knows what its last turn cost.
    var usage: AIUsage? {
        session.messages.last { $0.role == .assistant && $0.usage != nil }?.usage
    }

    func holds(_ id: UUID) -> Bool {
        session.id == id && !session.messages.isEmpty
    }

    var liveStatus: String? { isThinking ? String(localized: "Thinking…") : nil }

    var lastAssistantText: String? {
        session.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text
    }

    private func receive(_ event: AIStreamEvent) {
        switch event {
        case .text(let text):
            guard let last = session.messages.last, last.role == .assistant else { return }
            if isThinking { isThinking = false }
            // Buffered in order: thinking before this text must land before it, not after.
            if !pendingReasoning.isEmpty { flushPendingText() }
            queueDelta(text)
        case .thinking:
            isThinking = true
        case .reasoning(let text):
            guard let last = session.messages.last, last.role == .assistant else { return }
            isThinking = true
            if !pendingText.isEmpty { flushPendingText() }
            pendingReasoning += text
            scheduleFlush()
        case .searching(let query):
            flushPendingText()
            guard var message = session.messages.last, message.role == .assistant else { return }
            isThinking = false
            message.searches.append(
                ChatSearch(
                    query: query, isComplete: false, textOffset: message.text.count,
                    sequence: message.nextSequence))
            session.replaceLast(with: message)
        case .searched(let query):
            flushPendingText()
            guard var message = session.messages.last, message.role == .assistant else { return }
            if let index = message.searches.lastIndex(where: { !$0.isComplete }) {
                message.searches[index].query = message.searches[index].query ?? query
            }
            message.searches = message.searches.map { Self.completed($0) }
            session.replaceLast(with: message)
        case .toolCall(let id, let origin, let title):
            flushPendingText()
            guard var message = session.messages.last, message.role == .assistant else { return }
            isThinking = false
            message.toolUses.append(
                ChatToolUse(
                    callID: id, origin: origin, title: title, state: .running,
                    textOffset: message.text.count, sequence: message.nextSequence))
            session.replaceLast(with: message)
        case .toolResult(let id, let isError):
            guard var message = session.messages.last, message.role == .assistant else { return }
            guard let index = message.toolUses.lastIndex(where: { $0.callID == id }) else { return }
            message.toolUses[index].state = isError ? .failed : .completed
            session.replaceLast(with: message)
        case .toolCallRequested, .responseOutput:
            break
        case .usage(let usage):
            guard var message = session.messages.last, message.role == .assistant else { return }
            message.usage = usage
            session.replaceLast(with: message)
        case .finished:
            finishLast(state: .complete, fallback: String(localized: "No response"))
        }
    }

    /// A due leading flush keeps the first token instant; the trailing task coalesces the rest.
    private func queueDelta(_ text: String) {
        pendingText += text
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        if ContinuousClock().now - lastFlush >= Self.flushInterval { flushPendingText() }
        guard !pendingText.isEmpty || !pendingReasoning.isEmpty else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: Self.flushInterval)
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            self.flushPendingText()
        }
    }

    private func flushPendingText() {
        guard !pendingText.isEmpty || !pendingReasoning.isEmpty else { return }
        guard var message = session.messages.last, message.role == .assistant else {
            pendingText = ""
            pendingReasoning = ""
            return
        }
        appendReasoning(pendingReasoning, to: &message)
        pendingReasoning = ""
        if !pendingText.isEmpty {
            // Text after a search means the search is over, whether or not the route says so.
            message.searches = message.searches.map { Self.completed($0) }
            // The answer resuming is where that stretch of thinking ended.
            closeReasoning(in: &message)
        }
        message.text += pendingText
        pendingText = ""
        session.replaceLast(with: message)
        lastFlush = ContinuousClock().now
    }

    private func discardPendingText() {
        flushTask?.cancel()
        flushTask = nil
        pendingText = ""
        pendingReasoning = ""
    }

    private func finishLast(state: ChatMessage.State, fallback: String) {
        flushPendingText()
        discardPendingText()
        guard var message = session.messages.last, message.role == .assistant else { return }
        if state == .failed, !message.text.isEmpty {
            message.text += "\n\n\(fallback)"
        } else if message.text.isEmpty {
            message.text = fallback
        }
        message.state = state
        closeReasoning(in: &message)
        message.searches = message.searches.map { Self.completed($0) }
        // A call still running when the turn ends never reported back, whatever ended the turn.
        message.toolUses = message.toolUses.map { Self.settled($0) }
        session.replaceLast(with: message)
        history.save(session)
        history.saveAgentConfig(agentConfig, for: session.id)
        isStreaming = false
        isThinking = false
        replyTask = nil
        if state == .complete { onReplyFinished?(self) }
    }

    /// Thinking after answer text is a new stretch, pinned where the answer paused for it.
    private func appendReasoning(_ text: String, to message: inout ChatMessage) {
        guard !text.isEmpty else { return }
        let offset = message.text.count
        if let last = message.reasoning.last, last.textOffset == offset, last.duration == nil {
            message.reasoning[message.reasoning.count - 1].text += text
            return
        }
        // A route's block separator opening a stretch is not text the fold should start with.
        let opening = String(text.drop(while: \.isWhitespace))
        guard !opening.isEmpty else { return }
        reasoningStartedAt = Date()
        message.reasoning.append(ChatReasoning(text: opening, textOffset: offset, duration: nil))
    }

    private func closeReasoning(in message: inout ChatMessage) {
        guard let last = message.reasoning.last, last.duration == nil,
            let started = reasoningStartedAt
        else { return }
        message.reasoning[message.reasoning.count - 1].duration = Date().timeIntervalSince(started)
        reasoningStartedAt = nil
    }
}

extension AIChatState {
    fileprivate static func completed(_ search: ChatSearch) -> ChatSearch {
        var search = search
        search.isComplete = true
        return search
    }

    fileprivate static func settled(_ use: ChatToolUse) -> ChatToolUse {
        guard use.state == .running else { return use }
        var use = use
        use.state = .failed
        return use
    }
}

/// Why the composer would not take another file; the limits are `AIAttachmentBudget`'s.
enum ChatAttachmentRefusal: Equatable, Sendable {
    case count
    case size
    case textTooLong
    case undecodable
    case unreadable
    case unsupported(String)
    case imagesUnsupported
    case documentsUnsupported

    var message: String {
        switch self {
        case .count:
            return String(
                localized: "\(AIAttachmentBudget.maxCount) attachments is all one message can carry.")
        case .size: return String(localized: "This file is too large to attach.")
        case .textTooLong:
            let limit = AIAttachmentBudget.maxInlinedTextBytes / 1_024
            return String(localized: "That text file is too big to attach — \(limit) KB is the limit.")
        case .undecodable: return String(localized: "That file isn't text szcast can read.")
        case .unreadable: return String(localized: "That file could not be read.")
        case .unsupported(let ext):
            return String(localized: "Can't attach .\(ext) files — only images, PDFs and text.")
        case .imagesUnsupported:
            return String(localized: "This model can't read images. Switch model to attach one.")
        case .documentsUnsupported:
            return String(localized: "This model can't read PDFs. Switch model or paste the text.")
        }
    }
}

/// A staged file with the name and preview the chip shows; neither ever goes on the wire.
struct ChatAttachment: Identifiable, Equatable, Sendable {
    /// One staged list holds all three, so every lifetime rule applies to them alike.
    enum Payload: Equatable, Sendable {
        case image(AIImage)
        case document(AIDocument)

        var byteCount: Int {
            switch self {
            case .image(let image): return image.data.count
            case .document(let document): return document.data.count
            }
        }
    }

    let id = UUID()
    let payload: Payload
    let name: String
    /// A ~40px PNG, about a kilobyte: six cost less to decode than one keystroke's re-render.
    let preview: Data?

    var image: AIImage? {
        guard case .image(let image) = payload else { return nil }
        return image
    }

    var document: AIDocument? {
        guard case .document(let document) = payload else { return nil }
        return document
    }

    var kind: AIAttachmentPolicy.Kind {
        switch payload {
        case .image: return .image
        case .document(let document):
            return document.mimeType == AIAttachmentPolicy.pdfMIMEType ? .pdf : .text
        }
    }

    var isSelection: Bool {
        document?.mimeType == AIAttachmentPolicy.selectionMIMEType
    }

    var selectionText: String? {
        guard isSelection, let data = document?.data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func selection(_ raw: String, sourceAppName: String? = nil) -> ChatAttachment? {
        guard let bounded = AIAttachmentPolicy.boundedSelection(raw) else { return nil }
        let app = sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label: String
        if let app, !app.isEmpty {
            label = "Selected Text · \(app)"
        } else {
            label = String(localized: "Selected Text")
        }
        let document = AIDocument(
            data: Data(bounded.utf8),
            mimeType: AIAttachmentPolicy.selectionMIMEType,
            name: label)
        return ChatAttachment(payload: .document(document), name: label, preview: nil)
    }
}
