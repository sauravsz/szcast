import Foundation

struct SSEParser: Sendable {
    private var buffer = Data()

    mutating func feed(_ data: Data) -> [String] {
        buffer.append(data)
        var payloads: [String] = []
        while let boundary = nextBoundary() {
            let frame = buffer[..<boundary.lowerBound]
            buffer.removeSubrange(buffer.startIndex..<boundary.upperBound)
            if let payload = Self.payload(in: frame) { payloads.append(payload) }
        }
        return payloads
    }

    mutating func finish() -> [String] {
        guard !buffer.isEmpty else { return [] }
        defer { buffer.removeAll() }
        return Self.payload(in: buffer).map { [$0] } ?? []
    }

    private func nextBoundary() -> Range<Data.Index>? {
        let lf = buffer.range(of: Data([0x0A, 0x0A]))
        let crlf = buffer.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A]))
        switch (lf, crlf) {
        case (let lhs?, let rhs?): return lhs.lowerBound < rhs.lowerBound ? lhs : rhs
        case (let range?, nil), (nil, let range?): return range
        case (nil, nil): return nil
        }
    }

    private static func payload(in frame: some DataProtocol) -> String? {
        guard let decoded = String(bytes: frame, encoding: .utf8) else { return nil }
        let text = decoded.replacingOccurrences(of: "\r\n", with: "\n")
        var dataLines: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(":") { continue }
            if line == "data" {
                dataLines.append("")
            } else if line.hasPrefix("data:") {
                var value = line.dropFirst(5)
                if value.first == " " { value = value.dropFirst() }
                dataLines.append(String(value))
            }
        }
        return dataLines.isEmpty ? nil : dataLines.joined(separator: "\n")
    }
}

struct AIStreamDecoder: Sendable {
    private struct PartialToolCall {
        var id = ""
        var name = ""
        var arguments = ""
        var thoughtSignature: String?

        mutating func append(_ fragment: OpenAIChunk.Choice.Delta.ToolCall) {
            if let id = fragment.id, !id.isEmpty { self.id = id }
            if let name = fragment.function?.name, !name.isEmpty { self.name = name }
            if let arguments = fragment.function?.arguments { self.arguments += arguments }
            if let signature = fragment.extraContent?.google?.thoughtSignature {
                thoughtSignature = signature
            }
        }
    }

    private let shape: AIHTTPConfiguration.APIShape
    /// What a provider's own error text must never show; the decoder is handed it, never reads it.
    private let secrets: [String]
    private var parser = SSEParser()
    private var thinkTags = AIThinkTagDecoder()
    private var responses: AIResponsesDecoder
    private var usage = AIUsage()
    private var partialToolCalls: [Int: PartialToolCall] = [:]
    private var toolCallIndices: [String: Int] = [:]
    private var sawStopReason = false
    private var sawToolStopReason = false
    private(set) var hasDecodedPayload = false
    private(set) var isTerminal = false

    init(shape: AIHTTPConfiguration.APIShape, secrets: [String] = []) {
        self.shape = shape
        self.secrets = secrets
        responses = AIResponsesDecoder(secrets: secrets)
    }

    /// Assembled in index order, so a turn's calls reach the loop as the model listed them.
    private mutating func flushToolCalls() -> [AIStreamEvent] {
        guard !partialToolCalls.isEmpty else { return [] }
        let calls = partialToolCalls.sorted { $0.key < $1.key }.map(\.value)
        partialToolCalls.removeAll()
        toolCallIndices.removeAll()
        return calls.compactMap { call in
            guard !call.name.isEmpty else { return nil }
            return .toolCallRequested(
                AIToolCall(
                    id: call.id, name: call.name, arguments: call.arguments,
                    thoughtSignature: call.thoughtSignature))
        }
    }

    mutating func feed(_ data: Data) throws -> [AIStreamEvent] {
        try decode(parser.feed(data))
    }

    mutating func finish() throws -> [AIStreamEvent] {
        var events = try decode(parser.finish())
        guard !isTerminal else { return events }
        if shape == .openAICompatible { events += thinkTags.finish() }
        if sawStopReason {
            let pendingTools = flushToolCalls()
            events.append(contentsOf: pendingTools)
            isTerminal = true
            if !sawToolStopReason && pendingTools.isEmpty {
                events.append(.finished)
            }
        }
        return events
    }

