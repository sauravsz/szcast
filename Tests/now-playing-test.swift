import Foundation

@main
@MainActor
struct NowPlayingTests {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        interpolatedPositionAdvancesWhilePlayingAndClampsToDuration()
        interpolatedPositionStaysPausedWhenPaused()
        interpolatedPositionNeverGoesNegative()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func interpolatedPositionAdvancesWhilePlayingAndClampsToDuration() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let track = NowPlayingTrack(
            title: "Midnight City",
            artist: "M83",
            album: nil,
            duration: 240,
            elapsedTime: 100,
            observedAt: t0,
            isPlaying: true,
            appBundleIdentifier: "com.apple.Music",
            appName: "Music",
            artworkData: nil)

        expect(track.interpolatedPosition(at: t0) == 100, "Position at observedAt equals elapsedTime")
        expect(track.interpolatedPosition(at: t0.addingTimeInterval(15)) == 115, "Advances by delta when playing")
        expect(track.interpolatedPosition(at: t0.addingTimeInterval(500)) == 240, "Clamps at track duration")
    }

    static func interpolatedPositionStaysPausedWhenPaused() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let track = NowPlayingTrack(
            title: "Track",
            artist: nil,
            album: nil,
            duration: 180,
            elapsedTime: 42,
            observedAt: t0,
            isPlaying: false,
            appBundleIdentifier: nil,
            appName: nil,
            artworkData: nil)

        expect(track.interpolatedPosition(at: t0.addingTimeInterval(60)) == 42, "Remains frozen while paused")
    }

    static func interpolatedPositionNeverGoesNegative() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let track = NowPlayingTrack(
            title: "Track",
            artist: nil,
            album: nil,
            duration: nil,
            elapsedTime: -5,
            observedAt: t0,
            isPlaying: false,
            appBundleIdentifier: nil,
            appName: nil,
            artworkData: nil)

        expect(track.interpolatedPosition(at: t0) == 0, "Negative elapsed clamps cleanly to 0")
    }
}
