import Darwin
import Foundation
import os

/// Raw outcome from invoking an external SSH or Rex process.
struct RemoteProcessOutput: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case exited(Int32)
        case timedOut
        case cancelled
        case launchFailed(String)
    }

    let status: Status
    let stdout: Data
    let stderr: Data

    var succeeded: Bool {
        if case .exited(0) = status { return true }
        return false
    }
}

/// Injectable subprocess seam enabling offline unit testing of remote SSH and Rex flows.
protocol RemoteProcessRunning: Sendable {
    func run(
        executablePath: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) async -> RemoteProcessOutput
}

/// Parsed metadata describing the focused Rex terminal pane.
struct RexRemotePaneContext: Equatable, Sendable {
    let serverName: String?
    let serverAddress: String?
    let cwd: String?
    let foregroundArgs: [String]?
}

/// Result returned from querying the remote macOS completion helper.
struct CompletionRemoteFetchResult: Equatable, Sendable {
    let host: String
    let cwd: String?
    let projectRoot: String?
    let items: [CompletionItem]
    let repoFiles: [String]
    let projectConfig: CompletionRemoteProjectConfig?
    let statusBanner: String?
    let errorItem: CompletionItem?
    let responseStatus: CompletionRemoteResponseStatus
    let fromCache: Bool
    let failed: Bool
}

