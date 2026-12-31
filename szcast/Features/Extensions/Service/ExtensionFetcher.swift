import Foundation
import Synchronization

/// Bodies cross the bridge base64-encoded, so binary responses survive.
final class ExtensionFetcher: Sendable {
    static let maxResponseBytes = 16 * 1024 * 1024

    private final class BoundedSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct Transfer {
            let maxBytes: Int
            let continuation: CheckedContinuation<(Data, URLResponse), Error>
            var response: URLResponse?
            var buffer = Data()
            var failed: Error?
        }

        private let maxResponseBytes: Int
        private let lock = NSLock()
        private var transfers: [Int: Transfer] = [:]

        init(maxResponseBytes: Int) {
            self.maxResponseBytes = maxResponseBytes
        }

        func register(
            task: URLSessionDataTask,
            continuation: CheckedContinuation<(Data, URLResponse), Error>
        ) {
            lock.lock()
            transfers[task.taskIdentifier] = Transfer(
                maxBytes: maxResponseBytes, continuation: continuation)
            lock.unlock()
            task.resume()
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let expected = response.expectedContentLength
            if expected > Int64(maxResponseBytes) {
                lock.lock()
                transfers[dataTask.taskIdentifier]?.failed = FetchError.responseTooLarge(maxResponseBytes)
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            lock.lock()
            transfers[dataTask.taskIdentifier]?.response = response
            lock.unlock()
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            guard var transfer = transfers[dataTask.taskIdentifier], transfer.failed == nil else {
                lock.unlock()
                return
            }
            let remaining = transfer.maxBytes - transfer.buffer.count
            guard data.count <= remaining else {
                transfer.failed = FetchError.responseTooLarge(transfer.maxBytes)
                transfers[dataTask.taskIdentifier] = transfer
                lock.unlock()
                dataTask.cancel()
                return
            }
            transfer.buffer.append(data)
            transfers[dataTask.taskIdentifier] = transfer
            lock.unlock()
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
        ) {
            lock.lock()
            guard let transfer = transfers.removeValue(forKey: task.taskIdentifier) else {
                lock.unlock()
                return
            }
            lock.unlock()
            if let failed = transfer.failed {
                transfer.continuation.resume(throwing: failed)
            } else if let error {
                transfer.continuation.resume(throwing: error)
            } else if let response = transfer.response {
                transfer.continuation.resume(returning: (transfer.buffer, response))
            } else {
                transfer.continuation.resume(throwing: URLError(.badServerResponse))
            }
        }
    }

    private let maxResponseBytes: Int
    private let session: URLSession
    private let activeRequests = Mutex(0)

    var activeRequestCount: Int {
        activeRequests.withLock { $0 }
    }

