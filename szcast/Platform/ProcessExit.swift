import Darwin
import Foundation

/// Captures a child process's kernel start timestamp to guard `SIGKILL` against PID reuse.
struct ProcessStartTimestamp: Equatable, Sendable {
    let sec: UInt64
    let usec: UInt64

    static func capture(pid: pid_t) -> ProcessStartTimestamp? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid)
        else { return nil }
        return ProcessStartTimestamp(sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }
}

/// Shared safe termination helpers: `SIGTERM` → grace → PID-reuse-checked `SIGKILL`.
enum BoundedProcess {
    static func terminateSafely(
        _ process: Process,
        grace: TimeInterval = 0.3,
        startTimestamp: ProcessStartTimestamp? = nil,
        queue: DispatchQueue = .global(qos: .utility),
        shouldKill: (@Sendable () -> Bool)? = nil
    ) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        guard pid > 1 else { return }
        let expectedStart = startTimestamp ?? ProcessStartTimestamp.capture(pid: pid)
        process.terminate()
        let delay = max(0.02, grace)
        queue.asyncAfter(deadline: .now() + delay) {
            guard shouldKill?() ?? true, process.isRunning, process.processIdentifier == pid else { return }
            sendKillIfMatching(pid: pid, expectedStart: expectedStart)
        }
    }

    static func waitAndTerminateSafely(
        _ process: Process,
        exit: ProcessExit,
        grace: TimeInterval = 0.35,
        startTimestamp: ProcessStartTimestamp? = nil
    ) {
        let pid = process.processIdentifier
        let expectedStart = startTimestamp ?? ProcessStartTimestamp.capture(pid: pid)
        if process.isRunning, pid > 1 {
            process.terminate()
            let ms = Int(max(20, grace * 1000))
            if !exit.wait(timeout: .milliseconds(ms)), process.isRunning, process.processIdentifier == pid {
                sendKillIfMatching(pid: pid, expectedStart: expectedStart)
            }
        }
        exit.wait()
    }

    static func sendKillIfMatching(pid: pid_t, expectedStart: ProcessStartTimestamp?) {
        guard pid > 1 else { return }
        if let expectedStart,
           let currentStart = ProcessStartTimestamp.capture(pid: pid),
           currentStart != expectedStart
        {
            return
        }
        kill(pid, SIGKILL)
    }
}

extension Process {
    /// Use instead of `waitUntilExit`, whose run loop can miss the exit on a GCD thread and hang.
    func runObservingExit() throws -> ProcessExit {
        let exit = ProcessExit()
        terminationHandler = { _ in exit.signal() }
        try run()
        return exit
    }
}

/// Blocks without a run loop, and every wait after the exit returns at once.
struct ProcessExit: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    fileprivate func signal() {
        semaphore.signal()
    }

    func wait() {
        semaphore.wait()
        semaphore.signal()
    }

    func wait(timeout: DispatchTimeInterval) -> Bool {
        let result = semaphore.wait(timeout: .now() + timeout)
        if result == .success {
            semaphore.signal()
        }
        return result == .success
    }
}
