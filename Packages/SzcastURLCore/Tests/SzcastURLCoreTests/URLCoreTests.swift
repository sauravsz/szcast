import Foundation
import SzcastURLCore
import Testing

@Suite("SzcastURLCore")
struct URLCoreTests {
    @Test("Strips UTM marketing parameters while preserving functional query items")
    func stripUTMParameters() {
        let input = "https://example.com/blog/article?utm_source=twitter&utm_medium=social&utm_campaign=launch&id=42"
        let result = URLSanitizer.sanitize(input)
        #expect(result.hasModifications)
        #expect(result.removedParameters.count == 3)
        #expect(result.cleanURL == "https://example.com/blog/article?id=42")
    }

    @Test("Strips YouTube, Meta, Amazon, and prefix-matched tracking parameters")
    func stripPlatformTrackingParameters() {
        let ytURL = "https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=abcdef123456"
        let ytResult = URLSanitizer.sanitize(ytURL)
        #expect(ytResult.hasModifications)
        #expect(ytResult.removedParameters == ["si"])
        #expect(ytResult.cleanURL == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

        let fbURL = "https://shop.example.com/item?fbclid=IwAR123456789&sku=99"
        let fbResult = URLSanitizer.sanitize(fbURL)
        #expect(fbResult.removedParameters == ["fbclid"])
        #expect(fbResult.cleanURL == "https://shop.example.com/item?sku=99")

        let amzURL = "https://www.amazon.com/dp/B08N5WRWNW?ref_=cm_sw_r_cp_ud_dp&tag=affil-20&pd_rd_w=xyz"
        let amzResult = URLSanitizer.sanitize(amzURL)
        #expect(amzResult.hasModifications)
        #expect(amzResult.removedParameters.count == 3)
        #expect(amzResult.cleanURL == "https://www.amazon.com/dp/B08N5WRWNW")

        let upperURL = "https://example.com/item?UTM_Custom=1&PF_RD_X=2&keep=ok"
        let upperResult = URLSanitizer.sanitize(upperURL)
        #expect(upperResult.removedParameters == ["UTM_Custom", "PF_RD_X"])
        #expect(upperResult.cleanURL == "https://example.com/item?keep=ok")
    }

    @Test("Unwraps Google, Slack, and Outlook redirect wrappers and cleans destination")
    func unwrapRedirects() {
        let googleRedirect =
            "https://www.google.com/url?q=https%3A%2F%2Fnews.ycombinator.com%2Fitem%3Fid%3D12345%26utm_source%3Dfeed&sa=D&sntz=1"
        let googleResult = URLSanitizer.sanitize(googleRedirect)
        #expect(googleResult.wasUnwrapped)
        #expect(googleResult.cleanURL == "https://news.ycombinator.com/item?id=12345")

        let slackRedirect = "https://slack-redir.net/link?url=https%3A%2F%2Fgithub.com%2Fsauravsz%2Fszcast"
        let slackResult = URLSanitizer.sanitize(slackRedirect)
        #expect(slackResult.wasUnwrapped)
        #expect(slackResult.cleanURL == "https://github.com/sauravsz/szcast")

        let outlookRedirect =
            "https://safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.com%2Freport%3Futm_medium%3Demail&data=05%7C01"
        let outlookResult = URLSanitizer.sanitize(outlookRedirect)
        #expect(outlookResult.wasUnwrapped)
        #expect(outlookResult.cleanURL == "https://example.com/report")
    }

    @Test("Leaves clean URLs and empty input unchanged")
    func cleanAndEmptyInputs() {
        let cleanURL = "https://wikipedia.org/wiki/Swift_(programming_language)"
        let cleanResult = URLSanitizer.sanitize(cleanURL)
        #expect(!cleanResult.hasModifications)
        #expect(cleanResult.cleanURL == cleanURL)

        let emptyResult = URLSanitizer.sanitize("")
        #expect(!emptyResult.hasModifications)
        #expect(emptyResult.cleanURL.isEmpty)

        let wwwResult = URLSanitizer.sanitize("www.example.com/path?utm_source=test")
        #expect(wwwResult.cleanURL == "www.example.com/path")
        #expect(wwwResult.removedParameters == ["utm_source"])
    }

    @Test("Detects, extracts, and sanitizes embedded and angle-bracketed URLs")
    func extractAndSanitizeEmbeddedURLs() {
        let sentence = "Check this out: https://example.com/page?utm_source=twitter and let me know!"
        #expect(URLSanitizer.containsURL(sentence))
        #expect(URLSanitizer.extractURL(from: sentence) == "https://example.com/page?utm_source=twitter")
        #expect(URLSanitizer.sanitize(sentence).cleanURL == "https://example.com/page")

        let bracketed = "<https://github.com/swiftlang?utm_source=gh>"
        #expect(URLSanitizer.sanitize(bracketed).cleanURL == "https://github.com/swiftlang")
        #expect(!URLSanitizer.containsURL("plain text with no link"))
    }
}
