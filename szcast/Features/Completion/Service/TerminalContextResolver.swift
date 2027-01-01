import AppKit
import Darwin
import Foundation
import os

/// Snapshot describing a frontmost app without requiring live `NSRunningApplication` instances in tests.
struct TerminalAppDescriptor: Equatable, Sendable {
    let bundleID: String?
    let localizedName: String?
    let processIdentifier: pid_t

    init(bundleID: String?, localizedName: String?, processIdentifier: pid_t) {
        self.bundleID = bundleID
        self.localizedName = localizedName
        self.processIdentifier = processIdentifier
    }

    init(app: NSRunningApplication) {
        self.bundleID = app.bundleIdentifier
        self.localizedName = app.localizedName
        self.processIdentifier = app.processIdentifier
    }
}

/// Result returned when resolving the frontmost terminal's current working directory.
struct TerminalCWDResult: Equatable, Sendable {
    let cwd: URL?
    let source: String

    static let none = TerminalCWDResult(cwd: nil, source: "none")
}

/// Protocol enabling deterministic unit tests and non-blocking injection into `CompletionCoordinator`.
protocol TerminalContextResolving: Sendable {
    func resolve(app: TerminalAppDescriptor?) async -> TerminalCWDResult
}

extension TerminalContextResolving {
    func resolve(app: NSRunningApplication?) async -> TerminalCWDResult {
        let descriptor = app.map(TerminalAppDescriptor.init(app:))
        return await resolve(app: descriptor)
    }
}

/// Bounded, non-shell-interpolating subprocess runner shared by completion services.
enum CompletionSubprocess {
    struct Output: Equatable, Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool

        var succeeded: Bool { !timedOut && exitCode == 0 }
        var stdoutString: String { String(data: stdout, encoding: .utf8) ?? "" }
    }

    static func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        timeout: TimeInterval = 0.7,
        maxOutputBytes: Int = 524_288
    ) async -> Output? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectoryURL
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let session = BoundedProcessSession(
            process: process,
            outPipe: outPipe,
            errPipe: errPipe,
            maxOutputBytes: maxOutputBytes)

        return await withTaskCancellationHandler {
            await session.run(timeout: timeout)
        } onCancel: {
            session.cancel()
        }
    }

    static func findExecutable(named name: String, extraPaths: [String] = []) -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/\(name)")
            }
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ])
        candidates.append(contentsOf: extraPaths)

        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted {
            if fm.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}

private final class BoundedProcessSession: @unchecked Sendable {
    private struct State: Sendable {
        var started = false
        var finished = false
        var timedOut = false
        var cancelled = false
        var outEOF = false
        var errEOF = false
        var terminated = false
        var status: Int32 = -1
        var stdout = Data()
        var stderr = Data()
        var continuation: CheckedContinuation<CompletionSubprocess.Output?, Never>?
        var timeoutTask: Task<Void, Never>?
        var killTask: Task<Void, Never>?
    }

    private let process: Process
    private let outPipe: Pipe
    private let errPipe: Pipe
    private let maxOutputBytes: Int
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(process: Process, outPipe: Pipe, errPipe: Pipe, maxOutputBytes: Int) {
        self.process = process
        self.outPipe = outPipe
        self.errPipe = errPipe
        self.maxOutputBytes = max(1, maxOutputBytes)
    }

    func run(timeout: TimeInterval) async -> CompletionSubprocess.Output? {
        await withCheckedContinuation { continuation in
            let maxBytes = maxOutputBytes
            outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    self?.markEOF(isStdout: true)
                } else {
                    self?.append(chunk, isStdout: true, limit: maxBytes)
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    self?.markEOF(isStdout: false)
                } else {
                    self?.append(chunk, isStdout: false, limit: maxBytes)
                }
            }
            process.terminationHandler = { [weak self] proc in
                self?.markTerminated(status: proc.terminationStatus)
            }

            let cancelledEarly = lock.withLock { state -> Bool in
                if state.cancelled || Task.isCancelled {
                    state.cancelled = true
                    state.finished = true
                    return true
                }
                state.continuation = continuation
                return false
            }
            if cancelledEarly {
                clearHandlers()
                continuation.resume(returning: nil)
                return
            }

