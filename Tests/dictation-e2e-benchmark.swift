import AVFoundation
import Darwin
import Foundation

/// End-to-end dictation baseline benchmark (`DICT-0`):
/// DSP condition -> helper cold/warm (VAD + ASR + Diar + peak footprint) ->
/// deterministic cleanup -> optional local S1-mini via llama-server (boot, cache_n, prompt_n, decode_ms, tokens) ->
/// optional word-error rate against a synthetic reference transcript.
@main
@MainActor
struct DictationE2EBenchmark {
    struct E2EResult: Codable {
        let audioFile: String
        let audioSeconds: Double
        let model: String
        let run: String
        let loadMs: Double
        let dspMs: Double
        let vadMs: Double?
        let vadBackend: String?
        let asrMs: Double?
        let diarMs: Double?
        let helperTotalMs: Double?
        let wallAsrMs: Double
        let peakMB: Double?
        let rulesMs: Double
        let s1Enabled: Bool
        let s1BootMs: Double
        let s1CacheN: Int?
        let s1PromptN: Int?
        let s1DecodeMs: Double?
        let s1Tokens: Int?
        let s1Rejected: Bool
        let s1WallMs: Double
        let s1IdleWakeups: Int?
        let s1StderrMetalLines: Int?
        let rawText: String
        let rulesText: String
        let finalText: String
        let werRaw: Double?
        let werFinal: Double?
    }

    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data(("e2e-benchmark error: \(error)\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        guard args.count >= 5 && args.count <= 7 else {
            FileHandle.standardError.write(
                Data("Usage: dictation-e2e-benchmark AUDIO HELPER_APP MODEL_DIR MODEL [S1_GGUF_OR_NONE] [REF_TXT]\n".utf8)
            )
            exit(2)
        }
        let audioURL = URL(fileURLWithPath: args[1])
        let helperBundle = URL(fileURLWithPath: args[2])
        let modelRoot = URL(fileURLWithPath: args[3])
        guard let model = DictationModel(rawValue: args[4]) else {
            throw CocoaError(.coderInvalidValue)
        }
        let s1Arg = args.count >= 6 ? args[5] : "none"
        let s1Enabled = !s1Arg.isEmpty && s1Arg != "none"
        let refText: String? = (args.count == 7 && !args[6].isEmpty)
            ? try String(contentsOfFile: args[6], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        let rawSamples = try loadAudio(at: audioURL)
        let audioSec = Double(rawSamples.count) / Double(DictationWire.sampleRate)
        let dspStart = ContinuousClock.now
        let conditioned = DictationAudioChunks.conditionForTranscription(rawSamples, whisperMode: false)
        let dspMs = milliseconds(since: dspStart)

        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: helperBundle.appending(path: "Contents/Info.plist")), format: nil)
        guard let execName = (info as? [String: Any])?["CFBundleExecutable"] as? String else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let modelDir = modelRoot.appending(path: model.folderName)
        guard model.requiredFiles.allSatisfy({
            FileManager.default.fileExists(atPath: modelDir.appending(path: $0).path)
        }) else {
            throw DictationWire.Failure.notInstalled
        }
        let useVADEnv = ProcessInfo.processInfo.environment["SZCAST_BENCH_USE_VAD"] ?? "1"
        let useVAD = useVADEnv != "0" && useVADEnv.lowercased() != "false"
        let vadDir = modelRoot.appending(path: DictationSupportModel.sileroVAD.folderName)
        let hasVAD = useVAD && DictationSupportModel.sileroVAD.requiredFiles.allSatisfy {
            FileManager.default.fileExists(atPath: vadDir.appending(path: $0).path)
        }
        let vadBackend = !useVAD ? "disabled" : (hasVAD ? "silero" : "rms-fallback")

        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = helperBundle.appending(path: "Contents/MacOS/\(execName)")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(.EIO)
        }
        let exitObs = try process.runObservingExit()
        defer {
            if process.isRunning { process.terminate() }
            exitObs.wait()
            if s1Enabled { DictationLlamaServerManager.shared.stop() }
        }
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        let helperPID = process.processIdentifier

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("szcast-e2e-dict-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dictStore = DictationDictionaryStore(
            fileURL: dir.appending(path: "words.json"),
            snippetsFileURL: dir.appending(path: "snippets.json")
        )
        let polisher = DictationS1Polisher()
        var s1Settings = DictationS1Settings.default
        s1Settings.enabled = s1Enabled
        var llamaProc: Process?
        var llamaEndpoint: URL?
        var llamaStderrURL: URL?
        var llamaStderrHandle: FileHandle?
        var s1IdleWakeups: Int?
        var s1StderrMetalLines: Int?
        if s1Enabled {
            let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let binaryURL = FileManager.default.isExecutableFile(atPath: s1Arg)
                ? URL(fileURLWithPath: s1Arg)
                : repoRoot.appending(path: "szcast/Resources/llama-server")
            guard FileManager.default.isExecutableFile(atPath: binaryURL.path),
                  let modelURL = DictationLlamaServerManager.resolveGGUFModel(for: .s1Mini) else {
                throw DictationWire.Failure.unavailable
            }
            let port = 51149
            let lowMem = ProcessInfo.processInfo.physicalMemory <= 9_000_000_000
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let stderrURL = dir.appending(path: "llama-server.stderr.log")
            FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
            let stderrHandle = try FileHandle(forWritingTo: stderrURL)
            llamaStderrURL = stderrURL
            llamaStderrHandle = stderrHandle
            let proc = Process()
            proc.executableURL = binaryURL
            var argsList = [
                "-m", modelURL.path,
                "--host", "127.0.0.1",
                "--port", String(port),
                "-ngl", "99",
                "-t", String(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))),
                "-np", "1",
                "-c", lowMem ? "1024" : "2048",
                "-b", "512", "-ub", "512",
                "-fa", "on",
                "--cache-type-k", "q8_0", "--cache-type-v", "q8_0",
                "--cache-prompt",
                "--reasoning", "off",
                "--jinja",
                "--chat-template-kwargs", "{\"enable_thinking\":false}"
            ]
            let specEnv = ProcessInfo.processInfo.environment["SZCAST_BENCH_SPEC_TYPE"]
            if let specEnv, specEnv.lowercased() == "none" {
                // Explicitly disabled for A/B comparison.
            } else if let specEnv, !specEnv.isEmpty {
                argsList.append(contentsOf: ["--spec-type", specEnv])
            } else {
                argsList.append(contentsOf: ["--spec-type", "ngram-mod"])
            }
            proc.arguments = argsList
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = stderrHandle
            let bootStart = ContinuousClock.now
            try proc.run()
            llamaProc = proc
            let baseURL = URL(string: "http://127.0.0.1:\(port)")!
            let healthURL = baseURL.appending(path: "health")
            var healthy = false
            for _ in 0..<120 {
                if !proc.isRunning { break }
                if let (_, resp) = try? await URLSession.shared.data(from: healthURL),
                   (resp as? HTTPURLResponse)?.statusCode == 200 {
                    healthy = true
                    break
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            guard healthy else {
                if proc.isRunning { proc.terminate() }
                throw DictationWire.Failure.unavailable
            }
            llamaEndpoint = baseURL
            let bootMs = milliseconds(since: bootStart)
            FileHandle.standardError.write(Data(String(format: "llama-server ready in %.1f ms (port %d)\n", bootMs, port).utf8))
            if let idleSec = Double(ProcessInfo.processInfo.environment["SZCAST_BENCH_IDLE_SEC"] ?? "0"), idleSec > 0 {
                try await Task.sleep(for: .milliseconds(Int(idleSec * 1000)))
                let sample = sampleIdleWakeups(pid: proc.processIdentifier)
                s1IdleWakeups = sample.wakeups
                FileHandle.standardError.write(Data("llama-server idle sample (\(idleSec)s): \(sample.line)\n".utf8))
            }
        }
        defer {
            if let llamaProc, llamaProc.isRunning {
                llamaProc.terminate()
                llamaProc.waitUntilExit()
            }
            try? llamaStderrHandle?.close()
            if let llamaStderrURL, let logText = try? String(contentsOf: llamaStderrURL, encoding: .utf8) {
                let metalLines = logText.split(separator: "\n").filter {
                    let lower = $0.lowercased()
                    return lower.contains("ggml_metal") || lower.contains("metal")
                        || lower.contains("warn") || lower.contains("error")
                }
                let lineCount = logText.split(separator: "\n").count
                let msg = "llama-server stderr: \(lineCount) lines, \(metalLines.count) metal/warn/error lines\n"
                FileHandle.standardError.write(Data(msg.utf8))
                for line in metalLines.prefix(25) {
                    FileHandle.standardError.write(Data("  [stderr] \(line)\n".utf8))
                }
            }
        }

        for runName in ["cold", "warm"] {
            let monitor = Task.detached { () -> UInt64? in
                var peak: UInt64?
                while !Task.isCancelled {
                    if let v = footprint(helperPID) { peak = max(peak ?? 0, v) }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
                }
                return peak
            }
            defer { monitor.cancel() }

            let started = ContinuousClock.now
            let request = DictationWire.Request(
                id: UUID(),
                model: model,
                directory: modelDir,
                sampleCount: conditioned.count,
                language: nil,
                useVAD: useVAD,
                vadDirectory: hasVAD ? vadDir : nil
            )
            try DictationWire.write(request, to: input.fileHandleForWriting)
            guard let ready = try DictationWire.read(DictationWire.Response.self, from: output.fileHandleForReading),
                  ready.id == request.id, ready.status == .ready
            else { throw DictationWire.Failure.unavailable }
            let loaded = ContinuousClock.now
            try conditioned.withUnsafeBytes { try input.fileHandleForWriting.write(contentsOf: $0) }
            guard let result = try DictationWire.read(DictationWire.Response.self, from: output.fileHandleForReading),
                  result.id == request.id, result.status == .result
            else { throw DictationWire.Failure.unavailable }
            let finished = ContinuousClock.now
            monitor.cancel()

            let loadMs = elapsedMs(from: started, to: loaded)
            let wallAsrMs = elapsedMs(from: loaded, to: finished)
            let peakMB = await monitor.value.map { Double($0) / 1_000_000.0 }

            let rulesStart = ContinuousClock.now
            var rulesText = DictationTextFormatter.stripHallucinations(result.text)
            rulesText = DictationTextFormatter.resolveBacktracks(rulesText)
            rulesText = DictationTextFormatter.collapseRepetitions(rulesText)
            rulesText = DictationTextFormatter.convertSpokenPunctuation(rulesText)
            rulesText = DictationTextFormatter.removeFillerWords(rulesText)
            rulesText = dictStore.applyDictionaryAndPacks(rulesText)
            rulesText = DictationTextFormatter.format(rulesText, context: nil)
            let rulesMs = milliseconds(since: rulesStart)

            var finalText = rulesText
            var metrics = DictationS1Polisher.PolishMetrics()
            var s1WallMs: Double = 0
            if s1Enabled {
                let s1Start = ContinuousClock.now
                let out = await polisher.polishCheckedWithMetrics(
                    rulesText,
                    settings: s1Settings,
                    vocabularyTerms: ["DictationStageTimings", "DictationModelStore", "cache_n"],
                    endpointURL: llamaEndpoint
                )
                s1WallMs = milliseconds(since: s1Start)
                metrics = out.metrics
                if let candidate = out.text,
                   DictationS1Settings.isSafePolishEdit(
                       original: rulesText,
                       candidate: candidate,
                       structure: s1Settings.structure
                   ) {
                    finalText = candidate
                } else if out.text != nil {
                    metrics.rejected = true
                }
                s1StderrMetalLines = llamaStderrURL.flatMap { url in
                    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                    return text.split(separator: "\n").filter { $0.lowercased().contains("ggml_metal") }.count
                }
            }

            let record = E2EResult(
                audioFile: audioURL.lastPathComponent,
                audioSeconds: (audioSec * 100).rounded() / 100,
                model: model.rawValue,
                run: runName,
                loadMs: rounded(loadMs),
                dspMs: rounded(dspMs),
                vadMs: result.timings.map { Self.rounded($0.vadMs) },
                vadBackend: vadBackend,
                asrMs: result.timings.map { Self.rounded($0.asrMs) },
                diarMs: result.timings.map { Self.rounded($0.diarizationMs) },
                helperTotalMs: result.timings.map { Self.rounded($0.totalMs) },
                wallAsrMs: Self.rounded(wallAsrMs),
                peakMB: peakMB.map { Self.rounded($0) },
                rulesMs: Self.rounded(rulesMs),
                s1Enabled: s1Enabled,
                s1BootMs: Self.rounded(metrics.bootMs),
                s1CacheN: metrics.cacheN,
                s1PromptN: metrics.promptN,
                s1DecodeMs: metrics.decodeMs.map { Self.rounded($0) },
                s1Tokens: metrics.tokens,
                s1Rejected: metrics.rejected,
                s1WallMs: Self.rounded(s1WallMs),
                s1IdleWakeups: s1IdleWakeups,
                s1StderrMetalLines: s1StderrMetalLines,
                rawText: result.text,
                rulesText: rulesText,
                finalText: finalText,
                werRaw: refText.map { Self.rounded(wordErrorRate(reference: $0, hypothesis: result.text), places: 4) },
                werFinal: refText.map { Self.rounded(wordErrorRate(reference: $0, hypothesis: finalText), places: 4) }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(record)
            let jsonString = String(bytes: data, encoding: .utf8) ?? "{}"
            print(jsonString)
        }
    }

    private static func sampleIdleWakeups(pid: pid_t) -> (wakeups: Int?, line: String) {
        let proc = Process()
        let out = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        proc.arguments = ["-l", "2", "-s", "2", "-pid", String(pid), "-stats", "pid,command,cpu,idlew,mem"]
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let lines = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n")
            let matches = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\(pid) ") }
            let last = matches.last.map(String.init) ?? "unavailable"
            let parts = last.split(whereSeparator: \.isWhitespace)
            let wakeups = parts.count >= 4 ? Int(parts[3].trimmingCharacters(in: CharacterSet(charactersIn: "+-"))) : nil
            return (wakeups, last.trimmingCharacters(in: .whitespaces))
        } catch {
            return (nil, "error: \(error.localizedDescription)")
        }
    }

    private static func wordErrorRate(reference: String, hypothesis: String) -> Double {
        let ref = tokenize(reference)
        let hyp = tokenize(hypothesis)
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
        var prev = Array(0...hyp.count)
        for (i, r) in ref.enumerated() {
            var row = [i + 1]
            for (j, h) in hyp.enumerated() {
                let cost = r == h ? 0 : 1
                row.append(min(prev[j] + cost, prev[j + 1] + 1, row[j] + 1))
            }
            prev = row
        }
        return Double(prev[hyp.count]) / Double(ref.count)
    }

    private static func tokenize(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: \.isWhitespace).compactMap { part in
            let token = part.trimmingCharacters(in: .punctuationCharacters)
            return token.isEmpty ? nil : token
        }
    }

    private static func loadAudio(at url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, Double(file.length) / file.processingFormat.sampleRate <= 300,
              let input = AVAudioPCMBuffer(
                  pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: format),
              let output = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(
                      ceil(Double(file.length) * 16_000 / file.processingFormat.sampleRate)) + 64)
        else { throw CocoaError(.coderInvalidValue) }
        try file.read(into: input)
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied { outStatus.pointee = .endOfStream; return nil }
            supplied = true
            outStatus.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error, let channel = output.floatChannelData?[0],
              (1...DictationWire.maximumSamples).contains(Int(output.frameLength))
        else { throw CocoaError(.coderInvalidValue) }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    nonisolated private static func footprint(_ identifier: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutableBytes(of: &info) {
            proc_pid_rusage(
                identifier, RUSAGE_INFO_V4, $0.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
        }
        return status == 0 ? info.ri_phys_footprint : nil
    }

    private static func elapsedMs(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: end)
        return Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        elapsedMs(from: start, to: ContinuousClock.now)
    }

    private static func rounded(_ value: Double, places: Int = 2) -> Double {
        let scale = pow(10.0, Double(places))
        return (value * scale).rounded() / scale
    }
}
