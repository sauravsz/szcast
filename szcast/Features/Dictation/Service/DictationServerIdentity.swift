import Darwin
import Foundation
import os

// A port and a process name are not evidence that szcast launched the listener.
struct DictationServerIdentity: Codable, Equatable, Sendable {
    struct ProcessSnapshot: Equatable, Sendable {
        let identity: DictationServerIdentity
        let parent: pid_t
    }

    enum TerminationOutcome: Equatable, Sendable {
        case terminatedGracefully
        case killedAfterGrace
        case alreadyExited
        case skippedIdentityMismatch
        case skippedListenerMismatch
        case signalFailed(Int32)
        case stillAliveAfterKill
    }

    struct ProcessControl: Sendable {
        var snapshot: @Sendable (pid_t, Int) -> ProcessSnapshot?
        var ownsListener: @Sendable (pid_t, Int) -> Bool
        var sendSignal: @Sendable (pid_t, Int32) -> Int32
        var sleep: @Sendable (Duration) -> Void
        var now: @Sendable () -> ContinuousClock.Instant
        var currentPID: @Sendable () -> pid_t
        var currentUID: @Sendable () -> uid_t

        static let live = ProcessControl(
            snapshot: { pid, port in
                DictationServerIdentity.snapshot(pid: pid, port: port)
            },
            ownsListener: { pid, port in
                DictationServerIdentity.ownsListener(pid: pid, port: port)
            },
            sendSignal: { pid, signal in
                Darwin.kill(pid, signal) == 0 ? 0 : errno
            },
            sleep: { duration in
                let components = duration.components
                let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
                if seconds > 0 {
                    Thread.sleep(forTimeInterval: seconds)
                }
            },
            now: { ContinuousClock.now },
            currentPID: { getpid() },
            currentUID: { geteuid() }
        )
    }

    private enum IdentityCheck {
        case verified
        case missing
        case identityMismatch
    }

    private enum OrphanCheck {
        case verified
        case missing
        case identityMismatch
        case listenerMismatch
    }

    let pid: pid_t
    let uid: uid_t
    let startedSeconds: UInt64
    let startedMicroseconds: UInt64
    let executable: String
    let port: Int

    private static var storageKey: String {
        (Bundle.main.bundleIdentifier ?? "szcast") + ".dictation.localServer.v1"
    }

    static func recordChild(
        pid: pid_t,
        binary: URL,
        port: Int,
        userDefaults: UserDefaults = .standard,
        control: ProcessControl = .live
    ) -> Bool {
        recordChildIdentity(
            pid: pid,
            binary: binary,
            port: port,
            userDefaults: userDefaults,
            control: control
        ) != nil
    }

    static func recordChildIdentity(
        pid: pid_t,
        binary: URL,
        port: Int,
        userDefaults: UserDefaults = .standard,
        control: ProcessControl = .live
    ) -> DictationServerIdentity? {
        guard let snap = control.snapshot(pid, port),
              snap.parent == control.currentPID(),
              snap.identity.uid == control.currentUID(),
              snap.identity.executable == binary.resolvingSymlinksInPath().path,
              let data = try? JSONEncoder().encode(snap.identity) else { return nil }
        userDefaults.set(data, forKey: storageKey)
        return snap.identity
    }

    func matchesOrphan(_ current: Self, parent: pid_t, owner: uid_t, on port: Int) -> Bool {
        pid > 1 && pid != getpid() && parent == 1 && uid == owner && self.port == port
            && startedSeconds > 0 && self == current
    }

    func matchesChild(
        _ current: Self,
        parent: pid_t,
        expectedParent: pid_t = getpid(),
        owner: uid_t = geteuid(),
        on port: Int
    ) -> Bool {
        pid > 1 && pid != expectedParent && parent == expectedParent && uid == owner && self.port == port
            && startedSeconds > 0 && self == current
    }

    @discardableResult
    static func retireOrphan(
        on port: Int,
        gracePeriod: Duration = .seconds(1),
        killWaitPeriod: Duration = .milliseconds(500),
        pollInterval: Duration = .milliseconds(25),
        userDefaults: UserDefaults = .standard,
        control: ProcessControl = .live
    ) -> TerminationOutcome {
        guard let data = userDefaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else {
            return .alreadyExited
        }
        return saved.retire(
            on: port,
            gracePeriod: gracePeriod,
            killWaitPeriod: killWaitPeriod,
            pollInterval: pollInterval,
            control: control
        )
    }

