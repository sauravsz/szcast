import AppKit
import Foundation
import Observation
import OSLog

@Observable
@MainActor
final class SystemsReaderService {
    typealias RequestTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    enum ServiceError: LocalizedError, Equatable, Sendable {
        case missingAPIKey
        case invalidBaseURL
        case invalidInput(String)
        case httpError(Int, String)
        case decodingError

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return String(localized: "Systems Reader API key is not configured. Add your sr_live_ key in Settings.")
            case .invalidBaseURL:
                return String(localized: "Systems Reader URL must use https:// (or http://localhost).")
            case .invalidInput(let msg):
                return msg
            case .httpError(let status, let msg):
                return "Systems Reader API error (\(status)): \(msg)"
            case .decodingError:
                return String(localized: "Unexpected response from Systems Reader API.")
            }
        }
    }

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "SystemsReader")
    private static let keychainAccount = "api-key"

    private let keychain: KeychainSecretStore
    private let defaults: UserDefaults
    @ObservationIgnored private let transport: RequestTransport

    /// Active draft owned by the palette Save screen so `PaletteWindowController` can submit on `⌘↩`.
    var activeDraft: SystemsReaderDraft?

    /// Notifies hosts when `submitActiveDraft` finishes asynchronously after keyboard invocation.
    @ObservationIgnored var onDraftSubmitted: ((SystemsReaderActionOutcome) -> Void)?

    init(
        keychain: KeychainSecretStore = .systemsReaderAPIKeys,
        defaults: UserDefaults = .standard,
        transport: RequestTransport? = nil
    ) {
        self.keychain = keychain
        self.defaults = defaults
        self.transport = transport ?? Self.defaultTransport
    }

    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    @Sendable
    private static func defaultTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await sharedSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ServiceError.decodingError
        }
        return (data, http)
    }

    var apiKey: String? {
        get { try? keychain.secret(for: Self.keychainAccount) }
        set {
            if let cleaned = newValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cleaned.isEmpty {
                try? keychain.setSecret(cleaned, for: Self.keychainAccount)
            } else {
                try? keychain.removeSecret(for: Self.keychainAccount)
            }
        }
    }

    var hasAPIKey: Bool {
        (try? keychain.hasSecret(for: Self.keychainAccount)) ?? false
    }

    var baseURLString: String {
        get {
            let stored = defaults.string(forKey: AppSettingsKey.systemsReaderBaseURL.rawValue)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : SystemsReaderURLParser.defaultBaseURL
        }
        set {
            let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(
                cleaned.isEmpty ? SystemsReaderURLParser.defaultBaseURL : cleaned,
                forKey: AppSettingsKey.systemsReaderBaseURL.rawValue
            )
        }
    }

    var defaultLocation: SystemsReaderSaveLocation {
        get {
            let raw = defaults.string(forKey: AppSettingsKey.systemsReaderDefaultLocation.rawValue)
            return raw.flatMap(SystemsReaderSaveLocation.init(rawValue:)) ?? .inbox
        }
        set {
            defaults.set(newValue.rawValue, forKey: AppSettingsKey.systemsReaderDefaultLocation.rawValue)
        }
    }

    func prepareDraft(frontmostApp: NSRunningApplication?) -> SystemsReaderDraft {
        let detected = SystemsReaderSourceDetector.detectPrefill(frontmostApp: frontmostApp)
        let draft = SystemsReaderDraft(
            urlsText: detected.urls.joined(separator: "\n"),
            detectedSource: detected.source,
            detectedTitle: detected.title,
            selectionQuote: detected.selectionQuote,
            location: defaultLocation
        )
        activeDraft = draft
        return draft
    }

    struct BatchSaveFailure: Equatable, Sendable {
        let url: String
        let message: String
    }

    struct BatchSaveResult: Equatable, Sendable {
        let responses: [SystemsReaderSaveResponse]
        let failures: [BatchSaveFailure]
    }

    private enum BatchEntryOutcome: Sendable {
        case saved(SystemsReaderSaveResponse)
        case failed(url: String, error: any Error)
    }

    func submitActiveDraft() {
        guard let draft = activeDraft, draft.canSubmit else { return }
        var pendingKeyCandidate: String?
        if !hasAPIKey {
            let candidateKey = draft.apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidateKey.isEmpty else {
                draft.errorMessage = ServiceError.missingAPIKey.localizedDescription
                return
            }
            pendingKeyCandidate = candidateKey
        }

        draft.errorMessage = nil
        draft.isSubmitting = true

        let urls = draft.parsedURLs
        let tags = SystemsReaderURLParser.parseTags(draft.tagsText)
        let note = draft.noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let quote = draft.selectionQuote?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = draft.detectedTitle
        let location = draft.location

        Task { [weak self] in
            guard let self else { return }
            let outcome: SystemsReaderActionOutcome
            do {
                if !urls.isEmpty {
                    let batch = try await self.saveMultipleURLsDetailed(
                        urls,
                        title: urls.count == 1 ? title : nil,
                        selection: urls.count == 1 ? quote : nil,
                        note: note.isEmpty ? nil : note,
                        tags: tags.isEmpty ? nil : tags,
                        location: location,
                        apiKeyOverride: pendingKeyCandidate
                    )
                    if let pendingKeyCandidate, !batch.responses.isEmpty {
                        self.apiKey = pendingKeyCandidate
                    }
                    outcome = self.summarizeBatch(
                        batch.responses,
                        failures: batch.failures,
                        location: location
                    )
                } else {
                    let response = try await self.savePayload(
                        SystemsReaderSavePayload(
                            url: nil,
                            title: title,
                            text: note,
                            selection: quote,
                            note: nil,
                            location: location.rawValue,
                            tags: tags.isEmpty ? nil : tags
                        ),
                        apiKeyOverride: pendingKeyCandidate
                    )
                    if let pendingKeyCandidate {
                        self.apiKey = pendingKeyCandidate
                    }
                    outcome = self.summarizeSingle(response, fallbackLocation: location)
                }
                draft.isSubmitting = false
                if outcome.success {
                    self.activeDraft = nil
                }
                self.onDraftSubmitted?(outcome)
            } catch {
                draft.isSubmitting = false
                draft.errorMessage = error.localizedDescription
                self.onDraftSubmitted?(
                    SystemsReaderActionOutcome(
                        success: false,
                        message: error.localizedDescription,
                        savedTitle: nil,
                        readerURL: nil
                    )
                )
            }
        }
    }

    // MARK: - Headless Quick Commands

    func saveFromClipboard() async -> SystemsReaderActionOutcome {
        let urls = SystemsReaderSourceDetector.readClipboardURLs()
        guard !urls.isEmpty else {
            return SystemsReaderActionOutcome(
                success: false,
                message: String(localized: "No HTTP/HTTPS URL found in clipboard."),
                savedTitle: nil,
                readerURL: nil
            )
        }
        do {
            let batch = try await saveMultipleURLsDetailed(urls, location: defaultLocation)
            return summarizeBatch(batch.responses, failures: batch.failures, location: defaultLocation)
        } catch {
            return SystemsReaderActionOutcome(
                success: false,
                message: error.localizedDescription,
                savedTitle: nil,
                readerURL: nil
            )
        }
    }

    func saveFromSelection(frontmostApp: NSRunningApplication?) async -> SystemsReaderActionOutcome {
        let context = SystemsReaderSourceDetector.readSelectedContext(frontmostApp: frontmostApp)
        do {
            if !context.urls.isEmpty {
                let batch = try await saveMultipleURLsDetailed(context.urls, location: defaultLocation)
                return summarizeBatch(batch.responses, failures: batch.failures, location: defaultLocation)
            }
            guard let selected = context.selectedText else {
                return SystemsReaderActionOutcome(
                    success: false,
                    message: String(localized: "No text or URL currently selected."),
                    savedTitle: nil,
                    readerURL: nil
                )
            }
            let payload: SystemsReaderSavePayload
            if let tab = context.browserTab {
                payload = SystemsReaderSavePayload(
                    url: tab.url,
                    title: tab.title,
                    text: nil,
                    selection: selected,
                    note: nil,
                    location: defaultLocation.rawValue,
                    tags: nil
                )
            } else {
                payload = SystemsReaderSavePayload(
                    url: nil,
                    title: context.windowTitle,
                    text: selected,
                    selection: nil,
                    note: nil,
                    location: defaultLocation.rawValue,
                    tags: nil
                )
            }
            let response = try await savePayload(payload)
            return summarizeSingle(response, fallbackLocation: defaultLocation)
        } catch {
            return SystemsReaderActionOutcome(
                success: false,
                message: error.localizedDescription,
                savedTitle: nil,
                readerURL: nil
            )
        }
    }

    func saveFromActiveBrowserTab(frontmostApp: NSRunningApplication?) async -> SystemsReaderActionOutcome {
        guard let tab = SystemsReaderSourceDetector.activeBrowserTab(in: frontmostApp ?? FrontmostApp.current) else {
            return SystemsReaderActionOutcome(
                success: false,
                message: String(localized: "No active browser tab URL detected."),
                savedTitle: nil,
                readerURL: nil
            )
        }
        do {
            let response = try await savePayload(
                SystemsReaderSavePayload(
                    url: tab.url,
                    title: tab.title,
                    text: nil,
                    selection: nil,
                    note: nil,
                    location: defaultLocation.rawValue,
                    tags: nil
                )
            )
            return summarizeSingle(response, fallbackLocation: defaultLocation)
        } catch {
            return SystemsReaderActionOutcome(
                success: false,
                message: error.localizedDescription,
                savedTitle: nil,
                readerURL: nil
            )
        }
    }

    // MARK: - API Client

    func testConnection() async throws {
        guard let token = apiKey, !token.isEmpty else {
            throw ServiceError.missingAPIKey
        }
        guard let origin = SystemsReaderURLParser.normalizedBaseURL(baseURLString) else {
            throw ServiceError.invalidBaseURL
        }
        let endpoint = origin.appendingPathComponent("api/documents")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "1")]
        guard let url = components?.url else {
            throw ServiceError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await transport(request)
        guard (200...299).contains(response.statusCode) else {
            throw ServiceError.httpError(response.statusCode, extractErrorMessage(from: data))
        }
    }

    func savePayload(
        _ payload: SystemsReaderSavePayload,
        apiKeyOverride: String? = nil
    ) async throws -> SystemsReaderSaveResponse {
        let overrideToken = apiKeyOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedToken = (overrideToken?.isEmpty == false ? overrideToken : nil) ?? apiKey
        guard let token = resolvedToken, !token.isEmpty else {
            throw ServiceError.missingAPIKey
        }
        guard let origin = SystemsReaderURLParser.normalizedBaseURL(baseURLString) else {
            throw ServiceError.invalidBaseURL
        }

        let endpoint = origin.appendingPathComponent("api/save")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, http) = try await executeWithRateLimit(request)
        guard (200...299).contains(http.statusCode) else {
            throw ServiceError.httpError(http.statusCode, extractErrorMessage(from: data))
        }

        guard let decoded = try? JSONDecoder().decode(SystemsReaderSaveResponse.self, from: data),
              decoded.ok else {
            throw ServiceError.decodingError
        }
        Self.logger.info("Saved item to Systems Reader location=\(decoded.location ?? payload.location)")
        return decoded
    }

    func saveMultipleURLs(
        _ urls: [String],
        title: String? = nil,
        selection: String? = nil,
        note: String? = nil,
        tags: [String]? = nil,
        location: SystemsReaderSaveLocation
    ) async throws -> [SystemsReaderSaveResponse] {
        try await saveMultipleURLsDetailed(
            urls,
            title: title,
            selection: selection,
            note: note,
            tags: tags,
            location: location
        ).responses
    }

    func saveMultipleURLsDetailed(
        _ urls: [String],
        title: String? = nil,
        selection: String? = nil,
        note: String? = nil,
        tags: [String]? = nil,
        location: SystemsReaderSaveLocation,
        apiKeyOverride: String? = nil
    ) async throws -> BatchSaveResult {
        guard !urls.isEmpty else {
            throw ServiceError.invalidInput(String(localized: "Enter at least one valid URL."))
        }

        var results: [SystemsReaderSaveResponse] = []
        var failures: [(url: String, error: any Error)] = []
        // Process in bounded batches of 3 so multi-link saves never overload the origin.
        for start in stride(from: 0, to: urls.count, by: 3) {
            let chunk = Array(urls[start..<min(start + 3, urls.count)])
            let batchOutcomes = await withTaskGroup(of: BatchEntryOutcome.self) { group in
                for item in chunk {
                    group.addTask { [self] in
                        do {
                            let response = try await self.savePayload(
                                SystemsReaderSavePayload(
                                    url: item,
                                    title: urls.count == 1 ? title : nil,
                                    text: nil,
                                    selection: urls.count == 1 ? selection : nil,
                                    note: note,
                                    location: location.rawValue,
                                    tags: tags
                                ),
                                apiKeyOverride: apiKeyOverride
                            )
                            return .saved(response)
                        } catch {
                            return .failed(url: item, error: error)
                        }
                    }
                }
                var collected: [BatchEntryOutcome] = []
                for await outcome in group {
                    collected.append(outcome)
                }
                return collected
            }

            for outcome in batchOutcomes {
                switch outcome {
                case .saved(let response):
                    results.append(response)
                case .failed(let url, let error):
                    failures.append((url: url, error: error))
                }
            }
        }

        if results.isEmpty, let firstFailure = failures.first {
            throw firstFailure.error
        }

        return BatchSaveResult(
            responses: results,
            failures: failures.map { BatchSaveFailure(url: $0.url, message: $0.error.localizedDescription) }
        )
    }

    private func executeWithRateLimit(
        _ request: URLRequest,
        attempt: Int = 0
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, http) = try await transport(request)
        if http.statusCode == 429, attempt == 0 {
            let rawRetry = http.value(forHTTPHeaderField: "Retry-After") ?? "2"
            let seconds = min(max(Double(rawRetry) ?? 2, 0.2), 10)
            try await Task.sleep(for: .seconds(seconds))
            return try await executeWithRateLimit(request, attempt: attempt + 1)
        }
        return (data, http)
    }

    private func extractErrorMessage(from data: Data) -> String {
        if let decoded = try? JSONDecoder().decode(SystemsReaderSaveResponse.self, from: data),
           let msg = decoded.error, !msg.isEmpty {
            return msg
        }
        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return String(text.prefix(160))
        }
        return "Request failed"
    }

    private func summarizeSingle(
        _ response: SystemsReaderSaveResponse,
        fallbackLocation: SystemsReaderSaveLocation
    ) -> SystemsReaderActionOutcome {
        let loc = (response.location ?? fallbackLocation.rawValue).capitalized
        let title = response.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (title?.isEmpty == false) ? title! : "Saved item"
        let baseOrigin = SystemsReaderURLParser.normalizedBaseURL(baseURLString)
        let readerURL = response.readerUrl.flatMap { path in
            baseOrigin.flatMap { URL(string: path, relativeTo: $0)?.absoluteURL }
        }

        if response.duplicate == true {
            return SystemsReaderActionOutcome(
                success: true,
                message: "Already in \(loc): \(label)",
                savedTitle: label,
                readerURL: readerURL
            )
        }
        return SystemsReaderActionOutcome(
            success: true,
            message: "Saved to \(loc): \(label)",
            savedTitle: label,
            readerURL: readerURL
        )
    }

    private func summarizeBatch(
        _ responses: [SystemsReaderSaveResponse],
        failures: [BatchSaveFailure] = [],
        location: SystemsReaderSaveLocation
    ) -> SystemsReaderActionOutcome {
        if failures.isEmpty, responses.count == 1, let single = responses.first {
            return summarizeSingle(single, fallbackLocation: location)
        }
        let duplicates = responses.filter { $0.duplicate == true }.count
        let fresh = responses.count - duplicates
        var msg = duplicates > 0
            ? "Saved \(fresh) link(s) to \(location.title) (\(duplicates) already saved)"
            : "Saved \(responses.count) link(s) to \(location.title)"
        if let firstFailure = failures.first {
            msg += "; \(failures.count) failed (\(firstFailure.message))"
        }
        return SystemsReaderActionOutcome(
            success: !responses.isEmpty,
            message: msg,
            savedTitle: nil,
            readerURL: nil
        )
    }
}
