import Darwin
import Foundation
import os

@main
struct LlamaServerOrphanTest {
    private final class HarnessState: @unchecked Sendable {
        let lock = OSAllocatedUnfairLock()
        var currentTime: ContinuousClock.Instant = .now
        var snapshots: [DictationServerIdentity.ProcessSnapshot?] = []
        var snapshotHandler: (@Sendable (Int, pid_t, Int) -> DictationServerIdentity.ProcessSnapshot?)?
        var listenerHandler: (@Sendable (Int, pid_t, Int) -> Bool)?
        var signalHandler: (@Sendable (pid_t, Int32) -> Int32)?
        var snapshotCalls = 0
        var listenerCalls = 0
        var signals: [(pid: pid_t, signal: Int32)] = []
        var sleepCalls = 0
        var events: [String] = []

        func ownsListenerOrAlive(port _: Int, ignoresTerm: Bool) -> Bool {
            lock.withLock {
                let dead = ignoresTerm
                    ? signals.contains { $0.signal == SIGKILL }
                    : signals.contains { $0.signal == SIGTERM }
                return !dead
            }
        }
    }

    private static let testPort = 51243
    private static let testUID: uid_t = 501
    private static let testParentPID: pid_t = 4242
    private static let orphanPID: pid_t = 9001
    private static let executablePath = "/example/szcast.app/Contents/Resources/llama-server"