/// Coordinates passwordless SSH helper calls, short-TTL caching, locality isolation, and Rex pane lookup.
actor CompletionRemoteSession {
    private struct CacheKey: Hashable, Sendable {
        let hostKey: String
        let cwd: String
        let mode: CompletionRemoteRequest.Mode
        let query: String
        let allowedSources: [String]
        let maxBranchAgeDays: Int?
        let fileInsertionMode: String?
        let caseSensitive: Bool
        let customProviderID: String?
    }

    private struct CacheEntry: Sendable {
        let result: CompletionRemoteFetchResult
        let expiresAt: Date
    }

    private let runner: any RemoteProcessRunning
    private let sshExecutablePath: String
    private let rexExecutablePath: String?
    private let cacheTTL: TimeInterval
    private let requestTimeout: TimeInterval
    private let connectTimeoutSeconds: Int
    private let rexTimeout: TimeInterval
    private let maxCacheEntries: Int
    private let maxOutputBytes: Int
    private let now: @Sendable () -> Date

    private var cache: [CacheKey: CacheEntry] = [:]

    init(
        runner: any RemoteProcessRunning = SystemRemoteProcessRunner(),
        sshExecutablePath: String? = nil,
        rexExecutablePath: String? = nil,
        cacheTTL: TimeInterval = 15,
        requestTimeout: TimeInterval = CompletionRemoteProtocol.defaultRequestTimeoutSeconds,
        connectTimeoutSeconds: Int = CompletionRemoteProtocol.defaultConnectTimeoutSeconds,
        rexTimeout: TimeInterval = 0.7,
        maxCacheEntries: Int = 32,
        maxOutputBytes: Int = CompletionRemoteProtocol.maxResponseBytes,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.runner = runner
        self.sshExecutablePath = sshExecutablePath
            ?? Self.findExecutable(named: "ssh")
            ?? "/usr/bin/ssh"
        self.rexExecutablePath = rexExecutablePath
        self.cacheTTL = max(0, cacheTTL)
        self.requestTimeout = max(0.05, requestTimeout)
        self.connectTimeoutSeconds = min(max(connectTimeoutSeconds, 1), 15)
        self.rexTimeout = min(max(rexTimeout, 0.1), 1.5)
        self.maxCacheEntries = max(1, maxCacheEntries)
        self.maxOutputBytes = max(64, maxOutputBytes)
        self.now = now
    }

    /// Invalidates cached responses for one host key, or clears the entire remote cache when `hostKey` is nil.
    func invalidate(hostKey: String? = nil) {
        if let hostKey {
            cache = cache.filter { $0.key.hostKey != hostKey }
        } else {
            cache.removeAll()
        }
    }

    /// Fetches project or path completions from the remote Mac helper without ever falling back to laptop files.
    func fetch(
        spec: SSHRemoteSessionSpec,
        request: CompletionRemoteRequest,
        forceRescan: Bool = false
    ) async -> CompletionRemoteFetchResult {
        if forceRescan {
            invalidate(hostKey: spec.normalizedHostKey)
        }

        let key = CacheKey(
            hostKey: spec.normalizedHostKey,
            cwd: request.cwd ?? "",
            mode: request.mode,
            query: request.query,
            allowedSources: (request.allowedSources ?? []).sorted(),
            maxBranchAgeDays: request.maxBranchAgeDays,
            fileInsertionMode: request.fileInsertionMode,
            caseSensitive: request.caseSensitive,
            customProviderID: request.customProviderID)

        let canUseCache = request.mode != .liveProvider && cacheTTL > 0
        if canUseCache, !forceRescan, let cached = cache[key], now() < cached.expiresAt {
            let r = cached.result
            return CompletionRemoteFetchResult(
                host: r.host,
                cwd: r.cwd,
                projectRoot: r.projectRoot,
                items: r.items,
                repoFiles: r.repoFiles,
                projectConfig: r.projectConfig,
                statusBanner: r.statusBanner,
                errorItem: r.errorItem,
                responseStatus: r.responseStatus,
                fromCache: true,
                failed: r.failed)
        }

        let payload: Data
        do {
            payload = try CompletionRemoteProtocol.encodeRequest(request)
        } catch {
            return makeFailureResult(
                host: spec.host,
                cwd: request.cwd,
                status: .invalidProtocol,
                detail: "Unable to encode remote completion request.")
        }

        let sshArgs = CompletionRemoteProtocol.buildSSHArguments(
            spec: spec,
            connectTimeoutSeconds: connectTimeoutSeconds)
        let output = await runner.run(
            executablePath: sshExecutablePath,
            arguments: sshArgs,
            stdinData: payload,
            timeout: requestTimeout,
            maxOutputBytes: maxOutputBytes + 1)

        if Task.isCancelled || output.status == .cancelled {
            return makeFailureResult(
                host: spec.host,
                cwd: request.cwd,
                status: .timeout,
                detail: "Remote request cancelled.")
        }

        let result = interpretProcessOutput(
            output,
            spec: spec,
            request: request)

        if canUseCache, !result.failed {
            storeCacheEntry(result, for: key, at: now())
        }
        return result
    }

    /// Reads the focused Rex pane context and resolves a matching direct SSH session if remote.
    func resolveRexPaneContext(
        rexMappings: [RexHostMapping]
    ) async -> (pane: RexRemotePaneContext?, sshSpec: SSHRemoteSessionSpec?) {
        let homeRex = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/"
                    + "Rex Server.app/Contents/MacOS/rex")
            .path
        guard let rexPath = rexExecutablePath
            ?? Self.findExecutable(named: "rex", extraPaths: [homeRex])
        else {
            return (nil, nil)
        }

        let msTimeout = "\(Int(max(100, min(rexTimeout, 1.5) * 1000)))ms"
        let output = await runner.run(
            executablePath: rexPath,
            arguments: ["block", "call", "process", "--autostart=false", "--timeout", msTimeout],
            stdinData: nil,
            timeout: rexTimeout,
            maxOutputBytes: 131_072)

        guard output.succeeded, let pane = Self.parseRexPaneContext(from: output.stdout) else {
            return (nil, nil)
        }

        if let mappedSSH = Self.matchRexHost(for: pane, in: rexMappings) {
            return (pane, mappedSSH)
        }
        if let fgArgs = pane.foregroundArgs,
            case .accepted(let spec) = CompletionRemoteProtocol.classifySSHSession(args: fgArgs)
        {
            return (pane, spec)
        }
        return (pane, nil)
    }

    /// Parses Rex `block call process` JSON output for server identity, CWD, and foreground argv.
    static func parseRexPaneContext(from data: Data) -> RexRemotePaneContext? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let serverObj = obj["server"] as? [String: Any]
        let remoteObj = obj["remote"] as? [String: Any]

        let serverName = firstNonEmptyString([
            obj["server_name"] as? String,
            serverObj?["name"] as? String,
            remoteObj?["name"] as? String,
            obj["server"] as? String
        ])
        let serverAddress = firstNonEmptyString([
            obj["server_address"] as? String,
            obj["address"] as? String,
            serverObj?["address"] as? String,
            serverObj?["url"] as? String,
            serverObj?["host"] as? String,
            remoteObj?["address"] as? String,
            remoteObj?["host"] as? String
        ])

        var cwd: String?
        var fgArgs: [String]?
        if let fg = obj["foreground"] as? [String: Any] {
            cwd = firstNonEmptyString([fg["cwd"] as? String])
            if let argv = fg["argv"] as? [String], !argv.isEmpty {
                fgArgs = argv
            } else if let args = fg["args"] as? [String], !args.isEmpty {
                fgArgs = args
            } else if let command = firstNonEmptyString([fg["command"] as? String]) {
                fgArgs = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            }
        }
        if cwd == nil, let ancestors = obj["ancestors"] as? [[String: Any]] {
            for ancestor in ancestors {
                if let candidate = firstNonEmptyString([ancestor["cwd"] as? String]) {
                    cwd = candidate
                    break
                }
            }
        }
        if cwd == nil, let child = obj["child"] as? [String: Any] {
            cwd = firstNonEmptyString([child["cwd"] as? String])
        }
        if cwd == nil {
            cwd = firstNonEmptyString([obj["pwd"] as? String])
        }

        return RexRemotePaneContext(
            serverName: serverName,
            serverAddress: serverAddress,
            cwd: cwd,
            foregroundArgs: fgArgs)
    }

    /// Merges local user items with remote results while stripping every laptop project/path/provider entry.
    static func mergeLocality(
        localItems: [CompletionItem],
        remoteResult: CompletionRemoteFetchResult
    ) -> [CompletionItem] {
        var merged = localItems.filter { isLocalUserItem($0) }
        var seenIDs = Set(merged.map(\.id))

        if remoteResult.failed {
            if let errorItem = remoteResult.errorItem, seenIDs.insert(errorItem.id).inserted {
                merged.append(errorItem)
            }
            return merged
        }

        for item in remoteResult.items where seenIDs.insert(item.id).inserted {
            merged.append(item)
        }
        return merged
    }

    /// Returns true only for items owned by the local Mac in a remote SSH session.
    static func isLocalUserItem(_ item: CompletionItem) -> Bool {
        if item.kind == .cheatSheet || item.kind == .scopePicker {
            return true
        }
        switch item.source {
        case .manual, .url, .app, .recent:
            return true
        case .files, .path, .skills, .git, .branch, .tag, .remote, .npm, .make, .docs, .scripts, .custom:
            return false
        }
    }

    /// Converts validated remote protocol items into `CompletionItem` values, filtering sensitive/unsafe entries.
    static func convertRemoteItems(
        _ remoteItems: [CompletionRemoteItem],
        allowedSourceIDs: Set<CompletionSourceID>?
    ) -> [CompletionItem] {
        var converted: [CompletionItem] = []
        converted.reserveCapacity(remoteItems.count)

        for entry in remoteItems {
            let cleanID = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanLabel = entry.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty, !cleanLabel.isEmpty else { continue }

            guard let source = decodeSourceID(entry.source) else { continue }
            if let allowedSourceIDs {
                let gitAggregateAllowed = allowedSourceIDs.contains(.git)
                    && (source == .branch || source == .tag || source == .remote)
                guard allowedSourceIDs.contains(source) || gitAggregateAllowed else { continue }
            }

            let kind: CompletionKind
            switch entry.kind.lowercased() {
            case "text": kind = .text
            case "url": kind = .url
            case "path": kind = .path
            case "permission": kind = .permission
            default: continue
            }

            if let rawURL = entry.url, !rawURL.isEmpty,
                !CompletionRemoteProtocol.isAllowedRemoteURLScheme(rawURL)
            {
                continue
            }
            if let path = entry.filePath, CompletionPathMatcher.isSensitivePath(path) {
                continue
            }
            if CompletionPathMatcher.isSensitivePath(cleanLabel) {
                continue
            }

            converted.append(
                CompletionItem(
                    id: cleanID,
                    source: source,
                    kind: kind,
                    key: entry.key.isEmpty ? cleanLabel : entry.key,
                    label: cleanLabel,
                    expansion: entry.expansion,
                    url: entry.url,
                    description: entry.description,
                    detail: entry.detail,
                    badge: entry.badge,
                    cursorOffsetFromEnd: entry.cursorOffsetFromEnd,
                    filePath: entry.filePath,
                    isSensitive: false))
        }
        return converted
    }

    // MARK: - Private Helpers

    private func interpretProcessOutput(
        _ output: RemoteProcessOutput,
        spec: SSHRemoteSessionSpec,
        request: CompletionRemoteRequest
    ) -> CompletionRemoteFetchResult {
        switch output.status {
        case .timedOut:
            return makeFailureResult(
                host: spec.host,
                cwd: request.cwd,
                status: .timeout,
                detail: "Timed out connecting to \(spec.host).")
        case .cancelled:
            return makeFailureResult(
                host: spec.host,
                cwd: request.cwd,
                status: .timeout,
                detail: "Remote request cancelled.")
        case .launchFailed:
            return makeFailureResult(
                host: spec.host,
                cwd: request.cwd,
                status: .unreachable,
                detail: "Unable to launch ssh.")
        case .exited(let code):
            if code != 0 {
                let status = classifyNonZeroSSHExit(code: code, stderr: output.stderr)
                return makeFailureResult(
                    host: spec.host,
                    cwd: request.cwd,
                    status: status,
                    detail: descriptionForFailureStatus(status, host: spec.host))
            }
        }

        switch CompletionRemoteProtocol.decodeResponse(output.stdout, maxBytes: maxOutputBytes) {
        case .failure(let error):
            let status: CompletionRemoteResponseStatus
            if case .versionMismatch = error {
                status = .helperOutdated
            } else {
                status = .invalidProtocol
            }
            return makeFailureResult(
                host: spec.host,
                cwd: request.cwd,
                status: status,
                detail: error.localizedDescription)
        case .success(let response):
            guard response.status == .ok else {
                return makeFailureResult(
                    host: spec.host,
                    cwd: response.cwd ?? request.cwd,
                    status: response.status,
                    detail: descriptionForFailureStatus(response.status, host: spec.host))
            }

            let allowedSet = request.allowedSources.map { Set($0.compactMap(Self.decodeSourceID)) }
            let items = Self.convertRemoteItems(response.items, allowedSourceIDs: allowedSet)
            let safeRepoFiles = response.repoFiles.filter { !CompletionPathMatcher.isSensitivePath($0) }
            let banner = response.warnings.first

            return CompletionRemoteFetchResult(
                host: spec.host,
                cwd: response.cwd ?? request.cwd,
                projectRoot: response.projectRoot,
                items: items,
                repoFiles: safeRepoFiles,
                projectConfig: response.projectConfig,
                statusBanner: banner,
                errorItem: nil,
                responseStatus: .ok,
                fromCache: false,
                failed: false)
        }
    }

    private func makeFailureResult(
        host: String,
        cwd: String?,
        status: CompletionRemoteResponseStatus,
        detail: String
    ) -> CompletionRemoteFetchResult {
        let banner = CompletionRemoteProtocol.unavailableMessage(for: host)
        let errorItem = CompletionItem(
            id: "remote:error:\(host.lowercased())",
            source: .files,
            kind: .permission,
            key: host,
            label: banner,
            description: detail,
            detail: "\(banner)\n\(detail)",
            badge: "SSH",
            isSensitive: false)
        return CompletionRemoteFetchResult(
            host: host,
            cwd: cwd,
            projectRoot: nil,
            items: [],
            repoFiles: [],
            projectConfig: nil,
            statusBanner: banner,
            errorItem: errorItem,
            responseStatus: status,
            fromCache: false,
            failed: true)
    }

    private func classifyNonZeroSSHExit(code: Int32, stderr: Data) -> CompletionRemoteResponseStatus {
        if code == 127 {
            return .helperMissing
        }
        let lowerStderr = (String(data: stderr, encoding: .utf8) ?? "").lowercased()
        if lowerStderr.contains("permission denied")
            || lowerStderr.contains("publickey")
            || lowerStderr.contains("host key verification failed")
            || lowerStderr.contains("authentication failed")
        {
            return .authDenied
        }
        if lowerStderr.contains("timed out") {
            return .timeout
        }
        if code == 255 {
            return .unreachable
        }
        return .error
    }

    private func descriptionForFailureStatus(_ status: CompletionRemoteResponseStatus, host: String) -> String {
        switch status {
        case .authDenied:
            "Passwordless SSH authentication was denied for \(host)."
        case .helperMissing:
            "Remote completion helper is not installed on \(host)."
        case .helperOutdated:
            "Remote completion helper protocol version on \(host) is outdated."
        case .timeout:
            "Remote completion helper on \(host) timed out."
        case .unreachable:
            "Host \(host) could not be reached over SSH."
        case .invalidProtocol:
            "Remote helper on \(host) returned an invalid response."
        case .error, .ok:
            "Remote helper on \(host) returned an error."
        }
    }

    private func storeCacheEntry(_ result: CompletionRemoteFetchResult, for key: CacheKey, at timestamp: Date) {
        let expiresAt = timestamp.addingTimeInterval(cacheTTL)
        if cache[key] == nil, cache.count >= maxCacheEntries {
            cache = cache.filter { timestamp < $0.value.expiresAt }
            if cache.count >= maxCacheEntries,
                let oldest = cache.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key
            {
                cache.removeValue(forKey: oldest)
            }
        }
        cache[key] = CacheEntry(result: result, expiresAt: expiresAt)
    }

    private static func matchRexHost(
        for pane: RexRemotePaneContext,
        in mappings: [RexHostMapping]
    ) -> SSHRemoteSessionSpec? {
        guard !mappings.isEmpty else { return nil }
        for candidate in [pane.serverName, pane.serverAddress].compactMap({ $0 }) {
            if let mapping = RexHostMapping.match(server: candidate, in: mappings) {
                let tokens = mapping.ssh.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if case .accepted(let spec) = CompletionRemoteProtocol.classifySSHSession(args: tokens) {
                    return spec
                }
            }
        }
        return nil
    }

    private static func decodeSourceID(_ raw: String) -> CompletionSourceID? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        if lower.hasPrefix("custom:") {
            let suffix = String(lower.dropFirst("custom:".count))
            return suffix.isEmpty ? nil : .custom(suffix)
        }
        switch lower {
        case "recent": return .recent
        case "files": return .files
        case "app": return .app
        case "manual": return .manual
        case "skills": return .skills
        case "git": return .git
        case "branch": return .branch
        case "tag": return .tag
        case "remote": return .remote
        case "npm": return .npm
        case "make": return .make
        case "docs": return .docs
        case "scripts": return .scripts
        case "path": return .path
        case "url": return .url
        default: return nil
        }
    }

    private static func firstNonEmptyString(_ candidates: [String?]) -> String? {
        for candidate in candidates {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                !trimmed.isEmpty
            {
                return trimmed
            }
        }
        return nil
    }

    static func findExecutable(named name: String, extraPaths: [String] = []) -> String? {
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
                return path
            }
        }
        return nil
    }
}

