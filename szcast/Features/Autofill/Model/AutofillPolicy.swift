import Foundation

enum AutofillProvider: String, CaseIterable, Identifiable, Sendable {
    case bitwarden
    case keesz

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bitwarden: "Bitwarden"
        case .keesz: "KeeSZ"
        }
    }

    static func resolvedDefault(
        storedRawValue: String?,
        bitwardenEnabled: Bool,
        keeszEnabled: Bool
    ) -> Self {
        if let storedRawValue, let saved = Self(rawValue: storedRawValue) {
            return saved
        }
        return !bitwardenEnabled && keeszEnabled ? .keesz : .bitwarden
    }
}

enum AutofillBrowser: String, CaseIterable, Sendable {
    case ardia = "com.ardia.browser"
    case chrome = "com.google.Chrome"
    case brave = "com.brave.Browser"
    case firefox = "org.mozilla.firefox"
    case safari = "com.apple.Safari"
    case chromeBeta = "com.google.Chrome.beta"
    case safariPreview = "com.apple.SafariTechnologyPreview"
    case edge = "com.microsoft.edgemac"
    case arc = "company.thebrowser.Browser"
    case zen = "app.zen-browser.zen"

    var team: String {
        switch self {
        case .ardia: "U5L5T3NGVV"
        case .chrome, .chromeBeta: "EQHXZ8M8AV"
        case .brave: "KL8N8XSYF4"
        case .firefox: "43AQ936H96"
        case .safari, .safariPreview: "apple"
        case .edge: "UBF8T346G9"
        case .arc: "S8EX82NJP6"
        case .zen: "9V5K9TP787"
        }
    }
}

enum AutofillPicker: Equatable, Sendable {
    case resolving
    case unavailable
    case matches(AutofillDestination)

    var destination: AutofillDestination? {
        guard case .matches(let site) = self else { return nil }
        return site
    }

    var webOrigin: String? {
        guard case .matches(.web(let url)) = self else { return nil }
        return AutofillDestination.origin(url)
    }

    static func isSearching(_ query: String) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // Search broadens visibility, never permission to fill.
    func results<Item>(
        _ candidates: [Item], query: String,
        matchesSite: (Item, AutofillDestination) -> Bool
    ) -> [Item] {
        let searching = Self.isSearching(query)
        guard let destination else { return searching ? candidates : [] }
        guard searching else { return candidates.filter { matchesSite($0, destination) } }
        var matches: [Item] = []
        var others: [Item] = []
        for item in candidates {
            if matchesSite(item, destination) {
                matches.append(item)
            } else {
                others.append(item)
            }
        }
        return matches + others
    }
}

enum AutofillSiteField {
    private static let prefix = "szcast-autofill-site-"

    static func isSite(_ key: String) -> Bool {
        guard key.hasPrefix(prefix) else { return false }
        let suffix = key.dropFirst(prefix.count)
        return !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func nextKey(used: [String]) -> String {
        let keys = Set(used)
        var index = 1
        while keys.contains(prefix + String(index)) { index += 1 }
        return prefix + String(index)
    }
}

enum AutofillDestination: Equatable, Sendable {
    case web(URL)
    case application(String)

    var label: String {
        switch self {
        case .application(let identifier): return "macosapp://" + identifier
        case .web(let url): return Self.origin(url) ?? ""
        }
    }

    // Prefer the page URL, but never let a disagreeing window or an embedded frame pick a login.
    static func verifiedPage(window: URL?, page: URL?, nested: Bool) -> Self? {
        guard !nested, let url = page ?? window, let expected = origin(url) else { return nil }
        if let window, origin(window) != expected { return nil }
        return .web(url)
    }

    // Never extend a saved domain to a sibling, iframe, lookalike or downgraded scheme.
    static func origin(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty, !host.contains("%"),
              host.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let port = url.port ?? 443
        guard (1...65535).contains(port) else { return nil }
        return port == 443 ? "https://" + host : "https://" + host + ":" + String(port)
    }

    func accepts(_ saved: String, match: Int?) -> Bool {
        guard let url = URL(string: saved), url.user == nil, url.password == nil else { return false }
        switch self {
        case .application(let identifier):
            guard [0, 1, 3].contains(match ?? 0) else { return false }
            return saved.lowercased() == "macosapp://" + identifier.lowercased()
        case .web(let document):
            guard let origin = Self.origin(document), origin == Self.origin(url) else { return false }
            switch match ?? 0 {
            case 0, 1: return true
            case 2: return document.absoluteString.hasPrefix(url.absoluteString)
            case 3: return document.absoluteString == url.absoluteString
            default: return false
            }
        }
    }
}

struct AutofillFields: Equatable, Sendable {
    let username: Int?
    let password: Int?

    /// Recognizes native `AXForm`, ARIA landmark forms, and unnamed Chromium `<form>` groups.
    static func isFormRole(role: String?, subrole: String?, roleDescription: String?) -> Bool {
        if role == "AXForm" || subrole == "AXLandmarkForm" { return true }
        return role == "AXGroup" && roleDescription?.lowercased() == "form"
    }

