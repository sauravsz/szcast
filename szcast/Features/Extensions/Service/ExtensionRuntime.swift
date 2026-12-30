import Foundation
import JavaScriptCore

/// The JS→Swift seam. Answers are JSON, so nothing non-`Sendable` crosses back to the JS queue.
@MainActor
protocol ExtensionHostAPI: AnyObject, Sendable {
    func perform(api: String, method: String, arguments: [RenderValue]) async throws -> String
    /// The context is gone; release anything opened on its behalf.
    func sessionEnded()
}

/// Where a running command's UI or failure lands. Every callback arrives on the main actor.
@MainActor
protocol ExtensionRuntimeDelegate: AnyObject {
    func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree)
    func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String)
    func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth: Int)
    func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void)
    func runtime(_ runtime: ExtensionRuntime, log level: String, message: String)
}

/// The dedicated execution queue providing an 8MB stack for JavaScriptCore.
/// Standard GCD worker threads on macOS default to 512KB stack, which causes deep recursion
/// and BPE tokenizer table initialization (e.g. gpt-tokenizer) to hit RangeError: Maximum call stack size exceeded.
final class ExtensionExecutionQueue: @unchecked Sendable {
    private let label: String
    private let stackSize: Int
    private let qualityOfService: QualityOfService
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var readySemaphore: DispatchSemaphore?
    private var started = false
    private var stopped = false

    init(
        label: String,
        stackSize: Int = 8 * 1024 * 1024,
        qualityOfService: QualityOfService = .userInitiated
    ) {
        self.label = label
        self.stackSize = stackSize
        self.qualityOfService = qualityOfService
    }

    private func ensureStarted() -> CFRunLoop? {
        lock.lock()
        if stopped {
            lock.unlock()
            return nil
        }
        if started {
            if let loop = runLoop {
                lock.unlock()
                return loop
            }
            if let pending = readySemaphore {
                lock.unlock()
                pending.wait()
                // Wake any sibling callers parked on the same startup semaphore.
                pending.signal()
                lock.lock()
                defer { lock.unlock() }
                return stopped ? nil : runLoop
            }
        }
        let ready = DispatchSemaphore(value: 0)
        readySemaphore = ready
        started = true
        let worker = Thread { [weak self] in
            let currentLoop = CFRunLoopGetCurrent()
            let port = NSMachPort()
            RunLoop.current.add(port, forMode: .common)
            if let self {
                self.lock.lock()
                self.runLoop = currentLoop
                let alreadyStopped = self.stopped
                self.lock.unlock()
                ready.signal()
                if alreadyStopped { return }
            } else {
                ready.signal()
                return
            }
            while !Thread.current.isCancelled {
                if let self {
                    self.lock.lock()
                    let shouldExit = self.stopped
                    self.lock.unlock()
                    if shouldExit { break }
                } else {
                    break
                }
                RunLoop.current.run(mode: .default, before: Date.distantFuture)
            }
        }
        thread = worker
        worker.name = label
        worker.stackSize = stackSize
        worker.qualityOfService = qualityOfService
        lock.unlock()
        worker.start()
        ready.wait()
        ready.signal()
        lock.lock()
        defer { lock.unlock() }
        return stopped ? nil : runLoop
    }

    func async(_ work: @escaping @Sendable () -> Void) {
        guard let loop = ensureStarted() else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(loop)
    }

    @discardableResult
    func asyncIfStarted(_ work: @escaping @Sendable () -> Void) -> Bool {
        lock.lock()
        let loop = (!stopped && started) ? runLoop : nil
        lock.unlock()
        guard let loop else { return false }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(loop)
        return true
    }

    deinit {
        lock.lock()
        stopped = true
        let loop = runLoop
        let worker = thread
        lock.unlock()
        worker?.cancel()
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(loop)
            CFRunLoopStop(loop)
        }
    }
}

/// The one `JSContext` a command runs in; every touch is on `queue`, only values cross.
final class ExtensionRuntime: @unchecked Sendable {
    struct Limits: Equatable, Sendable {
        let maxTimers: Int
        let maxHostCalls: Int
        let maxRenderBytes: Int
        let maxQueuedRenders: Int

