import Foundation

enum AIProviderKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAI
    case anthropic
    case gemini
    case openRouter
    case groq
    case commandCode
    case ollama
    case openAICompatible

    /// User-selectable presets shown in BYOK and provider add pickers.
    static let uiSelectableCases: [AIProviderKind] = [
        .openAI, .gemini, .groq, .ollama, .openAICompatible
    ]

    static func selectableCases(including legacy: AIProviderKind? = nil) -> [AIProviderKind] {
        guard let legacy, !uiSelectableCases.contains(legacy) else { return uiSelectableCases }
        return uiSelectableCases + [legacy]
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: return "OpenAI API"
        case .anthropic: return "Anthropic Claude"
        case .gemini: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        case .commandCode: return "Command Code"
        case .ollama: return "Ollama (Local)"
        case .openAICompatible: return String(localized: "OpenAI Compatible")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .commandCode: return "https://api.commandcode.ai/provider/v1"
        case .ollama: return "http://localhost:11434/v1"
        case .openAICompatible: return "https://api.openai.com/v1"
        }
    }

    func apiShape(for baseURL: URL?) -> AIHTTPConfiguration.APIShape {
        if self == .anthropic { return .anthropic }
        if self == .openAI, baseURL?.host()?.lowercased() == "api.openai.com" {
            return .openAIResponses
        }
        return .openAICompatible
    }
}

struct AIConnection: Codable, Equatable, Identifiable, Sendable {
    struct ReasoningOptions: Codable, Equatable, Sendable {
        static let noEffort = "none"
        static let providerDefault = "default"
        static let ladder = ["minimal", "low", "medium", "high", "xhigh", "max"]

        let efforts: [String]
        let defaultEffort: String?

        /// Named for OpenRouter's own spelling, where `none` likewise disables reasoning entirely.
        static let thinkingSwitch = ReasoningOptions(
            efforts: [providerDefault, noEffort], defaultEffort: providerDefault)

        func resolvedEffort(_ preferred: String?) -> String? {
            guard !efforts.isEmpty else { return nil }
            if let preferred, efforts.contains(preferred) { return preferred }
            if let defaultEffort, efforts.contains(defaultEffort) { return defaultEffort }
            return efforts.first
        }
    }

    let id: UUID
    var name: String
    var provider: AIProviderKind
    var baseURL: String
    var models: [String]
    /// Models the catalog marked as taking images — only OpenRouter's says, so only it is gated.
    var visionModels: [String]
    var reasoningOptions: [String: ReasoningOptions]?
    var outputLimits: [String: Int]?
    var modelDisplayNames: [String: String]?

    init(
        id: UUID = UUID(), name: String = "", provider: AIProviderKind = .openAI,
        baseURL: String? = nil, models: [String] = [], visionModels: [String] = [],
        reasoningOptions: [String: ReasoningOptions]? = nil, outputLimits: [String: Int]? = nil,
        modelDisplayNames: [String: String]? = nil
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.baseURL = baseURL ?? provider.defaultBaseURL
        self.models = models
        self.visionModels = visionModels
        self.reasoningOptions = reasoningOptions
        self.outputLimits = outputLimits
        self.modelDisplayNames = modelDisplayNames
    }

    static func isGroqURL(_ url: URL?) -> Bool {
        url?.host()?.lowercased() == "api.groq.com"
    }

    /// Low-latency reasoning effort for single-turn cleanup/polish requests on Groq.
    /// Verified against Groq docs: `openai/gpt-oss*` accepts only `low`, `medium`, or `high`
    /// (`"none"` returns HTTP 400), `qwen/qwen3*` accepts `"none"` to disable thinking, and
    /// other/non-reasoning models omit `reasoning_effort`.
    static func groqCleanupReasoningEffort(for model: String) -> String? {
        let lower = model.lowercased()
        if lower.hasPrefix("openai/gpt-oss") { return "low" }
        if lower.hasPrefix("qwen/qwen3") { return ReasoningOptions.noEffort }
        return nil
    }

