import Darwin
import Foundation
import SzcastBrowserLinkCore
import Testing

@Suite("SzcastBrowserLinkCore")
struct BrowserLinkCoreTests {
    private func candidate(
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
            reprompt: reprompt
        )
    }

    @Test("BrowserSite validates hostnames, HTTPS websites, and scheme links")
    func browserSiteParsingAndLinks() {
        #expect(BrowserSite("example.com")?.hostname == "example.com")
        #expect(BrowserSite("sub-1.example.co.uk")?.hostname == "sub-1.example.co.uk")
        #expect(BrowserSite("localhost") == nil)
        #expect(BrowserSite("-bad.example.com") == nil)
        #expect(BrowserSite("127.0.0.1") == nil)
        #expect(BrowserSite("UPPER.COM") == nil)

        #expect(BrowserSite(website: "  https://EXAMPLE.com/login  ")?.hostname == "example.com")
        #expect(BrowserSite(website: "github.com")?.hostname == "github.com")
        #expect(BrowserSite(website: "http://example.com") == nil)
        #expect(BrowserSite(website: "https://user:pass@example.com") == nil)
        #expect(BrowserSite(website: "https://example.com:8443") == nil)
        #expect(BrowserSite(website: "//example.com") == nil)

        let site = BrowserSite("example.com")
        let link = site?.link(scheme: "szcast")
        #expect(link?.absoluteString == "szcast://browser-site/example.com")
        #expect(link.flatMap { BrowserSite(link: $0, scheme: "szcast") }?.hostname == "example.com")
        #expect(link.flatMap { BrowserSite(link: $0, scheme: "szcast-dev") } == nil)
    }

    @Test("BrowserSiteList parses deduplicated sorted HTTPS hosts and enforces limits")
    func browserSiteListParsingAndBundleIDs() {
        let parsed = BrowserSiteList.parse("\n  https://b.example.com/path \n a.example.com \n b.example.com \n")
        #expect(parsed == ["a.example.com", "b.example.com"])
        #expect(BrowserSiteList.parse("http://insecure.example.com") == nil)

        let overLimit = (0..<129).map { "site\($0).example.com" }.joined(separator: "\n")
        #expect(BrowserSiteList.parse(overLimit) == nil)
        #expect(BrowserSiteList(bundleID: "com.sauravsz.szcast") != nil)
        #expect(BrowserSiteList(bundleID: "com.sauravsz.szcast.dev") != nil)
        #expect(BrowserSiteList(bundleID: "com.example.other") == nil)
    }

    @Test("BrowserSiteMatcher ranks exact before www and blocks subdomain leaks")
    func siteMatcherRankingAndIsolation() throws {
        let example = try #require(BrowserSite("example.com"))
        let wwwExample = try #require(BrowserSite("www.example.com"))
        let loginExample = try #require(BrowserSite("login.example.com"))
        let evilGithub = try #require(BrowserSite("evil.github.io"))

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
                reprompt: true
            )
        ]

        let exampleMatches = BrowserSiteMatcher.match(entries: entries, for: example)
        #expect(exampleMatches.map(\.title) == ["BareHost", "Exact", "MultiURI", "WWW"])
        let multi = try #require(exampleMatches.first { $0.title == "MultiURI" })
        #expect(multi.source == .bitwarden && multi.reprompt)

        #expect(BrowserSiteMatcher.match(entries: entries, for: wwwExample).map(\.title) == [
            "WWW", "BareHost", "Exact", "MultiURI"
        ])
        #expect(BrowserSiteMatcher.match(entries: entries, for: loginExample).map(\.title) == ["Subdomain"])
        #expect(BrowserSiteMatcher.match(entries: entries, for: evilGithub).isEmpty)

        let tieBreakers = [
            candidate("Portal", "me@example.com", ["https://example.com"], source: .keesz),
            candidate("Portal", "me@example.com", ["https://example.com"], source: .bitwarden)
        ]
        #expect(BrowserSiteMatcher.match(entries: tieBreakers, for: example).map(\.source) == [.bitwarden, .keesz])

        let many = (0..<30).map { candidate("Entry \($0)", "u\($0)", ["https://example.com"]) }
        #expect(BrowserSiteMatcher.match(entries: many, for: example).count == BrowserSiteMatcher.maxMatches)

        #expect(candidate("GitHub", "alice", ["https://github.com"]).displayLabel == "GitHub · alice")
        #expect(candidate(String(repeating: "A", count: 200), "", ["https://github.com"]).displayLabel.count == 120)
    }

    @Test("BrowserLinkIPC roundtrips framed JSON, rejects truncation/oversize, and completes AF_UNIX loopback")
    func ipcFramingAndUnixLoopback() throws {
        let req = BrowserLinkRequest(
            version: "2", action: "probe", requestID: UUID().uuidString,
            hostname: "example.com", vault: "bitwarden"
        )
        let encodedReq = try BrowserLinkIPC.encodeFrame(req, limit: BrowserLinkIPC.maxRequestBytes)
        let decodedReq = try BrowserLinkIPC.decodeFrame(
            BrowserLinkRequest.self, from: encodedReq, limit: BrowserLinkIPC.maxRequestBytes
        )
        #expect(decodedReq == req && decodedReq?.vault == "bitwarden")
        #expect(try BrowserLinkIPC.decodeFrame(BrowserLinkRequest.self, from: encodedReq.dropLast()) == nil)

        let choicesReply = BrowserLinkResponse(
            requestID: req.requestID,
            status: "choices",
            count: "2",
            labels: ["Work · alice", "Bank · bob"],
            sources: ["keesz", "bitwarden"],
            reprompt: [false, true],
            canUnlock: true,
            lockedVaults: ["bitwarden"],
            unlockableVaults: ["bitwarden"]
        )
        let choicesEncoded = try BrowserLinkIPC.encodeFrame(choicesReply)
        let choicesDecoded = try BrowserLinkIPC.decodeFrame(BrowserLinkResponse.self, from: choicesEncoded)
        #expect(choicesDecoded == choicesReply)
        #expect(choicesDecoded?.sources == ["keesz", "bitwarden"])
        #expect(choicesDecoded?.reprompt == [false, true])
        #expect(choicesDecoded?.unlockableVaults == ["bitwarden"])

        let oversized = BrowserLinkResponse(
            requestID: req.requestID, status: "credentials", username: "a",
            password: String(repeating: "x", count: BrowserLinkIPC.maxResponseBytes + 10)
        )
        #expect(throws: CocoaError.self) {
            _ = try BrowserLinkIPC.encodeFrame(oversized)
        }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-bl-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(
            at: tmpDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let sockURL = tmpDir.appendingPathComponent("bl.sock")
        let addr = try #require(BrowserLinkIPC.makeUnixAddress(path: sockURL.path))
        let server = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(server >= 0)
        defer { Darwin.close(server) }
        var mutableAddr = addr
        let bound = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bound == 0 && Darwin.chmod(sockURL.path, 0o600) == 0 && Darwin.listen(server, 2) == 0)

        let group = DispatchGroup()
        group.enter()
        var serverReceived: BrowserLinkRequest?
        var sameUser = false
        var wroteReply = false
        let box = SendableLoopbackBox()
        DispatchQueue.global().async {
            defer { group.leave() }
            var caddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let client = withUnsafeMutablePointer(to: &caddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(server, $0, &len) }
            }
            guard client >= 0 else { return }
            defer { Darwin.close(client) }
            let peerOK = BrowserLinkIPC.isSameUser(fd: client)
            guard let got = BrowserLinkIPC.readFrame(BrowserLinkRequest.self, fd: client),
                let replyFrame = try? BrowserLinkIPC.encodeFrame(
                    BrowserLinkResponse(requestID: got.requestID, status: "no-matches"))
            else { return }
            let written = BrowserLinkIPC.writeAll(fd: client, data: replyFrame)
            box.record(request: got, sameUser: peerOK, wroteReply: written)
        }
        let reply = BrowserLinkIPC.send(req, to: sockURL, timeoutSeconds: 5)
        group.wait()
        (serverReceived, sameUser, wroteReply) = box.snapshot()
        #expect(sameUser)
        #expect(wroteReply)
        #expect(serverReceived == req)
        #expect(reply?.status == "no-matches" && reply?.requestID == req.requestID)
    }
}

private final class SendableLoopbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: BrowserLinkRequest?
    private var sameUser = false
    private var wroteReply = false

    func record(request: BrowserLinkRequest, sameUser: Bool, wroteReply: Bool) {
        lock.lock()
        self.request = request
        self.sameUser = sameUser
        self.wroteReply = wroteReply
        lock.unlock()
    }

    func snapshot() -> (BrowserLinkRequest?, Bool, Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (request, sameUser, wroteReply)
    }
}
