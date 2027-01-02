import Darwin
import Foundation

@main
enum AgentControlCoreTest {
    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() throws {
        // 1. Envelope roundtrip & field projection.
        let req = AgentControlRequest(
            id: "h-1",
            command: "notes.create",
            args: ["title": .string("Standup"), "count": .int(3), "dry": .bool(true)],
            dryRun: true,
            fields: ["id", "title"],
            client: "harness"
        )
        let encoded = try AgentControlIPC.encodeFrame(req, limit: AgentControlIPC.maxRequestBytes)
        let decoded = try AgentControlIPC.decodeFrame(
            AgentControlRequest.self, from: encoded, limit: AgentControlIPC.maxRequestBytes
        )
        check(decoded == req, "request frame roundtrip failed")
        check(decoded?.args["count"]?.intValue == 3, "JSONValue int lost precision")

        let projected = JSONValue.object(["id": .string("1"), "title": .string("A"), "body": .string("B")])
            .projecting(fields: ["id", "title"])
        check(projected == .object(["id": .string("1"), "title": .string("A")]), "projection failed")

        // 2. Exit codes & error mapping.
        check(AgentControlExitCode.allCases.map(\.rawValue) == [0, 1, 2, 3, 4, 5, 6, 7, 8], "exit code drift")
        check(AgentControlErrorCode.hardDenied.exitCode == .disabledOrDenied, "hardDenied exit code wrong")
        check(AgentControlErrorCode.timeout.exitCode == .appUnreachable, "timeout exit code wrong")

        // 3. Socket path guard.
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        let rel = try AgentControlPaths.socketURL(for: .release, homeDirectory: home)
        check(rel.path.utf8.count <= AgentControlPaths.maxSocketPathBytes, "release socket path too long")
        var caughtLong = false
        do {
            _ = try AgentControlPaths.socketURL(
                for: .release,
                homeDirectory: home,
                configDirectoryOverride: "/" + String(repeating: "x", count: 120)
            )
        } catch AgentControlPaths.PathError.socketPathTooLong {
            caughtLong = true
        }
        check(caughtLong, "expected socketPathTooLong")

        // 4. Hard deny-list & catalog completeness.
        let denied = [
            "keesz", "totp.list", "bitwarden.get", "autofill.pick", "generateDuckAddress",
            "keychain.read", "secrets.dump", "runShellCommand", "quit"
        ]
        for cmd in denied {
            let err = AgentControlPolicy.evaluate(command: cmd, dryRun: true, settings: .allEnabled)
            check(err?.code == .hardDenied, "expected hardDenied for \(cmd)")
            let runErr = AgentControlPolicy.evaluate(
                command: "command.run", args: ["target": .string(cmd)], dryRun: true, settings: .allEnabled
            )
            check(runErr?.code == .hardDenied, "expected hardDenied for command.run \(cmd)")
        }
        for spec in AgentControlCatalog.commands {
            check(!AgentControlCatalog.isHardDenied(spec.id), "catalog leaked denied command \(spec.id)")
        }
        if case .object(let schema) = AgentControlCatalog.schemaJSON() {
            check(schema["commands"]?.arrayValue?.count == AgentControlCatalog.commands.count, "schema count mismatch")
        } else {
            check(false, "schemaJSON must return object")
        }

        // 5. Policy matrix.
        check(AgentControlPolicy.evaluate(command: "status", settings: .allDisabled) == nil, "status must be allowed")
        check(
            AgentControlPolicy.evaluate(command: "notes.list", settings: .allDisabled)?.code == .agentControlDisabled,
            "master switch failed"
        )
        check(
            AgentControlPolicy.evaluate(command: "notes.create", dryRun: true, settings: .readOnlyDefault) == nil,
            "dry-run write preview should pass with read"
        )
        check(
            AgentControlPolicy.evaluate(command: "snippets.delete", settings: .allEnabled)?.code
                == .missingConfirmation,
            "missing --yes must fail"
        )

        // 6. Safe unlink rejects regular file & symlink.
        let dir = URL(fileURLWithPath: "/tmp/szac-h-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = dir.appendingPathComponent("ctl.sock")
        defer {
            _ = try? AgentControlIPC.removeSocketIfOwned(at: socketURL)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let regular = dir.appendingPathComponent("file")
        try Data("x".utf8).write(to: regular)
        var rejectedRegular = false
        do { _ = try AgentControlIPC.removeSocketIfOwned(at: regular) } catch AgentControlIPC.IPCError
            .unsafeSocketTarget {
            rejectedRegular = true
        }
        check(rejectedRegular, "removeSocketIfOwned must reject regular file")

        // 7. Hardened AF_UNIX loopback with 0700/0600 and getpeereid.
        let listenFD = try AgentControlIPC.openListeningSocket(at: socketURL)
        defer { Darwin.close(listenFD) }
        var st = stat()
        check(lstat(socketURL.path, &st) == 0 && (st.st_mode & 0o777) == 0o600, "socket mode must be 0600")
        check(lstat(dir.path, &st) == 0 && (st.st_mode & 0o777) == 0o700, "dir mode must be 0700")

        let serverReady = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var response: AgentControlResponse? }
        let box = Box()
        let queue = DispatchQueue(label: "agent-control-test-server")
        queue.async {
            serverReady.signal()
            var addr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let clientFD = Darwin.accept(listenFD, &addr, &len)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }
            guard AgentControlIPC.isSameUser(fd: clientFD),
                  let incoming = AgentControlIPC.readFrame(AgentControlRequest.self, fd: clientFD)
            else { return }
            let resp = AgentControlResponse.success(
                id: incoming.id, channel: .release, command: incoming.command, data: .object(["pong": .bool(true)])
            )
            if let frame = try? AgentControlIPC.encodeFrame(resp) {
                _ = AgentControlIPC.writeAll(fd: clientFD, data: frame)
            }
        }
        serverReady.wait()
        let result = AgentControlIPC.send(
            AgentControlRequest(id: "lb-1", command: "status"),
            to: socketURL,
            timeoutSeconds: 5
        )
        if case .success(let resp) = result {
            box.response = resp
        }
        check(box.response?.ok == true && box.response?.channel == .release, "AF_UNIX loopback failed")

        print("agent-control-core-test: PASS")
    }
}
