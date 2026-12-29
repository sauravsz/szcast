import AppKit
import Carbon.HIToolbox

/// Keys go through `sendEvent`, so ↵, ⌘C and Esc need no focused subview to reach the panel.
final class QuickActionPanel: FloatingPanel {
    enum Key {
        case replace
        case copy
        case cancel
        case pin
    }

    var onKey: ((Key) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown, let onKey else {
            super.sendEvent(event)
            return
        }
        if event.modifierFlags.contains(.command) {
            switch Int(event.keyCode) {
            case kVK_ANSI_C:
                onKey(.copy)
                return
            case kVK_ANSI_P:
                onKey(.pin)
                return
            case kVK_Return, kVK_ANSI_KeypadEnter:
                onKey(.replace)
                return
            default:
                super.sendEvent(event)
                return
            }
        }
        switch Int(event.keyCode) {
        case kVK_Escape:
            onKey(.cancel)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            onKey(.replace)
        default:
            super.sendEvent(event)
        }
    }
}
