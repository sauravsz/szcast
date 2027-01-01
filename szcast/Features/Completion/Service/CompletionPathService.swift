import Foundation

/// Safe, content-free filesystem and repo-deep completion service for `@path`, `~/`, `/`, `./`, `../`.
struct CompletionPathService: Sendable {
    typealias DirectoryLister = @Sendable (URL) throws -> [CompletionDirectoryEntry]

    let homeDirectory: URL
    let maxEntries: Int
    let maxRepoMatches: Int
    let maxCandidateDirs: Int
    let canReadProtectedFolder: @Sendable (CompletionTCCFolder) -> Bool
    private let customLister: DirectoryLister?

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        maxEntries: Int = 500,
        maxRepoMatches: Int = 50,
        maxCandidateDirs: Int = 64,
        canReadProtectedFolder: @escaping @Sendable (CompletionTCCFolder) -> Bool = { _ in false },
        directoryLister: DirectoryLister? = nil
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.maxEntries = max(1, maxEntries)
        self.maxRepoMatches = max(1, maxRepoMatches)
        self.maxCandidateDirs = max(1, maxCandidateDirs)
        self.canReadProtectedFolder = canReadProtectedFolder
        self.customLister = directoryLister
    }

    /// Asynchronously lists matching path entries off the main actor.
    func complete(
        rawPath: String,
        currentWorkingDirectory: URL?,
        projectRoot: URL?,
        repoFiles: [String],
        caseSensitive: Bool = false
    ) async -> [CompletionItem] {
        let snapshot = self
        return await Task.detached(priority: .userInitiated) {
            snapshot.completeSync(
                rawPath: rawPath,
                currentWorkingDirectory: currentWorkingDirectory,
                projectRoot: projectRoot,
                repoFiles: repoFiles,
                caseSensitive: caseSensitive)
        }.value
    }

    /// Synchronously lists matching path entries without reading any file contents.
    func completeSync(
        rawPath: String,
        currentWorkingDirectory: URL?,
        projectRoot: URL?,
        repoFiles: [String],
        caseSensitive: Bool = false
    ) -> [CompletionItem] {
        guard let query = CompletionPathQuery.parse(rawPath) else { return [] }
        if query.requiresWorkingDirectory && currentWorkingDirectory == nil {
            return [CompletionPathMatcher.missingCWDItem(prefix: query.prefix)]
        }

        let lister = customLister ?? Self.defaultListDirectory
        let resolution = CompletionPathMatcher.resolveDirectoryPaths(
            query: query,
            homeDirectory: homeDirectory,
            currentWorkingDirectory: currentWorkingDirectory,
            listDirectory: lister,
            canReadProtectedFolder: canReadProtectedFolder,
            caseSensitive: caseSensitive,
            maxCandidateDirs: maxCandidateDirs,
            maxEntries: maxEntries)

        var items: [CompletionItem] = []
        var seenPaths: Set<String> = []

        if resolution.entries.isEmpty {
            if let blocked = resolution.blockedFolder {
                return [CompletionPathMatcher.permissionItem(for: blocked)]
            }
            if let deniedPath = resolution.permissionDeniedPath {
                return [CompletionPathMatcher.accessDeniedItem(forPath: deniedPath)]
            }
        }

        for entry in resolution.entries {
            let dedupKey = Self.canonicalPath(URL(fileURLWithPath: entry.absolutePath))
            if seenPaths.insert(dedupKey).inserted {
                items.append(CompletionPathMatcher.pathItem(from: entry))
            }
        }

        // Add repo-deep last-segment matches when searching inside an active repository root.
        if let projectRoot,
            !query.partialSegment.isEmpty,
            !repoFiles.isEmpty,
            items.count < maxEntries
        {
            let normalizedRoot = Self.canonicalPath(projectRoot)
            let rootPrefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
            var repoMatches: [CompletionPathEntry] = []

            let resolvedPairs = computeResolvedBasePairs(
                query: query,
                currentWorkingDirectory: currentWorkingDirectory,
                resolvedDirectories: resolution.resolvedDirectories)

            for pair in resolvedPairs {
                let normDir = Self.canonicalPath(pair.url)
                let subdir: String
                if normDir == normalizedRoot {
                    subdir = ""
                } else if normDir.hasPrefix(rootPrefix) {
                    subdir = String(normDir.dropFirst(rootPrefix.count))
                } else {
                    continue
                }

                let matches = CompletionPathMatcher.matchRepoDeepPaths(
                    relativePaths: repoFiles,
                    pattern: query.partialSegment,
                    displayPrefix: query.prefix,
                    baseDisplaySegments: pair.displaySegments,
                    repoRootPath: normalizedRoot,
                    scopedSubdirectory: subdir,
                    caseSensitive: caseSensitive,
                    limit: maxRepoMatches)
                repoMatches.append(contentsOf: matches)
                if repoMatches.count >= maxRepoMatches { break }
            }

            for entry in repoMatches.prefix(maxRepoMatches) {
                let dedupKey = Self.canonicalPath(URL(fileURLWithPath: entry.absolutePath))
                guard seenPaths.insert(dedupKey).inserted else { continue }
                items.append(CompletionPathMatcher.pathItem(from: entry))
                if items.count >= maxEntries { break }
            }
        }

        return items
    }

    private static func canonicalPath(_ url: URL) -> String {
        CompletionPathMatcher.normalizeLexicalPath(url.resolvingSymlinksInPath().path)
    }

    private func computeResolvedBasePairs(
        query: CompletionPathQuery,
        currentWorkingDirectory: URL?,
        resolvedDirectories: [URL]
    ) -> [(url: URL, displaySegments: [String])] {
        guard let base = query.baseRoot(
            homeDirectory: homeDirectory,
            currentWorkingDirectory: currentWorkingDirectory)
        else { return [] }
        let basePath = Self.canonicalPath(base)
        let basePrefix = basePath == "/" ? "/" : basePath + "/"

        return resolvedDirectories.map { dirURL in
            let dirPath = Self.canonicalPath(dirURL)
            if dirPath == basePath {
                return (dirURL, [])
            }
            if dirPath.hasPrefix(basePrefix) {
                let rel = String(dirPath.dropFirst(basePrefix.count))
                return (dirURL, rel.split(separator: "/").map(String.init))
            }
            return (dirURL, query.directorySegments)
        }
    }

    private static func defaultListDirectory(_ url: URL) throws -> [CompletionDirectoryEntry] {
        let fm = FileManager.default
        let childURLs: [URL]
        do {
            childURLs = try fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [])
        } catch let error as NSError {
            if isPermissionError(error) {
                throw CompletionPathMatcher.DirectoryListError.permissionDenied
            }
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                throw CompletionPathMatcher.DirectoryListError.notFound
            }
            if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                throw CompletionPathMatcher.DirectoryListError.notFound
            }
            throw CompletionPathMatcher.DirectoryListError.other(error.localizedDescription)
        }

        var entries: [CompletionDirectoryEntry] = []
        entries.reserveCapacity(childURLs.count)
        for childURL in childURLs {
            let name = childURL.lastPathComponent
            let values = try? childURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDir: Bool
            if values?.isSymbolicLink == true {
                var dirFlag: ObjCBool = false
                isDir = fm.fileExists(atPath: childURL.path, isDirectory: &dirFlag) && dirFlag.boolValue
            } else {
                isDir = values?.isDirectory == true
            }
            entries.append(
                CompletionDirectoryEntry(
                    name: name,
                    isDirectory: isDir))
        }
        return entries
    }

    private static func isPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }
}
