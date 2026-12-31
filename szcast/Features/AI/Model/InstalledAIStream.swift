import Foundation

struct InstalledAIStreamFrame: Equatable, Sendable {
    var events: [AIStreamEvent] = []
    var sessionID: String?
    var error: String?
    var completed = false
}

enum InstalledAIStreamDecoder {
    static func decode(
        _ data: Data, kind: InstalledAIKind
    ) -> InstalledAIStreamFrame {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = object["type"] as? String
        else { return InstalledAIStreamFrame() }
        switch kind {
        case .openCode: return openCode(object, type: type)
        case .claude: return claude(object, type: type)
        case .cursor: return cursor(object, type: type)
        case .grok: return grok(object, type: type)
        case .pi: return pi(object, type: type)
        case .codex: return InstalledAIStreamFrame()
        }
    }

    /// No line closes the stream: the runner takes a clean exit as the finish.
    private static func pi(_ object: [String: Any], type: String) -> InstalledAIStreamFrame {
        var frame = InstalledAIStreamFrame()
        switch type {
        case "message_update":
            guard let event = object["assistantMessageEvent"] as? [String: Any],
                let eventType = event["type"] as? String
            else { return frame }
            let delta = event["delta"] as? String ?? ""
            switch eventType {
            case "text_delta":
                if !delta.isEmpty { frame.events = [.text(delta)] }
            case "thinking_delta":
                frame.events = delta.isEmpty ? [.thinking] : [.thinking, .reasoning(delta)]
            default:
                break
            }
        case "message_end", "turn_end":
            guard let msg = object["message"] as? [String: Any] else { return frame }
            let stopReason = msg["stopReason"] as? String
            if stopReason == "error" || stopReason == "aborted" {
                frame.error = (msg["errorMessage"] as? String)
                    ?? String(localized: "Pi could not finish the response.")
            }
        case "agent_end":
            frame.completed = true
        case "error":
            frame.error = message(in: object) ?? String(localized: "Pi could not finish the response.")
        default:
            break
        }
        return frame
    }

    private static func openCode(
        _ object: [String: Any], type: String
    ) -> InstalledAIStreamFrame {
        var frame = InstalledAIStreamFrame()
        if let sessionID = object["sessionID"] as? String, !sessionID.isEmpty {
            frame.sessionID = sessionID
        }
        let part = object["part"] as? [String: Any]
        let text = part?["text"] as? String ?? ""
        switch type {
        case "step_start":
            frame.events = [.thinking]
        case "reasoning":
            if !text.isEmpty { frame.events = [.reasoning("\n\n" + text)] }
        case "text":
            if !text.isEmpty { frame.events = [.text(text)] }
        case "step_finish":
            if let tokens = part?["tokens"] as? [String: Any] {
                frame.events = [.usage(openCodeUsage(tokens, cost: part?["cost"]))]
            }
        case "error":
            frame.error =
                message(in: object) ?? String(localized: "OpenCode could not finish the response.")
        default:
            break
        }
        return frame
    }

    /// OpenCode counts reasoning beside `output`, where `AIUsage` counts it inside.
    private static func openCodeUsage(_ tokens: [String: Any], cost: Any?) -> AIUsage {
        let cache = tokens["cache"] as? [String: Any]
        let cached = [cache?["read"], cache?["write"]].compactMap(integer).reduce(0, +)
        let reasoning = integer(tokens["reasoning"]) ?? 0
        let costUSD = (cost as? NSNumber)?.doubleValue ?? 0
        return AIUsage(
            inputTokens: integer(tokens["input"]),
            outputTokens: integer(tokens["output"]).map { $0 + reasoning },
            cachedInputTokens: cached > 0 ? cached : nil,
            reasoningTokens: reasoning > 0 ? reasoning : nil,
            costUSD: costUSD > 0 ? costUSD : nil)
    }

    private static func claude(
        _ object: [String: Any], type: String
    ) -> InstalledAIStreamFrame {
        var frame = InstalledAIStreamFrame()
        // Summaries arrive as several thinking blocks; a break keeps them from running together.
        if type == "stream_event", let event = object["event"] as? [String: Any],
            event["type"] as? String == "content_block_start",
            (event["content_block"] as? [String: Any])?["type"] as? String == "thinking"
        {
            frame.events = [.thinking, .reasoning("\n\n")]
            return frame
        }
        if type == "stream_event", let event = object["event"] as? [String: Any],
            let delta = event["delta"] as? [String: Any]
        {
            switch delta["type"] as? String {
            case "text_delta":
                if let text = delta["text"] as? String, !text.isEmpty {
                    frame.events = [.text(text)]
                }
            case "thinking_delta":
                let thinking = delta["thinking"] as? String ?? ""
                frame.events = thinking.isEmpty ? [.thinking] : [.thinking, .reasoning(thinking)]
            default:
                break
            }
            return frame
        }
        guard type == "result" else { return frame }
        if object["is_error"] as? Bool == true {
            frame.error =
                object["result"] as? String
                ?? String(localized: "Claude could not finish the response.")
            return frame
        }
        if let usage = object["usage"] as? [String: Any] {
            frame.events.append(.usage(claudeUsage(usage, result: object)))
        }
        frame.completed = true
        return frame
    }

