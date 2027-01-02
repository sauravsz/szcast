import Darwin
import Foundation
import Testing
@testable import SzcastAgentControlCore

@Suite("SzcastAgentControlCore Tests")
struct AgentControlCoreTests {
    @Test("Request, response, and JSONValue roundtrip preserves types")
    func envelopeRoundTrip() throws {
        let req = AgentControlRequest(
            id: "req-1",
            command: "notes.create",
            args: [
                "title": .string("Standup €100"),
                "count": .int(42),
                "ratio": .double(0.75),
                "pinned": .bool(true),
                "tags": .array([.string("a"), .null])
            ],
            dryRun: true,
            fields: ["id", "title"],
            client: "pi",
            timeoutMs: 15_000
        )
        let frame = try AgentControlIPC.encodeFrame(req, limit: AgentControlIPC.maxRequestBytes)
        let decoded = try AgentControlIPC.decodeFrame(
            AgentControlRequest.self,
            from: frame,
            limit: AgentControlIPC.maxRequestBytes
        )
        #expect(decoded == req)
        #expect(decoded?.args["count"]?.intValue == 42)
        #expect(decoded?.args["pinned"]?.boolValue == true)
    }

    @Test("JSONValue projection filters object and array entries")
    func fieldProjection() {
        let obj: JSONValue = .object(["id": .string("1"), "title": .string("Hi"), "body": .string("Long")])
        #expect(obj.projecting(fields: ["id", "title"]) == .object(["id": .string("1"), "title": .string("Hi")]))

        let arr: JSONValue = .array([obj, .string("raw")])
        #expect(arr.projecting(fields: ["id"]) == .array([.object(["id": .string("1")]), .string("raw")]))
    }

    @Test("Exit codes match semantic contract 0..8")
    func exitCodeMapping() {
        #expect(AgentControlExitCode.ok.rawValue == 0)
        #expect(AgentControlExitCode.internalError.rawValue == 1)
        #expect(AgentControlExitCode.invalidInput.rawValue == 2)
        #expect(AgentControlExitCode.disabledOrDenied.rawValue == 3)
        #expect(AgentControlExitCode.notFound.rawValue == 4)
        #expect(AgentControlExitCode.conflictOrBusy.rawValue == 5)
        #expect(AgentControlExitCode.rateLimited.rawValue == 6)
        #expect(AgentControlExitCode.appUnreachable.rawValue == 7)
        #expect(AgentControlExitCode.protocolMismatch.rawValue == 8)

        #expect(AgentControlErrorCode.hardDenied.exitCode == .disabledOrDenied)
        #expect(AgentControlErrorCode.missingConfirmation.exitCode == .invalidInput)
        #expect(AgentControlErrorCode.timeout.exitCode == .appUnreachable)
    }

    @Test("Socket path guard enforces 103-byte limit and channel resolution")
    func pathResolutionAndGuards() throws {
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        let release = try AgentControlPaths.socketURL(for: .release, homeDirectory: home)
        #expect(release.path.hasSuffix("com.sauravsz.szcast/AgentControl/ctl.sock"))
        #expect(release.path.utf8.count <= AgentControlPaths.maxSocketPathBytes)

        let dev = try AgentControlPaths.socketURL(for: .dev, homeDirectory: home)
        #expect(dev.path.hasSuffix("com.sauravsz.szcast.dev/AgentControl/ctl.sock"))

        let tooLong = "/" + String(repeating: "a", count: 120)
        #expect(throws: AgentControlPaths.PathError.self) {
            try AgentControlPaths.socketURL(for: .release, homeDirectory: home, configDirectoryOverride: tooLong)
        }

        let auto = try AgentControlPaths.resolvedCandidates(requested: .auto, environment: [:], homeDirectory: home)
        #expect(auto.map(\.channel) == [.release, .dev])

