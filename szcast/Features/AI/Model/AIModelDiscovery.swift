import Foundation

enum AIModelDiscovery {
    struct Model: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        /// `nil` when the catalog doesn't say; OpenRouter lists `text`, `image`, `file`, `audio`.
        var inputModalities: [String]? = nil
        var reasoningOptions: AIConnection.ReasoningOptions?
        var maxOutputTokens: Int?
        var supportsChatCompletions: Bool

        init(
            id: String, name: String, inputModalities: [String]? = nil,
            reasoningOptions: AIConnection.ReasoningOptions? = nil, maxOutputTokens: Int? = nil,
            supportsChatCompletions: Bool = true
        ) {
            self.id = id
            self.name = name
            self.inputModalities = inputModalities
            self.reasoningOptions = reasoningOptions
            self.maxOutputTokens = maxOutputTokens
            self.supportsChatCompletions = supportsChatCompletions
        }

        var acceptsImages: Bool? { inputModalities?.contains("image") }
    }

    struct Query: Sendable {
        enum ResponseShape: Sendable {
            case openAI
            case gemini
        }

        let request: URLRequest
        let responseShape: ResponseShape
    }

    enum DiscoveryError: LocalizedError, Equatable {
        case malformedResponse
        case rejectedKey
        case unavailable
        case unsupported

        var errorDescription: String? {
            switch self {
            case .malformedResponse:
                return String(localized: "The provider returned an unreadable model list.")
            case .rejectedKey:
                return String(localized: "The API key was rejected. Check it and try again.")
            case .unavailable:
                return String(localized: "The provider could not load models right now.")
            case .unsupported:
                return String(localized: "This endpoint does not expose a model list.")
            }
        }
    }

    static func query(
        provider: AIProviderKind, baseURL: URL, apiKey: String, appTitle: String,
        headers: [String: String] = [:]
    ) throws -> Query {
        let usesNativeGemini =
            provider == .gemini
            && baseURL.host() == URL(string: AIProviderKind.gemini.defaultBaseURL)?.host()
        guard
            let endpoint = catalogURL(
                provider: provider, baseURL: baseURL, usesNativeGemini: usesNativeGemini)
        else { throw DiscoveryError.unsupported }
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if provider == .anthropic {
            if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if usesNativeGemini {
            if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key") }
        } else if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if provider == .openRouter {
            request.setValue(appTitle, forHTTPHeaderField: "X-OpenRouter-Title")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return Query(request: request, responseShape: usesNativeGemini ? .gemini : .openAI)
    }

    static func decode(_ data: Data, shape: Query.ResponseShape) throws -> [Model] {
        switch shape {
        case .openAI:
            let response = try JSONDecoder().decode(OpenAIResponse.self, from: data)
            return normalized(
                response.data.map {
                    Model(
                        id: $0.id, name: $0.name ?? $0.displayName ?? $0.id,
                        inputModalities: $0.architecture?.inputModalities,
                        reasoningOptions: $0.reasoning.map {
                            AIConnection.ReasoningOptions(
                                efforts: $0.supportedEfforts ?? [],
                                defaultEffort: $0.defaultEffort)
                        }
                            ?? $0.capabilities?.effort.map {
                                AIConnection.ReasoningOptions(efforts: $0.levels, defaultEffort: nil)
                            },
                        maxOutputTokens: $0.maxTokens,
                        supportsChatCompletions: $0.supportedEndpoints.map {
                            $0.isEmpty || $0.contains("/chat/completions")
                        } ?? true)
                })
        case .gemini:
            let response = try JSONDecoder().decode(GeminiResponse.self, from: data)
            return normalized(
                response.models.compactMap { model in
                    guard model.supportedGenerationMethods?.contains("generateContent") == true else {
                        return nil
                    }
                    let id =
                        model.name.hasPrefix("models/")
                        ? String(model.name.dropFirst("models/".count)) : model.name
                    return Model(id: id, name: model.displayName ?? id)
                })
        }
    }

    struct SearchResults {
        let query: String
        let availableCount: Int
        let matches: [Model]
    }

    static func search(
        _ models: [Model], query: String, excluding: Set<String> = []
    ) -> SearchResults {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = models.filter { !excluding.contains($0.id) }
        guard !query.isEmpty else {
            return SearchResults(query: query, availableCount: available.count, matches: available)
        }
        let matches = available.enumerated()
            .filter {
                $0.element.id.localizedCaseInsensitiveContains(query)
                    || $0.element.name.localizedCaseInsensitiveContains(query)
            }
            .sorted {
                let left = searchRank($0.element, query: query)
                let right = searchRank($1.element, query: query)
                return left == right ? $0.offset < $1.offset : left < right
            }
            .map(\.element)
        return SearchResults(query: query, availableCount: available.count, matches: matches)
    }

    static func exactMatch(_ models: [Model], query: String) -> Model? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        // An ID outranks a display name, as in search, so Return adds the top row.
        return models.first { $0.id.caseInsensitiveCompare(query) == .orderedSame }
            ?? models.first { $0.name.caseInsensitiveCompare(query) == .orderedSame }
    }

    private static func catalogURL(
        provider: AIProviderKind, baseURL: URL, usesNativeGemini: Bool
    ) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var path = components.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == "/" { path = "" }
        if path.hasSuffix("/chat/completions") {
            path.removeLast("/chat/completions".count)
        } else if path.hasSuffix("/responses") {
            path.removeLast("/responses".count)
        } else if path.hasSuffix("/v1/messages") {
            path.removeLast("/v1/messages".count)
        } else if path.hasSuffix("/messages") {
            path.removeLast("/messages".count)
        }

        if usesNativeGemini {
            if path.hasSuffix("/openai") { path.removeLast("/openai".count) }
            components.path = path + "/models"
            var queryItems = components.queryItems ?? []
            queryItems.removeAll { $0.name == "pageSize" }
            queryItems.append(URLQueryItem(name: "pageSize", value: "1000"))
            components.queryItems = queryItems
        } else if provider == .anthropic {
            components.path = path + "/v1/models"
            var queryItems = components.queryItems ?? []
            queryItems.removeAll { $0.name == "limit" }
            queryItems.append(URLQueryItem(name: "limit", value: "1000"))
            components.queryItems = queryItems
        } else if provider == .openRouter {
            components.path = path + "/models/user"
        } else {
            components.path = path + "/models"
        }
        return components.url
    }

    private static func normalized(_ models: [Model]) -> [Model] {
        var seen = Set<String>()
        return models.compactMap { model in
            let id = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            let name = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return Model(
                id: id, name: name.isEmpty ? id : name,
                inputModalities: model.inputModalities,
                reasoningOptions: model.reasoningOptions, maxOutputTokens: model.maxOutputTokens,
                supportsChatCompletions: model.supportsChatCompletions)
        }
    }

    private static func searchRank(_ model: Model, query: String) -> Int {
        if model.id.compare(query, options: .caseInsensitive) == .orderedSame { return 0 }
        if model.name.compare(query, options: .caseInsensitive) == .orderedSame { return 1 }
        if model.id.range(of: query, options: [.caseInsensitive, .anchored]) != nil { return 2 }
        if model.name.range(of: query, options: [.caseInsensitive, .anchored]) != nil { return 3 }
        if model.id.localizedCaseInsensitiveContains(query) { return 4 }
        return 5
    }

    private struct OpenAIResponse: Decodable {
        struct Architecture: Decodable {
            let inputModalities: [String]?

            enum CodingKeys: String, CodingKey {
                case inputModalities = "input_modalities"
            }
        }

        struct Reasoning: Decodable {
            let supportedEfforts: [String]?
            let defaultEffort: String?

            enum CodingKeys: String, CodingKey {
                case supportedEfforts = "supported_efforts"
                case defaultEffort = "default_effort"
            }
        }

        struct Capabilities: Decodable {
            struct Effort: Decodable {
                private struct Level: CodingKey {
                    let stringValue: String
                    var intValue: Int? { nil }
                    init(stringValue: String) { self.stringValue = stringValue }
                    init?(intValue: Int) { nil }
                }

                private struct Support: Decodable {
                    let supported: Bool
                }

                let levels: [String]

                init(from decoder: Decoder) throws {
                    let container = try decoder.container(keyedBy: Level.self)
                    let supported = Set(
                        container.allKeys.filter {
                            (try? container.decode(Support.self, forKey: $0))?.supported == true
                        }.map(\.stringValue))
                    levels = AIConnection.ReasoningOptions.ladder.filter(supported.contains)
                }
            }

            let effort: Effort?
        }

        struct Model: Decodable {
            let id: String
            let name: String?
            let displayName: String?
            let architecture: Architecture?
            let reasoning: Reasoning?
            let capabilities: Capabilities?
            let maxTokens: Int?
            let supportedEndpoints: [String]?

            enum CodingKeys: String, CodingKey {
                case id, name, architecture, reasoning, capabilities
                case displayName = "display_name"
                case maxTokens = "max_tokens"
                case supportedEndpoints = "supported_endpoints"
            }

            // A shape we cannot read is dropped, never the entry.
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decode(String.self, forKey: .id)
                name = try? container.decodeIfPresent(String.self, forKey: .name)
                displayName = try? container.decodeIfPresent(String.self, forKey: .displayName)
                architecture = try? container.decodeIfPresent(Architecture.self, forKey: .architecture)
                reasoning = try? container.decodeIfPresent(Reasoning.self, forKey: .reasoning)
                capabilities = try? container.decodeIfPresent(Capabilities.self, forKey: .capabilities)
                maxTokens = try? container.decodeIfPresent(Int.self, forKey: .maxTokens)
                supportedEndpoints = try? container.decodeIfPresent(
                    [String].self, forKey: .supportedEndpoints)
            }
        }

        let data: [Model]
    }

    private struct GeminiResponse: Decodable {
        struct Model: Decodable {
            let name: String
            let displayName: String?
            let supportedGenerationMethods: [String]?
        }

        let models: [Model]
    }
}

