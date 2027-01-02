import Foundation

private actor MockRemoteRunner: RemoteProcessRunning {
    struct Call: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
        let environment: CompletionProcessEnvironment
        let stdinData: Data?
        let timeout: TimeInterval
    }

    private(set) var calls: [Call] = []
    private var responses: [RemoteProcessOutput] = []
    private var defaultOutput: RemoteProcessOutput = RemoteProcessOutput(
        status: .exited(255),
        stdout: Data(),
        stderr: Data("connection refused".utf8))

    func enqueue(_ output: RemoteProcessOutput) {
        responses.append(output)
    }

    func setDefault(_ output: RemoteProcessOutput) {
        defaultOutput = output
    }

    func callCount() -> Int {
        calls.count
    }

    func lastCall() -> Call? {
        calls.last
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: CompletionProcessEnvironment,
        stdinData: Data?,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) async -> RemoteProcessOutput {
        _ = maxOutputBytes
        calls.append(
            Call(
                executablePath: executablePath,
                arguments: arguments,
                environment: environment,
                stdinData: stdinData,
                timeout: timeout))
        if !responses.isEmpty {
            return responses.removeFirst()
        }
        return defaultOutput
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ start: Date) {
        self.value = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        value = value.addingTimeInterval(seconds)
    }
}

@main
struct CompletionRemoteTest {
    nonisolated(unsafe) static var passes = 0
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        testSSHClassifierAcceptsDirectSessions()
        testSSHClassifierRejectsDisallowedAndInjectedForms()
        testSSHArgumentBuilderHardening()
        testRexHostMatchingAndValidation()
        testProtocolRoundTripAndValidationErrors()
        testRexDeliveryModeClassifier()
        await testLocalitySplitAndNoFallbackGuarantee()
        await testCacheTTLHostCWDAndForceRescan()
        testRexForegroundRouting()
        await testRexPaneContextResolution()
        await testSystemRunnerTimeoutAndCancellation()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    // MARK: - SSH Classifier

    private static func testSSHClassifierAcceptsDirectSessions() {
        let simple = CompletionRemoteProtocol.classifySSHSession(args: ["ssh", "mac-mini.local"])
        expect(
            simple == .accepted(
                SSHRemoteSessionSpec(
                    destination: "mac-mini.local",
                    user: nil,
                    host: "mac-mini.local",
                    port: nil,
                    identityFile: nil)),
            "Plain ssh host should be accepted")

        let userHost = CompletionRemoteProtocol.classifySSHSession(args: ["/usr/bin/ssh", "alice@studio.local"])
        expect(
            userHost.spec?.user == "alice" && userHost.spec?.host == "studio.local",
            "user@host with full ssh path should be accepted")

        let withFlags = CompletionRemoteProtocol.classifySSHSession(
            args: [
                "ssh", "-4", "-tt", "-v", "-p", "2222", "-l", "bob",
                "-i", "/Users/bob/.ssh/id_ed25519",
                "-o", "ControlMaster=no",
                "-o", "ControlPath=none",
                "-o", "ControlPersist=no",
                "-o", "ServerAliveInterval=30",
                "dev-mac.local"
            ])
        expect(
            withFlags.spec == SSHRemoteSessionSpec(
                destination: "bob@dev-mac.local",
                user: "bob",
                host: "dev-mac.local",
                port: 2222,
                identityFile: "/Users/bob/.ssh/id_ed25519"),
            "Direct ssh with -p, -l, -i, and safe flags should be accepted")

        let attached = CompletionRemoteProtocol.classifySSHSession(
            args: ["ssh", "-p2200", "-lcharlie", "-oPort=2201", "-oProxyJump=none", "mini"])
        expect(
            attached.spec?.user == "charlie" && attached.spec?.port == 2201,
            "Attached short flags and disabling ProxyJump=none should be accepted")

        let bare = CompletionRemoteProtocol.classifySSHSession(args: ["alice@mac.local"])
        expect(bare.spec?.normalizedHostKey == "alice@mac.local", "Bare user@host without argv[0] should be accepted")

        let ipv6Bracketed = CompletionRemoteProtocol.classifySSHSession(args: ["ssh", "alice@[::1]"])
        expect(ipv6Bracketed.spec?.host == "[::1]", "Bracketed IPv6 host should be accepted")

        let ipv6Bare = CompletionRemoteProtocol.classifySSHSession(args: ["ssh", "fe80::1%en0"])
        expect(ipv6Bare.spec?.host == "fe80::1%en0", "Bare IPv6 host should be accepted")

        let doubleDash = CompletionRemoteProtocol.classifySSHSession(args: ["ssh", "--", "studio.local"])
        expect(doubleDash.spec?.host == "studio.local", "-- before valid host should be accepted")
    }