// MARK: - Default POSIX Process-Group Runner

/// Spawns SSH/Rex commands into their own process group with bounded stdin/stdout/stderr and SIGTERM -> SIGKILL teardown.
struct SystemRemoteProcessRunner: RemoteProcessRunning {
    let killGracePeriod: TimeInterval

    init(killGracePeriod: TimeInterval = 0.15) {
        self.killGracePeriod = max(0.02, killGracePeriod)
    }

    func run(
        executablePath: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) async -> RemoteProcessOutput {
        let session = RemoteProcessGroupSession(
            executablePath: executablePath,
            arguments: arguments,
            stdinData: stdinData,
            maxOutputBytes: maxOutputBytes,
            maxStderrBytes: 4_096,
            killGracePeriod: killGracePeriod)

        return await withTaskCancellationHandler {
            await session.run(timeout: timeout)
        } onCancel: {
            session.cancel()
        }
    }
}

private final class RemoteProcessGroupSession: @unchecked Sendable {
    private struct FinishPayload {
        let continuation: CheckedContinuation<RemoteProcessOutput, Never>?
        let outcome: RemoteProcessOutput?
        let sourcesToCancel: [DispatchSourceProtocol]
        let timeoutToCancel: DispatchWorkItem?

        static var empty: FinishPayload {
            FinishPayload(continuation: nil, outcome: nil, sourcesToCancel: [], timeoutToCancel: nil)
        }
    }

