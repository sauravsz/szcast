import Foundation

private final class CueRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(URL, TimeInterval)] = []

    func append(_ url: URL, _ time: TimeInterval) {
        lock.lock()
        entries.append((url, time))
        lock.unlock()
    }

    func snapshot() -> [(URL, TimeInterval)] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

@main
@MainActor
struct DictationCueTests {
    static func main() {
        precondition(
            DictationCueRunner.startURL.path
                == "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources/dt-begin.caf",
            "Use macOS dictation start sound"
        )
        precondition(
            DictationCueRunner.stopURL.path
                == "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources/dt-confirm.caf",
            "Use macOS dictation confirm sound"
        )

        let recorder = CueRecorder()
        let runner = DictationCueRunner { url, enqueuedAt in
            recorder.append(url, enqueuedAt)
        }

        runner.play(.start)
        runner.play(.stop)

        let recorded = recorder.snapshot()
        precondition(recorded.count == 2, "Dispatch both start and stop cues off-main")
        precondition(recorded[0].0 == DictationCueRunner.startURL, "Start cue URL")
        precondition(recorded[1].0 == DictationCueRunner.stopURL, "Stop cue URL")
        precondition(recorded[1].1 >= recorded[0].1, "Monotonic cue timestamps")
        print("ALL PASSED")
    }
}