    private static func testSSHClassifierRejectsDisallowedAndInjectedForms() {
        let cases: [([String], SSHRejectionReason, String)] = [
            ([], .emptyArgs, "empty args"),
            (["ssh"], .missingDestination, "missing destination"),
            (["ssh", "-V"], .missingDestination, "flags only without destination"),
            (["mosh", "mac.local"], .unsupportedCommand("mosh"), "mosh"),
            (["/opt/homebrew/bin/mosh", "mac.local"], .unsupportedCommand("mosh"), "full path mosh"),
            (["et", "mac.local"], .unsupportedCommand("et"), "eternal terminal"),
            (["autossh", "mac.local"], .unsupportedCommand("autossh"), "autossh"),
            (["sshpass", "-p", "pw", "ssh", "mac"], .unsupportedCommand("sshpass"), "sshpass"),
            (["ssh", "-J", "bastion", "target"], .jumpHost, "-J jump host"),
            (["ssh", "-Jbastion", "target"], .jumpHost, "attached -J jump host"),
            (["ssh", "-o", "ProxyJump=bastion", "target"], .jumpHost, "ProxyJump option"),
            (["ssh", "-oProxyJump=bastion", "target"], .jumpHost, "attached ProxyJump option"),
            (["ssh", "-o", "ProxyCommand=nc %h %p", "target"], .proxyCommand, "ProxyCommand option"),
            (["ssh", "-M", "mac"], .controlMultiplexing, "-M ControlMaster"),
            (["ssh", "-S", "/tmp/ssh.sock", "mac"], .controlMultiplexing, "-S ControlPath"),
            (["ssh", "-O", "check", "mac"], .controlMultiplexing, "-O mux control"),
            (["ssh", "-o", "ControlMaster=yes", "mac"], .controlMultiplexing, "ControlMaster=yes"),
            (["ssh", "-o", "ControlMaster=auto", "mac"], .controlMultiplexing, "ControlMaster=auto"),
            (["ssh", "-o", "ControlPath=/tmp/sock", "mac"], .controlMultiplexing, "ControlPath non-none"),
            (["ssh", "-o", "ControlPersist=10m", "mac"], .controlMultiplexing, "ControlPersist non-no"),
            (["ssh", "-W", "host:22", "bastion"], .tunnelOrForwarding, "-W stdio forward"),
            (["ssh", "-L", "8080:localhost:80", "mac"], .tunnelOrForwarding, "-L local forward"),
            (["ssh", "-R", "9090:localhost:90", "mac"], .tunnelOrForwarding, "-R remote forward"),
            (["ssh", "-D", "1080", "mac"], .tunnelOrForwarding, "-D dynamic forward"),
            (["ssh", "-N", "mac"], .tunnelOrForwarding, "-N no command"),
            (["ssh", "-f", "mac"], .tunnelOrForwarding, "-f background"),
            (["ssh", "bastion", "ssh", "inner"], .nestedMultiHopSSH, "nested ssh args"),
            (["ssh", "bastion", "ssh inner"], .nestedMultiHopSSH, "nested ssh string"),
            (["ssh", "bastion", "sh -c 'mosh inner'"], .nestedMultiHopSSH, "nested mosh command"),
            (["ssh", "mac", "ls -la"], .nonInteractiveRemoteCommand, "non-interactive command"),
            (["ssh", "--", "-oProxyCommand=evil"], .invalidHostToken("-oProxyCommand=evil"), "leading dash after --"),
            (["ssh", "host;id"], .invalidHostToken("host;id"), "semicolon metacharacter"),
            (["ssh", "host|cat"], .invalidHostToken("host|cat"), "pipe metacharacter"),
            (["ssh", "host$(id)"], .invalidHostToken("host$(id)"), "command substitution"),
            (["ssh", "host`id`"], .invalidHostToken("host`id`"), "backtick substitution"),
            (["ssh", "host with space"], .invalidHostToken("host with space"), "whitespace in host"),
            (["ssh", "user;x@host"], .invalidUserToken("user;x"), "metacharacter in user"),
            (["ssh", "ssh://mac.local"], .invalidHostToken("ssh://mac.local"), "url syntax in host"),
            (["ssh", "-p", "0", "mac"], .invalidPort("-p"), "port 0"),
            (["ssh", "-p", "70000", "mac"], .invalidPort("-p"), "port out of range"),
            (["ssh", "-o", "LocalCommand=id", "mac"], .unsupportedOption("-o localcommand"), "LocalCommand rejected"),
            (["ssh", "-F", "/tmp/ssh_config", "mac"], .unsupportedOption("-F"), "-F config override rejected")
        ]

        for (args, expected, label) in cases {
            let actual = CompletionRemoteProtocol.classifySSHSession(args: args)
            expect(actual == .rejected(expected), "\(label): expected \(expected), got \(actual)")
        }
    }