    private mutating func decode(_ payloads: [String]) throws -> [AIStreamEvent] {
        if !payloads.isEmpty { hasDecodedPayload = true }
        var events: [AIStreamEvent] = []
        for payload in payloads where !isTerminal {
            if payload == "[DONE]", shape != .openAIResponses {
                isTerminal = true
                if shape == .openAICompatible { events += thinkTags.finish() }
                events.append(contentsOf: flushToolCalls())
                events.append(.finished)
                continue
            }
            switch shape {
            case .openAIResponses:
                do {
                    events.append(contentsOf: try responses.decode(payload))
                    isTerminal = responses.isTerminal
                } catch {
                    isTerminal = true
                    throw error
                }
            case .openAICompatible:
                events.append(contentsOf: try decodeOpenAI(payload))
            case .anthropic:
                events.append(contentsOf: try decodeAnthropic(payload))
            }
        }
        return events
    }

    private mutating func decodeOpenAI(_ payload: String) throws -> [AIStreamEvent] {
        guard let data = payload.data(using: .utf8),
            let chunk = try? JSONDecoder().decode(OpenAIChunk.self, from: data)
        else {
            isTerminal = true
            throw AIProviderError.malformedResponse
        }

        // OpenRouter reports a mid-stream failure as a 200 payload, so it's an event, not a status.
        if chunk.error?.message != nil {
            isTerminal = true
            throw AIProviderError.responseFailed(
                AIProviderFailure.providerMessage(in: data)
                    .map { AIProviderFailure.kept($0, secrets: secrets) } ?? AIProviderFailure.stopped)
        }
        var events: [AIStreamEvent] = []
        if let choice = chunk.choices?.first {
            if let reasoning = choice.delta?.reasoningText {
                events += [.thinking, .reasoning(reasoning)]
            }
            if let content = choice.delta?.content, !content.isEmpty {
                events += thinkTags.feed(content)
            }
            for fragment in choice.delta?.toolCalls ?? [] { try absorb(fragment) }
            if let finishReason = choice.finishReason, !finishReason.isEmpty {
                sawStopReason = true
                if finishReason == "tool_calls" {
                    sawToolStopReason = true
                    events.append(contentsOf: flushToolCalls())
                }
            }
        }
        if let reported = chunk.usage {
            usage.inputTokens = reported.promptTokens ?? usage.inputTokens
            usage.outputTokens = reported.completionTokens ?? usage.outputTokens
            usage.reasoningTokens =
                reported.completionTokensDetails?.reasoningTokens ?? usage.reasoningTokens
            usage.costUSD = reported.cost ?? usage.costUSD
            events.append(.usage(usage))
        }
        return events
    }

    /// Some gateways omit indices even for parallel calls to the same function.
    private func toolCallIndex(_ supplied: Int?, id: String) -> Int? {
        if let index = toolCallIndices[id] {
            if let supplied, supplied != index { return nil }
            return index
        }
        if let supplied {
            if !id.isEmpty, let call = partialToolCalls[supplied], !call.id.isEmpty { return nil }
            return supplied
        }
        guard let first = partialToolCalls.first else { return 0 }
        if partialToolCalls.count == 1, id.isEmpty || first.value.id.isEmpty { return first.key }
        guard !id.isEmpty else { return nil }
        var index = partialToolCalls.count
        while partialToolCalls[index] != nil { index += 1 }
        return index
    }

    private mutating func absorb(_ fragment: OpenAIChunk.Choice.Delta.ToolCall) throws {
        let id = fragment.id ?? ""
        guard let index = toolCallIndex(fragment.index, id: id) else {
            isTerminal = true
            throw AIProviderError.malformedResponse
        }
        if !id.isEmpty { toolCallIndices[id] = index }
        partialToolCalls[index, default: PartialToolCall()].append(fragment)
    }

