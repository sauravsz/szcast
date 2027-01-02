import AppKit
import AVFoundation
import OSLog

extension DictationCoordinator {
    func pressed() {
        pressed(rawMode: false)
    }

    func pressedSecondary() {
        pressed(rawMode: true)
    }

    /// Short tap of the hold-to-talk modifier key (e.g. Fn): stops an active hands-free session cleanly.
    func holdTapped() {
        guard settings.dictationEnabled, phase != .stopping else { return }
        if phase == .starting || phase == .listening,
           isHandsFreeLocked || settings.dictationMode == .toggle
        {
            isHandsFreeLocked = false
            panel.state.isLockedHandsFree = false
            panel.resizeForCurrentState()
            finishWhenStarted = false
            finish()
        }
    }

    /// Rapid double-tap of the hold-to-talk modifier key (e.g. Fn): toggles hands-free recording.
    func holdDoubleTapped() {
        guard settings.dictationEnabled, phase != .stopping else { return }
        if phase == .starting || phase == .listening {
            isHandsFreeLocked = false
            panel.state.isLockedHandsFree = false
            panel.resizeForCurrentState()
            finishWhenStarted = false
            finish()
            return
        }
        guard phase == .idle else { return }
        guard settings.dictationDoubleTapToLock else { return }
        lastPressUptime = nil
        releaseGraceTask?.cancel()
        releaseGraceTask = nil
        releaseGraceStartedAt = nil
        rawModeSession = false
        isHandsFreeLocked = true
        panel.state.isLockedHandsFree = true
        environment.feedback(.generic)
        begin(target: environment.target())
    }

