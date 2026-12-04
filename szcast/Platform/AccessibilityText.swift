import AppKit
// `@preconcurrency` downgrades AX diagnostics: the attribute keys are constant C globals.
@preconcurrency import ApplicationServices

/// Always against a named process: the system-wide focus answers with ours.
enum AccessibilityText {
    /// Generous for a responsive app, short enough that a wedged one can't stall the main actor.
    private static let timeout: Float = 1

    /// The two have different fixes; collapsing them tells a reader to select what they selected.
    enum Selection: Equatable {
        case text(String)
        case noFocusedElement
        case empty
    }

    /// Distinguishes an explicit empty editor range (cursor only) from inaccessible/unwarmed views.
    struct DetailedSelection: Equatable {
        let selection: Selection
        let isExplicitlyEmpty: Bool
    }

    static func focusedElement(in app: NSRunningApplication) -> AXUIElement? {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        // Per element and never inherited, so the focused element needs its own against a hang.
        AXUIElementSetMessagingTimeout(application, timeout)
        activateManualAccessibility(of: application)
        var focusedValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                application,
                kAXFocusedUIElementAttribute as CFString,
                &focusedValue) == .success,
            let focusedValue,
            CFGetTypeID(focusedValue) == AXUIElementGetTypeID()
        else { return nil }

        let element = unsafeBitCast(focusedValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    static func read(in app: NSRunningApplication) -> Selection {
        readDetailed(in: app).selection
    }

    static func readDetailed(in app: NSRunningApplication) -> DetailedSelection {
        guard let element = focusedElement(in: app) else {
            return DetailedSelection(selection: .noFocusedElement, isExplicitlyEmpty: false)
        }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &value)
        if status == .success, let text = value as? String, !text.isEmpty {
            return DetailedSelection(selection: .text(text), isExplicitlyEmpty: false)
        }
        if let web = webSelection(in: element) ?? enclosingWebAreaSelection(from: element),
            !web.isEmpty
        {
            return DetailedSelection(selection: .text(web), isExplicitlyEmpty: false)
        }
        let isExplicitlyEmpty = (status == .success && (value as? String)?.isEmpty == true)
            || hasZeroLengthSelectionRange(in: element)
        return DetailedSelection(selection: .empty, isExplicitlyEmpty: isExplicitlyEmpty)
    }

    private static func hasZeroLengthSelectionRange(in element: AXUIElement) -> Bool {
        var rangeValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
            let rangeValue,
            CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else { return false }
        let axRange = unsafeBitCast(rangeValue, to: AXValue.self)
        guard AXValueGetType(axRange) == .cfRange else { return false }
        var range = CFRange()
        guard AXValueGetValue(axRange, .cfRange, &range) else { return false }
        return range.length == 0
    }

    /// A narrower question, for callers that can act on the text but not on why there is none.
    static func selection(in app: NSRunningApplication) -> String? {
        guard case .text(let text) = read(in: app) else { return nil }
        return text
    }

    /// Chromium builds its tree only once asked, so Chrome and Electron answer nothing until this.
    static func warmUp(app: NSRunningApplication) {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, timeout)
        activateManualAccessibility(of: application)
    }

    private static func activateManualAccessibility(of application: AXUIElement) {
        AXUIElementSetAttributeValue(
            application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(
            application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Browsers have no `AXSelectedText`: web selection exists only as an opaque marker range.
    private static func webSelection(in element: AXUIElement) -> String? {
        var range: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element,
                kAXSelectedTextMarkerRangeAttribute as CFString,
                &range) == .success,
            let range,
            CFGetTypeID(range) == AXTextMarkerRangeGetTypeID()
        else { return nil }

        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForTextMarkerRangeParameterizedAttribute as CFString,
                range,
                &value) == .success
        else { return nil }
        return value as? String
    }

    /// Child nodes inside web views can lack marker attributes while their enclosing `AXWebArea` holds selection.
    private static func enclosingWebAreaSelection(from element: AXUIElement) -> String? {
        var current = element
        for _ in 0..<8 {
            var parentValue: CFTypeRef?
            guard
                AXUIElementCopyAttributeValue(
                    current,
                    kAXParentAttribute as CFString,
                    &parentValue) == .success,
                let parentValue,
                CFGetTypeID(parentValue) == AXUIElementGetTypeID()
            else { return nil }
            let parent = unsafeDowncast(parentValue, to: AXUIElement.self)
            var roleValue: CFTypeRef?
            let role = AXUIElementCopyAttributeValue(
                parent,
                kAXRoleAttribute as CFString,
                &roleValue) == .success ? (roleValue as? String) : nil
            if role == "AXWebArea" {
                return webSelection(in: parent)
            }
            current = parent
        }
        return nil
    }

    /// Reads focused window title and document/URL metadata while excluding password and 2FA managers.
    static func focusedWindowMetadata(for app: NSRunningApplication?) -> (windowTitle: String?, documentURL: String?) {
        guard let app else { return (nil, nil) }
        let bundle = (app.bundleIdentifier ?? "").lowercased()
        if bundle.contains("keesz") || bundle.contains("keepass") || bundle.contains("ente")
            || bundle.contains("1password") || bundle.contains("bitwarden") || bundle.contains("keychain") {
            return (nil, nil)
        }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, timeout)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef, CFGetTypeID(winRef) == AXUIElementGetTypeID()
        else { return (nil, nil) }
        let winEl = unsafeDowncast(winRef, to: AXUIElement.self)

        var titleRef: CFTypeRef?
        let windowTitle: String? = (AXUIElementCopyAttributeValue(winEl, kAXTitleAttribute as CFString, &titleRef) == .success)
            ? (titleRef as? String)
            : nil

        var docRef: CFTypeRef?
        var documentURL: String?
        if AXUIElementCopyAttributeValue(winEl, kAXDocumentAttribute as CFString, &docRef) == .success,
           let doc = docRef as? String, !doc.isEmpty {
            documentURL = doc
        } else {
            var urlRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(winEl, "AXURL" as CFString, &urlRef) == .success {
                if let url = urlRef as? URL {
                    documentURL = url.absoluteString
                } else if let str = urlRef as? String, !str.isEmpty {
                    documentURL = str
                }
            }
        }
        return (windowTitle, documentURL)
    }
}
