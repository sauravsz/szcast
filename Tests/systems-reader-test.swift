import Foundation

@main
@MainActor
struct SystemsReaderTests {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        testURLParsingAndNormalization()
        testTagParsing()
        await testKeychainAndMissingKey()
        await testSavePayloadAndBatch()
        await testPartialBatchAndInvalidDraftKey()
        await testRateLimitAndAuthFailure()
        await testYouTubeExtractionCascadeAndSync()
        await testSubtitlePriorityTTMLAndGuardrails()
        await testSaveFirstRetryAndSoftErrors()
        testNonFiniteTimestamps()
        testAdvanceFocusIncludesLocation()

        print("SystemsReaderTests: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func testAdvanceFocusIncludesLocation() {
        let draft = SystemsReaderDraft()
        draft.focusedField = nil
        draft.advanceFocus(backwards: false, needsAPIKey: false)
        expect(draft.focusedField == .urls, "Forward tab from nil lands on urls")
        draft.focusedField = nil
        draft.advanceFocus(backwards: true, needsAPIKey: false)
        expect(draft.focusedField == .note, "Backward tab from nil lands on note")

        draft.focusedField = .urls
        draft.advanceFocus(backwards: false, needsAPIKey: false)
        expect(draft.focusedField == .location, "Forward tab moves from urls to location")
        draft.advanceFocus(backwards: false, needsAPIKey: false)
        expect(draft.focusedField == .tags, "Forward tab moves from location to tags")
        draft.advanceFocus(backwards: false, needsAPIKey: false)
        expect(draft.focusedField == .note, "Forward tab moves from tags to note")
        draft.advanceFocus(backwards: false, needsAPIKey: false)
        expect(draft.focusedField == .urls, "Forward tab wraps from note to urls")

        draft.advanceFocus(backwards: true, needsAPIKey: false)
        expect(draft.focusedField == .note, "Backward tab wraps from urls to note")
        draft.advanceFocus(backwards: true, needsAPIKey: false)
        expect(draft.focusedField == .tags, "Backward tab moves from note to tags")
        draft.advanceFocus(backwards: true, needsAPIKey: false)
        expect(draft.focusedField == .location, "Backward tab moves from tags to location")
        draft.advanceFocus(backwards: true, needsAPIKey: false)
        expect(draft.focusedField == .urls, "Backward tab moves from location to urls")

        draft.focusedField = .urls
        draft.advanceFocus(backwards: false, needsAPIKey: true)
        expect(draft.focusedField == .location, "Forward tab with API key visits location")
        draft.advanceFocus(backwards: false, needsAPIKey: true)
        draft.advanceFocus(backwards: false, needsAPIKey: true)
        draft.advanceFocus(backwards: false, needsAPIKey: true)
        expect(draft.focusedField == .apiKey, "Forward tab with API key visits apiKey")
        draft.advanceFocus(backwards: false, needsAPIKey: true)
        expect(draft.focusedField == .urls, "Forward tab with API key wraps to urls")
        draft.advanceFocus(backwards: true, needsAPIKey: true)
        expect(draft.focusedField == .apiKey, "Backward tab with API key wraps to apiKey")
    }

