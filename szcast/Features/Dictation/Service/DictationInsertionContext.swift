import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox

@MainActor
enum DictationInsertionContext {
    struct WakeSnapshot {
        let isSecure: Bool
        let selectedText: String?
        let caretRect: CGRect?
    }

    private static let terminalEmulatorBundleIDs: Set<String> = [
        "com.googlecode.iterm2",
        "com.apple.terminal",
        "com.mitchellh.ghostty",
        "dev.warp.warp-stable",
        "org.alacritty",
        "co.zeit.hyper",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm"
    ]

    private static let editableAXRoles: Set<String> = [
        "AXTextArea",
        "AXTextField",
        "AXSearchField",
        "AXComboBox"
    ]

    /// Strips control characters (including NUL `\0`) while optionally keeping `\n`, `\r`, and `\t`.
    static func stripControlCharacters(_ text: String, preserveNewlinesAndTabs: Bool = true) -> String {
        let hasDisallowed = text.unicodeScalars.contains { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return false }
            if preserveNewlinesAndTabs, scalar == "\n" || scalar == "\r" || scalar == "\t" {
                return false
            }
            return true
        }
        guard hasDisallowed else { return text }
        let filtered = text.unicodeScalars.filter { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return true }
            return preserveNewlinesAndTabs && (scalar == "\n" || scalar == "\r" || scalar == "\t")
        }
        return String(String.UnicodeScalarView(filtered))
    }

    /// True for terminal emulators where scrollback selections are non-editable and must not trigger Command Mode.
    static func isTerminalEmulator(_ bundleID: String?) -> Bool {
        guard let lower = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !lower.isEmpty
        else { return false }
        return terminalEmulatorBundleIDs.contains(lower)
    }

    /// True only when an external AX element represents an editable text control rather than read-only or web content.
    static func isCommandModeEditableElement(_ element: AXUIElement) -> Bool {
        if isSecureAXElement(element) {
            return false
        }

        var enabledRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
           let enabled = (enabledRef as? NSNumber)?.boolValue,
           !enabled {
            return false
        }

        var editableAttrRef: CFTypeRef?
        let hasEditable = AXUIElementCopyAttributeValue(
            element,
            "AXEditable" as CFString,
            &editableAttrRef
        ) == .success
        let explicitEditable = hasEditable ? (editableAttrRef as? NSNumber)?.boolValue : nil
        if explicitEditable == false {
            return false
        }

        var roleRef: CFTypeRef?
        let role = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success
            ? (roleRef as? String)
            : nil
        if role == "AXStaticText" {
            return false
        }

        var selectedSettable = DarwinBoolean(false)
        let selectedStatus = AXUIElementIsAttributeSettable(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectedSettable
        )
        var valueSettable = DarwinBoolean(false)
        let valueStatus = AXUIElementIsAttributeSettable(
            element,
            kAXValueAttribute as CFString,
            &valueSettable
        )
        let canSetSelected = selectedStatus == .success && selectedSettable.boolValue
        let canSetValue = valueStatus == .success && valueSettable.boolValue

        if role == "AXWebArea" {
            return canSetSelected || canSetValue || explicitEditable == true
        }
        if canSetSelected || canSetValue || explicitEditable == true {
            return true
        }
        if let role, editableAXRoles.contains(role) {
            let explicitlyReadOnly = (valueStatus == .success && !valueSettable.boolValue)
                || (selectedStatus == .success && !selectedSettable.boolValue)
            return !explicitlyReadOnly
        }
        return false
    }

    /// Reads security, optional Command Mode selection, and optional caret bounds in a single focused-element IPC lookup.
    static func readWakeSnapshot(
        in target: InjectionTarget?,
        includeSelectedText: Bool,
        includeCaretRect: Bool
    ) -> WakeSnapshot {
        if let editor = target?.ownEditor {
            let selected = (includeSelectedText && editor.isEditable) ? readSelectedText(from: editor) : nil
            return WakeSnapshot(isSecure: false, selectedText: selected, caretRect: nil)
        }
        if IsSecureEventInputEnabled() {
            return WakeSnapshot(isSecure: true, selectedText: nil, caretRect: nil)
        }
        guard Permissions.isAccessibilityTrusted(),
              let app = target?.externalApp,
              let element = AccessibilityText.focusedElement(in: app)
        else {
            return WakeSnapshot(isSecure: false, selectedText: nil, caretRect: nil)
        }
        if isSecureAXElement(element) {
            return WakeSnapshot(isSecure: true, selectedText: nil, caretRect: nil)
        }

        var selectedRangeCache: (range: CFRange, computed: Bool) = (CFRange(), false)
        var hasValidRange = false
        func resolveSelectedRange() -> CFRange? {
            if !selectedRangeCache.computed {
                selectedRangeCache.computed = true
                var selectedRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRef) == .success,
                   let selectedRef, CFGetTypeID(selectedRef) == AXValueGetTypeID() {
                    var cfRange = CFRange()
                    if AXValueGetValue(unsafeDowncast(selectedRef, to: AXValue.self), .cfRange, &cfRange) {
                        selectedRangeCache.range = cfRange
                        hasValidRange = true
                    }
                }
            }
            return hasValidRange ? selectedRangeCache.range : nil
        }

        let allowCommandModeSelection = includeSelectedText
            && !isTerminalEmulator(app.bundleIdentifier)
            && !isTerminalEmulator(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            && isCommandModeEditableElement(element)

        var selectedText: String?
        if allowCommandModeSelection {
            var selectedVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedVal) == .success,
               let text = selectedVal as? String {
                let trimmed = stripControlCharacters(text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { selectedText = trimmed }
            }
            if selectedText == nil, let cfRange = resolveSelectedRange(), cfRange.length > 0 {
                var valueRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
                   let fullText = valueRef as? String,
                   let subrange = Range(NSRange(location: cfRange.location, length: cfRange.length), in: fullText) {
                    let trimmed = stripControlCharacters(String(fullText[subrange]))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { selectedText = trimmed }
                }
            }
        }

        var caretRect: CGRect?
        if includeCaretRect, let cfRange = resolveSelectedRange() {
            caretRect = readCaretRect(for: element, rangeLocation: cfRange.location)
        }

        return WakeSnapshot(isSecure: false, selectedText: selectedText, caretRect: caretRect)
    }

    private static func isSecureAXElement(_ element: AXUIElement) -> Bool {
        var subroleVal: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleVal) == .success
            && (subroleVal as? String) == kAXSecureTextFieldSubrole
    }

    private static func readSelectedText(from editor: any InjectableTextView) -> String? {
        let range = editor.selectedRange()
        guard range.length > 0, let str = Range(range, in: editor.string) else { return nil }
        let sel = stripControlCharacters(String(editor.string[str])).trimmingCharacters(in: .whitespacesAndNewlines)
        return sel.isEmpty ? nil : sel
    }

    private static func readCaretRect(for element: AXUIElement, rangeLocation: Int) -> CGRect? {
        var probeRange = CFRange(location: rangeLocation, length: 0)
        guard let probeVal = AXValueCreate(.cfRange, &probeRange) else { return nil }

        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            probeVal,
            &boundsRef
        ) == .success,
              let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID()
        else { return nil }
        var quartzRect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(boundsRef, to: AXValue.self), .cgRect, &quartzRect),
              quartzRect.height > 0
        else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 1080
        return cocoaRect(fromQuartzAXRect: quartzRect, primaryScreenHeight: primaryHeight)
    }

    /// Returns true when macOS Secure Input is active or the focused AX element is a password field.
    static func isFocusedFieldSecure(in target: InjectionTarget?) -> Bool {
        if target?.ownEditor != nil { return false }
        if IsSecureEventInputEnabled() { return true }
        guard Permissions.isAccessibilityTrusted(),
              let app = target?.externalApp,
              let element = AccessibilityText.focusedElement(in: app)
        else { return false }
        return isSecureAXElement(element)
    }

    static func read(in target: InjectionTarget?) -> DictationTextFormatter.Context? {
        if let editor = target?.ownEditor {
            return context(editor.string, range: editor.selectedRange())
        }
        guard let app = target?.externalApp else { return nil }
        guard let element = AccessibilityText.focusedElement(in: app) else { return nil }
        var value: CFTypeRef?
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
            let text = value as? String,
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &selected) == .success,
            let selected, CFGetTypeID(selected) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeDowncast(selected, to: AXValue.self), .cfRange, &range)
        else { return nil }
        return context(text, range: NSRange(location: range.location, length: range.length))
    }

    /// Reads currently selected text in the focused element or editor for Command Mode rewrite.
    static func readSelectedText(in target: InjectionTarget?) -> String? {
        if let editor = target?.ownEditor {
            return readSelectedText(from: editor)
        }
        guard let app = target?.externalApp else { return nil }
        guard let element = AccessibilityText.focusedElement(in: app) else { return nil }

        // 1. Direct selected text attribute
        var selectedVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedVal) == .success,
           let text = selectedVal as? String {
            let trimmed = stripControlCharacters(text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        // 2. Selection range within value attribute
        var value: CFTypeRef?
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
            let text = value as? String,
            AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selected) == .success,
            let selected, CFGetTypeID(selected) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeDowncast(selected, to: AXValue.self), .cfRange, &range), range.length > 0,
            let subrange = Range(NSRange(location: range.location, length: range.length), in: text)
        else { return nil }
        let trimmed = stripControlCharacters(String(text[subrange])).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Safely reads non-sensitive full field text from an app or internal editor for post-dictation auto-learn diffing.
    static func readFieldText(in target: InjectionTarget?) -> String? {
        if let editor = target?.ownEditor {
            return stripControlCharacters(editor.string)
        }
        guard let app = target?.externalApp,
              let element = AccessibilityText.focusedElement(in: app) else { return nil }
        var subroleVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleVal) == .success,
           let subrole = subroleVal as? String, subrole == kAXSecureTextFieldSubrole {
            return nil
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String else { return nil }
        return stripControlCharacters(text)
    }

    /// Safely reads focused window title and document/URL string while strictly redacting credential/2FA apps.
    static func readWindowMetadata(for app: NSRunningApplication?) -> (windowTitle: String?, documentURL: String?) {
        AccessibilityText.focusedWindowMetadata(for: app)
    }

    /// Reads focused field signature off `@MainActor` with a bounded timeout for Antigravity / Chromium landing confirmation.
    static func captureLandingSignatureOffMain(for app: NSRunningApplication?) async -> AccessibilityText.TextLandingSignature? {
        guard let pid = app?.processIdentifier, Permissions.isAccessibilityTrusted() else { return nil }
        return await Task.detached(priority: .userInitiated) {
            AccessibilityText.readTextLandingSignature(pid: pid)
        }.value
    }

    /// Some editors handle keystrokes more reliably than AXSelectedTextAttribute.
    static func isEventOnlyTarget(_ bundleID: String?) -> Bool {
        let lower = (bundleID ?? "").lowercased()
        let markers = [
            "vscode", "obsidian", "todesktop", "slack", "discord", "teams",
            "chrome", "safari", "arc", "zen", "firefox", "brave", "edgemac",
            "notion", "linear", "iterm", "terminal", "ghostty", "warp", "alacritty",
            "hyper", "kitty", "wezterm", "tmux",
            "claude", "openai", "chatgpt", "kerlig", "perplexity", "raycast",
            "electron", "cef", "webview", "thebrowser", "xcode", "antigravity", "screensharing"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// Excludes terminals, multiplexers, screen sharing, and sensitive apps from post-paste AX reads.
    static func supportsPostPasteRead(_ bundleID: String?) -> Bool {
        guard !isTerminalEmulator(bundleID) else { return false }
        let lower = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if lower.contains("tmux") || lower.contains("screensharing") {
            return false
        }
        return !DictationVocabularyExtractor.isSensitiveApp(bundleID: bundleID, appName: nil)
    }

    static func focusedElement(in app: NSRunningApplication?) -> AXUIElement? {
        guard let app, Permissions.isAccessibilityTrusted() else { return nil }
        return AccessibilityText.focusedElement(in: app)
    }

    /// Returns true when macOS Secure Event Input (password fields, sudo prompts, 1Password/Bitwarden prompts) is active.
    static var isSecureInputActive: Bool {
        IsSecureEventInputEnabled()
    }

    enum DirectInsertion: Equatable { case notWritten, inserted, uncertain, secure }

    /// A timeout can mean the app applied the write but hasn't replied. Do not send the text twice.
    static func classifyWrite(status: AXError, original: String, expected: String, observed: String?) -> DirectInsertion {
        guard let observed else { return .uncertain }
        if observed == expected { return .inserted }
        guard observed == original else { return .uncertain }
        switch status {
        case .attributeUnsupported, .notImplemented, .illegalArgument, .apiDisabled: return .notWritten
        default: return .uncertain
        }
    }

    /// Only a known refusal or a skipped write may automatically fall back to a paste.
    static func tryDirectAccessibilityInsert(
        _ text: String,
        cursorOffsetFromEnd: Int? = nil,
        into app: NSRunningApplication?,
        autoLearnBaseline: inout String?
    ) -> DirectInsertion {
        guard let app,
              app.isActive,
              !app.isTerminated,
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              !isEventOnlyTarget(app.bundleIdentifier),
              let element = AccessibilityText.focusedElement(in: app)
        else { return .notWritten }

        // Focus may have changed since the first check, before bookkeeping.
        guard !IsSecureEventInputEnabled(), !isSecureAXElement(element) else { return .secure }
        var markerRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextMarkerRangeAttribute as CFString, &markerRef) == .success,
           let markerRef, CFGetTypeID(markerRef) == AXTextMarkerRangeGetTypeID() {
            return .notWritten
        }

        var selectedSettable = DarwinBoolean(false)
        var rangeSettable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &selectedSettable) == .success,
              selectedSettable.boolValue,
              AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &rangeSettable) == .success,
              rangeSettable.boolValue
        else { return .notWritten }

        var origValRef: CFTypeRef?
        var origRangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &origValRef) == .success,
              let originalValue = origValRef as? String,
              AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &origRangeRef) == .success,
              let origRangeRef, CFGetTypeID(origRangeRef) == AXValueGetTypeID()
        else { return .notWritten }

        var originalRange = CFRange()
        guard AXValueGetValue(unsafeDowncast(origRangeRef, to: AXValue.self), .cfRange, &originalRange),
              let swiftRange = Range(NSRange(location: originalRange.location, length: originalRange.length), in: originalValue)
        else { return .notWritten }

        let cleanText = stripControlCharacters(text)

        var expected = originalValue
        expected.replaceSubrange(swiftRange, with: cleanText)

        let setterStatus = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, cleanText as CFString)
        guard setterStatus != .invalidUIElement, app.isActive else { return .uncertain }
        var observedRef: CFTypeRef?
        let read = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &observedRef)
        let outcome = classifyWrite(
            status: setterStatus, original: originalValue, expected: expected,
            observed: read == .success ? observedRef as? String : nil)
        guard outcome == .inserted else { return outcome }
        autoLearnBaseline = stripControlCharacters(originalValue)
        let tailTrim = max(cursorOffsetFromEnd ?? 0, 0)
        let utf16Advance = tailTrim == 0 ? cleanText.utf16.count : cleanText.dropLast(tailTrim).utf16.count
        var finalRange = CFRange(location: originalRange.location + utf16Advance, length: 0)
        if let finalVal = AXValueCreate(.cfRange, &finalRange) {
            _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, finalVal)
        }
        return .inserted
    }

    /// Reads the screen-space Cocoa rectangle of the focused text caret (`AXBoundsForRange`) when available.
    static func focusedCaretRect(in app: NSRunningApplication?) -> CGRect? {
        guard let app,
              let element = AccessibilityText.focusedElement(in: app)
        else { return nil }
        var selectedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRef) == .success,
              let selectedRef, CFGetTypeID(selectedRef) == AXValueGetTypeID()
        else { return nil }
        var cfRange = CFRange()
        guard AXValueGetValue(unsafeDowncast(selectedRef, to: AXValue.self), .cfRange, &cfRange) else { return nil }
        return readCaretRect(for: element, rangeLocation: cfRange.location)
    }

    /// Converts top-left Quartz Accessibility bounds into bottom-left AppKit screen coordinates.
    static func cocoaRect(fromQuartzAXRect axRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: axRect.origin.x,
            y: primaryScreenHeight - axRect.origin.y - axRect.height,
            width: axRect.width,
            height: axRect.height
        )
    }

    private static func context(_ text: String, range: NSRange) -> DictationTextFormatter.Context? {
        guard let selected = Range(range, in: text) else { return nil }
        let before = stripControlCharacters(String(text[..<selected.lowerBound]))
        let after = stripControlCharacters(String(text[selected.upperBound...]))
        return .init(
            before: before[...],
            after: after[...])
    }
}
