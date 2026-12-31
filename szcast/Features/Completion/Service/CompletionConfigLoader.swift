import Darwin
import Foundation

/// Snapshot produced whenever completion configuration is loaded or hot-reloaded.
struct CompletionConfigLoadResult: Equatable, Sendable {
    let config: CompletionResolvedConfig
    let projectRoot: URL?
    let mainCheckoutRoot: URL?
    let discoveredFiles: [CompletionConfigDiscoveredFile]

    var warnings: [CompletionConfigWarning] {
        config.warnings
    }
}

/// Discovers layered JSON/TOML config files and hot-reloads changes via `DispatchSourceFileSystemObject`.
@MainActor
final class CompletionConfigLoader {
    private static let projectMarkers: [String] = [
        ".szcast-completion.toml",
        ".szcast-completion.json",
        ".szcast-completion.local.toml",
        ".szcast-completion.local.json",
        ".tabtype.toml",
        ".tabtype.json",
        ".tabtype.local.toml",
        ".tabtype.local.json",
        ".git"
    ]

    var onChange: (@MainActor (CompletionConfigLoadResult) -> Void)?
    private(set) var projectRoot: URL?
    private(set) var lastResult: CompletionConfigLoadResult?

    private let homeDirectory: URL
    private let fileManager: FileManager
    private let resolveSymlinks: (String) -> String
    private let debounceDelay: Duration

