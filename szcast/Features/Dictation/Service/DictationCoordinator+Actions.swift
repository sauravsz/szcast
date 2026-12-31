import AppKit
import AVFoundation
import OSLog

extension DictationCoordinator {
    func pasteLastDictation() {
        guard let last = lastDictation, !last.isEmpty else {
            showMessage(String(localized: "No recent dictation to paste"), .neutral)
            return
        }
        let activeTarget = environment.target()
        injector.deliver(
            InjectedText(last), target: activeTarget, expectedKeyword: nil,
            keywordLength: 0, automaticGeneration: nil,
            isValid: { true },
            onDelivered: {},
            onFailed: { [weak self] in
                Paster.copyPlainText(last)
                self?.showMessage(String(localized: "Pasting failed; copied last dictation to clipboard"), .neutral)
            }
        )
    }

    func pasteHistoryItem(_ text: String) {
        lastDictation = text
        pasteLastDictation()
    }

    func retranscribeHistoryItem(_ item: DictationHistoryItem, using targetModel: DictationModel? = nil) {
        guard let url = historyStore.audioURL(for: item) else {
            showMessage(String(localized: "No audio file saved for this history item"), .danger)
            return
        }
        let chosenModel = targetModel ?? resolvedLocalModelAndLanguage().model
        guard models.isInstalled(chosenModel) else {
            showMessage(String(localized: "Download \(chosenModel.title) in Model Library first"), .danger)
            return
        }
        let whisperMode = settings.dictationWhisperMode
        let language = resolvedLocalModelAndLanguage().language
        showMessage(String(localized: "Re-transcribing with \(chosenModel.variantTitle)…"), .neutral)

        historyTranscriptionTask?.cancel()
        historyTranscriptionTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.historyTranscriptionTask = nil } }
            let audio = await Self.conditionedHistoryAudio(from: url, whisperMode: whisperMode)
            guard let self, !Task.isCancelled else { return }
            guard let conditioned = audio else {
                showMessage(String(localized: "Could not read saved audio clip"), .danger)
                return
            }
            do {
                let timed = try await models.transcribeTimed(
                    conditioned,
                    model: chosenModel,
                    language: language,
                    useVAD: settings.dictationVADEnabled
                )
                try Task.checkCancellation()
                let cleanRawText = DictationInsertionContext.stripControlCharacters(timed.text)
                let processed = processHistoryTranscript(cleanRawText, bundleID: item.appBundleID, settings: settings)
                guard !processed.isEmpty else {
                    self.showMessage(String(localized: "No speech detected in audio clip"), .neutral)
                    return
                }
                self.historyStore.updateTranscription(
                    id: item.id,
                    text: processed,
                    rawText: cleanRawText,
                    modelID: chosenModel.rawValue,
                    words: timed.words,
                    segments: timed.segments
                )
                Paster.copyPlainText(processed)
                self.showMessage(String(localized: "Updated & copied via \(chosenModel.variantTitle)"), .success)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func installedFallbackLocalModel() -> DictationModel? {
        if models.isInstalled(settings.dictationModel) { return settings.dictationModel }
        return DictationModel.allCases.first { models.isInstalled($0) }
    }

    func executeVoiceMetaCommand(
        _ command: DictationTextFormatter.VoiceMetaCommand,
        frontApp: NSRunningApplication?,
        ownEditor: (any InjectableTextView)?
    ) -> Bool {
        if let ownEditor {
            lastExecutedVoiceCommand = command
            switch command {
            case .undoLast:
                ownEditor.undoManager?.undo()
            case .selectAll:
                ownEditor.selectAll(nil)
            case .copyThat:
                if let last = lastDictation, !last.isEmpty {
                    Paster.copyPlainText(last)
                }
            case .newTab:
                break
            }
            return true
        }
        guard Permissions.isAccessibilityTrusted() else { return false }
        lastExecutedVoiceCommand = command
        let pid = frontApp?.processIdentifier
        switch command {
        case .undoLast: Paster.postCommandCharacter("z", fallback: 0x06, toPid: pid)
        case .selectAll: Paster.postCommandCharacter("a", fallback: 0x00, toPid: pid)
        case .copyThat: Paster.postCommandC(toPid: pid)
        case .newTab: Paster.postCommandCharacter("t", fallback: 0x11, toPid: pid)
        }
        return true
    }

    static func voiceCommandStatusTitle(_ command: DictationTextFormatter.VoiceMetaCommand) -> String {
        switch command {
        case .undoLast: return String(localized: "Executed: Undo")
        case .selectAll: return String(localized: "Executed: Select All")
        case .copyThat: return String(localized: "Executed: Copy")
        case .newTab: return String(localized: "Executed: New Tab")
        }
    }

    func revealInsightsSection() {
        insightsRevealToken &+= 1
    }

    func refreshVoiceProfileIfEligible(force: Bool = false) {
        guard environment.allowsModelDiscovery else { return }
        let s1 = currentS1Settings
        let polisher = s1Polisher
        let hasSelectedGGUF = DictationLlamaServerManager.resolveGGUFModel(for: settings.dictationLocalTextModel) != nil
        let allowGGUF = hasSelectedGGUF && (force || DictationLlamaServerManager.shared.isRunning)
        let ggufGen: DictationVoiceNarrator.NarrativeGenerator?
        if allowGGUF {
            ggufGen = { @Sendable system, user in
                await polisher.generateCompletion(
                    systemPrompt: system,
                    userMessage: user,
                    idleRelease: s1.idleRelease
                )
            }
        } else {
            ggufGen = nil
        }

        voiceProfileStore.refreshIfEligible(
            transcriptStore: historyStore.store,
            correctionHitCounts: dictionaryStore.correctionHitCounts,
            learnedRepoEntries: wordRepository.entries,
            force: force,
            localGGUFGenerator: ggufGen,
            appleIntelligenceGenerator: appleIntelligenceNarrativeGenerator
        )
    }

    func copyLastDictation() {
        guard let last = lastDictation, !last.isEmpty else {
            showMessage(String(localized: "No recent dictation to copy"), .neutral)
            return
        }
        Paster.copyPlainText(last)
        showMessage(String(localized: "Copied last dictation to clipboard"), .success)
    }

    enum SelectedDictionaryWordRejection: Error, Equatable {
        case empty
        case multiline
        case tooLong
        case secretValue

        var message: String {
            switch self {
            case .empty:
                return String(localized: "Select a word to add to Dictionary")
            case .multiline:
                return String(localized: "Select a single line to add to Dictionary")
            case .tooLong:
                return String(localized: "Selected text is too long to add to Dictionary")
            case .secretValue:
                return String(localized: "Selected text looks like a secret and was not added")
            }
        }
    }

    static func validateSelectedWord(_ raw: String?) -> Result<String, SelectedDictionaryWordRejection> {
        guard let raw else { return .failure(.empty) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        if trimmed.contains(where: \.isNewline)
            || trimmed.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" })
        {
            return .failure(.multiline)
        }
        let cleaned = DictationInsertionContext
            .stripControlCharacters(trimmed, preserveNewlinesAndTabs: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return .failure(.empty) }
        let tokens = cleaned.split(whereSeparator: \.isWhitespace)
        if cleaned.count > 80 || tokens.count > 6 {
            return .failure(.tooLong)
        }
        if DictationVocabularyExtractor.looksLikeSecretValue(cleaned)
            || tokens.contains(where: { DictationVocabularyExtractor.looksLikeSecretValue(String($0)) })
        {
            return .failure(.secretValue)
        }
        return .success(cleaned)
    }

    func addSelectedWordToDictionary() {
        guard settings.dictationEnabled, !isAddingSelectedWord else { return }
        let activeTarget = environment.target()
        let app = activeTarget?.ownEditor != nil ? nil : (activeTarget?.externalApp ?? environment.foreground())
        let effectiveTarget = activeTarget ?? app.map(InjectionTarget.external)
        if environment.isSecureInput()
            || DictationVocabularyExtractor.isSensitiveApp(
                bundleID: app?.bundleIdentifier,
                appName: app?.localizedName
            )
            || isFocusedFieldSecure(in: effectiveTarget)
        {
            showMessage(String(localized: "Cannot add text from a protected field or app"), .neutral)
            return
        }

        if let axSelection = DictationInsertionContext.readSelectedText(in: effectiveTarget) {
            commitSelectedDictionaryWord(axSelection)
            return
        }

        guard let app else {
            showMessage(SelectedDictionaryWordRejection.empty.message, .neutral)
            return
        }
        isAddingSelectedWord = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isAddingSelectedWord = false }
            let copied: String?
            if let peek = self.environment.peekSelection {
                copied = await peek(app)
            } else {
                copied = await self.injector.peekSelectionWithoutActivating(from: app)
            }
            guard self.settings.dictationEnabled else { return }
            if self.environment.isSecureInput()
                || DictationVocabularyExtractor.isSensitiveApp(
                    bundleID: app.bundleIdentifier,
                    appName: app.localizedName
                )
                || self.isFocusedFieldSecure(in: .external(app))
            {
                self.showMessage(String(localized: "Cannot add text from a protected field or app"), .neutral)
                return
            }
            self.commitSelectedDictionaryWord(copied)
        }
    }

    private func commitSelectedDictionaryWord(_ raw: String?) {
        switch Self.validateSelectedWord(raw) {
        case .success(let word):
            dictionaryStore.addWord(canonical: word)
            showMessage(String(localized: "Added \"\(word)\" to Dictionary"), .success)
        case .failure(let reason):
            showMessage(reason.message, .neutral)
        }
    }

    func transcribeFile(url: URL? = nil) {
        if let url {
            fileTranscriptionTask?.cancel()
            let requestID = UUID()
            fileTranscriptionToken = requestID
            fileTranscriptionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.fileTranscriptionToken == requestID {
                        self.fileTranscriptionToken = nil
                        self.fileTranscriptionTask = nil
                    }
                }
                await self.runFileTranscription(from: url, requestID: requestID)
            }
        } else {
            Self.chooseTranscriptionFile { [weak self] selected in self?.transcribeFile(url: selected) }
        }
    }

    func executeFileTranscription(from url: URL) async {
        fileTranscriptionTask?.cancel()
        fileTranscriptionTask = nil
        let requestID = UUID()
        fileTranscriptionToken = requestID
        defer {
            if fileTranscriptionToken == requestID {
                fileTranscriptionToken = nil
            }
        }
        await runFileTranscription(from: url, requestID: requestID)
    }

    private func runFileTranscription(from url: URL, requestID: UUID) async {
        guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
        showMessage(String(localized: "Transcribing \(url.lastPathComponent)…"), .neutral)
        do {
            let samples = try await Self.readTranscriptionSamples(from: url)
            guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
            guard !samples.isEmpty else {
                showMessage(String(localized: "No audio data found in \(url.lastPathComponent)"), .danger)
                return
            }

            let resolved = resolvedLocalModelAndLanguage()
            let language = resolved.language
            var timed = TimedTranscript(text: "")
            var usedModelID = settings.dictationModel.rawValue
            if settings.dictationTranscriptionProvider == .cloud {
                let fileCanShare: @Sendable () async -> Bool = { @MainActor [weak self] in
                    guard let self,
                          !Task.isCancelled,
                          self.fileTranscriptionToken == requestID,
                          self.settings.dictationEnabled
                    else { return false }
                    return self.settings.dictationShareVocabulary
                }
                let hints = settings.dictationShareVocabulary ? dictionaryStore.promptVocabularyHint() : []
                let result = try await DictationCloudSpeechService.transcribe(
                    provider: settings.dictationCloudSpeechProvider,
                    samples: samples,
                    groqAudio: groqAudio,
                    deepgramAudio: deepgramAudio,
                    groqAPIKey: effectiveGroqAPIKey,
                    deepgramAPIKey: settings.deepgramAPIKey,
                    groqModel: settings.dictationGroqTranscriptionModel,
                    deepgramModel: settings.dictationDeepgramModel,
                    language: language,
                    keyterms: hints,
                    groqPrompt: buildGroqPrompt(extraTerms: hints),
                    canShareVocabulary: fileCanShare
                )
                timed = TimedTranscript(text: result.text)
                usedModelID = result.modelID
            } else {
                let model = resolved.model
                if !models.isInstalled(model) {
                    guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
                    showMessage(String(localized: "Download the dictation model in Model Library first"), .danger)
                    return
                }
                usedModelID = model.rawValue
                timed = try await models.transcribeTimed(
                    samples,
                    model: model,
                    language: language,
                    useVAD: settings.dictationVADEnabled,
                    diarizeSpeakers: settings.dictationSpeakerCount
                )
            }
            guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
            let transcript = DictationInsertionContext.stripControlCharacters(timed.text)
            var processed = prepareFileTranscript(transcript, settings: settings)

            if settings.dictationS1Enabled {
                let s1 = DictationS1Settings(
                    enabled: true,
                    tone: settings.dictationS1Tone,
                    structure: settings.dictationS1Structure,
                    context: settings.dictationS1Context,
                    idleRelease: settings.dictationS1IdleRelease,
                    alwaysPolish: settings.dictationAlwaysPolish
                )
                let ollamaConfig = effectiveOllamaConfig
                let groqKey = effectiveGroqAPIKey
                let polishProvider = DictationPolishProvider.resolved(
                    preferred: settings.dictationPolishProvider,
                    groqAPIKey: groqKey,
                    hasOllamaModel: !ollamaConfig.model.isEmpty
                )
                let processedSnapshot = processed
                let filePolishCanShare: @Sendable () async -> Bool = { @MainActor [weak self] in
                    guard let self,
                          !Task.isCancelled,
                          self.fileTranscriptionToken == requestID,
                          self.settings.dictationEnabled
                    else { return false }
                    return self.settings.dictationShareVocabulary
                }
                let filePolishVocab: TranscriptAIService.VocabularyConsentProvider = { @MainActor [weak self] stepProvider in
                    guard let self,
                          !Task.isCancelled,
                          self.fileTranscriptionToken == requestID,
                          self.settings.dictationEnabled,
                          stepProvider.permitsVocabulary(sharing: self.settings.dictationShareVocabulary)
                    else { return [] }
                    return self.dictionaryStore.promptVocabularyHint(for: processedSnapshot)
                }
                let guardedFileAICleanup = guardedAICleanupHandler(
                    token: nil,
                    fileToken: requestID,
                    base: aiTextCompletion
                )
                processed = await TranscriptAIService.polishLongTranscript(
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
                    aiCleanup: guardedFileAICleanup,
                    canShareVocabulary: filePolishCanShare,
                    vocabularyProvider: filePolishVocab,
                    ollamaTransport: environment.ollamaTransport
                )
                guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
                if settings.dictationDeterministicBacktracks,
                   DictationTextFormatter.hasExplicitBacktrackCue(processed) {
                    processed = DictationTextFormatter.resolveBacktracks(processed)
                }
                processed = dictionaryStore.applyDictionaryAndPacks(processed)
                processed = dictionaryStore.applySnippets(processed)
            }

            let text = DictationInsertionContext.stripControlCharacters(
                DictationTextFormatter.format(
                    processed, context: nil,
                    adaptCapitalization: settings.dictationAdaptsCapitalization
                )
            )

            guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
            guard !text.isEmpty else {
                showMessage(String(localized: "No speech recognized in file"), .neutral)
                return
            }

            guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
            lastDictation = text
            saveFileTranscript(
                at: url, text: text, transcript: transcript, samples: samples, timed: timed, usedModelID: usedModelID
            )
            Paster.copyPlainText(text)
            showMessage(String(localized: "\(url.lastPathComponent) transcribed & copied to clipboard"), .success)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, fileTranscriptionToken == requestID else { return }
            showMessage(error.localizedDescription, .danger)
        }
    }

    func activateLocalModel(_ model: DictationModel) {
        guard models.isInstalled(model) else { return }
        settings.dictationTranscriptionProvider = .local
        settings.dictationModel = model
        models.prewarm(model)
    }

    func resolvedLocalModelAndLanguage() -> (model: DictationModel, language: String?) {
        (settings.dictationModel, settings.dictationLanguage)
    }

    func buildGroqPrompt(extraTerms terms: [String]) -> String? {
        guard settings.dictationShareVocabulary, !terms.isEmpty else { return nil }
        return "Vocabulary: " + terms.joined(separator: ", ")
    }
}
