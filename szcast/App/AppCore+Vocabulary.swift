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
              markdownFolders == settings.dictationWordRepoMarkdownFolders else {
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

    private nonisolated static func shouldSkipVocabularyEntry(name: String, isDirectory: Bool) -> Bool {
        guard !name.isEmpty, !name.hasPrefix(".") else { return true }
        let lower = name.lowercased()
        if lower == "accounts.json" ||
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
        guard aiosStdPath == aiosResolvedPath else { return ([], []) }
        func allowed(_ url: URL) -> Bool {
            DictationWordRepoFolderScope.allowsMarkdown(url, in: workspace, includeMirror: includeObsidianVaults)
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
            if allowed(std) { explicitMarkdownPaths.insert(std.path) }
        }

        var rootByPath: [String: Bool] = [:]
        func addRoot(_ url: URL, focused: Bool) {
            guard allowed(url) else { return }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path == url.standardizedFileURL.path, allowed(resolved),
                  fm.fileExists(atPath: resolved.path),
                  !shouldSkipVocabularyEntry(name: resolved.lastPathComponent, isDirectory: true),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(resolved.path)
            else { return }
            let effectiveFocus = focused || isUnderFocusRoot(resolved.path)
            rootByPath[resolved.path] = (rootByPath[resolved.path] ?? false) || effectiveFocus
        }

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
        guard !rootByPath.isEmpty else { return ([], []) }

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

        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey
        ]
        let keySet = Set(keys)
        let overallDeadline = Date().addingTimeInterval(7.0)
        let discoveryDeadline = Date().addingTimeInterval(4.5)
        let maxDiscoveryCandidates = 10_000
        let maxReadFiles = 4_000
        var candidates: [(url: URL, modifiedAt: Date, isFocused: Bool)] = []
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
            if lhs.value != rhs.value { return lhs.value && !rhs.value }
            return lhs.key < rhs.key
        }

        return withoutDatalessMaterialization {
            for (rootPath, rootFocused) in sortedRoots {
                guard !Task.isCancelled else { break }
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
                                || !allowed(url)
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
                              !DictationVocabularyExtractor.isSensitiveTextOrPath(url.path)
                        else { continue }
                        let size = vals?.fileSize ?? 0
                        guard size > 0, size <= 262_144 else { continue }
                        let canonicalPath = url.standardizedFileURL.path
                        guard seenFiles.insert(canonicalPath).inserted else { continue }
                        let modified = vals?.contentModificationDate ?? .distantPast
                        let focused = rootFocused || isUnderFocusRoot(canonicalPath)
                        candidates.append((url, modified, focused))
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
                guard allowed(item.url), item.url.resolvingSymlinksInPath().standardizedFileURL.path == item.url.path,
                      let data = try? Data(contentsOf: item.url, options: [.uncached]),
                      let rawText = String(data: data, encoding: .utf8),
                      !rawText.isEmpty, !DictationVocabularyExtractor.isSensitiveTextOrPath(rawText)
                else { continue }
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
