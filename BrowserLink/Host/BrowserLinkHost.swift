import AppKit
import Darwin
import Foundation
import LocalAuthentication
#if canImport(SzcastBrowserLinkCore)
import SzcastBrowserLinkCore
#endif

/// Bridges browser native-messaging stdio to szcast's same-user local autofill socket.
@main
struct BrowserLinkHost {
    private static let firefoxID = "browser-link@szcast.app"

    static func acceptsCaller(_ args: [String]) -> Bool {
        if args.count == 3, args[2] == firefoxID {
            return args[1].hasSuffix("/com.sauravsz.szcast.browser.json")
        }
        guard args.count == 2, args[1].hasPrefix("chrome-extension://"), args[1].hasSuffix("/") else {
            return false
        }
        let id = args[1].dropFirst("chrome-extension://".count).dropLast()
        return id.utf8.count == 32 && id.utf8.allSatisfy { (97...112).contains($0) }
    }

    static func readMessage() -> [String: String]? {
        BrowserLinkIPC.readFrame([String: String].self, fd: STDIN_FILENO, limit: BrowserLinkIPC.maxRequestBytes)
    }

    private static func write<T: Encodable>(_ value: T) {
        guard let frame = try? BrowserLinkIPC.encodeFrame(value, limit: BrowserLinkIPC.maxResponseBytes) else { return }
        BrowserLinkIPC.writeAll(fd: STDOUT_FILENO, data: frame)
    }

    private static func reply(_ status: String) {
        write(["status": status])
    }

