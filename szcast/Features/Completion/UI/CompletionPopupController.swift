import AppKit
import SwiftUI

private final class CompletionFloatingPanel: FloatingPanel {
    override init(content: NSView) {
        super.init(content: content)
        isMovableByWindowBackground = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Manages the non-activating floating panel hosting `CompletionPopupView`.
@MainActor
final class CompletionPopupController {
    static let popupHeight: CGFloat = 340

    private unowned let coordinator: CompletionCoordinator
    private var panel: CompletionFloatingPanel?

    init(coordinator: CompletionCoordinator) {
        self.coordinator = coordinator
    }

    isolated deinit {
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    var panelFrame: CGRect {
        panel?.frame ?? .zero
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    func show(
        position: CompletionPopupPosition,
        caretRect: CGRect?,
        appearance: CompletionAppearance,
        showDetail: Bool
    ) {
        let size = targetSize(appearance: appearance, showDetail: showDetail)
        let screen = targetScreen(caretRect: caretRect)
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CompletionPopupPosition.frameForPopup(
            size: size,
            position: position,
            visibleFrame: visibleFrame,
            caretRect: caretRect)

        let activePanel = ensurePanel(size: frame.size)
        activePanel.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        activePanel.setFrame(frame, display: true)
        activePanel.orderFrontRegardless()
    }

    func updateFrameIfVisible(
        showDetail: Bool,
        appearance: CompletionAppearance,
        position: CompletionPopupPosition,
        caretRect: CGRect?
    ) {
        guard let panel, panel.isVisible else { return }
        let size = targetSize(appearance: appearance, showDetail: showDetail)
        let screen = targetScreen(caretRect: caretRect, fallbackPoint: CGPoint(
            x: panel.frame.midX, y: panel.frame.midY))
        let visibleFrame = screen?.visibleFrame ?? panel.screen?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CompletionPopupPosition.frameForPopup(
            size: size,
            position: position,
            visibleFrame: visibleFrame,
            caretRect: caretRect)

        panel.setFrame(frame, display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: frame.size)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func close() {
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    private func ensurePanel(size: CGSize) -> CompletionFloatingPanel {
        if let panel {
            return panel
        }
        let hostingView = NSHostingView(rootView: CompletionPopupView(coordinator: coordinator))
        hostingView.frame = NSRect(origin: .zero, size: size)
        let created = CompletionFloatingPanel(content: hostingView)
        panel = created
        return created
    }

    private func targetSize(appearance: CompletionAppearance, showDetail: Bool) -> CGSize {
        let clamped = appearance.clamped().value
        let width = CGFloat(clamped.popupWidth) + (showDetail ? CGFloat(clamped.detailWidth) + 1 : 0)
        return CGSize(width: width, height: Self.popupHeight)
    }

    private func targetScreen(caretRect: CGRect?, fallbackPoint: CGPoint? = nil) -> NSScreen? {
        let screens = NSScreen.screens
        if let caretRect, caretRect.height > 0 {
            let center = CGPoint(x: caretRect.midX, y: caretRect.midY)
            if let match = screens.first(where: { $0.frame.contains(center) }) {
                return match
            }
        }
        if let fallbackPoint, let match = screens.first(where: { $0.frame.contains(fallbackPoint) }) {
            return match
        }
        let mouse = NSEvent.mouseLocation
        if let match = screens.first(where: { $0.frame.contains(mouse) }) {
            return match
        }
        return NSScreen.main ?? screens.first
    }
}
