import Foundation

@MainActor
@Observable
final class MediaIngestService {
    struct BatchJob: Identifiable, Equatable, Sendable {
        enum Status: Equatable, Sendable {
            case queued
            case preparing
            case transcribing
            case completed(UUID)
            case failed(String)
        }

        let id: UUID
        let title: String
        let kind: TranscriptRecordKind
        let sourceURL: URL
        var status: Status
    }

    private(set) var jobs: [BatchJob] = []
    private(set) var isProcessingBatch = false
    private(set) var activeStatusText = ""
    @ObservationIgnored var byokGroqAPIKey: (@MainActor () -> String?)?

    private func resolvedGroqAPIKey(settings: AppSettings) -> String {
        let direct = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        return byokGroqAPIKey?() ?? ""
    }

    nonisolated static func searchPodcasts(query: String) async throws -> [PodcastEpisodeResult] {
        try await MediaFetchService.searchPodcasts(query: query)
    }

    func enqueueFiles(
        _ urls: [URL],
        models: DictationModelStore,
        store: TranscriptStore,
        settings: AppSettings,
        dictionaryStore: DictationDictionaryStore
    ) {
        let files = MediaFetchService.collectMediaFiles(from: urls)
        guard !files.isEmpty else { return }
        for file in files {
            jobs.append(BatchJob(
                id: UUID(),
                title: file.deletingPathExtension().lastPathComponent,
                kind: .fileImport,
                sourceURL: file,
                status: .queued
            ))
        }
        runQueueIfNeeded(
            models: models, store: store, settings: settings, dictionaryStore: dictionaryStore)
    }

    func enqueueURL(
        _ url: URL,
        title: String? = nil,
        kind: TranscriptRecordKind = .urlImport,
        models: DictationModelStore,
        store: TranscriptStore,
        settings: AppSettings,
        dictionaryStore: DictationDictionaryStore
    ) {
        jobs.append(BatchJob(
            id: UUID(),
            title: title ?? (url.host ?? url.lastPathComponent),
            kind: kind,
            sourceURL: url,
            status: .queued
        ))
        runQueueIfNeeded(
            models: models, store: store, settings: settings, dictionaryStore: dictionaryStore)
    }

    func clearFinishedJobs() {
        jobs.removeAll { job in
            switch job.status {
            case .completed, .failed: true
            case .queued, .preparing, .transcribing: false
            }
        }
    }

    private func runQueueIfNeeded(
        models: DictationModelStore,
        store: TranscriptStore,
        settings: AppSettings,
        dictionaryStore: DictationDictionaryStore
    ) {
        guard !isProcessingBatch else { return }
        isProcessingBatch = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isProcessingBatch = false
                self.activeStatusText = ""
            }
            let s1Polisher = DictationS1Polisher()
            let groqPolish = GroqPolishService()

            @MainActor
            func setJobStatus(_ status: BatchJob.Status, for jobID: UUID) {
                if let idx = self.jobs.firstIndex(where: { $0.id == jobID }) {
                    self.jobs[idx].status = status
                }
            }

