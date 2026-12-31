import Foundation
import Synchronization

@main
struct DictationVADDiarizationTest {
    static func main() async {
        // 1. Validate VAD span detection & gap merging.
        var samples = [Float](repeating: 0, count: 16_000 * 6)
        // Burst 1: 1.0s .. 2.0s
        for i in 16_000..<32_000 { samples[i] = 0.25 * sin(Float(i) * 0.1) }
        // Burst 2: 4.0s .. 5.2s
        for i in 64_000..<83_200 { samples[i] = 0.25 * sin(Float(i) * 0.15) }

        let spans = DictationVADChunker.energySpeechSpans(samples: samples)
        guard spans.count == 2,
            spans[0].startSample < 20_000,
            spans[1].startSample > 50_000
        else {
            fatalError("VAD spans unexpected: \(spans)")
        }

        // 1b. Outer-edge trim keeps 2s/4s/8s pauses unsplit and rescues soft leading/trailing tails.
        for pauseSeconds in [2, 4, 8] {
            let pauseSamples = pauseSeconds * 16_000
            let total = 16_000 + 32_000 + pauseSamples + 32_000 + 16_000
            let first = DictationVADChunker.SpeechSpan(startSample: 16_000, endSample: 48_000)
            let second = DictationVADChunker.SpeechSpan(
                startSample: 48_000 + pauseSamples,
                endSample: 48_000 + pauseSamples + 32_000
            )
            let trimmed = DictationVADChunker.outerTrimSpan(
                from: [first, second],
                totalSamples: total,
                hasUsableEnergy: { _, _ in false }
            )
            guard trimmed == DictationVADChunker.SpeechSpan(
                startSample: first.startSample,
                endSample: second.endSample
            ) else {
                fatalError("Outer trim split or shifted \(pauseSeconds)s pause: \(String(describing: trimmed))")
            }
        }
        let rescuedBoth = DictationVADChunker.outerTrimSpan(
            from: [DictationVADChunker.SpeechSpan(startSample: 8_000, endSample: 24_000)],
            totalSamples: 40_000,
            hasUsableEnergy: { lower, upper in
                (lower == 0 && upper == 8_000) || (lower == 24_000 && upper == 40_000)
            }
        )
        guard rescuedBoth == DictationVADChunker.SpeechSpan(startSample: 0, endSample: 40_000) else {
            fatalError("Outer trim failed symmetric leading/trailing rescue: \(String(describing: rescuedBoth))")
        }
        let rescuedTrailingOnly = DictationVADChunker.outerTrimSpan(
            from: [DictationVADChunker.SpeechSpan(startSample: 8_000, endSample: 24_000)],
            totalSamples: 36_000,
            hasUsableEnergy: { lower, upper in lower == 24_000 && upper == 36_000 }
        )
        guard rescuedTrailingOnly == DictationVADChunker.SpeechSpan(startSample: 8_000, endSample: 36_000) else {
            fatalError("Outer trim failed trailing-only soft-tail rescue: \(String(describing: rescuedTrailingOnly))")
        }
        let tooShortOverlap = DictationVADChunker.outerTrimSpan(
            from: [
                DictationVADChunker.SpeechSpan(startSample: 1_000, endSample: 4_000),
                DictationVADChunker.SpeechSpan(startSample: 1_500, endSample: 4_500)
            ],
            totalSamples: 16_000,
            hasUsableEnergy: { _, _ in false }
        )
        guard tooShortOverlap == nil else {
            fatalError("Overlapping short spans double-counted speech duration: \(String(describing: tooShortOverlap))")
        }
        let sourceRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let runnerURL = sourceRoot.appendingPathComponent("szcast/Features/Dictation/Helper/DictationInferenceRunner.swift")
        let runnerSource = (try? String(contentsOf: runnerURL, encoding: .utf8)) ?? ""
        guard runnerSource.contains("DictationVADChunker.outerTrimSpan"),
            !runnerSource.contains("coalesced")
        else {
            fatalError("DictationInferenceRunner must use single outerTrimSpan without pause coalescing splits")
        }
        let coordURL = sourceRoot.appendingPathComponent("szcast/Features/Dictation/Service/DictationCoordinator.swift")
        let coordSource = (try? String(contentsOf: coordURL, encoding: .utf8)) ?? ""
        guard !coordSource.contains("capture.slice(") else {
            fatalError("DictationCoordinator must not call capture.slice( during local dictation")
        }

        // 2. Validate AHC Speaker Clustering (Auto & pinned N).
        let embeddings: [SpeakerClusterer.LocalEmbedding] = [
            .init(vector: [1, 0, 0, 0], start: 0.0, end: 2.0, localSpeakerIndex: 0),
            .init(vector: [0.98, 0.1, 0, 0], start: 2.5, end: 4.0, localSpeakerIndex: 1),
            .init(vector: [0, 1, 0, 0], start: 5.0, end: 7.0, localSpeakerIndex: 2),
            .init(vector: [0.05, 0.99, 0, 0], start: 8.0, end: 10.0, localSpeakerIndex: 3)
        ]
        let autoLabels = SpeakerClusterer.cluster(embeddings: embeddings, targetSpeakerCount: nil)
        guard autoLabels == [0, 0, 1, 1] else {
            fatalError("Auto speaker clustering failed: \(autoLabels)")
        }
        let forcedThree = SpeakerClusterer.cluster(embeddings: embeddings, targetSpeakerCount: 3)
        guard Set(forcedThree).count == 3 else {
            fatalError("Pinned speaker count=3 failed: \(forcedThree)")
        }
        let strayTurns = [
            SpeakerTurn(speaker: "Speaker 1", start: 0.0, end: 5.0),
            SpeakerTurn(speaker: "Speaker 2", start: 5.5, end: 6.1),
            SpeakerTurn(speaker: "Speaker 3", start: 7.0, end: 11.5)
        ]
        let prunedAuto = SpeakerClusterer.pruneStraySpeakers(in: strayTurns, autoSpeakerMode: true)
        guard Set(prunedAuto.map(\.speaker)) == ["Speaker 1", "Speaker 2"],
            prunedAuto.count == 2
        else {
            fatalError("Stray speaker (<2s) pruning failed: \(prunedAuto)")
        }
        let keptManual = SpeakerClusterer.pruneStraySpeakers(in: strayTurns, autoSpeakerMode: false)
        guard Set(keptManual.map(\.speaker)).count == 3 else {
            fatalError("Manual speaker mode must keep all speakers: \(keptManual)")
        }
        let deadlineNil = await TranscriptAIService.runWithinDeadline(seconds: 0.05) {
            try? await Task.sleep(for: .seconds(2))
            return "late"
        }
        guard deadlineNil == nil, TranscriptAIService.usableAppleContextWindow(reported: 0) == 4_096 else {
            fatalError("Apple deadline or context window fallback failed")
        }

        // 2b. D-P1-01: S1 polisher uses 1 attempt (0 restarts), stop tokens, tight max_tokens, and hard timeout.
        let testEndpoint = URL(string: "http://127.0.0.1:59999")!
        let lengthCalls = Mutex(0)
        let capturedMaxTokens = Mutex<Int?>(nil)
        let capturedStops = Mutex<[String]?>(nil)
        let truncatingPolisher = DictationS1Polisher(transport: { req in
            lengthCalls.withLock { $0 += 1 }
            if let body = req.httpBody,
               let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                capturedMaxTokens.withLock { $0 = obj["max_tokens"] as? Int }
                capturedStops.withLock { $0 = obj["stop"] as? [String] }
            }
            let payload = try JSONSerialization.data(withJSONObject: [
                "choices": [[
                    "message": ["content": "partial output"],
                    "finish_reason": "length"
                ]]
            ])
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (payload, resp)
        })
        let truncOut = await truncatingPolisher.polishCheckedWithMetrics(
            "one two three four five six seven eight nine ten",
            settings: .default,
            endpointURL: testEndpoint,
            timeoutSeconds: 0.5
        )
        guard truncOut.text == nil,
            truncOut.metrics.rejected,
            lengthCalls.withLock({ $0 }) == 1,
            capturedMaxTokens.withLock({ $0 }) == 40,
            capturedStops.withLock({ $0 }) == DictationS1Polisher.stopTokens
        else {
            fatalError("Truncated S1 response did not fail cleanly in 1 attempt: \(truncOut)")
        }