    private mutating func decodeAnthropic(_ payload: String) throws -> [AIStreamEvent] {
        guard let data = payload.data(using: .utf8),
            let event = try? JSONDecoder().decode(AnthropicEvent.self, from: data)
        else {
            isTerminal = true
            throw AIProviderError.malformedResponse
        }

        switch event.type {
        case "content_block_start":
            guard event.contentBlock?.type == "tool_use" else { return [] }
            partialToolCalls[event.index ?? 0] = PartialToolCall(
                id: event.contentBlock?.id ?? "", name: event.contentBlock?.name ?? "",
                arguments: "")
            return []
        case "content_block_delta":
            if event.delta?.type == "text_delta", let text = event.delta?.text, !text.isEmpty {
                return [.text(text)]
            }
            if event.delta?.type == "input_json_delta" {
                partialToolCalls[event.index ?? 0]?.arguments += event.delta?.partialJSON ?? ""
                return []
            }
            guard event.delta?.type == "thinking_delta" else { return [] }
            guard let thinking = event.delta?.thinking, !thinking.isEmpty else { return [.thinking] }
            return [.thinking, .reasoning(thinking)]
        case "message_start":
            let reported = event.message?.usage
            usage.inputTokens = reported?.inputTokens ?? usage.inputTokens
            let cached = [reported?.cacheReadInputTokens, reported?.cacheCreationInputTokens]
                .compactMap { $0 }
            if !cached.isEmpty { usage.cachedInputTokens = cached.reduce(0, +) }
            return [.usage(usage)]
        case "message_delta":
            usage.outputTokens = event.usage?.outputTokens ?? usage.outputTokens
            // The calls are complete here, and `message_stop` may never arrive on a tool turn.
            if let stopReason = event.delta?.stopReason, !stopReason.isEmpty {
                sawStopReason = true
                if stopReason == "tool_use" {
                    sawToolStopReason = true
                    return [.usage(usage)] + flushToolCalls()
                }
            }
            return [.usage(usage)]
        case "message_stop":
            isTerminal = true
            return flushToolCalls() + [.finished]
        case "error":
            isTerminal = true
            throw AIProviderError.responseFailed(
                AIProviderFailure.described(
                    Self.anthropicErrorMessage(event.error?.type), said: event.error?.message,
                    secrets: secrets))
        default:
            return []
        }
    }

    private static func anthropicErrorMessage(_ type: String?) -> String {
        switch type {
        case "authentication_error": return String(localized: "API key rejected — check it in Settings.")
        case "rate_limit_error": return String(localized: "Rate limit reached — try again later.")
        default: return AIProviderFailure.stopped
        }
    }
}

private struct OpenAIChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable {
            struct ReasoningDetail: Decodable { let text: String? }

            struct ToolCall: Decodable {
                struct Function: Decodable {
                    let name: String?
                    let arguments: String?
                }

                struct ExtraContent: Decodable {
                    struct Google: Decodable {
                        let thoughtSignature: String?

                        enum CodingKeys: String, CodingKey {
                            case thoughtSignature = "thought_signature"
                        }
                    }

                    let google: Google?
                }

                let index: Int?
                let id: String?
                let function: Function?
                let extraContent: ExtraContent?

                enum CodingKeys: String, CodingKey {
                    case index, id, function
                    case extraContent = "extra_content"
                }
            }

            let content: String?
            let reasoning: String?
            let reasoningContent: String?
            let reasoningDetails: [ReasoningDetail]?
            let toolCalls: [ToolCall]?

            /// OpenRouter says `reasoning`, DeepSeek and its copies `reasoning_content`.
            var reasoningText: String? {
                let text =
                    [reasoning, reasoningContent].compactMap { $0 }.first { !$0.isEmpty }
                    ?? reasoningDetails?.compactMap(\.text).joined()
                return text?.isEmpty == false ? text : nil
            }

            enum CodingKeys: String, CodingKey {
                case content, reasoning
                case reasoningContent = "reasoning_content"
                case reasoningDetails = "reasoning_details"
                case toolCalls = "tool_calls"
            }
        }

        let delta: Delta?
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }

    struct Usage: Decodable {
        struct CompletionDetails: Decodable {
            let reasoningTokens: Int?

            enum CodingKeys: String, CodingKey {
                case reasoningTokens = "reasoning_tokens"
            }
        }

        let promptTokens: Int?
        let completionTokens: Int?
        let completionTokensDetails: CompletionDetails?
        /// OpenRouter's own figure; a vendor API sends none.
        let cost: Double?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case completionTokensDetails = "completion_tokens_details"
            case cost
        }
    }

    struct ErrorBody: Decodable { let message: String? }

    let choices: [Choice]?
    let usage: Usage?
    let error: ErrorBody?
}

private struct AnthropicEvent: Decodable {
    struct Delta: Decodable {
        let type: String?
        let text: String?
        let thinking: String?
        let partialJSON: String?
        let stopReason: String?

        enum CodingKeys: String, CodingKey {
            case type, text, thinking
            case partialJSON = "partial_json"
            case stopReason = "stop_reason"
        }
    }

    struct ContentBlock: Decodable {
        let type: String?
        let id: String?
        let name: String?
    }

    struct Usage: Decodable {
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadInputTokens: Int?
        let cacheCreationInputTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
        }
    }

    struct Message: Decodable { let usage: Usage? }
    struct ErrorBody: Decodable {
        let type: String?
        let message: String?
    }

    let type: String
    let index: Int?
    let delta: Delta?
    let contentBlock: ContentBlock?
    let usage: Usage?
    let message: Message?
    let error: ErrorBody?

    enum CodingKeys: String, CodingKey {
        case type, index, delta, usage, message, error
        case contentBlock = "content_block"
    }
}
