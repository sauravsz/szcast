import Foundation

public enum WebSearchProvider: String, CaseIterable, Identifiable, Sendable {
    case duckDuckGo = "duckduckgo"
    case brave = "brave"
    case tavily = "tavily"
    case exa = "exa"
    case jina = "jina"
    case ollama = "ollama"

    public var id: String { rawValue }

    public var requiresAPIKey: Bool { self != .duckDuckGo }

    public var title: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo (Free)"
        case .brave: return "Brave Search"
        case .tavily: return "Tavily"
        case .exa: return "Exa"
        case .jina: return "Jina"
        case .ollama: return "Ollama Web Search"
        }
    }

    public var placeholder: String {
        switch self {
        case .duckDuckGo: return "No key required"
        case .brave: return "BSA..."
        case .tavily: return "tvly-..."
        case .exa: return "exa-..."
        case .jina: return "jina_..."
        case .ollama: return "ollama-..."
        }
    }

    public var endpoint: URL {
        switch self {
        case .duckDuckGo: return URL(string: "https://html.duckduckgo.com/html/")!
        case .brave: return URL(string: "https://api.search.brave.com/res/v1/web/search")!
        case .tavily: return URL(string: "https://api.tavily.com/search")!
        case .exa: return URL(string: "https://api.exa.ai/search")!
        case .jina: return URL(string: "https://s.jina.ai")!
        case .ollama: return URL(string: "https://ollama.com/api/web_search")!
        }
    }
}

/// Parses optional inline search constraints like `excluding medium.com` and `maximum of 15 results`.
public struct WebSearchDirectives: Equatable, Sendable {
    public let query: String
    public let excludeDomains: [String]
    public let maxResults: Int

    private static let excludeRegex = try? NSRegularExpression(
        pattern: #"(?:,\s*)?\bexclud(?:e|ing)\s+([a-z0-9.-]+\.[a-z]{2,}(?:\s*,\s*[a-z0-9.-]+\.[a-z]{2,})*)"#,
        options: .caseInsensitive)
    private static let maxRegex = try? NSRegularExpression(
        pattern: #"(?:,\s*)?\b(?:with a )?max(?:imum)?(?: of)?\s+(\d{1,2})\s+results?\b"#,
        options: .caseInsensitive)

    public static func parse(_ raw: String, defaultMaxResults: Int = 5) -> WebSearchDirectives {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var excludes: [String] = []
        var maxResults = defaultMaxResults

        if let excludeRegex {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            if let match = excludeRegex.firstMatch(in: working, range: range),
                let domainRange = Range(match.range(at: 1), in: working),
                let fullRange = Range(match.range, in: working)
            {
                excludes = working[domainRange]
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
                working.removeSubrange(fullRange)
            }
        }

        if let maxRegex {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            if let match = maxRegex.firstMatch(in: working, range: range),
                let numRange = Range(match.range(at: 1), in: working),
                let fullRange = Range(match.range, in: working),
                let count = Int(working[numRange])
            {
                maxResults = min(max(count, 1), 25)
                working.removeSubrange(fullRange)
            }
        }

        return WebSearchDirectives(
            query: working.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)),
            excludeDomains: excludes,
            maxResults: maxResults)
    }
}

public struct WebSearchResult: Equatable, Sendable {
    public let title: String
    public let url: URL
    public let snippet: String

    public init(title: String, url: URL, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

public enum WebSearchContextFormatter {
    public static func format(results: [WebSearchResult], query: String) -> String {
        guard !results.isEmpty else { return "" }
        var lines: [String] = [
            "<web_search_results>",
            "Live web search results retrieved for \"\(query)\":\n"
        ]
        for (index, item) in results.enumerated() {
            let num = index + 1
            lines.append("[\(num)] \(item.title)")
            lines.append("URL: \(item.url.absoluteString)")
            if !item.snippet.isEmpty {
                lines.append("Snippet: \(item.snippet)")
            }
            lines.append("")
        }
        lines.append("</web_search_results>")
        lines.append(
            """
            Instructions: Incorporate the above live web search facts where relevant. Cite sources inline using \
            Markdown links formatted as [Source Title](URL) referencing the exact URLs provided above.
            """
        )
        return lines.joined(separator: "\n")
    }
}
