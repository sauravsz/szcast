import Foundation
import OSLog

actor GroqPolishService {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "GroqPolish")
    private static let endpoint = URL(string: "https://api.groq.com/openai/v1/chat/completions")!
    private nonisolated static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
    private let transport: Transport

    init(transport: @escaping Transport = { try await GroqPolishService.ephemeralSession.data(for: $0) }) {
        self.transport = transport
    }

    enum GroqPolishError: LocalizedError {
        case missingAPIKey
        case emptyTranscript
        case invalidResponse(Int, String)
        case decodingFailed

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return String(localized: "Groq API key not set in Dictation Settings.")
            case .emptyTranscript:
                return String(localized: "Transcript is empty.")
            case .invalidResponse(let code, let msg):
                return String(localized: "Groq API error (\(code)): \(msg)")
            case .decodingFailed:
                return String(localized: "Failed to decode Groq polish response.")
            }
        }
    }

    /// Clean, normalize, and format speech transcript via Groq (`qwen/qwen3.8-27b`, non-streaming, 15s timeout).
    /// Benchmarked against `openai/gpt-oss-120b` and `openai/gpt-oss-20b` on 7 matched fixtures
    /// (`qwen/qwen3.8-27b` with `reasoning_effort: "none"`: 337.7 ms p50 / 24.9 avg out tok vs 664.7 ms / 57.9).
    func polish(
        _ transcript: String,
        apiKey: String,
        settings: DictationS1Settings,
        vocabularyTerms: [String] = [],
        model: String = "qwen/qwen3.8-27b",
        canShareVocabulary: (@Sendable () async -> Bool)? = nil
    ) async throws -> String {
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTranscript.isEmpty else {
            return transcript
        }

        let allowedTerms: [String]
        if !vocabularyTerms.isEmpty {
            allowedTerms = await (canShareVocabulary?() ?? true) ? vocabularyTerms : []
        } else {
            allowedTerms = []
        }
        let isS1 = DictationS1Polisher.isS1Mini(model)
        let userMessage = DictationS1Settings.normalizedUserMessage(
            controlLine: settings.controlLine,
            transcript: trimmedTranscript,
            vocabularyTerms: allowedTerms,
            isS1Mini: isS1
        )
        let transcriptWordCount = trimmedTranscript.split(separator: " ").count
        let cap = max(1024, min(4096, transcriptWordCount * 4 + 512))

        let output = try await sendChatCompletion(
            systemPrompt: settings.effectiveSystemPrompt(for: trimmedTranscript, isS1Mini: isS1),
            userMessage: userMessage,
            apiKey: apiKey,
            model: model,
            temperature: 0.0,
            maxTokens: cap
        )
        return DictationS1Polisher.cleanOutput(output) ?? trimmedTranscript
    }

    /// Rewrites selected text according to voice command instructions via Groq.
    func transform(
        text: String,
        instruction: String,
        apiKey: String,
        model: String = "qwen/qwen3.8-27b"
    ) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }

        let systemPrompt = """
            You are a precise voice-directed text editing assistant. Apply the user's spoken \
            instruction to the provided text. Output ONLY the resulting edited text directly. \
            Do not include introductory notes, conversational commentary, conversational filler, \
            quotes, or markdown code block fences unless specifically requested by the instruction.
            """
        let userMessage = "Instruction: \(instruction)\n\nOriginal Text:\n\(trimmed)"
        let wordCount = trimmed.split(separator: " ").count + instruction.split(separator: " ").count
        let cap = max(1024, min(4096, wordCount * 4 + 512))

        let output = try await sendChatCompletion(
            systemPrompt: systemPrompt,
            userMessage: userMessage,
            apiKey: apiKey,
            model: model,
            temperature: 0.1,
            maxTokens: cap
        )
        return DictationS1Polisher.cleanOutput(output) ?? trimmed
    }

    static func reasoningEffort(for model: String) -> String? {
        AIConnection.groqCleanupReasoningEffort(for: model)
    }

    private func sendChatCompletion(
        systemPrompt: String,
        userMessage: String,
        apiKey: String,
        model: String,
        temperature: Double,
        maxTokens: Int
    ) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw GroqPolishError.missingAPIKey
        }

        struct Message: Encodable {
            let role: String
            let content: String
        }

        struct RequestBody: Encodable {
            let model: String
            let messages: [Message]
            let temperature: Double
            let max_tokens: Int
            let stream: Bool
            let reasoning_effort: String?
        }

        struct ResponseBody: Decodable {
            struct Choice: Decodable {
                struct Msg: Decodable {
                    let content: String?
                }
                let message: Msg
            }
            let choices: [Choice]
        }

        let body = RequestBody(
            model: model,
            messages: [
                Message(role: "system", content: systemPrompt),
                Message(role: "user", content: userMessage)
            ],
            temperature: temperature,
            max_tokens: maxTokens,
            stream: false,
            reasoning_effort: Self.reasoningEffort(for: model)
        )

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15.0
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw GroqPolishError.decodingFailed
        }
        guard (200...299).contains(http.statusCode) else {
            let errorMessage = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            Self.logger.error("Groq polish failed (\(http.statusCode)): \(errorMessage)")
            throw GroqPolishError.invalidResponse(http.statusCode, errorMessage)
        }

        guard let decoded = try? JSONDecoder().decode(ResponseBody.self, from: data),
              let output = decoded.choices.first?.message.content,
              !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let rawBody = String(data: data, encoding: .utf8) ?? "<binary>"
            Self.logger.error("Groq polish decode/empty failure for \(model): \(rawBody)")
            throw GroqPolishError.decodingFailed
        }
        return output
    }
}