    private struct State {
        var started = false
        var finished = false
        var timedOut = false
        var cancelled = false
        var terminating = false
        var exitReaped = false
        var outEOF = false
        var errEOF = false
        var childPID: pid_t = -1
        var exitStatus: Int32 = -1
        var stdout = Data()
        var stderr = Data()
        var continuation: CheckedContinuation<RemoteProcessOutput, Never>?
        var timeoutItem: DispatchWorkItem?
        var outSource: DispatchSourceRead?
        var errSource: DispatchSourceRead?
        var procSource: DispatchSourceProcess?
    }

    private let executablePath: String
    private let arguments: [String]
    private let stdinData: Data?
    private let maxOutputBytes: Int
    private let maxStderrBytes: Int
    private let killGracePeriod: TimeInterval
    private let ioQueue = DispatchQueue(label: "com.sauravsz.szcast.completion-remote-io", qos: .utility)
    private let lock = NSLock()
    private var state = State()

    private func withStateLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    init(
        executablePath: String,
        arguments: [String],
        stdinData: Data?,
        maxOutputBytes: Int,
        maxStderrBytes: Int,
        killGracePeriod: TimeInterval
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.stdinData = stdinData
        self.maxOutputBytes = max(1, maxOutputBytes)
        self.maxStderrBytes = max(1, maxStderrBytes)
        self.killGracePeriod = max(0.02, killGracePeriod)
    }

