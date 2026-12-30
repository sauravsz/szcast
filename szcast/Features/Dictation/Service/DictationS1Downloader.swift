import CryptoKit
import Foundation
import Observation
import os

@MainActor
@Observable
final class DictationS1Downloader {
    enum Status: Equatable {
        case idle
        case checking
        case notInstalled
        case downloading(progress: Double, statusText: String)
        case installedDirect(path: String)
        case error(String)
    }

    private(set) var status: Status = .idle
    private(set) var installedModelName: String?
    private(set) var installedModels: Set<DictationTextModel> = []
    private(set) var activeDownloadModel: DictationTextModel?
    private(set) var failedDownloadModel: DictationTextModel?
    @ObservationIgnored private var activeDownloadID: UUID?
    @ObservationIgnored private var downloadCoordinator: DirectDownloadCoordinator?

    static let defaultModelID = "hf.co/superwhisper/s1-mini-gguf:Q4_K_M"
    nonisolated private static let deprecatedCleanupStarted = OSAllocatedUnfairLock(initialState: false)
    nonisolated private static let deprecatedGGUFFileNames: [String] = [
        "smollm2-360m-instruct-q8_0.gguf",
        "qwen2.5-0.5b-instruct-q4_k_m.gguf",
        "Qwen3-0.6B-Q8_0.gguf",
        "Llama-3.2-1B-Instruct-Q4_0.gguf",
        "gemma-3-1b-it-Q4_K_M.gguf",
        "LFM2.5-1.2B-Instruct-Q5_K_M.gguf",
        "Qwen3.5-0.8B-Q8_0.gguf",
        "Qwen2.5-1.5B-Instruct-Q4_K_M.gguf",
        "OLMo-2-0425-1B-Instruct-Q4_K_M.gguf"
    ]

    init() {
        scheduleDeprecatedModelCleanupIfNeeded()
    }

    var isInstalled: Bool {
        if case .installedDirect = status { return true }
        return false
    }

    var isDirectGGUF: Bool {
        if case .installedDirect = status { return true }
        return false
    }

    var isDownloading: Bool {
        if case .downloading = status { return true }
        return false
    }

    func isInstalled(_ model: DictationTextModel) -> Bool {
        installedModels.contains(model)
    }

    func installedSize(_ model: DictationTextModel) -> Int64? {
        guard let url = DictationLlamaServerManager.resolveGGUFModel(for: model),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64
        else { return nil }
        return size
    }

    func refreshInstalledModels() {
        installedModels = Set(
            DictationTextModel.allCases.filter { DictationLlamaServerManager.resolveGGUFModel(for: $0) != nil }
        )
    }

    func checkStatus() async {
        scheduleDeprecatedModelCleanupIfNeeded()
        refreshInstalledModels()
        if case .downloading = status { return }
        status = .checking
        syncInstalledStatus()
    }

    private func scheduleDeprecatedModelCleanupIfNeeded() {
        let shouldRun = Self.deprecatedCleanupStarted.withLock { started in
            guard !started else { return false }
            started = true
            return true
        }
        guard shouldRun else { return }
        Task.detached(priority: .utility) {
            Self.removeDeprecatedTextModelsOffMain()
        }
    }

    nonisolated static func removeDeprecatedTextModelsOffMain(modelsTextDirectory: URL? = nil) {
        let fm = FileManager.default
        let textDir = modelsTextDirectory
            ?? fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/szcast/Models/text", isDirectory: true)
        guard fm.fileExists(atPath: textDir.path) else { return }
        for fileName in deprecatedGGUFFileNames {
            let fileURL = textDir.appendingPathComponent(fileName, isDirectory: false)
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            try? fm.removeItem(at: fileURL)
        }
    }

    private func syncInstalledStatus() {
        failedDownloadModel = nil
        if let ggufURL = DictationLlamaServerManager.resolveGGUFModel() {
            installedModelName = ggufURL.path
            status = .installedDirect(path: ggufURL.path)
            return
        }

        installedModelName = nil
        status = .notInstalled
    }

