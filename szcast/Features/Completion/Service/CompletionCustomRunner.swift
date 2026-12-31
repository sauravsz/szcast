import Darwin
import Foundation
import os

/// Structured outcome produced by running a custom shell completion provider.
struct CompletionProviderRunResult: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case succeeded
        case disabled
        case cancelled
        case missingProjectRoot
        case timedOut
        case nonZeroExit(Int32)
        case launchFailed(String)
        case parseError(String)
    }

    let providerID: String
    let items: [CompletionItem]
    let status: Status
    let warning: String?
    let fromCache: Bool

    var statusBanner: String? {
        switch status {
        case .succeeded:
            return warning
        case .disabled, .cancelled:
            return nil
        case .missingProjectRoot:
            return "Provider '\(providerID)' requires an active project folder."
        case .timedOut:
            return "Provider '\(providerID)' timed out."
        case .nonZeroExit(let code):
            if let warning, !warning.isEmpty {
                return "Provider '\(providerID)' failed (exit \(code)): \(warning)"
            }
            return "Provider '\(providerID)' failed (exit \(code))."
        case .launchFailed(let message):
            return "Provider '\(providerID)' failed to start: \(message)"
        case .parseError(let message):
            return message
        }
    }
}

/// Runs custom `scan` and `live` shell providers with bounded concurrency, TTL caching,
/// and atomic process-group teardown so cancelled or timed-out commands leave zero orphans.
actor CompletionCustomRunner {
    static let defaultSafePath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    private static let maxStderrSnippetBytes = 4_096

    private struct CacheKey: Hashable, Sendable {
        let projectRootPath: String
        let providerID: String
        let command: String
    }

    private struct CacheEntry: Sendable {
        let result: CompletionProviderRunResult
        let expiresAt: Date
    }

    private struct ScanWaiter {
        let id: UInt64
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let scanTimeout: TimeInterval
    private let liveTimeout: TimeInterval
    private let killGracePeriod: TimeInterval
    private let maxConcurrentScans: Int
    private let maxCacheEntries: Int
    private let maxOutputBytes: Int
    private let maxItems: Int
    private let environmentBase: [String: String]?
    private let now: @Sendable () -> Date

    private let sessionRegistry = CustomProcessRegistry()
    private var cache: [CacheKey: CacheEntry] = [:]
    private var activeScans = 0
    private var nextWaiterID: UInt64 = 1
    private var scanWaiters: [ScanWaiter] = []

    init(
        scanTimeout: TimeInterval = 10,
        liveTimeout: TimeInterval = 3,
        killGracePeriod: TimeInterval = 0.15,
        maxConcurrentScans: Int = 2,
        maxCacheEntries: Int = 100,
        maxOutputBytes: Int = CompletionProviderSpec.maxOutputBytes,
        maxItems: Int = CompletionProviderSpec.maxItems,
        environmentBase: [String: String]? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.scanTimeout = max(0.05, scanTimeout)
        self.liveTimeout = max(0.05, liveTimeout)
        self.killGracePeriod = max(0.02, killGracePeriod)
        self.maxConcurrentScans = max(1, maxConcurrentScans)
        self.maxCacheEntries = max(1, maxCacheEntries)
        self.maxOutputBytes = max(1, maxOutputBytes)
        self.maxItems = max(1, maxItems)
        self.environmentBase = environmentBase
        self.now = now
    }

    /// Immediately signals all currently running provider process groups to terminate.
    nonisolated func cancelActiveProcesses() {
        sessionRegistry.cancelAll()
    }

    /// Removes cached entries for providers excluded by `allowedSources`.
    func pruneCache(allowedSources: Set<CompletionSourceID>?) {
        guard let allowedSources else { return }
        cache = cache.filter { entry in
            allowedSources.contains(.custom(entry.key.providerID))
        }
    }

    /// Drops all cached scan results.
    func clearCache() {
        cache.removeAll()
    }

    /// Executes all enabled `scan`-mode providers concurrently, capped at `maxConcurrentScans`.
    func runScans(
        providers: [CompletionProviderSpec],
        projectRoot: URL?,
        allowedSources: Set<CompletionSourceID>?,
        forceRescan: Bool = false
    ) async -> [CompletionProviderRunResult] {
        pruneCache(allowedSources: allowedSources)
        let scanProviders = providers.filter { $0.mode == .scan }
        guard !scanProviders.isEmpty else { return [] }

        return await withTaskGroup(of: (Int, CompletionProviderRunResult).self) { group in
            for (index, provider) in scanProviders.enumerated() {
                group.addTask {
                    let result = await self.runScan(
                        provider: provider,
                        projectRoot: projectRoot,
                        allowedSources: allowedSources,
                        forceRescan: forceRescan)
                    return (index, result)
                }
            }

            var ordered: [CompletionProviderRunResult?] = Array(repeating: nil, count: scanProviders.count)
            for await (index, result) in group where ordered.indices.contains(index) {
                ordered[index] = result
            }
            return ordered.compactMap { $0 }
        }
    }

    /// Runs a single `scan`-mode provider with TTL caching and scan concurrency throttling.
    func runScan(
        provider: CompletionProviderSpec,
        projectRoot: URL?,
        allowedSources: Set<CompletionSourceID>?,
        forceRescan: Bool = false
    ) async -> CompletionProviderRunResult {
        if let allowedSources, !allowedSources.contains(provider.sourceID) {
            removeCachedEntries(forProviderID: provider.id)
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .disabled,
                warning: nil,
                fromCache: false)
        }

        guard let root = validatedProjectRoot(projectRoot) else {
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .missingProjectRoot,
                warning: nil,
                fromCache: false)
        }

        let key = CacheKey(
            projectRootPath: root.path,
            providerID: provider.id,
            command: provider.command)
        let currentTime = now()

        if !forceRescan,
            provider.ttl > 0,
            let cached = cache[key],
            currentTime < cached.expiresAt
        {
            return CompletionProviderRunResult(
                providerID: cached.result.providerID,
                items: cached.result.items,
                status: cached.result.status,
                warning: cached.result.warning,
                fromCache: true)
        }

        guard await acquireScanSlot() else {
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .cancelled,
                warning: nil,
                fromCache: false)
        }
        defer { releaseScanSlot() }

        guard !Task.isCancelled else {
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .cancelled,
                warning: nil,
                fromCache: false)
        }

        let env = Self.mergedEnvironment(
            base: environmentBase ?? ProcessInfo.processInfo.environment,
            extras: ["PROJECT_ROOT": root.path])
        let result = await executeCommand(
            provider: provider,
            workingDirectory: root,
            environment: env,
            timeout: scanTimeout)

        if result.status == .succeeded, provider.ttl > 0 {
            storeCacheEntry(result, for: key, ttl: provider.ttl, at: now())
        } else if result.status == .succeeded, provider.ttl == 0 {
            cache.removeValue(forKey: key)
        }
        return result
    }

    /// Runs a single `live`-mode provider without caching and with optional debounce.
    func runLive(
        provider: CompletionProviderSpec,
        query: String,
        projectRoot: URL?,
        appBundleID: String?,
        appName: String?,
        caseSensitive: Bool,
        allowedSources: Set<CompletionSourceID>?,
        debounce: Bool = true
    ) async -> CompletionProviderRunResult {
        if let allowedSources, !allowedSources.contains(provider.sourceID) {
            removeCachedEntries(forProviderID: provider.id)
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .disabled,
                warning: nil,
                fromCache: false)
        }

        if debounce, provider.debounceMS > 0 {
            do {
                try await Task.sleep(for: provider.debounceDuration)
            } catch {
                return CompletionProviderRunResult(
                    providerID: provider.id,
                    items: [],
                    status: .cancelled,
                    warning: nil,
                    fromCache: false)
            }
        }

        guard !Task.isCancelled else {
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .cancelled,
                warning: nil,
                fromCache: false)
        }

        guard let root = validatedProjectRoot(projectRoot) else {
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .missingProjectRoot,
                warning: nil,
                fromCache: false)
        }

        let extras: [String: String] = [
            "PROJECT_ROOT": root.path,
            "TABTYPE_QUERY": query,
            "SZCAST_QUERY": query,
            "TABTYPE_APP_BUNDLE_ID": appBundleID ?? "",
            "TABTYPE_APP_NAME": appName ?? "",
            "TABTYPE_CASE_SENSITIVE": caseSensitive ? "1" : "0"
        ]
        let env = Self.mergedEnvironment(
            base: environmentBase ?? ProcessInfo.processInfo.environment,
            extras: extras)
        return await executeCommand(
            provider: provider,
            workingDirectory: root,
            environment: env,
            timeout: liveTimeout)
    }

    /// Merges the default Homebrew/system `PATH` ahead of caller entries and applies `extras`.
    static func mergedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        extras: [String: String]
    ) -> [String: String] {
        var env = base
        let existingPath = env["PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var pathParts: [String] = []
        var seen: Set<String> = []
        for entry in defaultSafePath.split(separator: ":") {
            let dir = String(entry)
            if seen.insert(dir).inserted {
                pathParts.append(dir)
            }
        }
        for entry in existingPath.split(separator: ":") {
            let dir = String(entry)
            if !dir.isEmpty && seen.insert(dir).inserted {
                pathParts.append(dir)
            }
        }
        env["PATH"] = pathParts.joined(separator: ":")
        for (key, value) in extras {
            env[key] = value
        }
        return env
    }

    // MARK: - Execution & Result Mapping

    private func executeCommand(
        provider: CompletionProviderSpec,
        workingDirectory: URL,
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CompletionProviderRunResult {
        let session = CustomProcessSession(
            command: provider.command,
            workingDirectoryPath: workingDirectory.path,
            environment: environment,
            maxOutputBytes: maxOutputBytes,
            maxStderrBytes: Self.maxStderrSnippetBytes,
            killGracePeriod: killGracePeriod)
        let registryToken = sessionRegistry.register(session)
        defer { sessionRegistry.unregister(registryToken) }

        let outcome = await withTaskCancellationHandler {
            await session.run(timeout: timeout)
        } onCancel: {
            session.cancel()
        }

        switch outcome {
        case .cancelled:
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .cancelled,
                warning: nil,
                fromCache: false)
        case .timedOut:
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .timedOut,
                warning: nil,
                fromCache: false)
        case .launchFailed(let message):
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: [],
                status: .launchFailed(message),
                warning: nil,
                fromCache: false)
        case .completed(let exitCode, let stdout, let stderr):
            if exitCode != 0 {
                let snippet = Self.stderrSnippet(stderr)
                return CompletionProviderRunResult(
                    providerID: provider.id,
                    items: [],
                    status: .nonZeroExit(exitCode),
                    warning: snippet,
                    fromCache: false)
            }
            let parsed = CompletionProviderSpec.parseOutput(
                stdout,
                provider: provider,
                maxOutputBytes: maxOutputBytes,
                maxItems: maxItems)
            if parsed.items.isEmpty, let warning = parsed.warning {
                return CompletionProviderRunResult(
                    providerID: provider.id,
                    items: [],
                    status: .parseError(warning),
                    warning: warning,
                    fromCache: false)
            }
            return CompletionProviderRunResult(
                providerID: provider.id,
                items: parsed.items,
                status: .succeeded,
                warning: parsed.warning,
                fromCache: false)
        }
    }

    private func validatedProjectRoot(_ root: URL?) -> URL? {
        guard let root else { return nil }
        let standardized = root.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return nil }
        return standardized
    }

    private static func stderrSnippet(_ data: Data) -> String? {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return nil }
        guard let line = text.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty })
        else { return nil }
        if line.count > 120 {
            return String(line.prefix(120)) + "…"
        }
        return line
    }

    // MARK: - Bounded TTL Cache

    private func removeCachedEntries(forProviderID providerID: String) {
        cache = cache.filter { $0.key.providerID != providerID }
    }

    private func storeCacheEntry(
        _ result: CompletionProviderRunResult,
        for key: CacheKey,
        ttl: TimeInterval,
        at timestamp: Date
    ) {
        let expiresAt = timestamp.addingTimeInterval(ttl)
        if cache[key] == nil, cache.count >= maxCacheEntries {
            cache = cache.filter { timestamp < $0.value.expiresAt }
            if cache.count >= maxCacheEntries,
                let oldestKey = cache.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key
            {
                cache.removeValue(forKey: oldestKey)
            }
        }
        cache[key] = CacheEntry(result: result, expiresAt: expiresAt)
    }

    // MARK: - Async Scan Concurrency Semaphore

    private func acquireScanSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeScans < maxConcurrentScans {
            activeScans += 1
            return true
        }
        let waiterID = nextWaiterID
        nextWaiterID &+= 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                scanWaiters.append(ScanWaiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    private func cancelWaiter(id: UInt64) {
        guard let index = scanWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = scanWaiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    private func releaseScanSlot() {
        while !scanWaiters.isEmpty {
            let waiter = scanWaiters.removeFirst()
            waiter.continuation.resume(returning: true)
            return
        }
        activeScans = max(0, activeScans - 1)
    }
}

// MARK: - Process-Group Subprocess Session

private final class CustomProcessRegistry: Sendable {
    private struct State {
        var nextID: UInt64 = 1
        var sessions: [UInt64: CustomProcessSession] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func register(_ session: CustomProcessSession) -> UInt64 {
        lock.withLock { state in
            let id = state.nextID
            state.nextID &+= 1
            state.sessions[id] = session
            return id
        }
    }

    func unregister(_ id: UInt64) {
        _ = lock.withLock { state in
            state.sessions.removeValue(forKey: id)
        }
    }

    func cancelAll() {
        let active = lock.withLock { state -> [CustomProcessSession] in
            Array(state.sessions.values)
        }
        for session in active {
            session.cancel()
        }
    }
}

/// Manages one `/bin/sh -c` child spawned atomically into its own POSIX process group.
/// `@unchecked Sendable`: all mutable state is synchronized via `NSLock`, and
/// pipe descriptors/DispatchSources are closed strictly inside their single-owner cancel handlers.
private final class CustomProcessSession: @unchecked Sendable {
    enum Outcome: Sendable {
        case completed(exitCode: Int32, stdout: Data, stderr: Data)
        case timedOut
        case cancelled
        case launchFailed(String)
    }

    private struct SpawnError: Error {
        let message: String
    }

    private struct FinishPayload {
        let continuation: CheckedContinuation<Outcome, Never>?
        let outcome: Outcome?
        let sourcesToCancel: [DispatchSourceProtocol]
        let timeoutToCancel: DispatchWorkItem?

        static var empty: FinishPayload {
            FinishPayload(
                continuation: nil,
                outcome: nil,
                sourcesToCancel: [],
                timeoutToCancel: nil)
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
        var continuation: CheckedContinuation<Outcome, Never>?
        var timeoutItem: DispatchWorkItem?
        var outSource: DispatchSourceRead?
        var errSource: DispatchSourceRead?
        var procSource: DispatchSourceProcess?
    }

    private let command: String
    private let workingDirectoryPath: String
    private let environment: [String: String]
    private let maxOutputBytes: Int
    private let maxStderrBytes: Int
    private let killGracePeriod: TimeInterval
    private let ioQueue = DispatchQueue(label: "com.sauravsz.szcast.completion-custom-io", qos: .utility)
    private let lock = NSLock()
    private var state = State()

    private func withStateLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    init(
        command: String,
        workingDirectoryPath: String,
        environment: [String: String],
        maxOutputBytes: Int,
        maxStderrBytes: Int,
        killGracePeriod: TimeInterval
    ) {
        self.command = command
        self.workingDirectoryPath = workingDirectoryPath
        self.environment = environment
        self.maxOutputBytes = max(1, maxOutputBytes)
        self.maxStderrBytes = max(1, maxStderrBytes)
        self.killGracePeriod = max(0.02, killGracePeriod)
    }

    func run(timeout: TimeInterval) async -> Outcome {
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
                continuation.resume(returning: .cancelled)
                return
            }

            switch spawnInOwnProcessGroup() {
            case .failure(let error):
                finishImmediately(.launchFailed(error.message))
            case .success(let spawned):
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
        let stdoutFD: Int32
        let stderrFD: Int32
    }

    private func spawnInOwnProcessGroup() -> Result<SpawnedChild, SpawnError> {
        var outFDs: [Int32] = [-1, -1]
        var errFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&outFDs) == 0 else {
            return .failure(.init(message: String(cString: Darwin.strerror(errno))))
        }
        guard Darwin.pipe(&errFDs) == 0 else {
            Darwin.close(outFDs[0])
            Darwin.close(outFDs[1])
            return .failure(.init(message: String(cString: Darwin.strerror(errno))))
        }

        _ = Darwin.fcntl(outFDs[0], F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(errFDs[0], F_SETFD, FD_CLOEXEC)
        let outFlags = Darwin.fcntl(outFDs[0], F_GETFL, 0)
        if outFlags >= 0 { _ = Darwin.fcntl(outFDs[0], F_SETFL, outFlags | O_NONBLOCK) }
        let errFlags = Darwin.fcntl(errFDs[0], F_GETFL, 0)
        if errFlags >= 0 { _ = Darwin.fcntl(errFDs[0], F_SETFL, errFlags | O_NONBLOCK) }

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            closePipePair(outFDs)
            closePipePair(errFDs)
            return .failure(.init(message: "posix_spawn_file_actions_init failed"))
        }
        defer { posix_spawn_file_actions_destroy(&actions) }

        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outFDs[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, errFDs[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, outFDs[0])
        posix_spawn_file_actions_addclose(&actions, outFDs[1])
        posix_spawn_file_actions_addclose(&actions, errFDs[0])
        posix_spawn_file_actions_addclose(&actions, errFDs[1])

        let chdirStatus: Int32 = workingDirectoryPath.withCString { pathPtr in
            if #available(macOS 26.0, *) {
                return posix_spawn_file_actions_addchdir(&actions, pathPtr)
            } else {
                return posix_spawn_file_actions_addchdir_np(&actions, pathPtr)
            }
        }
        guard chdirStatus == 0 else {
            closePipePair(outFDs)
            closePipePair(errFDs)
            return .failure(.init(message: "chdir setup failed: \(String(cString: Darwin.strerror(chdirStatus)))"))
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            closePipePair(outFDs)
            closePipePair(errFDs)
            return .failure(.init(message: "posix_spawnattr_init failed"))
        }
        defer { posix_spawnattr_destroy(&attr) }

        let flags = Int16(POSIX_SPAWN_SETPGROUP)
        posix_spawnattr_setflags(&attr, flags)
        // pgid 0 assigns the child atomically to a new process group whose pgid == child pid.
        posix_spawnattr_setpgroup(&attr, 0)

        let args = ["/bin/sh", "-c", command]
        var argv: [UnsafeMutablePointer<CChar>?] = []
        argv.reserveCapacity(args.count + 1)
        for arg in args {
            guard let dup = strdup(arg) else {
                freeCStrings(argv)
                closePipePair(outFDs)
                closePipePair(errFDs)
                return .failure(.init(message: "out of memory"))
            }
            argv.append(dup)
        }
        argv.append(nil)
        defer { freeCStrings(argv) }

        let envPairs = environment.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = []
        envp.reserveCapacity(envPairs.count + 1)
        for pair in envPairs {
            guard let dup = strdup(pair) else {
                freeCStrings(envp)
                closePipePair(outFDs)
                closePipePair(errFDs)
                return .failure(.init(message: "out of memory"))
            }
            envp.append(dup)
        }
        envp.append(nil)
        defer { freeCStrings(envp) }

        var pid: pid_t = -1
        let spawnStatus = argv.withUnsafeBufferPointer { argvBuf in
            envp.withUnsafeBufferPointer { envBuf in
                posix_spawn(
                    &pid,
                    "/bin/sh",
                    &actions,
                    &attr,
                    UnsafeMutablePointer(mutating: argvBuf.baseAddress),
                    UnsafeMutablePointer(mutating: envBuf.baseAddress))
            }
        }

        // Parent always closes write ends immediately so EOF arrives when child exits.
        Darwin.close(outFDs[1])
        Darwin.close(errFDs[1])

        guard spawnStatus == 0, pid > 0 else {
            Darwin.close(outFDs[0])
            Darwin.close(errFDs[0])
            return .failure(.init(message: String(cString: Darwin.strerror(spawnStatus))))
        }

        return .success(SpawnedChild(pid: pid, stdoutFD: outFDs[0], stderrFD: errFDs[0]))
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

        // Guard against the child having exited before the process DispatchSource was attached.
        reapIfExited(pid: pid)

        if shouldTerminateNow {
            terminateProcessGroupAndAwaitExit(pid: pid)
            return
        }

        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.handleTimeout()
        }
        let shouldCancelTimer: Bool = withStateLock {
            if state.finished || state.terminating {
                return true
            }
            state.timeoutItem = timeoutItem
            return false
        }
        if !shouldCancelTimer {
            ioQueue.asyncAfter(deadline: .now() + max(0.05, timeout), execute: timeoutItem)
        }
    }

    private func drainFD(_ fd: Int32, isStdout: Bool) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let storeLimit = isStdout ? (maxOutputBytes + 1) : maxStderrBytes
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
                        let remaining = storeLimit - state.stdout.count
                        if remaining > 0 {
                            state.stdout.append(chunk.prefix(remaining))
                        }
                    } else {
                        let remaining = storeLimit - state.stderr.count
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
                    if let source = state.outSource {
                        extra.append(source)
                        state.outSource = nil
                    }
                } else {
                    state.errEOF = true
                    if let source = state.errSource {
                        extra.append(source)
                        state.errSource = nil
                    }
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
            if let source = state.procSource {
                extra.append(source)
                state.procSource = nil
            }
            let timer = state.timeoutItem
            state.timeoutItem = nil
            let result = completeIfReadyLocked(extraSources: extra, extraTimeout: timer)
            return (result, !state.finished && !state.terminating)
        }
        finalize(payload)

        if waitForPipeDrain {
            // Avoid hanging indefinitely if a background grandchild keeps stdout/stderr open.
            ioQueue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.forceCompleteIfReaped()
            }
        }
    }

    private func forceCompleteIfReaped() {
        let payload: FinishPayload = withStateLock {
            guard state.exitReaped, !state.finished, !state.terminating else {
                return .empty
            }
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
        let outcome: Outcome
        if state.cancelled {
            outcome = .cancelled
        } else if state.timedOut {
            outcome = .timedOut
        } else {
            outcome = .completed(exitCode: state.exitStatus, stdout: state.stdout, stderr: state.stderr)
        }
        return FinishPayload(
            continuation: cont,
            outcome: outcome,
            sourcesToCancel: toCancel,
            timeoutToCancel: timer)
    }

    private func finishImmediately(_ outcome: Outcome) {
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

    private func closePipePair(_ fds: [Int32]) {
        for fd in fds where fd >= 0 {
            Darwin.close(fd)
        }
    }

    private func freeCStrings(_ pointers: [UnsafeMutablePointer<CChar>?]) {
        for ptr in pointers {
            if let ptr {
                free(ptr)
            }
        }
    }
}
