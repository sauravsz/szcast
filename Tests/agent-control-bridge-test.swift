import Darwin
import Foundation

@main
enum AgentControlBridgeTest {
    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func sendRawFrame(_ payload: Data, to socketURL: URL) -> AgentControlResponse? {
        guard var addr = AgentControlIPC.makeUnixAddress(path: socketURL.path) else { return nil }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        AgentControlIPC.disableSigpipe(fd: fd)
        AgentControlIPC.applySocketTimeout(fd: fd, seconds: 5)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, AgentControlIPC.writeAll(fd: fd, data: payload) else { return nil }
        return AgentControlIPC.readFrame(AgentControlResponse.self, fd: fd, limit: AgentControlIPC.maxResponseBytes)
    }

    static func main() throws {
        // 1. Bounded audit ring buffer (200 max, newest first).
        var buffer = AgentControlAuditRingBuffer(capacity: 200)
        for i in 0..<250 {
            buffer.append(AgentControlAuditEntry(
                command: "cmd.\(i)", ok: true, exitCode: 0, durationMs: i, client: "test"
            ))
        }
        check(buffer.count == 200, "ring buffer must cap at 200")
        let recent = buffer.recent(limit: 3)
        check(recent.map(\.command) == ["cmd.249", "cmd.248", "cmd.247"], "recent must be newest first")

        let dir = URL(fileURLWithPath: "/tmp/szab-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = dir.appendingPathComponent("ctl.sock")
        let auditURL = dir.appendingPathComponent("audit.jsonl")
        defer {
            _ = try? AgentControlIPC.removeSocketIfOwned(at: socketURL)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 2. Audit writer enforces 0600 and rejects symlinks.
        let regularTarget = dir.appendingPathComponent("secret.txt")
        try Data("keep".utf8).write(to: regularTarget)
        let symlinkAudit = dir.appendingPathComponent("audit-sym.jsonl")
        try FileManager.default.createSymbolicLink(at: symlinkAudit, withDestinationURL: regularTarget)
        check(!AgentControlAuditLogWriter.append(recent[0], to: symlinkAudit), "audit writer must reject symlinks")
        let targetContent = try String(contentsOf: regularTarget, encoding: .utf8)
        check(targetContent == "keep", "symlink target mutated")

        // 3. Reject non-socket file on start().
        let badSocket = dir.appendingPathComponent("bad.sock")
        try Data("not-a-socket".utf8).write(to: badSocket)
        let badBridge = AgentControlBridge(channel: .dev, socketURL: badSocket) { req in
            .success(id: req.id, channel: .dev, command: req.command)
        }
        var caughtUnsafe = false
        do { try badBridge.start() } catch AgentControlIPC.IPCError.unsafeSocketTarget { caughtUnsafe = true }
        check(caughtUnsafe, "start() must refuse non-socket file")

        // 4. Stale socket recovery + 0700/0600 permissions + live round-trip + audit privacy.
        let staleFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if var staleAddr = AgentControlIPC.makeUnixAddress(path: socketURL.path) {
            _ = withUnsafePointer(to: &staleAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(staleFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
        Darwin.close(staleFD)

        let bridge = AgentControlBridge(
            channel: .dev,
            socketURL: socketURL,
            auditLogURL: auditURL,
            auditLoggingEnabled: true,
            maxConcurrentClients: 2,
            readTimeoutSeconds: 3
        ) { req in
            if req.command == "slow.op" {
                try? await Task.sleep(for: .seconds(4))
                return .success(id: req.id, channel: .dev, command: req.command)
            }
            if req.command == "notes.create" {
                return .success(
                    id: req.id, channel: .dev, command: req.command, dryRun: req.dryRun,
                    data: .object(["echo": .string("TOP_SECRET_RESPONSE_BODY")])
                )
            }
            return .success(id: req.id, channel: .dev, command: req.command, data: .object(["ok": .bool(true)]))
        }
        try bridge.start()
        try bridge.start() // idempotent
        defer { bridge.stop() }

        var st = stat()
        check(lstat(dir.path, &st) == 0 && (st.st_mode & 0o777) == 0o700, "dir must be 0700")
        check(lstat(socketURL.path, &st) == 0 && (st.st_mode & 0o777) == 0o600, "socket must be 0600")

        // Silent probe must NOT pollute audit log.
        check(AgentControlIPC.isSocketAlive(at: socketURL), "bridge socket must be alive")
        check(bridge.auditEntryCount() == 0, "isSocketAlive probe must not create audit entry")

        // Real CLI call through AgentControlCLI -> AgentControlBridge.
        let cliOut = AgentControlCLI.execute(
            arguments: ["notes", "create", "--title", "TOP_SECRET_TITLE", "--body", "TOP_SECRET_ARG", "--dry-run"],
            environment: ["SZCAST_CLIENT": "pi-bridge-test"],
            stdoutIsTTY: false,
            sendRequest: { req, _, timeout in
                AgentControlIPC.send(req, to: socketURL, timeoutSeconds: timeout)
            },
            socketAlive: { _ in true }
        )
        check(cliOut.exitCode == .ok && cliOut.stderr.isEmpty, "CLI->bridge round-trip failed")

        // Verify privacy invariant in both ring buffer and 0600 audit.jsonl.
        let auditText = try String(contentsOf: auditURL, encoding: .utf8)
        check(lstat(auditURL.path, &st) == 0 && (st.st_mode & 0o777) == 0o600, "audit.jsonl must be 0600")
        check(auditText.contains("notes.create") && auditText.contains("pi-bridge-test"), "audit metadata missing")
        check(!auditText.contains("TOP_SECRET_"), "audit log leaked payload text!")

        // 5. Wire version mismatch -> exit 8.
        let mismatch = AgentControlIPC.send(
            AgentControlRequest(version: 99, id: "v99", command: "status"),
            to: socketURL,
            timeoutSeconds: 3
        )
        if case .success(let resp) = mismatch {
            check(resp.error?.code == .protocolMismatch && resp.exitCode == .protocolMismatch, "expected mismatch")
        } else {
            check(false, "expected protocolMismatch response")
        }

        // 6. Server-side defense-in-depth hard deny -> exit 3.
        let denied = AgentControlIPC.send(
            AgentControlRequest(id: "d1", command: "keesz.unlock"),
            to: socketURL,
            timeoutSeconds: 3
        )
        if case .success(let resp) = denied {
            check(resp.error?.code == .hardDenied && resp.exitCode == .disabledOrDenied, "expected hardDenied")
        } else {
            check(false, "expected hardDenied response")
        }

        // 7. Malformed & oversize frames return exit 2 / exit 6.
        let badBody = Data("{not-json".utf8)
        var badLen = UInt32(badBody.count).littleEndian
        var badFrame = withUnsafeBytes(of: &badLen) { Data($0) }
        badFrame.append(badBody)
        let badResp = sendRawFrame(badFrame, to: socketURL)
        check(badResp?.error?.code == .invalidInput, "malformed frame must return INVALID_INPUT")

        var hugeLen = UInt32(AgentControlIPC.maxRequestBytes + 1).littleEndian
        let hugeFrame = withUnsafeBytes(of: &hugeLen) { Data($0) }
        let hugeResp = sendRawFrame(hugeFrame, to: socketURL)
        check(hugeResp?.error?.code == .rateLimited, "oversize frame must return RATE_LIMITED")

        // 8. Slow handler timeout -> exit 7.
        let slowRes = AgentControlIPC.send(
            AgentControlRequest(id: "s1", command: "slow.op", timeoutMs: 1000),
            to: socketURL,
            timeoutSeconds: 5
        )
        if case .success(let resp) = slowRes {
            check(resp.error?.code == .timeout && resp.exitCode == .appUnreachable, "expected timeout")
        } else {
            check(false, "expected timeout response")
        }

        // 9. Concurrency cap (maxConcurrentClients = 2) rejects 3rd simultaneous request with RATE_LIMITED.
        let slowGroup = DispatchGroup()
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var codes: [AgentControlErrorCode] = []
            func append(_ code: AgentControlErrorCode) {
                lock.lock(); codes.append(code); lock.unlock()
            }
        }
        let box = Box()
        for i in 0..<3 {
            slowGroup.enter()
            DispatchQueue.global().async {
                defer { slowGroup.leave() }
                let res = AgentControlIPC.send(
                    AgentControlRequest(id: "c-\(i)", command: "slow.op", timeoutMs: 1000),
                    to: socketURL,
                    timeoutSeconds: 5
                )
                if case .success(let resp) = res, let code = resp.error?.code {
                    box.append(code)
                }
            }
        }
        slowGroup.wait()
        check(box.codes.contains(.rateLimited), "expected RATE_LIMITED when concurrency cap exceeded: \(box.codes)")

        // 10. Clean unlink on stop().
        bridge.stop()
        check(!FileManager.default.fileExists(atPath: socketURL.path), "stop() must unlink ctl.sock")

        print("agent-control-bridge-test: PASS")
    }
}
