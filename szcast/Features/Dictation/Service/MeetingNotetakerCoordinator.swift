import AVFoundation
import AppKit
import Foundation
import OSLog
import UniformTypeIdentifiers
import os

@MainActor
@Observable
final class MeetingNotetakerCoordinator {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "MeetingNotetaker")

    enum Phase: Equatable {
        case idle
        case recording(startedAt: Date)
        case processing(progress: String)
        case completed(MeetingNote)
        case failed(String)
    }

    private final class LiveSampleBuffer: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: ([Float](), [Float]()))

        func appendMic(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            lock.withLock { state in state.0.append(contentsOf: samples) }
        }

        func appendSystem(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            lock.withLock { state in state.1.append(contentsOf: samples) }
        }

        func drain() -> (mic: [Float], system: [Float]) {
            lock.withLock { state in
                let drained = (state.0, state.1)
                state.0.removeAll(keepingCapacity: true)
                state.1.removeAll(keepingCapacity: true)
                return drained
            }
        }

        func clear() {
            lock.withLock { state in
                state.0.removeAll(keepingCapacity: false)
                state.1.removeAll(keepingCapacity: false)
            }
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var isStartingRecording = false
    private(set) var notes: [MeetingNote] = []
    private(set) var isMuted = false
    private(set) var activeTitle: String = "Meeting"
    private(set) var recordingElapsed: TimeInterval = 0
    var liveUserNotes: String = ""
    private(set) var liveSegments: [TranscriptSegment] = []
    private(set) var liveCatchUpText: String = ""
    private(set) var liveCatchUpProvider: String = ""
    private(set) var isCatchingUp = false
    private(set) var lastAIError: String?
    private(set) var lastAIProviderLabel: String?

    let templateStore = MeetingTemplateStore()
    let callDetector = CallDetectionMonitor()
    var onRecordingSaved: ((UUID) -> Void)?

    private let capture = DictationCapture()
    private let systemAudioCapture = SystemAudioTapCapture()
    private let liveBuffer = LiveSampleBuffer()
    private let models: DictationModelStore
    private let groqAudio = GroqAudioService()
    private let deepgramAudio = DeepgramAudioService()
    private let settings: AppSettings
    private let aiSettings: AISettingsStore
    private let chatGPTSubscription: ChatGPTSubscriptionManager
    private let installedAI: InstalledAIManager
    private let store: TranscriptStore
    private let dictionaryStore: DictationDictionaryStore
    private let showMessage: (String, DialogTone) -> Void

    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var sessionToken = UUID()
    @ObservationIgnored private var liveLoopTask: Task<Void, Never>?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var hadActiveCallDuringSession = false
    @ObservationIgnored private var liveCursorSeconds: TimeInterval = 0

    init(
        settings: AppSettings,
        aiSettings: AISettingsStore,
        chatGPTSubscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager,
        models: DictationModelStore,
        store: TranscriptStore? = nil,
        dictionaryStore: DictationDictionaryStore? = nil,
        showMessage: @escaping (String, DialogTone) -> Void
    ) {
        self.settings = settings
        self.aiSettings = aiSettings
        self.chatGPTSubscription = chatGPTSubscription
        self.installedAI = installedAI
        self.models = models
        self.store = store ?? TranscriptStore()
        self.dictionaryStore = dictionaryStore ?? DictationDictionaryStore()
        self.showMessage = showMessage
        self.capture.onAutoStopSilence = { [weak self] in self?.stopRecording() }
        wireCallDetector()
        loadNotes()
    }

    var isRecording: Bool {
        if isStartingRecording { return true }
        if case .recording = phase { return true }
        return false
    }

    var hasAnyAIProvider: Bool {
        NotetakerAIService.hasAnyProvider(
            settings: settings,
            aiSettings: aiSettings,
            subscription: chatGPTSubscription,
            installedAI: installedAI
        )
    }

    var availableAIProviderLabels: [String] {
        NotetakerAIService.availableProviderLabels(
            settings: settings,
            aiSettings: aiSettings,
            subscription: chatGPTSubscription,
            installedAI: installedAI
        )
    }

    var liveTranscriptText: String {
        liveSegments.map { seg in
            seg.speaker.isEmpty ? seg.text : "\(seg.speaker): \(seg.text)"
        }.joined(separator: "\n")
    }

    func syncCallDetection() {
        if settings.notetakerEnabled && settings.notetakerDetectCalls {
            callDetector.startMonitoring()
        } else {
            callDetector.stopMonitoring()
        }
    }

    func toggleMute() {
        isMuted.toggle()
        capture.setMuted(isMuted)
    }

    func startRecording(title: String? = nil, startMuted: Bool? = nil) {
        guard settings.notetakerEnabled else {
            showMessage(String(localized: "Enable Notetaker in Settings first"), .neutral)
            return
        }
        guard !isRecording else { return }
        let mutedStart = startMuted ?? settings.dictationMeetingStartMuted
        let detectedName = callDetector.activeCall?.appName
        activeTitle = (title?.isEmpty == false ? title : nil) ?? detectedName ?? "Meeting"
        isMuted = mutedStart
        liveUserNotes = ""
        liveSegments = []
        liveCatchUpText = ""
        liveCatchUpProvider = ""
        liveCursorSeconds = 0
        lastAIError = nil
        hadActiveCallDuringSession = callDetector.activeCall != nil
        liveBuffer.clear()

        let bufferRef = liveBuffer
        capture.onSamples = { samples in bufferRef.appendMic(samples) }
        systemAudioCapture.onSamples = { samples in bufferRef.appendSystem(samples) }

        let token = UUID()
        sessionToken = token
        isStartingRecording = true
        recordingElapsed = 0

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.sessionToken == token {
                    self.isStartingRecording = false
                    self.startTask = nil
                }
            }
            do {
                if settings.dictationMeetingCapturesSystemAudio {
                    do {
                        try await systemAudioCapture.start()
                    } catch {
                        Self.logger.warning("System audio tap unavailable: \(error.localizedDescription)")
                    }
                }
                guard !Task.isCancelled, self.sessionToken == token else {
                    _ = systemAudioCapture.stop()
                    return
                }
                try await capture.start(
                    microphoneID: settings.dictationMicrophone,
                    whisperMode: false,
                    allowLongCapture: true,
                    startMuted: mutedStart,
                    autoStopSilenceSeconds: settings.dictationAutoStopSilenceSeconds
                )
                guard !Task.isCancelled, self.sessionToken == token else {
                    _ = await capture.stop()
                    _ = systemAudioCapture.stop()
                    return
                }
                let started = Date()
                recordingElapsed = 0
                isStartingRecording = false
                phase = .recording(startedAt: started)
                startLiveLoops(startedAt: started)
                showMessage(
                    mutedStart
                        ? String(localized: "Notetaker started (mic muted)")
                        : String(localized: "Notetaker started"),
                    .neutral
                )
            } catch {
                guard self.sessionToken == token else { return }
                capture.onSamples = nil
                systemAudioCapture.onSamples = nil
                _ = await capture.stop()
                _ = systemAudioCapture.stop()
                phase = .failed(error.localizedDescription)
                showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func stopRecording() {
        if isStartingRecording {
            let pendingStart = startTask
            startTask = nil
            isStartingRecording = false
            sessionToken = UUID()
            pendingStart?.cancel()
            capture.onSamples = nil
            systemAudioCapture.onSamples = nil
            phase = .idle
            Task { @MainActor [weak self] in
                await pendingStart?.value
                guard let self else { return }
                _ = await self.capture.stop()
                _ = self.systemAudioCapture.stop()
                self.liveBuffer.clear()
                self.isMuted = false
                self.recordingElapsed = 0
            }
            return
        }
        guard case .recording(let startedAt) = phase else { return }
        let inFlightLiveLoop = liveLoopTask
        stopLiveLoops()
        capture.onSamples = nil
        systemAudioCapture.onSamples = nil
        let duration = Date().timeIntervalSince(startedAt)
        let capturedUserNotes = liveUserNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .processing(progress: String(localized: "Processing meeting audio…"))

        Task { @MainActor [weak self] in
            guard let self else { return }
            let micSamples = await capture.stop()
            let systemSamples = systemAudioCapture.stop()
            await inFlightLiveLoop?.value
            liveBuffer.clear()
            isMuted = false

            guard !micSamples.isEmpty || !systemSamples.isEmpty else {
                phase = .failed(String(localized: "No audio captured during meeting"))
                showMessage(String(localized: "No audio captured"), .danger)
                return
            }

            await processDualTrackMeeting(
                micSamples: micSamples,
                systemSamples: systemSamples,
                duration: max(duration, Double(max(micSamples.count, systemSamples.count)) / 16_000.0),
                titlePrefix: activeTitle,
                userNotes: capturedUserNotes
            )
        }
    }

    func cancelRecording() {
        guard isRecording else { return }
        let pendingStart = startTask
        startTask = nil
        isStartingRecording = false
        sessionToken = UUID()
        pendingStart?.cancel()
        let inFlightLiveLoop = liveLoopTask
        stopLiveLoops()
        capture.onSamples = nil
        systemAudioCapture.onSamples = nil
        phase = .idle
        Task { @MainActor [weak self] in
            await pendingStart?.value
            guard let self else { return }
            _ = await self.capture.stop()
            _ = self.systemAudioCapture.stop()
            await inFlightLiveLoop?.value
            self.liveBuffer.clear()
            self.isMuted = false
            self.recordingElapsed = 0
            self.showMessage(String(localized: "Meeting recording cancelled"), .neutral)
        }
    }

    func catchMeUp() {
        guard isRecording || !liveTranscriptText.isEmpty else { return }
        guard hasAnyAIProvider else {
            lastAIError = NotetakerAIService.Failure.noProvidersAvailable.localizedDescription
            showMessage(String(localized: "No AI providers available"), .neutral)
            return
        }
        isCatchingUp = true
        lastAIError = nil
        let transcript = liveTranscriptText.isEmpty
            ? String(localized: "(Recording in progress; awaiting first speech chunk)")
            : liveTranscriptText
        let notesSnapshot = liveUserNotes
        let titleSnapshot = activeTitle

        Task {
            defer { isCatchingUp = false }
            do {
                let res = try await NotetakerAIService.catchMeUp(
                    liveTranscript: transcript,
                    userNotes: notesSnapshot,
                    title: titleSnapshot,
                    settings: settings,
                    aiSettings: aiSettings,
                    subscription: chatGPTSubscription,
                    installedAI: installedAI
                )
                liveCatchUpText = res.summary
                liveCatchUpProvider = res.providerLabel
            } catch {
                lastAIError = error.localizedDescription
            }
        }
    }

    func processAudioFile(url: URL) {
        phase = .processing(progress: String(localized: "Decoding audio file…"))
        Task {
            do {
                let samples = try await DictationFileTranscriber.extractSamples(from: url)
                let duration = Double(samples.count) / 16_000.0
                await processMeetingAudio(
                    samples: samples,
                    duration: duration,
                    titlePrefix: url.deletingPathExtension().lastPathComponent,
                    sourceURL: url.path,
                    userNotes: ""
                )
            } catch {
                phase = .failed(error.localizedDescription)
                showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func updateUserNotes(_ text: String, for record: TranscriptRecord) {
        var updated = record
        updated.userNotes = text
        updated.updatedAt = Date()
        store.upsert(updated)
        loadNotes()
    }

    func toggleActionItem(at index: Int, in record: TranscriptRecord) {
        guard index >= 0, index < record.actionItems.count else { return }
        var updated = record
        if updated.completedActionIndices.contains(index) {
            updated.completedActionIndices.remove(index)
        } else {
            updated.completedActionIndices.insert(index)
        }
        updated.updatedAt = Date()
        store.upsert(updated)
        loadNotes()
    }

    func importTranscript(from url: URL) async {
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            let name = url.deletingPathExtension().lastPathComponent
            let parsedSegments = Self.parseImportedSegments(content)
            let plainText = parsedSegments.isEmpty
                ? content
                : parsedSegments.map {
                    $0.speaker.isEmpty ? $0.text : "\($0.speaker): \($0.text)"
                }.joined(separator: "\n")
            let wordCount = plainText.split(whereSeparator: \.isWhitespace).count
            let estimatedDuration = Double(max(60, wordCount / 2))
            await generateMemoAndNote(
                from: plainText,
                segments: parsedSegments,
                samples: [],
                duration: estimatedDuration,
                titlePrefix: "Imported: \(name)",
                sourceURL: url.path,
                userNotes: ""
            )
        } catch {
            phase = .failed(error.localizedDescription)
            showMessage(String(localized: "Could not read transcript file: \(error.localizedDescription)"), .danger)
        }
    }

    func promptImportTranscript() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Meeting Transcript (Text, Markdown, SRT)")
        var types: [UTType] = [.plainText]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        if let srt = UTType(filenameExtension: "srt") { types.append(srt) }
        if let vtt = UTType(filenameExtension: "vtt") { types.append(vtt) }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor in
                for url in panel.urls {
                    await self?.importTranscript(from: url)
                }
            }
        }
    }

    func addNote(_ note: MeetingNote) {
        store.upsert(TranscriptRecord(from: note))
        loadNotes()
    }

    func removeNote(id: UUID) {
        store.delete(id: id)
        loadNotes()
    }

    // MARK: - Live streaming loops

    private func startLiveLoops(startedAt: Date) {
        stopLiveLoops()
        let maxDuration = settings.notetakerMaxDuration.seconds

        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording else { break }
                let elapsed = Date().timeIntervalSince(startedAt)
                self.recordingElapsed = elapsed
                if let cap = maxDuration, elapsed >= cap {
                    self.showMessage(
                        String(localized: "Reached maximum recording length; saving note"),
                        .neutral
                    )
                    self.stopRecording()
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }

        liveLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(7))
                guard let self, self.isRecording else { break }
                await self.transcribeLiveSlice()
            }
        }
    }

    private func stopLiveLoops() {
        timerTask?.cancel()
        timerTask = nil
        liveLoopTask?.cancel()
        liveLoopTask = nil
    }

    private func transcribeLiveSlice() async {
        let drained = liveBuffer.drain()
        let chunkDuration = Double(max(drained.mic.count, drained.system.count)) / 16_000.0
        guard chunkDuration >= 0.4 else { return }

        let sliceStart = liveCursorSeconds
        liveCursorSeconds += chunkDuration

        let hasMic = hasSpeechEnergy(drained.mic)
        let hasSystem = hasSpeechEnergy(drained.system)
        guard hasMic || hasSystem else { return }

        var newSegments = [TranscriptSegment]()
        if hasMic, !Task.isCancelled, let micText = try? await transcribeQuickChunk(drained.mic), !micText.isEmpty {
            newSegments.append(
                TranscriptSegment(
                    speaker: "Me",
                    text: normalizeTranscript(micText),
                    start: sliceStart,
                    end: sliceStart + chunkDuration
                )
            )
        }
        if hasSystem, !Task.isCancelled, let sysText = try? await transcribeQuickChunk(drained.system), !sysText.isEmpty {
            newSegments.append(
                TranscriptSegment(
                    speaker: "Others",
                    text: normalizeTranscript(sysText),
                    start: sliceStart,
                    end: sliceStart + chunkDuration
                )
            )
        }
        if !Task.isCancelled, !newSegments.isEmpty {
            liveSegments.append(contentsOf: newSegments)
        }
    }

    private func hasSpeechEnergy(_ samples: [Float]) -> Bool {
        guard samples.count > 800 else { return false }
        return samples.contains { abs($0) > 0.008 }
    }

    private func transcribeQuickChunk(_ samples: [Float]) async throws -> String {
        let timed = try await transcribeSamples(samples, diarizeSpeakers: nil)
        return timed.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Post-meeting dual-track pipeline

    private func processDualTrackMeeting(
        micSamples: [Float],
        systemSamples: [Float],
        duration: TimeInterval,
        titlePrefix: String,
        userNotes: String
    ) async {
        phase = .processing(progress: String(localized: "Transcribing meeting audio…"))

        let hasMicSignal = micSamples.contains { abs($0) > 0.002 }
        let hasSystemSignal = systemSamples.contains { abs($0) > 0.002 }

        if !hasSystemSignal {
            await processMeetingAudio(
                samples: micSamples,
                duration: duration,
                titlePrefix: titlePrefix,
                userNotes: userNotes
            )
            return
        }

        do {
            var micTimed = TimedTranscript(text: "")
            var systemTimed = TimedTranscript(text: "")

            if hasMicSignal {
                micTimed = try await transcribeSamples(micSamples, diarizeSpeakers: nil)
                micTimed.segments = normalizeSegments(micTimed.segments).map { seg in
                    var next = seg
                    next.speaker = "Me"
                    return next
                }
            }
            systemTimed = try await transcribeSamples(
                systemSamples, diarizeSpeakers: settings.dictationSpeakerCount
            )
            systemTimed.segments = normalizeSegments(systemTimed.segments).map { seg in
                var next = seg
                if next.speaker.isEmpty || next.speaker == "Unattributed" {
                    next.speaker = "Others"
                } else {
                    next.speaker = next.speaker.replacingOccurrences(of: "Speaker", with: "Others")
                }
                return next
            }

            let mergedSegments = TranscriptSegmentBuilder.mergeTracks(
                mic: micTimed.segments, system: systemTimed.segments)
            let mixed = mixTracks(micSamples, systemSamples)
            let transcriptText = mergedSegments.map {
                "\($0.speaker): \($0.text)"
            }.joined(separator: "\n")

            await generateMemoAndNote(
                from: transcriptText,
                segments: mergedSegments,
                samples: mixed,
                duration: duration,
                titlePrefix: titlePrefix,
                sourceURL: nil,
                userNotes: userNotes
            )
        } catch {
            phase = .failed(error.localizedDescription)
            showMessage(error.localizedDescription, .danger)
        }
    }

    private func processMeetingAudio(
        samples: [Float],
        duration: TimeInterval,
        titlePrefix: String,
        sourceURL: String? = nil,
        userNotes: String = ""
    ) async {
        phase = .processing(progress: String(localized: "Transcribing meeting speech…"))
        do {
            let timed = try await transcribeSamples(samples, diarizeSpeakers: settings.dictationSpeakerCount)
            guard !timed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                phase = .failed(String(localized: "No speech detected in recording"))
                showMessage(String(localized: "No speech detected"), .neutral)
                return
            }
            let normalizedText = normalizeTranscript(timed.text)
            let normalizedSegments = normalizeSegments(timed.segments)
            await generateMemoAndNote(
                from: normalizedText,
                segments: normalizedSegments,
                samples: samples,
                duration: duration,
                titlePrefix: titlePrefix,
                sourceURL: sourceURL,
                userNotes: userNotes
            )
        } catch {
            phase = .failed(error.localizedDescription)
            showMessage(error.localizedDescription, .danger)
        }
    }

    private func normalizeTranscript(_ text: String) -> String {
        var cleaned = DictationTextFormatter.collapseRepetitions(text)
        cleaned = dictionaryStore.applyDictionaryAndPacks(cleaned)
        cleaned = dictionaryStore.applySnippets(cleaned)
        return cleaned
    }

    private func normalizeSegments(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments.map { seg in
            var next = seg
            next.text = normalizeTranscript(seg.text)
            return next
        }
    }

    private var effectiveGroqAPIKey: String {
        let direct = settings.groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        return aiSettings.firstEnabledBYOKGroqKey() ?? ""
    }

    private func transcribeSamples(_ samples: [Float], diarizeSpeakers: Int?) async throws -> TimedTranscript {
        let groqKey = effectiveGroqAPIKey
        if settings.dictationTranscriptionProvider == .cloud,
            DictationCloudSpeechService.hasAPIKey(
                for: settings.dictationCloudSpeechProvider,
                groqAPIKey: groqKey,
                deepgramAPIKey: settings.deepgramAPIKey
            )
        {
            let result = try await DictationCloudSpeechService.transcribe(
                provider: settings.dictationCloudSpeechProvider,
                samples: samples,
                groqAudio: groqAudio,
                deepgramAudio: deepgramAudio,
                groqAPIKey: groqKey,
                deepgramAPIKey: settings.deepgramAPIKey,
                groqModel: settings.dictationGroqTranscriptionModel,
                deepgramModel: settings.dictationDeepgramModel,
                language: settings.dictationLanguage,
                keyterms: settings.dictationShareVocabulary ? dictionaryStore.promptVocabularyHint() : [],
                canShareVocabulary: { @MainActor [weak self] in self?.settings.dictationShareVocabulary == true }
            )
            return TimedTranscript(text: result.text)
        }
        let model = models.isInstalled(settings.dictationModel) ? settings.dictationModel : .redux
        var timed = try await models.transcribeTimed(
            samples,
            model: model,
            language: settings.dictationLanguage,
            useVAD: settings.dictationVADEnabled,
            diarizeSpeakers: diarizeSpeakers
        )
        let hindiMode = settings.dictationHindiMode
        let bengaliMode = settings.dictationBengaliMode
        let normalizeIndic: (String) -> String = { raw in
            let withBanglish = AvroPhoneticConverter.normalizeIfNeeded(
                raw,
                bengaliMode: bengaliMode,
                isCloud: false,
                localModel: model
            )
            return HinglishPhoneticConverter.normalizeIfNeeded(
                withBanglish,
                hindiMode: hindiMode,
                isCloud: false,
                localModel: model
            )
        }
        let normalized = normalizeIndic(timed.text)
        if normalized != timed.text {
            let normalizeWord: (TranscriptWord) -> TranscriptWord = { word in
                TranscriptWord(
                    text: normalizeIndic(word.text),
                    start: word.start,
                    end: word.end,
                    confidence: word.confidence
                )
            }
            let convertedSegments = timed.segments.map { seg in
                TranscriptSegment(
                    id: seg.id,
                    speaker: seg.speaker,
                    text: normalizeIndic(seg.text),
                    start: seg.start,
                    end: seg.end,
                    words: seg.words.map(normalizeWord)
                )
            }
            timed = TimedTranscript(
                text: normalized,
                words: timed.words.map(normalizeWord),
                segments: convertedSegments
            )
        }
        return timed
    }

    private func generateMemoAndNote(
        from transcript: String,
        segments: [TranscriptSegment],
        samples: [Float],
        duration: TimeInterval,
        titlePrefix: String,
        sourceURL: String?,
        userNotes: String
    ) async {
        phase = .processing(progress: String(localized: "Generating summary & action items…"))
        let recordID = UUID()
        var wavName: String?
        if !samples.isEmpty {
            let filename = "\(recordID.uuidString).wav"
            let url = store.audioDirectory.appending(path: filename)
            DictationHistoryStore.writeWAV(samples: samples, to: url)
            if FileManager.default.fileExists(atPath: url.path) { wavName = filename }
        }

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let fallbackTitle = "\(titlePrefix) — \(formatter.string(from: Date()))"
        let template = templateStore.template(id: settings.notetakerDefaultTemplateID)

        var draftRecord = TranscriptRecord(
            id: recordID,
            kind: .meeting,
            title: fallbackTitle,
            createdAt: Date(),
            duration: duration,
            text: transcript,
            rawText: transcript,
            userNotes: userNotes,
            templateID: template.id,
            segments: segments,
            sourceURL: sourceURL,
            audioFilename: wavName,
            modelID: settings.dictationModel.rawValue
        )

        lastAIError = nil
        do {
            let extracted = try await NotetakerAIService.generateStructuredNotes(
                from: draftRecord,
                template: template,
                autonomy: settings.notetakerAutonomy,
                settings: settings,
                aiSettings: aiSettings,
                subscription: chatGPTSubscription,
                installedAI: installedAI
            )
            if !extracted.title.isEmpty { draftRecord.title = extracted.title }
            draftRecord.summary = extracted.summary
            draftRecord.actionItems = extracted.actionItems
            draftRecord.decisions = extracted.decisions
            draftRecord.openQuestions = extracted.openQuestions
            lastAIProviderLabel = extracted.providerLabel
        } catch {
            lastAIError = error.localizedDescription
        }

        store.upsert(draftRecord)
        loadNotes()
        onRecordingSaved?(draftRecord.id)
        let note = draftRecord.toMeetingNote()
        phase = .completed(note)
        Paster.copyPlainText(note.markdownMemo)
        if lastAIError != nil {
            showMessage(String(localized: "Transcript saved (configure AI provider for summary)"), .neutral)
        } else {
            showMessage(String(localized: "Meeting note & action items copied to clipboard"), .success)
        }
    }

    private func wireCallDetector() {
        callDetector.onCallDetected = { [weak self] call in
            guard let self else { return }
            if self.isRecording {
                self.hadActiveCallDuringSession = true
                return
            }
            if self.settings.notetakerAutoStartOnCall, self.settings.notetakerEnabled {
                self.startRecording(title: call.appName)
            }
        }
        callDetector.onCallEnded = { [weak self] in
            guard let self else { return }
            if self.isRecording, self.hadActiveCallDuringSession, self.settings.notetakerStopWhenCallEnds {
                self.stopRecording()
            }
        }
    }

    private func mixTracks(_ a: [Float], _ b: [Float]) -> [Float] {
        let len = max(a.count, b.count)
        guard len > 0 else { return [] }
        var mixed = [Float](repeating: 0, count: len)
        for i in 0..<len {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            mixed[i] = max(-1.0, min(1.0, (av + bv) * 0.7))
        }
        return mixed
    }

    private func loadNotes() {
        notes = store.all(kind: .meeting, limit: 500).map { $0.toMeetingNote() }
    }

    /// Parses Otter/Granola/VTT/SRT or "Speaker: text" lines into timed or labeled segments.
    private static func parseImportedSegments(_ content: String) -> [TranscriptSegment] {
        let lines = content.components(separatedBy: .newlines)
        var segments = [TranscriptSegment]()
        var runningTime: TimeInterval = 0
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line == "WEBVTT" || Int(line) != nil || line.contains("-->") {
                continue
            }
            if let colonRange = line.range(of: ": "),
                line.distance(from: line.startIndex, to: colonRange.lowerBound) <= 32
            {
                let speaker = String(line[..<colonRange.lowerBound])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "*[] "))
                let body = String(line[colonRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !body.isEmpty {
                    let est = max(2.0, Double(body.split(separator: " ").count) / 2.5)
                    segments.append(
                        TranscriptSegment(speaker: speaker, text: body, start: runningTime, end: runningTime + est)
                    )
                    runningTime += est
                    continue
                }
            }
            let est = max(2.0, Double(line.split(separator: " ").count) / 2.5)
            segments.append(
                TranscriptSegment(speaker: "", text: line, start: runningTime, end: runningTime + est)
            )
            runningTime += est
        }
        return segments
    }
}