        init(
            maxTimers: Int = 64,
            maxHostCalls: Int = 64,
            maxRenderBytes: Int = 16 * 1024 * 1024,
            maxQueuedRenders: Int = 32
        ) {
            self.maxTimers = max(1, maxTimers)
            self.maxHostCalls = max(1, maxHostCalls)
            self.maxRenderBytes = max(1, maxRenderBytes)
            self.maxQueuedRenders = max(1, maxQueuedRenders)
        }
    }

    struct BudgetTelemetry: Equatable, Sendable {
        var queuedRenders = 0
        var peakTimers = 0
        var peakHostCalls = 0
        var peakRenderBytes = 0
        var peakQueuedRenders = 0
        var rejectedTimers = 0
        var rejectedHostCalls = 0
        var rejectedRenders = 0
        var rejectedQueuedRenders = 0
    }

    private struct IdleWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Never>
    }

    private let queue: ExtensionExecutionQueue
    private let priority: DispatchQoS
    private let limits: Limits
    private var context: JSContext?
    private var activeSessions: Set<String> = []
    private var timers: [String: DispatchSourceTimer] = [:]
    private var hostTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var hostGeneration = UUID()
    private var timerGeneration = UUID()
    private var renderGeneration = UUID()
    private var queuedRenders = 0
    private var idleWaiters: [IdleWaiter] = []
    private let nodeShims = ExtensionNodeShims()

    private let countsLock = NSLock()
    private var cachedCounts = (timers: 0, hostCalls: 0, idleWaiters: 0)
    private var cachedBudget = BudgetTelemetry()

    private nonisolated(unsafe) static var cachedRuntimeSource: (url: URL, source: String)?
    private static let cacheLock = NSLock()

    private static func loadRuntimeSource(from url: URL) -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = cachedRuntimeSource, cached.url == url {
            return cached.source
        }
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        cachedRuntimeSource = (url, source)
        return source
    }

    /// Set once at startup; read on the JS queue, so it is written before the runtime ever boots.
    private nonisolated(unsafe) weak var delegate: ExtensionRuntimeDelegate?
    private let hostAPI: ExtensionHostAPI
    private let runtimeOverride: URL?

    /// `runtimeURL` overrides the bundled runtime; only the harness passes it.
    init(
        hostAPI: ExtensionHostAPI,
        runtimeURL: URL? = nil,
        limits: Limits = Limits(),
        priority: DispatchQoS = .userInitiated
    ) {
        let foundationQoS: QualityOfService = switch priority.qosClass {
        case .userInteractive: .userInteractive
        case .userInitiated: .userInitiated
        case .utility: .utility
        case .background: .background
        default: .default
        }
        self.priority = priority
        queue = ExtensionExecutionQueue(
            label: "com.sauravsz.szcast.extensions.js",
            qualityOfService: foundationQoS
        )
        self.hostAPI = hostAPI
        self.runtimeOverride = runtimeURL
        self.limits = limits
    }

    @MainActor
    func setDelegate(_ delegate: ExtensionRuntimeDelegate) {
        self.delegate = delegate
    }

    var diagnosticsCounts: (timers: Int, hostCalls: Int, idleWaiters: Int) {
        countsLock.lock()
        defer { countsLock.unlock() }
        return cachedCounts
    }

    var budgetTelemetry: BudgetTelemetry {
        countsLock.lock()
        defer { countsLock.unlock() }
        return cachedBudget
    }

    private func publishCountsOnQueue() {
        let snapshot = (timers: timers.count, hostCalls: hostTasks.count, idleWaiters: idleWaiters.count)
        countsLock.lock()
        cachedCounts = snapshot
        cachedBudget.queuedRenders = queuedRenders
        cachedBudget.peakTimers = max(cachedBudget.peakTimers, snapshot.timers)
        cachedBudget.peakHostCalls = max(cachedBudget.peakHostCalls, snapshot.hostCalls)
        cachedBudget.peakQueuedRenders = max(cachedBudget.peakQueuedRenders, queuedRenders)
        countsLock.unlock()
    }

    private func recordRejection(_ keyPath: WritableKeyPath<BudgetTelemetry, Int>, renderBytes: Int = 0) {
        countsLock.lock()
        cachedBudget[keyPath: keyPath] += 1
        if renderBytes > 0 {
            cachedBudget.peakRenderBytes = max(cachedBudget.peakRenderBytes, renderBytes)
        }
        countsLock.unlock()
    }

    // MARK: - Lifecycle

    enum RuntimeError: LocalizedError {
        case runtimeResourceMissing
        case bootFailed(String)

        var errorDescription: String? {
            switch self {
            case .runtimeResourceMissing:
                return String(localized: "RaycastRuntime.generated.js is missing from the app bundle.")
            case .bootFailed(let message):
                return String(localized: "The extension runtime failed to start: \(message)")
            }
        }
    }

    /// Idempotent, so any command can lazily ensure the engine is up.
    func boot(config: ExtensionBootConfig) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try self.bootOnQueue(config: config)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func bootOnQueue(config: ExtensionBootConfig) throws {
        guard context == nil else { return }
        guard
            let url = runtimeOverride
                ?? Bundle.main.url(forResource: "RaycastRuntime.generated", withExtension: "js"),
            let source = ExtensionRuntime.loadRuntimeSource(from: url)
        else { throw RuntimeError.runtimeResourceMissing }

        guard let context = JSContext() else { throw RuntimeError.bootFailed("no JSContext") }

        var thrown: String?
        context.exceptionHandler = { _, exception in
            thrown = ExtensionRuntime.describe(exception)
        }
        installHost(in: context)
        context.evaluateScript(source, withSourceURL: url)
        if let thrown { throw RuntimeError.bootFailed(thrown) }
        // Stored only once it is known good: a half-built one would make every later boot a no-op.
        self.context = context
        // Re-arm child-process shims when booting a fresh context after shutdown().
        nodeShims.prepareForBoot()

        // From here on an exception is a bug in a command: report it and keep going.
        context.exceptionHandler = { [weak self] _, exception in
            self?.report(level: "error", message: ExtensionRuntime.describe(exception))
        }

        let payload = config.jsonString()
        _ = context.objectForKeyedSubscript("__szcast")?
            .invokeMethod("boot", withArguments: [payload])
    }

    /// Load and mount one command. `code` is its prebuilt CommonJS bundle.
    func start(
        session: String, code: String, file: URL, mode: ExtensionCommandMode,
        context launchContext: ExtensionLaunchContext
    ) async {
        let payload = launchContext.jsonString()
        await onQueue { context in
            self.activeSessions.insert(session)
            let compiled = context.objectForKeyedSubscript("__szcast")
            _ = compiled?.invokeMethod(
                "start",
                withArguments: [
                    session, code, file.path, file.deletingLastPathComponent().path,
                    mode.rawValue, payload
                ])
        }
    }

    /// Pre-encoded: `[Any]` isn't Sendable, so only the JSON string crosses onto the queue.
    func dispatch(session: String, handler: String, payload: String, completesSession: Bool = false) async {
        await onQueue { context in
            _ = context.objectForKeyedSubscript("__szcast")?
                .invokeMethod("dispatch", withArguments: [session, handler, payload, completesSession])
        }
    }

    /// Escape or the back chevron inside a pushed screen; true when one was popped.
    func popNavigation(session: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let context = self.context else { return continuation.resume(returning: false) }
                let result = context.objectForKeyedSubscript("__szcast")?
                    .invokeMethod("popNavigation", withArguments: [session])
                continuation.resume(returning: result?.toString() == "1")
            }
        }
    }

    func runToastAction(token: String) async {
        await onQueue { context in
            _ = context.objectForKeyedSubscript("__szcast")?
                .invokeMethod("runToastAction", withArguments: [token])
        }
    }

    func stop(session: String) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.activeSessions.remove(session)
                if let context = self.context {
                    _ = context.objectForKeyedSubscript("__szcast")?
                        .invokeMethod("stop", withArguments: [session])
                }
                self.nodeShims.closeFiles()
                self.nodeShims.terminateProcesses()
                self.publishCountsOnQueue()
                continuation.resume()
            }
        }
    }

    private func onQueue(_ body: @escaping @Sendable (JSContext) -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async {
                if let context = self.context { body(context) }
                continuation.resume()
            }
        }
    }

    // MARK: - Host object

    /// Installs `__szcastHost` (the JS→Swift seam) and `__szcastCompile`.
    private func installHost(in context: JSContext) {
        let host = JSValue(newObjectIn: context)

        let log: @convention(block) (String, String) -> Void = { [weak self] level, message in
            self?.report(level: level, message: message)
        }
        let render: @convention(block) (String, String) -> Void = { [weak self] session, json in
            self?.deliverRender(session: session, json: json)
        }
        let failed: @convention(block) (String, String) -> Void = { [weak self] session, message in
            guard let self else { return }
            let delegate = self.delegate
            Task { @MainActor in delegate?.runtime(self, session: session, didFail: message) }
        }
        let navigation: @convention(block) (String, String) -> Void = { [weak self] session, depth in
            guard let self else { return }
            let delegate = self.delegate
            let value = Int(depth) ?? 1
            Task { @MainActor in delegate?.runtime(self, session: session, navigationDepth: value) }
        }
        let finished: @convention(block) (String) -> Void = { [weak self] session in
            guard let self else { return }
            let delegate = self.delegate
            Task { @MainActor in delegate?.runtime(self, session: session, didFinish: ()) }
        }
        let fieldCommand: @convention(block) (String, String) -> Void = { _, _ in
            // Field focus requests have no native target yet; the palette focuses the first field.
        }
        let invoke: @convention(block) (String, String, String, String) -> Void = { [weak self] callId, api, method, argsJSON in
            self?.invokeAsync(callId: callId, api: api, method: method, argsJSON: argsJSON)
        }
        let invokeSync: @convention(block) (String, String, String) -> String = { [weak self] api, method, argsJSON in
            guard let self else { return #"{"ok":false,"error":"runtime gone"}"# }
            return self.nodeShims.perform(api: api, method: method, argsJSON: argsJSON)
        }
        let startTimer: @convention(block) (String, Double, Bool) -> Void = { [weak self] id, milliseconds, repeats in
            self?.startTimer(id: id, milliseconds: milliseconds, repeats: repeats)
        }
        let clearTimer: @convention(block) (String) -> Void = { [weak self] id in
            self?.clearTimerOnQueue(id: id)
        }

        host?.setObject(log, forKeyedSubscript: "log" as NSString)
        host?.setObject(render, forKeyedSubscript: "render" as NSString)
        host?.setObject(failed, forKeyedSubscript: "failed" as NSString)
        host?.setObject(navigation, forKeyedSubscript: "navigationDepthChanged" as NSString)
        host?.setObject(finished, forKeyedSubscript: "finished" as NSString)
        host?.setObject(fieldCommand, forKeyedSubscript: "fieldCommand" as NSString)
        host?.setObject(invoke, forKeyedSubscript: "invoke" as NSString)
        host?.setObject(invokeSync, forKeyedSubscript: "invokeSync" as NSString)
        host?.setObject(startTimer, forKeyedSubscript: "startTimer" as NSString)
        host?.setObject(clearTimer, forKeyedSubscript: "clearTimer" as NSString)
        context.setObject(host, forKeyedSubscript: "__szcastHost" as NSString)

        // Global scope is the point: the extension body must not see the runtime's own locals.
        let compile: @convention(block) (String, String) -> JSValue? = { [weak self] code, filename in
            guard let context = self?.context else { return nil }
            let wrapped = "(function (exports, require, module, __filename, __dirname) {\n\(code)\n})"
            return context.evaluateScript(wrapped, withSourceURL: URL(fileURLWithPath: filename))
        }
        context.setObject(compile, forKeyedSubscript: "__szcastCompile" as NSString)
    }

    // MARK: - Host call plumbing

    private func invokeAsync(callId: String, api: String, method: String, argsJSON: String) {
        if hostTasks[callId] == nil, hostTasks.count >= limits.maxHostCalls {
            recordRejection(\.rejectedHostCalls)
            let message = "Concurrent host-call limit (\(limits.maxHostCalls)) exceeded."
            report(level: "warning", message: message)
            _ = context?.objectForKeyedSubscript("__szcast")?
                .invokeMethod("settle", withArguments: [callId, false, message])
            return
        }
        hostTasks[callId]?.task.cancel()
        // Decode to `RenderValue` here so only `Sendable` values reach the main actor.
        let arguments = RenderValue.arguments(from: argsJSON)
        let hostAPI = self.hostAPI
        let generation = self.hostGeneration
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else {
                await self?.releaseHostCallOnCancellation(
                    callId: callId, generation: generation, token: token)
                return
            }
            do {
                let json = try await hostAPI.perform(
                    api: api, method: method, arguments: arguments)
                await self?.settle(
                    callId: callId, generation: generation, token: token, ok: true, payload: json)
            } catch {
                await self?.settle(
                    callId: callId, generation: generation, token: token, ok: false,
                    payload: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        hostTasks[callId] = (token: token, task: task)
        publishCountsOnQueue()
    }

    private func releaseHostCallOnCancellation(
        callId: String, generation: UUID, token: UUID
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard generation == self.hostGeneration,
                      self.hostTasks[callId]?.token == token
                else { return }
                self.hostTasks[callId] = nil
                if self.hostTasks.isEmpty { self.resumeIdleWaiters() }
                self.publishCountsOnQueue()
            }
        }
    }

    private func settle(
        callId: String, generation: UUID, token: UUID, ok: Bool, payload: String
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard generation == self.hostGeneration,
                      self.hostTasks[callId]?.token == token
                else { return }
                self.hostTasks[callId] = nil
                _ = self.context?.objectForKeyedSubscript("__szcast")?
                    .invokeMethod("settle", withArguments: [callId, ok, payload])
                if self.hostTasks.isEmpty { self.resumeIdleWaiters() }
                self.publishCountsOnQueue()
            }
        }
    }

    func drainHostCalls(timeout: Duration = .seconds(2)) async {
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.timeoutDrainWaiter(id: waiterID)
        }
        await withCheckedContinuation { continuation in
            queue.async {
                if self.hostTasks.isEmpty {
                    timeoutTask.cancel()
                    continuation.resume()
                } else {
                    self.idleWaiters.append(IdleWaiter(id: waiterID, continuation: continuation))
                    self.publishCountsOnQueue()
                }
            }
        }
        timeoutTask.cancel()
    }

    private func timeoutDrainWaiter(id: UUID) {
        queue.async {
            guard self.idleWaiters.contains(where: { $0.id == id }) else { return }
            self.hostGeneration = UUID()
            for entry in self.hostTasks.values { entry.task.cancel() }
            self.hostTasks.removeAll()
            self.report(
                level: "warning",
                message: "Extension host calls exceeded drain timeout and were cancelled.")
            self.resumeIdleWaiters()
        }
    }

    private func resumeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters.removeAll()
        publishCountsOnQueue()
        for waiter in waiters { waiter.continuation.resume() }
    }

    private func deliverRender(session: String, json: String) {
        guard let delegate else { return }
        let byteCount = json.utf8.count
        guard byteCount <= limits.maxRenderBytes else {
            recordRejection(\.rejectedRenders, renderBytes: byteCount)
            let message = "Render payload exceeded the \(limits.maxRenderBytes) byte limit."
            report(level: "error", message: message)
            Task { @MainActor in delegate.runtime(self, session: session, didFail: message) }
            return
        }
        guard queuedRenders < limits.maxQueuedRenders else {
            recordRejection(\.rejectedQueuedRenders)
            let message = "Queued render limit (\(limits.maxQueuedRenders)) exceeded."
            report(level: "warning", message: message)
            Task { @MainActor in delegate.runtime(self, session: session, didFail: message) }
            return
        }
        queuedRenders += 1
        countsLock.lock()
        cachedBudget.peakRenderBytes = max(cachedBudget.peakRenderBytes, byteCount)
        countsLock.unlock()
        publishCountsOnQueue()
        let generation = renderGeneration
        // Parsing a large list is the expensive part, and it belongs off the main actor.
        guard let tree = RenderTree(json: json) else {
            queuedRenders = max(0, queuedRenders - 1)
            publishCountsOnQueue()
            report(level: "error", message: "Could not decode the render tree for \(session).")
            return
        }
        Task { @MainActor [weak self] in
            defer { self?.releaseQueuedRender(generation: generation) }
            guard let self, !Task.isCancelled else { return }
            delegate.runtime(self, session: session, didRender: tree)
        }
    }

    private func releaseQueuedRender(generation: UUID) {
        queue.async {
            guard self.renderGeneration == generation else { return }
            self.queuedRenders = max(0, self.queuedRenders - 1)
            self.publishCountsOnQueue()
        }
    }

    private func report(level: String, message: String) {
        guard let delegate else { return }
        Task { @MainActor in delegate.runtime(self, log: level, message: message) }
    }

    // MARK: - Timers

    private func startTimer(id: String, milliseconds: Double, repeats: Bool) {
        guard milliseconds.isFinite, milliseconds >= 0 else {
            recordRejection(\.rejectedTimers)
            report(level: "error", message: "Rejected non-finite or negative timer delay.")
            return
        }
        if timers[id] == nil, timers.count >= limits.maxTimers {
            recordRejection(\.rejectedTimers)
            report(level: "error", message: "Active timer limit (\(limits.maxTimers)) exceeded.")
            return
        }
        let timerGeneration = self.timerGeneration
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: priority.qosClass))
        let interval = max(milliseconds, 0) / 1000
        let leeway: DispatchTimeInterval = .milliseconds(max(1, min(100, Int(interval * 100))))
        if repeats {
            timer.schedule(
                deadline: .now() + interval,
                repeating: max(interval, 0.001),
                leeway: leeway)
        } else {
            timer.schedule(deadline: .now() + interval, leeway: leeway)
        }
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard timerGeneration == self.timerGeneration, self.timers[id] != nil else { return }
                if !repeats {
                    self.timers[id] = nil
                    self.publishCountsOnQueue()
                }
                _ = self.context?.objectForKeyedSubscript("__szcast")?
                    .invokeMethod("fireTimer", withArguments: [id])
            }
        }
        timers[id]?.cancel()
        timers[id] = timer
        publishCountsOnQueue()
        timer.resume()
    }

    func clearTimer(id: String) {
        queue.asyncIfStarted {
            self.clearTimerOnQueue(id: id)
        }
    }

    private func clearTimerOnQueue(id: String) {
        timers[id]?.cancel()
        timers[id] = nil
        publishCountsOnQueue()
    }

    private func cancelOwnedResourcesOnQueue() {
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        for entry in hostTasks.values { entry.task.cancel() }
        hostTasks.removeAll()
        queuedRenders = 0
        hostGeneration = UUID()
        timerGeneration = UUID()
        renderGeneration = UUID()
        resumeIdleWaiters()
        publishCountsOnQueue()
    }

    /// Timers are global and React's scheduler rides them, so a context is never reused.
    func shutdown() {
        let hostAPI = self.hostAPI
        Task { @MainActor in hostAPI.sessionEnded() }
        nodeShims.terminateProcesses(shuttingDown: true)
        queue.asyncIfStarted {
            self.shutdownOnQueue()
        }
    }

    /// Awaits JS queue completion so post-drain callers observe zero active timers/calls/waiters.
    func shutdownAsync() async {
        let hostAPI = self.hostAPI
        await MainActor.run { hostAPI.sessionEnded() }
        nodeShims.terminateProcesses(shuttingDown: true)
        await withCheckedContinuation { continuation in
            let scheduled = queue.asyncIfStarted {
                self.shutdownOnQueue()
                continuation.resume()
            }
            if !scheduled {
                continuation.resume()
            }
        }
    }

    private func shutdownOnQueue() {
        activeSessions.removeAll()
        context = nil
        cancelOwnedResourcesOnQueue()
        nodeShims.closeFiles()
        nodeShims.terminateProcesses(shuttingDown: true)
    }

    // MARK: - JSON helpers

    private static func describe(_ exception: JSValue?) -> String {
        guard let exception else { return "unknown JavaScript error" }
        let stack = exception.objectForKeyedSubscript("stack")?.toString()
        let message = exception.toString() ?? "JavaScript error"
        if let stack, !stack.isEmpty, stack != "undefined" { return "\(message)\n\(stack)" }
        return message
    }

    static func jsonArray(from json: String) -> [Any] {
        guard let data = json.data(using: .utf8),
            let array = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return [] }
        return array
    }

    /// Fragment-tolerant encoding: host results are frequently bare strings, numbers or nil.
    static func jsonString(from value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.fragmentsAllowed])
        else { return "" }
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