    private static func testSSHArgumentBuilderHardening() {
        let spec = SSHRemoteSessionSpec(
            destination: "alice@mac.local",
            user: "alice",
            host: "mac.local",
            port: 2222,
            identityFile: "/Users/alice/.ssh/id_ed25519")
        let argv = CompletionRemoteProtocol.buildSSHArguments(spec: spec, connectTimeoutSeconds: 4)
        expect(argv.contains("BatchMode=yes"), "argv must enforce BatchMode=yes")
        expect(argv.contains("NumberOfPasswordPrompts=0"), "argv must disable password prompts")
        expect(argv.contains("ConnectTimeout=4"), "argv must set ConnectTimeout")
        expect(argv.contains("ControlMaster=no"), "argv must disable ControlMaster")
        expect(argv.contains("ControlPath=none"), "argv must disable ControlPath")
        expect(argv.contains("ClearAllForwardings=yes"), "argv must clear forwardings")
        expect(argv.contains("-p") && argv.contains("2222"), "argv must forward port")
        expect(argv.contains("-i") && argv.contains("/Users/alice/.ssh/id_ed25519"), "argv must forward key")
        expect(argv.suffix(3) == ["--", "alice@mac.local", CompletionRemoteProtocol.remoteHelperInvocationCommand],
               "argv must terminate options with -- before destination and fixed helper command")
    }

    // MARK: - Rex Hosts

    private static func testRexHostMatchingAndValidation() {
        let mappings = CompletionRemoteProtocol.parseRexHosts(fromRawEntries: [
            ["server": "Mac Studio", "ssh": "alice@studio.local"],
            ["server": "https://mini.local:8443", "ssh": "mini.local"],
            ["server": "ipv6-box", "ssh": "[::1]"],
            ["server": "bad-jump", "ssh": "-J bastion inner"],
            ["server": "bad-mosh", "ssh": "mosh mini.local"],
            ["server": "bad-inject", "ssh": "host;whoami"],
            ["server": "bad\nlabel", "ssh": "studio.local"],
            ["server": "bad-target", "ssh": "ssh\nstudio.local"]
        ])
        expect(mappings.count == 3, "parseRexHosts should keep only valid direct SSH targets")

        expect(
            RexHostMapping.match(server: "Mac Studio", in: mappings)?.ssh == "alice@studio.local",
            "Exact server match should succeed")
        expect(
            RexHostMapping.match(server: "mac studio", in: mappings)?.ssh == "alice@studio.local",
            "Case-insensitive server match should succeed")
        expect(
            RexHostMapping.match(server: "rex://MINI.LOCAL.:8443/ws", in: mappings)?.ssh == "mini.local",
            "URL scheme, trailing dot, and path should normalize")
        expect(
            RexHostMapping.match(server: "bob@mini.local", in: mappings)?.ssh == "mini.local",
            "Userinfo stripped when comparing host without explicit port")
        expect(
            RexHostMapping.match(server: "https://mini.local:9999", in: mappings) == nil,
            "Conflicting explicit ports must not match")
        expect(
            RexHostMapping.match(server: "unknown.local", in: mappings) == nil,
            "Unmatched server must return nil")
    }

    // MARK: - Protocol Codec

