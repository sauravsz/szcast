import AppKit
import Carbon.HIToolbox

/// One dialog's panel; keys go through `sendEvent`, so Esc/↵ need no focused subview.
final class DialogPanel: NSPanel, AnimatedPanel, ThemeAppearancePanel {
    /// What the panel saw, not what it means: how far a step moves is the caller's business.
    enum Key {
        case cancel
        case confirm
        case increment
        case decrement
        case tab
        case backtab
    }

    var onKey: ((Key) -> Void)?
    /// Arrows are a control's keys, not the panel's; a text field needs them for its caret.
    var handlesArrowKeys = false
    var handlesTabKey = false
    var acceptsLineBreaks = false

    init(content: NSView, cornerRadius: CGFloat) {
        super.init(
            contentRect: NSRect(origin: .zero, size: content.frame.size),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .dialog
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        followMotion()
        applyThemeAppearance(Theme.activePreset)
        isReleasedWhenClosed = false
        content.wantsLayer = true
        content.layer?.cornerRadius = cornerRadius
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        contentView = content
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown, let onKey else {
            super.sendEvent(event)
            return
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let hasMarkedText = (firstResponder as? NSTextView)?.hasMarkedText() == true
        switch Int(event.keyCode) {
        case kVK_Escape where !hasMarkedText && !event.isARepeat && mods.isEmpty:
            onKey(.cancel)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if returnBelongsToText(event, mods: mods, hasMarkedText: hasMarkedText) {
                super.sendEvent(event)
            } else if !event.isARepeat {
                onKey(.confirm)
            }
        case kVK_Tab where handlesTabKey && !hasMarkedText && (mods.isEmpty || mods == .shift):
            onKey(mods == .shift ? .backtab : .tab)
        case kVK_LeftArrow where handlesArrowKeys && !hasMarkedText && mods.isEmpty,
            kVK_DownArrow where handlesArrowKeys && !hasMarkedText && mods.isEmpty:
            onKey(.decrement)
        case kVK_RightArrow where handlesArrowKeys && !hasMarkedText && mods.isEmpty,
            kVK_UpArrow where handlesArrowKeys && !hasMarkedText && mods.isEmpty:
            onKey(.increment)
        default:
            super.sendEvent(event)
        }
    }

    /// An input method commits its marked text on ↵, so that press is never a confirm.
    private func returnBelongsToText(
        _ event: NSEvent, mods: NSEvent.ModifierFlags, hasMarkedText: Bool
    ) -> Bool {
        hasMarkedText
            || (acceptsLineBreaks && mods != .command)
            || (!acceptsLineBreaks && !mods.isEmpty)
    }

    override var canBecomeKey: Bool { !InheritedKey.isRefused }
    override var canBecomeMain: Bool { false }

    func focusFirstTextField() {
        // SwiftUI builds its text fields on first layout, which may not have run by turning key.
        contentView?.layoutSubtreeIfNeeded()
        guard let field = contentView.flatMap(Self.firstTextField(in:)) else { return }
        makeFirstResponder(field)
    }

    private static func firstTextField(in view: NSView) -> NSView? {
        if let field = view as? NSTextField, field.isEditable { return field }
        if let text = view as? NSTextView, text.isEditable { return text }
        return view.subviews.lazy.compactMap(firstTextField(in:)).first
    }
}
