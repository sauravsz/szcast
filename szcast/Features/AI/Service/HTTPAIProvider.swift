import Foundation

struct HTTPAIProvider: AIProvider {
    private let configuration: AIHTTPConfiguration
    private let apiKey: String

    init(configuration: AIHTTPConfiguration, apiKey: String) {
        self.configuration = configuration
        self.apiKey = apiKey
    }

    func stream(_ request: AIRequest) -> AIProviderStream {
        AIProviderStream { continuation in
            // Detached on purpose: the byte loop and JSON decoding never touch the main actor.
            let task = Task.detached {
                let secrets = [apiKey] + configuration.headers.values
                do {
                    let urlRequest = try makeURLRequest(request)
                    let (bytes, response) = try await Self.sharedSession.bytes(for: urlRequest)
                    guard let response = response as? HTTPURLResponse else {
                        throw AIProviderError.responseFailed(
                            String(localized: "The provider returned an invalid HTTP response."))
                    }
                    guard response.statusCode == 200 else {
                        let body = await Self.body(of: bytes)
                        try Task.checkCancellation()
                        throw AIProviderError.responseFailed(
                            AIProviderFailure.description(
                                status: response.statusCode, body: body,
                                retryAfter: response.value(forHTTPHeaderField: "Retry-After"),
                                secrets: secrets))
                    }
                    var decoder = AIStreamDecoder(shape: configuration.shape, secrets: secrets)
                    var chunk = Data()
                    chunk.reserveCapacity(2_048)
                    var rawPrefix = Data()
                    rawPrefix.reserveCapacity(min(AIProviderFailure.bodyLimit, 2_048))
                    // Per line, not per 2 KB: a short reply must show before the stream closes.
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if rawPrefix.count < AIProviderFailure.bodyLimit {
                            rawPrefix.append(byte)
                        }
                        if chunk.count >= Self.maxLineBytes {
                            throw AIProviderError.malformedResponse
                        }
                        chunk.append(byte)
                        if byte == 0x0A {
                            for event in try decoder.feed(chunk) { continuation.yield(event) }
                            chunk.removeAll(keepingCapacity: true)
                            if decoder.isTerminal { break }
                        }
                    }
                    if !chunk.isEmpty, !decoder.isTerminal {
                        for event in try decoder.feed(chunk) { continuation.yield(event) }
                    }
                    if !decoder.isTerminal {
                        for event in try decoder.finish() { continuation.yield(event) }
                    }
                    guard decoder.isTerminal else {
                        if !decoder.hasDecodedPayload,
                            let message = Self.nonSSEErrorMessage(
                                in: rawPrefix,
                                contentType: response.value(forHTTPHeaderField: "Content-Type"),
                                secrets: secrets)
                        {
                            throw AIProviderError.responseFailed(message)
                        }
                        throw AIProviderError.responseFailed(
                            String(localized: "The connection closed before the response completed."))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as URLError {
                    continuation.finish(
                        throwing: AIProviderError.responseFailed(Self.networkMessage(error.code)))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func makeURLRequest(_ input: AIRequest) throws -> URLRequest {
        var request = URLRequest(url: configuration.endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = input.timeoutInterval ?? 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyAuthentication(to: &request)
        for (name, value) in configuration.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(
            withJSONObject: AIRequestBody.make(input, configuration: configuration))
        return request
    }

    /// Every route's credential and its own identifying headers; the body knows none of this.
    private func applyAuthentication(to request: inout URLRequest) {
        switch configuration.shape {
        case .openAICompatible, .openAIResponses:
            if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
            if configuration.provider == .gemini {
                request.setValue(Self.googleClientHeader, forHTTPHeaderField: "x-goog-api-client")
            } else if configuration.provider == .openRouter {
                request.setValue(Bundle.main.appDisplayName, forHTTPHeaderField: "X-OpenRouter-Title")
            }
        case .anthropic:
            if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
    }

    private static var googleClientHeader: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return "szcast-oai/\(version)"
    }

    /// Reused across requests for HTTP/2 and TLS keep-alive without cookies or disk/memory caching.
    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()

    /// A refusal's body comes with its headers; the status is never held longer than this for one.
    private static let bodyWait: Duration = .seconds(5)
    private static let maxLineBytes = 4 * 1_048_576

    private static func nonSSEErrorMessage(
        in prefix: Data, contentType: String?, secrets: [String]
    ) -> String? {
        let raw = decodeBoundedUTF8(prefix)
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let isJSONType = contentType?.localizedCaseInsensitiveContains("json") == true
        let looksLikeJSON = text.hasPrefix("{") || text.hasPrefix("[")
        guard isJSONType || looksLikeJSON else { return nil }
        let data = Data(text.utf8)
        if let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) {
            let said: String?
            if let dict = json as? [String: Any],
                dict["error"] == nil,
                dict["message"] == nil,
                dict["detail"] == nil,
                dict["msg"] == nil,
                dict["error_message"] == nil
            {
                said = nil
            } else {
                said = AIProviderFailure.providerMessage(in: data)
            }
            return AIProviderFailure.described(
                AIProviderFailure.stopped, said: said, secrets: secrets)
        }
        if looksLikeJSON {
            let said = AIProviderFailure.providerMessage(in: data)
            return AIProviderFailure.described(
                AIProviderFailure.stopped, said: said, secrets: secrets)
        }
        return nil
    }

    private static func decodeBoundedUTF8(_ data: Data) -> String {
        if let text = String(bytes: data, encoding: .utf8) { return text }
        for drop in 1...min(3, data.count) {
            if let text = String(bytes: data.dropLast(drop), encoding: .utf8) {
                return text
            }
        }
        return String(bytes: data, encoding: .isoLatin1) ?? ""
    }

    /// What arrived by the end, the cap or the wait; a broken-off body still leaves the status.
    private static func body(of bytes: URLSession.AsyncBytes) async -> Data {
        await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                var body = Data()
                var iterator = bytes.makeAsyncIterator()
                while body.count < AIProviderFailure.bodyLimit, let byte = try? await iterator.next() {
                    body.append(byte)
                }
                return body
            }
            group.addTask {
                try? await Task.sleep(for: bodyWait)
                return nil
            }
            var body = Data()
            // Whichever ends first stops the other; a reader stopped early hands over its part.
            for await read in group {
                if let read { body = read }
                group.cancelAll()
            }
            return body
        }
    }

    private static func networkMessage(_ code: URLError.Code) -> String {
        switch code {
        case .networkConnectionLost: return String(localized: "The network connection was lost.")
        case .notConnectedToInternet: return String(localized: "No internet connection.")
        case .timedOut: return String(localized: "The provider took too long to respond.")
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return String(localized: "The provider could not be reached.")
        default: return String(localized: "The network request failed.")
        }
    }
}
