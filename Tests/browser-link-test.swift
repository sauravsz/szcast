import Darwin
import Foundation

@main
enum BrowserLinkTest {
    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func candidate(
        _ title: String,
        _ username: String,
        _ urls: [String],
        source: BrowserCredentialSource = .keesz,
        password: Bool = true,
        bin: Bool = false,
        reprompt: Bool = false
    ) -> BrowserCredentialCandidate {
        BrowserCredentialCandidate(
            source: source,
            id: UUID().uuidString,
            title: title,
            username: username,
            urls: urls,
            hasPassword: password,
            isInRecycleBin: bin,
            reprompt: reprompt)
    }

    static func main() throws {
        guard let example = BrowserSite("example.com"),
            let wwwExample = BrowserSite("www.example.com"),
            let loginExample = BrowserSite("login.example.com"),
            let evilGithub = BrowserSite("evil.github.io")
        else {
            fputs("FAIL: test sites failed to parse\n", stderr)
            exit(1)
        }

        let entries = [
            candidate("Exact", "alice@example.com", ["https://example.com/login"]),
            candidate("WWW", "bob@example.com", ["https://www.example.com/signin"]),
            candidate("BareHost", "carol@example.com", ["example.com"]),
            candidate("Subdomain", "sub@example.com", ["https://login.example.com/auth"]),
            candidate("Trash", "old@example.com", ["https://example.com"], bin: true),
            candidate("Empty", "", ["https://example.com"], password: false),
            candidate("GoodPages", "dev@example.com", ["https://good.github.io"]),
            candidate("OtherScheme", "ftp@example.com", ["ftp://example.com"]),
            candidate("BadURL", "bad@example.com", ["not a url"]),
            candidate(
                "MultiURI",
                "bw@example.com",
                ["https://other.invalid/path", "https://example.com/sso"],
                source: .bitwarden,
                reprompt: true)
        ]

        let exampleMatches = BrowserSiteMatcher.match(entries: entries, for: example)
        check(
            exampleMatches.map(\.title) == ["BareHost", "Exact", "MultiURI", "WWW"],
            "expected exact + multi-URI + www ordering, got \(exampleMatches.map(\.title))")
        check(
            exampleMatches.first(where: { $0.title == "MultiURI" })?.source == .bitwarden
                && exampleMatches.first(where: { $0.title == "MultiURI" })?.reprompt == true,
            "multi-URI Bitwarden metadata preserved")

        let wwwMatches = BrowserSiteMatcher.match(entries: entries, for: wwwExample)
        check(
            wwwMatches.map(\.title) == ["WWW", "BareHost", "Exact", "MultiURI"],
            "www should rank exact host first")

        let loginMatches = BrowserSiteMatcher.match(entries: entries, for: loginExample)
        check(loginMatches.map(\.title) == ["Subdomain"], "subdomain must not match parent host entries")

        check(
            BrowserSiteMatcher.match(entries: entries, for: evilGithub).isEmpty,
            "shared suffix sibling must never match")

        let tieBreakers = [
            candidate("Portal", "me@example.com", ["https://example.com"], source: .keesz),
            candidate("Portal", "me@example.com", ["https://example.com"], source: .bitwarden)
        ]
        check(
            BrowserSiteMatcher.match(entries: tieBreakers, for: example).map(\.source) == [.bitwarden, .keesz],
            "identical rank/title/username should sort deterministically by source")

        let many = (0..<30).map { candidate("Entry \($0)", "u\($0)", ["https://example.com"]) }
        check(
            BrowserSiteMatcher.match(entries: many, for: example).count == BrowserSiteMatcher.maxMatches,
            "match count must be capped")

        check(
            candidate("GitHub", "alice", ["https://github.com"]).displayLabel == "GitHub · alice",
            "displayLabel formatting")
        check(
            candidate(String(repeating: "A", count: 200), "", ["https://github.com"]).displayLabel.count == 120,
            "displayLabel bounded")

        let req = BrowserLinkRequest(
            version: "2", action: "probe", requestID: UUID().uuidString,
            hostname: "example.com", vault: "bitwarden")
        let encodedReq = try BrowserLinkIPC.encodeFrame(req, limit: BrowserLinkIPC.maxRequestBytes)
        let decodedReq = try BrowserLinkIPC.decodeFrame(
            BrowserLinkRequest.self, from: encodedReq, limit: BrowserLinkIPC.maxRequestBytes)
        check(decodedReq == req && decodedReq?.vault == "bitwarden", "request frame roundtrip with vault")
        let truncated = try BrowserLinkIPC.decodeFrame(
            BrowserLinkRequest.self, from: encodedReq.dropLast())
        check(truncated == nil, "truncated frame rejected")

        let choicesReply = BrowserLinkResponse(
            requestID: req.requestID,
            status: "choices",
            count: "2",
            labels: ["Work · alice", "Bank · bob"],
            sources: ["keesz", "bitwarden"],
            reprompt: [false, true],
            canUnlock: true,
            lockedVaults: ["bitwarden"],
            unlockableVaults: ["bitwarden"])
        let choicesEncoded = try BrowserLinkIPC.encodeFrame(choicesReply)
        let choicesDecoded = try BrowserLinkIPC.decodeFrame(BrowserLinkResponse.self, from: choicesEncoded)
        check(
            choicesDecoded == choicesReply
                && choicesDecoded?.sources == ["keesz", "bitwarden"]
                && choicesDecoded?.reprompt == [false, true]
                && choicesDecoded?.unlockableVaults == ["bitwarden"],
            "unified choices metadata roundtrip")

        let oversized = BrowserLinkResponse(
            requestID: req.requestID, status: "credentials", username: "a",
            password: String(repeating: "x", count: BrowserLinkIPC.maxResponseBytes + 10))
        var threwOversized = false
        do { _ = try BrowserLinkIPC.encodeFrame(oversized) } catch { threwOversized = true }
        check(threwOversized, "oversized frame must throw")

        // AF_UNIX loopback + same-user peer check in an isolated temp folder.
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-bl-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(
            at: tmpDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let sockURL = tmpDir.appendingPathComponent("bl.sock")
        guard let addr = BrowserLinkIPC.makeUnixAddress(path: sockURL.path) else {
            fputs("FAIL: socket path too long\n", stderr)
            exit(1)
        }
        let server = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        check(server >= 0, "socket creation")
        var mutableAddr = addr
        let bound = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        check(bound == 0 && Darwin.chmod(sockURL.path, 0o600) == 0 && Darwin.listen(server, 2) == 0, "listen setup")
        defer { Darwin.close(server) }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            var caddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let client = withUnsafeMutablePointer(to: &caddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(server, $0, &len) }
            }
            check(client >= 0 && BrowserLinkIPC.isSameUser(fd: client), "peer uid check")
            defer { Darwin.close(client) }
            guard let got = BrowserLinkIPC.readFrame(BrowserLinkRequest.self, fd: client),
                let replyFrame = try? BrowserLinkIPC.encodeFrame(
                    BrowserLinkResponse(requestID: got.requestID, status: "no-matches"))
            else { exit(1) }
            check(got == req, "unix roundtrip request")
            check(BrowserLinkIPC.writeAll(fd: client, data: replyFrame), "unix write reply")
        }
        let reply = BrowserLinkIPC.send(req, to: sockURL, timeoutSeconds: 5)
        group.wait()
        check(reply?.status == "no-matches" && reply?.requestID == req.requestID, "unix roundtrip response")

        print("OK: browser-link Swift checks passed")
    }
}