    private static let checksPassed = OSAllocatedUnfairLock(initialState: 0)

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        guard condition() else {
            fputs("FAIL [line \(line)]: \(message)\n", stderr)
            exit(1)
        }
        checksPassed.withLock { $0 += 1 }
    }

    private static func makeIdentity(
        pid: pid_t = orphanPID,
        uid: uid_t = testUID,
        startedSeconds: UInt64 = 1_700_000_000,
        startedMicroseconds: UInt64 = 123_456,
        executable: String = executablePath,
        port: Int = testPort
    ) -> DictationServerIdentity {
        DictationServerIdentity(
            pid: pid,
            uid: uid,
            startedSeconds: startedSeconds,
            startedMicroseconds: startedMicroseconds,
            executable: executable,
            port: port
        )
    }

    private static func makeControl(
        state: HarnessState,
        currentPID: pid_t = testParentPID,
        currentUID: uid_t = testUID
    ) -> DictationServerIdentity.ProcessControl {
        DictationServerIdentity.ProcessControl(
            snapshot: { pid, port in
                state.lock.withLock {
                    state.snapshotCalls += 1
                    let call = state.snapshotCalls
                    if let handler = state.snapshotHandler {
                        return handler(call, pid, port)
                    }
                    return nil
                }
            },
            ownsListener: { pid, port in
                state.lock.withLock {
                    state.listenerCalls += 1
                    let call = state.listenerCalls
                    if let handler = state.listenerHandler {
                        return handler(call, pid, port)
                    }
                    return false
                }
            },
            sendSignal: { pid, sig in
                state.lock.withLock {
                    state.signals.append((pid, sig))
                    let name = sig == SIGTERM ? "SIGTERM" : (sig == SIGKILL ? "SIGKILL" : String(sig))
                    state.events.append("signal:\(pid):\(name)")
                    if let handler = state.signalHandler {
                        return handler(pid, sig)
                    }
                    return 0
                }
            },
            sleep: { duration in
                state.lock.withLock {
                    state.sleepCalls += 1
                    state.currentTime = state.currentTime.advanced(by: duration)
                }
            },
            now: {
                state.lock.withLock { state.currentTime }
            },
            currentPID: { currentPID },
            currentUID: { currentUID }
        )
    }

    private static func makeDefaults(suite: String) throws -> UserDefaults {
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw NSError(domain: "LlamaServerOrphanTest", code: 1)
        }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private static var storageKey: String {
        (Bundle.main.bundleIdentifier ?? "szcast") + ".dictation.localServer.v1"
    }

    private static func saveIdentity(_ identity: DictationServerIdentity, to defaults: UserDefaults) throws {
        let data = try JSONEncoder().encode(identity)
        defaults.set(data, forKey: storageKey)
    }

    static func main() async throws {
        try testOrphanGracefulTerm()
        try testOrphanSigkillFallback()
        testOrphanStillAliveAfterKill()
        testOrphanPIDReuseDuringGraceSparesNewProcess()
        testOrphanPIDReuseAtKillBoundarySparesNewProcess()
        testOrphanListenerDroppedBeforeKillSparesProcess()
        testOrphanUnrelatedListenerSafety()
        try testOrphanMissingAndErrnoSafety()
        testOwnedChildTerminationAndPIDReuse()
        try await testManagerLiveRestart()
        try await testManagerOrphanReplacementTermAndKill()
        try await testManagerUnrelatedListenerThrowsCode5()
        try await testManagerTimeoutUsesSigkillFallback()
        try await testManagerStopUsesIdentityCheckedShutdown()
        try testRealSubprocessGracefulAndSigkill()
        let passed = checksPassed.withLock { $0 }
        print("llama-server orphan & lifecycle tests: \(passed) checks passed")
    }

    private static func testOrphanGracefulTerm() throws {
        let suite = "szcast.test.orphan.graceful.\(UUID().uuidString)"
        let defaults = try makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let saved = makeIdentity()
        try saveIdentity(saved, to: defaults)
        let state = HarnessState()
        let snap = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)
        state.snapshotHandler = { _, _, _ in
            state.signals.isEmpty ? snap : nil
        }
        state.listenerHandler = { _, _, _ in true }

        let outcome = DictationServerIdentity.retireOrphan(
            on: testPort,
            gracePeriod: .milliseconds(100),
            killWaitPeriod: .milliseconds(50),
            pollInterval: .milliseconds(25),
            userDefaults: defaults,
            control: makeControl(state: state)
        )
        expect(outcome == .terminatedGracefully, "Expected graceful orphan exit, got \(outcome)")
        expect(state.signals.count == 1 && state.signals[0].signal == SIGTERM, "Expected only SIGTERM")
        expect(state.signals[0].pid == orphanPID, "Expected signal targeting orphan PID")
    }

    private static func testOrphanSigkillFallback() throws {
        let suite = "szcast.test.orphan.sigkill.\(UUID().uuidString)"
        let defaults = try makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let saved = makeIdentity()
        try saveIdentity(saved, to: defaults)
        let state = HarnessState()
        let snap = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)
        state.snapshotHandler = { _, _, _ in
            let killed = state.signals.contains { $0.signal == SIGKILL }
            return killed ? nil : snap
        }
        state.listenerHandler = { _, _, _ in true }

        let outcome = DictationServerIdentity.retireOrphan(
            on: testPort,
            gracePeriod: .milliseconds(100),
            killWaitPeriod: .milliseconds(50),
            pollInterval: .milliseconds(25),
            userDefaults: defaults,
            control: makeControl(state: state)
        )
        expect(outcome == .killedAfterGrace, "Expected killedAfterGrace, got \(outcome)")
        expect(state.signals.map(\.signal) == [SIGTERM, SIGKILL], "Expected SIGTERM then SIGKILL")
        expect(state.listenerCalls >= 3, "Expected listener ownership re-verified before SIGKILL")
        expect(state.sleepCalls == 4, "Expected bounded polling across grace period")
    }

    private static func testOrphanStillAliveAfterKill() {
        let saved = makeIdentity()
        let state = HarnessState()
        let snap = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)
        state.snapshotHandler = { _, _, _ in snap }
        state.listenerHandler = { _, _, _ in true }

        let outcome = saved.retire(
            on: testPort,
            gracePeriod: .milliseconds(50),
            killWaitPeriod: .milliseconds(50),
            pollInterval: .milliseconds(25),
            control: makeControl(state: state)
        )
        expect(outcome == .stillAliveAfterKill, "Expected stillAliveAfterKill, got \(outcome)")
        expect(state.signals.map(\.signal) == [SIGTERM, SIGKILL], "Expected bounded SIGTERM then SIGKILL")
    }

    private static func testOrphanPIDReuseDuringGraceSparesNewProcess() {
        let saved = makeIdentity()
        let variants: [(String, DictationServerIdentity.ProcessSnapshot)] = [
            ("startedMicroseconds", .init(identity: makeIdentity(startedMicroseconds: 999_999), parent: 1)),
            ("startedSeconds", .init(identity: makeIdentity(startedSeconds: 1_700_000_001), parent: 1)),
            ("executable", .init(identity: makeIdentity(executable: "/usr/bin/python3"), parent: 1)),
            ("uid", .init(identity: makeIdentity(uid: testUID + 1), parent: 1)),
            ("parent", .init(identity: saved, parent: 888))
        ]
        for (label, replacement) in variants {
            let state = HarnessState()
            let original = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)
            state.snapshotHandler = { _, _, _ in
                state.signals.isEmpty ? original : replacement
            }
            state.listenerHandler = { _, _, _ in true }
            let outcome = saved.retire(
                on: testPort,
                gracePeriod: .milliseconds(100),
                killWaitPeriod: .milliseconds(50),
                pollInterval: .milliseconds(25),
                control: makeControl(state: state)
            )
            expect(
                outcome == .skippedIdentityMismatch,
                "PID reuse (\(label)) must skip SIGKILL, got \(outcome)"
            )
            expect(
                state.signals.map(\.signal) == [SIGTERM],
                "PID reuse (\(label)) must never receive SIGKILL"
            )
        }
    }

    private static func testOrphanPIDReuseAtKillBoundarySparesNewProcess() {
        let saved = makeIdentity()
        let original = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)
        let reused = DictationServerIdentity.ProcessSnapshot(
            identity: makeIdentity(executable: "/opt/other/daemon"),
            parent: 1
        )
        let state = HarnessState()
        // Pre-check 1 (1), TOCTOU pre-check 2 (2), 4 polls (3..6), final pre-SIGKILL check (7).
        state.snapshotHandler = { call, _, _ in
            call >= 7 ? reused : original
        }
        state.listenerHandler = { _, _, _ in true }

        let outcome = saved.retire(
            on: testPort,
            gracePeriod: .milliseconds(100),
            killWaitPeriod: .milliseconds(50),
            pollInterval: .milliseconds(25),
            control: makeControl(state: state)
        )
        expect(outcome == .skippedIdentityMismatch, "Expected final-boundary PID reuse to skip SIGKILL")
        expect(state.signals.map(\.signal) == [SIGTERM], "Must not send SIGKILL on final-boundary reuse")
    }

    private static func testOrphanListenerDroppedBeforeKillSparesProcess() {
        let saved = makeIdentity()
        let snap = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)
        let state = HarnessState()
        state.snapshotHandler = { _, _, _ in snap }
        // First 2 listener checks pass (before SIGTERM); 3rd check (before SIGKILL) fails.
        state.listenerHandler = { call, _, _ in call <= 2 }

        let outcome = saved.retire(
            on: testPort,
            gracePeriod: .milliseconds(100),
            killWaitPeriod: .milliseconds(50),
            pollInterval: .milliseconds(25),
            control: makeControl(state: state)
        )
        expect(outcome == .skippedListenerMismatch, "Expected listener mismatch before SIGKILL")
        expect(state.signals.map(\.signal) == [SIGTERM], "Must not send SIGKILL without socket ownership")
    }

    private static func testOrphanUnrelatedListenerSafety() {
        let saved = makeIdentity()
        let mismatchedSnapshots: [(String, DictationServerIdentity, DictationServerIdentity.ProcessSnapshot, Bool)] = [
            ("wrong pid", saved, .init(identity: makeIdentity(pid: orphanPID + 1), parent: 1), true),
            ("wrong uid", saved, .init(identity: makeIdentity(uid: testUID + 1), parent: 1), true),
            ("wrong parent", saved, .init(identity: saved, parent: 777), true),
            ("wrong startedSeconds", saved, .init(identity: makeIdentity(startedSeconds: 1_700_000_099), parent: 1), true),
            ("wrong startedMicroseconds", saved, .init(identity: makeIdentity(startedMicroseconds: 1), parent: 1), true),
            ("wrong executable", saved, .init(identity: makeIdentity(executable: "/usr/bin/ruby"), parent: 1), true),
            ("wrong port", saved, .init(identity: makeIdentity(port: testPort + 1), parent: 1), true),
            (
                "zero start time",
                makeIdentity(startedSeconds: 0),
                .init(identity: makeIdentity(startedSeconds: 0), parent: 1),
                true
            ),
            ("pid <= 1", makeIdentity(pid: 1), .init(identity: makeIdentity(pid: 1), parent: 1), true),
            ("self pid", makeIdentity(pid: getpid()), .init(identity: makeIdentity(pid: getpid()), parent: 1), true),
            ("no socket ownership", saved, .init(identity: saved, parent: 1), false)
        ]

        for (label, target, snap, owns) in mismatchedSnapshots {
            let state = HarnessState()
            state.snapshotHandler = { _, _, _ in snap }
            state.listenerHandler = { _, _, _ in owns }
            let outcome = target.retire(
                on: testPort,
                gracePeriod: .milliseconds(50),
                killWaitPeriod: .milliseconds(50),
                pollInterval: .milliseconds(25),
                control: makeControl(state: state)
            )
            let expected: DictationServerIdentity.TerminationOutcome = owns
                ? .skippedIdentityMismatch
                : .skippedListenerMismatch
            expect(outcome == expected, "Case '\(label)': expected \(expected), got \(outcome)")
            expect(state.signals.isEmpty, "Case '\(label)': must never signal unrelated listener")
        }
    }

    private static func testOrphanMissingAndErrnoSafety() throws {
        let suite = "szcast.test.orphan.errno.\(UUID().uuidString)"
        let defaults = try makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // Empty UserDefaults
        let emptyState = HarnessState()
        let emptyOutcome = DictationServerIdentity.retireOrphan(
            on: testPort, userDefaults: defaults, control: makeControl(state: emptyState)
        )
        expect(emptyOutcome == .alreadyExited && emptyState.signals.isEmpty, "Empty defaults must exit cleanly")

        // Corrupt UserDefaults record
        defaults.set(Data("not-json".utf8), forKey: storageKey)
        let corruptState = HarnessState()
        let corruptOutcome = DictationServerIdentity.retireOrphan(
            on: testPort, userDefaults: defaults, control: makeControl(state: corruptState)
        )
        expect(corruptOutcome == .alreadyExited && corruptState.signals.isEmpty, "Corrupt data must exit cleanly")

        let saved = makeIdentity()
        try saveIdentity(saved, to: defaults)
        let snap = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)

        // Missing before SIGTERM
        let missingState = HarnessState()
        missingState.snapshotHandler = { _, _, _ in nil }
        missingState.listenerHandler = { _, _, _ in true }
        expect(
            saved.retire(on: testPort, control: makeControl(state: missingState)) == .alreadyExited
                && missingState.signals.isEmpty,
            "Missing PID must exit with no signals"
        )

        // Disappears between first verify and TOCTOU re-verify
        let raceState = HarnessState()
        raceState.snapshotHandler = { call, _, _ in call == 1 ? snap : nil }
        raceState.listenerHandler = { _, _, _ in true }
        expect(
            saved.retire(on: testPort, control: makeControl(state: raceState)) == .alreadyExited
                && raceState.signals.isEmpty,
            "Race exit before SIGTERM must send no signals"
        )

        // ESRCH on SIGTERM
        let esrchTermState = HarnessState()
        esrchTermState.snapshotHandler = { _, _, _ in snap }
        esrchTermState.listenerHandler = { _, _, _ in true }
        esrchTermState.signalHandler = { _, _ in ESRCH }
        expect(
            saved.retire(on: testPort, control: makeControl(state: esrchTermState)) == .alreadyExited
                && esrchTermState.signals.map(\.signal) == [SIGTERM],
            "ESRCH on SIGTERM must return alreadyExited without SIGKILL"
        )

        // ESRCH on SIGKILL
        let esrchKillState = HarnessState()
        esrchKillState.snapshotHandler = { _, _, _ in snap }
        esrchKillState.listenerHandler = { _, _, _ in true }
        esrchKillState.signalHandler = { _, sig in sig == SIGKILL ? ESRCH : 0 }
        expect(
            saved.retire(
                on: testPort,
                gracePeriod: .milliseconds(50),
                pollInterval: .milliseconds(25),
                control: makeControl(state: esrchKillState)
            ) == .terminatedGracefully,
            "ESRCH on SIGKILL must return terminatedGracefully"
        )

        // EPERM on SIGTERM
        let epermTermState = HarnessState()
        epermTermState.snapshotHandler = { _, _, _ in snap }
        epermTermState.listenerHandler = { _, _, _ in true }
        epermTermState.signalHandler = { _, _ in EPERM }
        expect(
            saved.retire(on: testPort, control: makeControl(state: epermTermState)) == .signalFailed(EPERM)
                && epermTermState.signals.map(\.signal) == [SIGTERM],
            "EPERM on SIGTERM must return signalFailed(EPERM) without SIGKILL"
        )

        // EPERM on SIGKILL
        let epermKillState = HarnessState()
        epermKillState.snapshotHandler = { _, _, _ in snap }
        epermKillState.listenerHandler = { _, _, _ in true }
        epermKillState.signalHandler = { _, sig in sig == SIGKILL ? EPERM : 0 }
        expect(
            saved.retire(
                on: testPort,
                gracePeriod: .milliseconds(50),
                pollInterval: .milliseconds(25),
                control: makeControl(state: epermKillState)
            ) == .signalFailed(EPERM),
            "EPERM on SIGKILL must return signalFailed(EPERM)"
        )
    }

    private static func testOwnedChildTerminationAndPIDReuse() {
        let childID = makeIdentity(pid: 7001)
        let childSnap = DictationServerIdentity.ProcessSnapshot(identity: childID, parent: testParentPID)

        // Graceful SIGTERM
        let termState = HarnessState()
        termState.snapshotHandler = { _, _, _ in termState.signals.isEmpty ? childSnap : nil }
        let termOutcome = DictationServerIdentity.terminateChild(
            pid: 7001,
            expectedIdentity: childID,
            isRunning: { termState.lock.withLock { termState.signals.isEmpty } },
            gracePeriod: .milliseconds(60),
            killWaitPeriod: .milliseconds(40),
            pollInterval: .milliseconds(20),
            control: makeControl(state: termState)
        )
        expect(termOutcome == .terminatedGracefully, "Expected child graceful SIGTERM")
        expect(termState.signals.map(\.signal) == [SIGTERM], "Expected only SIGTERM for graceful child")

        // Ignores SIGTERM -> SIGKILL fallback
        let killState = HarnessState()
        killState.snapshotHandler = { _, _, _ in
            killState.signals.contains { $0.signal == SIGKILL } ? nil : childSnap
        }
        let killOutcome = DictationServerIdentity.terminateChild(
            pid: 7001,
            expectedIdentity: childID,
            isRunning: { killState.lock.withLock { !killState.signals.contains { $0.signal == SIGKILL } } },
            gracePeriod: .milliseconds(60),
            killWaitPeriod: .milliseconds(40),
            pollInterval: .milliseconds(20),
            control: makeControl(state: killState)
        )
        expect(killOutcome == .killedAfterGrace, "Expected child killedAfterGrace")
        expect(killState.signals.map(\.signal) == [SIGTERM, SIGKILL], "Expected SIGTERM then SIGKILL")

        // PID mismatch before SIGTERM
        let mismatchState = HarnessState()
        mismatchState.snapshotHandler = { _, _, _ in
            .init(identity: makeIdentity(pid: 7001, executable: "/bin/other"), parent: testParentPID)
        }
        expect(
            DictationServerIdentity.terminateChild(
                pid: 7001,
                expectedIdentity: childID,
                isRunning: { true },
                control: makeControl(state: mismatchState)
            ) == .skippedIdentityMismatch && mismatchState.signals.isEmpty,
            "Child identity mismatch before SIGTERM must send zero signals"
        )

        // expectedIdentity.pid != pid
        let pidArgState = HarnessState()
        expect(
            DictationServerIdentity.terminateChild(
                pid: 7002,
                expectedIdentity: childID,
                isRunning: { true },
                control: makeControl(state: pidArgState)
            ) == .skippedIdentityMismatch && pidArgState.signals.isEmpty,
            "Mismatched pid argument must send zero signals"
        )

        // Wrong parent (e.g., parent == 1 instead of our PID)
        let wrongParentState = HarnessState()
        wrongParentState.snapshotHandler = { _, _, _ in .init(identity: childID, parent: 1) }
        expect(
            DictationServerIdentity.terminateChild(
                pid: 7001,
                expectedIdentity: childID,
                isRunning: { true },
                control: makeControl(state: wrongParentState)
            ) == .skippedIdentityMismatch && wrongParentState.signals.isEmpty,
            "Child with non-matching parent must send zero signals"
        )

        // PID reused during grace period -> never SIGKILL
        let reuseState = HarnessState()
        let reusedSnap = DictationServerIdentity.ProcessSnapshot(
            identity: makeIdentity(pid: 7001, startedMicroseconds: 999_001),
            parent: testParentPID
        )
        reuseState.snapshotHandler = { _, _, _ in reuseState.signals.isEmpty ? childSnap : reusedSnap }
        let reuseOutcome = DictationServerIdentity.terminateChild(
            pid: 7001,
            expectedIdentity: childID,
            isRunning: { true },
            gracePeriod: .milliseconds(60),
            killWaitPeriod: .milliseconds(40),
            pollInterval: .milliseconds(20),
            control: makeControl(state: reuseState)
        )
        expect(reuseOutcome == .skippedIdentityMismatch, "Child PID reuse during grace must skip SIGKILL")
        expect(reuseState.signals.map(\.signal) == [SIGTERM], "Must not SIGKILL reused child PID")

        // PID reused at exact pre-SIGKILL boundary (call 1 pre-SIGTERM, calls 2..4 polls, call 5 pre-SIGKILL)
        let boundaryState = HarnessState()
        boundaryState.snapshotHandler = { call, _, _ in call >= 5 ? reusedSnap : childSnap }
        let boundaryOutcome = DictationServerIdentity.terminateChild(
            pid: 7001,
            expectedIdentity: childID,
            isRunning: { true },
            gracePeriod: .milliseconds(60),
            killWaitPeriod: .milliseconds(40),
            pollInterval: .milliseconds(20),
            control: makeControl(state: boundaryState)
        )
        expect(boundaryOutcome == .skippedIdentityMismatch, "Final-boundary child PID reuse must skip SIGKILL")
        expect(boundaryState.signals.map(\.signal) == [SIGTERM], "Must not SIGKILL on final-boundary child reuse")

        // ESRCH on SIGTERM and SIGKILL
        let esrchTerm = HarnessState()
        esrchTerm.snapshotHandler = { _, _, _ in childSnap }
        esrchTerm.signalHandler = { _, _ in ESRCH }
        expect(
            DictationServerIdentity.terminateChild(
                pid: 7001, expectedIdentity: childID, isRunning: { true }, control: makeControl(state: esrchTerm)
            ) == .alreadyExited,
            "Child ESRCH on SIGTERM must return alreadyExited"
        )

        let esrchKill = HarnessState()
        esrchKill.snapshotHandler = { _, _, _ in childSnap }
        esrchKill.signalHandler = { _, sig in sig == SIGKILL ? ESRCH : 0 }
        expect(
            DictationServerIdentity.terminateChild(
                pid: 7001,
                expectedIdentity: childID,
                isRunning: { true },
                gracePeriod: .milliseconds(40),
                pollInterval: .milliseconds(20),
                control: makeControl(state: esrchKill)
            ) == .terminatedGracefully,
            "Child ESRCH on SIGKILL must return terminatedGracefully"
        )

        // Already stopped handle
        let stoppedState = HarnessState()
        expect(
            DictationServerIdentity.terminateChild(
                pid: 7001, expectedIdentity: childID, isRunning: { false }, control: makeControl(state: stoppedState)
            ) == .alreadyExited && stoppedState.signals.isEmpty,
            "Already-stopped child must return alreadyExited with no signals"
        )
    }

    @MainActor
    private static func testManagerLiveRestart() async throws {
        final class MockProc: @unchecked Sendable {
            let lock = OSAllocatedUnfairLock()
            let pid: pid_t
            var running = true
            init(pid: pid_t) { self.pid = pid }
        }

        final class World: @unchecked Sendable {
            let lock = OSAllocatedUnfairLock()
            var nextPID: pid_t = 1001
            var procs: [pid_t: MockProc] = [:]
            var events: [String] = []
        }

        let world = World()
        let deps = DictationLlamaServerManager.Dependencies(
            resolveModel: { _ in URL(fileURLWithPath: "/fake/model.gguf") },
            resolveBinary: { URL(fileURLWithPath: executablePath) },
            isPortListening: { _ in world.lock.withLock { world.procs.values.contains { $0.running } } },
            retireOrphan: { _ in
                world.lock.withLock { world.events.append("retireOrphan") }
                return .alreadyExited
            },
            recordChild: { pid, _, port in
                world.lock.withLock { world.events.append("record:\(pid)") }
                return makeIdentity(pid: pid, port: port)
            },
            terminateChild: { pid, _, _ in
                world.lock.withLock {
                    world.events.append("terminate:\(pid):SIGTERM")
                    world.procs[pid]?.running = false
                }
                return .terminatedGracefully
            },
            launchProcess: { _, _ in
                let proc = world.lock.withLock { () -> MockProc in
                    let p = MockProc(pid: world.nextPID)
                    world.nextPID += 1
                    world.procs[p.pid] = p
                    world.events.append("launch:\(p.pid)")
                    return p
                }
                return DictationLlamaServerManager.ServerProcessHandle(
                    identityObject: proc,
                    pid: { proc.pid },
                    isRunning: { proc.lock.withLock { proc.running } },
                    terminateWithoutIdentity: { proc.lock.withLock { proc.running = false } }
                )
            },
            ownsListener: { pid, _ in
                world.lock.withLock { world.procs[pid]?.running == true }
            },
            checkHealth: { _ in
                world.lock.withLock {
                    if let active = world.procs.values.first(where: { $0.running }) {
                        world.events.append("health:\(active.pid)")
                        return true
                    }
                    return false
                }
            },
            defaultPort: testPort,
            pollAttempts: 5,
            initialPollMs: 5,
            slowPollMs: 5
        )

        let manager = DictationLlamaServerManager(dependencies: deps)
        let firstURL = try await manager.ensureRunning(model: .s1Mini)
        expect(firstURL.port == testPort && manager.isRunning, "First launch must succeed")

        let secondURL = try await manager.ensureRunning(model: .s1Mini, forceRestart: true)
        expect(secondURL.port == testPort && manager.isRunning, "Live restart must succeed")

        let events = world.lock.withLock { world.events }
        let expectedEvents = [
            "retireOrphan", "launch:1001", "record:1001", "health:1001",
            "terminate:1001:SIGTERM", "retireOrphan", "launch:1002", "record:1002", "health:1002"
        ]
        expect(events == expectedEvents, "Unexpected restart sequence: \(events)")

        manager.stop()
        await OffMainModelTeardown.perform {}
        expect(!manager.isRunning, "Manager must report stopped after stop()")
    }

    @MainActor
    private static func testManagerOrphanReplacementTermAndKill() async throws {
        for ignoresTerm in [false, true] {
            let suite = "szcast.test.manager.orphan.\(UUID().uuidString)"
            let defaults = try makeDefaults(suite: suite)
            defer { defaults.removePersistentDomain(forName: suite) }

            let saved = makeIdentity()
            try saveIdentity(saved, to: defaults)

            let orphanState = HarnessState()
            let orphanSnap = DictationServerIdentity.ProcessSnapshot(identity: saved, parent: 1)
            orphanState.snapshotHandler = { _, _, _ in
                let dead = ignoresTerm
                    ? orphanState.signals.contains { $0.signal == SIGKILL }
                    : orphanState.signals.contains { $0.signal == SIGTERM }
                return dead ? nil : orphanSnap
            }
            orphanState.listenerHandler = { _, _, _ in
                let dead = ignoresTerm
                    ? orphanState.signals.contains { $0.signal == SIGKILL }
                    : orphanState.signals.contains { $0.signal == SIGTERM }
                return !dead
            }

            let control = makeControl(state: orphanState)
            let launched = OSAllocatedUnfairLock(initialState: false)
            let deps = DictationLlamaServerManager.Dependencies(
                resolveModel: { _ in URL(fileURLWithPath: "/fake/model.gguf") },
                resolveBinary: { URL(fileURLWithPath: executablePath) },
                isPortListening: { port in
                    orphanState.ownsListenerOrAlive(port: port, ignoresTerm: ignoresTerm)
                },
                retireOrphan: { port in
                    guard let scopedDefaults = UserDefaults(suiteName: suite) else {
                        return .alreadyExited
                    }
                    return DictationServerIdentity.retireOrphan(
                        on: port,
                        gracePeriod: .milliseconds(60),
                        killWaitPeriod: .milliseconds(40),
                        pollInterval: .milliseconds(20),
                        userDefaults: scopedDefaults,
                        control: control
                    )
                },
                recordChild: { pid, _, port in makeIdentity(pid: pid, port: port) },
                terminateChild: { _, _, _ in .terminatedGracefully },
                launchProcess: { _, _ in
                    launched.withLock { $0 = true }
                    return DictationLlamaServerManager.ServerProcessHandle(
                        identityObject: NSObject(),
                        pid: { 2001 },
                        isRunning: { true },
                        terminateWithoutIdentity: {}
                    )
                },
                ownsListener: { pid, _ in pid == 2001 },
                checkHealth: { _ in true },
                defaultPort: testPort,
                pollAttempts: 5,
                initialPollMs: 5,
                slowPollMs: 5
            )

            let manager = DictationLlamaServerManager(dependencies: deps)
            let url = try await manager.ensureRunning(model: .s1Mini)
            expect(url.port == testPort && launched.withLock { $0 }, "Replacement must launch new server")
            let expectedSignals: [Int32] = ignoresTerm ? [SIGTERM, SIGKILL] : [SIGTERM]
            expect(
                orphanState.signals.map(\.signal) == expectedSignals,
                "Unexpected orphan signals (ignoresTerm=\(ignoresTerm)): \(orphanState.signals)"
            )
            manager.stop()
            await OffMainModelTeardown.perform {}
        }
    }

    @MainActor
    private static func testManagerUnrelatedListenerThrowsCode5() async throws {
        let suite = "szcast.test.manager.unrelated.\(UUID().uuidString)"
        let defaults = try makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let saved = makeIdentity()
        try saveIdentity(saved, to: defaults)

        let state = HarnessState()
        // Unrelated listener: same port, wrong executable.
        state.snapshotHandler = { _, _, _ in
            .init(identity: makeIdentity(executable: "/usr/bin/unrelated"), parent: 1)
        }
        state.listenerHandler = { _, _, _ in true }
        let control = makeControl(state: state)
        let launched = OSAllocatedUnfairLock(initialState: false)

        let deps = DictationLlamaServerManager.Dependencies(
            resolveModel: { _ in URL(fileURLWithPath: "/fake/model.gguf") },
            resolveBinary: { URL(fileURLWithPath: executablePath) },
            isPortListening: { _ in true },
            retireOrphan: { port in
                guard let scopedDefaults = UserDefaults(suiteName: suite) else {
                    return .alreadyExited
                }
                return DictationServerIdentity.retireOrphan(
                    on: port,
                    gracePeriod: .milliseconds(40),
                    killWaitPeriod: .milliseconds(40),
                    pollInterval: .milliseconds(20),
                    userDefaults: scopedDefaults,
                    control: control
                )
            },
            recordChild: { pid, _, port in makeIdentity(pid: pid, port: port) },
            terminateChild: { _, _, _ in .alreadyExited },
            launchProcess: { _, _ in
                launched.withLock { $0 = true }
                throw NSError(domain: "ShouldNotLaunch", code: 99)
            },
            ownsListener: { _, _ in false },
            checkHealth: { _ in false },
            defaultPort: testPort,
            pollAttempts: 2,
            initialPollMs: 5,
            slowPollMs: 5
        )

        let manager = DictationLlamaServerManager(dependencies: deps)
        var caught: NSError?
        do {
            _ = try await manager.ensureRunning(model: .s1Mini)
        } catch let error as NSError {
            caught = error
        }
        expect(caught?.domain == "DictationLlamaServer" && caught?.code == 5, "Expected error code 5")
        expect(state.signals.isEmpty, "Unrelated listener must never receive SIGTERM or SIGKILL")
        expect(!launched.withLock { $0 }, "Must not launch replacement while unrelated listener holds port")
    }

    @MainActor
    private static func testManagerTimeoutUsesSigkillFallback() async throws {
        let state = HarnessState()
        let childID = makeIdentity(pid: 3001)
        let childSnap = DictationServerIdentity.ProcessSnapshot(identity: childID, parent: testParentPID)
        state.snapshotHandler = { _, _, _ in
            state.signals.contains { $0.signal == SIGKILL } ? nil : childSnap
        }
        let control = makeControl(state: state)

        let deps = DictationLlamaServerManager.Dependencies(
            resolveModel: { _ in URL(fileURLWithPath: "/fake/model.gguf") },
            resolveBinary: { URL(fileURLWithPath: executablePath) },
            isPortListening: { _ in false },
            retireOrphan: { _ in .alreadyExited },
            recordChild: { pid, _, port in makeIdentity(pid: pid, port: port) },
            terminateChild: { pid, identity, isRunning in
                DictationServerIdentity.terminateChild(
                    pid: pid,
                    expectedIdentity: identity,
                    isRunning: isRunning,
                    gracePeriod: .milliseconds(40),
                    killWaitPeriod: .milliseconds(40),
                    pollInterval: .milliseconds(20),
                    control: control
                )
            },
            launchProcess: { _, _ in
                DictationLlamaServerManager.ServerProcessHandle(
                    identityObject: NSObject(),
                    pid: { 3001 },
                    isRunning: { state.lock.withLock { !state.signals.contains { $0.signal == SIGKILL } } },
                    terminateWithoutIdentity: {}
                )
            },
            ownsListener: { _, _ in false },
            checkHealth: { _ in false },
            defaultPort: testPort,
            pollAttempts: 1,
            initialPollMs: 1,
            slowPollMs: 1
        )

        let manager = DictationLlamaServerManager(dependencies: deps)
        var caught: NSError?
        do {
            _ = try await manager.ensureRunning(model: .s1Mini)
        } catch let error as NSError {
            caught = error
        }
        await OffMainModelTeardown.perform {}
        expect(caught?.domain == "DictationLlamaServer" && caught?.code == 4, "Expected timeout error code 4")
        expect(state.signals.map(\.signal) == [SIGTERM, SIGKILL], "Timed-out child must get SIGTERM -> SIGKILL")
        expect(!manager.isRunning, "Manager must clear running state after timeout")
    }

    @MainActor
    private static func testManagerStopUsesIdentityCheckedShutdown() async throws {
        let state = HarnessState()
        let childID = makeIdentity(pid: 4001)
        let childSnap = DictationServerIdentity.ProcessSnapshot(identity: childID, parent: testParentPID)
        state.snapshotHandler = { _, _, _ in
            state.signals.contains { $0.signal == SIGKILL } ? nil : childSnap
        }
        let control = makeControl(state: state)

        let deps = DictationLlamaServerManager.Dependencies(
            resolveModel: { _ in URL(fileURLWithPath: "/fake/model.gguf") },
            resolveBinary: { URL(fileURLWithPath: executablePath) },
            isPortListening: { _ in false },
            retireOrphan: { _ in .alreadyExited },
            recordChild: { pid, _, port in makeIdentity(pid: pid, port: port) },
            terminateChild: { pid, identity, isRunning in
                DictationServerIdentity.terminateChild(
                    pid: pid,
                    expectedIdentity: identity,
                    isRunning: isRunning,
                    gracePeriod: .milliseconds(40),
                    killWaitPeriod: .milliseconds(40),
                    pollInterval: .milliseconds(20),
                    control: control
                )
            },
            launchProcess: { _, _ in
                DictationLlamaServerManager.ServerProcessHandle(
                    identityObject: NSObject(),
                    pid: { 4001 },
                    isRunning: { state.lock.withLock { !state.signals.contains { $0.signal == SIGKILL } } },
                    terminateWithoutIdentity: {}
                )
            },
            ownsListener: { pid, _ in pid == 4001 },
            checkHealth: { _ in true },
            defaultPort: testPort,
            pollAttempts: 3,
            initialPollMs: 5,
            slowPollMs: 5
        )

        let manager = DictationLlamaServerManager(dependencies: deps)
        _ = try await manager.ensureRunning(model: .s1Mini)
        expect(manager.isRunning, "Manager must be running before stop()")

        manager.stop()
        await OffMainModelTeardown.perform {}
        expect(!manager.isRunning, "Manager must be stopped after stop()")
        expect(state.signals.map(\.signal) == [SIGTERM, SIGKILL], "stop() must escalate to verified SIGKILL")
    }

    private static func testRealSubprocessGracefulAndSigkill() throws {
        let suite = "szcast.test.real.subprocess.\(UUID().uuidString)"
        let defaults = try makeDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let perl = URL(fileURLWithPath: "/usr/bin/perl")
        guard FileManager.default.isExecutableFile(atPath: perl.path) else {
            fputs("SKIP: /usr/bin/perl unavailable\n", stderr)
            return
        }

        // 1) Real subprocess honoring SIGTERM
        let gracefulProc = Process()
        gracefulProc.executableURL = perl
        gracefulProc.arguments = ["-e", "select(undef, undef, undef, 30)"]
        gracefulProc.standardOutput = FileHandle.nullDevice
        gracefulProc.standardError = FileHandle.nullDevice
        try gracefulProc.run()
        defer {
            if gracefulProc.isRunning {
                kill(gracefulProc.processIdentifier, SIGKILL)
                gracefulProc.waitUntilExit()
            }
        }
        guard let gracefulID = DictationServerIdentity.recordChildIdentity(
            pid: gracefulProc.processIdentifier,
            binary: perl,
            port: testPort,
            userDefaults: defaults
        ) else {
            expect(false, "recordChildIdentity failed for real graceful subprocess")
            return
        }
        let gracefulOutcome = DictationServerIdentity.terminateChild(
            pid: gracefulProc.processIdentifier,
            expectedIdentity: gracefulID,
            isRunning: { gracefulProc.isRunning },
            gracePeriod: .milliseconds(500),
            killWaitPeriod: .milliseconds(500),
            pollInterval: .milliseconds(20)
        )
        expect(gracefulOutcome == .terminatedGracefully, "Real child should exit on SIGTERM, got \(gracefulOutcome)")
        gracefulProc.waitUntilExit()
        expect(!gracefulProc.isRunning, "Real graceful child must not remain running")

        // 2) Real subprocess ignoring SIGTERM -> reaped cleanly via verified SIGKILL
        let stubbornProc = Process()
        stubbornProc.executableURL = perl
        stubbornProc.arguments = ["-e", "$SIG{TERM}='IGNORE'; select(undef, undef, undef, 30)"]
        stubbornProc.standardOutput = FileHandle.nullDevice
        stubbornProc.standardError = FileHandle.nullDevice
        try stubbornProc.run()
        defer {
            if stubbornProc.isRunning {
                kill(stubbornProc.processIdentifier, SIGKILL)
                stubbornProc.waitUntilExit()
            }
        }
        guard let stubbornID = DictationServerIdentity.recordChildIdentity(
            pid: stubbornProc.processIdentifier,
            binary: perl,
            port: testPort,
            userDefaults: defaults
        ) else {
            expect(false, "recordChildIdentity failed for real SIGTERM-ignoring subprocess")
            return
        }
        // Let perl finish installing its SIGTERM ignore handler before signaling.
        Thread.sleep(forTimeInterval: 0.1)
        let stubbornOutcome = DictationServerIdentity.terminateChild(
            pid: stubbornProc.processIdentifier,
            expectedIdentity: stubbornID,
            isRunning: { stubbornProc.isRunning },
            gracePeriod: .milliseconds(200),
            killWaitPeriod: .milliseconds(500),
            pollInterval: .milliseconds(20)
        )
        expect(stubbornOutcome == .killedAfterGrace, "Real stubborn child must get SIGKILL, got \(stubbornOutcome)")
        stubbornProc.waitUntilExit()
        expect(!stubbornProc.isRunning, "Real stubborn child must not remain running")
        expect(
            stubbornProc.terminationReason == .uncaughtSignal && stubbornProc.terminationStatus == SIGKILL,
            "Expected SIGKILL termination status, got \(stubbornProc.terminationReason)/\(stubbornProc.terminationStatus)"
        )
    }
}
