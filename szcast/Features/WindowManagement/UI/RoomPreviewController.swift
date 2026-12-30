// Adapted from Rooms (MIT): https://github.com/saragordic/rooms/blob/main/LICENSE
import AppKit
import SwiftUI

/// One window-to-be in the preview. The same window keeps the same id, so its card can glide.
struct RoomPreviewCard: Identifiable, Equatable {
    let id: String
    /// AX coordinates, the space the plan resolves in.
    var frame: CGRect
    var appName: String
    var title: String
    var appURL: URL?
}

/// What every display's preview panel draws: the cards back to front, and the palette to avoid.
@MainActor
@Observable
final class RoomPreviewModel {
    var cards: [RoomPreviewCard] = []
    /// The palette's frame in AX space, which a card's icon stays out from under.
    var avoiding: CGRect?
}

/// Owns the preview's panels: one click-through panel per display, just under the palette.
@MainActor
final class RoomPreviewController {
    private let model = RoomPreviewModel()
    private var panels: [RoomPreviewPanel] = []
    private var closingPanels: [RoomPreviewPanel] = []
    private var closingGeneration: UInt64 = 0

    private(set) var roomID: UUID?
    var isShowing: Bool { !panels.isEmpty }

    /// `cards` back to front; `avoiding` is the palette's frame in screen coordinates.
    func show(_ cards: [RoomPreviewCard], roomID: UUID? = nil, avoiding: CGRect?) {
        self.roomID = roomID
        let geometry = AXGeometry(screens: NSScreen.screens)
        model.avoiding = avoiding.map(geometry.flip)
        guard isShowing else {
            model.cards = cards
            open(geometry: geometry)
            return
        }
        let glide = Motion.isEnabled ? Theme.RoomMotion.glide : nil
        withAnimation(glide) { model.cards = cards }
    }

    func bindPickerPreview(to roomID: UUID) {
        if isShowing, self.roomID == nil { self.roomID = roomID }
    }

    /// `settling` is the hold after ↵: the windows move in under the preview, then it fades.
    func hide(settling: Bool = false) {
        roomID = nil
        discardClosingPanels()
        guard isShowing else {
            model.cards = []
            return
        }
        let closing = panels
        panels = []
        guard Motion.isEnabled else {
            for panel in closing {
                panel.cancelFade()
                panel.orderOut(nil)
            }
            model.cards = []
            return
        }
        closingPanels = closing
        let gen = closingGeneration
        var remaining = closing.count
        let duration = settling ? Theme.Duration.roomSettle : Theme.Duration.exit
        for panel in closing {
            panel.fadeOut(duration: duration) { [weak self] in
                guard let self, self.closingGeneration == gen else { return }
                remaining -= 1
                guard remaining == 0 else { return }
                self.closingPanels = []
                if !self.isShowing { self.model.cards = [] }
            }
        }
    }

    private func open(geometry: AXGeometry) {
        discardClosingPanels()
        panels = NSScreen.screens.map { screen in
            let frame = geometry.flip(screen.frame)
            let host = NSHostingView(
                rootView: RoomPreviewView(model: model, origin: frame.origin, size: frame.size)
                    .motionScope())
            // The controller owns the frame; without this the hosting view would size the window.
            host.sizingOptions = []
            let panel = RoomPreviewPanel()
            panel.applyThemeAppearance(Theme.activePreset)
            panel.contentView = host
            panel.setFrame(screen.frame, display: false)
            return panel
        }
        let animate = Motion.isEnabled
        for panel in panels {
            if animate {
                panel.fadeIn(duration: Theme.Duration.roomCardEnter) { panel.orderFrontRegardless() }
            } else {
                panel.orderFrontRegardless()
            }
        }
    }

    private func discardClosingPanels() {
        closingGeneration &+= 1
        for panel in closingPanels {
            panel.cancelFade()
            panel.orderOut(nil)
        }
        closingPanels = []
    }
}

/// Borderless, click-through, never key: the preview is a readout drawn under the palette.
private final class RoomPreviewPanel: NSPanel, ThemeAppearancePanel {
    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .paletteDropGuide
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        applyThemeAppearance(Theme.activePreset)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