        let envDev = try AgentControlPaths.resolvedCandidates(
            requested: .auto,
            environment: ["SZCAST_CHANNEL": "dev"],
            homeDirectory: home
        )
        #expect(envDev.map(\.channel) == [.dev])
    }

    @Test("Framing rejects empty, truncated, malformed, and oversize payloads")
    func framingErrors() throws {
        #expect(try AgentControlIPC.decodeFrame(AgentControlRequest.self, from: Data([1, 2])) == nil)

        var zeroLen = UInt32(0).littleEndian
        let zeroFrame = withUnsafeBytes(of: &zeroLen) { Data($0) }
        #expect(try AgentControlIPC.decodeFrame(AgentControlRequest.self, from: zeroFrame) == nil)

        var hugeLen = UInt32(AgentControlIPC.maxRequestBytes + 1).littleEndian
        let hugeFrame = withUnsafeBytes(of: &hugeLen) { Data($0) }
        #expect(throws: AgentControlIPC.IPCError.self) {
            _ = try AgentControlIPC.decodeFrame(
                AgentControlRequest.self,
                from: hugeFrame,
                limit: AgentControlIPC.maxRequestBytes
            )
        }

        let badBody = Data("{not-json".utf8)
        var badLen = UInt32(badBody.count).littleEndian
        var badFrame = withUnsafeBytes(of: &badLen) { Data($0) }
        badFrame.append(badBody)
        #expect(throws: AgentControlIPC.IPCError.self) {
            _ = try AgentControlIPC.decodeFrame(AgentControlRequest.self, from: badFrame)
        }
    }

    @Test("Hard deny-list blocks every redacted surface even when all tiers enabled")
    func hardDenyList() {
        let denied = [
            "keesz",
            "keesz.unlock",
            "totp.list",
            "hotp.code",
            "steam.guard",
            "bitwarden.search",
            "autofill.pick",
            "duckduckgo-email.create",
            "generateDuckAddress",
            "keychain.get",
            "sealedSecret.read",
            "secrets.dump",
            "runShellCommand",
            "shell.exec",
            "js-eval",
            "quit"
        ]
        for command in denied {
            let err = AgentControlPolicy.evaluate(
                command: command,
                dryRun: true,
                settings: .allEnabled
            )
            #expect(err?.code == .hardDenied, "Expected hardDenied for \(command)")
            #expect(err?.exitCode == .disabledOrDenied)

            let viaCommandRun = AgentControlPolicy.evaluate(
                command: "command.run",
                args: ["target": .string(command)],
                dryRun: true,
                settings: .allEnabled
            )
            #expect(viaCommandRun?.code == .hardDenied, "Expected hardDenied for command.run \(command)")
        }

        // Catalog must never expose a hard-denied command.
        for spec in AgentControlCatalog.commands {
            #expect(!AgentControlCatalog.isHardDenied(spec.id), "Catalog leaked denied command: \(spec.id)")
        }
    }

    @Test("Policy enforces master switch, tier flags, dry-run preview, feature gates, and --yes")
    func policyTiersAndGuards() {
        #expect(AgentControlPolicy.evaluate(command: "status", settings: .allDisabled) == nil)
        #expect(
            AgentControlPolicy.evaluate(command: "notes.list", settings: .allDisabled)?.code == .agentControlDisabled
        )
        #expect(AgentControlPolicy.evaluate(command: "notes.list", settings: .readOnlyDefault) == nil)
        #expect(AgentControlPolicy.evaluate(command: "notes.create", settings: .readOnlyDefault)?.code == .tierDisabled)
        #expect(
            AgentControlPolicy.evaluate(command: "notes.create", dryRun: true, settings: .readOnlyDefault) == nil
        )
        #expect(
            AgentControlPolicy.evaluate(command: "snippets.delete", settings: .allEnabled)?.code
                == .missingConfirmation
        )
        #expect(
            AgentControlPolicy.evaluate(
                command: "snippets.delete",
                args: ["yes": .bool(true)],
                settings: .allEnabled
            ) == nil
        )

        let noSystem = AgentControlSettingsSnapshot(
            enabled: true, allowRead: true, allowWrite: true, allowUIActions: true, allowAI: true,
            disabledFeatures: ["systemActions"]
        )
        #expect(AgentControlPolicy.evaluate(command: "system.volume", settings: noSystem)?.code == .featureDisabled)
    }

    @Test("removeSocketIfOwned rejects regular files and symlinks")
    func removeSocketSafety() throws {
        let dir = URL(fileURLWithPath: "/tmp/szac-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let regular = dir.appendingPathComponent("not-a-socket")
        try Data("keep".utf8).write(to: regular)
        #expect(throws: AgentControlIPC.IPCError.self) {
            _ = try AgentControlIPC.removeSocketIfOwned(at: regular)
        }
        #expect(FileManager.default.fileExists(atPath: regular.path))

        let link = dir.appendingPathComponent("sym.sock")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
        #expect(throws: AgentControlIPC.IPCError.self) {
            _ = try AgentControlIPC.removeSocketIfOwned(at: link)
        }
        #expect(FileManager.default.fileExists(atPath: regular.path))

        let missing = dir.appendingPathComponent("missing.sock")
        #expect(try AgentControlIPC.removeSocketIfOwned(at: missing) == false)
    }

    @Test("Hardened AF_UNIX loopback enforces 0700/0600, getpeereid, and clean unlink")
    func unixLoopbackRoundTrip() async throws {
        let dir = URL(fileURLWithPath: "/tmp/szac-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = dir.appendingPathComponent("ctl.sock")
        defer {
            _ = try? AgentControlIPC.removeSocketIfOwned(at: socketURL)
            try? FileManager.default.removeItem(at: dir)
        }

        let listenFD = try AgentControlIPC.openListeningSocket(at: socketURL)
        defer { Darwin.close(listenFD) }

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        #expect((dirAttrs[.posixPermissions] as? Int) == 0o700)
        var sockStat = stat()
        #expect(lstat(socketURL.path, &sockStat) == 0)
        #expect((sockStat.st_mode & 0o777) == 0o600)
        #expect((sockStat.st_mode & S_IFMT) == S_IFSOCK)

        let serverTask = Task.detached { () -> AgentControlRequest? in
            var addr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let clientFD = Darwin.accept(listenFD, &addr, &len)
            guard clientFD >= 0 else { return nil }
            defer { Darwin.close(clientFD) }
            guard AgentControlIPC.isSameUser(fd: clientFD) else { return nil }
            guard let req = AgentControlIPC.readFrame(AgentControlRequest.self, fd: clientFD) else { return nil }
            let resp = AgentControlResponse.success(
                id: req.id,
                channel: .dev,
                command: req.command,
                data: .object(["ok": .bool(true)])
            )
            if let frame = try? AgentControlIPC.encodeFrame(resp) {
                _ = AgentControlIPC.writeAll(fd: clientFD, data: frame)
            }
            return req
        }

        let req = AgentControlRequest(id: "loop-1", command: "status", client: "unit-test")
        let result = AgentControlIPC.send(req, to: socketURL, timeoutSeconds: 5)
        let received = await serverTask.value
        #expect(received == req)
        let resp = try result.get()
        #expect(resp.ok)
        #expect(resp.channel == .dev)
        #expect(resp.exitCode == .ok)
    }
}
