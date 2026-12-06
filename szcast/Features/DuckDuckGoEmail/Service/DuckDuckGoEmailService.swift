import AppKit
import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class DuckDuckGoEmailService {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DuckDuckGoEmail")
    private static let accountKey = "token"
    private static let endpointURL = URL(string: "https://quack.duckduckgo.com/api/email/addresses")!
    private static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    @ObservationIgnored private let keychain: KeychainSecretStore
    @ObservationIgnored private let session: URLSession

    private(set) var hasToken: Bool

    init(
        keychain: KeychainSecretStore = .duckDuckGoToken,
        session: URLSession? = nil
    ) {
        self.keychain = keychain
        self.session = session ?? Self.defaultSession
        self.hasToken = (try? keychain.hasSecret(for: Self.accountKey)) ?? false
    }

    static func normalizeToken(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if value.lowercased().hasPrefix("authorization:") {
            value = String(value.dropFirst("authorization:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = value.lowercased()
        if lower == "bearer" {
            return nil
        }
        if lower.hasPrefix("bearer ") || lower.hasPrefix("bearer\t") {
            value = String(value.dropFirst("bearer".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.isEmpty ? nil : value
    }

    var token: String? {
        get {
            Self.normalizeToken(try? keychain.secret(for: Self.accountKey))
        }
        set {
            if let normalized = Self.normalizeToken(newValue) {
                try? keychain.setSecret(normalized, for: Self.accountKey)
                hasToken = true
            } else {
                try? keychain.removeSecret(for: Self.accountKey)
                hasToken = false
            }
        }
    }

    enum ServiceError: LocalizedError, Equatable {
        case missingToken
        case invalidResponse
        case httpError(Int, String)
        case decodingError

        var errorDescription: String? {
            switch self {
            case .missingToken:
                return String(localized: "DuckDuckGo Email token is not configured. Please enter your Bearer token.")
            case .invalidResponse:
                return String(localized: "Invalid response from DuckDuckGo Email API.")
            case .httpError(let code, let msg):
                return String(localized: "DuckDuckGo API error (\(code)): \(msg)")
            case .decodingError:
                return String(localized: "Failed to parse DuckDuckGo address response.")
            }
        }
    }

    struct GenerateResponse: Decodable {
        let address: String
    }

    /// Calls DuckDuckGo Email API to create a new private alias.
    func generateAlias(customToken: String? = nil) async throws -> String {
        guard let activeToken = Self.normalizeToken(customToken) ?? token else {
            throw ServiceError.missingToken
        }

        var request = URLRequest(url: Self.endpointURL)
        request.httpMethod = "POST"
        request.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ServiceError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown HTTP error"
            Self.logger.warning("DuckDuckGo Email API failed with HTTP \(httpResponse.statusCode, privacy: .public)")
            throw ServiceError.httpError(httpResponse.statusCode, errorBody)
        }

        guard let decoded = try? JSONDecoder().decode(GenerateResponse.self, from: data) else {
            throw ServiceError.decodingError
        }

        let address = decoded.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            throw ServiceError.decodingError
        }

        let fullEmail = address.contains("@") ? address : "\(address)@duck.com"
        Self.logger.info("Successfully generated new DuckDuckGo alias")
        return fullEmail
    }

    /// Generates a new alias, copies it to clipboard, and returns confirmation.
    @discardableResult
    func generateAndCopy() async -> (success: Bool, email: String?, message: String) {
        do {
            let email = try await generateAlias()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(email, forType: .string)
            return (true, email, String(localized: "Copied \(email) to clipboard"))
        } catch {
            return (false, nil, error.localizedDescription)
        }
    }
}
