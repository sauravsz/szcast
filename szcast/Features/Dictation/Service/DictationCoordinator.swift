import AppKit
import AVFoundation
import OSLog
import Synchronization

@MainActor
@Observable
final class DictationCoordinator {
    struct StageTelemetry: Sendable {
        let audioSeconds: Double
        let preprocessMs: Double
        let vadMs: Double
        let asrMs: Double
        let formatAndPolishMs: Double
        let totalMs: Double
        let wordCount: Int
        let modelID: String
        var releaseGraceMs: Double = 0
        var stopCaptureMs: Double = 0
        var specWaitMs: Double = 0
        var ctxWaitMs: Double = 0
        var s1BootMs: Double = 0
        var s1CacheN: Int?
        var s1PromptN: Int?
        var s1DecodeMs: Double?
        var s1Tokens: Int?
        var s1Rejected: Bool = false
        var bookkeepingMs: Double = 0
        var pasteMs: Double = 0

        var rtf: Double {
            audioSeconds > 0 ? (totalMs / 1000.0) / audioSeconds : 0
        }

        var summaryLine: String {
            let s1Cache = s1CacheN.map(String.init) ?? "-"
            let s1Prompt = s1PromptN.map(String.init) ?? "-"
            let s1Decode = s1DecodeMs.map { String(format: "%.0fms", $0) } ?? "-"
            let s1Tok = s1Tokens.map(String.init) ?? "-"
            let fmt =
                "Audio %.2fs · Grace %.0fms · Stop %.0fms · Spec %.0fms · DSP %.0fms "
                + "· VAD %.0fms · ASR %.0fms · Ctx %.0fms · Format %.0fms · S1Boot %.0fms "
                + "· S1Cache %@ · S1Prompt %@ · S1Decode %@ · S1Tok %@ · S1Rej %d "
                + "· Book %.0fms · Paste %.0fms · Total %.0fms · %.2fx RTF"
            return String(
                format: fmt,
                audioSeconds, releaseGraceMs, stopCaptureMs, specWaitMs, preprocessMs, vadMs, asrMs,
                ctxWaitMs, formatAndPolishMs, s1BootMs, s1Cache, s1Prompt, s1Decode, s1Tok,
                s1Rejected ? 1 : 0, bookkeepingMs, pasteMs, totalMs, rtf
            )
        }
    }

    enum Phase { case idle, starting, listening, transcribing, stopping }

    static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationLatency")

    // Only fixed stage names and durations. A paste callback is not proof that the target rendered the text.
    static func logStage(_ stage: StaticString, since start: ContinuousClock.Instant) {
        let elapsed = start.duration(to: .now).components
        let ms = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        logger.debug("Dictation \(String(describing: stage), privacy: .public) \(ms, format: .fixed(precision: 2))ms")
    }

    struct ContextEnvironment: Sendable {
        var isEnabled: @MainActor () -> Bool = { false }
        var policyEnvironment: @MainActor () -> DictationSourcePolicy.Environment
        var policySettings: @MainActor () -> DictationSourcePolicy.Settings
        var indexGeneration: @MainActor () -> Int64 = { 0 }
        var resolveActiveDocument:
            @MainActor (DictationScreenContext) -> DictationSourcePolicy.ActiveDocumentContext? = { _ in nil }
        var lookup: DictationContextLookup.Lookup
        var dateNow: @MainActor () -> Date = { Date() }
        var maxLookupWait: Duration?
        var isCommonWord: @Sendable (String) -> Bool = { DictationCommonEnglishLexicon.isCommonWord($0) }
        var phoneticKey: @Sendable (String) -> String = { DictationCommonEnglishLexicon.phoneticKey($0) }
    }

