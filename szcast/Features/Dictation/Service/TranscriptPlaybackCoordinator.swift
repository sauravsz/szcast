import AVFoundation
import Foundation

private final class TranscriptPlayerBox: @unchecked Sendable {
    var player: AVAudioPlayer?
    var delegateProxy: PlaybackDelegateBridge?
}

private final class PlaybackDelegateBridge: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    let onFinish: @Sendable () -> Void
    init(onFinish: @escaping @Sendable () -> Void) { self.onFinish = onFinish }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish()
    }
}

/// Manages off-main `AVAudioPlayer` creation, preparation, playback, and teardown while
/// publishing observable playback state safely on `@MainActor`.
@MainActor
@Observable
final class TranscriptPlaybackCoordinator {
    nonisolated private static let audioQueue = DispatchQueue(
        label: "com.sauravsz.szcast.transcript-playback",
        qos: .userInitiated
    )

    nonisolated private let box = TranscriptPlayerBox()
    private var timerTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0

    private(set) var loadedRecordID: UUID?
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var canPlay = false
    var rate: Float = 1.0 {
        didSet {
            let nextRate = rate
            let box = self.box
            Self.audioQueue.async {
                box.player?.rate = nextRate
            }
        }
    }

    func prepare(record: TranscriptRecord?, store: TranscriptStore) {
        guard let record else {
            stop()
            loadedRecordID = nil
            duration = 0
            return
        }
        if loadedRecordID == record.id && canPlay { return }
        stop()
        loadedRecordID = record.id
        duration = record.duration
        guard let url = store.audioURL(for: record) else { return }

        loadGeneration &+= 1
        let gen = loadGeneration
        let requestedRate = rate
        let box = self.box
        let bridge = PlaybackDelegateBridge { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == gen else { return }
                self.isPlaying = false
                self.currentTime = 0
                self.stopTimer()
            }
        }

        Self.audioQueue.async { [weak self] in
            guard let audioPlayer = try? AVAudioPlayer(contentsOf: url) else {
                Task { @MainActor [weak self] in
                    guard let self, self.loadGeneration == gen else { return }
                    self.canPlay = false
                }
                return
            }
            audioPlayer.delegate = bridge
            audioPlayer.enableRate = true
            audioPlayer.rate = requestedRate
            audioPlayer.prepareToPlay()
            let audioDuration = audioPlayer.duration

            let retired = Self.audioQueue
            _ = retired

            nonisolated(unsafe) let preparedPlayer = audioPlayer
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == gen, self.loadedRecordID == record.id else {
                    Self.audioQueue.async {
                        preparedPlayer.stop()
                    }
                    return
                }
                Self.audioQueue.async {
                    box.player?.stop()
                    box.player = preparedPlayer
                    box.delegateProxy = bridge
                }
                self.canPlay = true
                self.duration = max(audioDuration, record.duration)
            }
        }
    }

    func togglePlayPause() {
        guard canPlay else { return }
        let nextPlaying = !isPlaying
        let nextRate = rate
        isPlaying = nextPlaying
        if nextPlaying {
            startTimer()
        } else {
            stopTimer()
        }
        let box = self.box
        Self.audioQueue.async {
            guard let player = box.player else { return }
            if nextPlaying {
                player.enableRate = true
                player.rate = nextRate
                player.play()
            } else {
                player.pause()
            }
        }
    }

    func seek(to time: TimeInterval, autoPlay: Bool = false) {
        guard canPlay else { return }
        let clamped = max(0, min(duration, time))
        currentTime = clamped
        let requestedRate = rate
        if autoPlay && !isPlaying {
            isPlaying = true
            startTimer()
        }
        let box = self.box
        Self.audioQueue.async {
            guard let player = box.player else { return }
            let target = max(0, min(player.duration, clamped))
            player.currentTime = target
            if autoPlay && !player.isPlaying {
                player.enableRate = true
                player.rate = requestedRate
                player.play()
            }
        }
    }

    func skip(by delta: TimeInterval) {
        seek(to: currentTime + delta)
    }

    func cycleRate() {
        let rates: [Float] = [1.0, 1.25, 1.5, 2.0]
        if let idx = rates.firstIndex(where: { abs($0 - rate) < 0.05 }) {
            rate = rates[(idx + 1) % rates.count]
        } else {
            rate = 1.0
        }
    }

    func stop() {
        loadGeneration &+= 1
        stopTimer()
        canPlay = false
        isPlaying = false
        currentTime = 0
        let box = self.box
        Self.audioQueue.async {
            let old = box.player
            box.player = nil
            box.delegateProxy = nil
            old?.stop()
        }
    }

    private func startTimer() {
        stopTimer()
        let box = self.box
        let gen = loadGeneration
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isPlaying, self.loadGeneration == gen else { break }
                let sampledTime: TimeInterval? = await withCheckedContinuation { continuation in
                    Self.audioQueue.async {
                        guard let player = box.player, player.isPlaying else {
                            continuation.resume(returning: nil)
                            return
                        }
                        continuation.resume(returning: player.currentTime)
                    }
                }
                guard !Task.isCancelled, self.isPlaying, self.loadGeneration == gen else { break }
                if let sampledTime {
                    self.currentTime = sampledTime
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
    }
}
