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
                return String(localized: "Systems Reader URL must use https:// (or http://localhost or http://127.0.0.1).")
            case .invalidInput(let msg):
                return msg
            case .httpError(let status, let msg):
                return String(localized: "Systems Reader API error (\(status)): \(msg)")
            case .decodingError:
                return String(localized: "Unexpected response from Systems Reader API.")
            }
        }
    }

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "SystemsReader")
    private static let keychainAccount = "api-key"
    private static let gistlyKeychainAccount = "gistly-api-key"
    private static let maxCooldownEntries = 120
    private static let retryCooldownInterval: TimeInterval = 15 * 60

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        func replace(_ next: Task<Void, Never>?) {
            let previous: Task<Void, Never>? = lock.withLock {
                let old = task
                task = next
                return old
            }
            previous?.cancel()
        }

        func cancel() {
            let previous: Task<Void, Never>? = lock.withLock {
                let old = task
                task = nil
                return old
            }
            previous?.cancel()
        }
    }

    private final class PendingTaskSet: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [UUID: Task<Void, Never>] = [:]
        private let maxEntries = 16

        func insert(_ task: Task<Void, Never>, id: UUID = UUID()) -> UUID {
            var evicted: Task<Void, Never>?
            lock.withLock {
                if tasks.count >= maxEntries, let oldestKey = tasks.keys.first {
                    evicted = tasks.removeValue(forKey: oldestKey)
                }
                tasks[id] = task
            }
            evicted?.cancel()
            return id
        }

        func remove(_ id: UUID) {
            lock.withLock {
                _ = tasks.removeValue(forKey: id)
            }
        }

        func cancelAll() {
            let active: [Task<Void, Never>] = lock.withLock {
                let values = Array(tasks.values)
                tasks.removeAll()
                return values
            }
            for task in active {
                task.cancel()
            }
        }
    }

    private let keychain: KeychainSecretStore
    private let defaults: UserDefaults
    @ObservationIgnored private let transport: RequestTransport
    @ObservationIgnored private let ytDlpRunner: SystemsReaderYouTubeExtractor.CommandRunner
    @ObservationIgnored private let backgroundSyncBox = TaskBox()
    @ObservationIgnored private let backfillTasks = PendingTaskSet()
    @ObservationIgnored private var isSyncingTranscripts = false
    @ObservationIgnored private var failedSyncCooldowns: [String: Date] = [:]

    /// Active draft owned by the palette Save screen so `PaletteWindowController` can submit on `⌘↩`.
    var activeDraft: SystemsReaderDraft?

    /// Notifies hosts when `submitActiveDraft` finishes asynchronously after keyboard invocation.
    @ObservationIgnored var onDraftSubmitted: ((SystemsReaderActionOutcome) -> Void)?

    init(
        keychain: KeychainSecretStore = .systemsReaderAPIKeys,
        defaults: UserDefaults = .standard,
        transport: RequestTransport? = nil,
        ytDlpRunner: SystemsReaderYouTubeExtractor.CommandRunner? = nil
    ) {
        self.keychain = keychain
        self.defaults = defaults
        self.transport = transport ?? Self.defaultTransport
        if let ytDlpRunner {
            self.ytDlpRunner = ytDlpRunner
        } else if transport != nil {
            self.ytDlpRunner = { _, _ in nil }
        } else {
            self.ytDlpRunner = SystemsReaderYouTubeExtractor.defaultYtDlpRunner
        }
    }

    deinit {
        backgroundSyncBox.cancel()
        backfillTasks.cancelAll()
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
                startBackgroundTranscriptSync()
            } else {
                try? keychain.removeSecret(for: Self.keychainAccount)
                backgroundSyncBox.cancel()
            }
        }
    }

    var hasAPIKey: Bool {
        (try? keychain.hasSecret(for: Self.keychainAccount)) ?? false
    }

    var gistlyAPIKey: String? {
        get { try? keychain.secret(for: Self.gistlyKeychainAccount) }
        set {
            if let cleaned = newValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cleaned.isEmpty {
                try? keychain.setSecret(cleaned, for: Self.gistlyKeychainAccount)
            } else {
                try? keychain.removeSecret(for: Self.gistlyKeychainAccount)
            }
        }
    }

    var hasGistlyAPIKey: Bool {
        (try? keychain.hasSecret(for: Self.gistlyKeychainAccount)) ?? false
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
        if urls.isEmpty {
            draft.detectedTitle = nil
            draft.selectionQuote = nil
        }
        let quote = urls.isEmpty ? nil : draft.selectionQuote?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = urls.isEmpty ? nil : draft.detectedTitle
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
                            title: nil,
                            text: note,
                            selection: nil,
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

    func saveFromSelection(
        frontmostApp: NSRunningApplication?,
        copySelection: ((NSRunningApplication?) async -> String?)? = nil
    ) async -> SystemsReaderActionOutcome {
        let context = await SystemsReaderSourceDetector.readSelectedContext(
            frontmostApp: frontmostApp,
            copySelection: copySelection ?? { _ in nil }
        )
        do {
            if !context.urls.isEmpty {
                let batch = try await saveMultipleURLsDetailed(
                    context.urls,
                    selection: context.urls.count == 1 ? context.selectedText : nil,
                    location: defaultLocation
                )
                return summarizeBatch(batch.responses, failures: batch.failures, location: defaultLocation)
            }
            guard let selected = context.selectedText else {
                if case .automationDenied(let appName) = context.browserLookup {
                    return SystemsReaderActionOutcome(
                        success: false,
                        message: "No selection found. Allow szcast to automate \(appName) "
                            + "in System Settings > Privacy & Security > Automation.",
                        savedTitle: nil,
                        readerURL: nil
                    )
                }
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
        let tab: SystemsReaderSourceDetector.BrowserTabInfo
        switch SystemsReaderSourceDetector.lookupBrowserTab(in: frontmostApp ?? FrontmostApp.current) {
        case .tab(let detected):
            tab = detected
        case .automationDenied(let appName):
            return SystemsReaderActionOutcome(
                success: false,
                message: "Allow szcast to automate \(appName) in System Settings > Privacy & Security > Automation.",
                savedTitle: nil,
                readerURL: nil
            )
        case .unavailable:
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
        let shouldDeferExtraction = payload.deferExtraction
            ?? (payload.url != nil && payload.text == nil && payload.transcriptSegments == nil)
        let outgoingPayload = SystemsReaderSavePayload(
            url: payload.url,
            title: payload.title,
            text: payload.text,
            selection: payload.selection,
            note: payload.note,
            location: payload.location,
            tags: payload.tags,
            deferExtraction: shouldDeferExtraction ? true : nil,
            transcriptSegments: payload.transcriptSegments,
            chapters: payload.chapters
        )

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(outgoingPayload)

        let (data, http) = try await executeWithRetry(request)
        guard (200...299).contains(http.statusCode) else {
            throw ServiceError.httpError(http.statusCode, extractErrorMessage(from: data))
        }

        guard let decoded = try? JSONDecoder().decode(SystemsReaderSaveResponse.self, from: data) else {
            throw ServiceError.decodingError
        }
        guard decoded.ok else {
            throw ServiceError.httpError(http.statusCode, decoded.error ?? String(localized: "Save failed."))
        }

        if outgoingPayload.transcriptSegments == nil,
           let rawURL = outgoingPayload.url,
           SystemsReaderURLParser.extractYouTubeVideoID(from: rawURL) != nil,
           let savedID = decoded.id,
           Self.isValidDocumentID(savedID) {
            scheduleYouTubeTranscriptBackfill(
                docID: savedID,
                url: rawURL,
                chapters: outgoingPayload.chapters ?? [],
                origin: origin,
                token: token
            )
        }

        Self.logger.info("Saved item to Systems Reader location=\(decoded.location ?? payload.location)")
        return decoded
    }

    private func scheduleYouTubeTranscriptBackfill(
        docID: String,
        url: String,
        chapters: [SystemsReaderYouTubeChapter],
        origin: URL,
        token: String
    ) {
        let taskID = UUID()
        let task = Task { [weak self] in
            defer { self?.backfillTasks.remove(taskID) }
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }

            let docURL = origin
                .appendingPathComponent("api", isDirectory: true)
                .appendingPathComponent("documents", isDirectory: true)
                .appendingPathComponent(docID, isDirectory: false)
            var checkRequest = URLRequest(url: docURL)
            checkRequest.httpMethod = "GET"
            checkRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            if let (checkData, checkHTTP) = try? await self.transport(checkRequest),
               (200...299).contains(checkHTTP.statusCode),
               let detail = try? JSONDecoder().decode(SystemsReaderDocumentDetailResponse.self, from: checkData),
               let existingTranscript = detail.document?.transcriptJson,
               !existingTranscript.isEmpty {
                return
            }

            guard !Task.isCancelled,
                  let extracted = await SystemsReaderYouTubeExtractor.extract(
                      for: url,
                      gistlyAPIKey: self.gistlyAPIKey,
                      existingChapters: chapters,
                      transport: self.transport,
                      ytDlpRunner: self.ytDlpRunner
                  ),
                  !extracted.segments.isEmpty,
                  !Task.isCancelled else {
                return
            }

            var patchRequest = URLRequest(url: docURL)
            patchRequest.httpMethod = "PATCH"
            patchRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            patchRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let patchPayload = SystemsReaderPatchTranscriptPayload(
                transcriptSegments: extracted.segments,
                chapters: extracted.chapters.isEmpty ? nil : extracted.chapters
            )
            guard let encoded = try? JSONEncoder().encode(patchPayload) else { return }
            patchRequest.httpBody = encoded
            _ = try? await self.executeWithRetry(patchRequest)
        }
        _ = backfillTasks.insert(task, id: taskID)
    }

    // MARK: - Background YouTube Transcript Sync

    func startBackgroundTranscriptSync() {
        guard hasAPIKey else {
            backgroundSyncBox.cancel()
            return
        }
        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(4), tolerance: .seconds(1))
            } catch {
                return
            }
            while !Task.isCancelled {
                guard let self, self.hasAPIKey else { return }
                _ = await self.syncMissingYouTubeTranscripts()
                do {
                    try await Task.sleep(for: .seconds(12 * 60), tolerance: .seconds(60))
                } catch {
                    return
                }
            }
        }
        backgroundSyncBox.replace(task)
    }

    @discardableResult
    func syncMissingYouTubeTranscripts(force: Bool = false, limit: Int = 5) async -> Int {
        guard !isSyncingTranscripts,
              let token = apiKey, !token.isEmpty,
              let origin = SystemsReaderURLParser.normalizedBaseURL(baseURLString) else {
            return 0
        }

        isSyncingTranscripts = true
        defer { isSyncingTranscripts = false }

        let endpoint = origin.appendingPathComponent("api/documents")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "missing_transcript", value: "1"),
            URLQueryItem(name: "limit", value: String(max(1, min(limit, 10)))),
        ]
        guard let listURL = components?.url else { return 0 }

        var listRequest = URLRequest(url: listURL)
        listRequest.httpMethod = "GET"
        listRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let docs: [SystemsReaderPendingTranscriptDoc]
        do {
            let (data, http) = try await transport(listRequest)
            guard (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(SystemsReaderDocumentsResponse.self, from: data),
                  let list = decoded.documents else {
                return 0
            }
            docs = list
        } catch {
            return 0
        }

        let now = Date()
        pruneCooldowns(now: now)
        var syncedCount = 0

        for doc in docs {
            guard Self.isValidDocumentID(doc.id) else {
                Self.logger.warning("Skipping Systems Reader transcript sync for invalid document id")
                continue
            }
            if !force, let retryAfter = failedSyncCooldowns[doc.id], retryAfter > now {
                continue
            }

            let targetURL: String? = {
                if let url = doc.url, SystemsReaderURLParser.extractYouTubeVideoID(from: url) != nil {
                    return url
                }
                if let videoID = doc.youtubeVideoId, !videoID.isEmpty {
                    return SystemsReaderURLParser.canonicalYouTubeURL(videoID: videoID)
                }
                return nil
            }()
            guard let targetURL else { continue }

            guard let result = await SystemsReaderYouTubeExtractor.extract(
                for: targetURL,
                gistlyAPIKey: gistlyAPIKey,
                existingChapters: doc.chaptersJson ?? [],
                transport: transport,
                ytDlpRunner: ytDlpRunner
            ), !result.segments.isEmpty else {
                recordSyncFailureCooldown(docID: doc.id, now: now)
                continue
            }

            let patchURL = origin
                .appendingPathComponent("api", isDirectory: true)
                .appendingPathComponent("documents", isDirectory: true)
                .appendingPathComponent(doc.id, isDirectory: false)
            var patchRequest = URLRequest(url: patchURL)
            patchRequest.httpMethod = "PATCH"
            patchRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            patchRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

            let patchPayload = SystemsReaderPatchTranscriptPayload(
                transcriptSegments: result.segments,
                chapters: result.chapters.isEmpty ? nil : result.chapters
            )
            guard let encoded = try? JSONEncoder().encode(patchPayload) else { continue }
            patchRequest.httpBody = encoded

            do {
                let (_, patchHTTP) = try await executeWithRetry(patchRequest)
                if (200...299).contains(patchHTTP.statusCode) {
                    failedSyncCooldowns.removeValue(forKey: doc.id)
                    syncedCount += 1
                } else {
                    recordSyncFailureCooldown(docID: doc.id, now: now)
                }
            } catch {
                recordSyncFailureCooldown(docID: doc.id, now: now)
            }
        }

        if syncedCount > 0 {
            Self.logger.info("Background synced \(syncedCount) YouTube transcript(s)")
        }
        return syncedCount
    }

    private static func isValidDocumentID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == id,
              !id.contains("/"),
              !id.contains("\\"),
              !id.contains(".."),
              !id.contains("?"),
              !id.contains("#") else {
            return false
        }
        return true
    }

    private func recordSyncFailureCooldown(docID: String, now: Date) {
        if failedSyncCooldowns.count >= Self.maxCooldownEntries {
            pruneCooldowns(now: now)
            if failedSyncCooldowns.count >= Self.maxCooldownEntries,
               let oldest = failedSyncCooldowns.min(by: { $0.value < $1.value })?.key {
                failedSyncCooldowns.removeValue(forKey: oldest)
            }
        }
        failedSyncCooldowns[docID] = now.addingTimeInterval(Self.retryCooldownInterval)
    }

    private func pruneCooldowns(now: Date) {
        failedSyncCooldowns = failedSyncCooldowns.filter { $0.value > now }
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

    private func executeWithRetry(
        _ request: URLRequest,
        attempt: Int = 0
    ) async throws -> (Data, HTTPURLResponse) {
        let maxAttempts = 3
        do {
            let (data, http) = try await transport(request)
            if http.statusCode == 429, attempt + 1 < maxAttempts {
                let rawRetry = http.value(forHTTPHeaderField: "Retry-After") ?? "2"
                let seconds = min(max(Double(rawRetry) ?? 2, 0.2), 10)
                try await Task.sleep(for: .seconds(seconds))
                return try await executeWithRetry(request, attempt: attempt + 1)
            }
            if [502, 503, 504].contains(http.statusCode), attempt + 1 < maxAttempts {
                let delay = 0.35 * pow(2.0, Double(attempt))
                try await Task.sleep(for: .seconds(delay))
                return try await executeWithRetry(request, attempt: attempt + 1)
            }
            return (data, http)
        } catch let urlError as URLError where attempt + 1 < maxAttempts && Self.isTransientNetworkError(urlError) {
            let delay = 0.35 * pow(2.0, Double(attempt))
            try await Task.sleep(for: .seconds(delay))
            return try await executeWithRetry(request, attempt: attempt + 1)
        }
    }

    private static func isTransientNetworkError(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost:
            return true
        default:
            return false
        }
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