    func run(timeout: TimeInterval) async -> RemoteProcessOutput {
        await withCheckedContinuation { continuation in
            let abortEarly: Bool = withStateLock {
                if state.cancelled || Task.isCancelled {
                    state.cancelled = true
                    state.finished = true
                    return true
                }
                state.continuation = continuation
                return false
            }
            if abortEarly {
                continuation.resume(returning: RemoteProcessOutput(status: .cancelled, stdout: Data(), stderr: Data()))
                return
            }

            switch spawn() {
            case .failure(let message):
                finishImmediately(RemoteProcessOutput(status: .launchFailed(message), stdout: Data(), stderr: Data()))
            case .success(let spawned):
                if let data = stdinData, !data.isEmpty {
                    let writeFD = spawned.stdinWriteFD
                    ioQueue.async {
                        Self.writeAllAndClose(fd: writeFD, data: data)
                    }
                } else if spawned.stdinWriteFD >= 0 {
                    Darwin.close(spawned.stdinWriteFD)
                }
                attachSourcesAndMonitor(spawned, timeout: timeout)
            }
        }
    }

    func cancel() {
        let targetPID: pid_t? = withStateLock {
            guard !state.finished else { return nil }
            state.cancelled = true
            guard state.started, !state.terminating else { return nil }
            state.terminating = true
            return state.childPID > 0 ? state.childPID : nil
        }
        if let pid = targetPID {
            terminateProcessGroupAndAwaitExit(pid: pid)
        }
    }