    private var isStarted = false
    private var watchedSources: [String: DispatchSourceFileSystemObject] = [:]
    private var debounceTask: Task<Void, Never>?

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        projectRoot: URL? = nil,
        fileManager: FileManager = .default,
        resolveSymlinks: @escaping (String) -> String = CompletionConfig.defaultResolveSymlinks,
        debounceDelay: Duration = .milliseconds(120)
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.projectRoot = projectRoot?.standardizedFileURL
        self.fileManager = fileManager
        self.resolveSymlinks = resolveSymlinks
        self.debounceDelay = debounceDelay
    }

    isolated deinit {
        stop()
    }

    /// Walks upward from `url` looking for any szcast/tabtype completion config file or `.git` marker.
    static func discoverProjectRoot(startingAt url: URL, fileManager: FileManager = .default) -> URL? {
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        var current: URL
        if fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            current = standardized.deletingLastPathComponent()
        } else {
            current = standardized
        }

        while true {
            for marker in projectMarkers {
                let candidate = current.appendingPathComponent(marker).path
                if fileManager.fileExists(atPath: candidate) {
                    return current
                }
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                return nil
            }
            current = parent
        }
    }

    /// Lists all existing configuration files across global, project, and linked worktree layers.
    static func discoverCandidateFiles(
        homeDirectory: URL,
        projectRoot: URL?,
        fileManager: FileManager = .default
    ) -> (files: [CompletionConfigDiscoveredFile], mainCheckoutRoot: URL?) {
        var discovered: [CompletionConfigDiscoveredFile] = []

        let szcastConfigDir = homeDirectory.appendingPathComponent(".config/szcast", isDirectory: true)
        let tabtypeConfigDir = homeDirectory.appendingPathComponent(".config/tabtype", isDirectory: true)

        appendExisting(
            in: tabtypeConfigDir, baseName: "config", layer: .global, prefix: .tabtype,
            fileManager: fileManager, to: &discovered)
        appendExisting(
            in: szcastConfigDir, baseName: "completion", layer: .global, prefix: .szcast,
            fileManager: fileManager, to: &discovered)

        appendExisting(
            in: tabtypeConfigDir, baseName: "config.local", layer: .globalLocal, prefix: .tabtype,
            fileManager: fileManager, to: &discovered)
        appendExisting(
            in: szcastConfigDir, baseName: "completion.local", layer: .globalLocal, prefix: .szcast,
            fileManager: fileManager, to: &discovered)

        var mainCheckoutRoot: URL?
        if let projectRoot {
            appendExisting(
                in: projectRoot, baseName: ".tabtype", layer: .project, prefix: .tabtype,
                fileManager: fileManager, to: &discovered)
            appendExisting(
                in: projectRoot, baseName: ".szcast-completion", layer: .project, prefix: .szcast,
                fileManager: fileManager, to: &discovered)

            mainCheckoutRoot = CompletionConfig.discoverMainCheckoutRoot(for: projectRoot, fileManager: fileManager)
            if let mainCheckoutRoot {
                appendExisting(
                    in: mainCheckoutRoot, baseName: ".tabtype.local", layer: .mainCheckoutProjectLocal,
                    prefix: .tabtype, fileManager: fileManager, to: &discovered)
                appendExisting(
                    in: mainCheckoutRoot, baseName: ".szcast-completion.local", layer: .mainCheckoutProjectLocal,
                    prefix: .szcast, fileManager: fileManager, to: &discovered)
            }

            appendExisting(
                in: projectRoot, baseName: ".tabtype.local", layer: .projectLocal, prefix: .tabtype,
                fileManager: fileManager, to: &discovered)
            appendExisting(
                in: projectRoot, baseName: ".szcast-completion.local", layer: .projectLocal, prefix: .szcast,
                fileManager: fileManager, to: &discovered)
        }

        return (discovered, mainCheckoutRoot)
    }

    func start() {
        isStarted = true
        let result = loadNow()
        rebuildWatchers(for: result)
    }

    func stop() {
        isStarted = false
        debounceTask?.cancel()
        debounceTask = nil
        cancelAllWatchers()
    }

    func setProjectRoot(_ root: URL?) {
        let normalized = root?.standardizedFileURL
        guard normalized != projectRoot else { return }
        projectRoot = normalized
        if isStarted {
            reload()
        } else {
            _ = loadNow()
        }
    }

    func reload() {
        let result = loadNow()
        if isStarted {
            rebuildWatchers(for: result)
        }
        onChange?(result)
    }

    @discardableResult
    func loadNow() -> CompletionConfigLoadResult {
        let discovery = Self.discoverCandidateFiles(
            homeDirectory: homeDirectory,
            projectRoot: projectRoot,
            fileManager: fileManager)

        var inputs: [CompletionConfigInput] = []
        var readWarnings: [CompletionConfigWarning] = []
        inputs.reserveCapacity(discovery.files.count)

        for file in discovery.files {
            do {
                let data = try Data(contentsOf: file.url)
                inputs.append(
                    CompletionConfigInput(
                        layer: file.layer,
                        prefix: file.prefix,
                        format: file.format,
                        filePath: file.url.path,
                        data: data))
            } catch {
                readWarnings.append(
                    CompletionConfigWarning(
                        layer: file.layer,
                        filePath: file.url.path,
                        message: "Failed to read config file: \(error.localizedDescription)"))
            }
        }

        var resolved = CompletionConfig.resolve(
            inputs: inputs,
            projectRoot: projectRoot,
            resolveSymlinks: resolveSymlinks)
        if !readWarnings.isEmpty {
            resolved.warnings.insert(contentsOf: readWarnings, at: 0)
        }

        let result = CompletionConfigLoadResult(
            config: resolved,
            projectRoot: projectRoot,
            mainCheckoutRoot: discovery.mainCheckoutRoot,
            discoveredFiles: discovery.files)
        lastResult = result
        return result
    }

    // MARK: - Watcher Lifecycle (Zero FD Leaks)

    private func rebuildWatchers(for result: CompletionConfigLoadResult) {
        var desiredPaths: Set<String> = []

        // Watch global config directories (falling back to deepest existing ancestor capped at homeDirectory).
        for relative in [".config/szcast", ".config/tabtype"] {
            let dir = homeDirectory.appendingPathComponent(relative, isDirectory: true)
            if let existing = deepestExistingDirectory(for: dir, ceiling: homeDirectory) {
                desiredPaths.insert(existing.path)
            }
        }

        if let projectRoot {
            if let existing = deepestExistingDirectory(for: projectRoot, ceiling: projectRoot) {
                desiredPaths.insert(existing.path)
            }
            let dotGit = projectRoot.appendingPathComponent(".git")
            var isDotGitDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDotGitDirectory),
                !isDotGitDirectory.boolValue
            {
                desiredPaths.insert(dotGit.path)
            }
        }

        if let mainCheckoutRoot = result.mainCheckoutRoot,
            let existing = deepestExistingDirectory(for: mainCheckoutRoot, ceiling: mainCheckoutRoot)
        {
            desiredPaths.insert(existing.path)
        }

        // Watch every discovered config file directly so in-place writes trigger reload immediately.
        for file in result.discoveredFiles {
            desiredPaths.insert(file.url.path)
        }

        // Replace all active descriptors so renamed/replaced inodes are always reopened cleanly.
        cancelAllWatchers()
        for path in desiredPaths.sorted() {
            armWatcher(atPath: path)
        }
    }

    private func armWatcher(atPath path: String) {
        let descriptor = Darwin.open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let events: DispatchSource.FileSystemEvent = [.write, .extend, .attrib, .delete, .rename, .revoke]
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: events,
            queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduleDebouncedReload()
            }
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        watchedSources[path] = source
        source.resume()
    }

    private func cancelAllWatchers() {
        let sources = watchedSources.values
        watchedSources.removeAll()
        for source in sources {
            source.cancel()
        }
    }

    private func scheduleDebouncedReload() {
        guard isStarted else { return }
        debounceTask?.cancel()
        let delay = debounceDelay
        debounceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.isStarted else { return }
            self.reload()
        }
    }

    private func deepestExistingDirectory(for target: URL, ceiling: URL) -> URL? {
        var current = target.standardizedFileURL
        let ceilingPath = ceiling.standardizedFileURL.path
        while true {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: current.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return current
            }
            if current.path == ceilingPath {
                return nil
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                return nil
            }
            current = parent
        }
    }

    private static func appendExisting(
        in directory: URL,
        baseName: String,
        layer: CompletionConfigLayer,
        prefix: CompletionConfigPrefix,
        fileManager: FileManager,
        to list: inout [CompletionConfigDiscoveredFile]
    ) {
        for format in [CompletionConfigFormat.toml, .json] {
            let url = directory.appendingPathComponent("\(baseName).\(format.rawValue)")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                list.append(
                    CompletionConfigDiscoveredFile(
                        layer: layer,
                        prefix: prefix,
                        format: format,
                        url: url))
            }
        }
    }
}
