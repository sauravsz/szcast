import AppKit
import Carbon.HIToolbox
import Foundation

@main
@MainActor
struct DialogPanelTests {
    private static var failures = 0

    static func main() {
        _ = NSApplication.shared
        testCanBecomeKeyAndInheritedKey()
        testEscapeHandling()
        testReturnAndKeypadEnter()
        testTabHandling()
        testArrowHandling()
        print(failures == 0 ? "DialogPanel tests passed" : "\(failures) tests failed")
        exit(failures == 0 ? 0 : 1)
    }

    private static func makePanel(
        handlesArrowKeys: Bool = false,
        handlesTabKey: Bool = false,
        acceptsLineBreaks: Bool = false
    ) -> (panel: DialogPanel, textView: NSTextView, keys: KeyLog) {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 120))
        textView.isEditable = true
        textView.isSelectable = true
        let scrollView = NSScrollView(frame: textView.frame)
        scrollView.documentView = textView
        let panel = DialogPanel(content: scrollView, cornerRadius: 12)
        panel.handlesArrowKeys = handlesArrowKeys
        panel.handlesTabKey = handlesTabKey
        panel.acceptsLineBreaks = acceptsLineBreaks
        let log = KeyLog()
        panel.onKey = { log.events.append($0) }
        panel.makeFirstResponder(textView)
        return (panel, textView, log)
    }

    private static func keyDown(
        _ characters: String, keyCode: Int, modifiers: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false, in window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: UInt16(keyCode))
            ?? NSEvent()
    }

    private static func testCanBecomeKeyAndInheritedKey() {
        let fixture = makePanel()
        check("DialogPanel becomes key by default", fixture.panel.canBecomeKey)
        InheritedKey.suppress {
            check("DialogPanel refuses key while InheritedKey is suppressed", !fixture.panel.canBecomeKey)
        }
        check("DialogPanel becomes key again after suppress", fixture.panel.canBecomeKey)
    }

    private static func testEscapeHandling() {
        let fixture = makePanel()
        fixture.textView.setMarkedText(
            "あ", selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        fixture.panel.sendEvent(keyDown("\u{1B}", keyCode: kVK_Escape, in: fixture.panel))
        check("Esc ignored during IME marked text", fixture.keys.events.isEmpty)
        fixture.textView.unmarkText()

        fixture.panel.sendEvent(keyDown("\u{1B}", keyCode: kVK_Escape, isARepeat: true, in: fixture.panel))
        check("repeated Esc ignored", fixture.keys.events.isEmpty)

        for mods: NSEvent.ModifierFlags in [[.command], [.option], [.control], [.shift]] {
            fixture.panel.sendEvent(keyDown("\u{1B}", keyCode: kVK_Escape, modifiers: mods, in: fixture.panel))
        }
        check("modified Esc ignored", fixture.keys.events.isEmpty)

        fixture.panel.sendEvent(keyDown("\u{1B}", keyCode: kVK_Escape, in: fixture.panel))
        check("bare Esc emits .cancel", fixture.keys.events == [.cancel])
    }

    private static func testReturnAndKeypadEnter() {
        let single = makePanel(acceptsLineBreaks: false)
        for (label, chars, code) in [("Return", "\r", kVK_Return), ("KeypadEnter", "\u{3}", kVK_ANSI_KeypadEnter)] {
            single.keys.events.removeAll()
            single.textView.string = ""
            single.textView.setMarkedText(
                "あ", selectedRange: NSRange(location: 1, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            single.panel.sendEvent(keyDown(chars, keyCode: code, in: single.panel))
            check("single-line \(label) ignored during IME marked text", single.keys.events.isEmpty)
            single.textView.unmarkText()

            single.panel.sendEvent(keyDown(chars, keyCode: code, isARepeat: true, in: single.panel))
            check("single-line repeated \(label) ignored", single.keys.events.isEmpty)

            for mods: NSEvent.ModifierFlags in [[.command], [.option], [.control], [.shift]] {
                single.panel.sendEvent(keyDown(chars, keyCode: code, modifiers: mods, in: single.panel))
            }
            check("single-line modified \(label) does not confirm", single.keys.events.isEmpty)

            single.panel.sendEvent(keyDown(chars, keyCode: code, in: single.panel))
            check("single-line bare \(label) confirms", single.keys.events == [.confirm])
        }

        let multi = makePanel(acceptsLineBreaks: true)
        for (label, chars, code) in [("Return", "\r", kVK_Return), ("KeypadEnter", "\u{3}", kVK_ANSI_KeypadEnter)] {
            multi.keys.events.removeAll()
            multi.textView.string = ""
            multi.textView.setMarkedText(
                "あ", selectedRange: NSRange(location: 1, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            multi.panel.sendEvent(keyDown(chars, keyCode: code, modifiers: [.command], in: multi.panel))
            check("multi-line ⌘\(label) ignored during IME marked text", multi.keys.events.isEmpty)
            multi.textView.unmarkText()

            multi.textView.string = "a"
            multi.textView.setSelectedRange(NSRange(location: 1, length: 0))
            multi.panel.sendEvent(keyDown(chars, keyCode: code, in: multi.panel))
            check(
                "multi-line bare \(label) passes through to text view",
                multi.keys.events.isEmpty && multi.textView.string == "a\n")

            for mods: NSEvent.ModifierFlags in [[.shift], [.option], [.control], [.command, .shift]] {
                multi.panel.sendEvent(keyDown(chars, keyCode: code, modifiers: mods, in: multi.panel))
            }
            check("multi-line non-exact-⌘ \(label) does not confirm", multi.keys.events.isEmpty)

            let beforeRepeat = multi.textView.string
            multi.panel.sendEvent(
                keyDown(chars, keyCode: code, modifiers: [.command], isARepeat: true, in: multi.panel))
            check(
                "multi-line repeated ⌘\(label) is consumed without confirming",
                multi.keys.events.isEmpty && multi.textView.string == beforeRepeat)

            multi.panel.sendEvent(keyDown(chars, keyCode: code, modifiers: [.command], in: multi.panel))
            check("multi-line exact ⌘\(label) confirms", multi.keys.events == [.confirm])
        }
    }

    private static func testTabHandling() {
        let off = makePanel(handlesTabKey: false)
        off.panel.sendEvent(keyDown("\t", keyCode: kVK_Tab, in: off.panel))
        off.panel.sendEvent(keyDown("\t", keyCode: kVK_Tab, modifiers: [.shift], in: off.panel))
        check("Tab ignored when handlesTabKey is false", off.keys.events.isEmpty)

        let on = makePanel(handlesTabKey: true)
        on.textView.setMarkedText(
            "あ", selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        on.panel.sendEvent(keyDown("\t", keyCode: kVK_Tab, in: on.panel))
        check("Tab ignored during IME marked text", on.keys.events.isEmpty)
        on.textView.unmarkText()

        for mods: NSEvent.ModifierFlags in [[.command], [.option], [.control], [.command, .shift]] {
            on.panel.sendEvent(keyDown("\t", keyCode: kVK_Tab, modifiers: mods, in: on.panel))
        }
        check("modified Tab ignored", on.keys.events.isEmpty)

        on.panel.sendEvent(keyDown("\t", keyCode: kVK_Tab, in: on.panel))
        on.panel.sendEvent(keyDown("\t", keyCode: kVK_Tab, modifiers: [.shift], in: on.panel))
        check("bare Tab and ⇧Tab emit .tab and .backtab", on.keys.events == [.tab, .backtab])
    }

    private static func testArrowHandling() {
        let off = makePanel(handlesArrowKeys: false)
        for code in [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow] {
            off.panel.sendEvent(keyDown("", keyCode: code, in: off.panel))
        }
        check("arrows ignored when handlesArrowKeys is false", off.keys.events.isEmpty)

        let on = makePanel(handlesArrowKeys: true)
        for code in [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow] {
            on.textView.setMarkedText(
                "あ", selectedRange: NSRange(location: 1, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            on.panel.sendEvent(keyDown("", keyCode: code, in: on.panel))
        }
        check("arrows ignored during IME marked text", on.keys.events.isEmpty)
        on.textView.unmarkText()
        on.keys.events.removeAll()

        let modified: [(Int, NSEvent.ModifierFlags)] = [
            (kVK_LeftArrow, [.command]),
            (kVK_RightArrow, [.command]),
            (kVK_LeftArrow, [.option]),
            (kVK_LeftArrow, [.shift]),
            (kVK_UpArrow, [.control]),
            (kVK_DownArrow, [.shift])
        ]
        for (code, mods) in modified {
            on.panel.sendEvent(keyDown("", keyCode: code, modifiers: mods, in: on.panel))
        }
        check("modified arrows pass through without firing", on.keys.events.isEmpty)
        on.keys.events.removeAll()

        on.panel.sendEvent(keyDown("", keyCode: kVK_LeftArrow, in: on.panel))
        on.panel.sendEvent(keyDown("", keyCode: kVK_DownArrow, in: on.panel))
        on.panel.sendEvent(keyDown("", keyCode: kVK_RightArrow, in: on.panel))
        on.panel.sendEvent(keyDown("", keyCode: kVK_UpArrow, in: on.panel))
        check(
            "bare arrows emit decrement/decrement/increment/increment",
            on.keys.events == [.decrement, .decrement, .increment, .increment])
    }

    private static func check(_ message: String, _ condition: @autoclosure () -> Bool) {
        guard condition() else {
            failures += 1
            print("FAIL: \(message)")
            return
        }
    }
}

private final class KeyLog {
    var events: [DialogPanel.Key] = []
}
