import AppKit
import Observation
import SwiftUI

@Observable
@MainActor
private final class MotionState {
    /// Raw user preference; kept separate so toggling Reduce Motion never overwrites it.
    var animationsEnabled = true
    var systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}

/// `AppCore` projects `AppSettings.animationsEnabled` here; global, so no surface can miss it.
@MainActor
enum Motion {
    fileprivate static let state = MotionState()

    static var isEnabled: Bool {
        get { state.animationsEnabled && !state.systemReduceMotion }
        set { state.animationsEnabled = newValue }
    }

    static func refreshDisplayOptions(
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) {
        state.systemReduceMotion = reduceMotion
    }

    /// Zero while motion is off, so AppKit animation groups complete immediately.
    static func duration(_ duration: TimeInterval) -> TimeInterval {
        isEnabled ? duration : 0
    }
}

private struct MotionScopeModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let state = Motion.state
        let disabled = !state.animationsEnabled || state.systemReduceMotion || reduceMotion
        content
            .symbolEffectsRemoved(disabled)
            .transaction { transaction in
                guard !state.animationsEnabled || state.systemReduceMotion || reduceMotion else {
                    return
                }
                transaction.animation = nil
                // Without it, a descendant's `.animation(_:value:)` would insert its own again.
                transaction.disablesAnimations = true
            }
    }
}

extension View {
    /// Every hosting root applies this; observed state keeps toggles live across every surface.
    func motionScope() -> some View {
        modifier(MotionScopeModifier())
    }
}