enum ModelDiscoveryState: Equatable {
    case waitingForKey
    case loading
    case loaded([AIModelDiscovery.Model])
    case failed(String, allowsManualEntry: Bool)

    var allowsManualEntry: Bool {
        switch self {
        case .loaded(let models): models.isEmpty
        case .failed(_, let allowed): allowed
        case .waitingForKey, .loading: false
        }
    }

    enum Footer: Equatable {
        case available(Int)
        case filtered(Int, of: Int)
        case allAdded
        case manualEntry
    }

    func presentation(
        query: String, excluding selected: Set<String>
    ) -> (results: AIModelDiscovery.SearchResults?, footer: Footer?) {
        guard case .loaded(let models) = self, !models.isEmpty else {
            return (nil, allowsManualEntry ? .manualEntry : nil)
        }
        let results = AIModelDiscovery.search(models, query: query, excluding: selected)
        if results.availableCount == 0 { return (results, .allAdded) }
        if results.query.isEmpty { return (results, .available(results.availableCount)) }
        return (results, .filtered(results.matches.count, of: results.availableCount))
    }
}

extension AIConnection {
    mutating func adoptCatalog(_ catalog: [AIModelDiscovery.Model]) {
        for entry in catalog where models.contains(entry.id) {
            if let limit = entry.maxOutputTokens {
                if outputLimits == nil { outputLimits = [:] }
                outputLimits?[entry.id] = limit
            }
            guard reasoningOptions?[entry.id] == nil, let options = entry.reasoningOptions,
                !options.efforts.isEmpty
            else { continue }
            if takesDeclaredLevels {
                declareLevels(Set(options.efforts), for: entry.id)
            } else {
                if reasoningOptions == nil { reasoningOptions = [:] }
                reasoningOptions?[entry.id] = options
            }
        }
    }
}

