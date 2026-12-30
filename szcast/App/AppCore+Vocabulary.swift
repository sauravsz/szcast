import AppKit
import Darwin
import os

extension AppCore {
    func collectMacVocabularySnapshot(
        homeDirectory: URL? = nil,
        workspaceURL: URL? = nil,
        folderSnapshotProvider: (@Sendable () -> (
            focusedFolders: [String], focusedFiles: [String], folders: [String], files: [String]
        ))? = nil,
        markdownProvider: (@Sendable () -> (focused: [String], regular: [String]))? = nil
    ) async -> DictationWordRepository.MacVocabularySnapshot {
        guard !Task.isCancelled else { return .init() }
        var appTitles: [String] = []
        appTitles.reserveCapacity(appIndex.apps.count + customCommands.commands.count + 16)
        for app in appIndex.apps {
            appTitles.append(app.name)
            appTitles.append(contentsOf: app.alternateTitles)
        }
        for cmd in customCommands.commands {
            appTitles.append(cmd.name)
        }
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            if let name = running.localizedName { appTitles.append(name) }
        }

        var noteTitlesAndSnippets: [String] = notesStore.summaries.flatMap {
            [$0.title, $0.firstLine].compactMap { $0 }
        }
        if !notesStore.activeTitle.isEmpty {
            noteTitlesAndSnippets.append(notesStore.activeTitle)
        }
        if !notesStore.source.isEmpty {
            noteTitlesAndSnippets.append(String(notesStore.source.prefix(4_000)))
        }
        for snippet in snippetsStore.snippets {
            if let kw = snippet.snippet.keyword {
                noteTitlesAndSnippets.append(kw)
            }
            noteTitlesAndSnippets.append(snippet.snippet.name)
        }

        let dictationRecords: [(text: String, bundleID: String?, date: Date)] =
            dictationCoordinator.historyStore.store.all(kind: nil, limit: 200).map { record in
                let combined = record.title.isEmpty ? record.text : "\(record.title) \(record.text)"
                return (combined, record.appBundleID, record.createdAt)
            }

        var chatTexts = chatHistory.conversations.prefix(80).map(\.displayTitle)
        chatTexts.append(contentsOf: chatHistory.recentTextSnippets(limit: 100))