            do {
                try process.run()
            } catch {
                clearHandlers()
                let cont = lock.withLock { state -> CheckedContinuation<CompletionSubprocess.Output?, Never>? in
                    state.finished = true
                    let saved = state.continuation
                    state.continuation = nil
                    return saved
                }
                cont?.resume(returning: nil)
                return
            }

            let shouldTerminateNow = lock.withLock { state -> Bool in
                state.started = true
                return (state.cancelled || Task.isCancelled) && !state.terminated
            }
            if shouldTerminateNow {
                terminateAndEscalate()
                return
            }

            let boundedTimeout = max(0.05, timeout)
            let timeoutTask = Task.detached(priority: .utility) { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(boundedTimeout))
                } catch {
                    return
                }
                self?.markTimedOut()
            }
            lock.withLock { state in
                guard !state.finished else {
                    timeoutTask.cancel()
                    return
                }
                state.timeoutTask = timeoutTask
            }
        }
    }

    func cancel() {
        let shouldTerminate = lock.withLock { state -> Bool in
            guard !state.finished else { return false }
            state.cancelled = true
            return state.started && !state.terminated
        }
        if shouldTerminate {
            terminateAndEscalate()
        }
    }

    private func append(_ chunk: Data, isStdout: Bool, limit: Int) {
        lock.withLock { state in
            if isStdout {
                let remaining = limit - state.stdout.count
                if remaining > 0 {
                    state.stdout.append(chunk.prefix(remaining))
                }
            } else {
                let remaining = limit - state.stderr.count
                if remaining > 0 {
                    state.stderr.append(chunk.prefix(remaining))
                }
            }
        }
    }

    private func markEOF(isStdout: Bool) {
        let ready = lock.withLock { state -> (
            CheckedContinuation<CompletionSubprocess.Output?, Never>?,
            CompletionSubprocess.Output?
        ) in
            if isStdout { state.outEOF = true } else { state.errEOF = true }
            return completeIfReadyLocked(&state)
        }
        if let cont = ready.0 {
            clearHandlers()
            cont.resume(returning: ready.1)
        }
    }

    private func markTerminated(status: Int32) {
        let ready = lock.withLock { state -> (
            CheckedContinuation<CompletionSubprocess.Output?, Never>?,
            CompletionSubprocess.Output?
        ) in
            state.terminated = true
            state.status = status
            state.timeoutTask?.cancel()
            state.timeoutTask = nil
            state.killTask?.cancel()
            state.killTask = nil
            return completeIfReadyLocked(&state)
        }
        if let cont = ready.0 {
            clearHandlers()
            cont.resume(returning: ready.1)
        }
        // Force EOF release if a grandchild keeps the pipe open past process exit.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.forceFinishAfterExit()
        }
    }

    private func forceFinishAfterExit() {
        let ready = lock.withLock { state -> (
            CheckedContinuation<CompletionSubprocess.Output?, Never>?,
            CompletionSubprocess.Output?
        ) in
            guard state.terminated, !state.finished else { return (nil, nil) }
            state.outEOF = true
            state.errEOF = true
            return completeIfReadyLocked(&state)
        }
        if let cont = ready.0 {
            clearHandlers()
            cont.resume(returning: ready.1)
        }
    }

    private func markTimedOut() {
        let shouldTerminate = lock.withLock { state -> Bool in
            guard !state.finished, !state.terminated else { return false }
            state.timedOut = true
            return true
        }
        if shouldTerminate {
            terminateAndEscalate()
        }
    }

    private func terminateAndEscalate() {
        if process.isRunning {
            process.terminate()
        }
        let killTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
            guard let self else { return }
            let pid = self.process.processIdentifier
            if pid > 0 && self.process.isRunning {
                Darwin.kill(pid, SIGKILL)
            }
            self.forceFinishAfterExit()
        }
        lock.withLock { state in
            state.killTask?.cancel()
            state.killTask = killTask
        }
    }

    private func completeIfReadyLocked(
        _ state: inout State
    ) -> (CheckedContinuation<CompletionSubprocess.Output?, Never>?, CompletionSubprocess.Output?) {
        guard !state.finished, state.terminated, state.outEOF, state.errEOF else {
            return (nil, nil)
        }
        state.finished = true
        state.timeoutTask?.cancel()
        state.timeoutTask = nil
        state.killTask?.cancel()
        state.killTask = nil
        let cont = state.continuation
        state.continuation = nil
        if state.cancelled {
            return (cont, nil)
        }
        let output = CompletionSubprocess.Output(
            exitCode: state.status,
            stdout: state.stdout,
            stderr: state.stderr,
            timedOut: state.timedOut)
        return (cont, output)
    }

    private func clearHandlers() {
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
    }
}

