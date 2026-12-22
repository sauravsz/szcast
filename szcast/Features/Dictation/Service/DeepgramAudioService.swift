import Foundation
import OSLog
import Synchronization

actor DeepgramAudioService {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DeepgramAudio")
    private static let endpoint = "https://api.deepgram.com/v1/listen"
    nonisolated static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
    private let transport: Transport

    init(transport: @escaping Transport = { try await DeepgramAudioService.ephemeralSession.data(for: $0) }) {
        self.transport = transport
    }

    enum DeepgramAudioError: LocalizedError {
        case missingAPIKey
        case emptyAudio
        case invalidURL
        case invalidResponse(Int, String)
        case decodingFailed

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return String(localized: "Deepgram API key not set in Dictation Model Library.")
            case .emptyAudio:
                return String(localized: "No speech audio recorded.")
            case .invalidURL:
                return String(localized: "Failed to build Deepgram transcription URL.")
            case .invalidResponse(let code, let msg):
                return String(localized: "Deepgram API error (\(code)): \(msg)")
            case .decodingFailed:
                return String(localized: "Failed to decode Deepgram transcription response.")
            }
        }
    }

    /// Transcribes 16kHz mono Float samples via Deepgram's `/v1/listen` REST API.
    func transcribe(
        samples: [Float],
        apiKey: String,
        model: String = "nova-3",
        language: String? = nil,
        keyterms: [String] = [],
        canShareVocabulary: (@Sendable () async -> Bool)? = nil
    ) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw DeepgramAudioError.missingAPIKey
        }
        guard !samples.isEmpty else {
            throw DeepgramAudioError.emptyAudio
        }

        guard var components = URLComponents(string: Self.endpoint) else {
            throw DeepgramAudioError.invalidURL
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "model", value: model),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true")
        ]
        if let langCode = DictationLanguage.isoCode(for: language) {
            items.append(URLQueryItem(name: "language", value: langCode))
        } else {
            items.append(URLQueryItem(name: "detect_language", value: "true"))
        }

        if !keyterms.isEmpty, await (canShareVocabulary?() ?? true) {
            let termParam = model.hasPrefix("nova-3") ? "keyterm" : "keywords"
            for term in keyterms.prefix(25) {
                let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    items.append(URLQueryItem(name: termParam, value: trimmed))
                }
            }
        }
        components.queryItems = items

        guard let url = components.url else {
            throw DeepgramAudioError.invalidURL
        }

        let wavData = DictationWAVEncoder.encodePCM16(samples: samples, sampleRate: 16000)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30.0
        request.httpBody = wavData

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw DeepgramAudioError.decodingFailed
        }

        guard (200...299).contains(http.statusCode) else {
            let message = Self.parseErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
            Self.logger.error("Deepgram transcription failed (\(http.statusCode)): \(message)")
            throw DeepgramAudioError.invalidResponse(http.statusCode, message)
        }

        struct ListenResponse: Decodable {
            struct Results: Decodable {
                struct Channel: Decodable {
                    struct Alternative: Decodable {
                        let transcript: String?
                    }
                    let alternatives: [Alternative]?
                }
                let channels: [Channel]?
            }
            let results: Results?
        }

        guard let decoded = try? JSONDecoder().decode(ListenResponse.self, from: data) else {
            throw DeepgramAudioError.decodingFailed
        }

        let transcript = decoded.results?.channels?.first?.alternatives?.first?.transcript ?? ""
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseErrorMessage(from data: Data) -> String? {
        struct ErrorPayload: Decodable {
            let err_msg: String?
            let message: String?
            let error: String?
        }
        if let parsed = try? JSONDecoder().decode(ErrorPayload.self, from: data) {
            return parsed.err_msg ?? parsed.message ?? parsed.error
        }
        return String(data: data, encoding: .utf8)
    }

    /// Builds a `wss://api.deepgram.com/v1/listen` URL for live linear16 PCM streaming.
    static func streamingURL(
        model: String = "nova-3",
        language: String? = nil,
        keyterms: [String] = []
    ) -> URL? {
        guard var components = URLComponents(string: "wss://api.deepgram.com/v1/listen") else {
            return nil
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "model", value: model),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "interim_results", value: "false")
        ]
        if let langCode = DictationLanguage.isoCode(for: language) {
            items.append(URLQueryItem(name: "language", value: langCode))
        } else {
            items.append(URLQueryItem(name: "detect_language", value: "true"))
        }
        let termParam = model.hasPrefix("nova-3") ? "keyterm" : "keywords"
        for term in keyterms.prefix(25) {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                items.append(URLQueryItem(name: termParam, value: trimmed))
            }
        }
        components.queryItems = items
        return components.url
    }
}

