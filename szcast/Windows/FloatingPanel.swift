import AppKit

/// Borderless, non-activating floating panel configured for transient overlay surfaces.
class FloatingPanel: NSPanel, AnimatedPanel, ThemeAppearancePanel {
    init(content: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: content.frame.size),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        // Above normal windows, below dialogs: confirmations and failure reports stay on top.
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        followMotion()
        applyThemeAppearance(Theme.activePreset)
        isReleasedWhenClosed = false
        isRestorable = false
        contentView = content
    }

    override var canBecomeKey: Bool { !InheritedKey.isRefused }
    override var canBecomeMain: Bool { false }
}