    @discardableResult
    func retire(
        on port: Int,
        gracePeriod: Duration = .seconds(1),
        killWaitPeriod: Duration = .milliseconds(500),
        pollInterval: Duration = .milliseconds(25),
        control: ProcessControl = .live
    ) -> TerminationOutcome {
        let owner = control.currentUID()
        let step = pollInterval > .zero ? pollInterval : .milliseconds(1)

        switch verifyOrphan(owner: owner, on: port, control: control) {
        case .missing: return .alreadyExited
        case .identityMismatch: return .skippedIdentityMismatch
        case .listenerMismatch: return .skippedListenerMismatch
        case .verified: break
        }

        // Re-check immediately before SIGTERM to narrow the TOCTOU window.
        switch verifyOrphan(owner: owner, on: port, control: control) {
        case .missing: return .alreadyExited
        case .identityMismatch: return .skippedIdentityMismatch
        case .listenerMismatch: return .skippedListenerMismatch
        case .verified: break
        }

        let termErrno = control.sendSignal(pid, SIGTERM)
        if termErrno == ESRCH { return .alreadyExited }
        if termErrno != 0 { return .signalFailed(termErrno) }

        let termDeadline = control.now().advanced(by: gracePeriod)
        while control.now() < termDeadline {
            switch checkOrphanIdentity(owner: owner, on: port, control: control) {
            case .missing:
                return .terminatedGracefully
            case .identityMismatch:
                // PID was reused or identity changed during grace period; never send SIGKILL.
                return .skippedIdentityMismatch
            case .verified:
                control.sleep(step)
            }
        }

        // Grace window elapsed: re-verify all 6 fields and socket ownership before SIGKILL.
        switch verifyOrphan(owner: owner, on: port, control: control) {
        case .missing: return .terminatedGracefully
        case .identityMismatch: return .skippedIdentityMismatch
        case .listenerMismatch: return .skippedListenerMismatch
        case .verified: break
        }

        let killErrno = control.sendSignal(pid, SIGKILL)
        if killErrno == ESRCH { return .terminatedGracefully }
        if killErrno != 0 { return .signalFailed(killErrno) }

        let killDeadline = control.now().advanced(by: killWaitPeriod)
        while control.now() < killDeadline {
            switch checkOrphanIdentity(owner: owner, on: port, control: control) {
            case .missing, .identityMismatch:
                return .killedAfterGrace
            case .verified:
                control.sleep(step)
            }
        }
        switch checkOrphanIdentity(owner: owner, on: port, control: control) {
        case .missing, .identityMismatch:
            return .killedAfterGrace
        case .verified:
            return .stillAliveAfterKill
        }
    }