    private struct SpawnedChild {
        let pid: pid_t
        let stdinWriteFD: Int32
        let stdoutFD: Int32
        let stderrFD: Int32
    }

    private enum SpawnResult {
        case success(SpawnedChild)
        case failure(String)
    }

    private func spawn() -> SpawnResult {
        var inFDs: [Int32] = [-1, -1]
        var outFDs: [Int32] = [-1, -1]
        var errFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&inFDs) == 0 else {
            return .failure(String(cString: Darwin.strerror(errno)))
        }
        guard Darwin.pipe(&outFDs) == 0 else {
            closePipePair(inFDs)
            return .failure(String(cString: Darwin.strerror(errno)))
        }
        guard Darwin.pipe(&errFDs) == 0 else {
            closePipePair(inFDs)
            closePipePair(outFDs)
            return .failure(String(cString: Darwin.strerror(errno)))
        }

        _ = Darwin.fcntl(inFDs[1], F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(inFDs[1], F_SETNOSIGPIPE, 1)
        _ = Darwin.fcntl(outFDs[0], F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(errFDs[0], F_SETFD, FD_CLOEXEC)
        setNonBlocking(outFDs[0])
        setNonBlocking(errFDs[0])

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            closePipePair(inFDs)
            closePipePair(outFDs)
            closePipePair(errFDs)
            return .failure("posix_spawn_file_actions_init failed")
        }
        defer { posix_spawn_file_actions_destroy(&actions) }

        posix_spawn_file_actions_adddup2(&actions, inFDs[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, outFDs[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, errFDs[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, inFDs[0])
        posix_spawn_file_actions_addclose(&actions, inFDs[1])
        posix_spawn_file_actions_addclose(&actions, outFDs[0])
        posix_spawn_file_actions_addclose(&actions, outFDs[1])
        posix_spawn_file_actions_addclose(&actions, errFDs[0])
        posix_spawn_file_actions_addclose(&actions, errFDs[1])

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            closePipePair(inFDs)
            closePipePair(outFDs)
            closePipePair(errFDs)
            return .failure("posix_spawnattr_init failed")
        }
        defer { posix_spawnattr_destroy(&attr) }

        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let fullArgs = [executablePath] + arguments
        var argv: [UnsafeMutablePointer<CChar>?] = []
        argv.reserveCapacity(fullArgs.count + 1)
        for arg in fullArgs {
            guard let dup = strdup(arg) else {
                freeCStrings(argv)
                closePipePair(inFDs)
                closePipePair(outFDs)
                closePipePair(errFDs)
                return .failure("out of memory")
            }
            argv.append(dup)
        }
        argv.append(nil)
        defer { freeCStrings(argv) }

        let envPairs = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = []
        envp.reserveCapacity(envPairs.count + 1)
        for pair in envPairs {
            guard let dup = strdup(pair) else {
                freeCStrings(envp)
                freeCStrings(argv)
                closePipePair(inFDs)
                closePipePair(outFDs)
                closePipePair(errFDs)
                return .failure("out of memory")
            }
            envp.append(dup)
        }
        envp.append(nil)
        defer { freeCStrings(envp) }

        var pid: pid_t = -1
        let status = executablePath.withCString { execPtr in
            argv.withUnsafeBufferPointer { argvBuf in
                envp.withUnsafeBufferPointer { envBuf in
                    posix_spawn(
                        &pid,
                        execPtr,
                        &actions,
                        &attr,
                        UnsafeMutablePointer(mutating: argvBuf.baseAddress),
                        UnsafeMutablePointer(mutating: envBuf.baseAddress))
                }
            }
        }

        Darwin.close(inFDs[0])
        Darwin.close(outFDs[1])
        Darwin.close(errFDs[1])

        guard status == 0, pid > 0 else {
            Darwin.close(inFDs[1])
            Darwin.close(outFDs[0])
            Darwin.close(errFDs[0])
            return .failure(String(cString: Darwin.strerror(status)))
        }

        return .success(SpawnedChild(pid: pid, stdinWriteFD: inFDs[1], stdoutFD: outFDs[0], stderrFD: errFDs[0]))
    }

    private func attachSourcesAndMonitor(_ spawned: SpawnedChild, timeout: TimeInterval) {
        let outFD = spawned.stdoutFD
        let errFD = spawned.stderrFD
        let pid = spawned.pid

        let outSource = DispatchSource.makeReadSource(fileDescriptor: outFD, queue: ioQueue)
        outSource.setEventHandler { [weak self] in
            self?.drainFD(outFD, isStdout: true)
        }
        outSource.setCancelHandler {
            Darwin.close(outFD)
        }

        let errSource = DispatchSource.makeReadSource(fileDescriptor: errFD, queue: ioQueue)
        errSource.setEventHandler { [weak self] in
            self?.drainFD(errFD, isStdout: false)
        }
        errSource.setCancelHandler {
            Darwin.close(errFD)
        }

        let procSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: ioQueue)
        procSource.setEventHandler { [weak self] in
            self?.reapIfExited(pid: pid)
        }

        let shouldTerminateNow: Bool = withStateLock {
            state.started = true
            state.childPID = pid
            state.outSource = outSource
            state.errSource = errSource
            state.procSource = procSource
            if state.cancelled || Task.isCancelled {
                state.cancelled = true
                state.terminating = true
                return true
            }
            return false
        }

        outSource.resume()
        errSource.resume()
        procSource.resume()
        reapIfExited(pid: pid)

        if shouldTerminateNow {
            terminateProcessGroupAndAwaitExit(pid: pid)
            return
        }

        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.handleTimeout()
        }
        let shouldCancelTimer: Bool = withStateLock {
            if state.finished || state.terminating { return true }
            state.timeoutItem = timeoutItem
            return false
        }
        if !shouldCancelTimer {
            ioQueue.asyncAfter(deadline: .now() + max(0.05, timeout), execute: timeoutItem)
        }
    }

