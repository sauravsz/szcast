import Darwin
import Foundation
import OSLog

@MainActor
final class DictationLlamaServerManager {
    static let shared = DictationLlamaServerManager()
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "LlamaServer")

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    private var process: Process?
    private var runningPort: Int?
    private var runningModel: DictationTextModel?
    private var prewarmedModel: DictationTextModel?
    private var prewarmedPort: Int?
    private var prewarmTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var startingTask: Task<URL, Error>?
    private var startingModel: DictationTextModel?
    private static var inFlightDownloads: [DictationTextModel: Task<URL?, Never>] = [:]
    private(set) var currentIdleRelease: DictationIdleRelease = .never

    static let defaultPort: Int = 51143
    static let primaryGitHubURL = URL(string: "https://github.com/sauravsz/szcast/releases/download/v1.1.2/s1-mini-1.0.gguf")!
    static let directHuggingFaceURL = URL(string: "https://huggingface.co/superwhisper/s1-mini-GGUF/resolve/34add00a48a2e5d24e5a4ee5405a99620a3a240c/s1-mini-q4_k_m.gguf")!

    func setIdleRelease(_ idleRelease: DictationIdleRelease) {
        currentIdleRelease = idleRelease
        if process?.isRunning == true {
            scheduleIdleShutdown(idleRelease: idleRelease)
        }
    }

    func startDaemon(idleRelease: DictationIdleRelease? = nil, settings: DictationS1Settings = .default) {
        let resolvedRelease = idleRelease ?? currentIdleRelease
        if let idleRelease {
            currentIdleRelease = idleRelease
        }
        let targetModel = Self.activeTextModel()
        let port = runningPort ?? Self.defaultPort
        if process?.isRunning == true,
           runningModel == targetModel,
           prewarmedModel == targetModel,
           prewarmedPort == port
        {
            scheduleIdleShutdown(idleRelease: resolvedRelease)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if !Self.isModelAvailable {
                _ = await Self.ensureModelDownloaded()
            }
            guard Self.isModelAvailable, Self.isBinaryAvailable else { return }
            _ = try? await self.ensureRunning(idleRelease: resolvedRelease)
            self.prewarm(idleRelease: resolvedRelease, settings: settings)
        }
    }

    func cancelPendingPrewarm() {
        prewarmTask?.cancel()
        prewarmTask = nil
    }

    func prewarm(idleRelease: DictationIdleRelease? = nil, settings: DictationS1Settings = .default) {
        guard isModelAvailable, isBinaryAvailable else { return }
        let resolvedRelease = idleRelease ?? currentIdleRelease
        let targetModel = Self.activeTextModel()
        let port = runningPort ?? Self.defaultPort
        if process?.isRunning == true,
           runningModel == targetModel,
           prewarmedModel == targetModel,
           prewarmedPort == port
        {
            scheduleIdleShutdown(idleRelease: resolvedRelease)
            return
        }
        prewarmTask?.cancel()
        prewarmTask = Task { [weak self] in
            guard let self else { return }
            guard let baseURL = try? await self.ensureRunning(idleRelease: resolvedRelease),
                  !Task.isCancelled
            else { return }
            let resolvedModel = Self.activeTextModel()
            let activePort = self.runningPort ?? Self.defaultPort
            if self.prewarmedModel == resolvedModel, self.prewarmedPort == activePort {
                return
            }
            let isS1 = resolvedModel == .s1Mini
            let chatEndpoint = baseURL.appendingPathComponent("v1/chat/completions")
            var request = URLRequest(url: chatEndpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("keep-alive", forHTTPHeaderField: "Connection")
            request.timeoutInterval = 10.0
            let userPrompt = DictationS1Settings.normalizedUserMessage(
                controlLine: settings.controlLine,
                transcript: "Hello",
                isS1Mini: isS1
            )
            let prewarmPayload: [String: Any] = [
                "model": resolvedModel.rawValue,
                "messages": [
                    ["role": "system", "content": settings.effectiveSystemPrompt(for: "Hello", isS1Mini: isS1)],
                    ["role": "user", "content": userPrompt]
                ],
                "temperature": 0.0,
                "max_tokens": 1
            ]
            request.httpBody = try? JSONSerialization.data(withJSONObject: prewarmPayload)
            if let (_, response) = try? await Self.session.data(for: request),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               self.runningModel == resolvedModel
            {
                self.prewarmedModel = resolvedModel
                self.prewarmedPort = activePort
            }
        }
    }

    var isModelAvailable: Bool {
        Self.isModelAvailable
    }

    var isBinaryAvailable: Bool {
        Self.isBinaryAvailable
    }

    nonisolated static var isModelAvailable: Bool {
        resolveGGUFModel() != nil
    }

    nonisolated static var isBinaryAvailable: Bool {
        resolveServerBinary() != nil
    }

    var isRunning: Bool {
        process?.isRunning == true
    }

    nonisolated static func activeTextModel() -> DictationTextModel {
        UserDefaults.standard.string(forKey: "dictationLocalTextModel")
            .flatMap(DictationTextModel.init(rawValue:)) ?? .s1Mini
    }

    static func defaultDestinationURL(for model: DictationTextModel = .s1Mini) -> URL {
        destinationURL(for: model)
    }

    nonisolated static func destinationURL(for model: DictationTextModel) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/szcast/Models/s1-mini/\(model.fileName)")
    }

    @discardableResult
    static func ensureModelDownloaded() async -> URL? {
        let active = activeTextModel()
        if let existing = resolveGGUFModel(for: active) {
            return existing
        }
        if let inFlight = inFlightDownloads[active] {
            return await inFlight.value
        }

        let task = Task<URL?, Never> {
            let destination = defaultDestinationURL(for: active)
            try? FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

            for mirror in active.downloadURLs {
                var request = URLRequest(url: mirror)
                request.timeoutInterval = 120.0
                request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
                if let (tempURL, response) = try? await Self.session.download(for: request),
                   let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    do {
                        if FileManager.default.fileExists(atPath: destination.path) {
                            try FileManager.default.removeItem(at: destination)
                        }
                        try FileManager.default.moveItem(at: tempURL, to: destination)
                        return destination
                    } catch {
                        try? FileManager.default.removeItem(at: tempURL)
                        continue
                    }
                }
            }
            return nil
        }
        inFlightDownloads[active] = task
        defer {
            if inFlightDownloads[active] == task {
                inFlightDownloads.removeValue(forKey: active)
            }
        }
        return await task.value
    }

    nonisolated static func resolveGGUFModel(for model: DictationTextModel = activeTextModel()) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            destinationURL(for: model),
            home.appendingPathComponent("Library/Application Support/szcast/Models/s1-mini-1.0.gguf"),
            home.appendingPathComponent("Library/Application Support/EnviousWispr/Models/s1-mini/s1-mini-1.0.gguf"),
            home.appendingPathComponent("Library/Application Support/EnviousWispr/Models/s1-mini.gguf"),
            AppPaths.caches().appendingPathComponent("Dictation/s1-mini/s1-mini-1.0.gguf")
        ]
        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path),
               let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? UInt64, size > 10_000_000 {
                return url
            }
        }
        return nil
    }

    nonisolated static func resolveServerBinary() -> URL? {
        if let bundled = Bundle.main.url(forResource: "llama-server", withExtension: nil),
           FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        let contentsResources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/llama-server")
        if FileManager.default.isExecutableFile(atPath: contentsResources.path) {
            return contentsResources
        }
        let candidates = [
            "/opt/homebrew/bin/llama-server",
            "/usr/local/bin/llama-server"
        ]
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    func ensureRunning(
        model: DictationTextModel? = nil,
        idleRelease: DictationIdleRelease? = nil,
        forceRestart: Bool = false
    ) async throws -> URL {
        if let idleRelease {
            currentIdleRelease = idleRelease
        }
        idleTask?.cancel()
        idleTask = nil

        let targetModel = model ?? Self.activeTextModel()
        while let inFlight = startingTask {
            if !forceRestart, startingModel == targetModel {
                return try await inFlight.value
            }
            inFlight.cancel()
            _ = try? await inFlight.value
        }
        try Task.checkCancellation()

        let port = runningPort ?? Self.defaultPort
        let baseURL = URL(string: "http://127.0.0.1:\(port)")!

        if !forceRestart, process?.isRunning == true, runningModel == targetModel {
            scheduleIdleShutdown(idleRelease: currentIdleRelease)
            return baseURL
        }

        let task = Task<URL, Error> { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.launchOrAdoptServer(
                targetModel: targetModel,
                port: port,
                baseURL: baseURL,
                forceRestart: forceRestart
            )
        }
        startingTask = task
        startingModel = targetModel
        defer {
            if startingTask == task {
                startingTask = nil
                startingModel = nil
            }
        }
        return try await task.value
    }

    private func launchOrAdoptServer(
        targetModel: DictationTextModel,
        port: Int,
        baseURL: URL,
        forceRestart: Bool
    ) async throws -> URL {
        // Adopt an already-healthy server for the same model instead of colliding on the port.
        if !forceRestart, process == nil, await checkHealth(baseURL: baseURL),
           await runningModelMatches(baseURL: baseURL, expectedFileName: targetModel.fileName) {
            try Task.checkCancellation()
            Self.logger.info("Adopted existing llama-server for \(targetModel.fileName) on \(baseURL.absoluteString)")
            self.runningPort = port
            self.runningModel = targetModel
            scheduleIdleShutdown(idleRelease: currentIdleRelease)
            return baseURL
        }
        try Task.checkCancellation()

        stopRunningProcessOnly()
        await OffMainModelTeardown.perform {
            Self.terminateOrphanListenersOffMain(on: port)
        }
        try Task.checkCancellation()

        guard let modelURL = Self.resolveGGUFModel(for: targetModel) else {
            throw NSError(
                domain: "DictationLlamaServer", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "\(targetModel.fileName) not found"]
            )
        }
        guard let binaryURL = Self.resolveServerBinary() else {
            throw NSError(
                domain: "DictationLlamaServer",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "llama-server binary not found"]
            )
        }

        let lowMemoryMac = ProcessInfo.processInfo.physicalMemory <= 9_000_000_000
        let contextSize = lowMemoryMac ? "1024" : "2048"
        let threadCount = String(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2)))
        let p = Process()
        p.executableURL = binaryURL
        p.arguments = [
            "-m", modelURL.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "-ngl", "99",
            "-t", threadCount,
            "-np", "1",
            "-c", contextSize,
            "-b", "512",
            "-ub", "512",
            "-fa", "on",
            "--cache-type-k", "q8_0",
            "--cache-type-v", "q8_0",
            "--cache-prompt",
            "--reasoning", "off",
            "--jinja",
            "--chat-template-kwargs", "{\"enable_thinking\":false}"
        ]

        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice

        try p.run()
        self.process = p
        self.runningPort = port
        self.runningModel = targetModel
        self.prewarmedModel = nil
        self.prewarmedPort = nil

        do {
            // Poll at 25ms initially (server is typically ready within ~600ms without spec overhead).
            for i in 0..<150 {
                try Task.checkCancellation()
                if await checkHealth(baseURL: baseURL) {
                    try Task.checkCancellation()
                    Self.logger.info("llama-server running on \(baseURL.absoluteString)")
                    scheduleIdleShutdown(idleRelease: currentIdleRelease)
                    return baseURL
                }
                if !p.isRunning {
                    throw NSError(
                        domain: "DictationLlamaServer",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "llama-server process exited"]
                    )
                }
                let sleepMs = i < 40 ? 25 : 100
                try await Task.sleep(for: .milliseconds(sleepMs))
            }

            try Task.checkCancellation()
            if await checkHealth(baseURL: baseURL) {
                scheduleIdleShutdown(idleRelease: currentIdleRelease)
                return baseURL
            }
        } catch {
            if p.isRunning { p.terminate() }
            if self.process === p {
                self.process = nil
                self.runningPort = nil
                self.runningModel = nil
            }
            throw error
        }

        p.terminate()
        if self.process === p {
            self.process = nil
            self.runningPort = nil
            self.runningModel = nil
        }
        throw NSError(
            domain: "DictationLlamaServer",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "llama-server health check timed out"]
        )
    }

    private func checkHealth(baseURL: URL) async -> Bool {
        let healthURL = baseURL.appendingPathComponent("health")
        var request = URLRequest(url: healthURL)
        request.timeoutInterval = 0.5
        guard let (_, response) = try? await Self.session.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return false
        }
        return true
    }

    private func runningModelMatches(baseURL: URL, expectedFileName: String) async -> Bool {
        struct ModelsResponse: Decodable {
            struct Entry: Decodable { let id: String }
            let data: [Entry]
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        request.timeoutInterval = 0.5
        guard let (data, response) = try? await Self.session.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ModelsResponse.self, from: data) else {
            return false
        }
        return decoded.data.contains { $0.id.localizedCaseInsensitiveContains(expectedFileName) }
    }

    nonisolated private static func isLocalPortListening(_ port: Int) -> Bool {
        guard port > 0, port <= Int(UInt16.max) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { Darwin.close(fd) }

        var timeout = timeval(tv_sec: 0, tv_usec: 15_000)
        withUnsafePointer(to: &timeout) {
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return rc == 0
    }

    nonisolated private static func terminateOrphanListenersOffMain(on port: Int) {
        guard isLocalPortListening(port) else { return }
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-ti", ":\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        guard (try? lsof.run()) != nil else { return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        lsof.waitUntilExit()
        let out = String(data: data, encoding: .utf8) ?? ""
        for token in out.split(whereSeparator: \.isWhitespace) {
            if let pid = Int32(token), pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
               isLlamaServerProcess(pid: pid)
            {
                kill(pid, SIGTERM)
            }
        }
    }

    nonisolated private static func isLlamaServerProcess(pid: Int32) -> Bool {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-p", String(pid), "-o", "comm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return false }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        ps.waitUntilExit()
        return out.localizedCaseInsensitiveContains("llama-server")
    }

    func scheduleIdleShutdown(idleRelease: DictationIdleRelease? = nil) {
        let release = idleRelease ?? currentIdleRelease
        idleTask?.cancel()
        idleTask = nil
        guard release != .never, release.rawValue > 0 else {
            return
        }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(release.rawValue * 60))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func scheduleIdleShutdown(minutes: Int) {
        scheduleIdleShutdown(idleRelease: DictationIdleRelease(rawValue: minutes) ?? .never)
    }

    func stop() {
        startingTask?.cancel()
        startingTask = nil
        startingModel = nil
        stopRunningProcessOnly()
    }

    private func stopRunningProcessOnly() {
        idleTask?.cancel()
        idleTask = nil
        prewarmTask?.cancel()
        prewarmTask = nil
        let p = process
        process = nil
        runningPort = nil
        runningModel = nil
        prewarmedModel = nil
        prewarmedPort = nil
        if let p {
            OffMainModelTeardown.run {
                if p.isRunning {
                    let pid = p.processIdentifier
                    p.terminate()
                    let deadline = Date().addingTimeInterval(0.3)
                    while p.isRunning && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                    if p.isRunning { kill(pid, SIGKILL) }
                }
            }
        }
    }
}