/// MacBook RAM detection + recommended local Ollama models tailored to installed memory.
enum OllamaHardwareCatalog {
    struct Recommendation: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let parameterLabel: String
        let approxDownloadGB: Double
        let minRAMGB: Int
        let maxRecommendedRAMGB: Int?
        let summary: String

        var tierLabel: String {
            if let maxRecommendedRAMGB {
                return "\(minRAMGB)–\(maxRecommendedRAMGB) GB RAM"
            }
            return "\(minRAMGB)+ GB RAM"
        }

        func fits(systemRAMGB: Int) -> Bool {
            systemRAMGB >= minRAMGB
        }

        func isSweetSpot(forSystemRAMGB ramGB: Int) -> Bool {
            guard fits(systemRAMGB: ramGB) else { return false }
            if let maxRecommendedRAMGB {
                return ramGB <= maxRecommendedRAMGB
            }
            return true
        }
    }

    static let defaultBaseURL = "http://localhost:11434/v1"

    static var installedRAMGigabytes: Int {
        max(1, Int((ProcessInfo.processInfo.physicalMemory / 1_073_741_824)))
    }

    static var recommendedTierSummary: String {
        let ram = installedRAMGigabytes
        if ram < 14 {
            return String(localized: "1B–4B quantized models run fast in \(ram) GB memory")
        }
        if ram < 24 {
            return String(localized: "7B–12B models give the best quality/speed balance on \(ram) GB")
        }
        if ram < 44 {
            return String(localized: "14B–27B reasoning models run comfortably on \(ram) GB")
        }
        return String(localized: "32B+ flagship local models fit cleanly in \(ram) GB memory")
    }

    static let allRecommendations: [Recommendation] = [
        Recommendation(
            id: "llama3.2:1b", title: "Llama 3.2 1B", parameterLabel: "1B",
            approxDownloadGB: 1.3, minRAMGB: 4, maxRecommendedRAMGB: 12,
            summary: "Ultra-fast local cleanup, short answers & minimal memory footprint."
        ),
        Recommendation(
            id: "llama3.2:3b", title: "Llama 3.2 3B", parameterLabel: "3B",
            approxDownloadGB: 2.0, minRAMGB: 8, maxRecommendedRAMGB: 14,
            summary: "Balanced everyday assistant for 8 GB Macs with strong formatting."
        ),
        Recommendation(
            id: "gemma3:4b", title: "Gemma 3 4B", parameterLabel: "4B",
            approxDownloadGB: 3.3, minRAMGB: 8, maxRecommendedRAMGB: 15,
            summary: "Crisp meeting summaries and rewriting inside 8–12 GB memory."
        ),
        Recommendation(
            id: "qwen3:8b", title: "Qwen 3 8B", parameterLabel: "8B",
            approxDownloadGB: 5.2, minRAMGB: 16, maxRecommendedRAMGB: 24,
            summary: "Best all-round 16 GB model for Chat, Quick Actions & Meeting Notes."
        ),
        Recommendation(
            id: "llama3.1:8b", title: "Llama 3.1 8B", parameterLabel: "8B",
            approxDownloadGB: 4.9, minRAMGB: 16, maxRecommendedRAMGB: 24,
            summary: "Reliable instruction following and clean dictation rewriting."
        ),
        Recommendation(
            id: "qwen2.5-coder:7b", title: "Qwen 2.5 Coder 7B", parameterLabel: "7B",
            approxDownloadGB: 4.7, minRAMGB: 16, maxRecommendedRAMGB: 24,
            summary: "Fast offline coding, SQL, regex, and terminal command generation."
        ),
        Recommendation(
            id: "gemma3:12b", title: "Gemma 3 12B", parameterLabel: "12B",
            approxDownloadGB: 8.1, minRAMGB: 16, maxRecommendedRAMGB: 32,
            summary: "High-clarity writing & synthesis on 16–24 GB Apple Silicon Macs."
        ),
        Recommendation(
            id: "qwen3:14b", title: "Qwen 3 14B", parameterLabel: "14B",
            approxDownloadGB: 9.3, minRAMGB: 24, maxRecommendedRAMGB: 44,
            summary: "Strong multi-step reasoning and meeting extraction on 24–36 GB Macs."
        ),
        Recommendation(
            id: "deepseek-r1:14b", title: "DeepSeek R1 14B", parameterLabel: "14B",
            approxDownloadGB: 9.0, minRAMGB: 24, maxRecommendedRAMGB: 44,
            summary: "Deep chain-of-thought reasoning distilled for 24–36 GB machines."
        ),
        Recommendation(
            id: "qwen3:32b", title: "Qwen 3 32B", parameterLabel: "32B",
            approxDownloadGB: 20.0, minRAMGB: 48, maxRecommendedRAMGB: nil,
            summary: "Workstation-class local reasoning, analysis, and long meeting notes."
        ),
        Recommendation(
            id: "qwen2.5-coder:32b", title: "Qwen 2.5 Coder 32B", parameterLabel: "32B",
            approxDownloadGB: 20.0, minRAMGB: 48, maxRecommendedRAMGB: nil,
            summary: "Flagship local code review and architecture assistant on 48+ GB Macs."
        )
    ]

    static func sortedSuggestions(forSystemRAMGB ramGB: Int = installedRAMGigabytes) -> [Recommendation] {
        allRecommendations.sorted { lhs, rhs in
            let lSweet = lhs.isSweetSpot(forSystemRAMGB: ramGB)
            let rSweet = rhs.isSweetSpot(forSystemRAMGB: ramGB)
            if lSweet != rSweet { return lSweet }
            let lFits = lhs.fits(systemRAMGB: ramGB)
            let rFits = rhs.fits(systemRAMGB: ramGB)
            if lFits != rFits { return lFits }
            return lhs.minRAMGB > rhs.minRAMGB
        }
    }
}
