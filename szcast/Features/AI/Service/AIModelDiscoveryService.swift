import Foundation

final class AIModelDiscoveryService: Sendable {
    /// One session per process, not per editor sheet; cacheless so no response is cached on disk.
    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()

    func models(
        provider: AIProviderKind, baseURL: URL, apiKey: String, headers: [String: String]
    ) async throws -> [AIModelDiscovery.Model] {
        let query = try AIModelDiscovery.query(
            provider: provider, baseURL: baseURL, apiKey: apiKey,
            appTitle: Bundle.main.appDisplayName, headers: headers)
        let (data, response) = try await Self.session.data(for: query.request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else {
            throw AIModelDiscovery.DiscoveryError.unavailable
        }
        switch response.statusCode {
        case 200:
            do {
                let decoded = try AIModelDiscovery.decode(data, shape: query.responseShape)
                return provider == .commandCode
                    ? decoded.filter(\.supportsChatCompletions)
                    : decoded
            } catch {
                throw AIModelDiscovery.DiscoveryError.malformedResponse
            }
        case 401, 403:
            throw AIModelDiscovery.DiscoveryError.rejectedKey
        case 404, 405, 501:
            throw AIModelDiscovery.DiscoveryError.unsupported
        default:
            throw AIModelDiscovery.DiscoveryError.unavailable
        }
    }

    struct OllamaTag: Identifiable, Equatable, Sendable {
        let name: String
        let sizeBytes: Int64
        var id: String { name }
    }

    func fetchOllamaModels(baseURLString: String = OllamaHardwareCatalog.defaultBaseURL) async throws -> [OllamaTag] {
        let rootURL = try Self.ollamaRootURL(from: baseURLString)
        var req = URLRequest(url: rootURL.appending(path: "api/tags"), timeoutInterval: 4)
        req.httpMethod = "GET"
        let (data, response) = try await Self.session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AIModelDiscovery.DiscoveryError.unavailable
        }
        struct TagsResponse: Decodable {
            struct Entry: Decodable {
                let name: String
                let size: Int64?
            }
            let models: [Entry]
        }
        let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
        return decoded.models.map { OllamaTag(name: $0.name, sizeBytes: $0.size ?? 0) }
    }

    func pullOllamaModel(
        _ modelName: String,
        baseURLString: String = OllamaHardwareCatalog.defaultBaseURL
    ) async throws {
        let rootURL = try Self.ollamaRootURL(from: baseURLString)
        var req = URLRequest(url: rootURL.appending(path: "api/pull"), timeoutInterval: 600)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(
            withJSONObject: ["name": modelName, "stream": false]
        )
        let (_, response) = try await Self.session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AIModelDiscovery.DiscoveryError.unavailable
        }
    }

    private static func ollamaRootURL(from raw: String) throws -> URL {
        guard let parsed = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              var comps = URLComponents(url: parsed, resolvingAgainstBaseURL: false)
        else {
            throw AIModelDiscovery.DiscoveryError.unavailable
        }
        if comps.path.hasSuffix("/v1") {
            comps.path.removeLast(3)
        } else if comps.path.hasSuffix("/v1/") {
            comps.path.removeLast(4)
        }
        if comps.path == "/" { comps.path = "" }
        guard let url = comps.url else {
            throw AIModelDiscovery.DiscoveryError.unavailable
        }
        return url
    }
}
