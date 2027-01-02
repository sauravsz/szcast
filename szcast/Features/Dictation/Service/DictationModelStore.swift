import Foundation
import OSLog

private final class MemoryPressureMonitor: @unchecked Sendable {
    private let source: any DispatchSourceMemoryPressure

    init(onPressure: @escaping @Sendable () -> Void) {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler(handler: onPressure)
        src.resume()
        self.source = src
    }

    deinit {
        source.cancel()
    }
}

@MainActor
@Observable
final class DictationModelStore {
    typealias Failure = DictationWire.Failure
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationModelStore")
    private static let customFoldersDefaultsKey = "dictationCustomModelFolders"

    private(set) var downloading: DictationModel?
    private(set) var downloadProgress: (received: Int64, total: Int64)?
    private(set) var removing: DictationModel?
    private(set) var downloadingSupport: DictationSupportModel?
    private(set) var supportDownloadProgress: (received: Int64, total: Int64)?
    private(set) var removingSupport: DictationSupportModel?
    private(set) var transcribing = false
    private(set) var loadedModel: DictationModel?
    private(set) var installedModels: Set<DictationModel> = []
    private(set) var installedSupportModels: Set<DictationSupportModel> = []
    private(set) var isPrewarming = false
    private(set) var customDirectories: [DictationModel: URL] = [:]
    struct ReleaseSchedule: Equatable {
        let epoch: UInt64
        let workerID: UUID
        let preference: DictationIdleRelease
        let deadline: ContinuousClock.Instant
    }

    @ObservationIgnored private var worker: DictationWorker?
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    @ObservationIgnored private var releaseEpoch: UInt64 = 0
    @ObservationIgnored private var activeReleaseSchedule: ReleaseSchedule?
    @ObservationIgnored private var releasingTask: Task<Void, Never>?
    @ObservationIgnored private var releasingID = UUID()
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?
    @ObservationIgnored private var prewarmID = UUID()
    @ObservationIgnored private var ensureDownloadTask: Task<Void, Never>?
    @ObservationIgnored private var ensureSupportTask: Task<Void, Never>?
    @ObservationIgnored private var isTerminated = false
    @ObservationIgnored private var idleRelease: DictationIdleRelease
    @ObservationIgnored private var downloadTask: Task<Void, Error>?
    @ObservationIgnored private var downloadID: UUID?
    @ObservationIgnored private var supportDownloadTask: Task<Void, Error>?
    @ObservationIgnored private var supportDownloadID: UUID?
    @ObservationIgnored private let tokenProvider: (@Sendable () -> String?)?
    @ObservationIgnored private let releaseDelayOverride: Duration?
    @ObservationIgnored private let releaseNow: () -> ContinuousClock.Instant
    @ObservationIgnored private let releaseSleep: ((Duration, Duration) async -> Void)?
    @ObservationIgnored private var memoryMonitor: MemoryPressureMonitor?
    private let root: URL
    private let makeWorker: () throws -> DictationWorker

    var isWorkerRunning: Bool {
        worker?.isRunning == true
    }

    var releaseEpochForTesting: UInt64 { releaseEpoch }
    var hasPendingReleaseTimerForTesting: Bool { releaseTask != nil }
    var activeWorkerIdentityForTesting: UUID? { worker?.id }
    var activeReleaseScheduleForTesting: ReleaseSchedule? { activeReleaseSchedule }

    private func getOrMakeWorker() throws -> DictationWorker {
        if let worker = self.worker, worker.isRunning {
            return worker
        }
        let newWorker = try makeWorker()
        self.worker = newWorker
        return newWorker
    }