    struct SessionEnvironment {
        var target: @MainActor () -> InjectionTarget? = { InjectionTarget.current() }
        var foreground: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
        var feedback: @MainActor (NSHapticFeedbackManager.FeedbackPattern) -> Void = {
            NSHapticFeedbackManager.defaultPerformer.perform($0, performanceTime: .default)
        }
        var isSecureInput: @MainActor () -> Bool = { DictationInsertionContext.isSecureInputActive }
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
        var screenContextCapturer: (@Sendable (
            _ pid: pid_t, _ appName: String?, _ bundleID: String?, _ includeVisibleTree: Bool
        ) -> DictationScreenContext)?
        var screenContextOCREnricher: (@Sendable (
            _ base: DictationScreenContext, _ pid: pid_t?, _ allowOCR: Bool,
            _ hasScreenRecordingAccess: Bool, _ isSecureInputActive: Bool
        ) async -> DictationScreenContext)?
        var contextEnvironment: ContextEnvironment?
        var groqAudio: GroqAudioService?
        var deepgramAudio: DeepgramAudioService?
        var groqPolish: GroqPolishService?
        var deepgramStreamFactory: (@MainActor () -> DeepgramStreamingSession)?
        var ollamaTransport: TranscriptAIService.HTTPTransport?
        var peekSelection: (@MainActor (NSRunningApplication?) async -> String?)?
        var allowsModelDiscovery = true
    }

    let environment: SessionEnvironment
    let settings: AppSettings
    let hotKeys: HotKeyManager
    let models: DictationModelStore
    let dictionaryStore: DictationDictionaryStore
    let wordRepository: DictationWordRepository
    let patternStore: DictationPatternStore
    let voiceProfileStore: DictationVoiceProfileStore
    var insightsRevealToken: Int = 0
    let historyStore: DictationHistoryStore
    let s1Downloader = DictationS1Downloader()
    let s1Polisher = DictationS1Polisher()
    let groqAudio: GroqAudioService
    let deepgramAudio: DeepgramAudioService
    let groqPolish: GroqPolishService
    let livePreviewCoordinator = DictationLivePreviewCoordinator()
    let contextLookup: DictationContextLookup
    @ObservationIgnored var activeTargetToken: UUID?
    @ObservationIgnored var activeQueryToken: UUID?
    @ObservationIgnored var currentContextGate: DictationContextGate?
    @ObservationIgnored var activeDocumentContext: DictationSourcePolicy.ActiveDocumentContext?
    @ObservationIgnored var activeContextMatch: DictationSourcePolicy.MatchedActiveDocument?
    @ObservationIgnored var activeContextEvidence: DictationContextRanking.Evidence?
    let transformStore: DictationTransformStore
    @ObservationIgnored var aiTextCompletion: TranscriptAIService.AICleanupHandler?
    @ObservationIgnored var byokGroqAPIKey: (@MainActor () -> String?)?
    @ObservationIgnored var ollamaConnectionConfig: (@MainActor () -> (baseURL: String, defaultModel: String?)?)?
    @ObservationIgnored var macVocabularySourceProvider: (@MainActor () async -> DictationWordRepository.MacVocabularySnapshot)?
    @ObservationIgnored var appleIntelligenceNarrativeGenerator: DictationVoiceNarrator.NarrativeGenerator?

    var effectiveGroqAPIKey: String {
        let direct = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        return byokGroqAPIKey?() ?? ""
    }

    var effectiveOllamaConfig: (baseURL: String, model: String) {
        let conn = ollamaConnectionConfig?()
        let baseURL = conn?.baseURL ?? "http://localhost:11434/v1"
        let configured = settings.dictationOllamaPolishModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = conn?.defaultModel ?? (environment.allowsModelDiscovery ? Self.firstInstalledOllamaManifestModel() : nil)
            ?? ""
        return (baseURL, configured.isEmpty ? fallback : configured)
    }