        let hangingCalls = Mutex(0)
        let hangingPolisher = DictationS1Polisher(transport: { req in
            hangingCalls.withLock { $0 += 1 }
            try await Task.sleep(for: .seconds(5))
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(), resp)
        })
        let hangStart = ContinuousClock.now
        let hangOut = await hangingPolisher.polishCheckedWithMetrics(
            "Wait no, send it to Sarah instead",
            settings: .default,
            endpointURL: testEndpoint,
            timeoutSeconds: 0.25
        )
        let hangElapsed = hangStart.duration(to: .now)
        guard hangOut.text == nil,
            hangingCalls.withLock({ $0 }) == 1,
            hangElapsed < .milliseconds(1_200)
        else {
            fatalError("Hanging S1 request did not honor hard timeout: \(hangElapsed), calls=\(hangingCalls.withLock { $0 })")
        }

        let overCapCalls = Mutex(0)
        let overCapPolisher = DictationS1Polisher(transport: { req in
            overCapCalls.withLock { $0 += 1 }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(), resp)
        })
        let longInput = (1...160).map { "word\($0)" }.joined(separator: " ")
        let overCapOut = await overCapPolisher.polishCheckedWithMetrics(
            longInput,
            settings: .default,
            endpointURL: testEndpoint,
            timeoutSeconds: 0.5
        )
        guard overCapOut.text == nil, overCapCalls.withLock({ $0 }) == 0 else {
            fatalError("Over-150-word transcript must skip S1 without hitting server")
        }

        let longLocalSettings = DictationS1Settings(
            enabled: true, tone: .semiFormal, structure: .prose, context: .general, alwaysPolish: true
        )
        let longLocalResult = await TranscriptAIService.polishLongTranscriptWithMetrics(
            longInput,
            provider: .localS1,
            s1Settings: longLocalSettings,
            vocabularyTerms: [],
            groqAPIKey: "",
            groqModel: "openai/gpt-oss-120b",
            polisher: overCapPolisher,
            groq: GroqPolishService()
        )
        guard longLocalResult.text == longInput, overCapCalls.withLock({ $0 }) == 0 else {
            fatalError("TranscriptAIService must return rules-cleaned text for >150w localS1 without calling server")
        }

        // Verify DictationLlamaServerManager does not silently download GGUF in startDaemon and enables ngram-mod.
        let mgrSource = (try? String(
            contentsOf: sourceRoot.appendingPathComponent("szcast/Features/Dictation/Service/DictationLlamaServerManager.swift"),
            encoding: .utf8
        )) ?? ""
        guard !mgrSource.contains("await Self.ensureModelDownloaded()"),
            mgrSource.contains("\"--spec-type\", \"ngram-mod\"")
        else {
            fatalError("DictationLlamaServerManager must drop silent download and enable --spec-type ngram-mod for S1-mini")
        }

        // DICT-4 source guards: VAD prewarm, Paster fast path (no discarded Antigravity AX read), .never idle persistence.
        let helperSource = (try? String(
            contentsOf: sourceRoot.appendingPathComponent("szcast/Features/Dictation/Helper/DictationHelper.swift"),
            encoding: .utf8
        )) ?? ""
        let pasterSource = (try? String(
            contentsOf: sourceRoot.appendingPathComponent("szcast/Features/Clipboard/Service/Paster.swift"),
            encoding: .utf8
        )) ?? ""
        let appSettingsSource = (try? String(
            contentsOf: sourceRoot.appendingPathComponent("szcast/Features/Settings/AppSettings.swift"),
            encoding: .utf8
        )) ?? ""
        guard helperSource.contains("warmupIfNeeded(useVAD:"),
            !pasterSource.contains("readTextLandingSignature"),
            !appSettingsSource.contains("storedASRIdle == .never"),
            !appSettingsSource.contains("storedS1Idle == .never"),
            !appSettingsSource.contains("dictationLiveInsertion")
        else {
            fatalError("DICT-4 guard failed: check VAD prewarm, Paster witness read, .never idle, or dictationLiveInsertion")
        }

        // 3. Validate Support models metadata invariants.
        for sup in DictationSupportModel.allCases {
            guard sup.revision.count == 40, !sup.components.isEmpty,
                sup.requiredFiles.isSuperset(of: sup.components)
            else {
                fatalError("Support model \(sup) metadata invalid")
            }
        }

        // 4. Validate sectioned chunk splitting & structured notes parser.
        let words = (1...120).map { $0 % 20 == 0 ? "word\($0)." : "word\($0)" }.joined(separator: " ")
        let chunks = TranscriptAIService.splitIntoWordChunks(words, maxWords: 50)
        guard chunks.count >= 2 && chunks.joined(separator: " ").split(separator: " ").count == 120 else {
            fatalError("Word chunk splitting lost content")
        }
        let parsed = TranscriptAIService.parseStructuredNotes("""
            TITLE: Sprint Sync
            SUMMARY:
            Reviewed Q4 deliverables.
            ACTION ITEMS:
            - Finalize API
            DECISIONS:
            - Freeze scope Friday
            """, fallbackTitle: "Fallback")
        guard parsed.title == "Sprint Sync",
            parsed.summary == "Reviewed Q4 deliverables.",
            parsed.actionItems == ["Finalize API"],
            parsed.decisions == ["Freeze scope Friday"]
        else {
            fatalError("Structured note parse failed: \(parsed)")
        }

        // 5. Validate GroqPolishService delegates reasoningEffort to AIConnection and uses 15s timeout.
        for model in ["qwen/qwen3.8-27b", "openai/gpt-oss-120b", "llama-3.3-70b-versatile"] {
            guard GroqPolishService.reasoningEffort(for: model) == AIConnection.groqCleanupReasoningEffort(for: model) else {
                fatalError("GroqPolishService.reasoningEffort drifted from AIConnection for \(model)")
            }
        }
        let capturedTimeout = Mutex<TimeInterval?>(nil)
        let capturedEffort = Mutex<String?>(nil)
        let capturedHasEffortKey = Mutex<Bool>(false)
        let groqMock = GroqPolishService(transport: { req in
            capturedTimeout.withLock { $0 = req.timeoutInterval }
            if let body = req.httpBody,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                capturedHasEffortKey.withLock { $0 = json.keys.contains("reasoning_effort") }
                capturedEffort.withLock { $0 = json["reasoning_effort"] as? String }
            }
            let reply = try JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": "Hello world."]]]
            ])
            guard let url = req.url,
                  let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else {
                throw URLError(.badURL)
            }
            return (reply, resp)
        })
        let polished = try? await groqMock.polish(
            "hello world",
            apiKey: "test-key",
            settings: .default,
            model: "qwen/qwen3.8-27b"
        )
        guard polished == "Hello world.",
              capturedTimeout.withLock({ $0 }) == 15.0,
              capturedEffort.withLock({ $0 }) == "none"
        else {
            fatalError("GroqPolishService timeout or reasoning_effort mismatch for qwen3")
        }

        _ = try? await groqMock.polish(
            "hello world",
            apiKey: "test-key",
            settings: .default,
            model: "openai/gpt-oss-120b"
        )
        guard capturedEffort.withLock({ $0 }) == "low" else {
            fatalError("GroqPolishService must send low (lowest supported) for gpt-oss-120b")
        }

        _ = try? await groqMock.polish(
            "hello world",
            apiKey: "test-key",
            settings: .default,
            model: "llama-3.3-70b-versatile"
        )
        guard !capturedHasEffortKey.withLock({ $0 }) else {
            fatalError("GroqPolishService must omit reasoning_effort for non-reasoning llama models")
        }

        // 6. Validate TranscriptAIService Ollama cleanup sends reasoning_effort=none only for thinking families.
        let ollamaHasEffort = Mutex<Bool>(false)
        let ollamaEffort = Mutex<String?>(nil)
        let ollamaTransport: TranscriptAIService.HTTPTransport = { req in
            if let body = req.httpBody,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                ollamaHasEffort.withLock { $0 = json.keys.contains("reasoning_effort") }
                ollamaEffort.withLock { $0 = json["reasoning_effort"] as? String }
            }
            let reply = try JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": "Hello world."]]]
            ])
            guard let url = req.url,
                  let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else {
                throw URLError(.badURL)
            }
            return (reply, resp)
        }
        let polisher = DictationS1Polisher()
        _ = await TranscriptAIService.polishLongTranscript(
            "hello world",
            provider: .ollama,
            s1Settings: .default,
            groqAPIKey: "",
            groqModel: "",
            ollamaModel: "qwen3:8b",
            polisher: polisher,
            groq: groqMock,
            ollamaTransport: ollamaTransport
        )
        guard ollamaHasEffort.withLock({ $0 }), ollamaEffort.withLock({ $0 }) == "none" else {
            fatalError("Ollama cleanup must send reasoning_effort=none for qwen3:8b")
        }

        _ = await TranscriptAIService.polishLongTranscript(
            "hello world",
            provider: .ollama,
            s1Settings: .default,
            groqAPIKey: "",
            groqModel: "",
            ollamaModel: "llama3.2",
            polisher: polisher,
            groq: groqMock,
            ollamaTransport: ollamaTransport
        )
        guard !ollamaHasEffort.withLock({ $0 }) else {
            fatalError("Ollama cleanup must omit reasoning_effort for non-thinking llama3.2")
        }

        print("VAD, Diarization Clustering & Sectioned Notes tests passed")
    }
}
