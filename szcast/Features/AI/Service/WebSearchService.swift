import Foundation

public enum WebSearchError: LocalizedError, Sendable {
    case unauthorized(provider: String)
    case rateLimited(provider: String)
    case httpError(provider: String, statusCode: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let provider):
            return String(
                localized:
                    "\(provider) API key is invalid or unauthorized. Please verify your API key in Settings > AI.")
        case .rateLimited(let provider):
            return String(localized: "\(provider) rate limit exceeded. Please wait a moment or upgrade your plan.")
        case .httpError(let provider, let code, let msg):
            return String(localized: "\(provider) search error (\(code)): \(msg)")
        case .invalidResponse:
            return String(localized: "Invalid response from web search service.")
        }
    }
}

public struct WebSearchService: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func search(
        query: String,
        provider: WebSearchProvider,
        apiKey: String
    ) async throws -> [WebSearchResult] {
        let directives = WebSearchDirectives.parse(query)
        let cleanedQuery = directives.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedQuery.isEmpty else { return [] }

        let raw: [WebSearchResult]
        switch provider {
        case .duckDuckGo:
            raw = try await searchDuckDuckGo(query: cleanedQuery, maxResults: directives.maxResults)
        case .brave:
            raw = try await searchBrave(
                query: cleanedQuery, apiKey: apiKey, maxResults: directives.maxResults)
        case .tavily:
            raw = try await searchTavily(
                query: cleanedQuery, apiKey: apiKey, maxResults: directives.maxResults)
        case .exa:
            raw = try await searchExa(
                query: cleanedQuery, apiKey: apiKey, maxResults: directives.maxResults)
        case .jina:
            raw = try await searchJina(query: cleanedQuery, apiKey: apiKey)
        case .ollama:
            raw = try await searchOllama(
                query: cleanedQuery, apiKey: apiKey, maxResults: directives.maxResults)
        }
        guard !directives.excludeDomains.isEmpty else {
            return Array(raw.prefix(directives.maxResults))
        }
        let filtered = raw.filter { item in
            let host = (item.url.host() ?? "").lowercased()
            return !directives.excludeDomains.contains { domain in
                host == domain || host.hasSuffix("." + domain)
            }
        }
        return Array(filtered.prefix(directives.maxResults))
    }

    private func searchDuckDuckGo(query: String, maxResults: Int) async throws -> [WebSearchResult] {
        var components = URLComponents(url: WebSearchProvider.duckDuckGo.endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue(
            """
            Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 \
            Safari/605.1.15
            """,
            forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
            let html = String(data: data, encoding: .utf8)
        else {
            throw WebSearchError.invalidResponse
        }
        return Self.parseDuckDuckGoHTML(html, limit: maxResults)
    }

    private static let ddgLinkRegex = try? NSRegularExpression(
        pattern: #"<a[^>]*class="[^"]*result__a[^"]*"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let ddgSnippetRegex = try? NSRegularExpression(
        pattern:
            #"""
            <a[^>]*class="[^"]*result__snippet[^"]*"[^>]*>(.*?)</a>|\#
            <div[^>]*class="[^"]*result__snippet[^"]*"[^>]*>(.*?)</div>
            """#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    static func parseDuckDuckGoHTML(_ html: String, limit: Int = 5) -> [WebSearchResult] {
        guard let linkRegex = ddgLinkRegex else {
            return []
        }
        let snippetRegex = ddgSnippetRegex
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        let links = linkRegex.matches(in: html, range: fullRange)
        let snippets = snippetRegex?.matches(in: html, range: fullRange) ?? []

        var results: [WebSearchResult] = []
        for (idx, match) in links.prefix(limit).enumerated() {
            let rawHref = nsHTML.substring(with: match.range(at: 1)).decodingHTMLEntities()
            let rawTitle = nsHTML.substring(with: match.range(at: 2)).strippingHTMLTags().decodingHTMLEntities()
            guard let resolvedURL = resolveDDGURL(rawHref) else { continue }
            var snippetText = ""
            if idx < snippets.count {
                let sMatch = snippets[idx]
                let cap1 = sMatch.range(at: 1)
                let cap2 = sMatch.range(at: 2)
                if cap1.location != NSNotFound {
                    snippetText = nsHTML.substring(with: cap1).strippingHTMLTags().decodingHTMLEntities()
                } else if cap2.location != NSNotFound {
                    snippetText = nsHTML.substring(with: cap2).strippingHTMLTags().decodingHTMLEntities()
                }
            }
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            results.append(
                WebSearchResult(
                    title: title.isEmpty ? (resolvedURL.host() ?? resolvedURL.absoluteString) : title,
                    url: resolvedURL,
                    snippet: snippetText.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return results
    }

    private static func resolveDDGURL(_ raw: String) -> URL? {
        if raw.hasPrefix("//"), let url = URL(string: "https:" + raw),
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let target = comps.queryItems?.first(where: { $0.name == "uddg" })?.value
        {
            return URL(string: target)
        }
        if raw.contains("duckduckgo.com/l/"), let url = URL(string: raw),
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let target = comps.queryItems?.first(where: { $0.name == "uddg" })?.value
        {
            return URL(string: target)
        }
        return URL(string: raw)
    }

    private func searchBrave(query: String, apiKey: String, maxResults: Int) async throws -> [WebSearchResult] {
        var comps = URLComponents(url: WebSearchProvider.brave.endpoint, resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: "\(maxResults)")
        ]
        guard let url = comps?.url else { return [] }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebSearchError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw WebSearchError.unauthorized(provider: "Brave Search") }
        if http.statusCode == 429 { throw WebSearchError.rateLimited(provider: "Brave Search") }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw WebSearchError.httpError(provider: "Brave Search", statusCode: http.statusCode, message: msg)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let web = json["web"] as? [String: Any],
            let results = web["results"] as? [[String: Any]]
        else { return [] }
        return results.compactMap { item in
            guard let urlString = item["url"] as? String, let url = URL(string: urlString) else { return nil }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? url.host() ?? urlString
            let desc = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return WebSearchResult(title: title, url: url, snippet: desc)
        }
    }

    private func searchOllama(query: String, apiKey: String, maxResults: Int) async throws -> [WebSearchResult] {
        var request = URLRequest(url: WebSearchProvider.ollama.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": query,
            "max_results": maxResults
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebSearchError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw WebSearchError.unauthorized(provider: "Ollama Web Search") }
        if http.statusCode == 429 { throw WebSearchError.rateLimited(provider: "Ollama Web Search") }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw WebSearchError.httpError(provider: "Ollama Web Search", statusCode: http.statusCode, message: msg)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let results = json["results"] as? [[String: Any]]
        else { return [] }
        return results.compactMap { item in
            guard let urlString = item["url"] as? String, let url = URL(string: urlString) else { return nil }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? url.host() ?? urlString
            let content = (item["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return WebSearchResult(title: title, url: url, snippet: content)
        }
    }

    private func searchTavily(query: String, apiKey: String, maxResults: Int = 5) async throws -> [WebSearchResult] {
        var request = URLRequest(url: WebSearchProvider.tavily.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "api_key": apiKey,
            "query": query,
            "search_depth": "basic",
            "max_results": maxResults,
            "include_answer": true
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WebSearchError.invalidResponse
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw WebSearchError.unauthorized(provider: "Tavily")
        }
        if http.statusCode == 429 {
            throw WebSearchError.rateLimited(provider: "Tavily")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw WebSearchError.httpError(provider: "Tavily", statusCode: http.statusCode, message: msg)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return []
        }

        return results.compactMap { item in
            guard let urlString = item["url"] as? String,
                  let url = URL(string: urlString) else { return nil }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? url.host() ?? urlString
            let content = (item["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return WebSearchResult(title: title, url: url, snippet: content)
        }
    }

    private func searchExa(query: String, apiKey: String, maxResults: Int = 5) async throws -> [WebSearchResult] {
        var request = URLRequest(url: WebSearchProvider.exa.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")

        let payload: [String: Any] = [
            "query": query,
            "num_results": maxResults,
            "contents": [
                "text": ["max_characters": 800]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WebSearchError.invalidResponse
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw WebSearchError.unauthorized(provider: "Exa")
        }
        if http.statusCode == 429 {
            throw WebSearchError.rateLimited(provider: "Exa")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw WebSearchError.httpError(provider: "Exa", statusCode: http.statusCode, message: msg)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return []
        }

        return results.compactMap { item in
            guard let urlString = item["url"] as? String,
                  let url = URL(string: urlString) else { return nil }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? url.host() ?? urlString
            let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return WebSearchResult(title: title, url: url, snippet: text)
        }
    }

    private func searchJina(query: String, apiKey: String) async throws -> [WebSearchResult] {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#&")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return []
        }
        guard let url = URL(string: "https://s.jina.ai/\(encoded)") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("none", forHTTPHeaderField: "X-Retain-Images")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WebSearchError.invalidResponse
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw WebSearchError.unauthorized(provider: "Jina")
        }
        if http.statusCode == 429 {
            throw WebSearchError.rateLimited(provider: "Jina")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw WebSearchError.httpError(provider: "Jina", statusCode: http.statusCode, message: msg)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else {
            return []
        }

        return items.compactMap { item in
            guard let urlString = item["url"] as? String,
                  let url = URL(string: urlString) else { return nil }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? url.host() ?? urlString
            let content = (item["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return WebSearchResult(title: title, url: url, snippet: content)
        }
    }
}

private let htmlTagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: [])

private extension String {
    func strippingHTMLTags() -> String {
        guard let htmlTagRegex else { return self }
        let range = NSRange(startIndex..<endIndex, in: self)
        return htmlTagRegex.stringByReplacingMatches(in: self, range: range, withTemplate: "")
    }

    func decodingHTMLEntities() -> String {
        replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
