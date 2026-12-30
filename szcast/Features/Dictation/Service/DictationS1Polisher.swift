import Foundation
import OSLog

final class DictationS1Polisher: Sendable {
    struct PolishMetrics: Sendable, Equatable {
        var bootMs: Double = 0
        var cacheN: Int?
        var promptN: Int?
        var decodeMs: Double?
        var tokens: Int?
        var rejected: Bool = false

        mutating func merge(_ other: PolishMetrics) {
            bootMs += other.bootMs
            if let value = other.cacheN { cacheN = (cacheN ?? 0) + value }
            if let value = other.promptN { promptN = (promptN ?? 0) + value }
            if let value = other.decodeMs { decodeMs = (decodeMs ?? 0) + value }
            if let value = other.tokens { tokens = (tokens ?? 0) + value }
            rejected = rejected || other.rejected
        }
    }

    struct PolishOutput: Sendable, Equatable {
        let text: String?
        let metrics: PolishMetrics
    }

    typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let liveTimeoutSeconds: TimeInterval = 3.5
    static let maxPreDeletionWords = 150
    static let stopTokens = ["<|im_end|>", "<|end|>", "<|endoftext|>", "</transcript>"]

    static func maxTokens(forWordCount words: Int) -> Int {
        max(24, min(1024, Int(Double(max(0, words)) * 2.4) + 16))
    }

    private let transport: HTTPTransport?