        let autoScan = settings.dictationWordRepoAutoScan
        let folderScopes = settings.dictationWordRepoFolders
        let markdownEnabled = settings.dictationWordRepoMarkdownEnabled
        let includeObsidianVaults = settings.dictationWordRepoIncludeObsidianVaults
        let markdownFolders = settings.dictationWordRepoMarkdownFolders
        let directObsidianVaultPath = settings.dictationWordRepoDirectObsidianVaultPath
        let vocabEntries = autoScan
            ? fileIndexer.index.vocabularyEntries()
            : (snapshot: nil, addedFolders: [String](), addedFiles: [String]())
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)
        let vocabQueue = DispatchQueue(label: "com.sauravsz.szcast.vocabulary-scan", qos: .utility)
        let collected: (
            fs: (focusedFolders: [String], focusedFiles: [String], folders: [String], files: [String]),
            md: (focused: [String], regular: [String])
        ) =
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    vocabQueue.async {
                        let cancelled = { cancelFlag.withLock { $0 } }
                        let fs = folderSnapshotProvider?() ?? Self.collectWholeMacFoldersAndFiles(
                            from: vocabEntries,
                            autoScan: autoScan,
                            folderScopes: folderScopes,
                            homeDirectory: homeDirectory,
                            isCancelled: cancelled
                        )
                        let md: (focused: [String], regular: [String])
                        if !cancelled(), let markdownProvider {
                            md = markdownProvider()
                        } else if markdownEnabled && !cancelled() {
                            md = Self.collectMarkdownNotes(
                                folderScopes: folderScopes,
                                markdownFolders: markdownFolders,
                                includeObsidianVaults: includeObsidianVaults,
                                directObsidianVaultPath: directObsidianVaultPath,
                                homeDirectory: homeDirectory,
                                workspaceURL: workspaceURL,
                                isCancelled: cancelled
                            )
                        } else {
                            md = (focused: [String](), regular: [String]())
                        }
                        continuation.resume(returning: (fs: fs, md: md))
                    }
                }
            } onCancel: {
                cancelFlag.withLock { $0 = true }
            }
        guard !Task.isCancelled, autoScan == settings.dictationWordRepoAutoScan,
              folderScopes == settings.dictationWordRepoFolders, markdownEnabled == settings.dictationWordRepoMarkdownEnabled,
              includeObsidianVaults == settings.dictationWordRepoIncludeObsidianVaults,
              markdownFolders == settings.dictationWordRepoMarkdownFolders,
              directObsidianVaultPath == settings.dictationWordRepoDirectObsidianVaultPath else {
            if !Task.isCancelled { dictationCoordinator.wordRepository.withdrawWorkspace() }
            return .init()
        }

        return DictationWordRepository.MacVocabularySnapshot(
            appTitles: appTitles,
            focusedFolderNames: collected.fs.focusedFolders,
            focusedFileNames: collected.fs.focusedFiles,
            focusedMarkdownTexts: collected.md.focused,
            folderNames: collected.fs.folders,
            fileNames: collected.fs.files,
            markdownTexts: collected.md.regular,
            noteTitlesAndSnippets: noteTitlesAndSnippets,
            dictationRecords: dictationRecords,
            chatTexts: chatTexts
        )
    }

    private nonisolated static let ignoredVocabularyDirs: Set<String> = [
        "node_modules", ".git", ".build", "build", "dist", "target", "DerivedData", "Pods",
        ".next", ".venv", "__pycache__", "site-packages", "AudioRecordings", "Caches",
        "Cache", "Logs", "CrashReporter", "Trash", ".Trash", "CoreSimulator"
    ]

    private nonisolated static let sensitiveVocabularyExtensions: Set<String> = [
        "kdbx", "kdb", "2fas", "1pux", "p12", "pfx", "pem", "key", "sealed"
    ]

    private nonisolated static let skipSystemVolumeNames: Set<String> = [
        "Preboot", "Recovery", "VM", "Update", "Data", "Hardware", "xarts", "iSCPreboot"
    ]

    private nonisolated static let maxMarkdownFileBytes = 262_144
    private nonisolated static let sfDatalessFlag: UInt32 = 0x4000_0000

    private nonisolated static func shouldSkipVocabularyEntry(name: String, isDirectory: Bool) -> Bool {
        guard !name.isEmpty, !DictationWordRepoFolderScope.isHiddenComponent(name) else { return true }
        let lower = name.lowercased()
        if DictationWordRepoFolderScope.isSensitiveFileName(name) ||
            lower == "accounts.json" ||
            lower.contains("keesz") ||
            lower.contains("keepass") ||
            lower.contains("1password") ||
            lower.contains("bitwarden") ||
            lower.contains("keychain") ||
            lower.contains("totp") ||
            lower.contains(".secrets.") {
            return true
        }
        if isDirectory {
            return ignoredVocabularyDirs.contains(name)
        }
        if let dot = lower.lastIndex(of: ".") {
            let ext = String(lower[lower.index(after: dot)...])
            if sensitiveVocabularyExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    private nonisolated static func withoutDatalessMaterialization<T>(_ body: () -> T) -> T {
        let policyType = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policyType, IOPOL_SCOPE_THREAD)
        setiopolicy_np(policyType, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previous >= 0 {
                setiopolicy_np(policyType, IOPOL_SCOPE_THREAD, previous)
            }
        }
        return body()
    }

    private nonisolated static func collectWholeMacFoldersAndFiles(
        from vocabEntries: (snapshot: FileIndexSnapshot?, addedFolders: [String], addedFiles: [String]),
        autoScan: Bool,
        folderScopes: [DictationWordRepoFolderScope],
        homeDirectory: URL? = nil,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) -> (focusedFolders: [String], focusedFiles: [String], folders: [String], files: [String]) {
        var focusedFolders: [String] = []
        var focusedFiles: [String] = []
        var folders: [String] = []
        var files: [String] = []
        var seenFocusedFolders = Set<String>()
        var seenFocusedFiles = Set<String>()
        var seenFolders = Set<String>()
        var seenFiles = Set<String>()

        func appendFocusedFolder(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: true),
                  seenFocusedFolders.insert(name).inserted else { return }
            focusedFolders.append(name)
        }

        func appendFocusedFile(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: false),
                  seenFocusedFiles.insert(name).inserted else { return }
            focusedFiles.append(name)
        }

        func appendFolder(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: true),
                  seenFolders.insert(name).inserted else { return }
            folders.append(name)
        }

        func appendFile(_ name: String) {
            guard !shouldSkipVocabularyEntry(name: name, isDirectory: false),
                  seenFiles.insert(name).inserted else { return }
            files.append(name)
        }

        let fm = FileManager.default
        let homeURL = (homeDirectory ?? fm.homeDirectoryForCurrentUser).standardizedFileURL
        let homePath = homeURL.path

        // 1. User-selected Focus Most and Include folders crawl first with dedicated depth & per-scope budget.
        let folderGroups: [(
            scopes: [DictationWordRepoFolderScope],
            depth: Int,
            budget: Int,
            recordFolder: (String) -> Void,
            recordFile: (String) -> Void
        )] = [
            (folderScopes.filter { $0.mode == .focus }, 10, 20_000, appendFocusedFolder, appendFocusedFile),
            (folderScopes.filter { $0.mode == .include }, 8, 15_000, appendFolder, appendFile)
        ]

        withoutDatalessMaterialization {
            for group in folderGroups where !group.scopes.isEmpty {
                for scope in group.scopes {
                    guard !isCancelled() else { break }
                    let scopeDeadline = Date().addingTimeInterval(scope.mode == .focus ? 2.0 : 1.5)
                    let rawURL = DictationWordRepoFolderScope.expand(scope.path, homeDirectory: homeURL)
                    group.recordFolder(rawURL.lastPathComponent)
                    let resolvedURL = rawURL.resolvingSymlinksInPath()
                    group.recordFolder(resolvedURL.lastPathComponent)
                    crawlDirectoryVocabulary(
                        rootURL: resolvedURL,
                        maxDepth: group.depth,
                        maxItems: group.budget,
                        deadline: scopeDeadline,
                        homePath: homePath,
                        isCancelled: isCancelled,
                        appendFolder: group.recordFolder,
                        appendFile: group.recordFile
                    )
                }
            }
        }

        guard autoScan else {
            return (focusedFolders, focusedFiles, folders, files)
        }

        for folder in vocabEntries.addedFolders { appendFolder(folder) }
        for file in vocabEntries.addedFiles { appendFile(file) }

        let snapshot = vocabEntries.snapshot
        let hasSnapshot = snapshot != nil && (snapshot?.entryCount ?? 0) > (snapshot?.rootCount ?? 0)

        if let snapshot, snapshot.entryCount > snapshot.rootCount {
            var p1Folders: [String] = []
            var p1Files: [String] = []
            var seenFolderIDs = Set<UInt32>()
            var seenFileIDs = Set<UInt32>()
            for idx in snapshot.rootCount..<snapshot.entryCount {
                guard !isCancelled() else { break }
                let entryPrior = snapshot.prior[idx]
                guard entryPrior >= 1 else { continue }
                let id = snapshot.nameID[idx]
                if snapshot.isDirectory(idx) {
                    guard seenFolderIDs.insert(id).inserted else { continue }
                    let name = snapshot.nameString(idx)
                    guard !shouldSkipVocabularyEntry(name: name, isDirectory: true) else { continue }
                    if entryPrior >= 2 {
                        appendFolder(name)
                    } else if seenFolders.insert(name).inserted {
                        p1Folders.append(name)
                    }
                } else {
                    guard seenFileIDs.insert(id).inserted else { continue }
                    let name = snapshot.nameString(idx)
                    guard !shouldSkipVocabularyEntry(name: name, isDirectory: false) else { continue }
                    if entryPrior >= 2 {
                        appendFile(name)
                    } else if seenFiles.insert(name).inserted {
                        p1Files.append(name)
                    }
                }
            }
            folders.append(contentsOf: p1Folders)
            files.append(contentsOf: p1Files)
        }

        var crawlRoots: [(url: URL, maxDepth: Int, budget: Int)] = [
            (URL(fileURLWithPath: "/Applications", isDirectory: true), 3, 4_000),
            (URL(fileURLWithPath: "/System/Applications", isDirectory: true), 2, 1_500),
            (homeURL.appendingPathComponent("Applications", isDirectory: true), 3, 2_000),
            (homeURL.appendingPathComponent("Library/CloudStorage", isDirectory: true), 8, 12_000),
            (homeURL.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true), 8, 12_000)
        ]

        if let mounted = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: "/Volumes", isDirectory: true),
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for volumeURL in mounted {
                guard !isCancelled() else { break }
                let volName = volumeURL.lastPathComponent
                let resolvedPath = volumeURL.resolvingSymlinksInPath().path
                if resolvedPath == "/" ||
                    skipSystemVolumeNames.contains(volName) ||
                    volName.lowercased().contains("timemachine") ||
                    volName.hasPrefix("com.apple.") {
                    continue
                }
                crawlRoots.append((volumeURL, 5, 8_000))
            }
        }

        if let users = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: "/Users", isDirectory: true),
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for userURL in users where userURL.standardizedFileURL.path != homePath && userURL.lastPathComponent != "Shared" {
                guard !isCancelled() else { break }
                crawlRoots.append((userURL, 3, 2_000))
            }
            let sharedURL = URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
            if fm.fileExists(atPath: sharedURL.path) {
                crawlRoots.append((sharedURL, 3, 2_000))
            }
        }

        if !hasSnapshot {
            crawlRoots.insert((homeURL, 7, 30_000), at: 0)
        }

        let crawlDeadline = Date().addingTimeInterval(3.0)
        withoutDatalessMaterialization {
            for root in crawlRoots {
                guard !isCancelled() else { break }
                guard Date() < crawlDeadline else { break }
                crawlDirectoryVocabulary(
                    rootURL: root.url,
                    maxDepth: root.maxDepth,
                    maxItems: root.budget,
                    deadline: crawlDeadline,
                    homePath: homePath,
                    isCancelled: isCancelled,
                    appendFolder: appendFolder,
                    appendFile: appendFile
                )
            }
        }

        if !isCancelled(), !hasSnapshot {
            let spotlight = recentSpotlightEntries(limit: 4_000, isCancelled: isCancelled)
            for name in spotlight.folders { appendFolder(name) }
            for name in spotlight.files { appendFile(name) }
        }

        return (focusedFolders, focusedFiles, folders, files)
    }

    private nonisolated static func crawlDirectoryVocabulary(
        rootURL: URL,
        maxDepth: Int,
        maxItems: Int,
        deadline: Date,
        homePath: String,
        isCancelled: () -> Bool = { Task.isCancelled },
        appendFolder: (String) -> Void,
        appendFile: (String) -> Void
    ) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }

        let rootDepth = rootURL.pathComponents.count
        var count = 0
        let rootPath = rootURL.standardizedFileURL.path
        let libraryRoot = homePath + "/Library"

        while !isCancelled(), let url = enumerator.nextObject() as? URL {
            if Date() >= deadline || count >= maxItems { break }
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let isDir = vals?.isDirectory ?? false
            let isSymlink = vals?.isSymbolicLink ?? false
            let isPackage = vals?.isPackage ?? false
            let name = url.lastPathComponent

            if isSymlink {
                enumerator.skipDescendants()
            }

            if isDir && !isPackage {
                let path = url.standardizedFileURL.path
                if rootPath == homePath && (path == libraryRoot || path == "/Volumes" || path == "/System") {
                    // Home ~/Library/CloudStorage and iCloud are crawled via dedicated roots.
                    enumerator.skipDescendants()
                    continue
                }
                if shouldSkipVocabularyEntry(name: name, isDirectory: true) {
                    enumerator.skipDescendants()
                    continue
                }
                appendFolder(name)
                count += 1
                if (url.pathComponents.count - rootDepth) >= maxDepth {
                    enumerator.skipDescendants()
                }
            } else {
                if !shouldSkipVocabularyEntry(name: name, isDirectory: false) {
                    appendFile(name)
                    count += 1
                }
                if isPackage {
                    enumerator.skipDescendants()
                }
            }
        }
    }

    private nonisolated static func recentSpotlightEntries(
        limit: Int,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) -> (folders: [String], files: [String]) {
        guard !isCancelled(), limit > 0 else { return ([], []) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = [
            "kMDItemLastUsedDate >= $time.today(-90) || kMDItemContentType == 'public.folder'"
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard let output = boundedOutput(process, pipe: pipe, limit: limit, isCancelled: isCancelled)
        else { return ([], []) }

        let fm = FileManager.default
        var folders: [String] = []
        var files: [String] = []
        for rawPath in output.split(whereSeparator: \.isNewline).prefix(limit) {
            guard !isCancelled() else { break }
            let path = String(rawPath)
            if path.contains("/Library/") && !path.contains("/Library/CloudStorage/") && !path.contains("/Mobile Documents/") {
                continue
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            let name = URL(fileURLWithPath: path).lastPathComponent
            if isDir.boolValue && !path.hasSuffix(".app") {
                folders.append(name)
            } else {
                files.append(name)
            }
        }
        return (folders, files)
    }

    nonisolated static func collectMarkdownNotes(
        folderScopes: [DictationWordRepoFolderScope],
        markdownFolders: [String],
        includeObsidianVaults: Bool,
        directObsidianVaultPath: String? = nil,
        homeDirectory: URL? = nil,
        workspaceURL: URL? = nil,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) -> (focused: [String], regular: [String]) {
        let fm = FileManager.default
        let homeURL = (homeDirectory ?? fm.homeDirectoryForCurrentUser).standardizedFileURL
        let workspace = (
            workspaceURL ?? homeURL.appending(path: "AIOS", directoryHint: .isDirectory)
        ).standardizedFileURL
        let aiosStdPath = workspace.path
        let aiosResolvedPath = workspace.resolvingSymlinksInPath().standardizedFileURL.path
        let workspaceIsCanonical = aiosStdPath == aiosResolvedPath

        let excludedAIOSAreas = [
            "AIOS — 2. Areas/All Documents",
            "AIOS — 2. Areas/Holding Tax",
            "AIOS — 2. Areas/CV"
        ].flatMap { rel -> [String] in
            let std = workspace.appending(path: rel, directoryHint: .isDirectory).standardizedFileURL.path
            let res = URL(fileURLWithPath: aiosResolvedPath, isDirectory: true)
                .appending(path: rel, directoryHint: .isDirectory).standardizedFileURL.path
            return std == res ? [std] : [std, res]
        }

        func isExcludedAIOSArea(_ url: URL) -> Bool {
            let lower = url.standardizedFileURL.path.lowercased()
            return excludedAIOSAreas.contains { area in
                let areaLower = area.lowercased()
                return lower == areaLower || lower.hasPrefix(areaLower + "/")
            }
        }

        func allowedWorkspace(_ url: URL) -> Bool {
            workspaceIsCanonical
                && DictationWordRepoFolderScope.allowsMarkdown(url, in: workspace, includeMirror: includeObsidianVaults)
                && !isExcludedAIOSArea(url)
        }

        func isAllowed(_ url: URL, directVaultRoot: URL?) -> Bool {
            if isExcludedAIOSArea(url) { return false }
            if let directVaultRoot {
                if url.standardizedFileURL.path == directVaultRoot.standardizedFileURL.path {
                    return DictationWordRepoFolderScope.allowsDirectVaultRoot(url)
                }
                return DictationWordRepoFolderScope.allowsDirectVaultMarkdown(url, in: directVaultRoot)
            }
            return allowedWorkspace(url)
        }

        func isCanonicalDirectory(_ url: URL) -> Bool {
            var st = stat()
            guard Darwin.lstat(url.path, &st) == 0 else { return false }
            return (st.st_mode & S_IFMT) == S_IFDIR
        }

        let focusRootPaths = folderScopes
            .filter { $0.mode == .focus }
            .map { DictationWordRepoFolderScope.expand($0.path, homeDirectory: homeURL).standardizedFileURL.path }

        func isUnderFocusRoot(_ path: String) -> Bool {
            focusRootPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        var explicitMarkdownPaths = Set<String>()
        func markExplicitPath(_ url: URL) {
            let std = url.standardizedFileURL
            if allowedWorkspace(std) { explicitMarkdownPaths.insert(std.path) }
        }

        func isSkippedAIOSTranscripts(name: String, rawPath: String, resolvedPath: String) -> Bool {
            let isTranscripts = resolvedPath.hasSuffix("/AIOS/transcripts")
                || rawPath.hasSuffix("/AIOS/transcripts")
                || (name == "transcripts" && (
                    resolvedPath == aiosResolvedPath + "/transcripts"
                        || rawPath == aiosStdPath + "/transcripts"
                ))
            guard isTranscripts else { return false }
            if explicitMarkdownPaths.contains(resolvedPath) || explicitMarkdownPaths.contains(rawPath) {
                return false
            }
            return !explicitMarkdownPaths.contains {
                $0.hasPrefix(resolvedPath + "/") || $0.hasPrefix(rawPath + "/")
            }
        }

        struct MarkdownRootEntry {
            var focused: Bool
            var directVaultRoot: URL?
        }

        var rootByPath: [String: MarkdownRootEntry] = [:]
        func addRoot(_ url: URL, focused: Bool, directVaultRoot: URL? = nil) {
            let std = url.standardizedFileURL
            let initialRoot = directVaultRoot?.standardizedFileURL
            guard isAllowed(std, directVaultRoot: initialRoot) else { return }
            let resolved = std.resolvingSymlinksInPath().standardizedFileURL
            let resolvedVaultRoot = initialRoot == nil ? nil : resolved
            guard resolved.path == std.path,
                  isCanonicalDirectory(resolved),
                  isAllowed(resolved, directVaultRoot: resolvedVaultRoot),
                  !isSkippedAIOSTranscripts(
                      name: resolved.lastPathComponent,
                      rawPath: resolved.path,
                      resolvedPath: resolved.path
                  ),
                  !shouldSkipVocabularyEntry(name: resolved.lastPathComponent, isDirectory: true),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(resolved.path)
            else { return }
            let effectiveFocus = focused || isUnderFocusRoot(resolved.path)
            if var existing = rootByPath[resolved.path] {
                existing.focused = existing.focused || effectiveFocus
                if existing.directVaultRoot == nil {
                    existing.directVaultRoot = resolvedVaultRoot
                }
                rootByPath[resolved.path] = existing
            } else {
                rootByPath[resolved.path] = MarkdownRootEntry(
                    focused: effectiveFocus,
                    directVaultRoot: resolvedVaultRoot
                )
            }
        }

        if workspaceIsCanonical {
            for scope in folderScopes {
                guard !isCancelled() else { break }
                let expanded = DictationWordRepoFolderScope.expand(scope.path, homeDirectory: homeURL)
                markExplicitPath(expanded)
                addRoot(expanded, focused: scope.mode == .focus)
            }
            for rawPath in markdownFolders {
                guard !isCancelled() else { break }
                let expanded = DictationWordRepoFolderScope.expand(rawPath, homeDirectory: homeURL)
                markExplicitPath(expanded)
                addRoot(expanded, focused: false)
            }
            if includeObsidianVaults {
                addRoot(DictationWordRepoFolderScope.mirror(in: workspace), focused: false)
            }
        }
        if let rawVault = directObsidianVaultPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawVault.isEmpty,
           !isCancelled()
        {
            let expanded = DictationWordRepoFolderScope.expand(rawVault, homeDirectory: homeURL)
            addRoot(expanded, focused: false, directVaultRoot: expanded.standardizedFileURL)
        }
        guard !rootByPath.isEmpty else { return ([], []) }

        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey
        ]
        let keySet = Set(keys)
        let overallDeadline = Date().addingTimeInterval(7.0)
        let discoveryDeadline = Date().addingTimeInterval(4.5)
        let maxDiscoveryCandidates = 10_000
        let maxReadFiles = 4_000
        var candidates: [(url: URL, rootURL: URL, directVaultRoot: URL?, modifiedAt: Date, isFocused: Bool)] = []
        candidates.reserveCapacity(1_024)
        var seenFiles = Set<String>()
        var bestDepthByDir: [String: Int] = [:]

        func shouldVisitDir(_ path: String, depth: Int) -> Bool {
            if let previous = bestDepthByDir[path], previous <= depth {
                return false
            }
            bestDepthByDir[path] = depth
            return true
        }

        let sortedRoots = rootByPath.sorted { lhs, rhs in
            if lhs.value.focused != rhs.value.focused { return lhs.value.focused && !rhs.value.focused }
            return lhs.key < rhs.key
        }

        return withoutDatalessMaterialization {
            for (rootPath, entry) in sortedRoots {
                guard !isCancelled() else { break }
                guard Date() < discoveryDeadline, candidates.count < maxDiscoveryCandidates else { break }
                guard shouldVisitDir(rootPath, depth: 0) else { continue }
                let root = URL(fileURLWithPath: rootPath, isDirectory: true)
                autoreleasepool {
                    guard let enumerator = fm.enumerator(
                        at: root,
                        includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]
                    ) else { return }
                    let baseComponents = root.pathComponents.count

                    while !isCancelled(), let url = enumerator.nextObject() as? URL {
                        if Date() >= discoveryDeadline || candidates.count >= maxDiscoveryCandidates { break }
                        let vals = try? url.resourceValues(forKeys: keySet)
                        let name = url.lastPathComponent
                        let relDepth = url.pathComponents.count - baseComponents

                        guard vals?.isSymbolicLink == false else {
                            enumerator.skipDescendants()
                            continue
                        }

                        if vals?.isDirectory == true {
                            let dirPath = url.standardizedFileURL.path
                            if vals?.isPackage == true
                                || shouldSkipVocabularyEntry(name: name, isDirectory: true)
                                || !isAllowed(url, directVaultRoot: entry.directVaultRoot)
                                || isSkippedAIOSTranscripts(name: name, rawPath: dirPath, resolvedPath: dirPath)
                                || relDepth >= 10
                                || !shouldVisitDir(dirPath, depth: relDepth)
                            {
                                enumerator.skipDescendants()
                            }
                            continue
                        }

                        let ext = url.pathExtension.lowercased()
                        guard ext == "md" || ext == "markdown",
                              name.lowercased() != "index.md",
                              !shouldSkipVocabularyEntry(name: name, isDirectory: false),
                              isAllowed(url, directVaultRoot: entry.directVaultRoot),
                              !DictationVocabularyExtractor.isSensitiveTextOrPath(url.path)
                        else { continue }
                        let size = vals?.fileSize ?? 0
                        guard size > 0, size <= maxMarkdownFileBytes else { continue }
                        let canonicalPath = url.standardizedFileURL.path
                        guard seenFiles.insert(canonicalPath).inserted else { continue }
                        let modified = vals?.contentModificationDate ?? .distantPast
                        let focused = entry.focused || isUnderFocusRoot(canonicalPath)
                        candidates.append((url, root, entry.directVaultRoot, modified, focused))
                    }
                }
            }

            candidates.sort { lhs, rhs in
                if lhs.isFocused != rhs.isFocused { return lhs.isFocused }
                if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
                return lhs.url.path < rhs.url.path
            }

            var focusedTexts: [String] = []
            var regularTexts: [String] = []
            for item in candidates.prefix(maxReadFiles) {
                guard !isCancelled() else { break }
                guard Date() < overallDeadline else { break }
                guard let rawText = readVerifiedMarkdownUTF8(
                    fileURL: item.url,
                    rootURL: item.rootURL,
                    isAllowed: { isAllowed($0, directVaultRoot: item.directVaultRoot) },
                    isCancelled: isCancelled
                ) else { continue }
                let clipped = String(rawText.prefix(12_000))
                if item.isFocused {
                    focusedTexts.append(clipped)
                } else {
                    regularTexts.append(clipped)
                }
            }
            return (focusedTexts, regularTexts)
        }
    }

    private nonisolated static func readVerifiedMarkdownUTF8(
        fileURL: URL,
        rootURL: URL,
        isAllowed: (URL) -> Bool,
        isCancelled: () -> Bool
    ) -> String? {
        let rootPath = rootURL.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"
        guard filePath.hasPrefix(rootPrefix) else { return nil }
        let relativeComponents = filePath
            .dropFirst(rootPrefix.count)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard !relativeComponents.isEmpty,
              relativeComponents.allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".." && !DictationWordRepoFolderScope.isHiddenComponent($0)
              })
        else { return nil }

        let dirFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let leafFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC

        let rootFD = Darwin.open(rootPath, dirFlags)
        guard rootFD >= 0 else { return nil }
        defer { Darwin.close(rootFD) }

        var rootStat = stat()
        guard Darwin.fstat(rootFD, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR,
              let canonicalRootPath = canonicalPath(for: rootFD),
              canonicalRootPath == rootPath
        else { return nil }

        var currentFD = rootFD
        var ownsCurrentFD = false
        defer {
            if ownsCurrentFD { Darwin.close(currentFD) }
        }

        for component in relativeComponents.dropLast() {
            guard !isCancelled(),
                  !shouldSkipVocabularyEntry(name: component, isDirectory: true)
            else { return nil }
            let nextFD = Darwin.openat(currentFD, component, dirFlags)
            guard nextFD >= 0 else { return nil }
            if ownsCurrentFD { Darwin.close(currentFD) }
            currentFD = nextFD
            ownsCurrentFD = true

            var dirStat = stat()
            guard Darwin.fstat(currentFD, &dirStat) == 0,
                  (dirStat.st_mode & S_IFMT) == S_IFDIR,
                  dirStat.st_dev == rootStat.st_dev
            else { return nil }
        }

        guard !isCancelled() else { return nil }
        let leafName = relativeComponents[relativeComponents.count - 1]
        guard !shouldSkipVocabularyEntry(name: leafName, isDirectory: false) else { return nil }

        let fileFD = Darwin.openat(currentFD, leafName, leafFlags)
        guard fileFD >= 0 else { return nil }
        defer { Darwin.close(fileFD) }

        var fileStat = stat()
        guard Darwin.fstat(fileFD, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_dev == rootStat.st_dev,
              (fileStat.st_flags & sfDatalessFlag) == 0,
              fileStat.st_size > 0,
              fileStat.st_size <= off_t(maxMarkdownFileBytes)
        else { return nil }

        guard let canonicalFilePath = canonicalPath(for: fileFD) else { return nil }
        let canonicalRootPrefix = canonicalRootPath == "/" ? "/" : canonicalRootPath + "/"
        guard canonicalFilePath.hasPrefix(canonicalRootPrefix) else { return nil }
        let canonicalFileURL = URL(fileURLWithPath: canonicalFilePath, isDirectory: false).standardizedFileURL
        guard isAllowed(canonicalFileURL),
              !DictationVocabularyExtractor.isSensitiveTextOrPath(canonicalFilePath)
        else { return nil }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(Int(fileStat.st_size), maxMarkdownFileBytes))
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while !isCancelled() {
            let remaining = (maxMarkdownFileBytes + 1) - bytes.count
            guard remaining > 0 else { return nil }
            let count = Darwin.read(fileFD, &buffer, min(buffer.count, remaining))
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if bytes.count + count > maxMarkdownFileBytes {
                return nil
            }
            let chunk = buffer.prefix(count)
            if chunk.contains(0) {
                return nil
            }
            bytes.append(contentsOf: chunk)
        }

        guard !isCancelled(), !bytes.isEmpty,
              let rawText = String(bytes: bytes, encoding: .utf8),
              !rawText.isEmpty,
              !DictationVocabularyExtractor.isSensitiveTextOrPath(rawText)
        else { return nil }
        return rawText
    }

    private nonisolated static func canonicalPath(for fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard Darwin.fcntl(fd, F_GETPATH, &buffer) == 0,
              let nul = buffer.firstIndex(of: 0)
        else { return nil }
        let bytes = buffer[..<nul].map(UInt8.init(bitPattern:))
        guard let path = String(bytes: bytes, encoding: .utf8), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    nonisolated static func discoveryHints(
        from snapshot: FileIndexSnapshot?,
        for root: DictationSourcePolicy.ApprovedRoot,
        limit: Int = 512
    ) -> [DictationSourceScanner.DiscoveryHint] {
        guard let snapshot, limit > 0, snapshot.entryCount > snapshot.rootCount else { return [] }
        let prefix = root.resolvedPath == "/" ? "/" : root.resolvedPath + "/"
        var items: [(path: String, modifiedAt: Date?)] = []
        items.reserveCapacity(min(limit, 128))
        for idx in snapshot.rootCount..<snapshot.entryCount where !snapshot.isDirectory(idx) {
            guard !Task.isCancelled else { break }
            if items.count >= limit { break }
            let path = snapshot.path(of: idx)
            guard path.hasPrefix(prefix) else { continue }
            let modifiedAt = Date(timeIntervalSince1970: TimeInterval(snapshot.mtime[idx]))
            items.append((path: path, modifiedAt: modifiedAt))
        }
        return DictationSourceScanner.DiscoveryHint.fromHintedPaths(items, for: root, limit: limit)
    }

    // Drain while the child runs, but never retain unbounded Spotlight output or wait on a full pipe.
    private nonisolated static func boundedOutput(
        _ process: Process,
        pipe: Pipe,
        limit: Int,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) -> String? {
        let handle = pipe.fileHandleForReading
        let descriptor = handle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return nil
        }
        defer {
            try? handle.close()
            if process.isRunning {
                process.terminate()
                if exited.wait(timeout: .now() + 0.3) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        let capacity = 4 * 1_024 * 1_024
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var lines = 0
        while !isCancelled(), ContinuousClock.now < deadline, bytes.count < capacity, lines < limit {
            let count = Darwin.read(descriptor, &buffer, min(buffer.count, capacity - bytes.count))
            if count == 0 { return String(data: bytes, encoding: .utf8) }
            if count < 0 {
                guard errno == EAGAIN || errno == EINTR else { return nil }
                Thread.sleep(forTimeInterval: 0.01)
                continue
            }
            let chunk = buffer.prefix(count)
            bytes.append(contentsOf: chunk)
            lines += chunk.count(where: { $0 == 10 })
        }
        guard !isCancelled(), let end = bytes.lastIndex(of: 10) else { return nil }
        return String(data: bytes[..<end], encoding: .utf8)
    }
}