    init(
        idleRelease: DictationIdleRelease,
        root: URL = AppPaths.caches().appending(path: "Dictation"),
        releaseDelayOverride: Duration? = nil,
        makeWorker: @escaping () throws -> DictationWorker = { try DictationWorker() },
        tokenProvider: (@Sendable () -> String?)? = nil,
        releaseNow: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        releaseSleep: ((Duration, Duration) async -> Void)? = nil,
        monitorsMemoryPressure: Bool = true
    ) {
        self.idleRelease = idleRelease
        self.root = root
        self.releaseDelayOverride = releaseDelayOverride
        self.releaseNow = releaseNow
        self.releaseSleep = releaseSleep
        self.makeWorker = makeWorker
        self.tokenProvider = tokenProvider
        if let saved = UserDefaults.standard.dictionary(forKey: Self.customFoldersDefaultsKey) as? [String: String] {
            var loaded: [DictationModel: URL] = [:]
            for (rawKey, path) in saved {
                if let model = DictationModel(rawValue: rawKey) {
                    loaded[model] = URL(fileURLWithPath: path, isDirectory: true)
                }
            }
            self.customDirectories = loaded
        }
        refreshInstalledModels()
        if monitorsMemoryPressure {
            self.memoryMonitor = MemoryPressureMonitor { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.handleMemoryPressure()
                }
            }
        }
    }

    func handleMemoryPressure() async {
        guard !isTerminated,
            !transcribing,
            !isPrewarming,
            downloading == nil,
            downloadingSupport == nil,
            removing == nil,
            removingSupport == nil,
            worker != nil
        else { return }
        Self.logger.notice("Releasing idle dictation worker under macOS memory pressure")
        await release()
    }

    func handleWillSleep() {
        let targetWorker = worker
        invalidateReleaseSchedule()
        let expectedEpoch = releaseEpoch
        guard !isTerminated,
            !transcribing,
            !isPrewarming,
            downloading == nil,
            downloadingSupport == nil,
            let targetWorker
        else { return }
        Task { @MainActor [weak self] in
            guard let self,
                !self.isTerminated,
                self.releaseEpoch == expectedEpoch,
                !self.transcribing,
                !self.isPrewarming,
                self.downloading == nil,
                self.downloadingSupport == nil
            else { return }
            await self.release(ifMatching: targetWorker, expectedEpoch: expectedEpoch)
        }
    }

    func handleDidWake() {
        guard !isTerminated else { return }
        guard let worker = self.worker, worker.isRunning else {
            invalidateReleaseSchedule()
            return
        }
        guard idleRelease != .never,
            !transcribing,
            !isPrewarming,
            downloading == nil,
            downloadingSupport == nil
        else {
            invalidateReleaseSchedule()
            return
        }
        if let schedule = activeReleaseSchedule,
            schedule.epoch == releaseEpoch,
            schedule.workerID == worker.id,
            schedule.preference == idleRelease,
            schedule.deadline <= releaseNow()
        {
            Task { @MainActor [weak self] in
                await self?.release(ifMatching: worker, expectedEpoch: schedule.epoch)
            }
            return
        }
        scheduleRelease()
    }

    func setCustomDirectory(_ directory: URL?, for model: DictationModel) {
        if let directory {
            customDirectories[model] = directory
        } else {
            customDirectories.removeValue(forKey: model)
        }
        let encoded = Dictionary(uniqueKeysWithValues: customDirectories.map { ($0.key.rawValue, $0.value.path) })
        UserDefaults.standard.set(encoded, forKey: Self.customFoldersDefaultsKey)
        refreshInstalledModels()
    }

    func customDirectory(for model: DictationModel) -> URL? {
        customDirectories[model]
    }

    func setIdleRelease(_ option: DictationIdleRelease) {
        idleRelease = option
        invalidateReleaseSchedule()
        guard !isTerminated,
            worker != nil,
            !transcribing,
            !isPrewarming,
            downloading == nil,
            downloadingSupport == nil,
            option != .never
        else { return }
        scheduleRelease()
    }

    func isInstalled(_ model: DictationModel) -> Bool {
        installedModels.contains(model)
    }

    func refreshInstalledModels() {
        installedModels = Set(
            DictationModel.allCases.filter { model in
                resolvedDirectory(for: model) != nil
            })
        installedSupportModels = Set(
            DictationSupportModel.allCases.filter { supportModel in
                supportDirectoryIfInstalled(supportModel) != nil
            })
    }

    func isSupportInstalled(_ supportModel: DictationSupportModel) -> Bool {
        installedSupportModels.contains(supportModel)
    }

    func installedSupportSize(_ supportModel: DictationSupportModel) async -> Int64? {
        guard let directory = supportDirectoryIfInstalled(supportModel) else { return nil }
        return await directorySize(directory)
    }

    func installedSize(_ model: DictationModel) async -> Int64? {
        guard isInstalled(model) else { return nil }
        return await directorySize(directory(for: model))
    }

    private func directorySize(_ directory: URL) async -> Int64? {
        let task = Task.detached(priority: .utility) { () -> Int64? in
            guard
                let files = FileManager.default.enumerator(
                    at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
            else { return nil }
            var size: Int64 = 0
            while let url = files.nextObject() as? URL {
                guard !Task.isCancelled else { return nil }
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                    values.isRegularFile == true,
                    let bytes = values.fileSize
                else { continue }
                size += Int64(bytes)
            }
            return size
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func download(_ model: DictationModel) async throws {
        guard downloading == nil, removing != model else { throw Failure.busy }
        guard !isInstalled(model) else { return }
        downloading = model
        let id = UUID()
        downloadID = id
        let destination = directory(for: model)
        let token = tokenProvider?()
        let task = Task.detached(priority: .utility) { [weak self] in
            try await DictationModelDownloader.download(
                model, destination: destination, token: token
            ) { [weak self] received, total in
                Task { @MainActor [weak self] in
                    guard let self, self.downloadID == id else { return }
                    self.downloadProgress = (max(self.downloadProgress?.received ?? 0, received), total)
                }
            }
        }
        downloadTask = task
        defer { downloading = nil; downloadTask = nil; downloadID = nil; downloadProgress = nil }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        installedModels.insert(model)
    }

    func cancelDownload() {
        downloadID = nil
        downloadTask?.cancel()
    }

    func delete(_ model: DictationModel) async throws {
        guard !transcribing, removing == nil, downloading != model else { throw Failure.busy }
        removing = model
        defer { removing = nil }
        if loadedModel == model || isPrewarming { await release() }
        // Cancel any pending prewarm targeting this model before deleting files from disk.
        if prewarmTask != nil {
            prewarmID = UUID()
            prewarmTask?.cancel()
            prewarmTask = nil
            isPrewarming = false
        }
        if customDirectories[model] != nil {
            setCustomDirectory(nil, for: model)
        }
        let directory = directory(for: model)
        try await Task.detached(priority: .utility) {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }.value
        installedModels.remove(model)
    }

    func transcribeTimed(
        _ samples: [Float],
        model: DictationModel,
        language: String? = nil,
        useVAD: Bool = true,
        diarizeSpeakers: Int? = nil
    ) async throws -> TimedTranscript {
        try Task.checkCancellation()
        guard !isTerminated else { throw CancellationError() }
        guard !samples.isEmpty else { return TimedTranscript(text: "") }
        guard !transcribing, removing != model else { throw Failure.busy }
        guard isInstalled(model) else { throw Failure.notInstalled }
        invalidateReleaseSchedule()
        transcribing = true
        defer {
            transcribing = false
            if !isTerminated { scheduleRelease() }
        }

        if let task = prewarmTask {
            await task.value
        }
        invalidateReleaseSchedule()
        guard !isTerminated else { throw CancellationError() }

        do {
            if loadedModel != model || worker?.isRunning != true {
                await release()
            }
            try Task.checkCancellation()
            guard !isTerminated else { throw CancellationError() }
            var worker = try getOrMakeWorker()
            let vadDir = useVAD ? supportDirectoryIfInstalled(.sileroVAD) : nil
            let diarDir = diarizeSpeakers != nil ? supportDirectoryIfInstalled(.speakerDiarization) : nil
            let sendLanguage = model.isQwen ? language : nil

            let ranges = samples.count <= DictationWire.maximumSamples
                ? [0..<samples.count]
                : DictationAudioChunks.ranges(in: samples, maximum: DictationWire.maximumSamples)

            var allWords = [TranscriptWord]()
            var allSegments = [TranscriptSegment]()
            var texts = [String]()
            var totalTimings: DictationStageTimings?
            var retriedCrashedWorker = false

            for range in ranges {
                try Task.checkCancellation()
                let chunkSamples = Array(samples[range])
                var part: TimedTranscript?
                while part == nil {
                    let request = DictationWire.Request(
                        id: UUID(),
                        model: model,
                        directory: directory(for: model),
                        sampleCount: chunkSamples.count,
                        language: sendLanguage,
                        useVAD: useVAD,
                        vadDirectory: vadDir,
                        diarizeSpeakers: diarizeSpeakers,
                        diarizationDirectory: diarDir
                    )
                    let activeWorker = worker
                    do {
                        part = try await activeWorker.transcribeTimed(chunkSamples, request: request) { [weak self] in
                            guard let self, self.worker === activeWorker, self.transcribing else { return }
                            self.loadedModel = model
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Single auto-retry respawn if helper process crashed mid-chunk under memory pressure.
                        guard !retriedCrashedWorker, !Task.isCancelled else { throw error }
                        retriedCrashedWorker = true
                        Self.logger.warning("Dictation worker failed mid-chunk; respawning for one retry")
                        await release()
                        try Task.checkCancellation()
                        guard !isTerminated, removing != model else { throw CancellationError() }
                        worker = try getOrMakeWorker()
                    }
                }
                guard let resolvedPart = part else { continue }
                let offset = Double(range.lowerBound) / Double(DictationWire.sampleRate)
                let cleanPart = resolvedPart.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanPart.isEmpty { texts.append(cleanPart) }
                Self.appendShifted(resolvedPart, offset: offset, words: &allWords, segments: &allSegments)
                if let partTimings = resolvedPart.timings {
                    if var accumulated = totalTimings {
                        accumulated.vadMs += partTimings.vadMs
                        accumulated.asrMs += partTimings.asrMs
                        accumulated.diarizationMs += partTimings.diarizationMs
                        accumulated.totalMs += partTimings.totalMs
                        totalTimings = accumulated
                    } else {
                        totalTimings = partTimings
                    }
                }
            }
            let fullText = texts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return TimedTranscript(text: fullText, words: allWords, segments: allSegments, timings: totalTimings)
        } catch {
            await release()
            throw error
        }
    }

    private static func appendShifted(
        _ part: TimedTranscript,
        offset: TimeInterval,
        words: inout [TranscriptWord],
        segments: inout [TranscriptSegment]
    ) {
        for word in part.words {
            words.append(TranscriptWord(
                text: word.text,
                start: word.start + offset,
                end: word.end + offset,
                confidence: word.confidence
            ))
        }
        for seg in part.segments {
            var shiftedWords = [TranscriptWord]()
            shiftedWords.reserveCapacity(seg.words.count)
            for word in seg.words {
                shiftedWords.append(TranscriptWord(
                    text: word.text,
                    start: word.start + offset,
                    end: word.end + offset,
                    confidence: word.confidence
                ))
            }
            segments.append(TranscriptSegment(
                id: seg.id,
                speaker: seg.speaker,
                text: seg.text,
                start: seg.start + offset,
                end: seg.end + offset,
                words: shiftedWords
            ))
        }
    }

    func supportDirectoryIfInstalled(_ supportModel: DictationSupportModel) -> URL? {
        let candidateRoots = [
            root,
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/FluidAudio/Models"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/EnviousWispr/Models")
        ]
        for candidateRoot in candidateRoots {
            for folder in supportModel.possibleFolderNames {
                let candidate = candidateRoot.appendingPathComponent(folder)
                if supportModel.requiredFiles.allSatisfy({
                    FileManager.default.fileExists(atPath: candidate.appendingPathComponent($0).path)
                }) {
                    return candidate
                }
            }
        }
        return nil
    }

    func downloadSupportModel(_ supportModel: DictationSupportModel) async throws -> URL {
        if let existing = supportDirectoryIfInstalled(supportModel) {
            installedSupportModels.insert(supportModel)
            return existing
        }
        guard downloadingSupport == nil, removingSupport != supportModel else { throw Failure.busy }
        downloadingSupport = supportModel
        let id = UUID()
        supportDownloadID = id
        let dest = root.appendingPathComponent(supportModel.folderName)
        let token = tokenProvider?()
        let task = Task.detached(priority: .utility) { [weak self] in
            try await DictationModelDownloader.download(
                supportModel, destination: dest, token: token
            ) { [weak self] received, total in
                Task { @MainActor [weak self] in
                    guard let self, self.supportDownloadID == id else { return }
                    self.supportDownloadProgress = (max(self.supportDownloadProgress?.received ?? 0, received), total)
                }
            }
        }
        supportDownloadTask = task
        defer {
            downloadingSupport = nil
            supportDownloadTask = nil
            supportDownloadID = nil
            supportDownloadProgress = nil
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        installedSupportModels.insert(supportModel)
        return dest
    }

    func cancelSupportDownload() {
        supportDownloadID = nil
        supportDownloadTask?.cancel()
    }

    func deleteSupportModel(_ supportModel: DictationSupportModel) async throws {
        guard !transcribing, removingSupport == nil, downloadingSupport != supportModel else { throw Failure.busy }
        removingSupport = supportModel
        defer { removingSupport = nil }
        await release()
        if let dir = supportDirectoryIfInstalled(supportModel) {
            try await Task.detached(priority: .utility) {
                if FileManager.default.fileExists(atPath: dir.path) {
                    try FileManager.default.removeItem(at: dir)
                }
            }.value
        }
        installedSupportModels.remove(supportModel)
    }

    func ensureSupportModelInstalled(_ supportModel: DictationSupportModel) {
        guard !isTerminated,
              supportDirectoryIfInstalled(supportModel) == nil,
              downloadingSupport == nil,
              removingSupport != supportModel,
              ensureSupportTask == nil
        else { return }
        ensureSupportTask = Task { [weak self] in
            defer { self?.ensureSupportTask = nil }
            guard let self, !self.isTerminated, !Task.isCancelled else { return }
            do {
                _ = try await self.downloadSupportModel(supportModel)
            } catch is CancellationError {
            } catch {
                Self.logger.notice(
                    "Support model \(supportModel.rawValue) download skipped: \(error.localizedDescription)")
            }
        }
    }

    func ensurePrewarmed(_ model: DictationModel) {
        guard !isTerminated else { return }
        refreshInstalledModels()
        if isInstalled(model) {
            prewarm(model)
        } else {
            guard downloading == nil, ensureDownloadTask == nil else { return }
            ensureDownloadTask = Task { [weak self] in
                defer { self?.ensureDownloadTask = nil }
                guard let self, !self.isTerminated, !Task.isCancelled else { return }
                try? await self.download(model)
                guard !self.isTerminated, !Task.isCancelled else { return }
                self.refreshInstalledModels()
                if self.isInstalled(model) {
                    self.prewarm(model)
                }
            }
        }
    }

    func prewarm(_ model: DictationModel) {
        invalidateReleaseSchedule()
        guard !isTerminated, removing != model, isInstalled(model), !transcribing else { return }
        if loadedModel == model, let worker = self.worker, worker.isRunning {
            isPrewarming = false
            scheduleRelease()
            return
        }
        let id = UUID()
        prewarmID = id
        let previousTask = prewarmTask
        previousTask?.cancel()
        let switchingWorker = loadedModel != model ? self.worker : nil
        if switchingWorker != nil {
            self.worker = nil
            self.loadedModel = nil
            switchingWorker?.terminate()
        }
        isPrewarming = true
        prewarmTask = Task { [weak self] in
            _ = await previousTask?.value
            if let switchingWorker {
                await Task.detached(priority: .utility) { await switchingWorker.stop() }.value
            }
            guard let self,
                self.prewarmID == id,
                !self.isTerminated,
                self.removing != model,
                self.isInstalled(model),
                !self.transcribing,
                !Task.isCancelled
            else {
                if let self, self.prewarmID == id {
                    self.isPrewarming = false
                    self.prewarmTask = nil
                }
                return
            }
            defer {
                if self.prewarmID == id {
                    self.isPrewarming = false
                    self.prewarmTask = nil
                }
            }
            do {
                if let activeStop = self.releasingTask {
                    await activeStop.value
                }
                guard self.prewarmID == id,
                    !self.isTerminated,
                    self.removing != model,
                    self.isInstalled(model),
                    !self.transcribing,
                    !Task.isCancelled
                else {
                    return
                }
                let worker = try self.getOrMakeWorker()
                if self.loadedModel != model {
                    let vadDir = self.removingSupport == .sileroVAD
                        ? nil : self.supportDirectoryIfInstalled(.sileroVAD)
                    let request = DictationWire.Request(
                        id: UUID(),
                        model: model,
                        directory: self.directory(for: model),
                        sampleCount: 0,
                        language: nil,
                        useVAD: vadDir != nil,
                        vadDirectory: vadDir,
                        prewarmOnly: true
                    )
                    _ = try await worker.transcribeTimed([], request: request) { [weak self] in
                        guard let self,
                            self.prewarmID == id,
                            !self.isTerminated,
                            self.removing != model,
                            self.isInstalled(model),
                            self.worker === worker
                        else { return }
                        self.loadedModel = model
                    }
                    if self.prewarmID == id, !self.isTerminated,
                        self.removing != model, self.isInstalled(model),
                        self.worker === worker
                    {
                        self.loadedModel = model
                    }
                }
                if self.prewarmID == id, !self.isTerminated, !self.transcribing, self.worker === worker {
                    self.isPrewarming = false
                    self.scheduleRelease()
                }
            } catch is CancellationError {
                // Cancellation when switching models or starting dictation is expected.
            } catch {
                if self.prewarmID == id {
                    let staleWorker = self.worker
                    if self.worker === staleWorker {
                        self.worker = nil
                        self.loadedModel = nil
                    }
                    staleWorker?.terminate()
                    if let staleWorker {
                        Task.detached(priority: .utility) { await staleWorker.stop() }
                    }
                }
            }
        }
    }

    func release() async {
        invalidateReleaseSchedule()
        prewarmID = UUID()
        prewarmTask?.cancel()
        prewarmTask = nil
        isPrewarming = false
        await stopWorker(matching: nil)
    }

    private func release(ifMatching expectedWorker: DictationWorker, expectedEpoch: UInt64) async {
        guard !isTerminated,
            releaseEpoch == expectedEpoch,
            idleRelease != .never,
            !transcribing,
            !isPrewarming,
            downloading == nil,
            downloadingSupport == nil,
            removing == nil,
            removingSupport == nil,
            self.worker === expectedWorker
        else { return }
        invalidateReleaseSchedule()
        await stopWorker(matching: expectedWorker)
    }

    private func stopWorker(matching expectedWorker: DictationWorker?) async {
        let target: DictationWorker?
        if let expectedWorker {
            guard self.worker === expectedWorker else { return }
            target = expectedWorker
        } else {
            target = self.worker
        }
        let priorStop = releasingTask
        if let target, self.worker === target {
            self.worker = nil
            self.loadedModel = nil
        }
        guard target != nil || priorStop != nil else { return }
        let stopID = UUID()
        releasingID = stopID
        let stopTask = Task { [weak self] in
            await priorStop?.value
            if let target {
                await Task.detached(priority: .utility) {
                    await target.stop()
                }.value
            }
            if let self, self.releasingID == stopID {
                self.releasingTask = nil
            }
        }
        releasingTask = stopTask
        await stopTask.value
    }

    func stop() async {
        isTerminated = true
        invalidateReleaseSchedule()
        ensureDownloadTask?.cancel()
        ensureDownloadTask = nil
        ensureSupportTask?.cancel()
        ensureSupportTask = nil
        downloadTask?.cancel()
        supportDownloadTask?.cancel()
        try? await downloadTask?.value
        try? await supportDownloadTask?.value
        await release()
    }

    func prepareForTermination() {
        isTerminated = true
        invalidateReleaseSchedule()
        prewarmID = UUID()
        ensureDownloadTask?.cancel()
        ensureDownloadTask = nil
        ensureSupportTask?.cancel()
        ensureSupportTask = nil
        downloadTask?.cancel()
        supportDownloadTask?.cancel()
        prewarmTask?.cancel()
        prewarmTask = nil
        isPrewarming = false
        memoryMonitor = nil
        let activeWorker = worker
        worker = nil
        loadedModel = nil
        activeWorker?.terminate()
    }

    private func invalidateReleaseSchedule() {
        releaseEpoch &+= 1
        releaseTask?.cancel()
        releaseTask = nil
        activeReleaseSchedule = nil
    }

    private func scheduleRelease() {
        invalidateReleaseSchedule()
        guard !isTerminated,
            let worker = self.worker,
            worker.isRunning,
            idleRelease != .never,
            !transcribing,
            !isPrewarming,
            downloading == nil,
            downloadingSupport == nil,
            removing == nil,
            removingSupport == nil
        else { return }
        let interval = releaseDelayOverride ?? Duration.seconds(idleRelease.rawValue * 60)
        let schedule = ReleaseSchedule(
            epoch: releaseEpoch,
            workerID: worker.id,
            preference: idleRelease,
            deadline: releaseNow() + interval)
        activeReleaseSchedule = schedule
        let tolerance: Duration = releaseDelayOverride == nil ? .seconds(1) : .milliseconds(5)
        let sleeper = releaseSleep
        releaseTask = Task { [weak self] in
            if let sleeper {
                await sleeper(interval, tolerance)
            } else if interval > .zero {
                try? await Task.sleep(for: interval, tolerance: tolerance)
            }
            guard !Task.isCancelled,
                let self,
                !self.isTerminated,
                self.activeReleaseSchedule == schedule,
                self.releaseEpoch == schedule.epoch,
                self.idleRelease == schedule.preference,
                self.idleRelease != .never,
                !self.transcribing,
                !self.isPrewarming,
                self.downloading == nil,
                self.downloadingSupport == nil,
                self.removing == nil,
                self.removingSupport == nil,
                let currentWorker = self.worker,
                currentWorker.id == schedule.workerID
            else { return }
            await self.release(ifMatching: currentWorker, expectedEpoch: schedule.epoch)
        }
    }

    func resolvedDirectory(for model: DictationModel) -> URL? {
        if let customDir = customDirectories[model] {
            let valid = model.requiredFiles.allSatisfy { file in
                FileManager.default.fileExists(atPath: customDir.appendingPathComponent(file).path)
            }
            if valid { return customDir }
        }
        let candidateRoots = [
            root,
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/FluidAudio/Models"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/EnviousWispr/Models")
        ]
        for candidateRoot in candidateRoots {
            for folder in model.possibleFolderNames {
                let candidateDir = candidateRoot.appendingPathComponent(folder)
                let allFilesExist = model.requiredFiles.allSatisfy { file in
                    FileManager.default.fileExists(atPath: candidateDir.appendingPathComponent(file).path)
                }
                if allFilesExist {
                    return candidateDir
                }
            }
        }
        return nil
    }

    private func directory(for model: DictationModel) -> URL {
        if let resolved = resolvedDirectory(for: model) {
            return resolved
        }
        return root.appendingPathComponent(model.folderName)
    }
}