    func cancelDownload() {
        activeDownloadID = nil
        downloadCoordinator?.cancel()
        downloadCoordinator = nil
        activeDownloadModel = nil
        if case .downloading = status {
            refreshInstalledModels()
            syncInstalledStatus()
        }
    }

    func download() {
        download(DictationLlamaServerManager.activeTextModel())
    }

    func downloadDirectGGUF() {
        download(.s1Mini)
    }

    func download(_ model: DictationTextModel) {
        cancelDownload()
        let downloadID = UUID()
        activeDownloadID = downloadID
        failedDownloadModel = nil
        activeDownloadModel = model
        status = .downloading(progress: 0.0, statusText: "Connecting to model mirror...")

        let destination = DictationLlamaServerManager.defaultDestinationURL(for: model)
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let coordinator = DirectDownloadCoordinator(
            expectedBytes: model.expectedBytes,
            onProgress: { [weak self] progress, statusText in
                guard let self, self.activeDownloadID == downloadID else { return }
                self.status = .downloading(progress: progress, statusText: statusText)
            },
            onCompletion: { [weak self] result in
                guard let self, self.activeDownloadID == downloadID else { return }
                self.activeDownloadID = nil
                self.downloadCoordinator = nil
                self.activeDownloadModel = nil
                switch result {
                case .success(let tempURL):
                    do {
                        try Self.installAtomically(from: tempURL, to: destination, expectedSHA256: model.expectedSHA256)
                        Task { await self.checkStatus() }
                    } catch {
                        try? FileManager.default.removeItem(at: tempURL)
                        self.failedDownloadModel = model
                        self.status = .error("Failed to install model: \(error.localizedDescription)")
                    }
                case .failure(let error):
                    if (error as NSError).code == NSURLErrorCancelled {
                        Task { await self.checkStatus() }
                    } else {
                        self.failedDownloadModel = model
                        self.status = .error(error.localizedDescription)
                    }
                }
            }
        )

        self.downloadCoordinator = coordinator
        coordinator.start(urls: model.downloadURLs)
    }

    /// Import existing GGUF model file from local disk for the chosen local text model slot.
    func importModelFile(from sourceURL: URL, as model: DictationTextModel = .s1Mini) async throws {
        let destination = DictationLlamaServerManager.defaultDestinationURL(for: model)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staged = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: staged) }
        try FileManager.default.copyItem(at: sourceURL, to: staged)
        try Self.installAtomically(from: staged, to: destination, expectedSHA256: model.expectedSHA256)
        await checkStatus()
    }

    nonisolated static func verifyGGUFFile(at url: URL, minBytes: UInt64 = 10_000_000, expectedSHA256: String? = nil) throws {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64,
              size >= minBytes else {
            throw NSError(
                domain: "DictationS1Download",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Downloaded model file is incomplete or invalid"]
            )
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 4) ?? Data()
        guard magic == Data("GGUF".utf8) else {
            throw NSError(
                domain: "DictationS1Download",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Downloaded file is not a valid GGUF model"]
            )
        }
        if let expectedSHA256, !expectedSHA256.isEmpty {
            try handle.seek(toOffset: 0)
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
                throw NSError(
                    domain: "DictationS1Download",
                    code: 422,
                    userInfo: [NSLocalizedDescriptionKey: "Downloaded model checksum mismatch"]
                )
            }
        }
    }

    nonisolated static func installAtomically(from source: URL, to destination: URL, expectedSHA256: String? = nil) throws {
        try verifyGGUFFile(at: source, expectedSHA256: expectedSHA256)
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staged: URL
        if source.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL {
            staged = source
        } else {
            staged = parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
            try fm.moveItem(at: source, to: staged)
        }
        do {
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: destination)
            }
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
    }

    /// Removes a downloaded local GGUF text model after stopping the daemon if it is active.
    func removeModel(_ model: DictationTextModel = DictationLlamaServerManager.activeTextModel()) async throws {
        if activeDownloadModel == model {
            cancelDownload()
        }
        if DictationLlamaServerManager.activeTextModel() == model {
            DictationLlamaServerManager.shared.stop()
        }
        if let existing = DictationLlamaServerManager.resolveGGUFModel(for: model),
           FileManager.default.fileExists(atPath: existing.path) {
            try FileManager.default.removeItem(at: existing)
        }
        let defaultURL = DictationLlamaServerManager.defaultDestinationURL(for: model)
        if FileManager.default.fileExists(atPath: defaultURL.path) {
            try FileManager.default.removeItem(at: defaultURL)
        }
        await checkStatus()
    }
}

