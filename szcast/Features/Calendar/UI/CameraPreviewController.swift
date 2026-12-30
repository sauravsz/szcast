import AppKit
import SwiftUI

/// Owns the check-yourself panel: one at a time, and the camera stops with it.
@MainActor
final class CameraPreviewController {
    private let session = CameraSession()
    private var panel: CameraPanel?
    private var continuation: CheckedContinuation<Bool, Never>?
    /// Held across the camera warm-up too, so a chord repeating into it cannot stack previews.
    private var presenting = false
    private var presentationID: UInt64 = 0

    /// The camera settles first: a panel over a starting session shows a black stage.
    func present(meeting: MeetingEvent, now: Date) async -> Bool {
        guard !presenting else { return false }
        presenting = true
        presentationID &+= 1
        let id = presentationID
        defer {
            if self.presentationID == id { presenting = false }
        }
        let feed = await session.start()
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            show(meeting: meeting, now: now, feed: feed)
        }
    }

    private func show(meeting: MeetingEvent, now: Date, feed: CameraSession.Feed) {
        let view = CameraPreviewView(
            meeting: meeting, now: now, feed: feed,
            onJoin: { [weak self] in self?.finish(true) },
            onCancel: { [weak self] in self?.finish(false) })
        let preset = Theme.activePreset
        let hosting = NSHostingView(
            rootView: view
                .environment(\.paletteThemePreset, preset)
                .environment(\.themeTokens, ThemeTokens.tokens(for: preset))
                .preferredColorScheme(ThemeAppearancePolicy.colorScheme(for: preset))
                .motionScope())
        hosting.setFrameSize(hosting.fittingSize)
        let panel = CameraPanel(content: hosting)
        panel.applyThemeAppearance(preset)
        panel.onAction = { [weak self] action in self?.finish(action == .primary) }
        self.panel = panel
        panel.centerOnCursorScreen()
        // Non-activating like the palette: key focus without pulling the user out of their app.
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    private func finish(_ taken: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        let closing = panel
        panel = nil
        let closingID = presentationID
        closing?.onAction = nil
        presenting = false
        continuation.resume(returning: taken)
        // The camera goes with the panel, not before it: tearing it down mid-close blanks the feed.
        guard let closing else {
            if self.presentationID == closingID { session.stop() }
            return
        }
        closing.orderOutAnimated { [weak self] in
            // Unless a preview raised inside the close already owns the camera.
            guard let self, self.presentationID == closingID else { return }
            session.stop()
        }
    }
}
