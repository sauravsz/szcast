import AVFoundation
import Foundation

private final class SensoryPlaybackBox: @unchecked Sendable {
    var cache: [String: Data] = [:]
    var activePlayer: AVAudioPlayer?
}

/// Plays subtle off-main audio cues for timers and completions without blocking `@MainActor`.
@MainActor
final class SensoryAudioPlayer {
    static let shared = SensoryAudioPlayer()

    nonisolated private static let queue = DispatchQueue(
        label: "com.sauravsz.szcast.sensory-audio",
        qos: .userInitiated
    )
    nonisolated private static let maxCueDelaySeconds: TimeInterval = 0.50
    nonisolated private let state = SensoryPlaybackBox()

    func playCompletion(enabled: Bool = true) {
        playNamed("Glass", enabled: enabled)
    }

    func playAction(enabled: Bool = true) {
        playNamed("Pop", enabled: enabled)
    }

    func playTick(enabled: Bool = true) {
        playNamed("Tink", enabled: enabled)
    }

    private func playNamed(_ name: String, enabled: Bool) {
        guard enabled else { return }
        let enqueuedAt = ProcessInfo.processInfo.systemUptime
        let box = state
        Self.queue.async {
            guard ProcessInfo.processInfo.systemUptime - enqueuedAt <= Self.maxCueDelaySeconds else { return }
            box.activePlayer?.stop()
            box.activePlayer = nil

            let data: Data?
            if let cached = box.cache[name] {
                data = cached
            } else if let url = Self.systemSoundURL(named: name),
                      let loaded = try? Data(contentsOf: url, options: .mappedIfSafe) {
                box.cache[name] = loaded
                data = loaded
            } else {
                data = nil
            }

            guard let data, ProcessInfo.processInfo.systemUptime - enqueuedAt <= Self.maxCueDelaySeconds else { return }
            guard let player = try? AVAudioPlayer(data: data) else { return }
            player.prepareToPlay()
            guard ProcessInfo.processInfo.systemUptime - enqueuedAt <= Self.maxCueDelaySeconds else { return }
            player.play()
            box.activePlayer = player
        }
    }

    nonisolated private static func systemSoundURL(named name: String) -> URL? {
        let dirs = [
            "/System/Library/Sounds",
            "/Library/Sounds",
            (NSHomeDirectory() as NSString).appendingPathComponent("Library/Sounds")
        ]
        for dir in dirs {
            for ext in ["aiff", "caf", "wav"] {
                let candidate = URL(filePath: dir, directoryHint: .isDirectory)
                    .appending(path: "\(name).\(ext)")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return nil
    }
}
