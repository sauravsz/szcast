import AppKit
import UniformTypeIdentifiers

extension DictationCoordinator {
    typealias SpeculativeChunk = (
        startSample: Int,
        endSample: Int,
        text: String,
        words: [TranscriptWord],
        segments: [TranscriptSegment],
        timings: DictationStageTimings?
    )

    static func hasContinuousCoverage(_ chunks: [SpeculativeChunk], through end: Int, sampleCount: Int) -> Bool {
        guard end > 0, end <= sampleCount, !chunks.isEmpty else { return false }
        var expectedStart = 0
        for chunk in chunks {
            guard chunk.startSample == expectedStart, chunk.endSample > chunk.startSample else { return false }
            expectedStart = chunk.endSample
        }
        return expectedStart == end
    }

    static func assembleTranscript(
        chunks: [SpeculativeChunk], tail: TimedTranscript?, coveredOffset: Int
    ) -> TimedTranscript {
        var combinedTexts = chunks.map(\.text).filter { !$0.isEmpty }
        var combinedWords = chunks.flatMap(\.words)
        var combinedSegments = chunks.flatMap(\.segments)
        var totalTimings: DictationStageTimings?
        for chunkTimings in chunks.compactMap(\.timings) {
            if var acc = totalTimings {
                acc.vadMs += chunkTimings.vadMs
                acc.asrMs += chunkTimings.asrMs
                acc.diarizationMs += chunkTimings.diarizationMs
                acc.totalMs += chunkTimings.totalMs
                totalTimings = acc
            } else {
                totalTimings = chunkTimings
            }
        }
        if let tail {
            let cleanTail = tail.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTail.isEmpty { combinedTexts.append(cleanTail) }
            let offset = Double(coveredOffset) / Double(DictationWire.sampleRate)
            combinedWords.append(contentsOf: tail.words.map { $0.shiftedForDictation(by: offset) })
            combinedSegments.append(contentsOf: tail.segments.map { $0.shiftedForDictation(by: offset) })
            if let tailTimings = tail.timings {
                if var acc = totalTimings {
                    acc.vadMs += tailTimings.vadMs
                    acc.asrMs += tailTimings.asrMs
                    acc.diarizationMs += tailTimings.diarizationMs
                    acc.totalMs += tailTimings.totalMs
                    totalTimings = acc
                } else {
                    totalTimings = tailTimings
                }
            }
        }
        return TimedTranscript(
            text: combinedTexts.joined(separator: " "),
            words: combinedWords,
            segments: combinedSegments,
            timings: totalTimings
        )
    }

    func diagnosticBundle(settings: AppSettings, model: DictationModel) -> String {
        let payload: [String: Any] = [
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "physicalMemoryGB": Int((ProcessInfo.processInfo.physicalMemory / 1_073_741_824)),
            "transcriptionProvider": settings.dictationTranscriptionProvider.rawValue,
            "activeModel": model.rawValue,
            "activeModelInstalled": models.isInstalled(model),
            "polishEnabled": settings.dictationS1Enabled,
            "polishProvider": settings.dictationPolishProvider.rawValue,
            "captureConfig": [
                "mode": settings.dictationMode.rawValue,
                "warmPreRoll": settings.dictationWarmPreRoll,
                "voiceProcessing": settings.dictationVoiceProcessing,
                "vadEnabled": settings.dictationVADEnabled,
                "whisperMode": settings.dictationWhisperMode,
                "pillPosition": settings.dictationPillPosition.rawValue,
                "compactPill": settings.dictationCompactPill,
                "audioRetentionDays": settings.dictationAudioRetentionDays
            ],
            "permissions": [
                "accessibilityTrusted": Permissions.isAccessibilityTrusted()
            ],
            "lastTelemetry": lastStageTelemetry.map { t in
                var fields: [String: Any] = [
                    "audioSeconds": t.audioSeconds,
                    "releaseGraceMs": t.releaseGraceMs,
                    "stopCaptureMs": t.stopCaptureMs,
                    "specWaitMs": t.specWaitMs,
                    "preprocessMs": t.preprocessMs,
                    "vadMs": t.vadMs,
                    "asrMs": t.asrMs,
                    "ctxWaitMs": t.ctxWaitMs,
                    "formatAndPolishMs": t.formatAndPolishMs,
                    "s1BootMs": t.s1BootMs,
                    "s1Rejected": t.s1Rejected,
                    "bookkeepingMs": t.bookkeepingMs,
                    "pasteMs": t.pasteMs,
                    "totalMs": t.totalMs,
                    "rtf": t.rtf,
                    "wordCount": t.wordCount,
                    "modelID": t.modelID
                ]
                fields["s1CacheN"] = t.s1CacheN ?? NSNull()
                fields["s1PromptN"] = t.s1PromptN ?? NSNull()
                fields["s1DecodeMs"] = t.s1DecodeMs ?? NSNull()
                fields["s1Tokens"] = t.s1Tokens ?? NSNull()
                return fields
            } ?? NSNull()
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return "{}" }
        return json
    }

    static func chooseTranscriptionFile(_ selected: @escaping @MainActor (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select Audio or Video File to Transcribe")
        panel.prompt = String(localized: "Transcribe")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType.audio,
            UTType.movie,
            UTType.mpeg4Movie,
            UTType.quickTimeMovie,
            UTType.mp3,
            UTType.wav,
            UTType.aiff,
            UTType(filenameExtension: "m4a") ?? .audio,
            UTType(filenameExtension: "flac") ?? .audio,
            UTType(filenameExtension: "aac") ?? .audio,
            UTType(filenameExtension: "ogg") ?? .audio
        ]

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            selected(url)
        }
    }

    @concurrent
    static func readTranscriptionSamples(from url: URL) async throws -> [Float] {
        try Task.checkCancellation()
        let samples = try await DictationFileTranscriber.extractSamples(from: url)
        try Task.checkCancellation()
        return samples.isEmpty ? [] : DictationAudioChunks.conditionForTranscription(samples)
    }

    func prepareFileTranscript(_ transcript: String, settings: AppSettings) -> String {
        var processed = transcript
        processed = DictationTextFormatter.stripHallucinations(processed)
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
        if !settings.dictationS1Enabled || settings.dictationPolishProvider.permitsVocabulary(sharing: false) {
            processed = dictionaryStore.applyDictionaryAndPacks(processed)
            processed = dictionaryStore.applySnippets(processed)
        }
        return processed
    }

    func saveFileTranscript(
        at url: URL, text: String, transcript: String, samples: [Float], timed: TimedTranscript, usedModelID: String
    ) {
        let fileID = UUID()
        let wavName = "\(fileID.uuidString).wav"
        let wavURL = historyStore.store.audioDirectory.appending(path: wavName)
        DictationHistoryStore.writeWAV(samples: samples, to: wavURL)
        let record = TranscriptRecord(
            id: fileID,
            kind: .fileImport,
            title: url.deletingPathExtension().lastPathComponent,
            createdAt: Date(),
            duration: Double(samples.count) / Double(DictationWire.sampleRate),
            text: text,
            rawText: transcript,
            segments: timed.segments,
            sourceURL: url.path,
            audioFilename: FileManager.default.fileExists(atPath: wavURL.path) ? wavName : nil,
            modelID: usedModelID
        )
        historyStore.store.upsert(record)
    }
}
