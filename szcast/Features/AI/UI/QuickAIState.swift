import Foundation
import Observation

/// Ephemeral in-memory state for Quick AI in the palette.
@MainActor
@Observable
final class QuickAIState {
    private(set) var session = ChatSession()
    private(set) var isStreaming = false
    private(set) var isThinking = false
    private(set) var notice: String?
    /// Files and selected text staged for the next Quick AI turn.
    private(set) var pendingAttachments: [ChatAttachment] = []

    /// Incremented whenever staged items are consumed or cleared so late decodes drop cleanly.
    @ObservationIgnored private(set) var stagingGeneration = 0
    /// True while the current selection chip came from auto-capture on summon rather than manual staging.
    @ObservationIgnored private(set) var hasAutoCapturedSelection = false

    @ObservationIgnored private var replyTask: Task<Void, Never>?
    @ObservationIgnored private var replyGeneration = 0
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingReasoning = ""
    @ObservationIgnored private var reasoningStartedAt: Date?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var lastFlush = ContinuousClock().now

    private static let flushInterval: Duration = .milliseconds(40)

    @discardableResult
    func send(
        _ input: String, using provider: any AIProvider, model: AIModelSelection? = nil,
        contextBudget: Int = ChatSession.defaultTextBudget
    ) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingAttachments.isEmpty, !isStreaming else { return false }
        notice = nil
        session.append(
            ChatMessage(
                role: .user, text: text, images: pendingAttachments.compactMap(\.image),
                documents: pendingAttachments.compactMap(\.document)))
        clearStaging()
        if let model { session.model = model }
        startReply(using: provider, contextBudget: contextBudget)
        return true
    }

    func setModel(_ model: AIModelSelection) {
        session.model = model
    }

    @discardableResult
    func regenerate(
        using provider: any AIProvider, model: AIModelSelection? = nil,
        contextBudget: Int = ChatSession.defaultTextBudget
    ) -> Bool {
        guard !isStreaming, session.dropTrailingReply() else { return false }
        notice = nil
        if let model { session.model = model }
        startReply(using: provider, contextBudget: contextBudget)
        return true
    }

    private func startReply(using provider: any AIProvider, contextBudget: Int) {
        let request = AIRequest(
            instructions: nil,
            messages: session.requestMessages(textBudget: contextBudget),
            webSearch: false,
            conversationID: session.id)
        session.append(ChatMessage(role: .assistant, text: "", state: .streaming))
        isStreaming = true
        isThinking = false
        reasoningStartedAt = nil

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

    @discardableResult
    func attach(_ attachment: ChatAttachment) -> ChatAttachmentRefusal? {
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

    func replaceAutoSelection(_ raw: String?, sourceAppName: String? = nil) {
        replaceAutoSelection(
            with: raw.flatMap { ChatAttachment.selection($0, sourceAppName: sourceAppName) })
    }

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
        replyGeneration += 1
        replyTask?.cancel()
        replyTask = nil
        guard isStreaming else {
            discardPendingText()
            return
        }
        finishLast(state: .failed, fallback: String(localized: "Cancelled"))
    }

    func reset() {
        cancel()
        session = ChatSession()
        notice = nil
        clearStaging()
    }

    var usage: AIUsage? {
        session.messages.last { $0.role == .assistant && $0.usage != nil }?.usage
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
            if !pendingReasoning.isEmpty { flushPendingText() }
            pendingText += text
            scheduleFlush()
        case .thinking:
            isThinking = true
        case .reasoning(let text):
            guard let last = session.messages.last, last.role == .assistant else { return }
            isThinking = true
            if !pendingText.isEmpty { flushPendingText() }
            pendingReasoning += text
            scheduleFlush()
        case .usage(let usage):
            guard var message = session.messages.last, message.role == .assistant else { return }
            message.usage = usage
            session.replaceLast(with: message)
        case .finished:
            finishLast(state: .complete, fallback: String(localized: "No response"))
        case .searching, .searched, .toolCall, .toolResult, .toolCallRequested, .responseOutput:
            break
        }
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
        session.replaceLast(with: message)
        isStreaming = false
        isThinking = false
        replyTask = nil
    }

    private func appendReasoning(_ text: String, to message: inout ChatMessage) {
        guard !text.isEmpty else { return }
        let offset = message.text.count
        if let last = message.reasoning.last, last.textOffset == offset, last.duration == nil {
            message.reasoning[message.reasoning.count - 1].text += text
            return
        }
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