/// Resolves the frontmost terminal app's working directory off-main with strict timeouts.
struct TerminalContextResolver: TerminalContextResolving, Sendable {
    private enum TerminalKind: String, Sendable {
        case rex
        case iterm2
        case wezterm
        case terminalApp
        case ghostty
        case kitty
        case alacritty
        case warp
        case hyper
    }

    private static let shellNames: Set<String> = [
        "zsh", "bash", "fish", "nu", "pwsh", "sh", "tcsh", "csh", "dash", "ksh", "elvish", "xonsh"
    ]

    let probeTimeout: TimeInterval

    init(probeTimeout: TimeInterval = 0.65) {
        self.probeTimeout = min(max(probeTimeout, 0.1), 0.8)
    }

    func resolve(app: TerminalAppDescriptor?) async -> TerminalCWDResult {
        guard let app, let kind = Self.classifyTerminal(app) else {
            return .none
        }

        let timeout = probeTimeout
        return await Task.detached(priority: .userInitiated) {
            await Self.resolveDetached(app: app, kind: kind, timeout: timeout)
        }.value
    }

    private static func resolveDetached(
        app: TerminalAppDescriptor,
        kind: TerminalKind,
        timeout: TimeInterval
    ) async -> TerminalCWDResult {
        guard !Task.isCancelled else { return .none }

        switch kind {
        case .rex:
            if let cwd = await resolveRexCWD(timeout: timeout) {
                return TerminalCWDResult(cwd: cwd, source: "rex")
            }
        case .iterm2:
            if let cwd = await resolveITerm2CWD(timeout: timeout) {
                return TerminalCWDResult(cwd: cwd, source: "iterm2")
            }
        case .wezterm:
            if let cwd = await resolveWezTermCWD(timeout: timeout) {
                return TerminalCWDResult(cwd: cwd, source: "wezterm")
            }
        case .terminalApp, .ghostty, .kitty, .alacritty, .warp, .hyper:
            break
        }

        guard !Task.isCancelled else { return .none }

        // If a tmux client lives under this terminal, prefer the active tmux pane path.
        if app.processIdentifier > 0,
            hasDescendantProcess(named: "tmux", under: app.processIdentifier),
            let tmuxCWD = await resolveTmuxCWD(timeout: min(timeout, 0.6))
        {
            return TerminalCWDResult(cwd: tmuxCWD, source: "tmux")
        }

        if app.processIdentifier > 0,
            let procCWD = resolveChildShellCWD(rootPID: app.processIdentifier)
        {
            return TerminalCWDResult(cwd: procCWD, source: "proc:\(kind.rawValue)")
        }

        return .none
    }

    private static func classifyTerminal(_ app: TerminalAppDescriptor) -> TerminalKind? {
        let bundle = app.bundleID?.lowercased() ?? ""
        let name = app.localizedName?.lowercased() ?? ""

        if bundle.contains("superlogical.rex") || name == "rex" {
            return .rex
        }
        if bundle == "com.googlecode.iterm2" || name == "iterm2" || name == "iterm" {
            return .iterm2
        }
        if bundle.contains("wezterm") || name == "wezterm" {
            return .wezterm
        }
        if bundle == "com.apple.terminal" || name == "terminal" {
            return .terminalApp
        }
        if bundle.contains("ghostty") || name == "ghostty" {
            return .ghostty
        }
        if bundle.contains("kitty") || name == "kitty" {
            return .kitty
        }
        if bundle.contains("alacritty") || name == "alacritty" {
            return .alacritty
        }
        if bundle.contains("dev.warp.warp") || name == "warp" {
            return .warp
        }
        if bundle == "co.zeit.hyper" || name == "hyper" {
            return .hyper
        }
        return nil
    }