    private static func testProtocolRoundTripAndValidationErrors() {
        let request = CompletionRemoteRequest(
            cwd: "/Users/alice/repo",
            query: "src/",
            mode: .path,
            allowedSources: ["files", "path"],
            maxItems: 50,
            maxBranchAgeDays: 30,
            fileInsertionMode: "relative",
            caseSensitive: true)
        do {
            let encoded = try CompletionRemoteProtocol.encodeRequest(request)
            let decoded = try JSONDecoder().decode(CompletionRemoteRequest.self, from: encoded)
            expect(decoded == request, "CompletionRemoteRequest JSON round-trip should match")
        } catch {
            expect(false, "Request round-trip threw: \(error)")
        }

        let response = CompletionRemoteResponse(
            status: .ok,
            host: "studio.local",
            cwd: "/Users/alice/repo",
            projectRoot: "/Users/alice/repo",
            items: [
                CompletionRemoteItem(
                    id: "remote:file:README.md",
                    source: "files",
                    kind: "path",
                    key: "README.md",
                    label: "README.md",
                    filePath: "README.md")
            ],
            repoFiles: ["README.md"],
            projectConfig: CompletionRemoteProjectConfig(
                providers: ["files", "git"],
                maxBranchAgeDays: 60,
                caseSensitive: false,
                includePaths: ["docs"],
                customProviders: nil,
                warnings: nil),
            warnings: [],
            error: nil)
        if let data = try? JSONEncoder().encode(response) {
            let decoded = CompletionRemoteProtocol.decodeResponse(data)
            expect(decoded == .success(response), "CompletionRemoteResponse round-trip should match")
        } else {
            expect(false, "Failed to encode response")
        }

        expect(
            CompletionRemoteProtocol.decodeResponse(Data()) == .failure(.emptyResponse),
            "Empty response must be rejected")

        let badVersion = CompletionRemoteResponse(version: 99, status: .ok)
        if let data = try? JSONEncoder().encode(badVersion) {
            expect(
                CompletionRemoteProtocol.decodeResponse(data) == .failure(.versionMismatch(expected: 1, actual: 99)),
                "Protocol version mismatch must be rejected")
        }

        if case .failure(.malformedJSON) = CompletionRemoteProtocol.decodeResponse(Data("{not-json".utf8)) {
            expect(true, "Malformed JSON rejected")
        } else {
            expect(false, "Malformed JSON must fail")
        }

        let oversized = Data(repeating: 0x20, count: 128)
        expect(
            CompletionRemoteProtocol.decodeResponse(oversized, maxBytes: 64) == .failure(.oversizedResponse(128)),
            "Oversized response must be rejected")

        let tooManyItems = (0..<(CompletionRemoteProtocol.maxItemsPerResponse + 5)).map { idx in
            CompletionRemoteItem(id: "r:\(idx)", source: "files", kind: "path", key: "f\(idx)", label: "f\(idx)")
        }
        let bulkyResponse = CompletionRemoteResponse(status: .ok, items: tooManyItems)
        if let data = try? JSONEncoder().encode(bulkyResponse),
            case .success(let capped) = CompletionRemoteProtocol.decodeResponse(data)
        {
            expect(
                capped.items.count == CompletionRemoteProtocol.maxItemsPerResponse,
                "Items above cap should be truncated to maxItemsPerResponse")
            expect(!capped.warnings.isEmpty, "Truncation must append a warning")
        } else {
            expect(false, "Failed to decode bulky response")
        }
    }

    // MARK: - Rex Delivery Classifier

    private static func testRexDeliveryModeClassifier() {
        func mode(_ text: String) -> CompletionRexDeliveryMode {
            CompletionRemoteProtocol.classifyRexDeliveryMode(
                isProviderOutput: false, rawTemplate: "{{nested}}", expandedText: text)
        }
        expect(mode("café 雪\nsecond line") == .typedText, "type ordinary Unicode and multiline snippets")
        expect(mode(String(repeating: "a", count: 1_024)) == .typedText, "typed text limit is inclusive")
        expect(mode(String(repeating: "a", count: 1_025)) == .paste, "bound events after expansion")
        expect(mode("") == .paste, "empty expansions use the regular path")
        expect(mode("prefix\u{1B}[A") == .paste, "never type terminal escape sequences")
        expect(mode("a\rb") == .paste && mode("a\tb") == .paste, "never type return or tab controls")
        expect(
            CompletionRemoteProtocol.classifyRexDeliveryMode(
                isProviderOutput: false,
                rawTemplate: "line 1\nline 2\nline 3") == .typedText,
            "Multi-line snippet body must be typedText preserving newlines")
        expect(
            CompletionRemoteProtocol.classifyRexDeliveryMode(
                isProviderOutput: false,
                rawTemplate: "paste {{clipboard}} here") == .paste,
            "Template with {{clipboard}} must be pasted")
        expect(
            CompletionRemoteProtocol.classifyRexDeliveryMode(
                isProviderOutput: false,
                rawTemplate: "value {{ CLIPBOARD }}") == .paste,
            "Case-insensitive whitespace {{ CLIPBOARD }} must be pasted")
        expect(
            CompletionRemoteProtocol.classifyRexDeliveryMode(
                isProviderOutput: false,
                rawTemplate: "{{nested}}",
                containsClipboardReference: true) == .paste,
            "Nested clipboard reference must be pasted")
        expect(
            CompletionRemoteProtocol.classifyRexDeliveryMode(
                isProviderOutput: true,
                rawTemplate: "plain output") == .paste,
            "Custom provider output must be pasted")
    }