    /// Low-latency reasoning effort for Ollama's `/v1/chat/completions` endpoint.
    /// Only known thinking-capable families receive `"none"` (mapped to `think = false`) so
    /// non-thinking models never hit HTTP 400 ("does not support thinking").
    static func ollamaCleanupReasoningEffort(for model: String) -> String? {
        let lower = model.lowercased()
        let bare = lower.split(separator: "/").last.map(String.init) ?? lower
        if bare.hasPrefix("qwen3") || bare.hasPrefix("deepseek-r1") || bare.hasPrefix("qwq") {
            return ReasoningOptions.noEffort
        }
        return nil
    }

    /// Verified low-latency reasoning effort for dictation cleanup/polish across API routes.
    /// Returns `"none"` wherever the provider/model supports disabling reasoning cleanly,
    /// `"low"` for Groq `gpt-oss` (which rejects `"none"` with HTTP 400), and `nil` otherwise
    /// (keeping Anthropic, Gemini, non-reasoning models, and mandatory-reasoning models safe).
    static func cleanupReasoningEffort(
        provider: AIProviderKind,
        baseURL: URL,
        model: String,
        knownEfforts: [String]? = nil
    ) -> String? {
        if provider == .groq || isGroqURL(baseURL) {
            return groqCleanupReasoningEffort(for: model)
        }
        if provider.apiShape(for: baseURL) == .anthropic {
            return nil
        }
        if provider == .gemini || baseURL.host()?.lowercased() == "generativelanguage.googleapis.com" {
            return nil
        }
        if provider == .openRouter {
            if let knownEfforts {
                return knownEfforts.contains(ReasoningOptions.noEffort)
                    ? ReasoningOptions.noEffort : nil
            }
            return isOpenAIReasoningNoneModel(model) || isQwen3Model(model)
                ? ReasoningOptions.noEffort : nil
        }
        if provider.apiShape(for: baseURL) == .openAIResponses {
            if isOpenAIReasoningNoneModel(model)
                || knownEfforts?.contains(ReasoningOptions.noEffort) == true
            {
                return ReasoningOptions.noEffort
            }
            return nil
        }
        let isOllama = provider == .ollama
            || (baseURL.port == 11434 && AIEndpointPolicy.isLoopback(baseURL.absoluteString))
        if isOllama {
            if let knownEfforts {
                return knownEfforts.contains(ReasoningOptions.noEffort)
                    ? ReasoningOptions.noEffort : nil
            }
            return ollamaCleanupReasoningEffort(for: model)
        }
        if let knownEfforts {
            return knownEfforts.contains(ReasoningOptions.noEffort)
                ? ReasoningOptions.noEffort : nil
        }
        if isOpenAIReasoningNoneModel(model) || isQwen3Model(model) {
            return ReasoningOptions.noEffort
        }
        return nil
    }

    private static func isOpenAIReasoningNoneModel(_ model: String) -> Bool {
        let lower = model.lowercased()
        let bare = lower.split(separator: "/").last.map(String.init) ?? lower
        if bare.contains("-pro") || bare.contains("-codex") { return false }
        // OpenAI added `reasoning_effort: "none"` starting with gpt-5.1; gpt-4o/4.1, o1/o3/o4,
        // early gpt-5/gpt-5-mini/gpt-5-nano, and gpt-6* reject `"none"` with HTTP 400.
        return ["gpt-5.1", "gpt-5.2", "gpt-5.3", "gpt-5.4"].contains { prefix in
            bare == prefix || bare.hasPrefix(prefix + "-")
        }
    }

    private static func isQwen3Model(_ model: String) -> Bool {
        let lower = model.lowercased()
        let bare = lower.split(separator: "/").last.map(String.init) ?? lower
        return bare.hasPrefix("qwen3")
    }

