import Foundation

/// Authenticated Bitwarden Identity & REST API client using an injectable URLSession.
struct BitwardenAPIClient: Sendable {
    struct AuthResponse: Sendable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: TimeInterval
        let kdf: BitwardenKdfConfig?
        let protectedKey: String?
        let encryptedPrivateKey: String?
        let twoFactorToken: String?
    }

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Prelogin & Authentication

    func prelogin(email: String, endpoints: BitwardenServerEndpoints) async throws -> BitwardenKdfConfig {
        let url = endpoints.apiBaseURL.appending(path: "accounts/prelogin")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()])

        let (data, response) = try await perform(request)
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .defaultPBKDF2
        }
        return parseKdfConfig(from: json) ?? .defaultPBKDF2
    }

    func loginWithPassword(
        email: String,
        masterPasswordHash: String,
        twoFactorCode: String? = nil,
        twoFactorProvider: BitwardenTwoFactorMethod? = nil,
        rememberTwoFactor: Bool = false,
        rememberedTwoFactorToken: String? = nil,
        deviceIdentifier: String,
        endpoints: BitwardenServerEndpoints
    ) async throws -> AuthResponse {
        var params: [(String, String)] = [
            ("grant_type", "password"),
            ("username", email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
            ("password", masterPasswordHash),
            ("scope", "api offline_access"),
            ("client_id", "connector"),
            ("deviceType", "3"),
            ("deviceIdentifier", deviceIdentifier),
            ("deviceName", "szcast")
        ]
        if let code = twoFactorCode?.trimmingCharacters(in: .whitespacesAndNewlines),
           !code.isEmpty,
           let provider = twoFactorProvider
        {
            if provider == .newDeviceOtp {
                params.append(("newDeviceOtp", code))
            } else {
                params.append(("twoFactorToken", code))
                params.append(("twoFactorProvider", String(provider.rawValue)))
                params.append(("twoFactorRemember", rememberTwoFactor ? "1" : "0"))
            }
        } else if let remembered = rememberedTwoFactorToken?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !remembered.isEmpty
        {
            params.append(("twoFactorToken", remembered))
            params.append(("twoFactorProvider", String(BitwardenTwoFactorMethod.remember.rawValue)))
            params.append(("twoFactorRemember", "1"))
        }
        return try await performTokenRequest(params: params, emailHint: email, endpoints: endpoints)
    }

    func loginWithAPIKey(
        clientID: String,
        clientSecret: String,
        deviceIdentifier: String,
        endpoints: BitwardenServerEndpoints
    ) async throws -> AuthResponse {
        let params: [(String, String)] = [
            ("grant_type", "client_credentials"),
            ("client_id", clientID.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("client_secret", clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("scope", "api"),
            ("deviceType", "3"),
            ("deviceIdentifier", deviceIdentifier),
            ("deviceName", "szcast")
        ]
        return try await performTokenRequest(params: params, emailHint: nil, endpoints: endpoints)
    }

    func refreshAccessToken(
        refreshToken: String,
        endpoints: BitwardenServerEndpoints
    ) async throws -> AuthResponse {
        let params: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", "connector")
        ]
        return try await performTokenRequest(params: params, emailHint: nil, endpoints: endpoints)
    }

    // MARK: - Sync & Cipher/Folder CRUD

    func fetchSync(accessToken: String, endpoints: BitwardenServerEndpoints) async throws -> Data {
        var components = URLComponents(
            url: endpoints.apiBaseURL.appending(path: "sync"),
            resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "excludeDomains", value: "true")]
        guard let url = components?.url else { throw BitwardenError.invalidServerURL }
        let request = authorizedRequest(url: url, method: "GET", accessToken: accessToken)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 {
            throw BitwardenError.sessionExpired
        }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
        return data
    }

    func createCipher(
        _ payload: [String: Any],
        organizationID: String?,
        collectionIDs: [String],
        accessToken: String,
        endpoints: BitwardenServerEndpoints
    ) async throws -> [String: Any] {
        let url: URL
        let bodyDict: [String: Any]
        if let orgID = organizationID, !orgID.isEmpty {
            url = endpoints.apiBaseURL.appending(path: "ciphers/create")
            bodyDict = [
                "cipher": payload,
                "collectionIds": collectionIDs
            ]
        } else {
            url = endpoints.apiBaseURL.appending(path: "ciphers")
            bodyDict = payload
        }
        let body = try JSONSerialization.data(withJSONObject: bodyDict)
        let request = authorizedRequest(url: url, method: "POST", accessToken: accessToken, body: body)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func updateCipher(
        id: String,
        payload: [String: Any],
        accessToken: String,
        endpoints: BitwardenServerEndpoints
    ) async throws -> [String: Any] {
        let url = endpoints.apiBaseURL.appending(path: "ciphers/\(id)")
        let body = try JSONSerialization.data(withJSONObject: payload)
        let request = authorizedRequest(url: url, method: "PUT", accessToken: accessToken, body: body)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        if response.statusCode == 409 || response.statusCode == 412 {
            throw BitwardenError.serverError(String(localized: "Item changed on the server. Sync and reopen it."))
        }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func softDeleteCipher(id: String, accessToken: String, endpoints: BitwardenServerEndpoints) async throws {
        let url = endpoints.apiBaseURL.appending(path: "ciphers/\(id)/delete")
        let request = authorizedRequest(url: url, method: "PUT", accessToken: accessToken)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
    }

    func restoreCipher(id: String, accessToken: String, endpoints: BitwardenServerEndpoints) async throws {
        let url = endpoints.apiBaseURL.appending(path: "ciphers/\(id)/restore")
        let request = authorizedRequest(url: url, method: "PUT", accessToken: accessToken)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
    }

    func deleteCipherPermanently(id: String, accessToken: String, endpoints: BitwardenServerEndpoints) async throws {
        let url = endpoints.apiBaseURL.appending(path: "ciphers/\(id)")
        let request = authorizedRequest(url: url, method: "DELETE", accessToken: accessToken)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
    }

    func createFolder(
        encryptedName: String,
        accessToken: String,
        endpoints: BitwardenServerEndpoints
    ) async throws -> String? {
        let url = endpoints.apiBaseURL.appending(path: "folders")
        let body = try JSONSerialization.data(withJSONObject: ["name": encryptedName])
        let request = authorizedRequest(url: url, method: "POST", accessToken: accessToken, body: body)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["id"] as? String) ?? (json["Id"] as? String)
    }

    func renameFolder(
        id: String, encryptedName: String, accessToken: String, endpoints: BitwardenServerEndpoints
    ) async throws {
        let url = endpoints.apiBaseURL.appending(path: "folders").appending(component: id)
        let body = try JSONSerialization.data(withJSONObject: ["name": encryptedName])
        let request = authorizedRequest(url: url, method: "PUT", accessToken: accessToken, body: body)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
    }

    func deleteFolder(id: String, accessToken: String, endpoints: BitwardenServerEndpoints) async throws {
        let url = endpoints.apiBaseURL.appending(path: "folders/\(id)")
        let request = authorizedRequest(url: url, method: "DELETE", accessToken: accessToken)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
    }

    // MARK: - Private HTTP Helpers

    private func performTokenRequest(
        params: [(String, String)],
        emailHint: String?,
        endpoints: BitwardenServerEndpoints
    ) async throws -> AuthResponse {
        let url = endpoints.identityBaseURL.appending(path: "connect/token")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncodedData(params)

        let (data, response) = try await perform(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if (200..<300).contains(response.statusCode) {
                throw BitwardenError.serverError("Unexpected empty token response from Bitwarden.")
            }
            throw parseServerError(data: data, statusCode: response.statusCode)
        }

        if let challenge = parseTwoFactorChallenge(json: json, emailHint: emailHint) {
            throw BitwardenError.twoFactorRequired(challenge)
        }

        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }

        guard let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
        let refreshToken = json["refresh_token"] as? String
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        let kdf = parseKdfConfig(from: json)
        let protectedKey = (json["Key"] as? String) ?? (json["key"] as? String)
        let encryptedPrivateKey = (json["PrivateKey"] as? String) ?? (json["privateKey"] as? String)
        let twoFactorToken = (json["TwoFactorToken"] as? String) ?? (json["twoFactorToken"] as? String)

        return AuthResponse(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresIn: expiresIn,
            kdf: kdf,
            protectedKey: protectedKey,
            encryptedPrivateKey: encryptedPrivateKey,
            twoFactorToken: twoFactorToken)
    }

    private func authorizedRequest(
        url: URL,
        method: String,
        accessToken: String,
        body: Data? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, rawResponse) = try await session.data(for: request)
        guard let http = rawResponse as? HTTPURLResponse else {
            throw BitwardenError.serverError("Invalid HTTP response from Bitwarden server.")
        }
        return (data, http)
    }

    private func formEncodedData(_ params: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private func parseKdfConfig(from json: [String: Any]) -> BitwardenKdfConfig? {
        let kdf = (json["kdf"] as? NSNumber)?.intValue
            ?? (json["Kdf"] as? NSNumber)?.intValue
        guard let kdf else { return nil }
        let iterations = (json["kdfIterations"] as? NSNumber)?.intValue
            ?? (json["KdfIterations"] as? NSNumber)?.intValue ?? 600_000
        let memory = (json["kdfMemory"] as? NSNumber)?.intValue
            ?? (json["KdfMemory"] as? NSNumber)?.intValue
        let parallelism = (json["kdfParallelism"] as? NSNumber)?.intValue
            ?? (json["KdfParallelism"] as? NSNumber)?.intValue
        return BitwardenKdfConfig(
            kdf: kdf,
            kdfIterations: iterations,
            kdfMemory: memory,
            kdfParallelism: parallelism)
    }

    private func parseTwoFactorChallenge(
        json: [String: Any],
        emailHint: String?
    ) -> BitwardenTwoFactorChallenge? {
        // Check New Device OTP trigger first
        let errorModel = json["ErrorModel"] as? [String: Any] ?? json["errorModel"] as? [String: Any]
        let errorModelMsg = (errorModel?["Message"] as? String)
            ?? (errorModel?["message"] as? String) ?? ""
        if errorModelMsg.localizedCaseInsensitiveContains("new device verification") {
            return BitwardenTwoFactorChallenge(
                providers: [.newDeviceOtp],
                selectedProvider: .newDeviceOtp,
                emailHint: emailHint,
                isNewDeviceVerification: true)
        }

        // Standard TwoFactorProviders list (strings or ints)
        var rawProviders: [Int] = []
        if let arr = (json["TwoFactorProviders"] as? [Any]) ?? (json["twoFactorProviders"] as? [Any]) {
            for elem in arr {
                if let intVal = elem as? Int {
                    rawProviders.append(intVal)
                } else if let strVal = elem as? String, let intVal = Int(strVal) {
                    rawProviders.append(intVal)
                }
            }
        }
        guard !rawProviders.isEmpty else { return nil }
        let providers = rawProviders.compactMap { BitwardenTwoFactorMethod(rawValue: $0) }
        guard !providers.isEmpty else { return nil }
        let preferred = providers.first(where: \.isCodeSupported) ?? providers[0]
        return BitwardenTwoFactorChallenge(
            providers: providers,
            selectedProvider: preferred,
            emailHint: emailHint,
            isNewDeviceVerification: false)
    }

    private func parseServerError(data: Data, statusCode: Int) -> BitwardenError {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let errorModel = (json["ErrorModel"] as? [String: Any]) ?? (json["errorModel"] as? [String: Any])
            let modelMsg = (errorModel?["Message"] as? String) ?? (errorModel?["message"] as? String)
            let desc = json["error_description"] as? String
            let message = (json["message"] as? String) ?? (json["Message"] as? String)
            let combined = modelMsg ?? desc ?? message
            if let combined, !combined.isEmpty {
                if combined.localizedCaseInsensitiveContains("invalid_username_or_password")
                    || combined.localizedCaseInsensitiveContains("username or password is incorrect")
                {
                    return .invalidMasterPassword
                }
                return .serverError(combined)
            }
            if let errCode = json["error"] as? String, !errCode.isEmpty {
                return .serverError(errCode)
            }
        }
        return .serverError("Bitwarden server error (HTTP \(statusCode)).")
    }
}
