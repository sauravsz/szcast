import Foundation

@main
struct WebSearchTest {
    static func main() async {
        var failures = 0

        func check(_ description: String, _ condition: @autoclosure () -> Bool) {
            if condition() {
                print("PASS  \(description)")
            } else {
                print("FAIL  \(description)")
                failures += 1
            }
        }

        // 1. WebSearchProvider properties
        check("allCases contains 6 providers", WebSearchProvider.allCases.count == 6)
        check("duckDuckGo requires no API key", !WebSearchProvider.duckDuckGo.requiresAPIKey)
        check(
            "brave requires API key and endpoint matches",
            WebSearchProvider.brave.requiresAPIKey
                && WebSearchProvider.brave.endpoint.absoluteString == "https://api.search.brave.com/res/v1/web/search")
        check(
            "tavily title and rawValue",
            WebSearchProvider.tavily.title == "Tavily" && WebSearchProvider.tavily.rawValue == "tavily")
        check("exa title and rawValue", WebSearchProvider.exa.title == "Exa" && WebSearchProvider.exa.rawValue == "exa")
        check("jina title and rawValue", WebSearchProvider.jina.title == "Jina" && WebSearchProvider.jina.rawValue == "jina")
        check(
            "ollama title and endpoint",
            WebSearchProvider.ollama.title == "Ollama Web Search"
                && WebSearchProvider.ollama.endpoint.absoluteString == "https://ollama.com/api/web_search")
        check("tavily endpoint", WebSearchProvider.tavily.endpoint.absoluteString == "https://api.tavily.com/search")
        check("exa endpoint", WebSearchProvider.exa.endpoint.absoluteString == "https://api.exa.ai/search")
        check("jina endpoint", WebSearchProvider.jina.endpoint.absoluteString == "https://s.jina.ai")

        let directives = WebSearchDirectives.parse(
            "TailwindCSS 4 upgrade excluding medium.com, dev.to with a maximum of 15 results")
        check("directive parses clean query", directives.query == "TailwindCSS 4 upgrade")
        check("directive extracts excluded domains", directives.excludeDomains == ["medium.com", "dev.to"])
        check("directive extracts max results", directives.maxResults == 15)

        let ddgSample = """
            <div class="result"><a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fswift.org%2Fblog">\
            Swift <b>Blog</b></a><a class="result__snippet">Official Swift updates &amp; notes.</a></div>
            """
        let parsedDDG = WebSearchService.parseDuckDuckGoHTML(ddgSample)
        check(
            "DDG parser resolves uddg URL and decodes entities",
            parsedDDG.count == 1 && parsedDDG[0].url.absoluteString == "https://swift.org/blog"
                && parsedDDG[0].title == "Swift Blog" && parsedDDG[0].snippet == "Official Swift updates & notes.")

        // 2. WebSearchResult
        let url1 = URL(string: "https://example.com/swift")!
        let result1 = WebSearchResult(title: "Swift Org", url: url1, snippet: "A modern programming language.")
        let result2 = WebSearchResult(title: "Swift Org", url: url1, snippet: "A modern programming language.")
        check("WebSearchResult equatable equality", result1 == result2)

        // 3. WebSearchContextFormatter
        check(
            "empty results yields empty formatted context",
            WebSearchContextFormatter.format(results: [], query: "test").isEmpty)

        let formatted = WebSearchContextFormatter.format(results: [result1], query: "Swift language")
        check("formatted includes opening tag", formatted.contains("<web_search_results>"))
        check("formatted includes query header", formatted.contains("Live web search results retrieved for \"Swift language\":"))
        check("formatted includes result item", formatted.contains("[1] Swift Org"))
        check("formatted includes result url", formatted.contains("URL: https://example.com/swift"))
        check("formatted includes snippet", formatted.contains("Snippet: A modern programming language."))
        check("formatted includes closing tag", formatted.contains("</web_search_results>"))
        check("formatted includes citation instruction", formatted.contains("[Source Title](URL)"))

        // 4. WebSearchService query validation
        let service = WebSearchService()
        do {
            let emptyResults = try await service.search(query: "   \n\t  ", provider: .tavily, apiKey: "dummy")
            check("empty query returns empty array without throwing", emptyResults.isEmpty)
        } catch {
            check("empty query should not throw", false)
        }

        if failures > 0 {
            print("\n\(failures) check(s) failed")
            exit(1)
        }
        print("\nAll web search checks passed.")
    }
}
