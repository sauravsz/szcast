import Foundation

@main
struct AutofillPolicyTest {
    static func main() {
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
        print("PASS  Autofill policy")
    }
}
