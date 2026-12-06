import AppKit
import Foundation

private final class MockDDGURLProtocol: URLProtocol, @unchecked Sendable {
    struct ResponseStub: Sendable {
        let statusCode: Int
        let data: Data
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> ResponseStub)?

    static func setHandler(_ newHandler: (@Sendable (URLRequest) -> ResponseStub)?) {
        lock.withLock {
            handler = newHandler
        }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let currentHandler = Self.lock.withLock { Self.handler }
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let stub = currentHandler(request)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://quack.duckduckgo.com/api/email/addresses")!,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/2",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@main
@MainActor
struct DuckDuckGoEmailTests {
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

    static func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDDGURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func main() async {
        await testTokenManagement()
        await testGenerateAliasHTTPStatuses()
        await testGenerateAndCopy()
        testDecoding()

        print("DuckDuckGoEmailTests: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func testTokenManagement() async {
        let keychain = KeychainSecretStore(scope: "test.ddg.\(UUID().uuidString)")
        let service = DuckDuckGoEmailService(keychain: keychain, session: makeMockSession())

        expect(!service.hasToken, "Initial service has no token")
        expect(service.token == nil, "Initial token is nil")

        service.token = "Bearer test_bearer_token_12345  \n"
        expect(service.hasToken, "Service detects normalized token")
        expect(service.token == "test_bearer_token_12345", "Bearer prefix and whitespace stripped")

        service.token = "Authorization: Bearer nested_prefix_678"
        expect(service.token == "nested_prefix_678", "Authorization header prefix stripped")

        service.token = "Bearer   "
        expect(!service.hasToken, "Empty Bearer value clears token")
        expect(service.token == nil, "Empty Bearer value does not store token")

        do {
            _ = try await service.generateAlias()
            expect(false, "Should have thrown missingToken error")
        } catch DuckDuckGoEmailService.ServiceError.missingToken {
            expect(true, "Threw expected missingToken error")
        } catch {
            expect(false, "Unexpected error: \(error)")
        }
    }

    static func testGenerateAliasHTTPStatuses() async {
        let keychain = KeychainSecretStore(scope: "test.ddg.\(UUID().uuidString)")
        let service = DuckDuckGoEmailService(keychain: keychain, session: makeMockSession())
        service.token = "valid_token_abc"

        MockDDGURLProtocol.setHandler { request in
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let contentType = request.value(forHTTPHeaderField: "Content-Type")
            let ua = request.value(forHTTPHeaderField: "User-Agent") ?? ""
            guard request.httpMethod == "POST",
                  auth == "Bearer valid_token_abc",
                  contentType == "application/json",
                  ua.contains("Mozilla/5.0") else {
                return .init(statusCode: 400, data: Data("{\"error\":\"bad_headers\"}".utf8))
            }
            return .init(statusCode: 201, data: Data("{\"address\":\"quack201\"}".utf8))
        }

        do {
            let alias = try await service.generateAlias()
            expect(alias == "quack201@duck.com", "HTTP 201 Created parses private alias")
        } catch {
            expect(false, "HTTP 201 Created should succeed, got: \(error)")
        }

        MockDDGURLProtocol.setHandler { _ in
            .init(statusCode: 200, data: Data("{\"address\":\"already@duck.com\"}".utf8))
        }
        do {
            let alias = try await service.generateAlias(customToken: "Bearer valid_token_abc")
            expect(alias == "already@duck.com", "Preserves existing domain when returned")
        } catch {
            expect(false, "HTTP 200 OK should succeed, got: \(error)")
        }

        MockDDGURLProtocol.setHandler { _ in
            .init(statusCode: 401, data: Data("{\"error\":\"invalid_token\"}".utf8))
        }
        do {
            _ = try await service.generateAlias()
            expect(false, "HTTP 401 should throw httpError")
        } catch let DuckDuckGoEmailService.ServiceError.httpError(code, body) {
            expect(code == 401 && body.contains("invalid_token"), "HTTP 401 maps to httpError(401)")
        } catch {
            expect(false, "Expected httpError(401), got: \(error)")
        }

        MockDDGURLProtocol.setHandler { _ in
            .init(statusCode: 201, data: Data("{\"address\":\"   \"}".utf8))
        }
        do {
            _ = try await service.generateAlias()
            expect(false, "Empty address should throw decodingError")
        } catch DuckDuckGoEmailService.ServiceError.decodingError {
            expect(true, "Empty address rejects decodingError")
        } catch {
            expect(false, "Expected decodingError, got: \(error)")
        }
    }

    static func testGenerateAndCopy() async {
        let previousClipboard = NSPasteboard.general.string(forType: .string)
        let keychain = KeychainSecretStore(scope: "test.ddg.\(UUID().uuidString)")
        let service = DuckDuckGoEmailService(keychain: keychain, session: makeMockSession())
        service.token = "valid_token_copy"

        MockDDGURLProtocol.setHandler { _ in
            .init(statusCode: 201, data: Data("{\"address\":\"copytest201\"}".utf8))
        }

        let result = await service.generateAndCopy()
        expect(result.success, "generateAndCopy succeeds on 201")
        expect(result.email == "copytest201@duck.com", "generateAndCopy returns formatted email")
        expect(NSPasteboard.general.string(forType: .string) == "copytest201@duck.com", "Copies alias to clipboard")

        if let previousClipboard {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(previousClipboard, forType: .string)
        }
    }

    static func testDecoding() {
        let json = """
        {"address": "duckie987"}
        """
        guard let decoded = try? JSONDecoder().decode(DuckDuckGoEmailService.GenerateResponse.self, from: Data(json.utf8)) else {
            expect(false, "Failed to decode JSON")
            return
        }
        expect(decoded.address == "duckie987", "Decoded address matches")
        expect("\(decoded.address)@duck.com" == "duckie987@duck.com", "Full email formatted correctly")
    }
}
