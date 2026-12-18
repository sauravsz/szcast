import AppKit
import Foundation
import ImageIO
import Observation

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
                try? await Task.sleep(for: .seconds(2))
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
        Task.detached(priority: .userInitiated) {
            if !Self.sendMediaRemoteCommand(2) { // kMRTogglePlayPause
                Self.sendMediaRemoteCommand(wasPlaying ? 1 : 0)
            }
            Self.sendAppPlaybackScript(bundleID: bundleID, action: "playpause")
        }
        schedulePostCommandRefresh()
    }

    func nextTrack() {
        let bundleID = currentTrack?.appBundleIdentifier
        Task.detached(priority: .userInitiated) {
            _ = Self.sendMediaRemoteCommand(4) // kMRNextTrack
            Self.sendAppPlaybackScript(bundleID: bundleID, action: "next track")
        }
        schedulePostCommandRefresh()
    }

    func previousTrack() {
        let bundleID = currentTrack?.appBundleIdentifier
        Task.detached(priority: .userInitiated) {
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
        let snapshot = await Task.detached(priority: .utility) {
            Self.fetchSystemNowPlaying()
        }.value
        if snapshot != currentTrack {
            currentTrack = snapshot
        }
    }

    // MARK: - MediaRemote + Player Scripting Fallback

    nonisolated private static func fetchSystemNowPlaying() -> NowPlayingTrack? {
        if let mediaRemote = readFromMediaRemote() {
            return mediaRemote
        }
        return readFromRunningPlayers()
    }

    nonisolated private static func mediaRemoteHandle() -> UnsafeMutableRawPointer? {
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
    }

    nonisolated private static func readFromMediaRemote() -> NowPlayingTrack? {
        guard let handle = mediaRemoteHandle(),
            let infoSym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo")
        else { return nil }

        typealias GetInfoFn = @convention(c) (
            DispatchQueue, @escaping @Sendable ([String: Any]?) -> Void
        ) -> Void
        let getInfo = unsafeBitCast(infoSym, to: GetInfoFn.self)

        final class Box: @unchecked Sendable {
            var info: [String: Any]?
            var isPlaying: Bool?
            var bundleID: String?
            var appName: String?
        }

        let box = Box()
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .utility)

        group.enter()
        getInfo(queue) { dict in
            box.info = dict
            group.leave()
        }

        if let playingSym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") {
            typealias GetPlayingFn = @convention(c) (
                DispatchQueue, @escaping @Sendable (Bool) -> Void
            ) -> Void
            let getPlaying = unsafeBitCast(playingSym, to: GetPlayingFn.self)
            group.enter()
            getPlaying(queue) { playing in
                box.isPlaying = playing
                group.leave()
            }
        }

        if let clientSym = dlsym(handle, "MRMediaRemoteGetNowPlayingClient") {
            typealias GetClientFn = @convention(c) (
                DispatchQueue, @escaping @Sendable (AnyObject?) -> Void
            ) -> Void
            let getClient = unsafeBitCast(clientSym, to: GetClientFn.self)
            group.enter()
            getClient(queue) { client in
                if let obj = client as? NSObject {
                    let bundle = obj.value(forKey: "bundleIdentifier") as? String
                    let name = obj.value(forKey: "displayName") as? String
                    box.bundleID = bundle
                    box.appName = name
                }
                group.leave()
            }
        }

        let waited = group.wait(timeout: .now() + 0.6)
        guard waited == .success, let info = box.info, !info.isEmpty else {
            return nil
        }

        let rawTitle = (info["kMRMediaRemoteNowPlayingInfoTitle"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let title = rawTitle, !title.isEmpty else { return nil }

        let artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (info["kMRMediaRemoteNowPlayingInfoAlbum"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = info["kMRMediaRemoteNowPlayingInfoDuration"] as? TimeInterval
        let elapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? TimeInterval) ?? 0
        let playbackRate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double) ?? 0
        let timestamp = (info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date) ?? Date()
        let isPlaying = box.isPlaying ?? (playbackRate > 0.01)

        var artworkData: Data?
        if let rawData = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data {
            artworkData = downsampledArtwork(rawData)
        }

        return NowPlayingTrack(
            title: title,
            artist: (artist?.isEmpty == false) ? artist : nil,
            album: (album?.isEmpty == false) ? album : nil,
            duration: (duration ?? 0) > 0 ? duration : nil,
            elapsedTime: max(0, elapsed),
            observedAt: timestamp,
            isPlaying: isPlaying,
            appBundleIdentifier: box.bundleID,
            appName: box.appName,
            artworkData: artworkData
        )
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
