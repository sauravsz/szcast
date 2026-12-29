import Foundation

/// Fetches website favicons from Google, DuckDuckGo, and direct `/favicon.ico` fallbacks.
public enum FaviconDownloader {
    /// Returns candidate favicon URLs in fallback order: Google s2, DuckDuckGo, direct `/favicon.ico`.
    public static func candidateURLs(forHost host: String) -> [URL] {
        var googleComponents = URLComponents(string: "https://www.google.com/s2/favicons")
        googleComponents?.queryItems = [
            URLQueryItem(name: "domain", value: host),
            URLQueryItem(name: "sz", value: "128")
        ]
        var ddgComponents = URLComponents()
        ddgComponents.scheme = "https"
        ddgComponents.host = "icons.duckduckgo.com"
        ddgComponents.path = "/ip3/\(host).ico"
        var directComponents = URLComponents()
        directComponents.scheme = "https"
        directComponents.host = host
        directComponents.path = "/favicon.ico"

        return [
            googleComponents?.url,
            ddgComponents.url,
            directComponents.url
        ].compactMap { $0 }
    }

    /// Downloads the first candidate whose HTTP response is 2xx and passes `minByteCount` and `convert`.
    public static func download(
        forHost host: String,
        timeout: TimeInterval,
        userAgent: String,
        minByteCount: Int = 1,
        convert: @Sendable (Data) -> Data?
    ) async -> Data? {
        for url in candidateURLs(forHost: host) {
            guard let data = await fetchData(
                from: url,
                timeout: timeout,
                userAgent: userAgent,
                minByteCount: minByteCount
            ) else {
                continue
            }
            if let converted = convert(data) {
                return converted
            }
        }
        return nil
    }

    private static func fetchData(
        from url: URL,
        timeout: TimeInterval,
        userAgent: String,
        minByteCount: Int
    ) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  data.count >= minByteCount
            else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }
}
