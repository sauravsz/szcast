import Foundation

/// Finds a user's CLI the way their Terminal would; the app's own PATH is Finder's.
enum ExecutableLocator {
    /// `extraHomePaths` are home-relative executable paths for installs that own no shared `bin`.
    nonisolated static func locate(
        _ command: String,
        extraHomePaths: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> URL? {
        // The shell's answer wins: a stale install in a well-known prefix can shadow the working one.
        if let path = await shellLookup(command, shell: loginShell()) {
            let url = URL(fileURLWithPath: path)
            if isExecutable(url) { return url }
        }
        return wellKnown(command, extraHomePaths: extraHomePaths, environment: environment)
            .first(where: isExecutable)
    }

    /// An npm or Homebrew CLI is `env node`, and Finder's PATH has no `node` for it to find.
    nonisolated static func environment(
        running executable: URL,
        adding extra: [String: String] = [:],
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let paths =
            [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
            + [inherited["PATH"] ?? "/usr/bin:/bin"]
        return
            inherited
            .merging(extra) { _, new in new }
            .merging(["NO_COLOR": "1", "PATH": paths.joined(separator: ":")]) { _, new in new }
    }

    nonisolated private static func wellKnown(
        _ command: String, extraHomePaths: [String], environment: [String: String]
    ) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0)).appending(path: command) }
        candidates += ["/opt/homebrew/bin", "/usr/local/bin"].map {
            URL(fileURLWithPath: $0).appending(path: command)
        }
        candidates += [
            ".local/bin", ".npm-global/bin", ".volta/bin", ".bun/bin", ".cargo/bin",
            ".local/share/mise/shims", ".asdf/shims"
        ].map { home.appending(path: $0).appending(path: command) }
        candidates += extraHomePaths.map { home.appending(path: $0) }
        candidates += nvmInstalls(command, in: home)
        return candidates
    }

    /// nvm keeps one `bin` per Node version; the newest is the one `nvm use default` would pick.
    nonisolated private static func nvmInstalls(_ command: String, in home: URL) -> [URL] {
        let versions = home.appending(path: ".nvm/versions/node")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []
        return
            names
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { versions.appending(path: $0).appending(path: "bin/\(command)") }
    }

    nonisolated private static func isExecutable(_ url: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: url.path)
    }

    private nonisolated static let lookupQueue = DispatchQueue(
        label: "com.sauravsz.szcast.executable-locator",
        qos: .utility,
        attributes: .concurrent
    )

    /// `-i` reads the rc file that puts a version manager on PATH; a watchdog bounds a hang.
    nonisolated static func shellLookup(_ command: String, shell: URL) async -> String? {
        let state = NSLock()
        let box = LookupProcessBox()
        return await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    lookupQueue.async {
                        if box.isCancelled(using: state) {
                            continuation.resume(returning: nil)
                            return
                        }
                        let process = Process()
                        let (executable, arguments) = lookup(command, in: shell)
                        process.executableURL = executable
                        process.arguments = arguments
                        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                        process.environment = ProcessInfo.processInfo.environment.merging(["SZCAST": "1"]) {
                            _, new in new
                        }
                        process.standardInput = FileHandle.nullDevice
                        process.standardError = FileHandle.nullDevice
                        let stdout = Pipe()
                        process.standardOutput = stdout
                        guard let exit = try? process.runObservingExit() else {
                            continuation.resume(returning: nil)
                            return
                        }
                        if box.attach(process, using: state), process.isRunning {
                            process.terminate()
                        }
                        let done = LookupDoneBox()
                        lookupQueue.asyncAfter(deadline: .now() + 5) {
                            guard !done.isFinished(using: state), process.isRunning else { return }
                            process.terminate()
                            let pid = process.processIdentifier
                            lookupQueue.asyncAfter(deadline: .now() + 1) {
                                guard !done.isFinished(using: state), process.isRunning else { return }
                                _ = kill(pid, SIGKILL)
                            }
                        }
                        let data = stdout.fileHandleForReading.readDataToEndOfFile()
                        exit.wait()
                        done.finish(using: state)
                        guard process.terminationStatus == 0 else {
                            continuation.resume(returning: nil)
                            return
                        }
                        // Startup and logout files can print on either side of the lookup's answer.
                        let path =
                            (String(bytes: data, encoding: .utf8) ?? "")
                            .split(whereSeparator: \.isNewline)
                            .last { $0.hasPrefix(answerMarker) }?
                            .dropFirst(answerMarker.count)
                            .trimmingCharacters(in: .whitespaces) ?? ""
                        continuation.resume(returning: path.hasPrefix("/") ? path : nil)
                    }
                }
            },
            onCancel: {
                if let proc = box.cancel(using: state), proc.isRunning { proc.terminate() }
            }
        )
    }

    private final class LookupProcessBox: @unchecked Sendable {
        private var process: Process?
        private var cancelled = false

        func isCancelled(using lock: NSLock) -> Bool {
            lock.withLock { cancelled }
        }

        func attach(_ process: Process, using lock: NSLock) -> Bool {
            lock.withLock {
                self.process = process
                return cancelled
            }
        }

        func cancel(using lock: NSLock) -> Process? {
            lock.withLock {
                cancelled = true
                return process
            }
        }
    }

    private final class LookupDoneBox: @unchecked Sendable {
        private var finished = false

        func isFinished(using lock: NSLock) -> Bool {
            lock.withLock { finished }
        }

        func finish(using lock: NSLock) {
            lock.withLock { finished = true }
        }
    }

    nonisolated private static let answerMarker = "szcast-locator:"

    /// fish binds `-c` arguments to `$argv`, not `$1`; any other shell falls back to zsh.
    nonisolated private static func lookup(_ command: String, in shell: URL) -> (URL, [String]) {
        switch shell.lastPathComponent {
        case "fish":
            let script = #"printf '\#(answerMarker)%s\n' (command -v -- $argv[1])"#
            return (shell, ["-ilc", script, command])
        case "zsh", "bash", "sh", "ksh", "dash":
            let script = #"printf '\#(answerMarker)%s\n' "$(command -v -- "$1")""#
            return (shell, ["-ilc", script, "szcast-locator", command])
        default:
            return lookup(command, in: URL(fileURLWithPath: "/bin/zsh"))
        }
    }

    nonisolated private static func loginShell() -> URL {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else {
            return URL(fileURLWithPath: "/bin/zsh")
        }
        return URL(fileURLWithPath: String(cString: shell))
    }
}
