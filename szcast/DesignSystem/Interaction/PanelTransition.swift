import AppKit
import SwiftUI

// How a borderless surface arrives and leaves.

extension NSWindow {
    /// Fades the whole window, shadow included; `order` runs while still invisible.
    func fadeIn(duration: TimeInterval, order: () -> Void) {
        let state = transitionState(for: self)
        state.activeOrderOut?.cancel()
        state.fadeGeneration &+= 1
        let token = state.fadeGeneration
        alphaValue = 0
        order()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.duration(duration)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        } completionHandler: { [weak self] in
            // AppKit runs the handler on the main thread; the parameter just isn't typed for it.
            MainActor.assumeIsolated {
                guard let self,
                    transitionStates.object(forKey: self)?.fadeGeneration == token
                else { return }
                // The shadow is cached from the frame it was first drawn at, scaled down.
                self.invalidateShadow()
            }
        }
    }

    /// Safe to interrupt — the handler checks generation and opacity — and `done` runs off screen.
    func fadeOut(duration: TimeInterval, done: (@MainActor () -> Void)? = nil) {
        let state = transitionState(for: self)
        state.activeOrderOut?.cancel()
        state.fadeGeneration &+= 1
        let token = state.fadeGeneration
        let effectiveDuration = Motion.duration(duration)
        guard effectiveDuration > 0 else {
            alphaValue = 0
            orderOut(nil)
            done?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = effectiveDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                    transitionStates.object(forKey: self)?.fadeGeneration == token,
                    self.alphaValue == 0
                else { return }
                self.orderOut(nil)
                done?()
            }
        }
    }

    func cancelFade() {
        let state = transitionState(for: self)
        state.activeOrderOut?.cancel()
        state.fadeGeneration &+= 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().alphaValue = 1
        }
    }

    /// AppKit's close animation keeps drawing the window after `orderOut`; `done` runs once it ends.
    func orderOutAnimated(then done: @escaping @MainActor () -> Void) {
        let state = transitionState(for: self)
        state.activeOrderOut?.cancel()
        state.fadeGeneration &+= 1
        let animates = animationBehavior != .none && occlusionState.contains(.visible)
        orderOut(nil)
        guard animates else {
            done()
            return
        }
        let completion = OrderOutCompletion(state: state, done: done)
        state.activeOrderOut = completion
        completion.arm(for: self)
    }
}

@MainActor
private final class WindowTransitionState {
    var fadeGeneration: UInt64 = 0
    var activeOrderOut: OrderOutCompletion?
}

@MainActor
private let transitionStates = NSMapTable<NSWindow, WindowTransitionState>.weakToStrongObjects()

@MainActor
private func transitionState(for window: NSWindow) -> WindowTransitionState {
    if let existing = transitionStates.object(forKey: window) {
        return existing
    }
    let state = WindowTransitionState()
    transitionStates.setObject(state, forKey: window)
    return state
}

@MainActor
private final class OrderOutCompletion {
    /// Longer than any close animation AppKit runs, so a missed notification still finishes.
    private static let bound = Duration.seconds(1)

    private weak var state: WindowTransitionState?
    private var done: (@MainActor () -> Void)?
    private var observer: NotificationToken?
    private var timeout: Task<Void, Never>?

    init(state: WindowTransitionState, done: @escaping @MainActor () -> Void) {
        self.state = state
        self.done = done
    }

    func arm(for window: NSWindow) {
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [self, weak window] _ in
            MainActor.assumeIsolated {
                guard window?.occlusionState.contains(.visible) != true else { return }
                finish()
            }
        }
        observer = NotificationToken(token, center: .default)
        timeout = Task { [self] in
            try? await Task.sleep(for: Self.bound)
            guard !Task.isCancelled else { return }
            finish()
        }
    }

    func cancel() {
        clear()
    }

    private func finish() {
        guard let done = clear() else { return }
        done()
    }

    @discardableResult
    private func clear() -> (@MainActor () -> Void)? {
        let pending = done
        done = nil
        observer = nil
        timeout?.cancel()
        timeout = nil
        if state?.activeOrderOut === self {
            state?.activeOrderOut = nil
        }
        return pending
    }
}

extension View {
    /// Scales up as the window fades in, inside the measured frame, so nothing clips.
    func panelEntrance() -> some View {
        modifier(PanelEntrance())
    }
}

private struct PanelEntrance: ViewModifier {
    @State private var appeared = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(appeared ? 1 : Self.entryScale)
            .onAppear {
                if Motion.isEnabled {
                    withAnimation(.easeOut(duration: Theme.Duration.enter)) { appeared = true }
                } else {
                    appeared = true
                }
            }
    }

    private static let entryScale: CGFloat = 0.94
}