            while let nextIndex = self.jobs.firstIndex(where: { $0.status == .queued }) {
                let job = self.jobs[nextIndex]
                let jobID = job.id
                setJobStatus(.preparing, for: jobID)
                self.activeStatusText = String(localized: "Fetching \(job.title)…")
                do {
                    let fetched: (samples: [Float], title: String, kind: TranscriptRecordKind, sourceURL: String)
                    if job.kind == .podcastImport && !job.sourceURL.pathExtension.isEmpty
                        && !(job.sourceURL.host ?? "").contains("podcasts.apple.com")
                    {
                        let samples = try await MediaFetchService.downloadAndDecodeDirectAudio(job.sourceURL)
                        fetched = (samples, job.title, .podcastImport, job.sourceURL.absoluteString)
                    } else {
                        fetched = try await MediaFetchService.fetchAudioSamples(from: job.sourceURL)
                    }

                    guard !fetched.samples.isEmpty else {
                        setJobStatus(.failed(String(localized: "No audio track found")), for: jobID)
                        continue
                    }

                    setJobStatus(.transcribing, for: jobID)
                    self.activeStatusText = String(localized: "Transcribing \(fetched.title)…")

                    let groqAPIKey = resolvedGroqAPIKey(settings: settings)
                    let timed: TimedTranscript
                    let usedModel: String
                    if settings.dictationTranscriptionProvider == .cloud,
                       DictationCloudSpeechService.hasAPIKey(
                           for: settings.dictationCloudSpeechProvider,
                           groqAPIKey: groqAPIKey,
                           deepgramAPIKey: settings.deepgramAPIKey
                       ) {
                        let result = try await DictationCloudSpeechService.transcribe(
                            provider: settings.dictationCloudSpeechProvider,
                            samples: fetched.samples,
                            groqAudio: GroqAudioService(),
                            deepgramAudio: DeepgramAudioService(),
                            groqAPIKey: groqAPIKey,
                            deepgramAPIKey: settings.deepgramAPIKey,
                            groqModel: settings.dictationGroqTranscriptionModel,
                            deepgramModel: settings.dictationDeepgramModel,
                            language: settings.dictationLanguage,
                            keyterms: settings.dictationShareVocabulary ? dictionaryStore.promptVocabularyHint() : [],
                            canShareVocabulary: { @MainActor in settings.dictationShareVocabulary }
                        )
                        timed = TimedTranscript(text: result.text)
                        usedModel = result.modelID
                    } else {
                        let model = models.isInstalled(settings.dictationModel) ? settings.dictationModel : .redux
                        guard models.isInstalled(model) else {
                            setJobStatus(.failed(String(localized: "Download dictation model first")), for: jobID)
                            continue
                        }
                        usedModel = model.rawValue
                        timed = try await models.transcribeTimed(
                            fetched.samples,
                            model: model,
                            language: settings.dictationLanguage,
                            useVAD: settings.dictationVADEnabled,
                            diarizeSpeakers: settings.dictationSpeakerCount
                        )
                    }

                    var text = DictationTextFormatter.collapseRepetitions(timed.text)
                    text = dictionaryStore.applyDictionaryAndPacks(text)
                    text = dictionaryStore.applySnippets(text)

                    if settings.dictationS1Enabled {
                        let s1 = DictationS1Settings(
                            enabled: true,
                            tone: settings.dictationS1Tone,
                            structure: settings.dictationS1Structure,
                            context: settings.dictationS1Context,
                            idleRelease: settings.dictationS1IdleRelease,
                            bengaliMode: settings.dictationBengaliMode,
                            hindiMode: settings.dictationHindiMode
                        )
                        let provider = DictationPolishProvider.resolved(
                            preferred: settings.dictationPolishProvider,
                            groqAPIKey: groqAPIKey,
                            hasOllamaModel: !settings.dictationOllamaPolishModel
                                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                        text = await TranscriptAIService.polishLongTranscript(
                            text,
                            provider: provider,
                            s1Settings: s1,
                            groqAPIKey: groqAPIKey,
                            groqModel: settings.dictationGroqPolishModel,
                            ollamaModel: settings.dictationOllamaPolishModel,
                            polisher: s1Polisher,
                            groq: groqPolish
                        )
                    }

                    let isCloud = settings.dictationTranscriptionProvider == .cloud
                        && DictationCloudSpeechService.hasAPIKey(
                            for: settings.dictationCloudSpeechProvider,
                            groqAPIKey: groqAPIKey,
                            deepgramAPIKey: settings.deepgramAPIKey
                        )
                    text = AvroPhoneticConverter.normalizeIfNeeded(
                        text,
                        bengaliMode: settings.dictationBengaliMode,
                        isCloud: isCloud,
                        localModel: settings.dictationModel
                    )
                    text = HinglishPhoneticConverter.normalizeIfNeeded(
                        text,
                        hindiMode: settings.dictationHindiMode,
                        isCloud: isCloud,
                        localModel: settings.dictationModel
                    )

                    let recID = UUID()
                    let wavName = "\(recID.uuidString).wav"
                    let wavURL = store.audioDirectory.appending(path: wavName)
                    DictationHistoryStore.writeWAV(samples: fetched.samples, to: wavURL)

                    let record = TranscriptRecord(
                        id: recID,
                        kind: job.kind == .podcastImport ? .podcastImport : fetched.kind,
                        title: fetched.title,
                        createdAt: Date(),
                        duration: Double(fetched.samples.count) / Double(DictationWire.sampleRate),
                        text: text,
                        rawText: timed.text,
                        segments: timed.segments,
                        sourceURL: fetched.sourceURL,
                        audioFilename: FileManager.default.fileExists(atPath: wavURL.path) ? wavName : nil,
                        modelID: usedModel
                    )
                    store.upsert(record)
                    setJobStatus(.completed(recID), for: jobID)
                } catch {
                    setJobStatus(.failed(error.localizedDescription), for: jobID)
                }
            }
        }
    }
}