    // MARK: - Locality Split & No-Fallback Guarantee

    private static func testLocalitySplitAndNoFallbackGuarantee() async {
        let localItems: [CompletionItem] = [
            CompletionItem(id: "user:sig", source: .manual, kind: .text, key: "sig", label: "sig", expansion: "Best"),
            CompletionItem(id: "app:ll", source: .app, kind: .text, key: "ll", label: "ll", expansion: "ls -la"),
            CompletionItem(
                id: "url:docs", source: .url, kind: .url, key: "docs", label: "docs", url: "https://example.com"),
            CompletionItem(id: "laptop:file", source: .files, kind: .path, key: "laptop.swift", label: "laptop.swift"),
            CompletionItem(id: "laptop:branch", source: .branch, kind: .text, key: "laptop-br", label: "laptop-br"),
            CompletionItem(id: "laptop:npm", source: .npm, kind: .text, key: "laptop-npm", label: "laptop-npm"),
            CompletionItem(id: "laptop:skill", source: .skills, kind: .text, key: "laptop-sk", label: "laptop-sk"),
            CompletionItem(
                id: "laptop:custom", source: .custom("jira"), kind: .text, key: "LAP-1", label: "LAP-1")
        ]

        let spec = SSHRemoteSessionSpec(
            destination: "alice@studio.local",
            user: "alice",
            host: "studio.local",
            port: nil,
            identityFile: nil)
        let runner = MockRemoteRunner()
        let session = CompletionRemoteSession(runner: runner, sshExecutablePath: "/usr/bin/ssh", cacheTTL: 15)

        let okResponse = CompletionRemoteResponse(
            status: .ok,
            host: "studio.local",
            cwd: "/Users/alice/remote-app",
            projectRoot: "/Users/alice/remote-app",
            items: [
                CompletionRemoteItem(
                    id: "remote:file:App.swift",
                    source: "files",
                    kind: "path",
                    key: "App.swift",
                    label: "App.swift",
                    filePath: "Sources/App.swift"),
                CompletionRemoteItem(
                    id: "remote:env",
                    source: "files",
                    kind: "path",
                    key: ".env",
                    label: ".env",
                    filePath: ".env"),
                CompletionRemoteItem(
                    id: "remote:xss",
                    source: "url",
                    kind: "url",
                    key: "bad",
                    label: "bad",
                    url: "javascript:alert(1)"),
                CompletionRemoteItem(
                    id: "remote:branch:main",
                    source: "branch",
                    kind: "text",
                    key: "main",
                    label: "main")
            ],
            repoFiles: ["Sources/App.swift", ".env"])
        if let encoded = try? JSONEncoder().encode(okResponse) {
            await runner.enqueue(RemoteProcessOutput(status: .exited(0), stdout: encoded, stderr: Data()))
        }

        let successResult = await session.fetch(
            spec: spec,
            request: CompletionRemoteRequest(cwd: "/Users/alice/remote-app", mode: .scan))
        expect(!successResult.failed, "Remote success must not be marked failed")
        expect(successResult.repoFiles == ["Sources/App.swift"], "Sensitive remote repoFiles must be filtered")

        let mergedOK = CompletionRemoteSession.mergeLocality(localItems: localItems, remoteResult: successResult)
        let okIDs = Set(mergedOK.map(\.id))
        expect(okIDs.contains("user:sig") && okIDs.contains("app:ll") && okIDs.contains("url:docs"),
               "Local snippets/app/url must stay available in remote session")
        expect(okIDs.contains("remote:file:App.swift") && okIDs.contains("remote:branch:main"),
               "Remote project items must be merged")
        expect(!okIDs.contains("remote:env") && !okIDs.contains("remote:xss"),
               "Sensitive paths and unsafe URL schemes from remote must be filtered")
        expect(!okIDs.contains("laptop:file") && !okIDs.contains("laptop:branch")
               && !okIDs.contains("laptop:npm") && !okIDs.contains("laptop:skill")
               && !okIDs.contains("laptop:custom"),
               "Laptop project items must never leak into a remote session")

        // Verify failure, timeout, auth denied, and missing helper NEVER fall back to laptop files.
        let failureOutputs: [(RemoteProcessOutput, CompletionRemoteResponseStatus, String)] = [
            (RemoteProcessOutput(status: .exited(255), stdout: Data(), stderr: Data("No route".utf8)),
             .unreachable, "unreachable"),
            (RemoteProcessOutput(status: .exited(255), stdout: Data(), stderr: Data("Permission denied (publickey)".utf8)),
             .authDenied, "auth denied"),
            (RemoteProcessOutput(status: .exited(127), stdout: Data(), stderr: Data()),
             .helperMissing, "helper missing"),
            (RemoteProcessOutput(status: .timedOut, stdout: Data(), stderr: Data()),
             .timeout, "timeout"),
            (RemoteProcessOutput(status: .exited(0), stdout: Data("bad-json".utf8), stderr: Data()),
             .invalidProtocol, "malformed json")
        ]

        for (output, expectedStatus, label) in failureOutputs {
            await runner.enqueue(output)
            let failed = await session.fetch(
                spec: spec,
                request: CompletionRemoteRequest(cwd: "/Users/alice/\(label)", mode: .scan),
                forceRescan: true)
            expect(failed.failed, "\(label) should set failed=true")
            expect(failed.responseStatus == expectedStatus, "\(label) expected \(expectedStatus), got \(failed.responseStatus)")
            expect(failed.items.isEmpty && failed.repoFiles.isEmpty, "\(label) must return zero files")
            expect(
                failed.statusBanner == "studio.local unavailable — your snippets only",
                "\(label) must surface unavailable banner")
            expect(failed.errorItem?.kind == .permission, "\(label) must surface permission error row")

            let mergedFail = CompletionRemoteSession.mergeLocality(localItems: localItems, remoteResult: failed)
            let failIDs = Set(mergedFail.map(\.id))
            expect(failIDs.contains("user:sig"), "\(label) must keep local user snippets")
            expect(failIDs.contains("remote:error:studio.local"), "\(label) must include error row")
            expect(!failIDs.contains("laptop:file") && !failIDs.contains("laptop:branch"),
                   "\(label) must NEVER fall back to laptop files")
        }
    }

