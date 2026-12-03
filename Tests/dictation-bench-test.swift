import Foundation

@main
struct DictationBenchTest {
    static func main() {
        runAudioTrimBenchmark()
        runSelfRepairGoldenSuite()
        runFastPathLLMSkipSuite()
        print("dictation-bench-test passed all audio & self-repair benchmarks")
    }

    private static func runAudioTrimBenchmark() {
        // 1.5s leading silence + 2.0s speech sine wave + 1.5s trailing silence = 5.0s @ 16kHz (80,000 samples).
        var buffer = [Float](repeating: 0, count: 80_000)
        for i in 24_000..<56_000 {
            buffer[i] = 0.09 * sin(Float(i) * 0.08)
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let conditioned = DictationAudioChunks.conditionForTranscription(buffer)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        guard conditioned.count < 42_000, conditioned.count >= 30_000 else {
            fatalError("Expected trimmed active audio 30k..<42k samples, got \(conditioned.count)")
        }
        guard elapsedMs < 250.0 else {
            fatalError("Audio conditioning+trim exceeded 250ms budget: \(elapsedMs)ms")
        }

        // Pure silence / key click must collapse cleanly to empty so ASR is skipped completely.
        let silent = [Float](repeating: 0.0002, count: 32_000)
        let trimmedSilent = DictationAudioChunks.trimSilence(silent)
        guard trimmedSilent.isEmpty else {
            fatalError("Silent buffer should trim to empty, got \(trimmedSilent.count)")
        }
        // Soft opening sentence before a pause and louder second sentence must survive noise gating and trim.
        var softOpening = [Float](repeating: 0.0025, count: 120_000)
        for i in 4_800..<32_000 {
            softOpening[i] = 0.0055 * sin(Float(i) * 0.11)
        }
        for i in 64_000..<108_000 {
            softOpening[i] = 0.14 * sin(Float(i) * 0.09)
        }
        let conditionedSoft = DictationAudioChunks.conditionForTranscription(softOpening)
        guard conditionedSoft.count >= 95_000 else {
            fatalError("Soft opening sentence before pause was trimmed/dropped: got \(conditionedSoft.count) samples")
        }

        print(
            String(
                format: "[bench-audio] 80k -> %d samples (%.1f%% cut) in %.2f ms",
                conditioned.count,
                (1.0 - Double(conditioned.count) / 80_000.0) * 100.0,
                elapsedMs
            )
        )
    }

    private static func runSelfRepairGoldenSuite() {
        let cases: [(input: String, expected: String)] = [
            (
                "Let's meet Thursday, no wait, Friday at 3 PM.",
                "Let's meet Friday at 3 PM."
            ),
            (
                "Send the draft to Alex, scratch that, send it to Maya.",
                "Send it to Maya."
            ),
            (
                "Ship v1.1 on Monday, let me rephrase, ship v1.2 on Tuesday.",
                "Ship v1.2 on Tuesday."
            ),
            (
                "Yesterday was great. Let's meet Thursday, no wait, Friday at 3 PM.",
                "Yesterday was great. Let's meet Friday at 3 PM."
            ),
            (
                "Define total quality management, or rather explain its core principles.",
                "Define total quality management, or rather explain its core principles."
            ),
            (
                "We should we should ship the build tonight.",
                "We should ship the build tonight."
            ),
            (
                "Um, uh, open the settings page and, you know, save it.",
                "open the settings page and save it."
            ),
            (
                "I was s-super excited to test the the M1 Air build.",
                "I was super excited to test the M1 Air build."
            )
        ]

        let t0 = CFAbsoluteTimeGetCurrent()
        var totalRepairs = 0
        for item in cases {
            let (out, stats) = DictationTextFormatter.applySelfRepairs(item.input)
            totalRepairs += stats.backtracksResolved + stats.repetitionsCollapsed + stats.fillersRemoved
            guard out == item.expected else {
                fatalError("Self-repair mismatch:\n  in:  \(item.input)\n  got: \(out)\n  exp: \(item.expected)")
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        guard totalRepairs >= cases.count - 1, elapsedMs < 50.0 else {
            fatalError("Self-repair suite too slow or missed fires: \(totalRepairs) fires in \(elapsedMs)ms")
        }
        print(String(format: "[bench-repair] %d golden cases, %d fires in %.2f ms", cases.count, totalRepairs, elapsedMs))
    }

    private static func runFastPathLLMSkipSuite() {
        // After deterministic self-repair strips fillers/backtracks, crisp short prose should skip LLM!
        let (repaired, _) = DictationTextFormatter.applySelfRepairs("Um, deploy the release to production.")
        let formatted = DictationTextFormatter.format(repaired, context: nil)
        guard !DictationS1Settings.needsLLMCleanup(formatted, s1Settings: .default) else {
            fatalError("Fast path should skip LLM for clean short dictation: \(formatted)")
        }
    }
}