    init(maxResponseBytes: Int = ExtensionFetcher.maxResponseBytes) {
        let clampedLimit = max(1, maxResponseBytes)
        self.maxResponseBytes = clampedLimit
        let delegate = BoundedSessionDelegate(maxResponseBytes: clampedLimit)
        let configuration = URLSessionConfiguration.ephemeral
        if configuration.responds(to: NSSelectorFromString("set_preventsAppSSO:")) {
            configuration.setValue(true, forKey: "_preventsAppSSO")
        }
        configuration.timeoutIntervalForRequest = 60
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    enum FetchError: LocalizedError {
        case badURL(String)
        case socketUnavailable(String)
        case responseTooLarge(Int)

        var errorDescription: String? {
            switch self {
            case .badURL(let url): return "Invalid URL: \(url)"
            case .socketUnavailable(let path):
                return
                    "Could not connect to the local service. Start its app or check the socket path: \(path)"
            case .responseTooLarge(let limit):
                return "Response exceeded the \(limit) byte limit."
            }
        }
    }

    func request(_ spec: RenderValue?) async throws -> [String: Any] {
        let fields = spec?.objectValue ?? [:]
        let urlString = fields["url"]?.stringValue ?? ""
        guard let url = URL(string: urlString),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            throw FetchError.badURL(urlString)
        }
        activeRequests.withLock { $0 += 1 }
        defer { activeRequests.withLock { $0 -= 1 } }

        var request = URLRequest(url: url)
        request.httpMethod = fields["method"]?.stringValue ?? "GET"
        for (name, value) in fields["headers"]?.objectValue ?? [:] {
            guard let text = value.stringValue else { continue }
            request.setValue(text, forHTTPHeaderField: name)
        }
        if let base64 = fields["bodyBase64"]?.stringValue, let body = Data(base64Encoded: base64) {
            request.httpBody = body
        }

        let data: Data
        let response: URLResponse
        if let socketPath = fields["socketPath"]?.stringValue, !socketPath.isEmpty {
            (data, response) = try await Self.socketResponse(
                for: request, socketPath: socketPath, maxResponseBytes: maxResponseBytes)
        } else {
            (data, response) = try await fetchData(for: request)
        }
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] {
            guard let name = key as? String, let text = value as? String else { continue }
            headers[name.lowercased()] = text
        }
        let status = http?.statusCode ?? 200
        return [
            "status": status,
            "statusText": HTTPURLResponse.localizedString(forStatusCode: status),
            "headers": headers,
            "url": response.url?.absoluteString ?? urlString,
            "bodyBase64": data.base64EncodedString()
        ]
    }

    private func fetchData(for request: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        guard let delegate = session.delegate as? BoundedSessionDelegate else {
            throw URLError(.unknown)
        }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.register(task: task, continuation: continuation)
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            task.cancel()
        }
    }

    @concurrent
    private static func socketResponse(
        for request: URLRequest, socketPath: String, maxResponseBytes: Int
    ) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard let url = request.url, ["http", "https"].contains(url.scheme) else {
            throw URLError(.unsupportedURL)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = "\nSzcastSocketResponse:"
        var arguments = [
            "--disable", "--silent", "--globoff", "--noproxy", "*", "--compressed",
            "--max-time", "60", "--unix-socket", socketPath,
            "--request", request.httpMethod ?? "GET",
            "--write-out", marker + "{\"info\":%{json},\"headers\":%{header_json}}"
        ]
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            arguments += ["--header", value.isEmpty ? "\(name);" : "\(name): \(value)"]
        }
        if let body = request.httpBody {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("body")
            try body.write(to: file)
            arguments += ["--data-binary", "@\(file.path)"]
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                arguments += ["--header", "Content-Type:"]
            }
        }
        if request.httpMethod == "HEAD" { arguments += ["--head"] }
        arguments += ["--url", url.absoluteString]
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let bytes = try await withTaskCancellationHandler {
            let exit = try process.runObservingExit()
            if Task.isCancelled, process.isRunning { process.terminate() }
            let bytes: Data = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(
                        with: Result {
                            defer {
                                if process.isRunning { process.terminate() }
                                exit.wait()
                            }
                            let maxSocketMetadataBytes = 64 * 1024
                            let maxStreamBytes =
                                maxResponseBytes <= Int.max - maxSocketMetadataBytes
                                ? maxResponseBytes + maxSocketMetadataBytes
                                : Int.max
                            var bytes = Data()
                            while let chunk = try output.fileHandleForReading.read(upToCount: 65_536),
                                !chunk.isEmpty
                            {
                                let remaining = maxStreamBytes - bytes.count
                                if chunk.count > remaining {
                                    if process.isRunning { process.terminate() }
                                    throw FetchError.responseTooLarge(maxResponseBytes)
                                }
                                bytes.append(chunk)
                            }
                            exit.wait()
                            return bytes
                        })
                }
            }
            try Task.checkCancellation()
            guard process.terminationStatus == 0 else {
                if process.terminationStatus == 7 { throw FetchError.socketUnavailable(socketPath) }
                throw URLError(process.terminationStatus == 28 ? .timedOut : .cannotConnectToHost)
            }
            return bytes
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        guard let boundary = bytes.range(of: Data(marker.utf8), options: .backwards),
            let metadata = try JSONSerialization.jsonObject(with: bytes.suffix(from: boundary.upperBound))
                as? [String: Any],
            let info = metadata["info"] as? [String: Any], let status = info["http_code"] as? Int,
            let rawHeaders = metadata["headers"] as? [String: [String]]
        else { throw URLError(.badServerResponse) }
        let headers = rawHeaders.mapValues { $0.joined(separator: ", ") }
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { throw URLError(.badServerResponse) }
        let body = request.httpMethod == "HEAD" ? Data() : bytes.prefix(upTo: boundary.lowerBound)
        guard body.count <= maxResponseBytes else {
            throw FetchError.responseTooLarge(maxResponseBytes)
        }
        return (body, response)
    }
}

