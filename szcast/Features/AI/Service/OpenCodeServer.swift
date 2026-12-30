import Foundation

/// A private `opencode serve`, which exits once the stdin it was started with closes.
nonisolated final class OpenCodeServer: @unchecked Sendable {
    private struct Ready: Decodable {
        let url: URL
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let authorization: String
    private let stopLock = NSLock()
    private var stopped = false
    private var exited = false
    private var eofReached = false
    private var readyURL: URL?
    private var lineBuffer = Data()
    private var readyContinuations: [UUID: CheckedContinuation<URL, any Error>] = [:]
    private static let maxReadyLineBytes = 65_536

    init(executable: URL, workspace: URL, environment: [String: String]) throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let password = UUID().uuidString + UUID().uuidString
        authorization = "Basic " + Data("opencode:\(password)".utf8).base64EncodedString()
        let stdin = Pipe()
        let stdout = Pipe()
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        process = Process()
        process.executableURL = executable
        process.arguments = ["serve", "--stdio", "--port", "0"]
        process.currentDirectoryURL = workspace
        process.environment = environment.merging(["OPENCODE_PASSWORD": password]) { _, new in new }
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        output.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.consumeOutput(data, handle: handle)
        }
        process.terminationHandler = { [weak self] _ in
            self?.stopLock.lock()
            self?.exited = true
            self?.stopLock.unlock()
        }
        do {
            try process.run()
        } catch {
            output.readabilityHandler = nil
            process.terminationHandler = nil
            try? input.close()
            try? output.close()
            throw error
        }
    }

    deinit {
        stop()
    }

    func url() async throws -> URL {
        enum ReadyState {
            case stopped
            case ready(URL)
            case eof
            case pending
        }
        let initial: ReadyState = stopLock.withLock {
            if stopped { return .stopped }
            if let readyURL { return .ready(readyURL) }
            if eofReached { return .eof }
            return .pending
        }
        switch initial {
        case .stopped: throw CancellationError()
        case .ready(let url): return url
        case .eof: throw URLError(.cannotConnectToHost)
        case .pending: break
        }

        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                stopLock.lock()
                if stopped || Task.isCancelled {
                    stopLock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if let readyURL {
                    stopLock.unlock()
                    continuation.resume(returning: readyURL)
                } else if eofReached {
                    stopLock.unlock()
                    continuation.resume(throwing: URLError(.cannotConnectToHost))
                } else {
                    readyContinuations[waiterID] = continuation
                    stopLock.unlock()
                }
            }
        } onCancel: {
            stopLock.lock()
            let cont = readyContinuations.removeValue(forKey: waiterID)
            stopLock.unlock()
            cont?.resume(throwing: CancellationError())
        }
    }

    private func consumeOutput(_ data: Data, handle: FileHandle) {
        stopLock.lock()
        if data.isEmpty {
            handle.readabilityHandler = nil
            eofReached = true
            if readyURL == nil, !stopped, !lineBuffer.isEmpty,
               let ready = try? JSONDecoder().decode(Ready.self, from: lineBuffer)
            {
                readyURL = ready.url
            }
            lineBuffer.removeAll(keepingCapacity: false)
            let waiters = Array(readyContinuations.values)
            readyContinuations.removeAll()
            let resolved = readyURL
            let wasStopped = stopped
            stopLock.unlock()
            for cont in waiters {
                if let resolved {
                    cont.resume(returning: resolved)
                } else {
                    cont.resume(throwing: wasStopped ? CancellationError() : URLError(.cannotConnectToHost))
                }
            }
            return
        }

        guard readyURL == nil, !stopped else {
            stopLock.unlock()
            return
        }

        lineBuffer.append(data)
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let line = Data(lineBuffer[..<newline])
            lineBuffer.removeSubrange(...newline)
            if let ready = try? JSONDecoder().decode(Ready.self, from: line) {
                readyURL = ready.url
                lineBuffer.removeAll(keepingCapacity: false)
                let waiters = Array(readyContinuations.values)
                readyContinuations.removeAll()
                stopLock.unlock()
                for cont in waiters {
                    cont.resume(returning: ready.url)
                }
                return
            }
        }
        if lineBuffer.count > Self.maxReadyLineBytes {
            lineBuffer.removeAll(keepingCapacity: false)
        }
        stopLock.unlock()
    }

    func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    func stop() {
        stopLock.lock()
        let shouldStop = !stopped
        stopped = true
        let alreadyExited = exited
        let waiters = Array(readyContinuations.values)
        readyContinuations.removeAll()
        lineBuffer.removeAll(keepingCapacity: false)
        if shouldStop {
            output.readabilityHandler = nil
        }
        stopLock.unlock()
        guard shouldStop else { return }
        try? input.close()
        try? output.close()
        let p = process
        if !alreadyExited && p.isRunning {
            p.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else {
                    if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) }
                    return
                }
                self.stopLock.lock()
                let needsKill = !self.exited && p.isRunning
                self.stopLock.unlock()
                if needsKill {
                    Darwin.kill(p.processIdentifier, SIGKILL)
                }
            }
        }
        for cont in waiters {
            cont.resume(throwing: CancellationError())
        }
    }
}
