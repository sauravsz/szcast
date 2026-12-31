import Foundation
import Synchronization

// Only the unused item model refers to this type in the transport harness.
enum KdbxTotpParser {
    struct Config: Hashable, Sendable {}
}

private struct Step: Sendable {
    let url: String
    let status: Int
    let response: String
    let form: [String: String]

    init(_ url: String, _ status: Int, _ response: String, form: [String: String] = [:]) {
        self.url = url
        self.status = status
        self.response = response
        self.form = form
    }
}

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let queue = Mutex<[Step]>([])

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let step = Self.queue.withLock { steps in
            precondition(!steps.isEmpty, "Unexpected request")
            return steps.removeFirst()
        }
        guard let url = request.url, url.absoluteString == step.url,
              let response = HTTPURLResponse(url: url, statusCode: step.status, httpVersion: nil, headerFields: nil)
        else { fatalError("Incorrect route") }
        precondition(request.value(forHTTPHeaderField: "Device-Type") == "7")
        precondition(request.value(forHTTPHeaderField: "Bitwarden-Client-Name") == "desktop")
        if url.path.hasSuffix("/sync") {
            precondition(request.httpMethod == "GET")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
        } else {
            precondition(request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 2048)
                while true {
                    let count = stream.read(&buffer, maxLength: 2048)
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
            }
            if url.path.hasSuffix("/connect/token") {
                var components = URLComponents()
                guard let query = String(bytes: data, encoding: .utf8) else {
                    fatalError("Invalid UTF-8 query body")
                }
                components.percentEncodedQuery = query
                for (key, value) in step.form {
                    precondition(components.queryItems?.contains(URLQueryItem(name: key, value: value)) == true)
                }
            } else {
                let object = try? JSONDecoder().decode([String: String].self, from: data)
                precondition(object == ["email": "demo@example.invalid"])
            }
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(step.response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct BitwardenAuthTests {
    private static func expectRequests(_ steps: [Step]) {
        FixtureProtocol.queue.withLock {
            precondition($0.isEmpty, "Missing request")
            $0 = steps
        }
    }

    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let api = BitwardenAPIClient(session: session)
        let email = " Demo@Example.Invalid "
        guard let us = BitwardenServerPreset.us.endpoints(), let eu = BitwardenServerPreset.eu.endpoints(),
              let custom = BitwardenServerEndpoints.custom(from: "https://host.invalid:9443/base/#/vault")
        else { fatalError("Invalid endpoint construction") }
        precondition(custom.hostLabel == "host.invalid:9443")
        for pasted in [
            "vault.example.com",
            "https://vault.example.com/",
            "https://vault.example.com/login",
            "https://vault.example.com/admin/",
            "https://vault.example.com/api",
            "https://vault.example.com/identity/",
            "https://vault.example.com/accounts/prelogin/password",
            "https://vault.example.com/#/login?email=demo"
        ] {
            guard let normalized = BitwardenServerEndpoints.custom(from: pasted) else {
                fatalError("Failed to normalize \(pasted)")
            }
            precondition(normalized.vaultBaseURL.absoluteString == "https://vault.example.com")
            precondition(normalized.apiBaseURL.absoluteString == "https://vault.example.com/api")
            precondition(normalized.identityBaseURL.absoluteString == "https://vault.example.com/identity")
            precondition(normalized.hostLabel == "vault.example.com")
        }
        guard let subpath = BitwardenServerEndpoints.custom(from: "https://vault.example.com/pw/api/") else {
            fatalError("Subpath normalization failed")
        }
        precondition(subpath.vaultBaseURL.absoluteString == "https://vault.example.com/pw")
        precondition(BitwardenTwoFactorMethod.authenticator.sanitizeCode("123 456") == "123456")
        precondition(BitwardenTwoFactorMethod.authenticator.sanitizeCode("12-34-56") == "123456")
        precondition(BitwardenTwoFactorMethod.authenticator.isValidCode("123 456"))
        precondition(BitwardenTwoFactorMethod.authenticator.isValidCode("12345678"))
        precondition(!BitwardenTwoFactorMethod.authenticator.isValidCode("1234"))
        precondition(BitwardenTwoFactorMethod.recoveryCode.sanitizeCode("abcd-efgh") == "abcdefgh")
        precondition(!BitwardenTwoFactorMethod.email.isValidCode("   "))
        let current = "https://identity.bitwarden.com/accounts/prelogin/password"
        let previous = "https://identity.bitwarden.com/accounts/prelogin"
        let host = "https://host.invalid:9443/base"
        let flat = #"{"Kdf":0,"KdfIterations":600000}"#
        let nested = #"{"kdfSettings":{"kdfType":1,"iterations":3,"memory":64,"parallelism":4},"salt":"test-salt"}"#
        expectRequests([Step(current, 200, nested)])
        let argon = try await api.prelogin(email: email, endpoints: us)
        precondition(argon == BitwardenKdfConfig(kdf: 1, kdfIterations: 3, kdfMemory: 64, kdfParallelism: 4, salt: "test-salt"))
        expectRequests([Step("https://identity.bitwarden.eu/accounts/prelogin/password", 200, flat)])
        let euConfig = try await api.prelogin(email: email, endpoints: eu)
        precondition(euConfig == .defaultPBKDF2)
        expectRequests([Step(current, 404, ""), Step(previous, 200, flat)])
        _ = try await api.prelogin(email: email, endpoints: us)
        expectRequests([Step(host + "/identity/accounts/prelogin/password", 405, ""),
                        Step(host + "/identity/accounts/prelogin", 404, ""),
                        Step(host + "/api/accounts/prelogin", 200, flat)])
        _ = try await api.prelogin(email: email, endpoints: custom)
        expectRequests([Step(current, 404, ""), Step(previous, 404, "")])
        do {
            _ = try await api.prelogin(email: email, endpoints: us)
            fatalError("Missing endpoint accepted")
        } catch BitwardenError.preloginNotFound {}
        for status in [400, 401, 403, 429, 500] {
            expectRequests([Step(current, status, "{}")])
            do {
                _ = try await api.prelogin(email: email, endpoints: us)
                fatalError("HTTP failure accepted")
            } catch BitwardenError.serverError {}
        }
        for invalid in ["<html>", "{}", #"{"kdf":0}"#, #"{"kdf":false,"kdfIterations":600000}"#,
                        #"{"kdf":1,"kdfIterations":3,"kdfMemory":999999,"kdfParallelism":4}"#,
                        #"{"kdfSettings":{"kdfType":9,"iterations":2},"kdf":0,"kdfIterations":600000}"#] {
            expectRequests([Step(current, 200, invalid)])
            do {
                _ = try await api.prelogin(email: email, endpoints: us)
                fatalError("Invalid prelogin accepted")
            } catch BitwardenError.invalidPrelogin {}
        }
        let tokenURL = host + "/identity/connect/token"
        let token = #"{"access_token":"synthetic","expires_in":3600}"#
        let fields = ["grant_type": "password", "client_id": "desktop", "deviceType": "7",
                      "username": "demo@example.invalid"]
        for (json, expected) in [
            (#"{"error_description":"New device verification required"}"#, BitwardenTwoFactorMethod.newDeviceOtp),
            (#"{"TwoFactorProviders2":{"0":{},"7":{}}}"#, .authenticator),
            (#"{"twoFactorProviders":["1"]}"#, .email)
        ] {
            expectRequests([Step(tokenURL, 400, json, form: fields)])
            do {
                _ = try await api.loginWithPassword(
                    email: email, passwordHash: "fixture", deviceIdentifier: "fixture", endpoints: custom)
                fatalError("Challenge ignored")
            } catch BitwardenError.twoFactorRequired(let challenge) {
                precondition(challenge.selectedProvider == expected)
            }
        }
        expectRequests([
            Step(tokenURL, 200, token, form: fields),
            Step(host + "/api/sync?excludeDomains=true", 200, "{}"),
            Step(tokenURL, 200, token, form: ["grant_type": "refresh_token", "client_id": "desktop"]),
            Step(tokenURL, 200, token, form: [
                "grant_type": "client_credentials", "client_id": "fixture", "deviceType": "7"
            ]),
            Step(host + "/api/sync?excludeDomains=true", 401, "{}")
        ])
        let auth = try await api.loginWithPassword(
            email: email, passwordHash: "fixture", deviceIdentifier: "fixture", endpoints: custom)
        _ = try await api.fetchSync(accessToken: auth.accessToken, endpoints: custom)
        _ = try await api.refreshAccessToken(refreshToken: "fixture", endpoints: custom)
        _ = try await api.loginWithAPIKey(
            clientID: "fixture", clientSecret: "fixture", deviceIdentifier: "fixture", endpoints: custom)
        do {
            _ = try await api.fetchSync(accessToken: auth.accessToken, endpoints: custom)
            fatalError("Expired session accepted")
        } catch BitwardenError.sessionExpired {}
        expectRequests([Step(tokenURL, 400, #"{"error":"invalid_grant"}"#,
                             form: ["grant_type": "refresh_token", "client_id": "desktop"])])
        do {
            _ = try await api.refreshAccessToken(refreshToken: "fixture", endpoints: custom)
            fatalError("Invalid refresh accepted")
        } catch BitwardenError.sessionExpired {}
        expectRequests([Step(tokenURL, 200, #"{"access_token":"synthetic","expires_in":0}"#, form: fields)])
        do {
            _ = try await api.loginWithPassword(
                email: email, passwordHash: "fixture", deviceIdentifier: "fixture", endpoints: custom)
            fatalError("Expired response accepted")
        } catch BitwardenError.sessionExpired {}
        expectRequests([Step(tokenURL, 400, #"{"error_description":"Two-factor token is invalid."}"#, form: fields)])
        do {
            _ = try await api.loginWithPassword(
                email: email, passwordHash: "fixture", twoFactorCode: "111111",
                twoFactorProvider: .authenticator, deviceIdentifier: "fixture", endpoints: custom)
            fatalError("Invalid 2FA accepted")
        } catch BitwardenError.serverError(let message) {
            precondition(message.contains("didn't work"))
        }
        expectRequests([])
        print("PASS  Bitwarden sign-in transport (isolated fixtures)")
    }
}
