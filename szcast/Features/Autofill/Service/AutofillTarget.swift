import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Security
#if canImport(TextDeliveryCore)
import TextDeliveryCore
#endif

@MainActor
struct AutofillTarget {
    let destination: AutofillDestination
    private let app: NSRunningApplication
    private let window: AXUIElement
    private let focus: AXUIElement
    private let username: AXUIElement?
    private let password: AXUIElement?
    private let webArea: AXUIElement?

    var hasPassword: Bool { password != nil }

    static func suggestion(for app: NSRunningApplication) async -> AutofillDestination? {
        guard !app.isTerminated, app.processIdentifier != getpid(), let bundle = app.bundleIdentifier,
              AXIsProcessTrusted() else { return nil }
        let browser = AutofillBrowser(rawValue: bundle)
        let pid = app.processIdentifier
        guard await verifySuggestion(pid: pid, bundle: bundle, team: browser?.team),
              !Task.isCancelled, !app.isTerminated else { return nil }
        guard browser != nil else { return .application(bundle) }
        for attempt in 0..<3 {
            if attempt > 0 {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return nil }
            }
            guard !Task.isCancelled, !app.isTerminated else { return nil }
            if let destination = await readPage(pid: pid, warmUp: attempt == 0) {
                guard !Task.isCancelled, !app.isTerminated else { return nil }
                return destination
            }
        }
        return nil
    }

    @concurrent
    private static func verifySuggestion(pid: pid_t, bundle: String, team: String?) async -> Bool {
        !Task.isCancelled && signed(pid: pid, bundle: bundle, team: team)
    }

    @concurrent
    private static func readPage(pid: pid_t, warmUp: Bool) async -> AutofillDestination? {
        guard !Task.isCancelled else { return nil }
        if warmUp { AccessibilityText.warmUp(pid: pid, timeout: 0.12) }
        guard !Task.isCancelled else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.12)
        guard let window = element(root, kAXFocusedWindowAttribute) else { return nil }
        let document = address(window, kAXDocumentAttribute)
        var cursor = element(root, kAXFocusedUIElementAttribute)
        var area: AXUIElement?
        for _ in 0..<32 {
            guard let node = cursor, !Task.isCancelled else { break }
            if CFEqual(node, window) { break }
            if role(node) == "AXWebArea" {
                guard area == nil else { return nil }
                area = node
            }
            cursor = element(node, kAXParentAttribute)
        }
        if let area {
            guard let cursor, CFEqual(cursor, window) else { return nil }
            return AutofillDestination.verifiedPage(
                window: document, page: address(area, kAXURLAttribute), nested: false)
        }
        if document != nil {
            return AutofillDestination.verifiedPage(window: document, page: nil, nested: false)
        }
        // With focus on browser chrome, accept just one visible top-level web area.
        guard let page = uniquePage(in: window) else { return nil }
        return AutofillDestination.verifiedPage(window: nil, page: page, nested: false)
    }

    nonisolated private static func uniquePage(in window: AXUIElement) -> URL? {
        let deadline = ContinuousClock.now + .milliseconds(350)
        var pending = [window]
        var found: URL?
        var budget = 120
        while let node = pending.popLast() {
            guard !Task.isCancelled, ContinuousClock.now < deadline, budget > 0 else { return nil }
            budget -= 1
            if attribute(node, "AXHidden") as? Bool == true { continue }
            if role(node) == "AXWebArea" {
                guard found == nil, let url = address(node, kAXURLAttribute) else { return nil }
                found = url
                continue
            }
            let key = kAXChildrenAttribute as CFString
            var count = 0
            guard AXUIElementGetAttributeValueCount(node, key, &count) == .success, count > 0 else { continue }
            guard count <= budget - pending.count else { return nil }
            var children: CFArray?
            guard AXUIElementCopyAttributeValues(node, key, 0, count, &children) == .success,
                  let nodes = children as? [AXUIElement] else { return nil }
            pending.append(contentsOf: nodes)
        }
        return found
    }

    static func capture(_ app: NSRunningApplication) -> Self? {
        try? captureResult(app).get()
    }

    static func captureResult(_ app: NSRunningApplication) -> Result<Self, AutofillCaptureFailure> {
        guard AXIsProcessTrusted() else { return .failure(.accessibilityDenied) }
        guard !app.isTerminated, app.processIdentifier != getpid(),
              let bundle = app.bundleIdentifier else { return .failure(.untrustedApp) }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard let window = element(root, kAXFocusedWindowAttribute),
              let focus = element(root, kAXFocusedUIElementAttribute),
              belongs(focus, to: app) else { return .failure(.noLoginForm) }
        let fieldFocused = isTextInput(focus)
        var parents: [AXUIElement] = []
        var cursor = focus
        var area: AXUIElement? = role(focus) == "AXWebArea" ? focus : nil
        for _ in 0..<48 {
            guard let next = element(cursor, kAXParentAttribute), belongs(next, to: app) else {
                return .failure(.unverifiedPage)
            }
            parents.append(next)
            cursor = next
            if CFEqual(cursor, window) { break }
            if role(next) == "AXWebArea" {
                guard area == nil else { return .failure(.unverifiedPage) }
                area = next
            }
        }
        guard CFEqual(cursor, window) else { return .failure(.unverifiedPage) }
        let destination: AutofillDestination
        if let browser = AutofillBrowser(rawValue: bundle) {
            guard signed(app, team: browser.team) else { return .failure(.untrustedApp) }
            guard let area, let document = address(area, kAXURLAttribute),
                  let verified = AutofillDestination.verifiedPage(
                    window: address(window, kAXDocumentAttribute), page: document, nested: false)
            else { return .failure(.unverifiedPage) }
            destination = verified
        } else {
            guard area == nil, signed(app, team: nil) else { return .failure(.untrustedApp) }
            destination = .application(bundle)
        }
        let formResult: Result<(AXUIElement?, AXUIElement?), AutofillCaptureFailure>
        if fieldFocused {
            formResult = group(around: focus, ancestors: parents, app: app)
        } else if let area {
            formResult = singleLogin(in: area, app: app)
        } else {
            return .failure(.noLoginForm)
        }
        switch formResult {
        case .success(let form):
            return .success(Self(destination: destination, app: app, window: window, focus: focus,
                                 username: form.0, password: form.1, webArea: area))
        case .failure(let failure):
            return .failure(failure)
        }
    }

    private static func signed(_ app: NSRunningApplication, team: String?) -> Bool {
        guard let bundle = app.bundleIdentifier else { return false }
        return signed(pid: app.processIdentifier, bundle: bundle, team: team)
    }

    nonisolated private static func signed(pid: pid_t, bundle: String, team: String?) -> Bool {
        guard bundle.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) })
        else { return false }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code else { return false }
        var rule = "identifier \"" + bundle + "\" and anchor apple generic"
        if let team {
            rule += team == "apple" ? " and anchor apple" : " and certificate leaf[subject.OU] = \"" + team + "\""
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    func fill(username name: String, password secret: String) -> Bool {
        guard stillFocused() else { return false }
        guard let password else {
            guard let username, !name.isEmpty else { return false }
            return Self.set(name, on: username)
        }
        guard !secret.isEmpty else { return false }
        if let username, !name.isEmpty {
            guard Self.set(name, on: username), stillFocused() else { return false }
        }
        return Self.set(secret, on: password)
    }

    func typeCredentials(_ plan: CredentialAutoTypePlan) async -> Bool {
        guard AXIsProcessTrusted(), let expectedBundle = app.bundleIdentifier, stillFocused() else {
            return false
        }
        var didPressTab = false
        let requiresTab = plan.steps.contains(.pressTab)
        let ok = await CredentialAutoTypePolicy.execute(
            plan,
            valid: {
                if didPressTab {
                    return self.stillSameWindowContext(
                        expectedBundle: expectedBundle,
                        requirePasswordField: self.password != nil)
                }
                return self.stillFocused()
                    && self.app.bundleIdentifier == expectedBundle
            },
            sendTextCharacter: { character in
                self.postUnicodeCharacter(character)
            },
            sendTab: {
                guard self.postKey(CGKeyCode(kVK_Tab)) else { return false }
                didPressTab = true
                return true
            },
            sendReturn: {
                guard !requiresTab || didPressTab else { return false }
                guard self.stillSameWindowContext(
                    expectedBundle: expectedBundle,
                    requirePasswordField: self.password != nil)
                else { return false }
                return self.postKey(CGKeyCode(kVK_Return))
            },
            pause: { try await Task.sleep(for: .milliseconds(35)) },
            afterTabPause: { try await Task.sleep(for: .milliseconds(60)) })
        return ok
    }

    private func stillSameWindowContext(expectedBundle: String, requirePasswordField: Bool) -> Bool {
        guard NSWorkspace.shared.frontmostApplication == app, !app.isTerminated,
              app.bundleIdentifier == expectedBundle,
              let live = Self.capture(app), live.destination == destination,
              CFEqual(live.window, window), Self.same(live.password, password),
              Self.same(live.username, username), Self.same(live.webArea, webArea)
        else { return false }
        if requirePasswordField, let password {
            guard CFEqual(live.focus, password) else { return false }
        } else if let username {
            guard CFEqual(live.focus, username) else { return false }
        }
        return NSWorkspace.shared.frontmostApplication == app && !app.isTerminated
    }

    private func postUnicodeCharacter(_ character: String) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let chunks = Self.splitUTF16Chunks(character)
        guard !chunks.isEmpty else { return false }
        for units in chunks {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            else { return false }
            down.flags = []
            up.flags = []
            units.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
            }
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
        }
        return true
    }

    private func postKey(_ keyCode: CGKeyCode) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return false }
        down.flags = []
        up.flags = []
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
        return true
    }

    private static func splitUTF16Chunks(_ text: String) -> [[UniChar]] {
        #if canImport(TextDeliveryCore)
        return UnicodeTypingChunk.split(text)
        #else
        var chunks: [[UniChar]] = []
        var current: [UniChar] = []
        current.reserveCapacity(4)
        for scalar in text.unicodeScalars {
            if current.count + UTF16.width(scalar) > 4 {
                chunks.append(current)
                current = []
            }
            UTF16.encode(scalar) { current.append($0) }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
        #endif
    }

    private func stillFocused() -> Bool {
        guard NSWorkspace.shared.frontmostApplication == app, !app.isTerminated,
              let live = Self.capture(app), live.destination == destination,
              CFEqual(live.window, window), CFEqual(live.focus, focus), Self.same(live.password, password),
              Self.same(live.username, username), Self.same(live.webArea, webArea) else { return false }
        return NSWorkspace.shared.frontmostApplication == app && !app.isTerminated
    }

    private static func same(_ lhs: AXUIElement?, _ rhs: AXUIElement?) -> Bool {
        if let lhs, let rhs { return CFEqual(lhs, rhs) }
        return lhs == nil && rhs == nil
    }

    // With no focused input, accept only a single complete sign-in form on the verified page.
    private static func singleLogin(in area: AXUIElement, app: NSRunningApplication)
        -> Result<(AXUIElement?, AXUIElement?), AutofillCaptureFailure>
    {
        var budget = 600
        var fields: [AXUIElement] = []
        guard collect(area, depth: 0, maxDepth: 24, budget: &budget, fields: &fields, app: app) else {
            return .failure(fields.count > 2 ? .ambiguousForm : .noLoginForm)
        }
        if fields.count > 2 { return .failure(.ambiguousForm) }
        if fields.count == 1 {
            let field = fields[0]
            guard enclosingForm(field) != nil,
                  attribute(field, kAXSubroleAttribute) as? String != "AXSearchField"
            else { return .failure(.noLoginForm) }
            if secure(field) { return .success((nil, field)) }
            guard isLikelyIdentifierField(field) else { return .failure(.noLoginForm) }
            return .success((field, nil))
        }
        guard fields.count == 2,
              !secure(fields[0]), secure(fields[1]),
              let first = enclosingForm(fields[0]), let second = enclosingForm(fields[1]), CFEqual(first, second)
        else { return .failure(.noLoginForm) }
        return .success((fields[0], fields[1]))
    }

    private static func isFormElement(_ node: AXUIElement) -> Bool {
        AutofillFields.isFormRole(
            role: role(node),
            subrole: attribute(node, kAXSubroleAttribute) as? String,
            roleDescription: attribute(node, kAXRoleDescriptionAttribute) as? String
        )
    }

    private static func isLikelyIdentifierField(_ field: AXUIElement) -> Bool {
        let hints = [
            attribute(field, kAXTitleAttribute) as? String,
            attribute(field, kAXDescriptionAttribute) as? String,
            attribute(field, kAXPlaceholderValueAttribute) as? String,
            attribute(field, "AXDOMIdentifier") as? String
        ].compactMap { $0 }
        return hints.contains(where: AutofillFields.isIdentifierHint)
    }

    private static func enclosingForm(_ field: AXUIElement) -> AXUIElement? {
        var node = field
        for _ in 0..<16 {
            guard let parent = element(node, kAXParentAttribute), role(parent) != "AXWebArea" else { return nil }
            if isFormElement(parent) { return parent }
            node = parent
        }
        return nil
    }

    private static func group(around focus: AXUIElement, ancestors: [AXUIElement], app: NSRunningApplication)
        -> Result<(AXUIElement?, AXUIElement?), AutofillCaptureFailure>
    {
        var singlePassword: AXUIElement?
        var singleUsername: AXUIElement?
        for ancestor in ancestors.prefix(16) {
            if role(ancestor) == "AXWebArea" {
                if case .success(let pair) = singleLogin(in: ancestor, app: app) { return .success(pair) }
                break
            }
            var budget = 250
            var fields: [AXUIElement] = []
            guard collect(ancestor, depth: 0, maxDepth: 16, budget: &budget, fields: &fields, app: app) else {
                if fields.count > 2 { return .failure(.ambiguousForm) }
                break
            }
            let plain = fields.indices.filter { !secure(fields[$0]) }
            let protected = fields.indices.filter { secure(fields[$0]) }
            if protected.count > 1 || plain.count > 1 { return .failure(.ambiguousForm) }
            if let index = fields.firstIndex(where: { CFEqual($0, focus) }),
               let pair = AutofillFields(plain: plain, secure: protected, focused: index) {
                if let login = pair.username, let pass = pair.password {
                    return .success((fields[login], fields[pass]))
                }
                if let pass = pair.password {
                    singlePassword = fields[pass]
                    singleUsername = nil
                } else if let login = pair.username {
                    singleUsername = fields[login]
                }
            }
            if isFormElement(ancestor) {
                break
            }
        }
        if let singlePassword, CFEqual(singlePassword, focus) {
            return .success((nil, singlePassword))
        }
        if let singleUsername, CFEqual(singleUsername, focus),
           enclosingForm(singleUsername) != nil,
           attribute(singleUsername, kAXSubroleAttribute) as? String != "AXSearchField" {
            return .success((singleUsername, nil))
        }
        return .failure(.noLoginForm)
    }

    private static func collect(_ node: AXUIElement, depth: Int, maxDepth: Int, budget: inout Int,
                                fields: inout [AXUIElement], app: NSRunningApplication) -> Bool {
        budget -= 1
        guard budget >= 0, depth < maxDepth, belongs(node, to: app), let kind = role(node) else { return false }
        if depth > 0, attribute(node, "AXHidden") as? Bool == true { return true }
        if isTextInputRole(kind) {
            guard (attribute(node, kAXEnabledAttribute) as? Bool) == true else { return true }
            var canSet = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &canSet) == .success,
                  canSet.boolValue else { return true }
            fields.append(node)
            return fields.count <= 2
        }
        if kind == "AXWebArea" && depth > 0 { return false }
        if [kAXStaticTextRole, kAXButtonRole, kAXImageRole, kAXCheckBoxRole, "AXLink",
            "AXMenuButton", "AXRadioButton", "AXPopUpButton"].contains(kind) {
            return true
        }
        var count = 0
        let key = kAXChildrenAttribute as CFString
        let result = AXUIElementGetAttributeValueCount(node, key, &count)
        if result == .attributeUnsupported || result == .noValue { return true }
        guard result == .success, count <= budget else { return false }
        if count == 0 { return true }
        var children: CFArray?
        guard AXUIElementCopyAttributeValues(node, key, 0, count, &children) == .success,
              let nodes = children as? [AXUIElement], nodes.count == count else { return false }
        for child in nodes where !collect(child, depth: depth + 1, maxDepth: maxDepth,
                                          budget: &budget, fields: &fields, app: app) {
            return false
        }
        return true
    }

    private static func isTextInput(_ node: AXUIElement) -> Bool {
        guard let kind = role(node) else { return false }
        return isTextInputRole(kind)
    }

    private static func isTextInputRole(_ kind: String) -> Bool {
        kind == kAXTextFieldRole || kind == "AXComboBox"
    }

    private static func belongs(_ node: AXUIElement, to app: NSRunningApplication) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(node, &pid) == .success && pid == app.processIdentifier
    }

    nonisolated private static func role(_ node: AXUIElement) -> String? { attribute(node, kAXRoleAttribute) as? String }

    private static func secure(_ node: AXUIElement) -> Bool {
        attribute(node, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
    }

    nonisolated private static func address(_ node: AXUIElement, _ key: String) -> URL? {
        let value = attribute(node, key)
        if let url = value as? URL { return url }
        guard let text = value as? String else { return nil }
        return URL(string: text)
    }

    nonisolated private static func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(node, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    nonisolated private static func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func set(_ text: String, on field: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success
    }
}
