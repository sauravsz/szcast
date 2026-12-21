import AppKit
import SwiftUI

/// `AppCore` projects `AppSettings.animationsEnabled` here; global, so no surface can miss it.
@MainActor
enum Motion {
    /// Raw user preference; kept separate so toggling Reduce Motion never overwrites it.
    private static var animationsEnabled = true

    static var isEnabled: Bool {
        get { animationsEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        set { animationsEnabled = newValue }
    }

    /// Zero while animations are off or Reduce Motion is on, so an AppKit animation group lands at once.
    static func duration(_ duration: TimeInterval) -> TimeInterval {
        isEnabled ? duration : 0
    }
}

extension View {
    /// Every hosting root applies this; the flags are read per transaction, so a toggle lands live.
    func motionScope() -> some View {
        transaction { transaction in
            guard !Motion.isEnabled else { return }
            transaction.animation = nil
            // Without it, a descendant's `.animation(_:value:)` would insert its own again.
            transaction.disablesAnimations = true
        }
    }
}