    /// True when a single text field's accessible cues identify a sign-in identifier step
    /// (email-first flows like Clerk/Google/Microsoft), excluding search/filter/message inputs.
    static func isIdentifierHint(_ text: String) -> Bool {
        let lower = text.lowercased()
        let blocked = ["search", "find", "filter", "query", "comment", "message", "note", "coupon", "promo"]
        if blocked.contains(where: { lower.contains($0) }) { return false }
        let cues = ["email", "e-mail", "username", "user name", "identifier", "login", "sign in", "account", "userid"]
        return cues.contains(where: { lower.contains($0) })
    }

    // Only a focused sign-in group (full, password-only, or focused username-only step),
    // never a page-wide guess or a password-change form.
    init?(plain: [Int], secure: [Int], focused: Int) {
        if secure.isEmpty {
            guard plain.count == 1, let name = plain.first, name == focused else { return nil }
            username = name
            password = nil
            return
        }
        guard secure.count == 1, let field = secure.first, plain.count <= 1,
              field == focused || plain.first == focused else { return nil }
        if let name = plain.first, name >= field { return nil }
        username = plain.first
        password = field
    }
}

enum AutofillCaptureFailure: Error, Equatable, Sendable {
    case accessibilityDenied
    case untrustedApp
    case unverifiedPage
    case ambiguousForm
    case noLoginForm
}

enum CredentialAutoTypeStep: Equatable, Sendable {
    case typeText(String)
    case pressTab
    case pressReturn
}

enum CredentialAutoTypeRejection: Error, Equatable, Sendable {
    case missingCredentials
    case invalidText
}

struct CredentialAutoTypePlan: Equatable, Sendable {
    let steps: [CredentialAutoTypeStep]
    let submitsWithReturn: Bool

    private init(steps: [CredentialAutoTypeStep], submitsWithReturn: Bool) {
        self.steps = steps
        self.submitsWithReturn = submitsWithReturn
    }

    /// Builds a structural typing plan where Tab and Return are explicit steps, never interpolated
    /// from secret text. Return submission is strictly opt-in (default `false`).
    static func build(
        username: String,
        password: String,
        pressReturn: Bool = false
    ) -> Result<Self, CredentialAutoTypeRejection> {
        let hasUsername = !username.isEmpty
        let hasPassword = !password.isEmpty
        guard hasUsername || hasPassword else {
            return .failure(.missingCredentials)
        }
        if hasUsername && !CredentialAutoTypePolicy.acceptsFieldText(username) {
            return .failure(.invalidText)
        }
        if hasPassword && !CredentialAutoTypePolicy.acceptsFieldText(password) {
            return .failure(.invalidText)
        }
        var steps: [CredentialAutoTypeStep] = []
        if hasUsername {
            steps.append(.typeText(username))
        }
        if hasUsername && hasPassword {
            steps.append(.pressTab)
        }
        if hasPassword {
            steps.append(.typeText(password))
        }
        if pressReturn {
            steps.append(.pressReturn)
        }
        return .success(Self(steps: steps, submitsWithReturn: pressReturn))
    }
}

enum CredentialAutoTypePolicy {
    static let maxFieldUTF16Count = 2_048
    static let maxGraphemeUTF16Count = 16

    static func acceptsFieldText(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf16.count <= maxFieldUTF16Count,
              text.allSatisfy({ $0.utf16.count <= maxGraphemeUTF16Count }) else { return false }
        return !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
                || CharacterSet.newlines.contains($0)
                || (0xF700...0xF8FF).contains($0.value)
        }
    }

    /// Executes every character and structural key only while `valid()` holds and the task is alive.
    /// Never writes to the clipboard and never logs credential text.
    @MainActor
    static func execute(
        _ plan: CredentialAutoTypePlan,
        valid: () -> Bool,
        sendTextCharacter: (String) -> Bool,
        sendTab: () -> Bool,
        sendReturn: () -> Bool,
        pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(25)) },
        afterTabPause: (() async throws -> Void)? = nil
    ) async -> Bool {
        guard !plan.steps.isEmpty else { return false }
        for step in plan.steps {
            switch step {
            case .typeText(let text):
                guard acceptsFieldText(text) else { return false }
                for character in text {
                    do { try await pause() } catch { return false }
                    guard !Task.isCancelled, valid(), sendTextCharacter(String(character)) else { return false }
                }
            case .pressTab:
                do { try await pause() } catch { return false }
                guard !Task.isCancelled, valid(), sendTab() else { return false }
                if let afterTabPause {
                    do { try await afterTabPause() } catch { return false }
                    guard !Task.isCancelled else { return false }
                }
            case .pressReturn:
                guard plan.submitsWithReturn else { return false }
                do { try await pause() } catch { return false }
                guard !Task.isCancelled, valid(), sendReturn() else { return false }
            }
        }
        return true
    }
}
