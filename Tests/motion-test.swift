import AppKit
import Foundation

@main
@MainActor
struct MotionTests {
    private static var failures = 0

    static func main() {
        _ = NSApplication.shared
        testMotionStateAndDuration()
        testFadeOutDisabledCompletesSynchronously()
        testFadeInInterruptsFadeOut()
        testCancelFadePreventsFadeOutCompletion()
        testOrderOutAnimatedNoAnimationRunsSynchronously()
        testOrderOutAnimatedCancellation()
        Motion.isEnabled = true
        Motion.refreshDisplayOptions()
        print(failures == 0 ? "Motion tests passed" : "\(failures) tests failed")
        exit(failures == 0 ? 0 : 1)
    }

    private static func makeWindow(
        frame: NSRect = NSRect(x: 100, y: 100, width: 100, height: 80),
        animationBehavior: NSWindow.AnimationBehavior = .none
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.animationBehavior = animationBehavior
        return window
    }

    private static func pump(for duration: TimeInterval) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private static func testMotionStateAndDuration() {
        Motion.isEnabled = true
        Motion.refreshDisplayOptions(reduceMotion: false)
        check("enabled Motion reports isEnabled == true", Motion.isEnabled)
        check("enabled Motion preserves duration", Motion.duration(0.25) == 0.25)

        Motion.isEnabled = false
        check("disabled Motion reports isEnabled == false", !Motion.isEnabled)
        check("disabled Motion zeroes duration", Motion.duration(0.25) == 0)

        Motion.isEnabled = true
        Motion.refreshDisplayOptions(reduceMotion: true)
        check("reduceMotion disables Motion.isEnabled", !Motion.isEnabled)
        check("reduceMotion zeroes duration", Motion.duration(0.25) == 0)

        Motion.refreshDisplayOptions(reduceMotion: false)
        check("clearing reduceMotion restores enabled preference", Motion.isEnabled)
        check("clearing reduceMotion restores duration", Motion.duration(0.25) == 0.25)

        Motion.refreshDisplayOptions(reduceMotion: true)
        Motion.isEnabled = false
        Motion.refreshDisplayOptions(reduceMotion: false)
        check("clearing reduceMotion keeps explicit disabled preference", !Motion.isEnabled)
    }

    private static func testFadeOutDisabledCompletesSynchronously() {
        Motion.isEnabled = false
        Motion.refreshDisplayOptions(reduceMotion: false)
        let window = makeWindow()
        window.alphaValue = 1
        window.orderFrontRegardless()
        check("window visible before disabled fadeOut", window.isVisible)

        var doneCount = 0
        window.fadeOut(duration: 0.2) { doneCount += 1 }
        check("disabled fadeOut completes synchronously", doneCount == 1)
        check("disabled fadeOut orders out immediately", !window.isVisible)
        check("disabled fadeOut sets alpha to 0", window.alphaValue == 0)
    }

    private static func testFadeInInterruptsFadeOut() {
        Motion.isEnabled = true
        Motion.refreshDisplayOptions(reduceMotion: false)
        let window = makeWindow()
        window.alphaValue = 1
        window.orderFrontRegardless()

        var staleDone = 0
        window.fadeOut(duration: 0.12) { staleDone += 1 }
        window.fadeIn(duration: 0.04) { window.orderFrontRegardless() }
        pump(for: 0.24)

        check("fadeIn prevents stale fadeOut completion", staleDone == 0)
        check("fadeIn keeps window visible", window.isVisible)
        check("fadeIn restores alpha to 1", window.alphaValue == 1)
        window.orderOut(nil)
    }

    private static func testCancelFadePreventsFadeOutCompletion() {
        Motion.isEnabled = true
        Motion.refreshDisplayOptions(reduceMotion: false)
        let window = makeWindow()
        window.alphaValue = 1
        window.orderFrontRegardless()

        var doneCount = 0
        window.fadeOut(duration: 0.12) { doneCount += 1 }
        window.cancelFade()
        pump(for: 0.24)

        check("cancelFade prevents pending fadeOut completion", doneCount == 0)
        check("cancelFade keeps window visible", window.isVisible)
        check("cancelFade restores alpha to 1", window.alphaValue == 1)
        window.orderOut(nil)
    }

    private static func testOrderOutAnimatedNoAnimationRunsSynchronously() {
        let window = makeWindow(animationBehavior: .none)
        window.orderFrontRegardless()
        var doneCount = 0
        window.orderOutAnimated { doneCount += 1 }
        check("orderOutAnimated with .none runs done synchronously", doneCount == 1)
        check("orderOutAnimated with .none orders out window", !window.isVisible)
    }

    private static func testOrderOutAnimatedCancellation() {
        let first = makeWindow(animationBehavior: .utilityWindow)
        first.orderFrontRegardless()
        pump(for: 0.05)
        guard first.occlusionState.contains(.visible) else {
            first.orderOut(nil)
            return
        }

        var replacedDone = 0
        var replacementDone = 0
        first.orderOutAnimated { replacedDone += 1 }
        first.orderOutAnimated { replacementDone += 1 }
        pump(for: 1.1)
        check("re-calling orderOutAnimated cancels prior completion", replacedDone == 0)
        check("replacement orderOutAnimated fires once", replacementDone == 1)

        let second = makeWindow(animationBehavior: .utilityWindow)
        second.orderFrontRegardless()
        pump(for: 0.05)
        if second.occlusionState.contains(.visible) {
            var fadeCancelledDone = 0
            second.orderOutAnimated { fadeCancelledDone += 1 }
            second.fadeIn(duration: 0.02) { second.orderFrontRegardless() }
            pump(for: 1.1)
            check("fadeIn cancels pending orderOutAnimated completion", fadeCancelledDone == 0)
            second.orderOut(nil)
        }

        let third = makeWindow(animationBehavior: .utilityWindow)
        third.orderFrontRegardless()
        pump(for: 0.05)
        if third.occlusionState.contains(.visible) {
            var cancelFadeDone = 0
            third.orderOutAnimated { cancelFadeDone += 1 }
            third.cancelFade()
            pump(for: 1.1)
            check("cancelFade cancels pending orderOutAnimated completion", cancelFadeDone == 0)
            third.orderOut(nil)
        }
    }

    private static func check(_ message: String, _ condition: @autoclosure () -> Bool) {
        guard condition() else {
            failures += 1
            print("FAIL: \(message)")
            return
        }
    }
}