/// `ExtensionNodeShims` launches a child on the JS queue; `wait` collects it off that queue.
enum ExtensionAsyncProcess {
    enum ProcessError: LocalizedError {
        case notStarted
        case outputLimitExceeded(Int)

        var errorDescription: String? {
            switch self {
            case .notStarted: return "No running child process with that pid."
            case .outputLimitExceeded(let limit):
                return "Child process output exceeded the \(limit) byte limit."
            }
        }
    }

    struct Child: Sendable {
        private static let maxPipeBytes = 16 * 1024 * 1024

        let task: Process
        let exit: ProcessExit
        let stdout: Pipe?
        let stderr: Pipe?

        /// Drains `stdout` and `stderr` concurrently with a size cap before waiting on exit,
        /// so filling >64 KB stderr never deadlocks.
        func collect(
            timeout: Double?,
            drainStdout: Bool = true,
            drainStderr: Bool = true
        ) throws -> [String: Any] {
            let group = DispatchGroup()
            let pid = task.processIdentifier
            let task = self.task
            let terminateOnExceed: @Sendable () -> Void = {
                ExtensionAsyncProcess.terminateProcess(task, expectedPID: pid)
            }
            let outDrain = PipeAccumulator(
                limit: Self.maxPipeBytes, group: group, onExceed: terminateOnExceed)
            let errDrain = PipeAccumulator(
                limit: Self.maxPipeBytes, group: group, onExceed: terminateOnExceed)
            if drainStdout { outDrain.attach(stdout) }
            if drainStderr { errDrain.attach(stderr) }

            var watchdog: DispatchSourceTimer?
            if let timeout, timeout > 0 { watchdog = terminationWatchdog(after: timeout / 1000) }
            exit.wait()
            watchdog?.cancel()
            // Bound post-exit drain so an escaped grandchild holding pipe FDs cannot hang forever.
            _ = group.wait(timeout: .now() + .seconds(2))
            if drainStdout { outDrain.detach(stdout) }
            if drainStderr { errDrain.detach(stderr) }
            if outDrain.didExceedLimit || errDrain.didExceedLimit {
                throw ProcessError.outputLimitExceeded(Self.maxPipeBytes)
            }

            let signalName: Any
            if task.terminationReason == .uncaughtSignal {
                signalName = task.terminationStatus == SIGKILL ? "SIGKILL" : "SIGTERM"
            } else {
                signalName = NSNull()
            }
            return [
                "stdout": outDrain.data.base64EncodedString(),
                "stderr": errDrain.data.base64EncodedString(),
                "status": Int(task.terminationStatus),
                "signal": signalName
            ]
        }