    private func drainFD(_ fd: Int32, isStdout: Bool) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let limit = isStdout ? maxOutputBytes : maxStderrBytes
        var reachedEOF = false

        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if count > 0 {
                let chunk = Data(buffer.prefix(count))
                withStateLock {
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
            } else if count == 0 {
                reachedEOF = true
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                reachedEOF = true
                break
            }
        }

        if reachedEOF {
            let payload: FinishPayload = withStateLock {
                var extra: [DispatchSourceProtocol] = []
                if isStdout {
                    state.outEOF = true
                    if let source = state.outSource { extra.append(source); state.outSource = nil }
                } else {
                    state.errEOF = true
                    if let source = state.errSource { extra.append(source); state.errSource = nil }
                }
                return completeIfReadyLocked(extraSources: extra)
            }
            finalize(payload)
        }
    }

    private func reapIfExited(pid: pid_t) {
        var status: Int32 = 0
        var reaped: pid_t = 0
        repeat {
            reaped = Darwin.waitpid(pid, &status, WNOHANG)
        } while reaped == -1 && errno == EINTR

        guard reaped == pid else { return }
        let exitCode = decodeExitStatus(status)
        let (payload, waitForPipeDrain): (FinishPayload, Bool) = withStateLock {
            state.exitReaped = true
            state.exitStatus = exitCode
            var extra: [DispatchSourceProtocol] = []
            if let source = state.procSource { extra.append(source); state.procSource = nil }
            let timer = state.timeoutItem
            state.timeoutItem = nil
            let result = completeIfReadyLocked(extraSources: extra, extraTimeout: timer)
            return (result, !state.finished && !state.terminating)
        }
        finalize(payload)

        if waitForPipeDrain {
            ioQueue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.forceCompleteIfReaped()
            }
        }
    }

    private func forceCompleteIfReaped() {
        let payload: FinishPayload = withStateLock {
            guard state.exitReaped, !state.finished, !state.terminating else { return .empty }
            state.outEOF = true
            state.errEOF = true
            return completeIfReadyLocked()
        }
        finalize(payload)
    }

    private func handleTimeout() {
        let targetPID: pid_t? = withStateLock {
            guard !state.finished, !state.exitReaped else { return nil }
            state.timedOut = true
            guard !state.terminating else { return nil }
            state.terminating = true
            return state.childPID > 0 ? state.childPID : nil
        }
        if let pid = targetPID {
            terminateProcessGroupAndAwaitExit(pid: pid)
        }
    }

    private func terminateProcessGroupAndAwaitExit(pid: pid_t) {
        signalProcessGroup(pid, signal: SIGTERM)
        ioQueue.asyncAfter(deadline: .now() + killGracePeriod) { [weak self] in
            guard let self else { return }
            self.reapIfExited(pid: pid)
            if self.isProcessGroupAlive(pid) || !self.isExitReaped() {
                self.signalProcessGroup(pid, signal: SIGKILL)
            }
            self.pollUntilGroupDead(pid: pid, remainingChecks: 20)
        }
    }

    private func pollUntilGroupDead(pid: pid_t, remainingChecks: Int) {
        reapIfExited(pid: pid)
        if (isExitReaped() && !isProcessGroupAlive(pid)) || remainingChecks <= 0 {
            let payload: FinishPayload = withStateLock {
                guard !state.finished else { return .empty }
                state.exitReaped = true
                state.outEOF = true
                state.errEOF = true
                return completeIfReadyLocked()
            }
            finalize(payload)
            return
        }
        ioQueue.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            self?.pollUntilGroupDead(pid: pid, remainingChecks: remainingChecks - 1)
        }
    }

    private func isExitReaped() -> Bool {
        withStateLock { state.exitReaped }
    }

    private func isProcessGroupAlive(_ pgid: pid_t) -> Bool {
        guard pgid > 1, pgid != Darwin.getpgrp() else { return false }
        return Darwin.kill(-pgid, 0) == 0 || errno == EPERM
    }

    private func signalProcessGroup(_ pgid: pid_t, signal: Int32) {
        guard pgid > 1, pgid != Darwin.getpgrp() else { return }
        _ = Darwin.kill(-pgid, signal)
    }

    private func completeIfReadyLocked(
        extraSources: [DispatchSourceProtocol] = [],
        extraTimeout: DispatchWorkItem? = nil
    ) -> FinishPayload {
        guard !state.finished, state.exitReaped, state.outEOF, state.errEOF else {
            return FinishPayload(
                continuation: nil,
                outcome: nil,
                sourcesToCancel: extraSources,
                timeoutToCancel: extraTimeout)
        }
        state.finished = true
        let timer = extraTimeout ?? state.timeoutItem
        state.timeoutItem = nil

        var toCancel = extraSources
        if let out = state.outSource { toCancel.append(out); state.outSource = nil }
        if let err = state.errSource { toCancel.append(err); state.errSource = nil }
        if let proc = state.procSource { toCancel.append(proc); state.procSource = nil }

        let cont = state.continuation
        state.continuation = nil
        let status: RemoteProcessOutput.Status
        if state.cancelled {
            status = .cancelled
        } else if state.timedOut {
            status = .timedOut
        } else {
            status = .exited(state.exitStatus)
        }
        let outcome = RemoteProcessOutput(status: status, stdout: state.stdout, stderr: state.stderr)
        return FinishPayload(
            continuation: cont,
            outcome: outcome,
            sourcesToCancel: toCancel,
            timeoutToCancel: timer)
    }

    private func finishImmediately(_ outcome: RemoteProcessOutput) {
        let payload: FinishPayload = withStateLock {
            guard !state.finished else { return .empty }
            state.finished = true
            let cont = state.continuation
            state.continuation = nil
            return FinishPayload(
                continuation: cont,
                outcome: outcome,
                sourcesToCancel: [],
                timeoutToCancel: nil)
        }
        finalize(payload)
    }

    private func finalize(_ payload: FinishPayload) {
        payload.timeoutToCancel?.cancel()
        for source in payload.sourcesToCancel {
            source.cancel()
        }
        if let cont = payload.continuation, let outcome = payload.outcome {
            cont.resume(returning: outcome)
        }
    }

    private func decodeExitStatus(_ status: Int32) -> Int32 {
        if (status & 0x7F) == 0 {
            return (status >> 8) & 0xFF
        }
        return 128 + (status & 0x7F)
    }

    private func setNonBlocking(_ fd: Int32) {
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private func closePipePair(_ fds: [Int32]) {
        for fd in fds where fd >= 0 {
            Darwin.close(fd)
        }
    }

    private func freeCStrings(_ pointers: [UnsafeMutablePointer<CChar>?]) {
        for ptr in pointers {
            if let ptr { free(ptr) }
        }
    }

    private static func writeAllAndClose(fd: Int32, data: Data) {
        defer { Darwin.close(fd) }
        var offset = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < data.count {
                let ptr = base.advanced(by: offset)
                let written = Darwin.write(fd, ptr, data.count - offset)
                if written > 0 {
                    offset += written
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}