    var isGroqEndpoint: Bool {
        provider == .groq || Self.isGroqURL(URL(string: baseURL))
    }

    var matchesGroqConnection: Bool {
        isGroqEndpoint || name.localizedCaseInsensitiveContains("groq")
    }

    /// A preset pointed away from its own API is a gateway, and only a gateway takes a thinking field.
    /// Groq's direct API speaks OpenAI-compatible reasoning_effort and rejects `thinking`.
    var takesThinkingField: Bool {
        !Self.isGroqURL(URL(string: baseURL))
            && provider.apiShape(for: URL(string: baseURL)) == .openAICompatible
            && baseURL.trimmingCharacters(in: .whitespacesAndNewlines) != provider.defaultBaseURL
    }

    /// A gateway's `none` is its thinking switch, offered without a declaration.
    var declarableLevels: [String] {
        let none = ReasoningOptions.noEffort
        switch provider {
        case .openRouter: return []
        case _ where takesThinkingField: return ReasoningOptions.ladder
        case .anthropic: return ["low", "medium", "high", "xhigh", "max"]
        case .gemini: return ["minimal", "low", "medium", "high", none]
        case .openAI, .groq, .commandCode, .ollama, .openAICompatible:
            return ReasoningOptions.ladder + [none]
        }
    }

    /// OpenRouter's catalog names each model's levels, so every other connection takes declared ones.
    var takesDeclaredLevels: Bool { !declarableLevels.isEmpty }

    func reasoningOptions(for model: String) -> ReasoningOptions? {
        reasoningOptions?[model] ?? (takesThinkingField ? .thinkingSwitch : nil)
    }

    /// A chat keeps the effort it was given; `none` is only sent when the model accepts it.
    func offeredEffort(_ effort: String?, for model: String) -> String? {
        guard let effort, reasoningOptions(for: model)?.efforts.contains(effort) == true else {
            return nil
        }
        return effort
    }

    /// Guards Quick AI's silent `"none"` default so incompatible models omit the field instead of 400ing.
    func safeWireEffort(_ effort: String?, for model: String) -> String? {
        guard effort == ReasoningOptions.noEffort else {
            return offeredEffort(effort, for: model)
        }
        guard let url = URL(string: baseURL) else { return nil }
        let resolved = Self.cleanupReasoningEffort(
            provider: provider, baseURL: url, model: model,
            knownEfforts: reasoningOptions?[model]?.efforts)
        return resolved == ReasoningOptions.noEffort ? ReasoningOptions.noEffort : nil
    }

    mutating func dropDeclaredLevels() {
        guard provider != .openRouter else { return }
        reasoningOptions = nil
    }

    func declaredLevels(for model: String) -> Set<String> {
        Set(reasoningOptions?[model]?.efforts.filter(declarableLevels.contains) ?? [])
    }

    mutating func declareLevels(_ levels: Set<String>, for model: String) {
        var efforts = declarableLevels.filter(levels.contains)
        guard !efforts.isEmpty else {
            reasoningOptions?[model] = nil
            return
        }
        if takesThinkingField { efforts.append(ReasoningOptions.noEffort) }
        if reasoningOptions == nil { reasoningOptions = [:] }
        reasoningOptions?[model] = ReasoningOptions(
            efforts: [ReasoningOptions.providerDefault] + efforts,
            defaultEffort: ReasoningOptions.providerDefault)
    }

    var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.title : trimmed
    }

    func displayName(for model: String) -> String {
        if let custom = modelDisplayNames?[model]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty
        {
            return custom
        }
        return model
    }

    mutating func setDisplayName(_ name: String?, for model: String) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == model {
            modelDisplayNames?[model] = nil
            if modelDisplayNames?.isEmpty == true { modelDisplayNames = nil }
        } else {
            if modelDisplayNames == nil { modelDisplayNames = [:] }
            modelDisplayNames?[model] = trimmed
        }
    }

    func capabilities(for model: String) -> AIModelCapabilities {
        AIModelCapabilities(
            images: provider != .openRouter || visionModels.contains(model),
            // Only the two shapes whose bodies szcast writes; a gateway bills the upload first.
            documents: provider == .openAI || provider == .anthropic,
            webSearch: provider == .openRouter, tools: true)
    }
}

