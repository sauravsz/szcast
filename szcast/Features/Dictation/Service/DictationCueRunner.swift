import AVFoundation
import Foundation
import os

private final class CueAudioState: @unchecked Sendable {
    var cache: [URL: Data] = [:]
    var activePlayer: AVAudioPlayer?
}

@MainActor
final class DictationCueRunner {
    enum Cue: Sendable { case start, stop }

    nonisolated static let startURL = URL(
        filePath: "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources/dt-begin.caf",
        directoryHint: .notDirectory
    )
    nonisolated static let stopURL = URL(
        filePath: "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources/dt-confirm.caf",
        directoryHint: .notDirectory
    )

    nonisolated static let maxCueDelaySeconds: TimeInterval = 0.50

    nonisolated private static let workerQueue = DispatchQueue(
        label: "com.sauravsz.szcast.dictation-cues",
        qos: .userInitiated
    )
    nonisolated private static let sharedState = CueAudioState()

    typealias CuePlaybackHandler = @Sendable (_ url: URL, _ enqueuedAt: TimeInterval) -> Void
    private let enqueueHandler: CuePlaybackHandler

    init() {
        self.enqueueHandler = { url, enqueuedAt in
            Self.playOffMain(url: url, enqueuedAt: enqueuedAt, now: { ProcessInfo.processInfo.systemUptime })
        }
    }

    /// Test seam enabling deterministic validation without real CoreAudio output hardware.
    init(playbackHandler: @escaping CuePlaybackHandler) {
        self.enqueueHandler = playbackHandler
    }

    func play(_ cue: Cue) {
        let url = cue == .start ? Self.startURL : Self.stopURL
        let enqueuedAt = ProcessInfo.processInfo.systemUptime
        enqueueHandler(url, enqueuedAt)
    }

    nonisolated private static func playOffMain(
        url: URL,
        enqueuedAt: TimeInterval,
        now: @escaping @Sendable () -> TimeInterval
    ) {
        workerQueue.async {
            guard now() - enqueuedAt <= maxCueDelaySeconds else { return }

            let state = sharedState
            state.activePlayer?.stop()
            state.activePlayer = nil

            let data: Data?
            if let cached = state.cache[url] {
                data = cached
            } else if let loaded = try? Data(contentsOf: url, options: .mappedIfSafe) {
                state.cache[url] = loaded
                data = loaded
            } else {
                data = nil
            }

            guard let data, now() - enqueuedAt <= maxCueDelaySeconds else { return }
            guard let player = try? AVAudioPlayer(data: data) else { return }
            player.prepareToPlay()
            guard now() - enqueuedAt <= maxCueDelaySeconds else { return }
            player.play()
            state.activePlayer = player
        }
    }
}