    /// Cached prompt tokens sit outside `input_tokens`, and only `modelUsage` names the window.
    private static func claudeUsage(_ usage: [String: Any], result: [String: Any]) -> AIUsage {
        let cached = [usage["cache_read_input_tokens"], usage["cache_creation_input_tokens"]]
            .compactMap(integer)
        let details = usage["output_tokens_details"] as? [String: Any]
        // A side model (Haiku) may share the turn; the conversation's read the largest prompt.
        let model = (result["modelUsage"] as? [String: Any])?.values
            .compactMap { $0 as? [String: Any] }
            .max { rank($0) < rank($1) }
        return AIUsage(
            inputTokens: integer(usage["input_tokens"]),
            outputTokens: integer(usage["output_tokens"]),
            cachedInputTokens: cached.isEmpty ? nil : cached.reduce(0, +),
            reasoningTokens: integer(details?["thinking_tokens"]),
            contextWindow: integer(model?["contextWindow"]),
            costUSD: (result["total_cost_usd"] as? NSNumber)?.doubleValue)
    }

    private static func rank(_ model: [String: Any]) -> (prompt: Int, window: Int) {
        let prompt = ["inputTokens", "cacheReadInputTokens", "cacheCreationInputTokens"]
            .compactMap { integer(model[$0]) }.reduce(0, +)
        return (prompt, integer(model["contextWindow"]) ?? 0)
    }

    /// Grok's error result omits `result` and names the cause in `errors`.
    private static func grok(
        _ object: [String: Any], type: String
    ) -> InstalledAIStreamFrame {
        var frame = claude(object, type: type)
        if let sessionID = object["session_id"] as? String, !sessionID.isEmpty {
            frame.sessionID = sessionID
        }
        if type == "result", object["is_error"] as? Bool == true {
            frame.error = grokFailure(object)
        }
        return frame
    }

    private static func grokFailure(_ object: [String: Any]) -> String {
        if let errors = object["errors"] as? [Any] {
            let lines = errors.compactMap { item -> String? in
                guard let text = item as? String else { return nil }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if !lines.isEmpty { return lines.joined(separator: "\n") }
        }
        if let result = object["result"] as? String {
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return String(localized: "Grok could not finish the response.")
    }

    private static func cursor(
        _ object: [String: Any], type: String
    ) -> InstalledAIStreamFrame {
        var frame = InstalledAIStreamFrame()
        if let sessionID = object["session_id"] as? String, !sessionID.isEmpty {
            frame.sessionID = sessionID
        }
        switch type {
        case "assistant":
            // Live deltas carry timestamp_ms; buffered flushes omit it or carry model_call_id.
            guard object["timestamp_ms"] != nil, object["model_call_id"] == nil else {
                return frame
            }
            if let text = assistantText(in: object), !text.isEmpty {
                frame.events = [.text(text)]
            }
        case "result":
            if object["is_error"] as? Bool == true
                || (object["subtype"] as? String) == "error"
            {
                frame.error =
                    (object["result"] as? String)
                    ?? message(in: object)
                    ?? String(localized: "Cursor could not finish the response.")
                return frame
            }
            frame.completed = true
        default:
            break
        }
        return frame
    }

    private static func assistantText(in object: [String: Any]) -> String? {
        guard let message = object["message"] as? [String: Any],
            let content = message["content"] as? [[String: Any]]
        else { return nil }
        let parts = content.compactMap { part -> String? in
            guard (part["type"] as? String) == "text" || part["type"] == nil else { return nil }
            return part["text"] as? String
        }
        let text = parts.joined()
        return text.isEmpty ? nil : text
    }

    private static func integer(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private static func message(in object: [String: Any]) -> String? {
        if let message = object["message"] as? String { return message }
        if let error = object["error"] as? [String: Any] {
            return error["message"] as? String
        }
        return nil
    }
}
