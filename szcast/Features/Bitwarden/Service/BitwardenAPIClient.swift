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

    struct AttachmentMetadataResponse: Sendable {
        let id: String?
        let url: String?
        let fileName: String?
        let size: Int64?
        let sizeName: String?
        let key: String?
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        nonisolated func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let desktopClient = "desktop"
    private static let macOSDevice = "7"
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 30
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Prelogin & Authentication

    func prelogin(email: String, endpoints: BitwardenServerEndpoints) async throws -> BitwardenKdfConfig {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { throw BitwardenError.missingCredentials }
        let body = try JSONSerialization.data(withJSONObject: ["email": normalized])
        for url in endpoints.passwordPreloginURLs {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let (data, response) = try await perform(request)
            // Older self-hosted versions may expose only the previous route.
            if [404, 405].contains(response.statusCode) { continue }
            guard (200..<300).contains(response.statusCode) else {
                throw parseServerError(data: data, statusCode: response.statusCode)
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let config = parseKdfConfig(from: json) else { throw BitwardenError.invalidPrelogin }
            return config
        }
        throw BitwardenError.preloginNotFound
    }

    func loginWithPassword(
        email: String,
        passwordHash: String,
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
            ("password", passwordHash),
            ("scope", "api offline_access"),
            ("client_id", Self.desktopClient),
            ("deviceType", Self.macOSDevice),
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
            ("deviceType", Self.macOSDevice),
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
            ("client_id", Self.desktopClient)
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

    func updateCipherCollections(
        id: String,
        collectionIDs: [String],
        accessToken: String,
        endpoints: BitwardenServerEndpoints
    ) async throws {
        let url = endpoints.apiBaseURL.appending(path: "ciphers/\(id)/collections")
        let body = try JSONSerialization.data(withJSONObject: ["collectionIds": collectionIDs])
        let request = authorizedRequest(url: url, method: "PUT", accessToken: accessToken, body: body)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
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

    // MARK: - Encrypted Attachments

    func fetchAttachmentMetadata(
        cipherID: String,
        attachmentID: String,
        accessToken: String,
        endpoints: BitwardenServerEndpoints
    ) async throws -> AttachmentMetadataResponse {
        guard isSafePathComponent(cipherID), isSafePathComponent(attachmentID) else {
            throw BitwardenError.serverError(String(localized: "Invalid attachment identifier."))
        }
        let url = endpoints.apiBaseURL
            .appending(path: "ciphers")
            .appending(component: cipherID)
            .appending(path: "attachment")
            .appending(component: attachmentID)
        let request = authorizedRequest(url: url, method: "GET", accessToken: accessToken)
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(response.statusCode) else {
            throw parseServerError(data: data, statusCode: response.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BitwardenError.serverError(String(localized: "Invalid attachment metadata response."))
        }
        let sizeNum: Int64? = {
            if let value = (json["size"] ?? json["Size"]) as? NSNumber { return value.int64Value }
            if let str = (json["size"] ?? json["Size"]) as? String { return Int64(str) }
            return nil
        }()
        return AttachmentMetadataResponse(
            id: (json["id"] as? String) ?? (json["Id"] as? String),
            url: (json["url"] as? String) ?? (json["Url"] as? String),
            fileName: (json["fileName"] as? String) ?? (json["FileName"] as? String),
            size: sizeNum,
            sizeName: (json["sizeName"] as? String) ?? (json["SizeName"] as? String),
            key: (json["key"] as? String) ?? (json["Key"] as? String))
    }

    func downloadAttachmentData(
        from rawURL: String,
        accessToken: String,
        endpoints: BitwardenServerEndpoints,
        maxBytes: Int64 = BitwardenAttachmentPolicy.maxAttachmentBytes
    ) async throws -> Data {
        guard maxBytes >= 0,
              let url = BitwardenAttachmentPolicy.validatedDownloadURL(rawURL, apiBaseURL: endpoints.apiBaseURL)
        else {
            throw BitwardenError.serverError(String(localized: "Attachment download URL was rejected."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.macOSDevice, forHTTPHeaderField: "Device-Type")
        request.setValue(Self.desktopClient, forHTTPHeaderField: "Bitwarden-Client-Name")
        if BitwardenAttachmentPolicy.shouldSendAuthorizationHeader(to: url, apiBaseURL: endpoints.apiBaseURL) {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        let (bytes, rawResponse) = try await session.bytes(for: request, delegate: NoRedirects())
        guard let http = rawResponse as? HTTPURLResponse else {
            throw BitwardenError.serverError("Invalid HTTP response from Bitwarden server.")
        }
        if http.statusCode == 401 { throw BitwardenError.sessionExpired }
        guard (200..<300).contains(http.statusCode) else {
            throw BitwardenError.serverError("Bitwarden server error (HTTP \(http.statusCode)).")
        }
        if http.expectedContentLength > maxBytes {
            throw BitwardenError.serverError(String(localized: "Attachment exceeds the maximum allowed size."))
        }
        var buffer = Data()
        if http.expectedContentLength > 0 && http.expectedContentLength <= maxBytes {
            buffer.reserveCapacity(Int(http.expectedContentLength))
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            guard Int64(buffer.count) < maxBytes else {
                throw BitwardenError.serverError(String(localized: "Attachment exceeds the maximum allowed size."))
            }
            buffer.append(byte)
        }
        return buffer
    }

    private func isSafePathComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && !value.contains("..") && !value.contains("/") && !value.contains("\\")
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

        if params.contains(where: { $0.0 == "grant_type" && $0.1 == "refresh_token" }),
           response.statusCode == 401 || json["error"] as? String == "invalid_grant" {
            throw BitwardenError.sessionExpired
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
        guard expiresIn.isFinite, expiresIn > 0 else { throw BitwardenError.sessionExpired }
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
        var request = request
        request.setValue(Self.macOSDevice, forHTTPHeaderField: "Device-Type")
        request.setValue(Self.desktopClient, forHTTPHeaderField: "Bitwarden-Client-Name")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, rawResponse) = try await session.data(for: request, delegate: NoRedirects())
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
        let nested = json["kdfSettings"] ?? json["KdfSettings"]
        guard nested == nil || nested is NSNull || nested is [String: Any] else { return nil }
        let fields = nested as? [String: Any] ?? json
        func number(_ key: String) -> Int? {
            let camel = key.prefix(1).lowercased() + key.dropFirst()
            guard let value = (fields[camel] ?? fields[key]) as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return value as? Int
        }
        let modern = nested is [String: Any]
        guard let kind = number(modern ? "KdfType" : "Kdf"),
              let iterations = number(modern ? "Iterations" : "KdfIterations") else { return nil }
        let salt = json["salt"] ?? json["Salt"]
        if let salt, !(salt is NSNull) {
            guard let string = salt as? String, !string.isEmpty, string.utf8.count <= 1024 else { return nil }
        }
        let config = BitwardenKdfConfig(
            kdf: kind, kdfIterations: iterations,
            kdfMemory: number(modern ? "Memory" : "KdfMemory"),
            kdfParallelism: number(modern ? "Parallelism" : "KdfParallelism"),
            salt: salt as? String)
        return config.isSupported ? config : nil
    }

    private func parseTwoFactorChallenge(
        json: [String: Any],
        emailHint: String?
    ) -> BitwardenTwoFactorChallenge? {
        // Check New Device OTP trigger first
        let errorModel = json["ErrorModel"] as? [String: Any] ?? json["errorModel"] as? [String: Any]
        let errorModelMsg = (errorModel?["Message"] as? String)
            ?? (errorModel?["message"] as? String) ?? ""
        let description = json["error_description"] as? String ?? ""
        if [errorModelMsg, description].contains(where: { $0.localizedCaseInsensitiveContains("new device verification") }) {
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
        if rawProviders.isEmpty,
           let map = (json["TwoFactorProviders2"] ?? json["twoFactorProviders2"]) as? [String: Any] {
            rawProviders = map.keys.compactMap { Int($0) }.sorted()
        }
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
                    return .invalidVaultPassword
                }
                if combined.localizedCaseInsensitiveContains("two-factor token is invalid")
                    || combined.localizedCaseInsensitiveContains("invalid verification code")
                    || combined.localizedCaseInsensitiveContains("two factor token is invalid")
                {
                    return .serverError(String(localized: "That code didn't work. Check the latest code and try again."))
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