/// What the picker can offer for a model: a vendor API takes images unless its catalog said no.
struct AIModelCapabilities: Equatable, Sendable {
    let images: Bool
    /// A PDF as a native block; four routes have no field for one, so it is refused, never dropped.
    let documents: Bool
    let webSearch: Bool
    /// Every route but the on-device one and the three CLIs with no MCP switch of their own.
    let tools: Bool

    static let none = AIModelCapabilities(
        images: false, documents: false, webSearch: false, tools: false)
    static let chatGPT = AIModelCapabilities(
        images: true, documents: false, webSearch: true, tools: false)
    static let codex = AIModelCapabilities(
        images: true, documents: false, webSearch: true, tools: false)
    /// Pictures ride in its stream-json input; MCP tools are disabled.
    static let claudeCommand = AIModelCapabilities(
        images: true, documents: false, webSearch: false, tools: false)
    /// The on-device model is text-only and reaches nothing, so it offers none of the three.
    static let appleIntelligence = AIModelCapabilities.none
}

enum AIModelSource: Codable, Equatable, Hashable, Sendable {
    case appleIntelligence
    case localText
    case codex
    case claude
    case grok
    case openCode
    case cursor
    case pi
    case api(UUID)
}

extension AIModelSource {
    /// A stable name for settings keyed by route, since a connection is only known by its id.
    var storageKey: String {
        switch self {
        case .appleIntelligence: return "appleIntelligence"
        case .localText: return "localText"
        case .codex: return "codex"
        case .claude: return "claude"
        case .grok: return "grok"
        case .openCode: return "openCode"
        case .cursor: return "cursor"
        case .pi: return "pi"
        case .api(let id): return "api:" + id.uuidString
        }
    }
}

enum AIModelSelection: Codable, Equatable, Hashable, Sendable {
    case appleIntelligence
    case localText(model: String)
    case codex(model: String, effort: String?)
    case claude(model: String, effort: String?)
    case grok(model: String, effort: String?)
    case openCode(model: String, effort: String?)
    case cursor(model: String, effort: String?)
    case pi(model: String, effort: String?)
    case api(connection: UUID, model: String, effort: String?)

    var source: AIModelSource {
        switch self {
        case .appleIntelligence: return .appleIntelligence
        case .localText: return .localText
        case .codex: return .codex
        case .claude: return .claude
        case .grok: return .grok
        case .openCode: return .openCode
        case .cursor: return .cursor
        case .pi: return .pi
        case .api(let connection, _, _): return .api(connection)
        }
    }

    var model: String {
        switch self {
        case .appleIntelligence: return AppleIntelligence.modelID
        case .localText(let model), .codex(let model, _), .claude(let model, _),
            .grok(let model, _), .openCode(let model, _), .cursor(let model, _),
            .pi(let model, _), .api(_, let model, _):
            return model
        }
    }

    var effort: String? {
        switch self {
        case .codex(_, let effort), .claude(_, let effort), .grok(_, let effort),
            .openCode(_, let effort), .cursor(_, let effort), .pi(_, let effort),
            .api(_, _, let effort):
            return effort
        case .appleIntelligence, .localText:
            return nil
        }
    }

    func withEffort(_ effort: String?) -> AIModelSelection {
        switch self {
        case .codex(let model, _): return .codex(model: model, effort: effort)
        case .claude(let model, _): return .claude(model: model, effort: effort)
        case .grok(let model, _): return .grok(model: model, effort: effort)
        case .openCode(let model, _): return .openCode(model: model, effort: effort)
        case .cursor(let model, _): return .cursor(model: model, effort: effort)
        case .pi(let model, _): return .pi(model: model, effort: effort)
        case .api(let connection, let model, _):
            return .api(connection: connection, model: model, effort: effort)
        case .appleIntelligence, .localText: return self
        }
    }