    // MARK: - Caching & Invalidation

    private static func testCacheTTLHostCWDAndForceRescan() async {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let runner = MockRemoteRunner()
        let okPayload = try? JSONEncoder().encode(
            CompletionRemoteResponse(
                status: .ok,
                host: "mini.local",
                cwd: "/repo-a",
                items: [
                    CompletionRemoteItem(id: "r:1", source: "files", kind: "path", key: "a.swift", label: "a.swift")
                ]))
        guard let okPayload else {
            expect(false, "Failed to encode cache fixture")
            return
        }
        await runner.setDefault(RemoteProcessOutput(status: .exited(0), stdout: okPayload, stderr: Data()))

        let session = CompletionRemoteSession(
            runner: runner,
            sshExecutablePath: "/usr/bin/ssh",
            cacheTTL: 10,
            now: { clock.now() })
        let hostA = SSHRemoteSessionSpec(destination: "mini.local", user: nil, host: "mini.local", port: nil, identityFile: nil)
        let hostB = SSHRemoteSessionSpec(destination: "pro.local", user: nil, host: "pro.local", port: nil, identityFile: nil)

        let reqA = CompletionRemoteRequest(cwd: "/repo-a", mode: .scan)
        let first = await session.fetch(spec: hostA, request: reqA)
        let count1 = await runner.callCount()
        expect(!first.fromCache && count1 == 1, "First fetch misses cache")

        clock.advance(by: 5)
        let second = await session.fetch(spec: hostA, request: reqA)
        let count2 = await runner.callCount()
        expect(second.fromCache && count2 == 1, "Second fetch within TTL hits cache")

        let otherCWD = await session.fetch(spec: hostA, request: CompletionRemoteRequest(cwd: "/repo-b", mode: .scan))
        let count3 = await runner.callCount()
        expect(!otherCWD.fromCache && count3 == 2, "CWD change misses cache")

        let otherHost = await session.fetch(spec: hostB, request: reqA)
        let count4 = await runner.callCount()
        expect(!otherHost.fromCache && count4 == 3, "Host change misses cache")

        let forced = await session.fetch(spec: hostA, request: reqA, forceRescan: true)
        let count5 = await runner.callCount()
        expect(!forced.fromCache && count5 == 4, "forceRescan invalidates host cache")

        clock.advance(by: 11)
        let expired = await session.fetch(spec: hostA, request: reqA)
        let count6 = await runner.callCount()
        expect(!expired.fromCache && count6 == 5, "Expired TTL misses cache")

        let liveReq = CompletionRemoteRequest(cwd: "/repo-a", query: "q", mode: .liveProvider, customProviderID: "jira")
        _ = await session.fetch(spec: hostA, request: liveReq)
        _ = await session.fetch(spec: hostA, request: liveReq)
        let count7 = await runner.callCount()
        expect(count7 == 7, "liveProvider requests must never be cached")
    }

