import AppKit
import Foundation
import ImageIO
import Observation
import Synchronization

struct NowPlayingTrack: Equatable, Sendable {
    let title: String
    let artist: String?
    let album: String?
    let duration: TimeInterval?
    let elapsedTime: TimeInterval
    let observedAt: Date
    let isPlaying: Bool
    let appBundleIdentifier: String?
    let appName: String?
    let artworkData: Data?

    func interpolatedPosition(at now: Date) -> TimeInterval {
        let raw = isPlaying
            ? elapsedTime + max(0, now.timeIntervalSince(observedAt))
            : elapsedTime
        if let duration, duration > 0 {
            return min(max(0, raw), duration)
        }
        return max(0, raw)
    }
}

/// System-wide Now Playing observer using dynamic MediaRemote symbols plus Apple Music / Spotify fallbacks.
@MainActor
@Observable
final class NowPlayingService {
    private(set) var currentTrack: NowPlayingTrack?
    private(set) var isObserving = false

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var activeConsumers = 0

    @ObservationIgnored nonisolated private static let workerQueue = DispatchQueue(
        label: "com.sauravsz.szcast.now-playing",
        qos: .utility,
        attributes: .concurrent
    )
    @ObservationIgnored private static let commandQueue = DispatchQueue(
        label: "com.sauravsz.szcast.now-playing.cmd",
        qos: .userInitiated,
        attributes: .concurrent
    )