    private func pressed(rawMode: Bool) {
        guard settings.dictationEnabled else { return }
        if phase == .stopping { return }
        if settings.dictationMode == .pushToTalk,
            !rawMode,
            hotKeys.binding(for: .dictation)?.shortcut == nil,
            hotKeys.binding(for: .dictation)?.holdKey == nil
        {
            showMessage(
                String(localized: "Hold to talk needs a key combination or a single modifier"), .danger)
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let interval = lastPressUptime.map { now - $0 } ?? .greatestFiniteMagnitude
        lastPressUptime = now
        let wasHandsFreeLocked = isHandsFreeLocked

        if phase != .idle {
            // Second press inside the double-tap window locks an active push-to-talk start hands-free.
            if !rawMode,
               settings.dictationMode == .pushToTalk,
               settings.dictationDoubleTapToLock,
               !wasHandsFreeLocked,
               phase == .starting || phase == .listening,
               interval < 0.45
            {
                releaseGraceTask?.cancel()
                releaseGraceTask = nil
                releaseGraceStartedAt = nil
                isHandsFreeLocked = true
                finishWhenStarted = false
                panel.state.isLockedHandsFree = true
                panel.resizeForCurrentState()
                environment.feedback(.generic)
                return
            }
            if wasHandsFreeLocked || settings.dictationMode == .toggle || rawMode {
                isHandsFreeLocked = false
                panel.state.isLockedHandsFree = false
                panel.resizeForCurrentState()
                finishWhenStarted = false
                finish()
            }
            return
        }
        isHandsFreeLocked = false
        rawModeSession = rawMode
        begin(target: environment.target())
    }

    /// A field's own mic: click to start and click to finish, whatever the shortcut's mode or focus.
    func toggle(into editor: any InjectableTextView) {
        guard settings.dictationEnabled, phase != .stopping else { return }
        guard phase == .idle else {
            if field?.editor == ObjectIdentifier(editor) { finish() }
            return
        }
        field = DictationField(editor: ObjectIdentifier(editor))
        begin(target: .ownEditor(editor))
    }

    /// Starts a hands-free dictation session from Apple Shortcuts or AppIntents.
    @discardableResult
    func startFromIntent() -> Bool {
        guard settings.dictationEnabled, phase == .idle else { return false }
        lastPressUptime = nil
        releaseGraceTask?.cancel()
        releaseGraceTask = nil
        releaseGraceStartedAt = nil
        rawModeSession = false
        isHandsFreeLocked = true
        panel.state.isLockedHandsFree = true
        begin(target: environment.target())
        return phase != .idle
    }

    private func finish() {
        if phase == .starting {
            finishWhenStarted = true
        } else {
            accept()
        }
    }

    var currentS1Settings: DictationS1Settings {
        DictationS1Settings(
            enabled: settings.dictationS1Enabled,
            tone: settings.dictationS1Tone,
            structure: settings.dictationS1Structure,
            context: settings.dictationS1Context,
            idleRelease: settings.dictationS1IdleRelease,
            alwaysPolish: settings.dictationAlwaysPolish
        )
    }

    private static var isLowMemoryMac: Bool {
        ProcessInfo.processInfo.physicalMemory <= 9_000_000_000
    }

    func prewarm() {
        guard settings.dictationEnabled else { return }
        DictationCapture.warmDeviceDiscovery()
        Task.detached(priority: .utility) {
            DictationCommonEnglishLexicon.warmUp()
        }
        if settings.dictationTranscriptionProvider == .local {
            models.ensurePrewarmed(settings.dictationModel)
            if settings.dictationVADEnabled {
                models.ensureSupportModelInstalled(.sileroVAD)
            }
        }
        if settings.dictationLivePreviewEnabled {
            livePreviewCoordinator.prewarm(
                locale: DictationLanguage.previewLocale(for: settings.dictationLanguage))
        }
        // On 8 GB Macs, keep RAM free until hotkey-down (`begin`), avoiding premature swap pressure.
        if !Self.isLowMemoryMac,
           settings.dictationS1Enabled,
           DictationLlamaServerManager.isModelAvailable,
           DictationPolishProvider.resolved(
               preferred: settings.dictationPolishProvider,
               groqAPIKey: effectiveGroqAPIKey,
               hasOllamaModel: !effectiveOllamaConfig.model.isEmpty
           ) == .localS1 {
            DictationLlamaServerManager.shared.startDaemon(
                idleRelease: settings.dictationS1IdleRelease,
                settings: currentS1Settings
            )
        }
    }

    private func begin(target: InjectionTarget?) {
        invalidateContextSession()
        releaseGraceTask?.cancel()
        releaseGraceTask = nil
        releaseGraceStartedAt = nil
        autoLearnTask?.cancel()
        autoLearnTask = nil
        let sourceApp = target?.externalApp ?? environment.foreground()
        let sensitiveApp = DictationVocabularyExtractor.isSensitiveApp(
            bundleID: sourceApp?.bundleIdentifier, appName: sourceApp?.localizedName)
        let shouldReadSelection = settings.dictationCommandModeEnabled && !rawModeSession && !sensitiveApp
        let shouldReadCaret = settings.dictationPillPosition == .nearCaret && target?.ownEditor == nil
        let checkSecurity = field == nil
        if checkSecurity, environment.isSecureInput() {
            showMessage(String(localized: "Dictation is paused inside password fields"), .neutral)
            return
        }
        if settings.dictationTranscriptionProvider == .local {
            guard models.isInstalled(settings.dictationModel) else {
                field = nil
                showMessage(String(localized: "Download the dictation model in Settings first"), .danger)
                return
            }
            models.prewarm(settings.dictationModel)
        } else {
            let cloudProvider = settings.dictationCloudSpeechProvider
            guard DictationCloudSpeechService.hasAPIKey(
                for: cloudProvider,
                groqAPIKey: effectiveGroqAPIKey,
                deepgramAPIKey: settings.deepgramAPIKey
            ) else {
                field = nil
                showMessage(DictationCloudSpeechService.missingKeyPrompt(for: cloudProvider), .danger)
                return
            }
        }
        token = UUID()
        let current = token
        activeTargetToken = UUID()
        activeQueryToken = UUID()
        phase = .starting
        finishWhenStarted = false
        rescueTask?.cancel()
        rescueID = nil
        rescueTask = nil
        speculativeTask?.cancel()
        speculativeTask = nil
        speculativeCoveredSample = 0
        speculativeChunks = []
        captureStartInstant = ProcessInfo.processInfo.systemUptime
        self.target = target
        publishContextGate(usedOCR: false, deadline: nil)
        self.commandModeSelectedText = nil
        panel.state.commandModeText = nil
        panel.state.isWhisperMode = settings.dictationWhisperMode
        panel.state.isLockedHandsFree = isHandsFreeLocked
        panel.state.isRawMode = rawModeSession
        panel.state.isMuted = false
        panel.state.onToggleMute = { [weak self] in
            guard let self else { return }
            let next = !capture.isMuted
            capture.setMuted(next)
            panel.state.isMuted = next
        }
        panel.state.onAccept = { [weak self] in self?.finish() }
        panel.state.onCancel = { [weak self] in self?.cancel() }
        panel.state.onSelectLanguage = { [weak self] newLanguage in
            self?.switchLanguageMidSession(to: newLanguage)
        }
        // Surface the pill before synchronous AX IPC so hotkey press feels instant.
        panel.show(
            position: settings.dictationPillPosition,
            compact: settings.dictationCompactPill,
            caretRect: nil,
            activeLanguage: settings.dictationLanguage
        )
        let wakeSnapshot = (checkSecurity || shouldReadSelection || shouldReadCaret)
            ? readWakeSnapshot(
                in: target,
                includeSelectedText: shouldReadSelection,
                includeCaretRect: shouldReadCaret
            )
            : DictationInsertionContext.WakeSnapshot(isSecure: false, selectedText: nil, caretRect: nil)
        if checkSecurity, wakeSnapshot.isSecure {
            reset()
            showMessage(String(localized: "Dictation is paused inside password fields"), .neutral)
            return
        }
        if let sel = wakeSnapshot.selectedText, !sel.isEmpty {
            self.commandModeSelectedText = sel
            panel.state.commandModeText = sel
            panel.resizeForCurrentState()
        }
        if let caretRect = wakeSnapshot.caretRect {
            panel.show(
                position: settings.dictationPillPosition,
                compact: settings.dictationCompactPill,
                caretRect: caretRect,
                activeLanguage: settings.dictationLanguage
            )
        }
        if settings.dictationS1Enabled, !settings.dictationInstantInsertion,
           DictationLlamaServerManager.isModelAvailable,
           DictationPolishProvider.resolved(
               preferred: settings.dictationPolishProvider,
               groqAPIKey: effectiveGroqAPIKey,
               hasOllamaModel: !effectiveOllamaConfig.model.isEmpty
           ) == .localS1 {
            DictationLlamaServerManager.shared.startDaemon(
                idleRelease: settings.dictationS1IdleRelease,
                settings: currentS1Settings
            )
        }
        environment.feedback(.alignment)
        pendingStartCue = settings.dictationPlaysSounds ? current : nil
        if pendingStartCue == nil { audioDucker.begin(mode: effectiveOtherAudioMode) }
        startScreenContextCapture(for: target?.externalApp ?? environment.foreground())
        if settings.dictationMacWordRepoEnabled, !settings.dictationInstantInsertion, !rawModeSession, !sensitiveApp {
            wordRepository.prewarmRecoveryIndex()
        }
        if settings.dictationTranscriptionProvider == .cloud,
           settings.dictationCloudSpeechProvider == .deepgram,
           !settings.deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            if let existingStream = deepgramStream {
                Task { await existingStream.cancel() }
            }
            let stream = environment.deepgramStreamFactory?() ?? DeepgramStreamingSession()
            deepgramStream = stream
            deepgramStreamActive = true
            let (pcmStream, continuation) = AsyncStream<[Float]>.makeStream()
            let consumer = Task {
                for await samples in pcmStream {
                    guard !Task.isCancelled else { break }
                    await stream.sendPCM(samples)
                }
            }
            let previousForwarder = deepgramForwarder.withLock { state -> StreamForwardState? in
                let old = state
                state = StreamForwardState(stream: stream, continuation: continuation, consumer: consumer)
                return old
            }
            previousForwarder?.continuation.finish()
            previousForwarder?.consumer.cancel()
            let dgKey = settings.deepgramAPIKey
            let dgModel = settings.dictationDeepgramModel
            let dgLang = settings.dictationLanguage
            let streamCanShare: @Sendable () async -> Bool = { @MainActor [weak self] in
                guard let self,
                      self.token == current,
                      !Task.isCancelled,
                      self.settings.dictationEnabled,
                      !self.rawModeSession,
                      !self.environment.isSecureInput(),
                      !self.isFocusedFieldSecure(in: self.target),
                      self.settings.dictationShareVocabulary
                else { return false }
                return true
            }
            Task { [weak self] in
                guard let self, token == current else { return }
                let nowInstant = self.contextClockNow()
                let streamDeadline = nowInstant.advanced(by: .milliseconds(100))
                if settings.dictationShareVocabulary, !settings.dictationInstantInsertion {
                    _ = await resolvedScreenContextForCurrentSession(
                        until: streamDeadline, acceptEarlyTerms: true)
                }
                guard token == current, deepgramStream === stream, deepgramStreamActive,
                      settings.dictationEnabled, !rawModeSession, !environment.isSecureInput(),
                      !isFocusedFieldSecure(in: target) else {
                    cancelStreamForwarder(matching: stream)
                    await stream.cancel()
                    return
                }
                if settings.dictationShareVocabulary {
                    _ = consumeReadyProjectEvidence(usedOCR: activeScreenContext.usedOCR, deadline: nil)
                }
                let hints = settings.dictationShareVocabulary ? mergedVocabularyHints() : []
                await stream.start(
                    apiKey: dgKey, model: dgModel, language: dgLang,
                    keyterms: hints, canShareKeyterms: streamCanShare
                )
            }
        } else {
            cancelStreamForwarder()
            deepgramStream = nil
            deepgramStreamActive = false
        }
        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                let autoStopSeconds = (settings.dictationMode != .pushToTalk || isHandsFreeLocked || rawModeSession)
                    ? settings.dictationAutoStopSilenceSeconds : 0
                try await capture.start(
                    microphoneID: settings.dictationMicrophone,
                    whisperMode: settings.dictationWhisperMode,
                    allowLongCapture: isHandsFreeLocked || rawModeSession || settings.dictationMode == .pushToTalk,
                    startMuted: false,
                    autoStopSilenceSeconds: autoStopSeconds,
                    voiceProcessing: settings.dictationVoiceProcessing
                )
                guard token == current, settings.dictationEnabled else {
                    _ = await capture.stop()
                    return
                }
                phase = .listening
                if settings.dictationLivePreviewEnabled {
                    livePreviewCoordinator.start(
                        locale: DictationLanguage.previewLocale(for: settings.dictationLanguage))
                }
                if finishWhenStarted { accept() }
            } catch {
                guard token == current else { return }
                reset()
                showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func handlePauseBoundary(candidateEndSample: Int) {
        // Local dictation stays in one contiguous buffer; ParakeetRecognizer carries decoder state
        // across its internal 15s windows so pauses never split sentences or duplicate overlap words.
        _ = candidateEndSample
    }

    /// A Bluetooth headset's output resumes up to a quarter second after the first samples.
    private static let bluetoothSettle = Duration.milliseconds(500)

    func playStartCue() {
        pendingStartCue = nil
        let current = token
        cueTask = Task { [weak self] in
            guard let self else { return }
            if capture.isBluetooth { try? await Task.sleep(for: Self.bluetoothSettle) }
            guard token == current, phase == .starting || phase == .listening else { return }
            cues.play(.start)
            audioDucker.begin(mode: effectiveOtherAudioMode)
        }
    }

    func released() {
        guard settings.dictationMode == .pushToTalk, !rawModeSession else { return }
        if isHandsFreeLocked { return }
        if phase == .starting { finishWhenStarted = true }
        if phase == .listening {
            let current = token
            releaseGraceTask?.cancel()
            releaseGraceStartedAt = ContinuousClock.now
            releaseGraceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard let self,
                      !Task.isCancelled,
                      token == current,
                      phase == .listening,
                      !isHandsFreeLocked else { return }
                accept()
            }
        }
    }