        /// Signals the process group on timeout and escalates `SIGTERM` to `SIGKILL`.
        fileprivate func terminationWatchdog(after seconds: Double) -> DispatchSourceTimer {
            let pid = task.processIdentifier
            let task = self.task
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + seconds, leeway: .milliseconds(100))
            timer.setEventHandler {
                ExtensionAsyncProcess.terminateProcess(task, expectedPID: pid)
            }
            timer.resume()
            return timer
        }
    }

    private struct TrackedChild {
        let child: Child
        let owner: UUID
        var watchdog: DispatchSourceTimer?
        var isCollected = false
        let stdoutGroup = DispatchGroup()
        let stderrGroup = DispatchGroup()
        let stdoutQueue = DispatchQueue(label: "com.sauravsz.szcast.ext.proc.stdout", qos: .userInitiated)
        let stderrQueue = DispatchQueue(label: "com.sauravsz.szcast.ext.proc.stderr", qos: .userInitiated)
    }

    /// Active children keyed by pid so uncollected or in-flight children are terminated on shutdown.
    private static let tracked = Mutex<[Int32: TrackedChild]>([:])

    /// An app bundle inherits no login shell, so a bare `brew` would otherwise fail.
    static func resolveExecutable(_ command: String) -> URL? {
        let fileManager = FileManager.default
        if command.contains("/") {
            let expanded = (command as NSString).expandingTildeInPath
            return fileManager.isExecutableFile(atPath: expanded)
                ? URL(fileURLWithPath: expanded) : nil
        }
        let search =
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + [
                "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin",
                "/sbin"
            ]
        for directory in search {
            let candidate = (directory as NSString).appendingPathComponent(command)
            if fileManager.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    static func run(
        _ child: Child, owner: UUID, timeout: Double?, isShutDown: () -> Bool
    ) throws -> [String: Any] {
        let pid = child.task.processIdentifier
        tracked.withLock {
            $0[pid] = TrackedChild(child: child, owner: owner, watchdog: nil, isCollected: true)
        }
        defer { _ = tracked.withLock { $0.removeValue(forKey: pid) } }
        if isShutDown() {
            terminateProcess(child.task, expectedPID: pid)
        }
        return try child.collect(timeout: timeout)
    }

    static func enqueue(_ child: Child, owner: UUID = UUID(), timeout: Double?) {
        // Armed at launch: `wait` only starts once streaming output has ended.
        let watchdog = timeout.flatMap { $0 > 0 ? child.terminationWatchdog(after: $0 / 1000) : nil }
        tracked.withLock {
            $0[child.task.processIdentifier] = TrackedChild(
                child: child, owner: owner, watchdog: watchdog, isCollected: false)
        }
    }

    /// Next chunk of fd 1 or 2, nil at EOF; `wait` then finds both pipes drained.
    static func read(_ arguments: [RenderValue]) async throws -> String? {
        let isStderr = arguments[safe: 1]?.doubleValue == 2
        guard let pid = arguments.first?.doubleValue.flatMap({ Int32(exactly: $0) }),
            let (child, readGroup, readQueue) = tracked.withLock({ map -> (Child, DispatchGroup, DispatchQueue)? in
                guard let entry = map[pid], !entry.isCollected else { return nil }
                let group = isStderr ? entry.stderrGroup : entry.stdoutGroup
                let queue = isStderr ? entry.stderrQueue : entry.stdoutQueue
                group.enter()
                return (entry.child, group, queue)
            })
        else { throw ProcessError.notStarted }
        guard let pipe = isStderr ? child.stderr : child.stdout else {
            readGroup.leave()
            return nil
        }
        return await withCheckedContinuation { continuation in
            readQueue.async {
                defer { readGroup.leave() }
                let data = pipe.fileHandleForReading.availableData
                continuation.resume(returning: data.isEmpty ? nil : data.base64EncodedString())
            }
        }
    }

    static func wait(_ pid: RenderValue?) async throws -> [String: Any] {
        guard let pid = pid?.doubleValue.flatMap({ Int32(exactly: $0) }),
            let (child, stdoutGroup, stderrGroup) = tracked.withLock({ map -> (Child, DispatchGroup, DispatchGroup)? in
                guard var entry = map[pid], !entry.isCollected else { return nil }
                entry.isCollected = true
                map[pid] = entry
                return (entry.child, entry.stdoutGroup, entry.stderrGroup)
            })
        else { throw ProcessError.notStarted }
        defer {
            let entry = tracked.withLock { $0.removeValue(forKey: pid) }
            entry?.watchdog?.cancel()
        }

        return try await withCheckedThrowingContinuation { continuation in
            // Wait for any in-flight `read()` on each fd before attaching `PipeAccumulator`
            // so handlers never race `availableData`.
            DispatchQueue.global(qos: .userInitiated).async {
                let stdoutSettled = stdoutGroup.wait(timeout: .now() + .seconds(2)) == .success
                let stderrSettled = stderrGroup.wait(timeout: .now() + .seconds(2)) == .success
                continuation.resume(with: Result {
                    try child.collect(timeout: nil, drainStdout: stdoutSettled, drainStderr: stderrSettled)
                })
            }
        }
    }

    static func terminateAll(owner: UUID) {
        let entries: [(pid: Int32, entry: TrackedChild)] = tracked.withLock { map in
            var matched: [(Int32, TrackedChild)] = []
            for (pid, entry) in map where entry.owner == owner {
                matched.append((pid, entry))
                if !entry.isCollected {
                    map.removeValue(forKey: pid)
                }
            }
            return matched
        }
        for (pid, entry) in entries {
            entry.watchdog?.cancel()
            terminateProcess(entry.child.task, expectedPID: pid)
            if !entry.isCollected {
                let child = entry.child
                DispatchQueue.global(qos: .utility).async {
                    child.exit.wait()
                }
            }
        }
    }

    static func terminateProcess(_ task: Process, expectedPID pid: Int32) {
        guard pid > 0, task.isRunning, task.processIdentifier == pid else { return }
        if Darwin.kill(-pid, SIGTERM) != 0, errno == ESRCH {
            _ = Darwin.kill(pid, SIGTERM)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(500)) {
            guard task.isRunning, task.processIdentifier == pid else { return }
            if Darwin.kill(-pid, SIGKILL) != 0, errno == ESRCH {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    /// True only for a process this app started. `kill` uses it to refuse every other target,
    /// so an extension cannot signal another app, a system agent, or a process group.
    static func isTracked(_ pid: Int32) -> Bool {
        tracked.withLock { $0[pid] != nil }
    }
}

private final class PipeAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var entered = false
    private var finished = false
    private var exceededLimit = false
    private let limit: Int
    private let group: DispatchGroup
    private let onExceed: (@Sendable () -> Void)?

    init(limit: Int, group: DispatchGroup, onExceed: (@Sendable () -> Void)? = nil) {
        self.limit = limit
        self.group = group
        self.onExceed = onExceed
    }

    var didExceedLimit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exceededLimit
    }

    func attach(_ pipe: Pipe?) {
        guard let handle = pipe?.fileHandleForReading else { return }
        lock.lock()
        entered = true
        group.enter()
        lock.unlock()
        handle.readabilityHandler = { [weak self] readable in
            let chunk = readable.availableData
            if chunk.isEmpty {
                readable.readabilityHandler = nil
                self?.finish()
            } else if self?.append(chunk) == false {
                readable.readabilityHandler = nil
                self?.finish()
            }
        }
    }

    func detach(_ pipe: Pipe?) {
        pipe?.fileHandleForReading.readabilityHandler = nil
        finish()
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }

    private func append(_ chunk: Data) -> Bool {
        lock.lock()
        if exceededLimit {
            lock.unlock()
            return false
        }
        let remaining = limit - buffer.count
        if chunk.count > remaining {
            exceededLimit = true
            let handler = onExceed
            lock.unlock()
            handler?()
            return false
        }
        buffer.append(chunk)
        lock.unlock()
        return true
    }

    private func finish() {
        lock.lock()
        let shouldLeave = entered && !finished
        finished = true
        lock.unlock()
        if shouldLeave { group.leave() }
    }
}