    private static func appContext() -> (app: URL, bundleID: String, scheme: String)? {
        let helper = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let app = helper.resolvingSymlinksInPath().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", let bundleID = Bundle(url: app)?.bundleIdentifier else {
            return nil
        }
        switch bundleID {
        case "com.sauravsz.szcast": return (app, bundleID, "szcast")
        case "com.sauravsz.szcast.dev": return (app, bundleID, "szcast-dev")
        default: return nil
        }
    }

    private static func redeemAfterAck(
        requestID: String, site: BrowserSite, maxIndex: Int, deadlineSeconds: Int, socketURL: URL
    ) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(deadlineSeconds))
        guard let choice = readMessage() else { return }
        handleSelect(choice, requestID: requestID, site: site, maxIndex: maxIndex, deadline: deadline, socketURL: socketURL)
    }

    private static func handleSelect(
        _ choice: [String: String], requestID: String, site: BrowserSite,
        maxIndex: Int, deadline: ContinuousClock.Instant, socketURL: URL
    ) {
        guard choice.count == 5, choice["action"] == "select", choice["version"] == "2",
            choice["requestID"] == requestID, choice["hostname"] == site.hostname,
            let raw = choice["index"], let index = Int(raw), String(index) == raw,
            (0..<maxIndex).contains(index), ContinuousClock.now < deadline
        else {
            return write(BrowserLinkResponse(requestID: requestID, status: "rejected"))
        }
        let redeem = BrowserLinkRequest(
            version: "2", action: "redeem", requestID: requestID, hostname: site.hostname, index: raw)
        let response = BrowserLinkIPC.send(redeem, to: socketURL, timeoutSeconds: 45)
            ?? BrowserLinkResponse(requestID: requestID, status: "rejected")
        write(response)
    }

    private static func parsedUnlockVault(
        _ message: [String: String], id: String, hostname: String
    ) -> (valid: Bool, vault: String?) {
        guard message["action"] == "unlock", message["version"] == "2",
            message["requestID"] == id, message["hostname"] == hostname
        else {
            return (false, nil)
        }
        if message.count == 4 {
            return (true, nil)
        }
        guard message.count == 5,
            let vault = message["vault"],
            BrowserCredentialSource(rawValue: vault) != nil
        else {
            return (false, nil)
        }
        return (true, vault)
    }

    private static func handleInline(
        _ message: [String: String], site: BrowserSite, socketURL: URL
    ) {
        guard message.count == 4, let id = message["requestID"], UUID(uuidString: id) != nil else {
            return reply("rejected")
        }
        guard message["version"] == "2" else {
            return write(BrowserLinkResponse(requestID: id, status: "unsupported-version"))
        }
        let statusRequest = BrowserLinkRequest(
            version: "2", action: "inline-status", requestID: id, hostname: site.hostname)
        guard var response = BrowserLinkIPC.send(statusRequest, to: socketURL, timeoutSeconds: 5) else {
            return write(BrowserLinkResponse(requestID: id, status: "provider-unavailable"))
        }
        write(response)
        var deadline = ContinuousClock.now.advanced(by: .seconds(60))
        var remainingUnlocks = BrowserCredentialSource.allCases.count

        while true {
            let canAcceptUnlock = remainingUnlocks > 0
                && (response.canUnlock == true || (response.unlockableVaults?.isEmpty == false))
            let canAcceptSelect = response.status == "choices"
            guard (response.status == "locked" && canAcceptUnlock) || canAcceptSelect else { return }
            guard let next = readMessage(), ContinuousClock.now < deadline else { return }

            if next["action"] == "unlock" {
                let parsed = parsedUnlockVault(next, id: id, hostname: site.hostname)
                guard parsed.valid, canAcceptUnlock else {
                    return write(BrowserLinkResponse(requestID: id, status: "rejected"))
                }
                remainingUnlocks -= 1
                let probe = BrowserLinkRequest(
                    version: "2", action: "probe", requestID: id, hostname: site.hostname, vault: parsed.vault)
                guard let updated = BrowserLinkIPC.send(probe, to: socketURL, timeoutSeconds: 45) else {
                    return write(BrowserLinkResponse(requestID: id, status: "provider-unavailable"))
                }
                response = updated
                write(response)
                deadline = ContinuousClock.now.advanced(by: .seconds(60))
                continue
            }

            guard canAcceptSelect,
                let rawCount = response.count,
                let count = Int(rawCount),
                (1...BrowserSiteMatcher.maxMatches).contains(count)
            else {
                return write(BrowserLinkResponse(requestID: id, status: "rejected"))
            }
            handleSelect(next, requestID: id, site: site, maxIndex: count, deadline: deadline, socketURL: socketURL)
            return
        }
    }

    private static func handleLookup(
        _ message: [String: String], site: BrowserSite, socketURL: URL
    ) {
        guard message.count == 4, let id = message["requestID"], UUID(uuidString: id) != nil else {
            return reply("rejected")
        }
        guard message["version"] == "2" else {
            return write(BrowserLinkResponse(requestID: id, status: "unsupported-version"))
        }
        let probe = BrowserLinkRequest(
            version: "2", action: "probe", requestID: id, hostname: site.hostname)
        guard let response = BrowserLinkIPC.send(probe, to: socketURL, timeoutSeconds: 45) else {
            return write(BrowserLinkResponse(requestID: id, status: "provider-unavailable"))
        }
        write(response)
        guard response.status == "choices",
            let rawCount = response.count,
            let count = Int(rawCount),
            (1...BrowserSiteMatcher.maxMatches).contains(count)
        else { return }
        redeemAfterAck(requestID: id, site: site, maxIndex: count, deadlineSeconds: 45, socketURL: socketURL)
    }

    private static func handleAutoFill(
        _ message: [String: String], site: BrowserSite, socketURL: URL
    ) {
        guard message.count == 4, let id = message["requestID"], UUID(uuidString: id) != nil else {
            return reply("rejected")
        }
        guard message["version"] == "2" else {
            return write(BrowserLinkResponse(requestID: id, status: "unsupported-version"))
        }
        let probe = BrowserLinkRequest(
            version: "2", action: "auto-probe", requestID: id, hostname: site.hostname)
        guard let response = BrowserLinkIPC.send(probe, to: socketURL, timeoutSeconds: 45) else {
            return write(BrowserLinkResponse(requestID: id, status: "no-matches"))
        }
        write(response)
        guard response.status == "auto-fill-ready" else { return }
        redeemAfterAck(requestID: id, site: site, maxIndex: 1, deadlineSeconds: 15, socketURL: socketURL)
    }

    @MainActor
    private static func authorize(_ site: BrowserSite, list: BrowserSiteList) async -> Bool {
        guard (try? list.read().contains(site.hostname)) == true else { return false }
        let gate = list.directory.appendingPathComponent("prompt.lock")
        let descriptor = Darwin.open(gate.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        var state = stat()
        guard fstat(descriptor, &state) == 0,
            state.st_size == 0 || time(nil) - state.st_mtimespec.tv_sec >= 60
        else { return false }
        let context = LAContext()
        defer { context.invalidate() }
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
            context.biometryType == .touchID
        else { return false }
        var marker: UInt8 = 1
        guard pwrite(descriptor, &marker, 1, 0) == 1 else { return false }
        let reason = "szcast Browser Link · " + site.hostname
        let approved = try? await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        return approved == true && (try? list.read().contains(site.hostname)) == true
    }

    @MainActor
    static func main() async {
        guard acceptsCaller(CommandLine.arguments), let message = readMessage(),
            let hostname = message["hostname"], let site = BrowserSite(hostname)
        else { return reply("rejected") }
        guard let context = appContext(), let siteList = BrowserSiteList(bundleID: context.bundleID) else {
            return reply("unavailable")
        }
        let action = message["action"]
        if action == "inline" {
            handleInline(message, site: site, socketURL: siteList.socketURL)
            return
        }
        if action == "lookup" {
            handleLookup(message, site: site, socketURL: siteList.socketURL)
            return
        }
        if action == "auto-fill" {
            handleAutoFill(message, site: site, socketURL: siteList.socketURL)
            return
        }
        guard message.count == 2, action == "search-site" || action == "authorize-site" else {
            return reply("rejected")
        }
        if action == "authorize-site" {
            guard await authorize(site, list: siteList) else { return reply("skipped") }
            return reply("confirmed")
        }
        guard let link = site.link(scheme: context.scheme) else { return reply("rejected") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        do {
            _ = try await NSWorkspace.shared.open([link], withApplicationAt: context.app, configuration: configuration)
            reply("handed-off")
        } catch {
            reply("unavailable")
        }
    }
}
