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

        print("SystemsReaderTests: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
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