    /// Release of the secondary "dictate without AI polish" shortcut: holding > 0.28s acts as
    /// push-to-talk; a quick tap stays listening until tapped again.
    func releasedSecondary() {
        guard settings.dictationMode == .pushToTalk, rawModeSession else { return }
        if isHandsFreeLocked { return }
        guard ProcessInfo.processInfo.systemUptime - captureStartInstant > 0.28 else { return }
        if phase == .starting { finishWhenStarted = true }
        if phase == .listening {
            let current = token
            releaseGraceTask?.cancel()
            releaseGraceStartedAt = ContinuousClock.now
            releaseGraceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard let self,
                      !Task.isCancelled,
                      token == current,
                      phase == .listening,
                      !isHandsFreeLocked else { return }
                accept()
            }
        }
    }

    /// Chunk spacing from the caret, else nil.
    func insertionContext() -> DictationTextFormatter.Context? {
        guard target?.ownEditor != nil || Permissions.isAccessibilityTrusted() else { return nil }
        return DictationInsertionContext.read(in: target)
    }

    func cancel(in editor: any InjectableTextView) {
        guard let target = target?.ownEditor, target === editor else { return }
        cancel()
    }

    func cancel() {
        if phase == .idle, panel.state.phase == .fallback, panel.state.fallbackText != nil {
            invalidateContextSession()
            token = UUID()
            panel.close()
            return
        }
        guard phase != .stopping, phase != .idle || !settings.dictationEnabled else { return }
        invalidateContextSession()
        releaseGraceTask?.cancel()
        releaseGraceTask = nil
        releaseGraceStartedAt = nil
        autoLearnTask?.cancel()
        autoLearnTask = nil
        let pendingStart = startTask
        let pendingTranscription = transcriptionTask
        let cancelledSessionToken = token
        awaitingCancelledStopToken = cancelledSessionToken
        let retainCancelled = settings.dictationRetainCancelled
        let capturedSnapshot = phase == .listening ? capture.snapshot() : []
        let inFlightSamples = activeTranscriptionSamples
        activeTranscriptionSamples = []
        let activeModel = settings.dictationModel
        let activeLanguage = settings.dictationLanguage
        let frontApp = target?.externalApp ?? environment.foreground()
        let wasLongHoldRecovery = !retainCancelled
        if phase == .listening { environment.feedback(.generic) }
        reset()
        phase = .stopping
        let current = token
        stopTask = Task { [weak self] in
            guard let self else { return }
            await pendingStart?.value
            await pendingTranscription?.value
            let rescuedFromAccept = rescuedCancelledStopSamples?.token == cancelledSessionToken
                ? rescuedCancelledStopSamples?.samples ?? []
                : []
            if rescuedCancelledStopSamples?.token == cancelledSessionToken {
                rescuedCancelledStopSamples = nil
            }
            if awaitingCancelledStopToken == cancelledSessionToken {
                awaitingCancelledStopToken = nil
            }
            let stoppedSamples = (inFlightSamples.isEmpty && rescuedFromAccept.isEmpty)
                ? await capture.stop()
                : []
            let samplesToKeep = [stoppedSamples, capturedSnapshot, inFlightSamples, rescuedFromAccept]
                .max(by: { $0.count < $1.count }) ?? []
            // Always rescue long interrupted sessions (>= 2.5s) or any session when retainCancelled is enabled.
            let shouldRescueAudio = (retainCancelled && samplesToKeep.count >= 8_000)
                || samplesToKeep.count >= 40_000
            if isTerminating || !settings.dictationEnabled {
                if shouldRescueAudio {
                    historyStore.addAsync(
                        text: String(localized: "[Interrupted Dictation — Audio Saved]"),
                        rawText: "",
                        duration: Double(samplesToKeep.count) / Double(DictationWire.sampleRate),
                        appName: frontApp?.localizedName,
                        appBundleID: frontApp?.bundleIdentifier,
                        samples: samplesToKeep,
                        modelID: activeModel.rawValue,
                        forceArchiveAudio: true
                    )
                }
                if !isTerminating { await models.stop() }
                if token == current { phase = .idle; stopTask = nil }
                return
            }
            if token == current { phase = .idle; stopTask = nil }
            guard shouldRescueAudio else { return }
            rescueTask?.cancel()
            let activeRescueID = UUID()
            rescueID = activeRescueID
            rescueTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.rescueID == activeRescueID {
                        self.rescueID = nil
                        self.rescueTask = nil
                    }
                }
                let rescueModel: DictationModel? = (self.settings.dictationTranscriptionProvider == .local
                    && self.models.isInstalled(activeModel))
                    ? activeModel
                    : self.installedFallbackLocalModel()
                var savedTranscribed = false
                if !Task.isCancelled,
                   self.settings.dictationEnabled,
                   let rescueModel,
                   let timed = try? await self.models.transcribeTimed(
                       samplesToKeep, model: rescueModel, language: activeLanguage,
                       useVAD: self.settings.dictationVADEnabled
                   ),
                   !Task.isCancelled,
                   self.settings.dictationEnabled,
                   !DictationInsertionContext.stripControlCharacters(timed.text)
                       .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    let cleanRawText = DictationInsertionContext.stripControlCharacters(timed.text)
                    let formatted = DictationInsertionContext.stripControlCharacters(
                        DictationS1Settings.normalizeSentenceCapitalization(
                            DictationTextFormatter.format(cleanRawText, context: nil)
                        )
                    )
                    self.historyStore.addAsync(
                        text: formatted,
                        rawText: cleanRawText,
                        duration: Double(samplesToKeep.count) / Double(DictationWire.sampleRate),
                        appName: frontApp?.localizedName,
                        appBundleID: frontApp?.bundleIdentifier,
                        samples: samplesToKeep,
                        words: timed.words,
                        segments: timed.segments,
                        modelID: rescueModel.rawValue
                    )
                    if !Task.isCancelled, self.token == current {
                        self.lastDictation = formatted
                    }
                    savedTranscribed = true
                } else {
                    self.historyStore.addAsync(
                        text: String(localized: "[Interrupted Dictation — Audio Saved]"),
                        rawText: "",
                        duration: Double(samplesToKeep.count) / Double(DictationWire.sampleRate),
                        appName: frontApp?.localizedName,
                        appBundleID: frontApp?.bundleIdentifier,
                        samples: samplesToKeep,
                        modelID: (rescueModel ?? activeModel).rawValue,
                        forceArchiveAudio: true
                    )
                }
                if wasLongHoldRecovery, !Task.isCancelled, self.settings.dictationEnabled {
                    let msg = savedTranscribed
                        ? String(localized: "Interrupted dictation saved to History")
                        : String(localized: "Interrupted audio saved to History")
                    self.showMessage(msg, .neutral)
                }
            }
        }
    }

    func prepareForTermination() {
        isTerminating = true
        historyTranscriptionTask?.cancel()
        historyTranscriptionTask = nil
        rescueTask?.cancel()
        rescueID = nil
        rescueTask = nil
        fileTranscriptionTask?.cancel()
        fileTranscriptionTask = nil
        fileTranscriptionToken = nil
        invalidateContextSession()
        enableTask?.cancel()
        releaseGraceTask?.cancel()
        releaseGraceStartedAt = nil
        autoLearnTask?.cancel()
        screenContextTask?.cancel()
        speculativeTask?.cancel()
        capture.configureWarmPreRoll(enabled: false, microphoneID: nil, voiceProcessing: false)
        cancel()
        cueTask?.cancel()
        audioDucker.restoreImmediately()
        models.prepareForTermination()
        s1Downloader.cancelDownload()
        DictationLlamaServerManager.shared.stop()
        wordRepository.prepareForTermination()
        patternStore.prepareForTermination()
        voiceProfileStore.prepareForTermination()
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
    }

    func finalizeTelemetry(token expected: UUID, bookkeepingMs: Double, pasteMs: Double) {
        guard token == expected, var telemetry = lastStageTelemetry else { return }
        telemetry.bookkeepingMs = bookkeepingMs
        telemetry.pasteMs = pasteMs
        lastStageTelemetry = telemetry
        let s1Cache = telemetry.s1CacheN.map(String.init) ?? "-"
        let s1Prompt = telemetry.s1PromptN.map(String.init) ?? "-"
        let s1Decode = telemetry.s1DecodeMs.map { String(format: "%.1f", $0) } ?? "-"
        let s1Tokens = telemetry.s1Tokens.map(String.init) ?? "-"
        Self.logger.notice(
            """
            Dictation telemetry: audio=\(telemetry.audioSeconds, format: .fixed(precision: 2))s \
            releaseGrace=\(telemetry.releaseGraceMs, format: .fixed(precision: 1))ms \
            stopCapture=\(telemetry.stopCaptureMs, format: .fixed(precision: 1))ms \
            specWait=\(telemetry.specWaitMs, format: .fixed(precision: 1))ms \
            dsp=\(telemetry.preprocessMs, format: .fixed(precision: 1))ms \
            vad=\(telemetry.vadMs, format: .fixed(precision: 1))ms \
            asr=\(telemetry.asrMs, format: .fixed(precision: 1))ms \
            ctxWait=\(telemetry.ctxWaitMs, format: .fixed(precision: 1))ms \
            format=\(telemetry.formatAndPolishMs, format: .fixed(precision: 1))ms \
            s1Boot=\(telemetry.s1BootMs, format: .fixed(precision: 1))ms \
            s1CacheN=\(s1Cache, privacy: .public) \
            s1PromptN=\(s1Prompt, privacy: .public) \
            s1Decode=\(s1Decode, privacy: .public)ms \
            s1Tokens=\(s1Tokens, privacy: .public) \
            s1Rejected=\(telemetry.s1Rejected ? 1 : 0) \
            bookkeeping=\(telemetry.bookkeepingMs, format: .fixed(precision: 1))ms \
            paste=\(telemetry.pasteMs, format: .fixed(precision: 1))ms \
            total=\(telemetry.totalMs, format: .fixed(precision: 1))ms \
            words=\(telemetry.wordCount) model=\(telemetry.modelID, privacy: .public)
            """
        )
    }

    func reset(cancelTranscription: Bool = true, keepPanel: Bool = false) {
        invalidateContextSession()
        token = UUID()
        releaseGraceTask?.cancel()
        releaseGraceTask = nil
        releaseGraceStartedAt = nil
        screenContextTask?.cancel()
        screenContextTask = nil
        activeScreenContext = .empty
        speculativeTask?.cancel()
        speculativeTask = nil
        speculativeCoveredSample = 0
        speculativeChunks = []
        deepgramStreamActive = false
        cancelStreamForwarder()
        activeTranscriptionSamples = []
        let pendingStream = deepgramStream
        deepgramStream = nil
        Task { await pendingStream?.cancel() }
        livePreviewCoordinator.stop()
        panel.state.previewText = ""
        panel.state.commandModeText = nil
        panel.state.isLockedHandsFree = false
        panel.state.isWhisperMode = false
        panel.state.isMuted = false
        panel.state.isMicSilent = false
        panel.state.isClamshellMuffled = false
        panel.state.isRawMode = false
        panel.state.isSpeechActive = false
        panel.state.onToggleMute = nil
        panel.state.onAccept = nil
        panel.state.onSelectLanguage = nil
        if keepPanel, panel.state.phase == .fallback {
            panel.state.onCancel = { [weak self] in self?.cancel() }
        } else {
            panel.state.onCancel = nil
            panel.state.onCopyFallback = nil
        }
        panel.state.onRetryPasteFallback = nil
        rawModeSession = false
        isHandsFreeLocked = false
        commandModeSelectedText = nil
        if cancelTranscription { transcriptionTask?.cancel() }
        startTask = nil
        transcriptionTask = nil
        phase = .idle
        target = nil
        field = nil
        if !keepPanel {
            panel.state.fallbackText = nil
            panel.state.fallbackSubtitle = nil
            panel.close()
        }
        audioDucker.end(mode: effectiveOtherAudioMode)
    }

    private func switchLanguageMidSession(to language: String?) {
        settings.dictationLanguage = language
        panel.state.activeLanguageCode = DictationLanguage.isoCode(for: language)?.uppercased()
        if phase == .listening, settings.dictationLivePreviewEnabled {
            livePreviewCoordinator.stop()
            livePreviewCoordinator.start(locale: DictationLanguage.previewLocale(for: language))
        }
    }

    func scheduleAutoLearnCheck(
        pastedText: String,
        baselineText: String,
        target: InjectionTarget?,
        baselineElement: AXUIElement? = nil
    ) {
        autoLearnTask?.cancel()
        autoLearnTask = postPasteLearningTask(
            pastedText: pastedText,
            baselineText: baselineText,
            target: target,
            baselineElement: baselineElement,
            settings: settings,
            isSecureInput: environment.isSecureInput
        )
    }
}