/// Persistent Deepgram WebSocket client streaming live PCM16 frames during capture.
actor DeepgramStreamingSession {
    enum StreamMessage: Sendable {
        case string(String)
        case data(Data)
        case other
    }

    struct StreamSocket: Sendable {
        let resume: @Sendable () -> Void
        let sendData: @Sendable (Data, @escaping @Sendable ((any Error)?) -> Void) -> Void
        let sendText: @Sendable (String) async throws -> Void
        let receive: @Sendable () async throws -> StreamMessage
        let cancel: @Sendable (URLSessionWebSocketTask.CloseCode, Data?) -> Void
    }

    typealias SocketFactory = @Sendable (URLRequest) -> StreamSocket

    private final class WebSocketBox: @unchecked Sendable {
        // URLSessionWebSocketTask operations are thread-safe per Apple Foundation documentation.
        let task: URLSessionWebSocketTask
        init(_ task: URLSessionWebSocketTask) { self.task = task }
    }

    private static let liveSocketFactory: SocketFactory = { request in
        let box = WebSocketBox(DeepgramAudioService.ephemeralSession.webSocketTask(with: request))
        return StreamSocket(
            resume: { box.task.resume() },
            sendData: { data, completion in box.task.send(.data(data), completionHandler: completion) },
            sendText: { text in try await box.task.send(.string(text)) },
            receive: {
                switch try await box.task.receive() {
                case .string(let text): return .string(text)
                case .data(let data): return .data(data)
                @unknown default: return .other
                }
            },
            cancel: { code, reason in box.task.cancel(with: code, reason: reason) }
        )
    }

    private final class SendFailureFlag: Sendable {
        private let failed = Mutex(false)
        func markFailed() { failed.withLock { $0 = true } }
        var isFailed: Bool { failed.withLock { $0 } }
    }

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DeepgramStream")
    private static let maxPendingBytes = 160_000 // ~5s of 16 kHz mono PCM16 pre-connect buffer
    private let socketFactory: SocketFactory
    private var task: StreamSocket?
    private var receiveTask: Task<Void, Never>?
    private var transcripts: [String] = []
    private var failed = false
    private var sendFailure = SendFailureFlag()
    private var started = false
    private var closed = false
    private var isFinishing = false
    private var receivedSummary = false
    private var sampleCount = 0
    private var pendingFrames: [Data] = []
    private var pendingBytes = 0
    private var droppedEarlyAudio = false

    init(socketFactory: @escaping SocketFactory = DeepgramStreamingSession.liveSocketFactory) {
        self.socketFactory = socketFactory
    }

    func start(
        apiKey: String,
        model: String,
        language: String?,
        keyterms: [String],
        canShareKeyterms: (@Sendable () async -> Bool)? = nil
    ) async {
        guard !closed else { return }
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            cancelPendingStartup()
            return
        }
        let allowedKeyterms: [String]
        if !keyterms.isEmpty {
            let permitted = await (canShareKeyterms?() ?? true)
            guard !closed else { return }
            allowedKeyterms = permitted ? keyterms : []
        } else {
            allowedKeyterms = []
        }
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(.normalClosure, nil)
        task = nil
        guard let url = DeepgramAudioService.streamingURL(model: model, language: language, keyterms: allowedKeyterms) else {
            cancelPendingStartup()
            return
        }
        var request = URLRequest(url: url)
        request.setValue("Token \(cleanKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        let ws = socketFactory(request)
        self.task = ws
        self.failed = false
        let socketFailure = SendFailureFlag()
        self.sendFailure = socketFailure
        self.started = true
        self.isFinishing = false
        self.receivedSummary = false
        self.transcripts = []
        ws.resume()

        for frame in pendingFrames {
            ws.sendData(frame) { error in
                if error != nil {
                    socketFailure.markFailed()
                }
            }
        }
        pendingFrames.removeAll(keepingCapacity: false)
        pendingBytes = 0

        self.receiveTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    switch message {
                    case .string(let text):
                        if await self.handleMessageText(text) { return }
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8),
                            await self.handleMessageText(text) { return }
                    case .other:
                        break
                    }
                } catch {
                    await self.handleReceiveCompletion()
                    break
                }
            }
        }
    }

    private func cancelPendingStartup() {
        failed = true
        pendingFrames.removeAll(keepingCapacity: false)
        pendingBytes = 0
    }

    private static func pcm16Data(from samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            var pcm16 = Int16(clamped * 32_767.0).littleEndian
            withUnsafeBytes(of: &pcm16) { data.append(contentsOf: $0) }
        }
        return data
    }

    func sendPCM(_ samples: [Float]) {
        guard !closed, !failed, !sendFailure.isFailed, !isFinishing, !samples.isEmpty else { return }
        sampleCount += samples.count
        let data = Self.pcm16Data(from: samples)
        if !started {
            guard !droppedEarlyAudio else { return }
            if pendingBytes + data.count <= Self.maxPendingBytes {
                pendingFrames.append(data)
                pendingBytes += data.count
            } else {
                droppedEarlyAudio = true
                pendingFrames.removeAll(keepingCapacity: false)
                pendingBytes = 0
            }
            return
        }
        guard let task else {
            droppedEarlyAudio = true
            return
        }
        let socketFailure = self.sendFailure
        task.sendData(data) { error in
            if error != nil {
                socketFailure.markFailed()
            }
        }
    }

    func finish(expectedSamples: Int) async -> String? {
        guard !closed, !isFinishing else { return nil }
        defer { cancel() }
        guard !failed, !sendFailure.isFailed, !droppedEarlyAudio, sampleCount == expectedSamples,
              let ws = task, let reader = receiveTask else { return nil }
        isFinishing = true
        do {
            try await ws.sendText("{\"type\":\"CloseStream\"}")
        } catch {
            return nil
        }

        let completed = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await reader.value
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(1_500))
                return false
            }
            let first = await group.next() ?? false
            if !first {
                reader.cancel()
                ws.cancel(.goingAway, nil)
            }
            group.cancelAll()
            return first
        }

        // A final segment alone does not confirm the end of the recording.
        guard completed, receivedSummary, !failed, !sendFailure.isFailed, !closed, !Task.isCancelled else {
            return nil
        }
        return joinedTranscripts()
    }

    private func joinedTranscripts() -> String? {
        let out = transcripts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return out.isEmpty ? nil : out
    }

    func cancel() {
        closed = true
        isFinishing = false
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(.normalClosure, nil)
        task = nil
        started = false
        droppedEarlyAudio = false
        pendingFrames.removeAll(keepingCapacity: false)
        pendingBytes = 0
    }

    private func handleReceiveCompletion() {
        if !isFinishing {
            failed = true
        }
    }

    private func handleMessageText(_ json: String) -> Bool {
        struct StreamPayload: Decodable {
            let type: String?
            struct Channel: Decodable {
                struct Alternative: Decodable { let transcript: String? }
                let alternatives: [Alternative]?
            }
            let is_final: Bool?
            let channel: Channel?
        }
        guard let data = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(StreamPayload.self, from: data)
        else { return false }
        if isFinishing, payload.type == "Metadata" {
            receivedSummary = true
            return true
        }
        guard payload.is_final == true, let piece = payload.channel?.alternatives?.first?.transcript
        else { return false }
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { transcripts.append(trimmed) }
        return false
    }
}