    func beginObserving() {
        activeConsumers += 1
        guard !isObserving else {
            refreshNow()
            return
        }
        isObserving = true
        refreshNow()
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(400))
                guard let self, !Task.isCancelled, self.isObserving else { break }
                await self.performRefresh()
            }
        }
    }

    func endObserving() {
        activeConsumers = max(0, activeConsumers - 1)
        guard activeConsumers == 0 else { return }
        isObserving = false
        pollTask?.cancel()
        pollTask = nil
    }

    func stopObserving() {
        activeConsumers = 0
        isObserving = false
        pollTask?.cancel()
        pollTask = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    func refreshNow() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            await self?.performRefresh()
        }
    }

    func togglePlayPause() {
        let wasPlaying = currentTrack?.isPlaying ?? false
        let bundleID = currentTrack?.appBundleIdentifier
        Self.commandQueue.async {
            if !Self.sendMediaRemoteCommand(2) { // kMRTogglePlayPause
                Self.sendMediaRemoteCommand(wasPlaying ? 1 : 0)
            }
            Self.sendAppPlaybackScript(bundleID: bundleID, action: "playpause")
        }
        schedulePostCommandRefresh()
    }

    func nextTrack() {
        let bundleID = currentTrack?.appBundleIdentifier
        Self.commandQueue.async {
            _ = Self.sendMediaRemoteCommand(4) // kMRNextTrack
            Self.sendAppPlaybackScript(bundleID: bundleID, action: "next track")
        }
        schedulePostCommandRefresh()
    }

    func previousTrack() {
        let bundleID = currentTrack?.appBundleIdentifier
        Self.commandQueue.async {
            _ = Self.sendMediaRemoteCommand(5) // kMRPreviousTrack
            Self.sendAppPlaybackScript(bundleID: bundleID, action: "previous track")
        }
        schedulePostCommandRefresh()
    }

    func openPlayerApp() {
        if let bundleID = currentTrack?.appBundleIdentifier,
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        if let music = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") {
            NSWorkspace.shared.openApplication(at: music, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func schedulePostCommandRefresh() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            await self?.performRefresh()
        }
    }

    private func performRefresh() async {
        let snapshot = await Self.fetchSystemNowPlayingAsync()
        if snapshot != currentTrack {
            currentTrack = snapshot
        }
    }

    // MARK: - MediaRemote + Player Scripting Fallback

    nonisolated private static func fetchSystemNowPlayingAsync() async -> NowPlayingTrack? {
        if let mediaRemote = await readFromMediaRemoteAsync() {
            return mediaRemote
        }
        return await withCheckedContinuation { continuation in
            workerQueue.async {
                continuation.resume(returning: readFromRunningPlayers())
            }
        }
    }

    nonisolated private static func mediaRemoteHandle() -> UnsafeMutableRawPointer? {
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
    }

    nonisolated private static func readFromMediaRemoteAsync() async -> NowPlayingTrack? {
        guard let handle = mediaRemoteHandle(),
            let infoSym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo")
        else { return nil }

        typealias GetInfoFn = @convention(c) (
            DispatchQueue, @escaping @Sendable ([String: Any]?) -> Void
        ) -> Void
        let getInfo = unsafeBitCast(infoSym, to: GetInfoFn.self)

        struct State: @unchecked Sendable {
            var remaining: Int
            var info: [String: Any]?
            var isPlaying: Bool?
            var bundleID: String?
            var appName: String?
            var resumed = false
        }

        let playingSym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying")
        let clientSym = dlsym(handle, "MRMediaRemoteGetNowPlayingClient")
        let expected = 1 + (playingSym != nil ? 1 : 0) + (clientSym != nil ? 1 : 0)
        let state = Mutex(State(remaining: expected))

        return await withCheckedContinuation { continuation in
            @Sendable func finish(_ snapshot: State?) {
                guard let snapshot, let info = snapshot.info, !info.isEmpty,
                    let rawTitle = (info["kMRMediaRemoteNowPlayingInfoTitle"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                    !rawTitle.isEmpty
                else {
                    continuation.resume(returning: nil)
                    return
                }
                let artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let album = (info["kMRMediaRemoteNowPlayingInfoAlbum"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let duration = info["kMRMediaRemoteNowPlayingInfoDuration"] as? TimeInterval
                let elapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? TimeInterval) ?? 0
                let playbackRate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double) ?? 0
                let timestamp = (info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date) ?? Date()
                let isPlaying = snapshot.isPlaying ?? (playbackRate > 0.01)
                let artworkData = (info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data)
                    .flatMap(downsampledArtwork)
                continuation.resume(
                    returning: NowPlayingTrack(
                        title: rawTitle,
                        artist: (artist?.isEmpty == false) ? artist : nil,
                        album: (album?.isEmpty == false) ? album : nil,
                        duration: (duration ?? 0) > 0 ? duration : nil,
                        elapsedTime: max(0, elapsed),
                        observedAt: timestamp,
                        isPlaying: isPlaying,
                        appBundleIdentifier: snapshot.bundleID,
                        appName: snapshot.appName,
                        artworkData: artworkData
                    )
                )
            }

            @Sendable func completeOne(_ update: (inout State) -> Void) {
                let completed: State? = state.withLock { st in
                    update(&st)
                    st.remaining -= 1
                    guard st.remaining == 0, !st.resumed else { return nil }
                    st.resumed = true
                    return st
                }
                if let completed { finish(completed) }
            }

            workerQueue.asyncAfter(deadline: .now() + 0.6) {
                let timedOut = state.withLock { st -> Bool in
                    guard !st.resumed else { return false }
                    st.resumed = true
                    return true
                }
                if timedOut { finish(nil) }
            }

            getInfo(workerQueue) { dict in
                completeOne { $0.info = dict }
            }

            if let playingSym {
                typealias GetPlayingFn = @convention(c) (
                    DispatchQueue, @escaping @Sendable (Bool) -> Void
                ) -> Void
                let getPlaying = unsafeBitCast(playingSym, to: GetPlayingFn.self)
                getPlaying(workerQueue) { playing in
                    completeOne { $0.isPlaying = playing }
                }
            }

            if let clientSym {
                typealias GetClientFn = @convention(c) (
                    DispatchQueue, @escaping @Sendable (AnyObject?) -> Void
                ) -> Void
                let getClient = unsafeBitCast(clientSym, to: GetClientFn.self)
                getClient(workerQueue) { client in
                    func stringProperty(_ name: String, on obj: NSObject?) -> String? {
                        guard let obj else { return nil }
                        let selector = NSSelectorFromString(name)
                        guard obj.responds(to: selector) else { return nil }
                        return obj.perform(selector)?.takeUnretainedValue() as? String
                    }
                    let obj = client as? NSObject
                    let bundle = stringProperty("bundleIdentifier", on: obj)
                    let name = stringProperty("displayName", on: obj)
                    completeOne {
                        $0.bundleID = bundle
                        $0.appName = name
                    }
                }
            }
        }
    }

    nonisolated private static func readFromRunningPlayers() -> NowPlayingTrack? {
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if runningIDs.contains("com.spotify.client"),
            let track = querySpotifyScript()
        {
            return track
        }
        if runningIDs.contains("com.apple.Music"),
            let track = queryAppleMusicScript()
        {
            return track
        }
        return nil
    }

    nonisolated private static func querySpotifyScript() -> NowPlayingTrack? {
        let script = """
            tell application id "com.spotify.client"
                if player state is stopped then return ""
                set st to (player state as string)
                set tName to name of current track
                set tArtist to artist of current track
                set tAlbum to album of current track
                set tDur to (duration of current track) / 1000.0
                set tPos to player position
                return st & "\n" & tName & "\n" & tArtist & "\n" & tAlbum & "\n" & (tDur as string) & "\n" & (tPos as string)
            end tell
            """
        guard let output = runAppleScript(script) else { return nil }
        return parsePlayerLines(output, bundleID: "com.spotify.client", appName: "Spotify")
    }

    nonisolated private static func queryAppleMusicScript() -> NowPlayingTrack? {
        let script = """
            tell application id "com.apple.Music"
                if player state is stopped then return ""
                set st to (player state as string)
                set tName to name of current track
                set tArtist to artist of current track
                set tAlbum to album of current track
                set tDur to duration of current track
                set tPos to player position
                return st & "\n" & tName & "\n" & tArtist & "\n" & tAlbum & "\n" & (tDur as string) & "\n" & (tPos as string)
            end tell
            """
        guard let output = runAppleScript(script) else { return nil }
        return parsePlayerLines(output, bundleID: "com.apple.Music", appName: "Music")
    }

    nonisolated private static func parsePlayerLines(
        _ output: String, bundleID: String, appName: String
    ) -> NowPlayingTrack? {
        let lines = output.components(separatedBy: "\n")
        guard lines.count >= 6 else { return nil }
        let title = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = lines[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let album = lines[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = Double(lines[4].replacingOccurrences(of: ",", with: "."))
        let elapsed = Double(lines[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        let isPlaying = lines[0].localizedCaseInsensitiveContains("playing")
        return NowPlayingTrack(
            title: title,
            artist: artist.isEmpty ? nil : artist,
            album: album.isEmpty ? nil : album,
            duration: (duration ?? 0) > 0 ? duration : nil,
            elapsedTime: max(0, elapsed),
            observedAt: Date(),
            isPlaying: isPlaying,
            appBundleIdentifier: bundleID,
            appName: appName,
            artworkData: nil
        )
    }

    nonisolated private static func runAppleScript(_ source: String) -> String? {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let descriptor = script.executeAndReturnError(&error)
        guard error == nil, let str = descriptor.stringValue, !str.isEmpty else { return nil }
        return str
    }

    @discardableResult
    nonisolated private static func sendMediaRemoteCommand(_ command: UInt32) -> Bool {
        guard let handle = mediaRemoteHandle(),
            let sym = dlsym(handle, "MRMediaRemoteSendCommand")
        else { return false }
        typealias SendFn = @convention(c) (UInt32, AnyObject?) -> Bool
        let send = unsafeBitCast(sym, to: SendFn.self)
        return send(command, nil)
    }

    nonisolated private static func sendAppPlaybackScript(bundleID: String?, action: String) {
        guard let bundleID,
            bundleID == "com.apple.Music" || bundleID == "com.spotify.client"
        else { return }
        let running = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == bundleID
        }
        guard running else { return }
        _ = runAppleScript("tell application id \"\(bundleID)\" to \(action)")
    }

    nonisolated private static func downsampledArtwork(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}