    /// The one route with nothing to bill and nothing to configure, so it needs no capability gate.
    var isOnDevice: Bool { self == .appleIntelligence }

    private enum CodingKeys: String, CodingKey {
        case appleIntelligence
        case localText
        case codex
        case chatGPT
        case claude
        case grok
        case openCode
        case cursor
        case pi
        case api
    }

    private enum ValueKeys: String, CodingKey {
        case model
        case effort
        case connection
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.appleIntelligence) {
            self = .appleIntelligence
            return
        }
        if container.contains(.localText) {
            let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: .localText)
            self = .localText(model: try value.decode(String.self, forKey: .model))
            return
        }
        if container.contains(.codex) || container.contains(.chatGPT) {
            let key: CodingKeys = container.contains(.codex) ? .codex : .chatGPT
            let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: key)
            self = .codex(
                model: try value.decode(String.self, forKey: .model),
                effort: try value.decodeIfPresent(String.self, forKey: .effort))
            return
        }
        if container.contains(.claude) {
            let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: .claude)
            self = .claude(
                model: try value.decode(String.self, forKey: .model),
                effort: try value.decodeIfPresent(String.self, forKey: .effort))
            return
        }
        if container.contains(.grok) {
            let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: .grok)
            self = .grok(
                model: try value.decode(String.self, forKey: .model),
                effort: try value.decodeIfPresent(String.self, forKey: .effort))
            return
        }
        if container.contains(.openCode) {
            let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: .openCode)
            self = .openCode(
                model: try value.decode(String.self, forKey: .model),
                effort: try value.decodeIfPresent(String.self, forKey: .effort))
            return
        }
        if container.contains(.cursor) {
            let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: .cursor)
            self = .cursor(
                model: try value.decode(String.self, forKey: .model),
                effort: try value.decodeIfPresent(String.self, forKey: .effort))
            return
        }
        if container.contains(.pi) {
            let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: .pi)
            self = .pi(
                model: try value.decode(String.self, forKey: .model),
                effort: try value.decodeIfPresent(String.self, forKey: .effort))
            return
        }
        let value = try container.nestedContainer(keyedBy: ValueKeys.self, forKey: .api)
        self = .api(
            connection: try value.decode(UUID.self, forKey: .connection),
            model: try value.decode(String.self, forKey: .model),
            effort: try value.decodeIfPresent(String.self, forKey: .effort))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .appleIntelligence:
            _ = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .appleIntelligence)
        case .localText(let model):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .localText)
            try value.encode(model, forKey: .model)
        case .codex(let model, let effort):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .codex)
            try value.encode(model, forKey: .model)
            try value.encodeIfPresent(effort, forKey: .effort)
        case .claude(let model, let effort):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .claude)
            try value.encode(model, forKey: .model)
            try value.encodeIfPresent(effort, forKey: .effort)
        case .grok(let model, let effort):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .grok)
            try value.encode(model, forKey: .model)
            try value.encodeIfPresent(effort, forKey: .effort)
        case .openCode(let model, let effort):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .openCode)
            try value.encode(model, forKey: .model)
            try value.encodeIfPresent(effort, forKey: .effort)
        case .cursor(let model, let effort):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .cursor)
            try value.encode(model, forKey: .model)
            try value.encodeIfPresent(effort, forKey: .effort)
        case .pi(let model, let effort):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .pi)
            try value.encode(model, forKey: .model)
            try value.encodeIfPresent(effort, forKey: .effort)
        case .api(let connection, let model, let effort):
            var value = container.nestedContainer(keyedBy: ValueKeys.self, forKey: .api)
            try value.encode(connection, forKey: .connection)
            try value.encode(model, forKey: .model)
            try value.encodeIfPresent(effort, forKey: .effort)
        }
    }
}