/// Shared cloud STT dispatcher across live dictation, media ingest, and meeting notes.
enum DictationCloudSpeechService {
    static func hasAPIKey(
        for provider: DictationCloudSpeechProvider,
        groqAPIKey: String,
        deepgramAPIKey: String
    ) -> Bool {
        switch provider {
        case .groq:
            return !groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .deepgram:
            return !deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    static func missingKeyPrompt(for provider: DictationCloudSpeechProvider) -> String {
        switch provider {
        case .groq:
            return String(localized: "Set your Groq API key in Model Library first")
        case .deepgram:
            return String(localized: "Set your Deepgram API key in Model Library first")
        }
    }

    static func transcribe(
        provider: DictationCloudSpeechProvider,
        samples: [Float],
        groqAudio: GroqAudioService,
        deepgramAudio: DeepgramAudioService,
        groqAPIKey: String,
        deepgramAPIKey: String,
        groqModel: String,
        deepgramModel: String,
        language: String?,
        keyterms: [String] = [],
        groqPrompt: String? = nil,
        canShareVocabulary: (@Sendable () async -> Bool)? = nil
    ) async throws -> (text: String, modelID: String) {
        switch provider {
        case .groq:
            let text = try await groqAudio.transcribe(
                samples: samples,
                apiKey: groqAPIKey,
                model: groqModel,
                language: language,
                prompt: groqPrompt,
                canShareVocabulary: canShareVocabulary
            )
            return (text, groqModel)
        case .deepgram:
            let text = try await deepgramAudio.transcribe(
                samples: samples,
                apiKey: deepgramAPIKey,
                model: deepgramModel,
                language: language,
                keyterms: keyterms,
                canShareVocabulary: canShareVocabulary
            )
            return (text, deepgramModel)
        }
    }
}