    init(transport: HTTPTransport? = nil) {
        self.transport = transport
    }

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationS1Polish")

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 10.0
        config.timeoutIntervalForResource = 30.0
        return URLSession(configuration: config)
    }()

    /// Clean, unquote, un-think, strip leaked control tokens, and capitalize polished output.
    static func cleanOutput(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("<|") {
            trimmed = trimmed.replacingOccurrences(of: #"<\|[^|>\n]{1,64}\|>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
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
        await polishCheckedWithMetrics(
            transcript,
            settings: settings,
            vocabularyTerms: vocabularyTerms,
            endpointURL: endpointURL,
            model: model
        ).text
    }

    func polishCheckedWithMetrics(
        _ transcript: String,
        settings: DictationS1Settings,
        vocabularyTerms: [String] = [],
        endpointURL: URL? = nil,
        model: String = "s1-mini",
        timeoutSeconds: TimeInterval = DictationS1Polisher.liveTimeoutSeconds
    ) async -> PolishOutput {
        guard settings.enabled, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return PolishOutput(text: nil, metrics: PolishMetrics())
        }

        let resolvedModel = endpointURL == nil ? DictationLlamaServerManager.activeTextModel().rawValue : model
        let isS1 = Self.isS1Mini(resolvedModel)
        let transcriptWordCount = transcript.split(whereSeparator: \.isWhitespace).count
        // Skip S1 on long dictations before deletion/rewrite risk or runaway decode latency (D-P1-01).
        if isS1 && transcriptWordCount > Self.maxPreDeletionWords {
            return PolishOutput(text: nil, metrics: PolishMetrics())
        }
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
        let effectiveSystemPrompt = settings.effectiveSystemPrompt(for: transcript, isS1Mini: isS1)

        // Custom endpoint (e.g. for testing) — single attempt bounded by hard timeout, 0 restarts.
        if let customEndpoint = endpointURL {
            let chatEndpoint = customEndpoint.path.hasSuffix("/v1/chat/completions")
                ? customEndpoint
                : customEndpoint.appendingPathComponent("v1/chat/completions")
            let output = await Self.runWithinTimeout(seconds: timeoutSeconds) { [self] in
                try? await self.sendChatRequestWithMetrics(
                    model: model,
                    systemPrompt: effectiveSystemPrompt,
                    userMessage: userMessage,
                    transcriptWordCount: transcriptWordCount,
                    endpointURL: chatEndpoint,
                    timeoutSeconds: timeoutSeconds
                )
            }
            return output ?? PolishOutput(text: nil, metrics: PolishMetrics())
        }

        // Direct local GGUF via managed llama-server — never restart on length/empty/timeout (D-P1-01).
        guard DictationLlamaServerManager.isModelAvailable && DictationLlamaServerManager.isBinaryAvailable else {
            return PolishOutput(text: nil, metrics: PolishMetrics())
        }

        await DictationLlamaServerManager.shared.cancelPendingPrewarm()
        let bounded = await Self.runWithinTimeout(seconds: timeoutSeconds) { [self] in
            var metrics = PolishMetrics()
            let bootStart = ContinuousClock.now
            guard let llamaServerURL = try? await DictationLlamaServerManager.shared.ensureRunning(
                idleRelease: settings.idleRelease
            ) else {
                metrics.bootMs += Self.milliseconds(since: bootStart)
                return PolishOutput(text: nil, metrics: metrics)
            }
            metrics.bootMs += Self.milliseconds(since: bootStart)
            let chatEndpoint = llamaServerURL.appendingPathComponent("v1/chat/completions")
            if let attempt = try? await self.sendChatRequestWithMetrics(
                model: resolvedModel,
                systemPrompt: effectiveSystemPrompt,
                userMessage: userMessage,
                transcriptWordCount: transcriptWordCount,
                endpointURL: chatEndpoint,
                timeoutSeconds: timeoutSeconds
            ) {
                metrics.merge(attempt.metrics)
                return PolishOutput(text: attempt.text, metrics: metrics)
            }
            return PolishOutput(text: nil, metrics: metrics)
        }
        return bounded ?? PolishOutput(text: nil, metrics: PolishMetrics())
    }

    private static func runWithinTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        guard seconds > 0 else { return await operation() }
        return await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(max(1, Int((seconds * 1000).rounded()))))
                return nil
            }
            let first = await group.next().flatMap { $0 }
            group.cancelAll()
            return first
        }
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

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
    }

    private func sendChatRequest(
        model: String,
        systemPrompt: String,
        userMessage: String,
        transcriptWordCount: Int,
        endpointURL: URL
    ) async throws -> String? {
        try await sendChatRequestWithMetrics(
            model: model,
            systemPrompt: systemPrompt,
            userMessage: userMessage,
            transcriptWordCount: transcriptWordCount,
            endpointURL: endpointURL
        ).text
    }

    private func sendChatRequestWithMetrics(
        model: String,
        systemPrompt: String,
        userMessage: String,
        transcriptWordCount: Int,
        endpointURL: URL,
        timeoutSeconds: TimeInterval = DictationS1Polisher.liveTimeoutSeconds
    ) async throws -> PolishOutput {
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
            let stop: [String]?
        }

        struct ResponseBody: Decodable {
            struct Choice: Decodable {
                struct Msg: Decodable {
                    let content: String
                }
                let message: Msg
                let finish_reason: String?
            }
            struct Timings: Decodable {
                let cache_n: Int?
                let prompt_n: Int?
                let predicted_n: Int?
                let predicted_ms: Double?
            }
            let choices: [Choice]
            let timings: Timings?
        }

        let cap = Self.maxTokens(forWordCount: transcriptWordCount)
        let body = RequestBody(
            model: model,
            messages: [
                Message(role: "system", content: systemPrompt),
                Message(role: "user", content: userMessage)
            ],
            temperature: 0.0,
            stream: false,
            max_tokens: cap,
            stop: Self.stopTokens
        )

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("keep-alive", forHTTPHeaderField: "Connection")
        request.timeoutInterval = timeoutSeconds
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response): (Data, URLResponse)
        if let transport {
            (data, response) = try await transport(request)
        } else {
            (data, response) = try await Self.session.data(for: request)
        }
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            return PolishOutput(text: nil, metrics: PolishMetrics())
        }

        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        var metrics = PolishMetrics(
            cacheN: decoded.timings?.cache_n,
            promptN: decoded.timings?.prompt_n,
            decodeMs: decoded.timings?.predicted_ms,
            tokens: decoded.timings?.predicted_n
        )
        guard let choice = decoded.choices.first else {
            return PolishOutput(text: nil, metrics: metrics)
        }
        if choice.finish_reason?.lowercased() == "length" {
            metrics.rejected = true
            Self.logger.warning("Local GGUF cleanup truncated at max_tokens (\(cap)); rejecting partial output")
            return PolishOutput(text: nil, metrics: metrics)
        }
        guard !choice.message.content.isEmpty else {
            return PolishOutput(text: nil, metrics: metrics)
        }
        return PolishOutput(text: Self.cleanOutput(choice.message.content), metrics: metrics)
    }
}