struct AIHTTPConfiguration: Equatable, Sendable {
    enum APIShape: String, Sendable {
        case openAICompatible
        case openAIResponses
        case anthropic
    }

    let provider: AIProviderKind
    let baseURL: URL
    let model: String
    let effort: String?
    let disablesThinking: Bool
    /// Catalog-published or explicitly user-declared efforts (excluding synthesized gateway defaults).
    let knownReasoningEfforts: [String]?
    let maxOutputTokens: Int?
    let headers: [String: String]

    init(
        provider: AIProviderKind, baseURL: URL, model: String, effort: String? = nil,
        disablesThinking: Bool = false, knownReasoningEfforts: [String]? = nil,
        maxOutputTokens: Int? = nil, headers: [String: String] = [:]
    ) {
        self.provider = provider
        self.baseURL = baseURL
        self.model = model
        self.effort = effort
        self.disablesThinking = disablesThinking
        self.knownReasoningEfforts = knownReasoningEfforts
        self.maxOutputTokens = maxOutputTokens
        self.headers = headers
    }

    var shape: APIShape { provider.apiShape(for: baseURL) }

    var isGroqEndpoint: Bool {
        provider == .groq || AIConnection.isGroqURL(baseURL)
    }

    var requestedEffort: String? {
        guard effort != AIConnection.ReasoningOptions.providerDefault, let effort else {
            return nil
        }
        // Groq's gpt-oss models accept only low, medium, and high; minimal/none return HTTP 400.
        if isGroqEndpoint, model.localizedCaseInsensitiveContains("gpt-oss") {
            switch effort {
            case "minimal": return "low"
            case "xhigh", "max": return "high"
            case AIConnection.ReasoningOptions.noEffort: return nil
            default: return effort
            }
        }
        return effort
    }

    var endpointURL: URL {
        switch shape {
        case .openAIResponses:
            if baseURL.path.hasSuffix("/responses") { return baseURL }
            if baseURL.path.hasSuffix("/chat/completions") {
                return baseURL.deletingLastPathComponent().deletingLastPathComponent()
                    .appending(path: "responses")
            }
            return baseURL.appending(path: "responses")
        case .openAICompatible:
            if baseURL.path.hasSuffix("/chat/completions") { return baseURL }
            return baseURL.appending(path: "chat/completions")
        case .anthropic:
            if baseURL.path.hasSuffix("/messages") { return baseURL }
            return baseURL.appending(path: "v1/messages")
        }
    }
}

enum AIEndpointPolicy {
    enum ValidationError: LocalizedError, Equatable {
        case invalidURL
        case insecureRemoteURL

        var errorDescription: String? {
            switch self {
            case .invalidURL: return String(localized: "Enter a valid provider base URL.")
            case .insecureRemoteURL:
                return String(localized: "Remote AI providers require an HTTPS base URL.")
            }
        }
    }

    static func validate(_ value: String) throws -> URL {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only the two schemes the transport speaks: `ftp://localhost` was once a valid provider.
        guard let url = URL(string: value), let host = url.host(),
            url.scheme == "https" || url.scheme == "http"
        else {
            throw ValidationError.invalidURL
        }
        guard url.scheme == "https" || isLoopback(host: host) else {
            throw ValidationError.insecureRemoteURL
        }
        return url
    }

    /// A key is issued for one endpoint, so a changed provider or base URL leaves it behind.
    static func sameDestination(_ connection: AIConnection, _ other: AIConnection) -> Bool {
        connection.provider == other.provider && connection.baseURL == other.baseURL
    }

    static func isLoopback(_ value: String) -> Bool {
        guard let host = URL(string: value)?.host() else { return false }
        return isLoopback(host: host)
    }

    private static func isLoopback(host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
    }
}