    // MARK: - CLI & AppleScript Probes

    private static func resolveRexCWD(timeout: TimeInterval) async -> URL? {
        let homeRex = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/"
                    + "Rex Server.app/Contents/MacOS/rex")
            .path
        guard let rexURL = CompletionSubprocess.findExecutable(named: "rex", extraPaths: [homeRex]) else {
            return nil
        }
        let msTimeout = "\(Int(max(100, min(timeout, 0.8) * 1000)))ms"

        if let output = await CompletionSubprocess.run(
            executableURL: rexURL,
            arguments: ["block", "call", "process", "--autostart=false", "--timeout", msTimeout],
            timeout: timeout),
            output.succeeded,
            let cwd = parseRexProcessCWD(from: output.stdout)
        {
            return cwd
        }

        if let output = await CompletionSubprocess.run(
            executableURL: rexURL,
            arguments: ["block", "call", "pwd", "--autostart=false", "--timeout", msTimeout],
            timeout: timeout),
            output.succeeded,
            let cwd = parseRexPwdCWD(from: output.stdout)
        {
            return cwd
        }
        return nil
    }

    static func parseRexProcessCWD(from data: Data) -> URL? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let fg = obj["foreground"] as? [String: Any],
            let cwd = validatedDirectoryURL(from: fg["cwd"] as? String)
        {
            return cwd
        }
        if let ancestors = obj["ancestors"] as? [[String: Any]] {
            for ancestor in ancestors {
                if let cwd = validatedDirectoryURL(from: ancestor["cwd"] as? String) {
                    return cwd
                }
            }
        }
        if let child = obj["child"] as? [String: Any],
            let cwd = validatedDirectoryURL(from: child["cwd"] as? String)
        {
            return cwd
        }
        return nil
    }

    static func parseRexPwdCWD(from data: Data) -> URL? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return validatedDirectoryURL(from: obj["pwd"] as? String)
    }

    private static func resolveITerm2CWD(timeout: TimeInterval) async -> URL? {
        let osascript = URL(fileURLWithPath: "/usr/bin/osascript")
        guard FileManager.default.isExecutableFile(atPath: osascript.path) else { return nil }
        let script = """
        tell application "iTerm2"
            if (count of windows) > 0 then
                return variable named "path" of current session of current window
            end if
        end tell
        """
        guard let output = await CompletionSubprocess.run(
            executableURL: osascript,
            arguments: ["-e", script],
            timeout: timeout),
            output.succeeded
        else { return nil }
        return validatedDirectoryURL(from: output.stdoutString)
    }

    private static func resolveWezTermCWD(timeout: TimeInterval) async -> URL? {
        guard let weztermURL = CompletionSubprocess.findExecutable(named: "wezterm") else {
            return nil
        }
        guard let output = await CompletionSubprocess.run(
            executableURL: weztermURL,
            arguments: ["cli", "list", "--format", "json"],
            timeout: timeout),
            output.succeeded
        else { return nil }
        return parseWezTermCWD(from: output.stdout)
    }

    static func parseWezTermCWD(from data: Data) -> URL? {
        guard let panes = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        let ordered = panes.sorted { lhs, rhs in
            let lActive = (lhs["is_active"] as? Bool) ?? false
            let rActive = (rhs["is_active"] as? Bool) ?? false
            return lActive && !rActive
        }
        for pane in ordered {
            if let cwd = validatedDirectoryURL(from: pane["cwd"] as? String) {
                return cwd
            }
        }
        return nil
    }

    private static func resolveTmuxCWD(timeout: TimeInterval) async -> URL? {
        guard let tmuxURL = CompletionSubprocess.findExecutable(named: "tmux") else {
            return nil
        }
        guard let output = await CompletionSubprocess.run(
            executableURL: tmuxURL,
            arguments: ["display-message", "-p", "#{pane_current_path}"],
            timeout: timeout),
            output.succeeded
        else { return nil }
        return validatedDirectoryURL(from: output.stdoutString)
    }

    // MARK: - Darwin Process Inspection (Zero Shell Interpolation)

    private static func hasDescendantProcess(named targetName: String, under rootPID: pid_t) -> Bool {
        let lowerTarget = targetName.lowercased()
        let descendants = collectDescendants(of: rootPID, maxDepth: 6, maxVisited: 64)
        return descendants.contains { processName(for: $0.pid)?.lowercased() == lowerTarget }
    }

    private static func resolveChildShellCWD(rootPID: pid_t) -> URL? {
        let descendants = collectDescendants(of: rootPID, maxDepth: 6, maxVisited: 64)
        guard !descendants.isEmpty else { return nil }

        // Prefer deepest known shell process; otherwise deepest non-root working directory.
        let shellCandidates = descendants
            .filter { entry in
                guard let name = processName(for: entry.pid)?.lowercased() else { return false }
                return shellNames.contains(name)
            }
            .sorted { $0.depth > $1.depth }

        for candidate in shellCandidates {
            if let cwd = processWorkingDirectory(for: candidate.pid), cwd.path != "/" {
                return cwd
            }
        }

        for candidate in descendants.sorted(by: { $0.depth > $1.depth }) {
            if let cwd = processWorkingDirectory(for: candidate.pid), cwd.path != "/" {
                return cwd
            }
        }
        return nil
    }

    private static func collectDescendants(
        of rootPID: pid_t,
        maxDepth: Int,
        maxVisited: Int
    ) -> [(pid: pid_t, depth: Int)] {
        var queue: [(pid: pid_t, depth: Int)] = [(rootPID, 0)]
        var visited: Set<pid_t> = [rootPID]
        var result: [(pid: pid_t, depth: Int)] = []

        var index = 0
        while index < queue.count && result.count < maxVisited {
            let current = queue[index]
            index += 1
            guard current.depth < maxDepth else { continue }
            for child in childPIDs(of: current.pid) where visited.insert(child).inserted {
                let entry = (pid: child, depth: current.depth + 1)
                result.append(entry)
                queue.append(entry)
                if result.count >= maxVisited { break }
            }
        }
        return result
    }

    private static func childPIDs(of pid: pid_t) -> [pid_t] {
        let capacity = 64
        var buffer = [pid_t](repeating: 0, count: capacity)
        let byteCount = Int32(capacity * MemoryLayout<pid_t>.stride)
        let returned = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return proc_listchildpids(pid, base, byteCount)
        }
        guard returned > 0 else { return [] }
        let count = min(Int(returned), capacity)
        return buffer.prefix(count).filter { $0 > 0 }
    }

    private static func processName(for pid: pid_t) -> String? {
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        let length = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        guard length > 0 else { return nil }
        let bytes = nameBuffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func processWorkingDirectory(for pid: pid_t) -> URL? {
        var info = proc_vnodepathinfo()
        let expectedSize = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let actualSize = withUnsafeMutablePointer(to: &info) { ptr in
            proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, ptr, expectedSize)
        }
        guard actualSize == expectedSize else { return nil }

        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw -> String in
            let bytes = raw.prefix(while: { $0 != 0 })
            return String(bytes: bytes, encoding: .utf8) ?? ""
        }
        return validatedDirectoryURL(from: path)
    }

    private static func validatedDirectoryURL(from raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        let resolvedPath: String
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed) {
                resolvedPath = url.path
            } else if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                let url = URL(string: encoded)
            {
                resolvedPath = url.path
            } else {
                return nil
            }
        } else if trimmed.hasPrefix("/") {
            resolvedPath = trimmed
        } else {
            return nil
        }

        guard !resolvedPath.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return nil }
        return URL(fileURLWithPath: resolvedPath, isDirectory: true).standardizedFileURL
    }

    /// Extracts an existing directory URL from an AX `documentURL` string (supports editors & Finder).
    static func directoryURL(fromDocumentURL raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let path: String
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed) {
                path = url.path
            } else if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                let url = URL(string: encoded)
            {
                path = url.path
            } else {
                return nil
            }
        } else if trimmed.hasPrefix("/") {
            path = trimmed
        } else {
            return nil
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return nil
        }
        let url = URL(fileURLWithPath: path, isDirectory: isDirectory.boolValue).standardizedFileURL
        return isDirectory.boolValue ? url : url.deletingLastPathComponent()
    }
}
