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
        focusedElement(pid: app.processIdentifier)
    }

    nonisolated static func focusedElement(pid: pid_t) -> AXUIElement? {
        let application = AXUIElementCreateApplication(pid)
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

        let element = unsafeDowncast(focusedValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    static func read(in app: NSRunningApplication) -> Selection {
        readDetailed(in: app).selection
    }

    nonisolated static func read(pid: pid_t) -> Selection {
        readDetailed(pid: pid).selection
    }

    static func readDetailed(in app: NSRunningApplication) -> DetailedSelection {
        readDetailed(pid: app.processIdentifier)
    }

    nonisolated static func readDetailed(pid: pid_t) -> DetailedSelection {
        guard let element = focusedElement(pid: pid) else {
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

    nonisolated private static func hasZeroLengthSelectionRange(in element: AXUIElement) -> Bool {
        var rangeValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
            let rangeValue,
            CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else { return false }
        let axRange = unsafeDowncast(rangeValue, to: AXValue.self)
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
        warmUp(pid: app.processIdentifier, timeout: timeout)
    }

    nonisolated static func warmUp(pid: pid_t, timeout: Float) {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, timeout)
        activateManualAccessibility(of: application)
    }

    nonisolated private static func activateManualAccessibility(of application: AXUIElement) {
        AXUIElementSetAttributeValue(
            application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(
            application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Browsers have no `AXSelectedText`: web selection exists only as an opaque marker range.
    nonisolated private static func webSelection(in element: AXUIElement) -> String? {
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
    nonisolated private static func enclosingWebAreaSelection(from element: AXUIElement) -> String? {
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
        return focusedWindowMetadata(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    }

    nonisolated static func focusedWindowMetadata(
        pid: pid_t,
        bundleID: String?
    ) -> (windowTitle: String?, documentURL: String?) {
        let bundle = (bundleID ?? "").lowercased()
        if bundle.contains("keesz") || bundle.contains("keepass") || bundle.contains("ente")
            || bundle.contains("1password") || bundle.contains("bitwarden") || bundle.contains("keychain") {
            return (nil, nil)
        }
        let appElement = AXUIElementCreateApplication(pid)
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

    // MARK: - Off-Main Paste Confirmation & Remote Desktop Probes

    struct TextLandingSignature: Equatable, Sendable {
        let value: String?
        let markerSelection: String?
        let numberOfCharacters: Int?
        let selectionLocation: Int?
        let selectionLength: Int?

        func indicatesChange(comparedTo baseline: TextLandingSignature) -> Bool {
            if let value, value != baseline.value, !value.isEmpty { return true }
            if let numberOfCharacters, let prev = baseline.numberOfCharacters, numberOfCharacters > prev {
                return true
            }
            if let selectionLocation, let prevLoc = baseline.selectionLocation, selectionLocation > prevLoc {
                return true
            }
            if let markerSelection, markerSelection != baseline.markerSelection, !markerSelection.isEmpty {
                return true
            }
            return false
        }
    }

    enum ScreenSharingClipboardState: Equatable, Sendable {
        case enabled
        case disabled
        case unreadable
    }

    /// Reads focused element value/range/web-marker state with strict bounded timeout off main thread (#3305 / #2705).
    nonisolated static func readTextLandingSignature(pid: pid_t) -> TextLandingSignature? {
        let probeTimeout: Float = 0.35
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, probeTimeout)
        activateManualAccessibility(of: appEl)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }

        let element = unsafeDowncast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, probeTimeout)

        var valueRef: CFTypeRef?
        let value = (AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success)
            ? (valueRef as? String)
            : nil

        var countRef: CFTypeRef?
        let numberOfCharacters =
            (AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success)
            ? (countRef as? NSNumber)?.intValue
            : nil

        var rangeRef: CFTypeRef?
        var selectionLocation: Int?
        var selectionLength: Int?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID()
        {
            let axRange = unsafeDowncast(rangeRef, to: AXValue.self)
            var cfRange = CFRange()
            if AXValueGetType(axRange) == .cfRange, AXValueGetValue(axRange, .cfRange, &cfRange) {
                selectionLocation = cfRange.location
                selectionLength = cfRange.length
            }
        }

        let markerSelection = webSelection(in: element) ?? enclosingWebAreaSelection(from: element)
        return TextLandingSignature(
            value: value,
            markerSelection: markerSelection,
            numberOfCharacters: numberOfCharacters,
            selectionLocation: selectionLocation,
            selectionLength: selectionLength
        )
    }

    /// Reads Apple Screen Sharing's `Edit > Use Shared Clipboard` check mark state under a strict timeout (#1070).
    nonisolated static func checkScreenSharingSharedClipboard(pid: pid_t) -> ScreenSharingClipboardState {
        let probeTimeout: Float = 0.40
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, probeTimeout)

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef, CFGetTypeID(menuBarRef) == AXUIElementGetTypeID()
        else { return .unreadable }
        let menuBar = unsafeDowncast(menuBarRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(menuBar, probeTimeout)

        var barChildrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &barChildrenRef) == .success,
              let barChildren = barChildrenRef as? [AXUIElement]
        else { return .unreadable }

        let editNames = ["edit", "bearbeiten", "édition", "edición", "editar", "modifica"]
        for barItem in barChildren {
            AXUIElementSetMessagingTimeout(barItem, probeTimeout)
            var titleRef: CFTypeRef?
            let title = (AXUIElementCopyAttributeValue(barItem, kAXTitleAttribute as CFString, &titleRef) == .success
                ? (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                : nil) ?? ""
            guard editNames.contains(title) else { continue }

            var submenuRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(barItem, kAXChildrenAttribute as CFString, &submenuRef) == .success,
                  let submenus = submenuRef as? [AXUIElement], let editMenu = submenus.first
            else { return .unreadable }
            AXUIElementSetMessagingTimeout(editMenu, probeTimeout)

            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(editMenu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let menuItems = itemsRef as? [AXUIElement]
            else { return .unreadable }

            for item in menuItems {
                AXUIElementSetMessagingTimeout(item, probeTimeout)
                var itemTitleRef: CFTypeRef?
                let itemTitle = (AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &itemTitleRef) == .success
                    ? (itemTitleRef as? String)?.lowercased()
                    : nil) ?? ""
                guard itemTitle.contains("shared clipboard") || itemTitle.contains("geteilte zwischenablage")
                    || itemTitle.contains("presse-papiers partagé") || itemTitle.contains("portapapeles compartido")
                else { continue }

                var markRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXMenuItemMarkCharAttribute as CFString, &markRef) == .success,
                   let mark = markRef as? String, !mark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return .enabled
                }
                return .disabled
            }
        }
        return .unreadable
    }
}