    @discardableResult
    static func terminateChild(
        pid: pid_t,
        expectedIdentity: DictationServerIdentity,
        isRunning: @Sendable () -> Bool,
        gracePeriod: Duration = .milliseconds(300),
        killWaitPeriod: Duration = .milliseconds(500),
        pollInterval: Duration = .milliseconds(20),
        control: ProcessControl = .live
    ) -> TerminationOutcome {
        guard pid > 1, expectedIdentity.pid == pid else { return .skippedIdentityMismatch }
        guard isRunning() else { return .alreadyExited }

        let expectedParent = control.currentPID()
        let owner = control.currentUID()
        let step = pollInterval > .zero ? pollInterval : .milliseconds(1)

        switch expectedIdentity.checkChildIdentity(expectedParent: expectedParent, owner: owner, control: control) {
        case .missing: return .alreadyExited
        case .identityMismatch: return .skippedIdentityMismatch
        case .verified: break
        }

        let termErrno = control.sendSignal(pid, SIGTERM)
        if termErrno == ESRCH { return .alreadyExited }
        if termErrno != 0 { return .signalFailed(termErrno) }

        let termDeadline = control.now().advanced(by: gracePeriod)
        while control.now() < termDeadline {
            guard isRunning() else { return .terminatedGracefully }
            switch expectedIdentity.checkChildIdentity(expectedParent: expectedParent, owner: owner, control: control) {
            case .missing:
                return .terminatedGracefully
            case .identityMismatch:
                return .skippedIdentityMismatch
            case .verified:
                control.sleep(step)
            }
        }

        guard isRunning() else { return .terminatedGracefully }
        // Re-verify child identity immediately before SIGKILL so PID reuse cannot hit an unrelated process.
        switch expectedIdentity.checkChildIdentity(expectedParent: expectedParent, owner: owner, control: control) {
        case .missing: return .terminatedGracefully
        case .identityMismatch: return .skippedIdentityMismatch
        case .verified: break
        }

        let killErrno = control.sendSignal(pid, SIGKILL)
        if killErrno == ESRCH { return .terminatedGracefully }
        if killErrno != 0 { return .signalFailed(killErrno) }

        let killDeadline = control.now().advanced(by: killWaitPeriod)
        while control.now() < killDeadline {
            guard isRunning() else { return .killedAfterGrace }
            switch expectedIdentity.checkChildIdentity(expectedParent: expectedParent, owner: owner, control: control) {
            case .missing, .identityMismatch:
                return .killedAfterGrace
            case .verified:
                control.sleep(step)
            }
        }
        guard isRunning() else { return .killedAfterGrace }
        switch expectedIdentity.checkChildIdentity(expectedParent: expectedParent, owner: owner, control: control) {
        case .missing, .identityMismatch:
            return .killedAfterGrace
        case .verified:
            return .stillAliveAfterKill
        }
    }

    private func verifyOrphan(owner: uid_t, on port: Int, control: ProcessControl) -> OrphanCheck {
        switch checkOrphanIdentity(owner: owner, on: port, control: control) {
        case .missing: return .missing
        case .identityMismatch: return .identityMismatch
        case .verified:
            return control.ownsListener(pid, port) ? .verified : .listenerMismatch
        }
    }

    private func checkOrphanIdentity(owner: uid_t, on port: Int, control: ProcessControl) -> IdentityCheck {
        guard let snap = control.snapshot(pid, port) else { return .missing }
        return matchesOrphan(snap.identity, parent: snap.parent, owner: owner, on: port)
            ? .verified
            : .identityMismatch
    }

    private func checkChildIdentity(
        expectedParent: pid_t,
        owner: uid_t,
        control: ProcessControl
    ) -> IdentityCheck {
        guard let snap = control.snapshot(pid, port) else { return .missing }
        return matchesChild(
            snap.identity,
            parent: snap.parent,
            expectedParent: expectedParent,
            owner: owner,
            on: port
        ) ? .verified : .identityMismatch
    }

    static func snapshot(pid: pid_t, port: Int) -> ProcessSnapshot? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_uid == info.pbi_ruid,
              info.pbi_status != UInt32(SZOMB),
              let parent = pid_t(exactly: info.pbi_ppid),
              proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              let executable = path.withUnsafeBufferPointer({ buffer in
                  buffer.baseAddress.flatMap { String(validatingCString: $0) }
              })
        else { return nil }
        return ProcessSnapshot(
            identity: Self(
                pid: pid, uid: info.pbi_uid,
                startedSeconds: info.pbi_start_tvsec, startedMicroseconds: info.pbi_start_tvusec,
                executable: executable, port: port
            ),
            parent: parent
        )
    }

    static func ownsListener(pid: pid_t, port: Int) -> Bool {
        guard pid > 1, (1...65535).contains(port) else { return false }
        let listSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard listSize > 0 else { return false }
        let fdSize = MemoryLayout<proc_fdinfo>.stride
        let count = Int(listSize) / fdSize + 8
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let bytes = fds.withUnsafeMutableBytes { buf in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count))
        }
        guard bytes > 0 else { return false }
        let fdCount = Int(bytes) / fdSize
        let loopback = inet_addr("127.0.0.1")
        for index in 0..<fdCount where fds[index].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let infoSize = Int32(MemoryLayout<socket_fdinfo>.size)
            let got = proc_pidfdinfo(pid, fds[index].proc_fd, PROC_PIDFDSOCKETINFO, &info, infoSize)
            guard got == infoSize, info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let localPort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            guard localPort == port else { continue }
            let addr = tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr
            if addr == loopback { return true }
        }
        return false
    }
}