private final class DirectDownloadCoordinator: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct MutableState: @unchecked Sendable {
        var session: URLSession?
        var task: URLSessionDownloadTask?
        var urls: [URL] = []
        var currentIndex: Int = 0
        var resumeData: Data?
        var retryCount: Int = 0
        var isCancelled = false
        var isFinished = false
    }

    private let onProgress: @MainActor (Double, String) -> Void
    private let onCompletion: @MainActor (Result<URL, Error>) -> Void
    private let expectedBytes: Int64
    private let lock = OSAllocatedUnfairLock(initialState: MutableState())

    init(
        expectedBytes: Int64 = 484_219_808,
        onProgress: @escaping @MainActor (Double, String) -> Void,
        onCompletion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
        self.expectedBytes = expectedBytes
        self.onProgress = onProgress
        self.onCompletion = onCompletion
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60.0
        config.timeoutIntervalForResource = 3600.0
        let createdSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        lock.withLock { $0.session = createdSession }
    }

    func start(urls: [URL]) {
        let shouldStart = lock.withLock { state -> Bool in
            guard !state.isCancelled, !state.isFinished else { return false }
            state.urls = urls
            state.currentIndex = 0
            state.retryCount = 0
            state.resumeData = nil
            return true
        }
        if shouldStart {
            startCurrent()
        }
    }

    func start(url: URL) {
        start(urls: [url])
    }

    private func completeTerminally(_ result: Result<URL, Error>) {
        let outcome = lock.withLock { state -> (deliver: Bool, session: URLSession?) in
            guard !state.isFinished else { return (false, nil) }
            state.isFinished = true
            state.task = nil
            state.resumeData = nil
            let s = state.session
            state.session = nil
            let cancelled = state.isCancelled
            return (!cancelled, s)
        }
        outcome.session?.finishTasksAndInvalidate()
        guard outcome.deliver else { return }
        Task { @MainActor in
            self.onCompletion(result)
        }
    }

    private func startCurrent() {
        enum StartPlan {
            case cancelled
            case exhausted(URLSession?)
            case launch(url: URL, resumeData: Data?, session: URLSession?)
        }

        let plan = lock.withLock { state -> StartPlan in
            guard !state.isCancelled, !state.isFinished else { return .cancelled }
            guard state.currentIndex < state.urls.count else {
                state.isFinished = true
                state.task = nil
                state.resumeData = nil
                let s = state.session
                state.session = nil
                return .exhausted(s)
            }
            let url = state.urls[state.currentIndex]
            let resume = state.resumeData
            state.resumeData = nil
            return .launch(url: url, resumeData: resume, session: state.session)
        }

        switch plan {
        case .cancelled:
            return
        case .exhausted(let session):
            session?.finishTasksAndInvalidate()
            let err = NSError(
                domain: "DictationS1Download",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "All download mirrors failed"]
            )
            Task { @MainActor in
                self.onCompletion(.failure(err))
            }
        case .launch(let url, let resumeData, let session):
            guard let session else { return }
            let mirrorName = url.host?.contains("github") == true ? "GitHub Mirror" : "Hugging Face"
            let newTask = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
            let shouldResume = lock.withLock { state -> Bool in
                guard !state.isCancelled, !state.isFinished else { return false }
                state.task = newTask
                return true
            }
            guard shouldResume else {
                newTask.cancel()
                return
            }
            Task { @MainActor in
                self.onProgress(0.0, "Connecting to \(mirrorName)...")
            }
            newTask.resume()
        }
    }

    func cancel() {
        let (activeTask, activeSession) = lock.withLock { state -> (URLSessionDownloadTask?, URLSession?) in
            state.isCancelled = true
            state.isFinished = true
            let t = state.task
            let s = state.session
            state.task = nil
            state.session = nil
            state.resumeData = nil
            return (t, s)
        }
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let isValid = lock.withLock { state in
            !state.isCancelled && !state.isFinished && state.task === downloadTask
        }
        guard isValid else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
        let progress = min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected)))
        let mbReceived = Double(totalBytesWritten) / (1024 * 1024)
        let mbTotal = Double(expected) / (1024 * 1024)
        let text = String(format: "%.1f MB / %.1f MB", mbReceived, mbTotal)
        Task { @MainActor in
            onProgress(progress, text)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let isActive = lock.withLock { state in
            !state.isCancelled && !state.isFinished && state.task === downloadTask
        }
        guard isActive else { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let canRetryNext = lock.withLock { state -> Bool in
                guard !state.isCancelled, !state.isFinished, state.currentIndex + 1 < state.urls.count else {
                    return false
                }
                state.currentIndex += 1
                state.retryCount = 0
                state.resumeData = nil
                state.task = nil
                return true
            }
            if canRetryNext {
                startCurrent()
            } else {
                let err = NSError(
                    domain: "DictationS1Download",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)"]
                )
                completeTerminally(.failure(err))
            }
            return
        }

        // Fail closed on missing size attributes, tiny files, or non-GGUF payloads.
        let minExpected = expectedBytes > 1_024 ? UInt64(expectedBytes - 1_024) : 10_000_000
        let minRequired = max(10_000_000, minExpected)
        if (try? DictationS1Downloader.verifyGGUFFile(at: location, minBytes: minRequired)) == nil {
            let canRetryNext = lock.withLock { state -> Bool in
                guard !state.isCancelled, !state.isFinished, state.currentIndex + 1 < state.urls.count else {
                    return false
                }
                state.currentIndex += 1
                state.retryCount = 0
                state.resumeData = nil
                state.task = nil
                return true
            }
            if canRetryNext {
                startCurrent()
            } else {
                let err = NSError(
                    domain: "DictationS1Download",
                    code: 422,
                    userInfo: [NSLocalizedDescriptionKey: "Downloaded model file is incomplete or invalid"]
                )
                completeTerminally(.failure(err))
            }
            return
        }

        let tempTarget = FileManager.default.temporaryDirectory
            .appendingPathComponent("s1-mini-\(UUID().uuidString).gguf")
        do {
            let stillActive = lock.withLock { !$0.isCancelled && !$0.isFinished }
            guard stillActive else { return }
            if FileManager.default.fileExists(atPath: tempTarget.path) {
                try FileManager.default.removeItem(at: tempTarget)
            }
            try FileManager.default.moveItem(at: location, to: tempTarget)
            let stillActiveAfterMove = lock.withLock { !$0.isCancelled && !$0.isFinished }
            guard stillActiveAfterMove else {
                try? FileManager.default.removeItem(at: tempTarget)
                return
            }
            completeTerminally(.success(tempTarget))
        } catch {
            completeTerminally(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError

        enum ErrorAction {
            case ignore
            case cancelled
            case resumeWithData
            case nextMirror
            case fail
        }

        let action = lock.withLock { state -> ErrorAction in
            guard !state.isCancelled, !state.isFinished, state.task === task else {
                return .ignore
            }
            if nsError.code == NSURLErrorCancelled {
                return .cancelled
            }
            if let data = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, state.retryCount < 3 {
                state.retryCount += 1
                state.resumeData = data
                state.task = nil
                return .resumeWithData
            }
            if state.currentIndex + 1 < state.urls.count {
                state.currentIndex += 1
                state.retryCount = 0
                state.resumeData = nil
                state.task = nil
                return .nextMirror
            }
            return .fail
        }

        switch action {
        case .ignore:
            return
        case .cancelled:
            completeTerminally(.failure(error))
        case .resumeWithData:
            Task { @MainActor in
                self.onProgress(0.1, "Connection dropped. Resuming download...")
            }
            startCurrent()
        case .nextMirror:
            startCurrent()
        case .fail:
            completeTerminally(.failure(error))
        }
    }
}