    static func testNonFiniteTimestamps() {
        let gistly = Data(
            (#"{"content":[{"offset":1e30,"text":"bad offset"},"#
                + #"{"start":1e30,"text":"bad start"},{"start":12.4,"text":"ok cue"}]}"#).utf8
        )
        let gistlyCues = SystemsReaderYouTubeExtractor.parseGistlyPayload(gistly, chapters: [])
        expect(gistlyCues.count == 1 && gistlyCues.first?.startSec == 12, "parseGistlyPayload skips non-finite/huge timestamps")

        let ytdlp = Data(#"{"chapters":[{"title":"Bad","start_time":1e30},{"title":"Good","start_time":42.2}]}"#.utf8)
        let meta = SystemsReaderYouTubeExtractor.parseYtDlpMetadata(ytdlp)
        expect(
            meta?.chapters.count == 1 && meta?.chapters.first?.startSec == 42,
            "parseYtDlpMetadata skips non-finite/huge chapter timestamps"
        )

        let json3 = Data(#"{"events":[{"tStartMs":1e25,"segs":[{"utf8":"bad"}]},{"tStartMs":5000,"segs":[{"utf8":"ok"}]}]}"#.utf8)
        let json3Cues = SystemsReaderYouTubeExtractor.parseTimedTextPayload(json3, chapters: [])
        expect(json3Cues.count == 1 && json3Cues.first?.startSec == 5, "parseJSON3Cues skips huge timestamps")

        let xmlText = Data(
            (#"<transcript><text start="1e30">bad</text><text start="inf">bad2</text>"#
                + #"<text start="7.6">ok</text></transcript>"#).utf8
        )
        let xmlCues = SystemsReaderYouTubeExtractor.parseTimedTextPayload(xmlText, chapters: [])
        expect(xmlCues.count == 1 && xmlCues.first?.startSec == 8, "parseXMLCues skips non-finite/huge text start timestamps")

        let ttml = Data(
            (#"<tt><body><div><p begin="1e20ms">bad</p><p begin="1e30s">bad2</p>"#
                + #"<p begin="inf">bad3</p><p begin="9500ms">ok</p></div></body></tt>"#).utf8
        )
        let ttmlCues = SystemsReaderYouTubeExtractor.parseTimedTextPayload(ttml, chapters: [])
        expect(
            ttmlCues.count == 1 && ttmlCues.first?.startSec == 10,
            "parseTimedTextPayload skips non-finite/huge TTML timestamps"
        )
    }

    static func testURLParsingAndNormalization() {
        let extracted = SystemsReaderURLParser.extractHTTPURLs(
            from: """
            Check https://systems-reader.vercel.app/read/123,
            javascript:alert(1)
            file:///etc/passwd
            and https://www.youtube.com/watch?v=UF8uR6Z6KLc.
            https://systems-reader.vercel.app/read/123
            """
        )
        expect(extracted.count == 2, "Extracts two deduplicated HTTP(S) URLs and rejects unsafe schemes")
        expect(extracted.first == "https://systems-reader.vercel.app/read/123", "Strips trailing comma from URL")
        expect(extracted.last == "https://www.youtube.com/watch?v=UF8uR6Z6KLc", "Strips trailing period from URL")

        expect(
            SystemsReaderURLParser.normalizedBaseURL("  https://systems-reader.vercel.app/library  ")?.absoluteString
                == "https://systems-reader.vercel.app",
            "Normalizes instance origin cleanly"
        )
        expect(
            SystemsReaderURLParser.normalizedBaseURL("http://localhost:3000/")?.absoluteString == "http://localhost:3000",
            "Allows http://localhost during local dev"
        )
        expect(
            SystemsReaderURLParser.normalizedBaseURL("http://127.0.0.1:3000/")?.absoluteString == "http://127.0.0.1:3000",
            "Allows http://127.0.0.1 during local dev"
        )
        let parenURLs = SystemsReaderURLParser.extractHTTPURLs(
            from: "Read (https://en.wikipedia.org/wiki/System_(computing)), please!"
        )
        expect(
            parenURLs == ["https://en.wikipedia.org/wiki/System_(computing)"],
            "Preserves balanced parentheses while stripping enclosing wrappers"
        )
        expect(
            SystemsReaderURLParser.normalizedBaseURL("http://example.com") == nil,
            "Rejects plain http non-localhost origin"
        )
    }

    static func testTagParsing() {
        let tags = SystemsReaderURLParser.parseTags("#Systems, reading, Reading , #ios")
        expect(tags == ["systems", "reading", "ios"], "Normalizes hashtags and deduplicates tags case-insensitively")
    }

    static func testKeychainAndMissingKey() async {
        let keychain = KeychainSecretStore(scope: "test.systemsreader.\(UUID().uuidString)")
        let suiteName = "test.systemsreader.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = SystemsReaderService(keychain: keychain, defaults: defaults)
        expect(!service.hasAPIKey, "Starts without stored API key")
        expect(service.apiKey == nil, "API key is nil initially")

        do {
            _ = try await service.savePayload(
                SystemsReaderSavePayload(
                    url: "https://example.com",
                    title: nil,
                    text: nil,
                    selection: nil,
                    note: nil,
                    location: "inbox",
                    tags: nil
                )
            )
            expect(false, "Should fail when API key missing")
        } catch SystemsReaderService.ServiceError.missingAPIKey {
            expect(true, "Throws missingAPIKey when no token stored")
        } catch {
            expect(false, "Unexpected error: \(error)")
        }

        service.apiKey = "sr_live_test_123456"
        expect(service.hasAPIKey, "Detects saved API key")
        expect(service.apiKey == "sr_live_test_123456", "Reads back trimmed API key")

        service.apiKey = nil
        expect(!service.hasAPIKey, "Clears API key cleanly")
    }

    static func testSavePayloadAndBatch() async {
        let keychain = KeychainSecretStore(scope: "test.systemsreader.net.\(UUID().uuidString)")
        let suiteName = "test.systemsreader.net.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let capturedHeaders = LockedBox<[String]>([])
        let capturedURLs = LockedBox<[String]>([])

        let service = SystemsReaderService(
            keychain: keychain,
            defaults: defaults,
            transport: { request in
                capturedHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                capturedURLs.append(request.url?.absoluteString ?? "")
                let json = Data("""
                {
                  "ok": true,
                  "id": "doc-1",
                  "title": "Sample Essay",
                  "location": "later",
                  "duplicate": false,
                  "extracted": true,
                  "readerUrl": "/read/doc-1"
                }
                """.utf8)
                guard let targetURL = request.url,
                      let http = HTTPURLResponse(
                          url: targetURL,
                          statusCode: 201,
                          httpVersion: nil,
                          headerFields: nil
                      ) else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                return (json, http)
            }
        )
        service.apiKey = "sr_live_mock_abc"

        do {
            let responses = try await service.saveMultipleURLs(
                ["https://example.com/a", "https://example.com/b"],
                tags: ["essays"],
                location: .later
            )
            expect(responses.count == 2, "Batch save completes both URLs")
            expect(
                capturedHeaders.snapshot().allSatisfy { $0 == "Bearer sr_live_mock_abc" },
                "Attaches Bearer sr_live_ authorization header on every call"
            )
            expect(
                capturedURLs.snapshot().allSatisfy { $0 == "https://systems-reader.vercel.app/api/save" },
                "Targets canonical /api/save endpoint"
            )
        } catch {
            expect(false, "Unexpected save failure: \(error)")
        }
    }

    static func testRateLimitAndAuthFailure() async {
        let keychain = KeychainSecretStore(scope: "test.systemsreader.rl.\(UUID().uuidString)")
        let suiteName = "test.systemsreader.rl.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let attempts = LockedBox<Int>(0)
        let retryService = SystemsReaderService(
            keychain: keychain,
            defaults: defaults,
            transport: { request in
                let count = attempts.increment()
                guard let targetURL = request.url else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                if count == 1 {
                    guard let http429 = HTTPURLResponse(
                        url: targetURL,
                        statusCode: 429,
                        httpVersion: nil,
                        headerFields: ["Retry-After": "0.2"]
                    ) else {
                        throw SystemsReaderService.ServiceError.decodingError
                    }
                    return (Data(), http429)
                }
                let okData = Data(#"{"ok":true,"id":"doc-2","title":"Retried","location":"inbox"}"#.utf8)
                guard let http200 = HTTPURLResponse(
                    url: targetURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                ) else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                return (okData, http200)
            }
        )
        retryService.apiKey = "sr_live_retry"

        do {
            let res = try await retryService.savePayload(
                SystemsReaderSavePayload(
                    url: "https://example.com/retry",
                    title: nil,
                    text: nil,
                    selection: nil,
                    note: nil,
                    location: "inbox",
                    tags: nil
                )
            )
            expect(attempts.value == 2 && res.title == "Retried", "Retries HTTP 429 cleanly once")
        } catch {
            expect(false, "Expected 429 retry to succeed: \(error)")
        }

        let authFailService = SystemsReaderService(
            keychain: keychain,
            defaults: defaults,
            transport: { request in
                let errData = Data(#"{"ok":false,"error":"Invalid or revoked API key."}"#.utf8)
                guard let targetURL = request.url,
                      let http401 = HTTPURLResponse(
                          url: targetURL,
                          statusCode: 401,
                          httpVersion: nil,
                          headerFields: nil
                      ) else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                return (errData, http401)
            }
        )
        authFailService.apiKey = "sr_live_bad"
        do {
            try await authFailService.testConnection()
            expect(false, "Should fail on 401")
        } catch SystemsReaderService.ServiceError.httpError(let status, let msg) {
            expect(status == 401 && msg.contains("Invalid"), "Propagates server 401 error text")
        } catch {
            expect(false, "Unexpected error on 401: \(error)")
        }
    }

    static func testPartialBatchAndInvalidDraftKey() async {
        let keychain = KeychainSecretStore(scope: "test.systemsreader.partial.\(UUID().uuidString)")
        let suiteName = "test.systemsreader.partial.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Partial batch save: one URL returns 500 while the other saves cleanly.
        let partialService = SystemsReaderService(
            keychain: keychain,
            defaults: defaults,
            transport: { request in
                guard let targetURL = request.url else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                let bodyText = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if bodyText.contains("bad.example.com") {
                    let errData = Data(#"{"ok":false,"error":"Upstream timeout"}"#.utf8)
                    guard let http500 = HTTPURLResponse(
                        url: targetURL,
                        statusCode: 502,
                        httpVersion: nil,
                        headerFields: nil
                    ) else {
                        throw SystemsReaderService.ServiceError.decodingError
                    }
                    return (errData, http500)
                }
                let okData = Data(#"{"ok":true,"id":"doc-good","title":"Good Link","location":"inbox"}"#.utf8)
                guard let http201 = HTTPURLResponse(
                    url: targetURL,
                    statusCode: 201,
                    httpVersion: nil,
                    headerFields: nil
                ) else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                return (okData, http201)
            }
        )
        partialService.apiKey = "sr_live_partial"
        do {
            let batch = try await partialService.saveMultipleURLsDetailed(
                ["https://good.example.com", "https://bad.example.com"],
                location: .inbox
            )
            expect(batch.responses.count == 1, "Keeps successful save during partial batch failure")
            expect(batch.failures.count == 1 && batch.failures.first?.url == "https://bad.example.com", "Captures failed URL details cleanly")
        } catch {
            expect(false, "Partial batch should not abort successful URL: \(error)")
        }

        // 2. Draft submission with invalid inline API key must NOT persist the invalid key to Keychain.
        let badKeyKeychain = KeychainSecretStore(scope: "test.systemsreader.badkey.\(UUID().uuidString)")
        let badKeyService = SystemsReaderService(
            keychain: badKeyKeychain,
            defaults: defaults,
            transport: { request in
                guard let targetURL = request.url,
                      let http401 = HTTPURLResponse(
                          url: targetURL,
                          statusCode: 401,
                          httpVersion: nil,
                          headerFields: nil
                      ) else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                let errData = Data(#"{"ok":false,"error":"Invalid API key"}"#.utf8)
                return (errData, http401)
            }
        )
        let draft = SystemsReaderDraft(
            urlsText: "https://example.com/test",
            detectedSource: .manual,
            detectedTitle: nil,
            selectionQuote: nil,
            location: .inbox
        )
        draft.apiKeyInput = "sr_live_wrong_token"
        badKeyService.activeDraft = draft
        let submittedOutcome: SystemsReaderActionOutcome? = await withCheckedContinuation { continuation in
            badKeyService.onDraftSubmitted = { outcome in
                continuation.resume(returning: outcome)
            }
            badKeyService.submitActiveDraft()
        }
        expect(submittedOutcome?.success == false, "Rejects invalid inline key submission")
        expect(!badKeyService.hasAPIKey && badKeyService.apiKey == nil, "Does not persist rejected inline API key to Keychain")
    }

    static func testYouTubeExtractionCascadeAndSync() async {
        // 1. Video ID extraction
        expect(
            SystemsReaderURLParser.extractYouTubeVideoID(from: "https://www.youtube.com/watch?v=c20j229cDGg&t=10") == "c20j229cDGg",
            "Parses standard YouTube watch URL video ID"
        )
        expect(
            SystemsReaderURLParser.extractYouTubeVideoID(from: "https://youtu.be/UF8uR6Z6KLc?si=test") == "UF8uR6Z6KLc",
            "Parses youtu.be short URL video ID"
        )
        expect(
            SystemsReaderURLParser.extractYouTubeVideoID(from: "https://m.youtube.com/shorts/dQw4w9WgXcQ") == "dQw4w9WgXcQ",
            "Parses Shorts URL video ID"
        )
        expect(
            SystemsReaderURLParser.extractYouTubeVideoID(from: "https://example.com/article") == nil,
            "Returns nil for non-YouTube URL"
        )

        // 2. Pure Gistly payload parsing & timedtext parsing
        let gistlySample = Data(
            """
            {"lang":"en","content":[{"text":"Start journaling ","offset":1200},
            {"text":"every morning.","offset":3400},{"text":"Reflect at night.","offset":35000}]}
            """.replacingOccurrences(of: "\n", with: "").utf8
        )
        let gistlySegs = SystemsReaderYouTubeExtractor.parseGistlyPayload(
            gistlySample,
            chapters: [SystemsReaderYouTubeChapter(title: "Intro", startSec: 0)]
        )
        expect(gistlySegs.count == 2, "Groups Gistly ms chunks cleanly into reader segments")
        expect(
            gistlySegs.first?.startSec == 1 && gistlySegs.first?.chapterTitle == "Intro",
            "Converts Gistly ms offset and attaches chapter"
        )
        expect(
            gistlySegs.first?.text == "Start journaling every morning.",
            "Merges consecutive caption chunks cleanly"
        )

        let json3Sample = Data(
            """
            {"events":[{"tStartMs":5000,"segs":[{"utf8":"Use a physical journal."}]},
            {"tStartMs":42000,"segs":[{"utf8":"Keep it honest."}]}]}
            """.replacingOccurrences(of: "\n", with: "").utf8
        )
        let timedSegs = SystemsReaderYouTubeExtractor.parseTimedTextPayload(json3Sample)
        expect(
            timedSegs.count == 2 && timedSegs[0].startSec == 5 && timedSegs[1].startSec == 42,
            "Parses YouTube json3 timedtext cues accurately"
        )

        // 3. Gistly primary hit skips yt-dlp fallback cleanly
        let ytdlpCalled = LockedBox(0)
        let gistlyPrimaryResult = await SystemsReaderYouTubeExtractor.extract(
            for: "https://www.youtube.com/watch?v=c20j229cDGg",
            gistlyAPIKey: "gistly_test_key",
            transport: { request in
                guard let url = request.url,
                      url.host == "api.gist.ly",
                      request.value(forHTTPHeaderField: "x-api-key") == "gistly_test_key",
                      let http200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                return (gistlySample, http200)
            },
            ytDlpRunner: { _, _ in
                _ = ytdlpCalled.increment()
                return nil
            }
        )
        expect(gistlyPrimaryResult?.source == "gistly", "Uses Gistly as primary extractor when configured")
        expect(gistlyPrimaryResult?.segments.count == 2, "Returns extracted Gistly transcript segments")
        expect(ytdlpCalled.value == 0, "Skips yt-dlp fallback when Gistly primary succeeds")

        // 4. When Gistly fails/missing, automatically falls back to yt-dlp and syncs missing transcripts to backend
        let keychain = KeychainSecretStore(scope: "test.systemsreader.sync.\(UUID().uuidString)")
        let suiteName = "test.systemsreader.sync.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let ytdlpMetaJSON = """
        {
          "chapters": [{"title": "1. Just start", "start_time": 0}],
          "automatic_captions": {
            "en": [{"ext": "json3", "url": "https://www.youtube.com/api/timedtext?v=c20j229cDGg&fmt=json3"}]
          }
        }
        """
        let patchedBodyBox = LockedBox<Data?>(nil)
        let syncService = SystemsReaderService(
            keychain: keychain,
            defaults: defaults,
            transport: { request in
                guard let url = request.url else {
                    throw SystemsReaderService.ServiceError.decodingError
                }
                let ok200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if url.host == "api.gist.ly" || url.host == "api.supadata.ai" {
                    let rate429 = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)!
                    return (Data(), rate429)
                }
                if url.host == "www.youtube.com" && url.path == "/api/timedtext" {
                    return (json3Sample, ok200)
                }
                if url.path == "/api/documents" && request.httpMethod == "GET" {
                    let listPayload = Data(
                        """
                        {"ok":true,"documents":[{"id":"doc-yt-1",
                        "url":"https://www.youtube.com/watch?v=c20j229cDGg",
                        "title":"Stoic Journaling","youtube_video_id":"c20j229cDGg","chapters_json":[]}]}
                        """.replacingOccurrences(of: "\n", with: "").utf8
                    )
                    return (listPayload, ok200)
                }
                if url.path == "/api/documents/doc-yt-1" && request.httpMethod == "PATCH" {
                    patchedBodyBox.replace(request.httpBody)
                    return (Data(#"{"ok":true}"#.utf8), ok200)
                }
                throw SystemsReaderService.ServiceError.decodingError
            },
            ytDlpRunner: { _, _ in ytdlpMetaJSON }
        )
        syncService.apiKey = "sr_live_test_sync"
        syncService.gistlyAPIKey = "gistly_quota_exhausted"

        let syncedCount = await syncService.syncMissingYouTubeTranscripts(force: true)
        expect(syncedCount == 1, "Backfills missing YouTube transcript via yt-dlp fallback when Gistly hits 429")
        if let patchedData = patchedBodyBox.value,
           let patchedObj = try? JSONSerialization.jsonObject(with: patchedData) as? [String: Any],
           let segs = patchedObj["transcriptSegments"] as? [[String: Any]],
           let chaps = patchedObj["chapters"] as? [[String: Any]] {
            expect(segs.count == 2 && chaps.count == 1, "PATCH payload carries extracted transcript segments and chapters")
        } else {
            expect(false, "Expected valid PATCH body with transcriptSegments and chapters")
        }
    }

    static func testSubtitlePriorityTTMLAndGuardrails() async {
        // 1. VTT must be chosen before TTML when both appear in the language map.
        let pickedTrackBox = LockedBox<String?>(nil)
        let mixedMeta = """
        {
          "subtitles": {
            "en": [
              {"ext": "ttml", "url": "https://sub.example.com/caption.ttml"},
              {"ext": "vtt", "url": "https://sub.example.com/caption.vtt"}
            ]
          }
        }
        """
        let vttPayload = Data("WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nPrefer WebVTT first\n".utf8)
        let vttResult = await SystemsReaderYouTubeExtractor.extract(
            for: "https://www.youtube.com/watch?v=c20j229cDGg",
            gistlyAPIKey: nil,
            transport: { request in
                guard let url = request.url else { throw SystemsReaderService.ServiceError.decodingError }
                let ok200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if url.host == "sub.example.com" {
                    pickedTrackBox.replace(url.path)
                    return (vttPayload, ok200)
                }
                throw SystemsReaderService.ServiceError.decodingError
            },
            ytDlpRunner: { _, _ in mixedMeta }
        )
        expect(pickedTrackBox.value == "/caption.vtt", "Prefers VTT subtitle track over TTML")
        expect(vttResult?.segments.first?.text == "Prefer WebVTT first", "Parses preferred VTT track")

        // 2. TTML <p begin="HH:MM:SS.mmm"> cues parse when only TTML is available.
        let ttmlOnlyMeta = """
        {
          "subtitles": {
            "en": [{"ext": "ttml", "url": "https://sub.example.com/only.ttml"}]
          }
        }
        """
        let ttmlPayload = Data(
            """
            <?xml version="1.0" encoding="utf-8"?>
            <tt xml:lang="en"><body><div>
              <p begin="00:00:05.000" end="00:00:08.000">TTML cue parsed cleanly</p>
            </div></body></tt>
            """.utf8
        )
        let ttmlResult = await SystemsReaderYouTubeExtractor.extract(
            for: "https://www.youtube.com/watch?v=c20j229cDGg",
            gistlyAPIKey: nil,
            transport: { request in
                guard let url = request.url else { throw SystemsReaderService.ServiceError.decodingError }
                let ok200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if url.host == "sub.example.com" {
                    return (ttmlPayload, ok200)
                }
                throw SystemsReaderService.ServiceError.decodingError
            },
            ytDlpRunner: { _, _ in ttmlOnlyMeta }
        )
        expect(
            ttmlResult?.segments.first?.startSec == 5 && ttmlResult?.segments.first?.text == "TTML cue parsed cleanly",
            "Parses TTML timestamped cues when only TTML is returned"
        )

        // 3. Note-only draft save clears stale detectedTitle & selectionQuote instead of uploading stale page context.
        let keychain = KeychainSecretStore(scope: "test.systemsreader.noteonly.\(UUID().uuidString)")
        let suiteName = "test.systemsreader.noteonly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let noteBodyBox = LockedBox<Data?>(nil)
        let patchedPathsBox = LockedBox<[String]>([])
        let noteService = SystemsReaderService(
            keychain: keychain,
            defaults: defaults,
            transport: { request in
                guard let url = request.url else { throw SystemsReaderService.ServiceError.decodingError }
                let ok200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if url.path == "/api/save" {
                    noteBodyBox.replace(request.httpBody)
                    return (Data(#"{"ok":true,"id":"note-1","title":"Pure Note","location":"inbox"}"#.utf8), ok200)
                }
                if url.path == "/api/documents" && request.httpMethod == "GET" {
                    let unsafeDocs = Data(
                        """
                        {"ok":true,"documents":[
                          {"id":"../escape","url":"https://www.youtube.com/watch?v=c20j229cDGg","title":"Bad 1","youtube_video_id":"c20j229cDGg","chapters_json":[]},
                          {"id":"dir/nested","url":"https://www.youtube.com/watch?v=c20j229cDGg","title":"Bad 2","youtube_video_id":"c20j229cDGg","chapters_json":[]}
                        ]}
                        """.replacingOccurrences(of: "\n", with: "").utf8
                    )
                    return (unsafeDocs, ok200)
                }
                if request.httpMethod == "PATCH" {
                    patchedPathsBox.append(url.path)
                    return (Data(#"{"ok":true}"#.utf8), ok200)
                }
                throw SystemsReaderService.ServiceError.decodingError
            },
            ytDlpRunner: { _, _ in mixedMeta }
        )
        noteService.apiKey = "sr_live_note_only"
        let draft = SystemsReaderDraft(
            urlsText: "",
            detectedSource: .browserTab(appName: "Safari"),
            detectedTitle: "Stale Tab Title",
            selectionQuote: "Stale selected text",
            location: .inbox
        )
        draft.noteText = "Pure note content"
        noteService.activeDraft = draft
        _ = await withCheckedContinuation { continuation in
            noteService.onDraftSubmitted = { outcome in continuation.resume(returning: outcome) }
            noteService.submitActiveDraft()
        }
        expect(draft.detectedTitle == nil && draft.selectionQuote == nil, "Note-only save clears stale title and selection quote")
        if let rawNoteBody = noteBodyBox.value,
           let json = try? JSONSerialization.jsonObject(with: rawNoteBody) as? [String: Any] {
            expect(json["title"] == nil && json["selection"] == nil, "Note-only payload omits stale title and selection")
        } else {
            expect(false, "Expected JSON body for note-only save")
        }

        // 4. Unsafe document IDs must never trigger PATCH requests.
        let unsafeSynced = await noteService.syncMissingYouTubeTranscripts(force: true)
        expect(unsafeSynced == 0 && patchedPathsBox.snapshot().isEmpty, "Skips path-traversal document IDs before PATCH")
    }

    static func testSaveFirstRetryAndSoftErrors() async {
        let keychain = KeychainSecretStore(scope: "test.systemsreader.savefirst.\(UUID().uuidString)")
        let suiteName = "test.systemsreader.savefirst.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. YouTube save-first: sends deferExtraction: true immediately without invoking ytDlpRunner inline.
        let ytDlpCalls = LockedBox<Int>(0)
        let savedBodyBox = LockedBox<Data?>(nil)
        let saveFirstService = SystemsReaderService(
            keychain: keychain,
            defaults: defaults,
            transport: { request in
                guard let url = request.url else { throw SystemsReaderService.ServiceError.decodingError }
                if url.path == "/api/save" {
                    savedBodyBox.replace(request.httpBody)
                    let ok201 = HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!
                    return (Data(#"{"ok":true,"id":"yt-fast-1","title":"Fast Video","location":"inbox"}"#.utf8), ok201)
                }
                throw SystemsReaderService.ServiceError.decodingError
            },
            ytDlpRunner: { _, _ in
                _ = ytDlpCalls.increment()
                return nil
            }
        )
        saveFirstService.apiKey = "sr_live_savefirst"
        do {
            let res = try await saveFirstService.savePayload(
                SystemsReaderSavePayload(
                    url: "https://www.youtube.com/watch?v=c20j229cDGg",
                    title: nil,
                    text: nil,
                    selection: nil,
                    note: nil,
                    location: "inbox",
                    tags: nil
                )
            )
            expect(res.id == "yt-fast-1", "Save-first returns saved document immediately")
            expect(ytDlpCalls.value == 0, "Save-first does not block on yt-dlp before returning")
            if let body = savedBodyBox.value,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                expect((json["deferExtraction"] as? Bool) == true, "Encodes deferExtraction: true for URL saves")
            } else {
                expect(false, "Expected encoded save body")
            }
        } catch {
            expect(false, "Save-first YouTube save should not fail: \(error)")
        }

        // 2. Transient 503 then URLError(.timedOut) recover on retry.
        let attemptsBox = LockedBox<Int>(0)
        let retryService = SystemsReaderService(
            keychain: KeychainSecretStore(scope: "test.systemsreader.retry503.\(UUID().uuidString)"),
            defaults: defaults,
            transport: { request in
                guard let url = request.url else { throw SystemsReaderService.ServiceError.decodingError }
                let attempt = attemptsBox.increment()
                if attempt == 1 {
                    let s503 = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
                    return (Data(#"{"ok":false,"error":"Overloaded"}"#.utf8), s503)
                }
                if attempt == 2 {
                    throw URLError(.timedOut)
                }
                let ok200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"ok":true,"id":"retry-ok","title":"Recovered","location":"inbox"}"#.utf8), ok200)
            }
        )
        retryService.apiKey = "sr_live_retry"
        do {
            let recovered = try await retryService.savePayload(
                SystemsReaderSavePayload(
                    url: "https://example.com/retry",
                    title: nil,
                    text: nil,
                    selection: nil,
                    note: nil,
                    location: "inbox",
                    tags: nil
                )
            )
            expect(
                recovered.id == "retry-ok" && attemptsBox.value == 3,
                "Retries transient 503 and timedOut URLError before succeeding"
            )
        } catch {
            expect(false, "Transient retry should succeed on 3rd attempt: \(error)")
        }

        // 3. 2xx response with ok: false surfaces server error message instead of generic decoding error.
        let softFailService = SystemsReaderService(
            keychain: KeychainSecretStore(scope: "test.systemsreader.softfail.\(UUID().uuidString)"),
            defaults: defaults,
            transport: { request in
                guard let url = request.url else { throw SystemsReaderService.ServiceError.decodingError }
                let ok200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"ok":false,"error":"Queue full"}"#.utf8), ok200)
            }
        )
        softFailService.apiKey = "sr_live_softfail"
        do {
            _ = try await softFailService.savePayload(
                SystemsReaderSavePayload(
                    url: "https://example.com/softfail",
                    title: nil,
                    text: nil,
                    selection: nil,
                    note: nil,
                    location: "inbox",
                    tags: nil
                )
            )
            expect(false, "Expected 2xx ok:false to throw ServiceError.httpError")
        } catch SystemsReaderService.ServiceError.httpError(let status, let msg) {
            expect(status == 200 && msg == "Queue full", "Surfaces 2xx ok:false server message cleanly")
        } catch {
            expect(false, "Unexpected error on 2xx ok:false: \(error)")
        }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    var value: T {
        lock.withLock { storage }
    }

    func replace(_ newValue: T) {
        lock.withLock { storage = newValue }
    }

    func append<Element>(_ element: Element) where T == [Element] {
        lock.withLock { storage.append(element) }
    }

    func snapshot() -> T {
        lock.withLock { storage }
    }

    func increment() -> Int where T == Int {
        lock.withLock {
            storage += 1
            return storage
        }
    }
}