    private static func firstInstalledOllamaManifestModel() -> String? {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".ollama/models/manifests/registry.ollama.ai/library")
        guard let libs = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }
        for lib in libs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let tags = try? FileManager.default.contentsOfDirectory(
                at: lib, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ), let firstTag = tags.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first {
                return "\(lib.lastPathComponent):\(firstTag.lastPathComponent)"
            }
        }
        return nil
    }
    var lastDictation: String?
    var lastStageTelemetry: StageTelemetry?
    var lastExecutedVoiceCommand: DictationTextFormatter.VoiceMetaCommand?
    var lastDeliveryWasDirectAX = false
    var isHandsFreeLocked = false
    var commandModeSelectedText: String?
    @ObservationIgnored var lastPressUptime: TimeInterval?
    let capture = DictationCapture()
    let audioDucker: DictationAudioDucker
    let cues = DictationCueRunner()
    let panel = DictationPanelController()
    let injector: TextInjector
    let showMessage: (String, DialogTone) -> Void
    private let confirmEnable: () async -> Bool
    @ObservationIgnored var phase: Phase = .idle
    @ObservationIgnored var token = UUID()
    @ObservationIgnored var enableTask: Task<Void, Never>?
    @ObservationIgnored var startTask: Task<Void, Never>?
    @ObservationIgnored var transcriptionTask: Task<Void, Never>?
    @ObservationIgnored var stopTask: Task<Void, Never>?
    @ObservationIgnored var rescueTask: Task<Void, Never>?
    @ObservationIgnored var rescueID: UUID?
    @ObservationIgnored var fileTranscriptionTask: Task<Void, Never>?
    @ObservationIgnored var fileTranscriptionToken: UUID?
    @ObservationIgnored var isTerminating = false
    @ObservationIgnored var isAddingSelectedWord = false
    @ObservationIgnored var cueTask: Task<Void, Never>?
    @ObservationIgnored var releaseGraceTask: Task<Void, Never>?
    @ObservationIgnored var releaseGraceStartedAt: ContinuousClock.Instant?
    @ObservationIgnored var autoLearnTask: Task<Void, Never>?
    @ObservationIgnored var historyTranscriptionTask: Task<Void, Never>?
    @ObservationIgnored var screenContextTask: Task<DictationScreenContext, Never>?
    @ObservationIgnored var activeScreenContext: DictationScreenContext = .empty
    @ObservationIgnored var speculativeTask: Task<Void, Never>?
    @ObservationIgnored var speculativeCoveredSample = 0
    @ObservationIgnored var speculativeChunks: [SpeculativeChunk] = []
    @ObservationIgnored var captureStartInstant: Double = 0
    struct StreamForwardState: Sendable {
        let stream: DeepgramStreamingSession
        let continuation: AsyncStream<[Float]>.Continuation
        let consumer: Task<Void, Never>
    }
    @ObservationIgnored var deepgramStream: DeepgramStreamingSession?
    @ObservationIgnored var deepgramStreamActive = false
    @ObservationIgnored nonisolated let deepgramForwarder = Mutex<StreamForwardState?>(nil)
    @ObservationIgnored var pendingStartCue: UUID?
    @ObservationIgnored var activeTranscriptionSamples: [Float] = []
    @ObservationIgnored var awaitingCancelledStopToken: UUID?
    @ObservationIgnored var rescuedCancelledStopSamples: (token: UUID, samples: [Float])?
    @ObservationIgnored var finishWhenStarted = false
    @ObservationIgnored var rawModeSession = false
    @ObservationIgnored var target: InjectionTarget?
    /// The field a mic button is dictating into; nil for a shortcut's session.
    var field: DictationField?

    var effectiveOtherAudioMode: DictationOtherAudioMode {
        settings.dictationPauseMedia ? .pause : settings.dictationOtherAudioMode
    }

    init(
        settings: AppSettings, hotKeys: HotKeyManager, models: DictationModelStore,
        injector: TextInjector, audioDucker: DictationAudioDucker,
        dictionaryStore: DictationDictionaryStore? = nil,
        wordRepository: DictationWordRepository? = nil,
        historyStore: DictationHistoryStore? = nil,
        patternStore: DictationPatternStore? = nil,
        voiceProfileStore: DictationVoiceProfileStore? = nil,
        transformStore: DictationTransformStore? = nil,
        environment: SessionEnvironment = SessionEnvironment(),
        confirmEnable: @escaping () async -> Bool,
        showMessage: @escaping (String, DialogTone) -> Void
    ) {
        self.environment = environment
        self.settings = settings
        self.hotKeys = hotKeys
        self.models = models
        self.injector = injector
        self.audioDucker = audioDucker
        self.groqAudio = environment.groqAudio ?? GroqAudioService()
        self.deepgramAudio = environment.deepgramAudio ?? DeepgramAudioService()
        self.groqPolish = environment.groqPolish ?? GroqPolishService()
        let fallbackLookup: DictationContextLookup.Lookup = { _, _, _ in nil }
        self.contextLookup = DictationContextLookup(
            now: environment.now,
            lookup: environment.contextEnvironment?.lookup ?? fallbackLookup
        )
        self.dictionaryStore = dictionaryStore ?? DictationDictionaryStore()
        self.wordRepository = wordRepository ?? DictationWordRepository()
        self.historyStore = historyStore ?? DictationHistoryStore()
        self.patternStore = patternStore ?? DictationPatternStore()
        self.voiceProfileStore = voiceProfileStore ?? DictationVoiceProfileStore()
        self.transformStore = transformStore ?? DictationTransformStore()
        self.confirmEnable = confirmEnable
        self.showMessage = showMessage
        self.dictionaryStore.selfLearningEnabled = settings.dictationAutoLearnDictionary
        self.wordRepository.isEnabled = settings.dictationMacWordRepoEnabled
        panel.onAccept = { [weak self] in self?.accept() }
        panel.onCancel = { [weak self] in self?.cancel() }
        capture.onLevels = { [weak self] levels in
            guard let self else { return }
            panel.state.levels = levels
            panel.state.isSpeechActive = levels.contains { $0 > 0.14 }
            if pendingStartCue == token { playStartCue() }
        }
        capture.onLimit = { [weak self] in self?.accept() }
        capture.onAutoStopSilence = { [weak self] in self?.accept() }
        capture.onSilenceWarning = { [weak self] silent in
            guard let self else { return }
            panel.state.isMicSilent = silent
            panel.resizeForCurrentState()
        }
        capture.onClippingWarning = { clipping in
            if clipping {
                Self.logger.warning("Microphone signal clipping detected")
            }
        }
        capture.onClamshellWarning = { [weak self] muffled in
            guard let self else { return }
            panel.state.isClamshellMuffled = muffled
            panel.resizeForCurrentState()
        }
        capture.onSamples = Self.makeSampleHandler(
            coordinator: self, livePreview: livePreviewCoordinator
        )
        capture.onPauseBoundary = Self.makePauseBoundaryHandler(coordinator: self)
        livePreviewCoordinator.onPreviewText = { [weak self] preview in
            Task { @MainActor [weak self] in
                guard let self, phase == .listening else { return }
                panel.updatePreviewText(preview)
            }
        }
        self.lastDictation = self.historyStore.items.first?.text
        self.voiceProfileStore.updateWordCount(self.historyStore.store.totalDictationWordCount())
        self.historyStore.onHistoryChanged = { [weak self] in
            self?.refreshVoiceProfileIfEligible()
        }
        self.historyStore.skipAudioArchiveOnSuccess = (settings.dictationAudioRetentionDays == 0)
        syncCapturePreferences()
        schedulePatternBootstrapFromHistory()
    }

    private func schedulePatternBootstrapFromHistory() {
        let store = historyStore.store
        let patterns = patternStore
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard self != nil, !Task.isCancelled else { return }
            let records = store.all(kind: .dictation, limit: 350)
            let inputs = records.map {
                DictationPatternInput(
                    recordID: $0.id,
                    text: $0.text,
                    rawText: $0.rawText,
                    appBundleID: $0.appBundleID,
                    appName: $0.appName,
                    createdAt: $0.createdAt
                )
            }
            patterns.bootstrapFromHistory(inputs)
        }
    }

    nonisolated static func makeSampleHandler(
        coordinator: DictationCoordinator,
        livePreview: DictationLivePreviewCoordinator
    ) -> @Sendable ([Float]) -> Void {
        { [weak coordinator] samples in
            livePreview.feed(samples)
            guard let coordinator else { return }
            coordinator.enqueueStreamSamples(samples)
        }
    }

    private nonisolated func enqueueStreamSamples(_ samples: [Float]) {
        deepgramForwarder.withLock { state in
            _ = state?.continuation.yield(samples)
        }
    }

    nonisolated func takeStreamForwarder(matching stream: DeepgramStreamingSession? = nil) -> StreamForwardState? {
        deepgramForwarder.withLock { state in
            if let stream, state?.stream !== stream { return nil }
            let popped = state
            state = nil
            return popped
        }
    }

    nonisolated func cancelStreamForwarder(matching stream: DeepgramStreamingSession? = nil) {
        guard let popped = takeStreamForwarder(matching: stream) else { return }
        popped.continuation.finish()
        popped.consumer.cancel()
    }

    nonisolated static func makePauseBoundaryHandler(
        coordinator: DictationCoordinator
    ) -> @Sendable (Int) -> Void {
        { [weak coordinator] candidateEndSample in
            Task { @MainActor [weak coordinator] in
                coordinator?.handlePauseBoundary(candidateEndSample: candidateEndSample)
            }
        }
    }

    func applyAudioRetentionPolicy() {
        historyStore.applyRetentionPolicy(days: settings.dictationAudioRetentionDays)
    }

    /// Exports a redacted hardware, settings, permission, and timing bundle (zero transcripts, keys, or secrets).
    func redactedDiagnosticBundleJSON() -> String {
        diagnosticBundle(settings: settings, model: resolvedLocalModelAndLanguage().model)
    }

    func syncCapturePreferences() {
        let shouldArm = settings.dictationEnabled && settings.dictationWarmPreRoll
        capture.configureWarmPreRoll(
            enabled: shouldArm,
            microphoneID: settings.dictationMicrophone,
            voiceProcessing: settings.dictationVoiceProcessing
        )
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != settings.dictationEnabled else { return }
        guard enabled else {
            settings.dictationEnabled = false
            historyTranscriptionTask?.cancel()
            historyTranscriptionTask = nil
            rescueTask?.cancel()
            rescueID = nil
            rescueTask = nil
            fileTranscriptionTask?.cancel()
            fileTranscriptionTask = nil
            fileTranscriptionToken = nil
            invalidateContextSession()
            wordRepository.invalidatePendingWork()
            syncCapturePreferences()
            enableTask?.cancel()
            cancel()
            DictationLlamaServerManager.shared.stop()
            Task { [models] in await models.release() }
            return
        }
        guard enableTask == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        enableTask = Task { [weak self] in
            guard let self else { return }
            defer { enableTask = nil }
            guard await confirmEnable(), !Task.isCancelled else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard granted else {
                showMessage(
                    String(localized: "Allow szcast to use the microphone in System Settings"), .danger)
                return
            }
            settings.dictationEnabled = true
            wordRepository.isEnabled = settings.dictationMacWordRepoEnabled
            if settings.dictationMacWordRepoEnabled,
               wordRepository.lastRefreshedAt == nil,
               let sourceProvider = macVocabularySourceProvider {
                wordRepository.refreshIfNeeded(minimumInterval: 300, sourceProvider: sourceProvider)
            }
            syncCapturePreferences()
            if settings.dictationDestination.pastes { Permissions.ensureAccessibility() }
            if settings.dictationLivePreviewEnabled {
                livePreviewCoordinator.prewarm(
                    locale: DictationLanguage.previewLocale(for: settings.dictationLanguage))
            }
            if settings.dictationS1Enabled {
                DictationLlamaServerManager.shared.prewarm(idleRelease: settings.dictationS1IdleRelease)
            }
        }
    }

    func downloadModel(_ model: DictationModel) async {
        do {
            try await models.download(model)
            if settings.dictationEnabled, settings.dictationModel == model {
                models.ensurePrewarmed(model)
            }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch { showMessage(error.localizedDescription, .danger) }
    }

    func removeModel(_ model: DictationModel) async {
        do { try await models.delete(model) } catch { showMessage(error.localizedDescription, .danger) }
    }

    var holdShortcutIssue: String? {
        guard let binding = hotKeys.binding(for: .dictation) else { return nil }
        guard binding.shortcut != nil || binding.holdKey != nil else {
            return String(localized: "Record a single modifier or a key combination for hold to talk.")
        }
        if let owner = hotKeys.conflictOwner(of: binding, excluding: .dictation) {
            return String(localized: "This shortcut is also used by \(owner). Record another shortcut.")
        }
        return nil
    }

    var accessibilityStuckIssue: String? {
        (Permissions.isAccessibilityTrusted() && hotKeys.accessibilityStuck)
            ? String(localized: "Dictation shortcut stopped responding even though Accessibility looks allowed.")
            : nil
    }

    var isEnabled: Bool { settings.dictationEnabled }
    var hasModel: Bool { models.isInstalled(settings.dictationModel) }
}

/// Which editor a mic session belongs to, so only that field's button shows it running.
struct DictationField: Equatable {
    let editor: ObjectIdentifier
    var isTranscribing = false
}
