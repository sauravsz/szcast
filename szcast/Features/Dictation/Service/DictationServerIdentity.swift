import Darwin
import Foundation

// A port and a process name are not evidence that szcast launched the listener.
struct DictationServerIdentity: Codable, Equatable, Sendable {
    let pid: pid_t
    let uid: uid_t
    let startedSeconds: UInt64
    let startedMicroseconds: UInt64
    let executable: String
    let port: Int

    private static var storageKey: String {
        (Bundle.main.bundleIdentifier ?? "szcast") + ".dictation.localServer.v1"
    }

    static func recordChild(pid: pid_t, binary: URL, port: Int) -> Bool {
        guard let (child, parent) = snapshot(pid: pid, port: port), parent == getpid(),
              child.uid == geteuid(), child.executable == binary.resolvingSymlinksInPath().path,
              let data = try? JSONEncoder().encode(child) else { return false }
        UserDefaults.standard.set(data, forKey: storageKey)
        return true
    }

    func matchesOrphan(_ current: Self, parent: pid_t, owner: uid_t, on port: Int) -> Bool {
        pid > 1 && pid != getpid() && parent == 1 && uid == owner && self.port == port
            && startedSeconds > 0 && self == current
    }

    static func retireOrphan(on port: Int) {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.isOrphan(on: port), ownsListener(pid: saved.pid, port: port),
              saved.isOrphan(on: port), kill(saved.pid, SIGTERM) == 0 else { return }
        let deadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < deadline && saved.isOrphan(on: port) {
            Thread.sleep(forTimeInterval: 0.025)
        }
    }

    private func isOrphan(on port: Int) -> Bool {
        guard let (current, parent) = Self.snapshot(pid: pid, port: port) else { return false }
        return matchesOrphan(current, parent: parent, owner: geteuid(), on: port)
    }

    private static func snapshot(pid: pid_t, port: Int) -> (Self, pid_t)? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_uid == info.pbi_ruid,
              let parent = pid_t(exactly: info.pbi_ppid),
              proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              let executable = path.withUnsafeBufferPointer({ buffer in
                  buffer.baseAddress.flatMap { String(validatingCString: $0) }
              })
        else { return nil }
        return (Self(
            pid: pid, uid: info.pbi_uid,
            startedSeconds: info.pbi_start_tvsec, startedMicroseconds: info.pbi_start_tvusec,
            executable: executable, port: port
        ), parent)
    }

    static func ownsListener(pid: pid_t, port: Int) -> Bool {
        guard pid > 1, (1...65535).contains(port) else { return false }
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-t", "-a", "-p", String(pid), "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        guard (try? lsof.run()) != nil else { return false }
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        lsof.waitUntilExit()
        return lsof.terminationStatus == 0
            && String(data: result, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == String(pid)
    }
}