    // MARK: - Rex Pane Context

    private static func testRexForegroundRouting() {
        func route(_ argv: [String]) -> RexPaneRoute? {
            let fixture = ["foreground": ["cwd": "/", "argv": argv] as [String: Any]]
            guard let data = try? JSONSerialization.data(withJSONObject: fixture) else { return nil }
            return RexRemotePaneContext.parse(from: data)?.route(mappings: [])
        }

        for executable in ["Ssh", "/usr/bin/SSH"] {
            expect(route([executable, "mini.local"])?.sshSpec?.host == "mini.local", "Recognize \(executable)")
            expect(route([executable]) == .unavailable, "Missing destination for \(executable) must fail closed")
        }
        for executable in ["zsh", "/bin/zsh", "myssh"] {
            expect(route([executable]) == .local, "\(executable) is not a remote session")
        }
        for executable in ["/opt/bin/MOSH", "mosh-client", "et", "eternal-terminal", "autossh", "sshpass",
                           "telnet", "slogin", "rsh"] {
            expect(route([executable, "mini.local"]) == .unavailable, "\(executable) must not enable local scanning")
        }

        let server = #"{"server_name":"Studio","foreground":{"argv":["SSH","mini.local"]}}"#
        let pane = RexRemotePaneContext.parse(from: Data(server.utf8))
        let mapping = RexHostMapping(server: "Studio", ssh: "studio.local")
        expect(pane?.route(mappings: [mapping]).sshSpec?.host == "studio.local", "Mapping overrides foreground SSH")
        expect(pane?.route(mappings: []) == .unavailable, "Foreground SSH cannot bypass unmapped remote metadata")
    }

