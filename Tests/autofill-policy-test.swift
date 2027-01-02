import Foundation

@main
struct AutofillPolicyTest {
    @MainActor
    static func main() async {
        guard let page = URL(string: "https://login.example.org/signin") else { fatalError() }
        let site = AutofillDestination.web(page)
        let picker = AutofillPicker.matches(site)
        let candidates = ["https://other.example.org", "https://login.example.org", "https://third.example.org", "https://login.example.org/other"]
        func results(_ state: AutofillPicker, _ query: String) -> [String] {
            state.results(candidates, query: query) { value, destination in
                destination.accepts(value, match: nil)
            }
        }
        precondition(results(picker, "") == [candidates[1], candidates[3]])
        precondition(results(picker, "  \n") == results(picker, ""))
        precondition(results(picker, "example") == [candidates[1], candidates[3], candidates[0], candidates[2]])
        precondition(results(.unavailable, "example") == candidates)
        precondition(results(.resolving, "example") == candidates)
        precondition(results(.unavailable, "").isEmpty && results(.resolving, "").isEmpty)
        for state in [AutofillPicker.resolving, .unavailable] {
            let hidden = state.results(candidates, query: "  ") { _, _ in
                fatalError("An unresolved page must not scan login candidates")
            }
            precondition(hidden.isEmpty)
        }
        precondition(!site.accepts(candidates[0], match: nil))
        precondition(picker.webOrigin == candidates[1])
        precondition(AutofillPicker.matches(.application("org.example.App")).webOrigin == nil)
        precondition(AutofillPicker.unavailable.webOrigin == nil)
        let firstKey = AutofillSiteField.nextKey(used: [])
        let secondKey = AutofillSiteField.nextKey(used: [firstKey])
        precondition(firstKey != secondKey && AutofillSiteField.isSite(secondKey))
        precondition(!AutofillSiteField.isSite("URL") && !AutofillSiteField.isSite(firstKey + "-notes"))
        let order: [AutofillBrowser] = [.ardia, .chrome, .brave, .firefox, .safari]
        precondition(Array(AutofillBrowser.allCases.prefix(5)) == order)
        precondition(AutofillBrowser(rawValue: "com.ardia.browser")?.team == "U5L5T3NGVV")
        precondition(AutofillBrowser(rawValue: "com.ardia.browser.clone") == nil)
        precondition(AutofillBrowser(rawValue: "app.zen-browser.zen")?.team == "9V5K9TP787")
        precondition(AutofillDestination.verifiedPage(window: page, page: nil, nested: false) == site)
        precondition(AutofillDestination.verifiedPage(window: nil, page: page, nested: false) == site)
        precondition(AutofillDestination.verifiedPage(window: page, page: page, nested: true) == nil)
        precondition(AutofillDestination.verifiedPage(window: nil, page: nil, nested: false) == nil)
        let mismatch = URL(string: "https://other.example.org/")
        precondition(AutofillDestination.verifiedPage(window: mismatch, page: page, nested: false) == nil)
        let insecure = URL(string: "http://login.example.org/")
        precondition(AutofillDestination.verifiedPage(window: insecure, page: nil, nested: false) == nil)
        let savedSites = ["https://login.example.org/", "https://other.example.org/", "http://login.example.org/"]
        let suggested = savedSites.filter { site.accepts($0, match: nil) }
        precondition(suggested == [savedSites[0]])
        precondition(site.accepts("https://login.example.org", match: nil))
        precondition(site.accepts("https://LOGIN.example.org:443/", match: 1))
        for candidate in ["https://example.org", "http://login.example.org", "https://login.example.org:8443",
                          "https://login.example.org.attacker.test", "https://example.org@login.example.org"] {
            precondition(!site.accepts(candidate, match: nil))
        }
        precondition(site.accepts(page.absoluteString, match: 3))
        precondition(!site.accepts("https://login.example.org/", match: 3))
        precondition(!site.accepts(page.absoluteString, match: 5))
        precondition(!site.accepts(page.absoluteString, match: 4))
        let native = AutofillDestination.application("org.example.App")
        precondition(native.accepts("macosapp://org.example.App", match: nil))
        precondition(!native.accepts("macosapp://org.example.App.other", match: nil))
        precondition(!native.accepts("https://org.example.App", match: nil))
        precondition(AutofillFields(plain: [0], secure: [1], focused: 0)?.password == 1)
        precondition(AutofillFields(plain: [], secure: [0], focused: 0) != nil)
        let usernameOnly = AutofillFields(plain: [0], secure: [], focused: 0)
        precondition(usernameOnly?.username == 0 && usernameOnly?.password == nil)
        precondition(AutofillFields(plain: [0, 1], secure: [], focused: 0) == nil)
        precondition(AutofillFields(plain: [0], secure: [], focused: 1) == nil)
        precondition(AutofillFields(plain: [0], secure: [1, 2], focused: 0) == nil)
        precondition(AutofillFields(plain: [0, 1], secure: [2], focused: 2) == nil)
        precondition(AutofillFields(plain: [0], secure: [1], focused: 2) == nil)
        // Unnamed Chromium <form> and email-first identifier step detection.
        precondition(AutofillFields.isFormRole(role: "AXForm", subrole: nil, roleDescription: nil))
        precondition(AutofillFields.isFormRole(role: "AXGroup", subrole: "AXLandmarkForm", roleDescription: nil))
        precondition(AutofillFields.isFormRole(role: "AXGroup", subrole: nil, roleDescription: "form"))
        precondition(!AutofillFields.isFormRole(role: "AXGroup", subrole: nil, roleDescription: "group"))
        precondition(AutofillFields.isIdentifierHint("Enter your email address"))
        precondition(AutofillFields.isIdentifierHint("identifier-field"))
        precondition(AutofillFields.isIdentifierHint("Username or email"))
        precondition(!AutofillFields.isIdentifierHint("Search documentation"))
        precondition(!AutofillFields.isIdentifierHint("Add a comment"))
        precondition(!AutofillFields.isIdentifierHint("Promo code"))
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: nil, bitwardenEnabled: true, keeszEnabled: false) == .bitwarden)
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: nil, bitwardenEnabled: true, keeszEnabled: true) == .bitwarden)
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: nil, bitwardenEnabled: false, keeszEnabled: false) == .bitwarden)
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: nil, bitwardenEnabled: false, keeszEnabled: true) == .keesz)
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: "keesz", bitwardenEnabled: true, keeszEnabled: false) == .keesz)
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: "bitwarden", bitwardenEnabled: false, keeszEnabled: true) == .bitwarden)
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: "unknown", bitwardenEnabled: false, keeszEnabled: true) == .keesz)
        precondition(AutofillProvider.resolvedDefault(
            storedRawValue: "unknown", bitwardenEnabled: true, keeszEnabled: true) == .bitwarden)
        let failures: [AutofillCaptureFailure] = [
            .accessibilityDenied, .untrustedApp, .unverifiedPage, .ambiguousForm, .noLoginForm
        ]
        precondition(Set(failures.map { "\($0)" }).count == 5)

        // Credential Auto-Type plan & execution checks (strictly opt-in Return).
        guard case .success(let defaultPlan) = CredentialAutoTypePlan.build(username: "alice", password: "secret")
        else { fatalError("Expected valid default Auto-Type plan") }
        precondition(!defaultPlan.submitsWithReturn)
        precondition(defaultPlan.steps == [.typeText("alice"), .pressTab, .typeText("secret")])

        guard case .success(let submitPlan) = CredentialAutoTypePlan.build(
            username: "alice", password: "secret", pressReturn: true)
        else { fatalError("Expected valid submit Auto-Type plan") }
        precondition(submitPlan.submitsWithReturn)
        precondition(submitPlan.steps == [.typeText("alice"), .pressTab, .typeText("secret"), .pressReturn])

        guard case .success(let passwordOnly) = CredentialAutoTypePlan.build(username: "", password: "pw")
        else { fatalError("Expected password-only plan") }
        precondition(passwordOnly.steps == [.typeText("pw")])

        guard case .success(let userOnly) = CredentialAutoTypePlan.build(username: "alice", password: "")
        else { fatalError("Expected username-only plan") }
        precondition(userOnly.steps == [.typeText("alice")])

        guard case .failure(.missingCredentials) = CredentialAutoTypePlan.build(username: "", password: "")
        else { fatalError("Empty credentials must fail") }

        for bad in ["a\tb", "line\n", "line\r", "\u{1B}", "\u{F700}", "\u{2028}", String(repeating: "x", count: 2_049)] {
            guard case .failure(.invalidText) = CredentialAutoTypePlan.build(username: bad, password: "ok")
            else { fatalError("Invalid username must be rejected") }
            guard case .failure(.invalidText) = CredentialAutoTypePlan.build(username: "ok", password: bad)
            else { fatalError("Invalid password must be rejected") }
        }

        var events: [String] = []
        var tabPaused = false
        let ranDefault = await CredentialAutoTypePolicy.execute(
            defaultPlan,
            valid: { true },
            sendTextCharacter: { events.append($0); return true },
            sendTab: { events.append("<TAB>"); return true },
            sendReturn: { fatalError("Return must never fire when pressReturn is false") },
            pause: {},
            afterTabPause: { tabPaused = true })
        precondition(ranDefault && tabPaused && events.joined() == "alice<TAB>secret")

        events = []
        let ranSubmit = await CredentialAutoTypePolicy.execute(
            submitPlan,
            valid: { true },
            sendTextCharacter: { events.append($0); return true },
            sendTab: { events.append("<TAB>"); return true },
            sendReturn: { events.append("<RET>"); return true },
            pause: {})
        precondition(ranSubmit && events.joined() == "alice<TAB>secret<RET>")

        events = []
        let abortedBeforeReturn = await CredentialAutoTypePolicy.execute(
            submitPlan,
            valid: { !events.joined().hasSuffix("secret") },
            sendTextCharacter: { events.append($0); return true },
            sendTab: { events.append("<TAB>"); return true },
            sendReturn: { fatalError("Return must abort on focus loss") },
            pause: {})
        precondition(!abortedBeforeReturn && events.joined() == "alice<TAB>secret")

        events = []
        let abortedAfterTab = await CredentialAutoTypePolicy.execute(
            defaultPlan,
            valid: { !events.contains("<TAB>") },
            sendTextCharacter: { events.append($0); return true },
            sendTab: { events.append("<TAB>"); return true },
            sendReturn: { fatalError() },
            pause: {})
        precondition(!abortedAfterTab && events.joined() == "alice<TAB>")

        events = []
        let failedSend = await CredentialAutoTypePolicy.execute(
            defaultPlan,
            valid: { true },
            sendTextCharacter: { ch in events.append(ch); return ch != "i" },
            sendTab: { fatalError() },
            sendReturn: { fatalError() },
            pause: {})
        precondition(!failedSend && events.joined() == "ali")

        let cancelledTask = Task {
            await CredentialAutoTypePolicy.execute(
                submitPlan,
                valid: { true },
                sendTextCharacter: { _ in fatalError() },
                sendTab: { fatalError() },
                sendReturn: { fatalError() },
                pause: {})
        }
        cancelledTask.cancel()
        let cancelledDone = await cancelledTask.value
        precondition(!cancelledDone)
        print("PASS  Autofill policy & Credential Auto-Type")
    }
}
