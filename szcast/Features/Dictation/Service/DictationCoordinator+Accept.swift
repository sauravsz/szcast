import AppKit
import OSLog
import Synchronization

extension DictationCoordinator {
    func accept() {
        guard phase == .listening else { return }
        phase = .transcribing
        panel.state.phase = .transcribing
        panel.updatePreviewText("")
        panel.resizeForCurrentState()
        livePreviewCoordinator.stop()
        field?.isTranscribing = true
        if settings.dictationPlaysSounds {
            audioDucker.restoreImmediately()
            cues.play(.stop)
        } else {
            audioDucker.end(mode: effectiveOtherAudioMode)
        }

        let current = token
        let releaseGraceMs = releaseGraceStartedAt.map { Self.milliseconds(since: $0) } ?? 0
        releaseGraceStartedAt = nil
        let resolved = resolvedLocalModelAndLanguage()
        let model = resolved.model
        let language = resolved.language
        let acceptStart = CFAbsoluteTimeGetCurrent()
        let whisperMode = settings.dictationWhisperMode
        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            let budgetMs = settings.dictationScreenOCREnabled ? 500 : 300
            let deadline = contextClockNow().advanced(by: .milliseconds(budgetMs))
            let wallDeadline = ContinuousClock.now.advanced(
                by: environment.contextEnvironment?.maxLookupWait ?? .milliseconds(budgetMs)
            )
            let stopCaptureStart = ContinuousClock.now
            let rawSamples = await capture.stop()
            let stopCaptureMs = Self.milliseconds(since: stopCaptureStart)
            // Preserve samples if cancel() fired while capture.stop() was suspended (D-P1-04).
            if awaitingCancelledStopToken == current {
                rescuedCancelledStopSamples = (current, rawSamples)
            }
            guard token == current, !Task.isCancelled else { return }
            let specWaitStart = ContinuousClock.now
            await speculativeTask?.value
            let specWaitMs = Self.milliseconds(since: specWaitStart)
            guard token == current, !Task.isCancelled else { return }
            speculativeTask = nil
            activeTranscriptionSamples = rawSamples
            let destination = field == nil ? settings.dictationDestination : .paste
            if rawSamples.count < 1_600 {
                let wasPushToTalk = settings.dictationMode == .pushToTalk
                reset(cancelTranscription: false)
                showMessage(
                    wasPushToTalk
                        ? String(localized: "Hold a little longer to dictate")
                        : String(localized: "No speech was recorded"),
                    wasPushToTalk ? .neutral : .danger
                )
                return
            }

            let frontApp = target?.externalApp ?? environment.foreground()
            // Let context capture overlap audio conditioning and recognition.
            let hasContiguousCoverage = Self.hasContinuousCoverage(
                speculativeChunks, through: speculativeCoveredSample, sampleCount: rawSamples.count
            )
            let coveredOffset = (hasContiguousCoverage
                && settings.dictationTranscriptionProvider == .local
                && !rawModeSession
                && commandModeSelectedText == nil) ? speculativeCoveredSample : 0
            let tailSlice = coveredOffset > 0 ? Array(rawSamples[coveredOffset...]) : rawSamples
            let hasSubstantialTail = tailSlice.count >= 1_600

            let prepStart = CFAbsoluteTimeGetCurrent()
            let conditionedTail: [Float] = hasSubstantialTail
                ? await Task.detached(priority: .userInitiated) {
                    DictationAudioChunks.conditionForTranscription(tailSlice, whisperMode: whisperMode)
                }.value
                : []
            guard token == current else { return }
            let prepMs = (CFAbsoluteTimeGetCurrent() - prepStart) * 1000
            if coveredOffset == 0 && conditionedTail.count < 1_600 {
                if rawSamples.count >= 40_000 {
                    historyStore.addAsync(
                        text: String(localized: "[Audio Saved — Re-transcribe from History]"),
                        rawText: "",
                        duration: Double(rawSamples.count) / Double(DictationWire.sampleRate),
                        appName: frontApp?.localizedName,
                        appBundleID: frontApp?.bundleIdentifier,
                        samples: rawSamples,
                        modelID: model.rawValue
                    )
                    activeTranscriptionSamples = []
                    reset(cancelTranscription: false)
                    showMessage(String(localized: "Audio saved in Dictation History"), .neutral)
                    return
                }
                activeTranscriptionSamples = []
                reset(cancelTranscription: false)
                if settings.dictationMode != .pushToTalk {
                    showMessage(String(localized: "No speech detected"), .neutral)
                }
                return
            }

            do {
                let asrStart = CFAbsoluteTimeGetCurrent()
                var timed = TimedTranscript(text: "")
                if coveredOffset > 0 {
                    let chunks = speculativeChunks
                    let tail: TimedTranscript?
                    if hasSubstantialTail {
                        tail = try await models.transcribeTimed(
                            conditionedTail, model: model, language: language, useVAD: settings.dictationVADEnabled
                        )
                        guard token == current, !Task.isCancelled else { return }
                    } else {
                        tail = nil
                    }
                    timed = Self.assembleTranscript(chunks: chunks, tail: tail, coveredOffset: coveredOffset)
                } else if settings.dictationTranscriptionProvider == .cloud {
                    var streamText: String?
                    if settings.dictationCloudSpeechProvider == .deepgram, deepgramStreamActive, let stream = deepgramStream {
                        deepgramStreamActive = false
                        // Drain chunks emitted before capture.stop() returned in FIFO order.
                        if let forwarder = takeStreamForwarder(matching: stream) {
                            forwarder.continuation.finish()
                            await forwarder.consumer.value
                        }
                        guard token == current, !Task.isCancelled else {
                            await stream.cancel()
                            return
                        }
                        streamText = await stream.finish(expectedSamples: rawSamples.count)
                        guard token == current, !Task.isCancelled else { return }
                        if deepgramStream === stream {
                            deepgramStream = nil
                        }
                    }
                    if let streamText, !streamText.isEmpty {
                        timed = TimedTranscript(text: streamText)
                    } else {
                        do {
                            if settings.dictationShareVocabulary {
                                _ = await resolvedScreenContextForCurrentSession(
                                    until: deadline, wallDeadline: wallDeadline)
                                guard token == current, !Task.isCancelled else { return }
                                _ = consumeReadyProjectEvidence(
                                    usedOCR: activeScreenContext.usedOCR, deadline: deadline)
                            }
                            let restCanShare: @Sendable () async -> Bool = { @MainActor [weak self] in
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
                            let hints = settings.dictationShareVocabulary ? mergedVocabularyHints() : []
                            let result = try await DictationCloudSpeechService.transcribe(
                                provider: settings.dictationCloudSpeechProvider,
                                samples: conditionedTail,
                                groqAudio: groqAudio,
                                deepgramAudio: deepgramAudio,
                                groqAPIKey: effectiveGroqAPIKey,
                                deepgramAPIKey: settings.deepgramAPIKey,
                                groqModel: settings.dictationGroqTranscriptionModel,
                                deepgramModel: settings.dictationDeepgramModel,
                                language: language,
                                keyterms: hints,
                                groqPrompt: buildGroqPrompt(extraTerms: hints),
                                canShareVocabulary: restCanShare
                            )
                            timed = TimedTranscript(text: result.text)
                        } catch {
                            guard token == current, !Task.isCancelled else { throw CancellationError() }
                            if error is CancellationError { throw error }
                            guard let fallbackModel = installedFallbackLocalModel() else { throw error }
                            Self.logger.warning(
                                "Cloud STT failed (\(error.localizedDescription)); using \(fallbackModel.rawValue)"
                            )
                            timed = try await models.transcribeTimed(
                                conditionedTail,
                                model: fallbackModel,
                                language: language,
                                useVAD: settings.dictationVADEnabled
                            )
                        }
                    }
                } else {
                    timed = try await models.transcribeTimed(
                        conditionedTail,
                        model: model,
                        language: language,
                        useVAD: settings.dictationVADEnabled
                    )
                }
                let wallAsrMs = (CFAbsoluteTimeGetCurrent() - asrStart) * 1000
                guard token == current, !Task.isCancelled else { return }
                let formatStart = CFAbsoluteTimeGetCurrent()
                var polishMetrics = DictationS1Polisher.PolishMetrics()
                let transcript = DictationInsertionContext.stripControlCharacters(timed.text)
                let ctxWaitStart = ContinuousClock.now
                let resolvedScreenContext = await resolvedScreenContextForCurrentSession(
                    until: deadline, wallDeadline: wallDeadline)
                guard token == current, !Task.isCancelled else { return }
                await refineContextEvidenceIfEligible(
                    transcript: transcript,
                    screenContext: resolvedScreenContext,
                    deadline: deadline,
                    wallDeadline: wallDeadline
                )
                let ctxWaitMs = Self.milliseconds(since: ctxWaitStart)
                guard token == current, !Task.isCancelled else { return }
                let screenSafeForIngest = settings.dictationEnabled && !rawModeSession
                    && !environment.isSecureInput() && !isFocusedFieldSecure(in: target)
                    && settings.dictationScreenContextEnabled
                    && (!resolvedScreenContext.usedOCR || settings.dictationScreenOCREnabled)
                    && !DictationVocabularyExtractor.isSensitiveApp(
                        bundleID: resolvedScreenContext.bundleID ?? frontApp?.bundleIdentifier,
                        appName: resolvedScreenContext.appName ?? frontApp?.localizedName
                    )
                if settings.dictationMacWordRepoEnabled, screenSafeForIngest, !resolvedScreenContext.terms.isEmpty {
                    wordRepository.ingestScreenContext(resolvedScreenContext)
                }

                var processed = transcript
                processed = DictationTextFormatter.stripHallucinations(processed)
                let usePolish = settings.dictationS1Enabled && !settings.dictationInstantInsertion
                let willRunAIPolish = !rawModeSession && (
                    self.commandModeSelectedText != nil
                        || (settings.dictationVoiceCommandsEnabled && DictationTextFormatter.extractAskAIQuery(processed) != nil)
                        || (settings.dictationAutoApplyTransform
                            && transformStore.transform(with: settings.dictationActiveTransformID) != nil)
                        || usePolish
                )
                // Rules-first pipeline: resolve self-repairs, repetitions, and fillers BEFORE LLM gating (D-P1-05).
                if settings.dictationDeterministicBacktracks {
                    processed = DictationTextFormatter.resolveBacktracks(processed)
                }
                processed = DictationTextFormatter.collapseRepetitions(processed)
                if settings.dictationConvertSpokenEmoji {
                    processed = DictationTextFormatter.convertSpokenEmoji(processed)
                }
                if settings.dictationSpokenPunctuation {
                    processed = DictationTextFormatter.convertSpokenPunctuation(processed)
                }
                if settings.dictationRemoveFillerWords {
                    processed = DictationTextFormatter.removeFillerWords(processed)
                }
                // Consent to spelling hints does not include expanded snippets.
                let deferExpansion = willRunAIPolish && !settings.dictationPolishProvider.permitsVocabulary(sharing: false)
                if !deferExpansion {
                    processed = dictionaryStore.applyDictionaryAndPacks(processed)
                    processed = dictionaryStore.applySnippets(processed)
                }

                let bundleID = frontApp?.bundleIdentifier
                let effectiveApp: NSRunningApplication? = target?.ownEditor == nil ? frontApp : nil
                let effectiveBundleID = target?.ownEditor == nil ? bundleID : nil
                let windowMeta = (windowTitle: resolvedScreenContext.windowTitle, documentURL: resolvedScreenContext.documentURL)
                let appCategory = AppStyleRouter.category(
                    for: effectiveBundleID,
                    windowTitle: windowMeta.windowTitle,
                    documentURL: windowMeta.documentURL
                )

                let metaCandidate = (willRunAIPolish && DictationTextFormatter.hasExplicitBacktrackCue(processed))
                    ? DictationTextFormatter.resolveBacktracks(processed)
                    : processed
                if settings.dictationVoiceCommandsEnabled,
                   !rawModeSession,
                   self.commandModeSelectedText == nil,
                   let metaCommand = DictationTextFormatter.extractVoiceMetaCommand(metaCandidate) {
                    let executed = executeVoiceMetaCommand(
                        metaCommand,
                        frontApp: effectiveApp,
                        ownEditor: target?.ownEditor
                    )
                    reset(cancelTranscription: false)
                    if executed {
                        panel.showSuccessAndClose()
                        showMessage(Self.voiceCommandStatusTitle(metaCommand), .success)
                    } else {
                        showMessage(String(localized: "Accessibility permission needed for voice commands"), .neutral)
                    }
                    return
                }

                if settings.dictationCodeAndMarkdownSyntax,
                   !rawModeSession,
                   self.commandModeSelectedText == nil {
                    processed = DictationTextFormatter.formatSyntaxCommands(
                        processed,
                        isCodeContext: appCategory == .code,
                        isNotesContext: appCategory == .notes
                    )
                }

                if settings.dictationLivePreviewEnabled {
                    livePreviewCoordinator.prewarm(
                        locale: DictationLanguage.previewLocale(for: settings.dictationLanguage))
                }

                var s1 = DictationS1Settings(
                    enabled: true,
                    tone: settings.dictationS1Tone,
                    structure: settings.dictationS1Structure,
                    context: settings.dictationS1Context,
                    idleRelease: settings.dictationS1IdleRelease,
                    alwaysPolish: settings.dictationAlwaysPolish
                )
                if settings.dictationAutoAppRouting {
                    s1 = AppStyleRouter.resolvedS1Settings(
                        base: s1,
                        bundleID: effectiveBundleID,
                        windowTitle: windowMeta.windowTitle,
                        documentURL: windowMeta.documentURL
                    )
                    s1 = patternStore.adaptedS1Settings(
                        base: s1,
                        bundleID: effectiveBundleID,
                        transcript: processed
                    )
                }

                let ollamaConfig = effectiveOllamaConfig
                let groqKey = effectiveGroqAPIKey
                let polishProvider = DictationPolishProvider.resolved(
                    preferred: settings.dictationPolishProvider,
                    groqAPIKey: groqKey,
                    hasOllamaModel: !ollamaConfig.model.isEmpty
                )

                var expandedAfterPolish = false
                if settings.dictationCommandModeEnabled,
                   !rawModeSession,
                   let selectedText = self.commandModeSelectedText,
                   !selectedText.isEmpty {
                    // Command Mode: Rewrites highlighted text using voice instruction
                    if let rewritten = await TranscriptAIService.runTransform(
                        text: selectedText,
                        instruction: processed,
                        provider: polishProvider,
                        s1Settings: s1,
                        groqAPIKey: groqKey,
                        groqModel: settings.dictationGroqPolishModel,
                        ollamaModel: ollamaConfig.model,
                        ollamaBaseURL: ollamaConfig.baseURL,
                        polisher: s1Polisher,
                        groq: groqPolish,
                        aiCleanup: aiTextCompletion
                    ) {
                        processed = rewritten
                    } else {
                        guard token == current, !Task.isCancelled else { return }
                        processed = await s1Polisher.transform(text: selectedText, instruction: processed, settings: s1)
                    }
                } else if settings.dictationVoiceCommandsEnabled,
                          !rawModeSession,
                          let askQuery = DictationTextFormatter.extractAskAIQuery(processed) {
                    if let answer = await TranscriptAIService.runTransform(
                        text: askQuery,
                        instruction: "Answer the user's question concisely and directly in plain text "
                            + "with no markdown fences or chatter.",
                        provider: polishProvider,
                        s1Settings: s1,
                        groqAPIKey: groqKey,
                        groqModel: settings.dictationGroqPolishModel,
                        ollamaModel: ollamaConfig.model,
                        ollamaBaseURL: ollamaConfig.baseURL,
                        polisher: s1Polisher,
                        groq: groqPolish,
                        aiCleanup: aiTextCompletion
                    ), !answer.isEmpty {
                        processed = answer
                    }
                } else if !rawModeSession, settings.dictationAutoApplyTransform,
                          let transform = transformStore.transform(with: settings.dictationActiveTransformID) {
                    // Custom Transform applied to dictation
                    if let transformed = await TranscriptAIService.runTransform(
                        text: processed,
                        instruction: transform.systemPrompt,
                        provider: polishProvider,
                        s1Settings: s1,
                        groqAPIKey: groqKey,
                        groqModel: settings.dictationGroqPolishModel,
                        ollamaModel: ollamaConfig.model,
                        ollamaBaseURL: ollamaConfig.baseURL,
                        polisher: s1Polisher,
                        groq: groqPolish,
                        aiCleanup: aiTextCompletion
                    ) {
                        processed = transformed
                    } else {
                        guard token == current, !Task.isCancelled else { return }
                        processed = await s1Polisher.transform(text: processed, instruction: transform.systemPrompt, settings: s1)
                    }
                } else if usePolish, !rawModeSession {
                    let processedSnapshot = processed
                    let polishCanShare: @Sendable () async -> Bool = { @MainActor [weak self] in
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
                    let polishVocab: TranscriptAIService.VocabularyConsentProvider = { @MainActor [weak self] stepProvider in
                        guard let self,
                              self.token == current,
                              !Task.isCancelled,
                              self.settings.dictationEnabled,
                              !self.rawModeSession,
                              !self.environment.isSecureInput(),
                              !self.isFocusedFieldSecure(in: self.target),
                              stepProvider.permitsVocabulary(sharing: self.settings.dictationShareVocabulary)
                        else { return [] }
                        return self.mergedVocabularyHints(for: processedSnapshot)
                    }
                    let guardedAICleanup = guardedAICleanupHandler(
                        token: current,
                        base: aiTextCompletion
                    )
                    let polishResult = await TranscriptAIService.polishLongTranscriptWithMetrics(
                        processed,
                        provider: polishProvider,
                        s1Settings: s1,
                        vocabularyTerms: [],
                        groqAPIKey: groqKey,
                        groqModel: settings.dictationGroqPolishModel,
                        ollamaModel: ollamaConfig.model,
                        ollamaBaseURL: ollamaConfig.baseURL,
                        polisher: s1Polisher,
                        groq: groqPolish,
                        aiCleanup: guardedAICleanup,
                        canShareVocabulary: polishCanShare,
                        vocabularyProvider: polishVocab,
                        ollamaTransport: environment.ollamaTransport
                    )
                    processed = polishResult.text
                    polishMetrics = polishResult.metrics
                    guard token == current, !Task.isCancelled else { return }
                    // Resolve any leftover explicit restart cues if AI Polish skipped or couldn't run.
                    if settings.dictationDeterministicBacktracks,
                       DictationTextFormatter.hasExplicitBacktrackCue(processed) {
                        processed = DictationTextFormatter.resolveBacktracks(processed)
                    }
                    // Reapply user vocabulary after normalization.
                    processed = dictionaryStore.applyDictionaryAndPacks(processed)
                    processed = dictionaryStore.applySnippets(processed)
                    expandedAfterPolish = true
                    if settings.dictationCodeAndMarkdownSyntax {
                        processed = DictationTextFormatter.formatSyntaxCommands(
                            processed,
                            isCodeContext: appCategory == .code,
                            isNotesContext: appCategory == .notes
                        )
                    }
                    if settings.dictationSpokenPunctuation {
                        processed = DictationTextFormatter.normalizePostPolishSymbols(processed)
                    }
                }

                guard token == current, !Task.isCancelled else { return }
                if deferExpansion, !expandedAfterPolish {
                    processed = dictionaryStore.applyDictionaryAndPacks(processed)
                    processed = dictionaryStore.applySnippets(processed)
                }
                processed = DictationInsertionContext.stripControlCharacters(processed)
                let contextBundleID = resolvedScreenContext.bundleID ?? frontApp?.bundleIdentifier
                let sensitiveContext = DictationVocabularyExtractor.isSensitiveApp(
                    bundleID: contextBundleID, appName: frontApp?.localizedName)
                let useScreen = !rawModeSession && !sensitiveContext && settings.dictationScreenContextEnabled
                    && (!resolvedScreenContext.usedOCR || settings.dictationScreenOCREnabled)
                let useRepository = !rawModeSession && !sensitiveContext && settings.dictationMacWordRepoEnabled
                    && !settings.dictationInstantInsertion
                let rankingStart = ContinuousClock.now
                let baseRanked = await wordRepository.rankedRecoveryCandidates(
                    for: contextBundleID, screenTerms: useScreen ? resolvedScreenContext.terms : [],
                    transcript: transcript, useRepository: useRepository)
                guard token == current, !Task.isCancelled else { return }
                let stillEligibleScreen = settings.dictationEnabled && !rawModeSession && !sensitiveContext
                    && !environment.isSecureInput() && !isFocusedFieldSecure(in: target)
                    && settings.dictationScreenContextEnabled
                    && (!resolvedScreenContext.usedOCR || settings.dictationScreenOCREnabled)
                let stillEligibleRepo = settings.dictationEnabled && !rawModeSession && !sensitiveContext
                    && !environment.isSecureInput() && !isFocusedFieldSecure(in: target)
                    && settings.dictationMacWordRepoEnabled && !settings.dictationInstantInsertion
                let ranked: [(canonical: String, aliases: [String])]
                if stillEligibleScreen == useScreen, stillEligibleRepo == useRepository {
                    ranked = contextRankedCandidates(
                        baseline: baseRanked,
                        transcript: transcript,
                        bundleID: contextBundleID,
                        useRepository: stillEligibleRepo,
                        usedOCR: resolvedScreenContext.usedOCR
                    )
                } else if stillEligibleScreen || stillEligibleRepo {
                    let recomputed = await wordRepository.rankedRecoveryCandidates(
                        for: contextBundleID,
                        screenTerms: stillEligibleScreen ? resolvedScreenContext.terms : [],
                        transcript: transcript,
                        useRepository: stillEligibleRepo
                    )
                    guard token == current, !Task.isCancelled else { return }
                    ranked = contextRankedCandidates(
                        baseline: recomputed,
                        transcript: transcript,
                        bundleID: contextBundleID,
                        useRepository: stillEligibleRepo,
                        usedOCR: resolvedScreenContext.usedOCR
                    )
                } else {
                    ranked = []
                }
                Self.logStage("ranking", since: rankingStart)
                let correctionStart = ContinuousClock.now
                if settings.dictationEnabled, !isFocusedFieldSecure(in: target) {
                    processed = dictionaryStore.applyRankedRecovery(to: processed, candidates: ranked)
                }
                Self.logStage("contextual correction", since: correctionStart)
                let finalFormatStart = ContinuousClock.now
                if !rawModeSession && appCategory != .code {
                    processed = DictationS1Settings.normalizeSentenceCapitalization(processed)
                }
                if !rawModeSession {
                    processed = DictationTextFormatter.formatSpokenEnumerations(processed)
                }

                // A mic belongs to its field: the text goes in there, never to the clipboard.
                if destination.pastes, isFocusedFieldSecure(in: target) {
                    reset(cancelTranscription: false)
                    showMessage(String(localized: "Dictation is paused inside password fields"), .neutral)
                    return
                }
                let context = destination.pastes ? insertionContext() : nil
                var text = DictationTextFormatter.format(
                    processed, context: context,
                    adaptCapitalization: settings.dictationAdaptsCapitalization)
                if settings.dictationAutoAppRouting {
                    text = AppStyleRouter.applyCategoryFormatting(
                        text,
                        bundleID: effectiveBundleID,
                        windowTitle: windowMeta.windowTitle,
                        documentURL: windowMeta.documentURL
                    )
                }
                text = patternStore.applyLearnedFormatting(
                    text,
                    bundleID: effectiveBundleID,
                    isRawMode: rawModeSession,
                    isCodeOrNotes: appCategory == .code || appCategory == .notes
                )
                let submitSplit: (text: String, shouldSubmit: Bool)
                if destination.pastes,
                   target?.ownEditor == nil,
                   settings.dictationVoiceSubmit,
                   !rawModeSession,
                   self.commandModeSelectedText == nil {
                    submitSplit = DictationTextFormatter.extractTrailingSubmitCommand(text)
                } else {
                    submitSplit = (text, false)
                }
                text = submitSplit.text
                let cursorSplit = DictationTextFormatter.extractCursorMarker(from: text)
                text = cursorSplit.text
                text = DictationInsertionContext.stripControlCharacters(text)
                let cursorOffset = cursorSplit.cursorOffsetFromEnd
                let plainTextOnly = (appCategory == .code || appCategory == .notes || rawModeSession)
                let target = self.target
                guard !text.isEmpty else {
                    if rawSamples.count >= 40_000 {
                        historyStore.addAsync(
                            text: String(localized: "[Audio Saved — Re-transcribe from History]"),
                            rawText: transcript,
                            duration: Double(rawSamples.count) / Double(DictationWire.sampleRate),
                            appName: frontApp?.localizedName,
                            appBundleID: frontApp?.bundleIdentifier,
                            samples: rawSamples,
                            words: timed.words,
                            segments: timed.segments,
                            modelID: model.rawValue
                        )
                        showMessage(String(localized: "Audio saved in Dictation History"), .neutral)
                    }
                    activeTranscriptionSamples = []
                    reset(cancelTranscription: false)
                    return
                }
                activeTranscriptionSamples = []

                Self.logStage("final formatting and field context", since: finalFormatStart)
                let bookkeepingStart = ContinuousClock.now
                lastDictation = text
                let formatMs = (CFAbsoluteTimeGetCurrent() - formatStart) * 1000
                let totalMs = (CFAbsoluteTimeGetCurrent() - acceptStart) * 1000
                let audioSeconds = Double(rawSamples.count) / Double(DictationWire.sampleRate)
                let wordCount = text.split { $0.isWhitespace || $0.isNewline }.count
                var telemetry = StageTelemetry(
                    audioSeconds: audioSeconds,
                    preprocessMs: prepMs,
                    vadMs: timed.timings?.vadMs ?? 0,
                    asrMs: timed.timings?.asrMs ?? wallAsrMs,
                    formatAndPolishMs: formatMs,
                    totalMs: totalMs,
                    wordCount: wordCount,
                    modelID: model.rawValue,
                    releaseGraceMs: releaseGraceMs,
                    stopCaptureMs: stopCaptureMs,
                    specWaitMs: specWaitMs,
                    ctxWaitMs: ctxWaitMs,
                    s1BootMs: polishMetrics.bootMs,
                    s1CacheN: polishMetrics.cacheN,
                    s1PromptN: polishMetrics.promptN,
                    s1DecodeMs: polishMetrics.decodeMs,
                    s1Tokens: polishMetrics.tokens,
                    s1Rejected: polishMetrics.rejected
                )
                lastStageTelemetry = telemetry

                let savedRecordID = historyStore.addAsync(
                    text: text, rawText: transcript, duration: audioSeconds,
                    appName: frontApp?.localizedName, appBundleID: frontApp?.bundleIdentifier,
                    samples: rawSamples,
                    words: timed.words,
                    segments: timed.segments,
                    modelID: model.rawValue)

                patternStore.ingestDictation(
                    recordID: savedRecordID,
                    text: text,
                    rawText: transcript,
                    appBundleID: effectiveBundleID,
                    appName: effectiveApp?.localizedName,
                    createdAt: Date()
                )

                // Defer synchronous word-repository sort/index rebuild until after delivery starts (D-P2-04).
                let shouldRecordWords = settings.dictationEnabled && settings.dictationMacWordRepoEnabled
                    && !sensitiveContext && !rawModeSession && !environment.isSecureInput()
                let deferredScreenAllowed = settings.dictationScreenContextEnabled
                    && (!resolvedScreenContext.usedOCR || settings.dictationScreenOCREnabled)
                let deferredScreenContext = deferredScreenAllowed ? resolvedScreenContext : nil
                let deferredSourceProvider = macVocabularySourceProvider
                defer {
                    if shouldRecordWords {
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.wordRepository.recordDictationOutcome(
                                transcript: transcript,
                                finalText: text,
                                screenContext: deferredScreenContext,
                                appBundleID: contextBundleID
                            )
                            if let deferredSourceProvider {
                                self.wordRepository.refreshIfNeeded(
                                    minimumInterval: 300,
                                    sourceProvider: deferredSourceProvider
                                )
                            }
                        }
                    }
                }

                environment.feedback(.levelChange)

                Self.logStage("before delivery bookkeeping", since: bookkeepingStart)
                let bookkeepingMs = Self.milliseconds(since: bookkeepingStart)
                telemetry.bookkeepingMs = bookkeepingMs
                lastStageTelemetry = telemetry
                let deliveryStart = ContinuousClock.now
                if destination.pastes {
                    let app = target?.externalApp ?? environment.foreground()
                    if target?.ownEditor != nil {
                        lastDeliveryWasDirectAX = false
                        panel.showSuccessAndClose()
                        injector.deliver(
                            InjectedText(text, cursorOffsetFromEnd: cursorOffset),
                            target: target,
                            expectedKeyword: nil,
                            keywordLength: 0,
                            automaticGeneration: nil,
                            isValid: { [weak self] in self?.token == current },
                            onDelivered: { [weak self] in
                                guard let self, token == current else { return }
                                Self.logStage("editor callback", since: deliveryStart)
                                finalizeTelemetry(
                                    token: current,
                                    bookkeepingMs: bookkeepingMs,
                                    pasteMs: Self.milliseconds(since: deliveryStart)
                                )
                                if field == nil, destination.copies || settings.dictationAutoCopyToClipboard {
                                    Paster.copyPlainText(text, plainTextOnly: plainTextOnly)
                                }
                                reset(cancelTranscription: false, keepPanel: true)
                            },
                            onFailed: { [weak self] in
                                guard let self, token == current else { return }
                                finalizeTelemetry(
                                    token: current,
                                    bookkeepingMs: bookkeepingMs,
                                    pasteMs: Self.milliseconds(since: deliveryStart)
                                )
                                reset(cancelTranscription: false)
                                showMessage(String(localized: "Couldn't paste dictation into this app"), .danger)
                            })
                    } else if environment.isSecureInput() {
                        lastDeliveryWasDirectAX = false
                        Paster.copyConcealedText(text)
                        finalizeTelemetry(
                            token: current,
                            bookkeepingMs: bookkeepingMs,
                            pasteMs: Self.milliseconds(since: deliveryStart)
                        )
                        presentFallbackCard(
                            text: text,
                            subtitle: String(localized: "Secure input active — copied to clipboard"),
                            isSecureInput: true,
                            plainTextOnly: plainTextOnly
                        )
                        showMessage(String(localized: "Secure input active — copied to clipboard"), .neutral)
                        return
                    } else if !Permissions.isAccessibilityTrusted() {
                        lastDeliveryWasDirectAX = false
                        Paster.copyPlainText(text, plainTextOnly: plainTextOnly)
                        finalizeTelemetry(
                            token: current,
                            bookkeepingMs: bookkeepingMs,
                            pasteMs: Self.milliseconds(since: deliveryStart)
                        )
                        presentFallbackCard(
                            text: text,
                            subtitle: String(localized: "Copied — Enable Accessibility to auto-paste"),
                            isSecureInput: false,
                            plainTextOnly: plainTextOnly,
                            retryTarget: target
                        )
                        showMessage(
                            String(localized: "Accessibility permission needed to auto-paste (Copied to clipboard)"),
                            .neutral
                        )
                        return
                    } else {
                        let isRemoteApp = RemoteDesktopPastePolicy.isAppleScreenSharing(bundleID: app?.bundleIdentifier)
                            || RemoteDesktopPastePolicy.isThirdPartyRemoteDesktopClient(bundleID: app?.bundleIdentifier)
                        var axBaseline: String?
                        let insertion: DictationInsertionContext.DirectInsertion = submitSplit.shouldSubmit || isRemoteApp
                            ? .notWritten
                            : DictationInsertionContext.tryDirectAccessibilityInsert(
                                text, cursorOffsetFromEnd: cursorOffset, into: app, autoLearnBaseline: &axBaseline)
                        switch insertion {
                        case .secure:
                            lastDeliveryWasDirectAX = false
                            finalizeTelemetry(
                                token: current,
                                bookkeepingMs: bookkeepingMs,
                                pasteMs: Self.milliseconds(since: deliveryStart)
                            )
                            reset(cancelTranscription: false)
                            showMessage(String(localized: "Dictation is paused inside password fields"), .neutral)
                        case .uncertain:
                            Self.logStage("unconfirmed insertion", since: deliveryStart)
                            lastDeliveryWasDirectAX = false
                            finalizeTelemetry(
                                token: current,
                                bookkeepingMs: bookkeepingMs,
                                pasteMs: Self.milliseconds(since: deliveryStart)
                            )
                            presentFallbackCard(
                                text: text,
                                subtitle: String(localized: "Check before pasting again"),
                                isSecureInput: environment.isSecureInput(),
                                plainTextOnly: plainTextOnly
                            )
                        case .inserted:
                            Self.logStage("direct insertion", since: deliveryStart)
                            lastDeliveryWasDirectAX = true
                            finalizeTelemetry(
                                token: current,
                                bookkeepingMs: bookkeepingMs,
                                pasteMs: Self.milliseconds(since: deliveryStart)
                            )
                            if destination.copies || settings.dictationAutoCopyToClipboard {
                                Paster.copyPlainText(text, plainTextOnly: plainTextOnly)
                            }
                            panel.showSuccessAndClose()
                            if let axBaseline {
                                let baselineElement = target?.ownEditor == nil
                                    ? DictationInsertionContext.focusedElement(in: app)
                                    : nil
                                scheduleAutoLearnCheck(
                                    pastedText: text,
                                    baselineText: axBaseline,
                                    target: target,
                                    baselineElement: baselineElement
                                )
                            }
                            reset(cancelTranscription: false, keepPanel: true)
                        case .notWritten:
                            lastDeliveryWasDirectAX = false
                            let restoreClipboard = !(destination.copies || settings.dictationAutoCopyToClipboard)
                            let shouldReadBaseline = DictationInsertionContext.supportsPostPasteRead(app?.bundleIdentifier)
                                && !DictationVocabularyExtractor.isSensitiveApp(
                                    bundleID: app?.bundleIdentifier,
                                    appName: app?.localizedName
                                )
                            let baselineFieldText = shouldReadBaseline
                                ? DictationInsertionContext.readFieldText(in: target)
                                : nil
                            let baselineElement = (baselineFieldText != nil && target?.ownEditor == nil)
                                ? DictationInsertionContext.focusedElement(in: app)
                                : nil

                            Self.logStage("paste preparation", since: deliveryStart)
                            let pasteStart = ContinuousClock.now
                            Paster.pasteDictation(
                                text,
                                previousApp: app,
                                restorePasteboard: restoreClipboard,
                                pressReturnAfter: submitSplit.shouldSubmit,
                                plainTextOnly: plainTextOnly,
                                remotePasteMode: settings.remoteDesktopPasteMode,
                                cursorOffset: cursorOffset,
                                isValid: { [weak self] in self?.token == current }
                            ) { [weak self] outcome in
                                guard let self, token == current else { return }
                                Self.logStage("paste callback", since: pasteStart)
                                finalizeTelemetry(
                                    token: current,
                                    bookkeepingMs: bookkeepingMs,
                                    pasteMs: Self.milliseconds(since: pasteStart)
                                )
                                switch outcome {
                                case .pasted:
                                    // Paster already made the persistent copy before posting the keystroke.
                                    panel.showSuccessAndClose()
                                    if let baselineFieldText {
                                        scheduleAutoLearnCheck(
                                            pastedText: text,
                                            baselineText: baselineFieldText,
                                            target: target,
                                            baselineElement: baselineElement
                                        )
                                    }
                                    reset(cancelTranscription: false, keepPanel: true)
                                case .fallback(let reason):
                                    if reason == .suppressedByNewerWrite {
                                        panel.close()
                                        reset(cancelTranscription: false, keepPanel: true)
                                    } else {
                                        let msg = Self.fallbackSubtitle(for: reason)
                                        presentFallbackCard(
                                            text: text,
                                            subtitle: msg,
                                            isSecureInput: environment.isSecureInput(),
                                            plainTextOnly: plainTextOnly
                                        )
                                        showMessage(msg, .neutral)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    lastDeliveryWasDirectAX = false
                    Paster.copyPlainText(text, plainTextOnly: plainTextOnly)
                    Self.logStage("copy only", since: deliveryStart)
                    finalizeTelemetry(
                        token: current,
                        bookkeepingMs: bookkeepingMs,
                        pasteMs: Self.milliseconds(since: deliveryStart)
                    )
                    panel.showSuccessAndClose()
                    reset(cancelTranscription: false, keepPanel: true)
                }
            } catch {
                guard token == current else { return }
                activeTranscriptionSamples = []
                if !(error is CancellationError), rawSamples.count >= 12_800 {
                    historyStore.addAsync(
                        text: "[Dictation Recovery — failed transcription]",
                        rawText: error.localizedDescription,
                        duration: Double(rawSamples.count) / Double(DictationWire.sampleRate),
                        appName: frontApp?.localizedName,
                        appBundleID: frontApp?.bundleIdentifier,
                        samples: rawSamples,
                        modelID: model.rawValue
                    )
                    reset(cancelTranscription: false)
                    showMessage(String(localized: "\(error.localizedDescription) Audio saved in Dictation History."), .danger)
                } else {
                    reset(cancelTranscription: false)
                    showMessage(error.localizedDescription, .danger)
                }
            }
        }
    }

    static func fallbackSubtitle(for reason: ClipboardFallbackReason) -> String {
        switch reason {
        case .remoteCopied:
            String(localized: "Copied — paste in remote session")
        case .screenSharingClipboardOff:
            String(localized: "Enable Shared Clipboard in Screen Sharing — copied")
        case .screenSharingClipboardUnreadable:
            String(localized: "Copied — paste inside Screen Sharing")
        case .suppressedByNewerWrite:
            String(localized: "Copied to clipboard")
        case .standard:
            String(localized: "Copied — Focus field and paste")
        }
    }

    private func presentFallbackCard(
        text: String,
        subtitle: String,
        isSecureInput: Bool,
        plainTextOnly: Bool,
        retryTarget: InjectionTarget? = nil
    ) {
        reset(cancelTranscription: false, keepPanel: true)
        let fallbackToken = token
        panel.state.onCancel = { [weak self] in self?.cancel() }
        let onCopy: () -> Void = { [weak self] in
            guard let self,
                  self.token == fallbackToken,
                  self.panel.state.phase == .fallback
            else { return }
            if isSecureInput || self.environment.isSecureInput() {
                Paster.copyConcealedText(text)
            } else {
                Paster.copyPlainText(text, plainTextOnly: plainTextOnly)
            }
        }
        let onRetry: (() -> Void)? = retryTarget.flatMap { target in
            guard let originalApp = target.externalApp else { return nil }
            return makeFallbackRetryHandler(
                text: text,
                plainTextOnly: plainTextOnly,
                fallbackToken: fallbackToken,
                retryTarget: target,
                originalApp: originalApp
            )
        }
        panel.showFallbackCard(
            text: text,
            subtitle: subtitle,
            isSecureInput: isSecureInput,
            onCopy: onCopy,
            onRetryPaste: onRetry
        )
    }

    private func makeFallbackRetryHandler(
        text: String,
        plainTextOnly: Bool,
        fallbackToken: UUID,
        retryTarget: InjectionTarget,
        originalApp: NSRunningApplication
    ) -> () -> Void {
        { [weak self] in
            guard let self,
                  self.token == fallbackToken,
                  self.panel.state.phase == .fallback,
                  !self.environment.isSecureInput(),
                  Permissions.ensureAccessibility(),
                  originalApp.isActive,
                  !originalApp.isTerminated,
                  !self.isFocusedFieldSecure(in: retryTarget)
            else { return }
            self.panel.state.onRetryPasteFallback = nil
            Paster.pasteDictation(
                text, previousApp: originalApp, restorePasteboard: true,
                pressReturnAfter: false, plainTextOnly: plainTextOnly,
                remotePasteMode: self.settings.remoteDesktopPasteMode,
                isValid: { [weak self] in self?.token == fallbackToken }
            ) { [weak self] outcome in
                guard let self, self.token == fallbackToken else { return }
                switch outcome {
                case .pasted:
                    self.token = UUID()
                    self.panel.close()
                case .fallback(let reason):
                    if reason == .suppressedByNewerWrite {
                        self.token = UUID()
                        self.panel.close()
                    } else {
                        self.panel.state.fallbackSubtitle = Self.fallbackSubtitle(for: reason)
                        guard !self.environment.isSecureInput(),
                              !self.isFocusedFieldSecure(in: retryTarget)
                        else { return }
                        self.panel.state.onRetryPasteFallback = self.makeFallbackRetryHandler(
                            text: text,
                            plainTextOnly: plainTextOnly,
                            fallbackToken: fallbackToken,
                            retryTarget: retryTarget,
                            originalApp: originalApp
                        )
                    }
                }
            }
        }
    }
}
