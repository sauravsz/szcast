import Darwin
import Foundation

@main
enum AgentControlCLITest {
    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
        if try !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    private struct ExecResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runBinary(
        _ binary: URL,
        args: [String],
        env: [String: String] = [:],
        stdin: String? = nil
    ) throws -> ExecResult {
        let proc = Process()
        proc.executableURL = binary
        proc.arguments = args
        var mergedEnv = ProcessInfo.processInfo.environment
        for (k, v) in env { mergedEnv[k] = v }
        proc.environment = mergedEnv
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let inPipe = Pipe()
        if stdin != nil {
            proc.standardInput = inPipe
        }
        try proc.run()
        if let stdin {
            inPipe.fileHandleForWriting.write(Data(stdin.utf8))
            inPipe.fileHandleForWriting.closeFile()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return ExecResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private static func parseJSON(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private final class MockServer: @unchecked Sendable {
        let socketURL: URL
        private let listenFD: Int32
        private let lock = NSLock()
        private var stopFlag = false
        private(set) var lastRequest: AgentControlRequest?
        private(set) var connectionCount = 0
        private let handler: (AgentControlRequest) -> AgentControlResponse
        private let queue = DispatchQueue(label: "mock-agent-control-server")

        init(socketURL: URL, handler: @escaping @Sendable (AgentControlRequest) -> AgentControlResponse) throws {
            self.socketURL = socketURL
            self.handler = handler
            self.listenFD = try AgentControlIPC.openListeningSocket(at: socketURL)
        }

        func start() {
            let ready = DispatchSemaphore(value: 0)
            queue.async { [self] in
                ready.signal()
                while !isStopped() {
                    var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                    let polled = poll(&pfd, 1, 50)
                    if polled <= 0 { continue }
                    var addr = sockaddr()
                    var len = socklen_t(MemoryLayout<sockaddr>.size)
                    let clientFD = Darwin.accept(listenFD, &addr, &len)
                    guard clientFD >= 0 else { continue }
                    defer { Darwin.close(clientFD) }
                    guard AgentControlIPC.isSameUser(fd: clientFD) else { continue }
                    guard let req = AgentControlIPC.readFrame(AgentControlRequest.self, fd: clientFD) else {
                        // Probe connection from isSocketAlive() closes without sending a frame.
                        continue
                    }
                    lock.lock()
                    connectionCount += 1
                    lastRequest = req
                    lock.unlock()
                    let resp = handler(req)
                    if let frame = try? AgentControlIPC.encodeFrame(resp) {
                        _ = AgentControlIPC.writeAll(fd: clientFD, data: frame)
                    }
                }
            }
            ready.wait()
        }

        func snapshot() -> (request: AgentControlRequest?, count: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (lastRequest, connectionCount)
        }

        private func isStopped() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopFlag
        }

        func stop() {
            lock.lock()
            stopFlag = true
            lock.unlock()
            Darwin.close(listenFD)
            _ = try? AgentControlIPC.removeSocketIfOwned(at: socketURL)
        }
    }

    static func main() throws {
        // 1. Direct unit checks for parsing & formatting.
        let parsed = try AgentControlCLI.parse(
            arguments: ["notes", "create", "--title", "Hi", "--dry-run", "--fields", "id,title"],
            stdoutIsTTY: false
        )
        check(parsed.command == "notes.create", "expected notes.create")
        check(parsed.dryRun, "expected dryRun true")
        check(parsed.fields == ["id", "title"], "expected fields projection")
        check(parsed.mode == .json, "non-TTY must default to JSON")

        let ttyParsed = try AgentControlCLI.parse(arguments: ["status"], stdoutIsTTY: true)
        check(ttyParsed.mode == .plain, "TTY must default to plain")

        // 2. Compile the real standalone `szcast-cli` binary into a disposable temp directory.
        let tmpDir = URL(fileURLWithPath: "/tmp/szcli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let configDir = tmpDir.appendingPathComponent("cfg", isDirectory: true)
        let sockDir = configDir.appendingPathComponent("AgentControl", isDirectory: true)
        let sockURL = sockDir.appendingPathComponent("ctl.sock")
        let binaryURL = tmpDir.appendingPathComponent("szcast-cli")
        try FileManager.default.createDirectory(at: sockDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let coreDir = "Packages/SzcastAgentControlCore/Sources/SzcastAgentControlCore"
        let sources = [
            "\(coreDir)/AgentControlProtocol.swift",
            "\(coreDir)/AgentControlPaths.swift",
            "\(coreDir)/AgentControlIPC.swift",
            "\(coreDir)/AgentControlCatalog.swift",
            "\(coreDir)/AgentControlPolicy.swift",
            "szcast/Features/AgentControl/CLI/AgentControlCLI.swift",
            "szcast/Features/AgentControl/CLI/SzcastAgentControlCLIMain.swift"
        ]
        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compile.arguments = ["swiftc", "-swift-version", "6", "-o", binaryURL.path] + sources
        let compileErr = Pipe()
        compile.standardError = compileErr
        try compile.run()
        let compileErrData = compileErr.fileHandleForReading.readDataToEndOfFile()
        compile.waitUntilExit()
        check(
            compile.terminationStatus == 0,
            "szcast-cli compile failed: \(String(data: compileErrData, encoding: .utf8) ?? "")"
        )

        // 3. Binary hygiene: zero CoreML / AppKit / Vision linkage.
        let otool = Process()
        otool.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        otool.arguments = ["-L", binaryURL.path]
        let otoolOut = Pipe()
        otool.standardOutput = otoolOut
        try otool.run()
        let otoolText = String(data: otoolOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        otool.waitUntilExit()
        for forbidden in ["CoreML", "AppKit", "Vision", "SwiftUI"] {
            check(!otoolText.contains(forbidden), "szcast-cli must not link \(forbidden)")
        }

        // 4. Offline Tier 0 commands (no server running).
        let versionRes = try runBinary(binaryURL, args: ["version"])
        check(versionRes.exitCode == 0 && versionRes.stderr.isEmpty, "version should succeed cleanly")
        let versionJSON = parseJSON(versionRes.stdout)
        check(versionJSON?["ok"] as? Bool == true, "non-TTY version must emit JSON envelope")

        let offlineStatus = try runBinary(binaryURL, args: ["status"], env: ["SZCAST_CONFIG_DIR": configDir.path])
        check(offlineStatus.exitCode == 0 && offlineStatus.stderr.isEmpty, "offline status must exit 0")
        let statusData = parseJSON(offlineStatus.stdout)?["data"] as? [String: Any]
        check(statusData?["running"] as? Bool == false, "offline status should report running=false")

        let schemaRes = try runBinary(binaryURL, args: ["schema", "notes.create"])
        check(schemaRes.exitCode == 0 && schemaRes.stderr.isEmpty, "schema notes.create failed")
        let schemaUnknown = try runBinary(binaryURL, args: ["schema", "nope.missing"])
        check(schemaUnknown.exitCode == 4 && schemaUnknown.stdout.isEmpty, "unknown schema must exit 4 on stderr")

        let plainVersion = try runBinary(binaryURL, args: ["version", "--plain"])
        check(plainVersion.exitCode == 0 && plainVersion.stdout.contains("cliVersion:"), "--plain failed")

        // 5. Invalid path (>103 bytes) -> exit 2.
        let longPath = "/" + String(repeating: "a", count: 120)
        let tooLongRes = try runBinary(binaryURL, args: ["status"], env: ["SZCAST_CONFIG_DIR": longPath])
        check(tooLongRes.exitCode == 2 && tooLongRes.stdout.isEmpty, "path overflow must exit 2")

        // 6. Unreachable socket -> exit 7.
        let unreachRes = try runBinary(binaryURL, args: ["notes", "list"], env: ["SZCAST_CONFIG_DIR": configDir.path])
        check(unreachRes.exitCode == 7 && unreachRes.stdout.isEmpty, "missing socket must exit 7")
        check((parseJSON(unreachRes.stderr)?["error"] as? [String: Any])?["suggestedFix"] != nil, "missing fix")

        // 7. Missing szcast-transcribe -> exit 4 with suggestedFix.
        let missingTranscribe = try runBinary(
            binaryURL,
            args: ["transcribe", "foo.wav"],
            env: ["PATH": "/usr/bin:/bin", "SZCAST_TRANSCRIBE_BIN": ""]
        )
        check(missingTranscribe.exitCode == 4 && missingTranscribe.stdout.isEmpty, "missing transcribe must exit 4")

        // 8. Stub szcast-transcribe delegation passes args & exit code through.
        let stubURL = tmpDir.appendingPathComponent("szcast-transcribe")
        try "#!/bin/sh\necho \"stub:$*\"\nexit 0\n".write(to: stubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubURL.path)
        let delegated = try runBinary(
            binaryURL,
            args: ["transcribe", "meeting.m4a", "--format", "json"],
            env: ["SZCAST_TRANSCRIBE_BIN": stubURL.path]
        )
        check(delegated.exitCode == 0 && delegated.stdout.contains("stub:transcribe meeting.m4a --format json"),
              "delegated transcribe failed")

        // 9. Live mock AF_UNIX server: test exit codes 0, 2, 3, 4, 5, 6, 8 + stdin + fields + dry-run + deny-list.
        let server = try MockServer(socketURL: sockURL) { req in
            switch req.command {
            case "notes.list":
                return .success(
                    id: req.id, channel: .dev, command: req.command,
                    data: .array([
                        .object(["id": .string("n1"), "title": .string("One"), "body": .string("Long secret body")]),
                        .object(["id": .string("n2"), "title": .string("Two"), "body": .string("Another")])
                    ])
                )
            case "notes.create":
                return .success(
                    id: req.id, channel: .dev, command: req.command, dryRun: req.dryRun,
                    data: .object([
                        "title": req.args["title"] ?? .null,
                        "body": req.args["body"] ?? .null,
                        "client": req.client.map(JSONValue.string) ?? .null
                    ])
                )
            case "snippets.get":
                return .failure(id: req.id, channel: .dev, command: req.command,
                                error: AgentControlError(code: .notFound, message: "missing", suggestedFix: "list"))
            case "dictation.start":
                return .failure(id: req.id, channel: .dev, command: req.command,
                                error: AgentControlError(code: .conflictOrBusy, message: "busy", suggestedFix: "wait"))
            case "files.search":
                return .failure(id: req.id, channel: .dev, command: req.command,
                                error: AgentControlError(code: .rateLimited, message: "slow", suggestedFix: "retry"))
            case "stats.summary":
                return AgentControlResponse(version: 99, id: req.id, ok: true, channel: .dev, command: req.command)
            case "rooms.list":
                return .failure(id: req.id, channel: .dev, command: req.command,
                                error: AgentControlError(code: .internalError, message: "boom", suggestedFix: "logs"))
            case "status":
                return .success(id: req.id, channel: .dev, command: req.command,
                                data: .object(["running": .bool(true)]))
            default:
                return .failure(id: req.id, channel: .dev, command: req.command,
                                error: AgentControlError(code: .invalidInput, message: "bad", suggestedFix: "schema"))
            }
        }
        server.start()
        defer { server.stop() }

        let env = ["SZCAST_CONFIG_DIR": configDir.path, "SZCAST_CHANNEL": "dev", "SZCAST_CLIENT": "pi-test"]

        // Exit 0 + --fields projection + pure stdout.
        let listRes = try runBinary(binaryURL, args: ["notes", "list", "--fields", "id,title"], env: env)
        check(listRes.exitCode == 0 && listRes.stderr.isEmpty, "notes list failed")
        let listItems = parseJSON(listRes.stdout)?["data"] as? [[String: Any]]
        check(listItems?.count == 2 && listItems?.first?["body"] == nil, "--fields projection failed")

        // Exit 0 + --stdin + --dry-run + SZCAST_CLIENT.
        let createRes = try runBinary(
            binaryURL,
            args: ["notes", "create", "--title", "Standup €", "--stdin", "--dry-run"],
            env: env,
            stdin: "Line 1\nLine 2 ✓"
        )
        check(createRes.exitCode == 0 && createRes.stderr.isEmpty, "notes create --stdin failed")
        let createJSON = parseJSON(createRes.stdout)
        let createData = createJSON?["data"] as? [String: Any]
        check(createJSON?["dryRun"] as? Bool == true, "dryRun missing in response")
        check(createData?["body"] as? String == "Line 1\nLine 2 ✓", "stdin body corrupted")
        check(createData?["client"] as? String == "pi-test", "SZCAST_CLIENT not forwarded")

        // Exit 2 (missing --yes) & hard deny-list exit 3 (zero server calls).
        let beforeDenied = server.snapshot().count
        let noYes = try runBinary(binaryURL, args: ["snippets", "delete", "s1"], env: env)
        check(noYes.exitCode == 2 && noYes.stdout.isEmpty, "missing --yes must exit 2")
        let deniedRes = try runBinary(binaryURL, args: ["keesz", "unlock"], env: env)
        check(deniedRes.exitCode == 3 && deniedRes.stdout.isEmpty, "keesz must exit 3")
        let deniedCmd = try runBinary(binaryURL, args: ["command", "run", "runShellCommand"], env: env)
        check(deniedCmd.exitCode == 3 && deniedCmd.stdout.isEmpty, "runShellCommand must exit 3")
        check(server.snapshot().count == beforeDenied, "denied/invalid commands must not hit socket")

        // Exit codes 4, 5, 6, 8, 1.
        try check(runBinary(binaryURL, args: ["snippets", "get", "x"], env: env).exitCode == 4, "expected exit 4")
        try check(runBinary(binaryURL, args: ["dictation", "start"], env: env).exitCode == 5, "expected exit 5")
        try check(runBinary(binaryURL, args: ["files", "search", "foo"], env: env).exitCode == 6, "expected exit 6")
        try check(runBinary(binaryURL, args: ["stats", "summary"], env: env).exitCode == 8, "expected exit 8")
        try check(runBinary(binaryURL, args: ["rooms", "list"], env: env).exitCode == 1, "expected exit 1")

        // Doctor against live matching server.
        let doctorRes = try runBinary(binaryURL, args: ["doctor"], env: env)
        check(doctorRes.exitCode == 0 && doctorRes.stderr.isEmpty, "doctor failed")

        print("agent-control-cli-test: PASS")
    }
}
