import Foundation
import OSLog

final class DictationS1Polisher: Sendable {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationS1Polish")

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 60.0
        config.timeoutIntervalForResource = 120.0
        return URLSession(configuration: config)
    }()

    /// Clean, unquote, un-think, and capitalize polished output.
    static func cleanOutput(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("<think>") {
            trimmed = trimmed.replacingOccurrences(of: #"(?s)<think>.*?(?:</think>|$)\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let closeThink = trimmed.range(of: "</think>", options: .caseInsensitive) {
            trimmed = String(trimmed[closeThink.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Strip echoed prompt wrapper tags if a compact model repeats them around cleaned output.
        if trimmed.hasPrefix("<transcript>") || trimmed.hasSuffix("</transcript>") {
            trimmed = trimmed
                .replacingOccurrences(of: #"^\s*<transcript>\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*</transcript>\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if trimmed.hasPrefix("```") {
            trimmed = trimmed.replacingOccurrences(of: #"^```[a-zA-Z]*\n?"#, with: "", options: .regularExpression)
            trimmed = trimmed.replacingOccurrences(of: #"\n?```$"#, with: "", options: .regularExpression)
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2) ||
           (trimmed.hasPrefix("“") && trimmed.hasSuffix("”") && trimmed.count >= 2) {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        trimmed = trimmed.replacingOccurrences(of: #"^\s+"#, with: "", options: .regularExpression)
        if let firstLetterIndex = trimmed.firstIndex(where: { $0.isLetter }) {
            trimmed.replaceSubrange(firstLetterIndex...firstLetterIndex, with: String(trimmed[firstLetterIndex]).uppercased())
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Check if model identifier corresponds to S1-mini.
    static func isS1Mini(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        let repository = "hf.co/superwhisper/s1-mini-gguf"
        return lower == repository || lower.hasPrefix(repository + ":") || lower.contains("s1-mini")
    }

    func polish(
        _ transcript: String,
        settings: DictationS1Settings,
        vocabularyTerms: [String] = [],
        endpointURL: URL? = nil,
        model: String = "s1-mini"
    ) async -> String {
        await polishChecked(
            transcript,
            settings: settings,
            vocabularyTerms: vocabularyTerms,
            endpointURL: endpointURL,
            model: model
        ) ?? transcript
    }

    func polishChecked(
        _ transcript: String,
        settings: DictationS1Settings,
        vocabularyTerms: [String] = [],
        endpointURL: URL? = nil,
        model: String = "s1-mini"
    ) async -> String? {
        guard settings.enabled, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let resolvedModel = endpointURL == nil ? DictationLlamaServerManager.activeTextModel().rawValue : model
        let isS1 = Self.isS1Mini(resolvedModel)
        let userMessage = isS1
            ? DictationS1Settings.normalizedUserMessage(
                controlLine: settings.controlLine,
                transcript: transcript,
                vocabularyTerms: vocabularyTerms,
                isS1Mini: true
            )
            : DictationS1Settings.wrappedTranscriptMessage(
                transcript: transcript,
                vocabularyTerms: vocabularyTerms
            )
        let transcriptWordCount = transcript.split(separator: " ").count
        let effectiveSystemPrompt = settings.effectiveSystemPrompt(for: transcript, isS1Mini: isS1)

        // Custom endpoint (e.g. for testing)
        if let customEndpoint = endpointURL {
            let chatEndpoint = customEndpoint.path.hasSuffix("/v1/chat/completions")
                ? customEndpoint
                : customEndpoint.appendingPathComponent("v1/chat/completions")
            return try? await sendChatRequest(
                model: model,
                systemPrompt: effectiveSystemPrompt,
                userMessage: userMessage,
                transcriptWordCount: transcriptWordCount,
                endpointURL: chatEndpoint
            )
        }

        // Direct local GGUF via embedded/managed llama-server
        guard DictationLlamaServerManager.isModelAvailable && DictationLlamaServerManager.isBinaryAvailable else {
            return nil
        }

        await DictationLlamaServerManager.shared.cancelPendingPrewarm()
        if let llamaServerURL = try? await DictationLlamaServerManager.shared.ensureRunning(idleRelease: settings.idleRelease) {
            let chatEndpoint = llamaServerURL.appendingPathComponent("v1/chat/completions")
            if let output = try? await sendChatRequest(
                model: resolvedModel,
                systemPrompt: effectiveSystemPrompt,
                userMessage: userMessage,
                transcriptWordCount: transcriptWordCount,
                endpointURL: chatEndpoint
            ) {
                return output
            } else if let retryURL = try? await DictationLlamaServerManager.shared.ensureRunning(
                idleRelease: settings.idleRelease,
                forceRestart: true
            ) {
                let retryEndpoint = retryURL.appendingPathComponent("v1/chat/completions")
                if let output = try? await sendChatRequest(
                    model: resolvedModel,
                    systemPrompt: effectiveSystemPrompt,
                    userMessage: userMessage,
                    transcriptWordCount: transcriptWordCount,
                    endpointURL: retryEndpoint
                ) {
                    return output
                }
            }
        }

        return nil
    }

    /// Transforms or rewrites text according to a voice command instruction (Command Mode & Transforms).
    func transform(
        text: String,
        instruction: String,
        settings: DictationS1Settings,
        endpointURL: URL? = nil,
        model: String = "s1-mini"
    ) async -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let systemPrompt =
            """
            You are a precise voice-directed text editing assistant. Apply the user's spoken instruction to the \
            provided text. Output ONLY the resulting edited text directly. Do not include introductory notes, \
            conversational commentary, conversational filler, quotes, or markdown code block fences unless \
            specifically requested by the instruction.
            """
        let userMessage = "Instruction: \(instruction)\n\nOriginal Text:\n\(text)"
        let wordCount = text.split(separator: " ").count + instruction.split(separator: " ").count

        if let customEndpoint = endpointURL {
            let chatEndpoint =
                customEndpoint.path.hasSuffix("/v1/chat/completions")
                ? customEndpoint : customEndpoint.appendingPathComponent("v1/chat/completions")
            if let output = try? await sendChatRequest(
                model: model,
                systemPrompt: systemPrompt,
                userMessage: userMessage,
                transcriptWordCount: wordCount,
                endpointURL: chatEndpoint
            ) {
                return output
            }
            return text
        }

        guard DictationLlamaServerManager.isModelAvailable && DictationLlamaServerManager.isBinaryAvailable else {
            return text
        }

        let activeModel = DictationLlamaServerManager.activeTextModel().rawValue
        if let llamaServerURL = try? await DictationLlamaServerManager.shared.ensureRunning(idleRelease: settings.idleRelease) {
            let chatEndpoint = llamaServerURL.appendingPathComponent("v1/chat/completions")
            if let output = try? await sendChatRequest(
                model: activeModel,
                systemPrompt: systemPrompt,
                userMessage: userMessage,
                transcriptWordCount: wordCount,
                endpointURL: chatEndpoint
            ) {
                return output
            }
        }

        return text
    }

    func generateCompletion(
        systemPrompt: String,
        userMessage: String,
        idleRelease: DictationIdleRelease
    ) async -> String? {
        guard DictationLlamaServerManager.isModelAvailable && DictationLlamaServerManager.isBinaryAvailable else {
            return nil
        }
        let activeModel = DictationLlamaServerManager.activeTextModel().rawValue
        let wordCount = max(80, userMessage.split(whereSeparator: \.isWhitespace).count)
        guard let llamaServerURL = try? await DictationLlamaServerManager.shared.ensureRunning(idleRelease: idleRelease) else {
            return nil
        }
        let chatEndpoint = llamaServerURL.appendingPathComponent("v1/chat/completions")
        return try? await sendChatRequest(
            model: activeModel,
            systemPrompt: systemPrompt,
            userMessage: userMessage,
            transcriptWordCount: wordCount,
            endpointURL: chatEndpoint
        )
    }

    private func sendChatRequest(
        model: String,
        systemPrompt: String,
        userMessage: String,
        transcriptWordCount: Int,
        endpointURL: URL
    ) async throws -> String? {
        struct Message: Encodable {
            let role: String
            let content: String
        }

        struct RequestBody: Encodable {
            let model: String
            let messages: [Message]
            let temperature: Double
            let stream: Bool
            let max_tokens: Int
        }

        struct ResponseBody: Decodable {
            struct Choice: Decodable {
                struct Msg: Decodable {
                    let content: String
                }
                let message: Msg
                let finish_reason: String?
            }
            let choices: [Choice]
        }

        let cap = max(256, min(2048, transcriptWordCount * 5 + 128))
        let body = RequestBody(
            model: model,
            messages: [
                Message(role: "system", content: systemPrompt),
                Message(role: "user", content: userMessage)
            ],
            temperature: 0.0,
            stream: false,
            max_tokens: cap
        )

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("keep-alive", forHTTPHeaderField: "Connection")
        request.timeoutInterval = max(25.0, Double(transcriptWordCount) * 0.15 + 20.0)
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await Self.session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            return nil
        }

        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        guard let choice = decoded.choices.first else { return nil }
        if choice.finish_reason?.lowercased() == "length" {
            Self.logger.warning("Local GGUF cleanup truncated at max_tokens (\(cap)); rejecting partial output")
            return nil
        }
        guard !choice.message.content.isEmpty else { return nil }
        return Self.cleanOutput(choice.message.content)
    }
}