    private static func testRexPaneContextResolution() async {
        let runner = MockRemoteRunner()
        let session = CompletionRemoteSession(
            runner: runner,
            sshExecutablePath: "/usr/bin/ssh",
            rexExecutablePath: "/usr/local/bin/rex")
        let mappings = [RexHostMapping(server: "studio.local:9000", ssh: "alice@studio.local")]

        let mappedJSON = """
        {
          "server": { "name": "Studio", "address": "https://studio.local:9000" },
          "foreground": { "cwd": "/Users/alice/work", "argv": ["zsh"] }
        }
        """
        await runner.enqueue(RemoteProcessOutput(status: .exited(0), stdout: Data(mappedJSON.utf8), stderr: Data()))
        let mappedResult = await session.resolveRexPaneContext(rexMappings: mappings)
        expect(mappedResult.pane?.cwd == "/Users/alice/work", "Rex pane CWD parsed")
        expect(mappedResult.route.sshSpec?.normalizedHostKey == "alice@studio.local", "Rex server matched via rex_hosts")
        let probe = await runner.lastCall()
        expect(probe?.environment == .rex, "The process probe must discard inherited Rex targeting")

        // The same pane without its mapping must not reuse a directory that also exists locally.
        let unmappedJSON = #"{"server":{"name":"Studio"},"foreground":{"cwd":"/","argv":["zsh"]}}"#
        let addressJSON = #"{"server_address":"studio.local:9000","foreground":{"cwd":"/"}}"#
        let unnamedRemote = #"{"remote":true,"foreground":{"cwd":"/"}}"#
        for fixture in [unmappedJSON, addressJSON, unnamedRemote, "{}", "not JSON"] {
            await runner.enqueue(RemoteProcessOutput(status: .exited(0), stdout: Data(fixture.utf8), stderr: Data()))
            let result = await session.resolveRexPaneContext(rexMappings: [])
            expect(result.route == .unavailable, "Unknown or unmapped Rex panes cannot enable local scanning")
        }
        let failed = await session.resolveRexPaneContext(rexMappings: [])
        expect(failed.route == .unavailable, "A missing Rex server cannot enable local scanning")

        let localJSON = #"{"foreground":{"cwd":"/","argv":["zsh"]}}"#
        await runner.enqueue(RemoteProcessOutput(status: .exited(0), stdout: Data(localJSON.utf8), stderr: Data()))
        let local = await session.resolveRexPaneContext(rexMappings: mappings)
        expect(local.route == .local && local.pane?.cwd == "/", "A local shell name is not an SSH destination")

        let directSSHJSON = """
        {
          "foreground": { "cwd": "/Users/bob", "argv": ["ssh", "-p", "2222", "bob@mini.local"] }
        }
        """
        await runner.enqueue(RemoteProcessOutput(status: .exited(0), stdout: Data(directSSHJSON.utf8), stderr: Data()))
        let directResult = await session.resolveRexPaneContext(rexMappings: [])
        expect(directResult.route.sshSpec?.normalizedHostKey == "bob@mini.local:2222", "Direct ssh foreground matched")

        let rejectedJumpJSON = """
        {
          "foreground": { "cwd": "/Users/bob", "argv": ["ssh", "-J", "bastion", "mini.local"] }
        }
        """
        await runner.enqueue(RemoteProcessOutput(status: .exited(0), stdout: Data(rejectedJumpJSON.utf8), stderr: Data()))
        let jumpResult = await session.resolveRexPaneContext(rexMappings: [])
        expect(jumpResult.route == .unavailable, "Rejected jump-host SSH must not fall back to local scanning")

        // Unified executable precedence: bundled Rex Server must win over PATH/rex.
        let fakeHome = "/tmp/fake-home"
        let fakeBundled = RexExecutableLocator.bundledPath(homeDirectory: fakeHome)
        let fakePathRex = "/opt/custom/bin/rex"
        let fakeEnv = ["PATH": "/opt/custom/bin:/usr/bin"]
        expect(
            RexExecutableLocator.resolve(
                homeDirectory: fakeHome,
                environment: fakeEnv,
                isExecutable: { $0 == fakeBundled || $0 == fakePathRex }
            ) == fakeBundled,
            "Bundled Rex Server binary takes precedence over PATH rex"
        )
        expect(
            RexExecutableLocator.resolve(
                homeDirectory: fakeHome,
                environment: fakeEnv,
                isExecutable: { $0 == fakePathRex }
            ) == fakePathRex,
            "Falls back to PATH rex when bundled binary is absent"
        )
        expect(
            RexExecutableLocator.resolve(
                homeDirectory: fakeHome,
                environment: ["PATH": "/empty"],
                isExecutable: { $0 == "/opt/homebrew/bin/rex" }
            ) == "/opt/homebrew/bin/rex",
            "Falls back to Homebrew rex when bundled and PATH are absent"
        )
        expect(
            RexExecutableLocator.resolve(
                homeDirectory: fakeHome,
                environment: fakeEnv,
                isExecutable: { _ in false }
            ) == nil,
            "Returns nil when no rex executable exists"
        )
    }

    // MARK: - Timeout & Cancellation

    private static func testSystemRunnerTimeoutAndCancellation() async {
        let runner = SystemRemoteProcessRunner(killGracePeriod: 0.05)

        let timedOut = await runner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 10"],
            stdinData: nil,
            timeout: 0.15,
            maxOutputBytes: 1_024)
        expect(timedOut.status == .timedOut, "SystemRemoteProcessRunner must enforce bounded timeout")

        let task = Task {
            await runner.run(
                executablePath: "/bin/sh",
                arguments: ["-c", "sleep 10"],
                stdinData: nil,
                timeout: 5.0,
                maxOutputBytes: 1_024)
        }
        try? await Task.sleep(for: .milliseconds(80))
        task.cancel()
        let cancelled = await task.value
        expect(cancelled.status == .cancelled, "SystemRemoteProcessRunner must cancel cleanly")

        let echo = await runner.run(
            executablePath: "/bin/cat",
            arguments: [],
            stdinData: Data("hello-remote".utf8),
            timeout: 2.0,
            maxOutputBytes: 1_024)
        expect(
            echo.succeeded && String(data: echo.stdout, encoding: .utf8) == "hello-remote",
            "SystemRemoteProcessRunner must forward stdin and capture stdout")
    }
}
