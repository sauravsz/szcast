import Foundation

/// Output produced by scanning a project root and global skill folders.
struct CompletionProjectScanResult: Equatable, Sendable {
    let items: [CompletionItem]
    let repoFiles: [String]
    let scannedSources: Set<CompletionSourceID>
}

/// Scans project metadata and global skills while strictly skipping disabled providers.
struct CompletionProjectScanner: Sendable {
    static let defaultMaxBranchAgeDays = 90
    static let maxPackageJSONBytes = 262_144
    static let maxTaskFileBytes = 131_072
    static let maxSkillFrontmatterBytes = 8_192
    static let maxGitOutputBytes = 2_097_152
    static let maxRepoFiles = 5_000
    static let maxFileItems = 500
    static let maxFolderItems = 250
    static let maxGitBranches = 500
    static let maxGitTags = 200
    static let maxNonGitDepth = 6
    static let maxNonGitFiles = 5_000

    private static let ignoredWalkDirs: Set<String> = [
        ".git", "node_modules", ".build", "DerivedData", "Pods", "dist", "target", ".swiftpm",
        ".venv", "venv", "__pycache__", ".next", ".nuxt", ".cache", "build", "coverage",
        ".turbo", ".pytest_cache", "vendor", ".gradle"
    ]
    private static let allowedDotDirs: Set<String> = [
        ".claude", ".codex", ".agents", ".github", ".cursor", ".opencode", ".gemini"
    ]
    private static let skillFolderRelatives: [String] = [
        ".claude/skills",
        ".codex/skills",
        ".agents/skills",
        ".cursor/skills",
        ".opencode/skills",
        ".gemini/skills"
    ]
    private static let docFileNames: Set<String> = [
        "claude.md", "agents.md", "readme.md"
    ]
    private static let makeFileNames = ["Makefile", "makefile", "GNUmakefile"]
    private static let justFileNames = ["Justfile", "justfile"]
    private static let taskFileNames = [
        "Taskfile.yml", "Taskfile.yaml", "taskfile.yml", "taskfile.yaml", "Taskfile"
    ]

    let homeDirectory: URL
    let skillInsertionMode: CompletionSkillInsertionMode
    let gitTimeout: TimeInterval
    let now: @Sendable () -> Date

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        skillInsertionMode: CompletionSkillInsertionMode = .path,
        gitTimeout: TimeInterval = 1.2,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.skillInsertionMode = skillInsertionMode
        self.gitTimeout = min(max(gitTimeout, 0.2), 3.0)
        self.now = now
    }

    /// Scans enabled sources for `projectRoot` (plus global skills even when `projectRoot` is nil).
    func scan(
        projectRoot: URL?,
        config: CompletionResolvedConfig = .default,
        allowedSources: Set<CompletionSourceID>? = nil
    ) async -> CompletionProjectScanResult {
        let home = homeDirectory
        let insertionMode = skillInsertionMode
        let timeout = gitTimeout
        let currentDate = now()

        return await Task.detached(priority: .userInitiated) {
            await Self.performScan(
                projectRoot: projectRoot?.standardizedFileURL,
                homeDirectory: home,
                config: config,
                allowedSources: allowedSources,
                skillInsertionMode: insertionMode,
                gitTimeout: timeout,
                now: currentDate)
        }.value
    }

    private static func performScan(
        projectRoot: URL?,
        homeDirectory: URL,
        config: CompletionResolvedConfig,
        allowedSources: Set<CompletionSourceID>?,
        skillInsertionMode: CompletionSkillInsertionMode,
        gitTimeout: TimeInterval,
        now: Date
    ) async -> CompletionProjectScanResult {
        func isEnabled(_ source: CompletionSourceID) -> Bool {
            allowedSources?.contains(source) ?? true
        }

        if let allowedSources, allowedSources.isEmpty {
            return CompletionProjectScanResult(items: [], repoFiles: [], scannedSources: [])
        }

        let fileMode = config.fileInsertionMode ?? .relative
        var items: [CompletionItem] = []
        var repoFiles: [String] = []
        var scannedSources: Set<CompletionSourceID> = []

        if isEnabled(.skills) {
            scannedSources.insert(.skills)
            let skillItems = scanSkills(
                projectRoot: projectRoot,
                homeDirectory: homeDirectory,
                insertionMode: skillInsertionMode)
            items.append(contentsOf: skillItems)
        }

        guard let projectRoot else {
            return CompletionProjectScanResult(
                items: items,
                repoFiles: [],
                scannedSources: scannedSources)
        }

        let isGitRepo = hasEnclosingGitRoot(startingAt: projectRoot)

        let wantFiles = isEnabled(.files)
        let wantRepoFilesForPath = isEnabled(.path)
        let wantGitAggregate = isEnabled(.git)
        let wantBranch = wantGitAggregate || isEnabled(.branch)
        let wantTag = wantGitAggregate || isEnabled(.tag)
        let wantRemote = wantGitAggregate || isEnabled(.remote)
        let runFiles = wantFiles || wantRepoFilesForPath
        let runGit = isGitRepo && (wantBranch || wantTag || wantRemote)

        if wantFiles { scannedSources.insert(.files) }
        if runGit {
            if wantGitAggregate { scannedSources.insert(.git) }
            if wantBranch { scannedSources.insert(.branch) }
            if wantTag { scannedSources.insert(.tag) }
            if wantRemote { scannedSources.insert(.remote) }
        }

        let maxAgeDays = max(0, config.maxBranchAgeDays ?? defaultMaxBranchAgeDays)

        async let fileScanTask: (items: [CompletionItem], repoFiles: [String]) = runFiles
            ? scanFiles(
                projectRoot: projectRoot,
                isGitRepo: isGitRepo,
                includePaths: config.includePaths ?? [],
                insertionMode: fileMode,
                emitItems: wantFiles,
                timeout: gitTimeout)
            : ([], [])

        async let gitItemsTask: [CompletionItem] = runGit
            ? scanGit(
                projectRoot: projectRoot,
                includeBranches: wantBranch,
                includeTags: wantTag,
                includeRemotes: wantRemote,
                maxBranchAgeDays: maxAgeDays,
                timeout: gitTimeout,
                now: now)
            : []

        let (fileScan, gitItems) = await (fileScanTask, gitItemsTask)
        repoFiles = fileScan.repoFiles
        if wantFiles {
            items.append(contentsOf: fileScan.items)
        }
        items.append(contentsOf: gitItems)

        if isEnabled(.npm) {
            scannedSources.insert(.npm)
            items.append(contentsOf: scanNPMScripts(projectRoot: projectRoot))
        }

        if isEnabled(.make) {
            scannedSources.insert(.make)
            items.append(contentsOf: scanMakeTargets(projectRoot: projectRoot))
        }

        if isEnabled(.docs) {
            scannedSources.insert(.docs)
            items.append(contentsOf: scanDocs(projectRoot: projectRoot, insertionMode: fileMode))
        }

        return CompletionProjectScanResult(
            items: items,
            repoFiles: repoFiles,
            scannedSources: scannedSources)
    }

    // MARK: - Files (@file)

    private static func hasEnclosingGitRoot(startingAt projectRoot: URL) -> Bool {
        let fm = FileManager.default
        var current = projectRoot.resolvingSymlinksInPath().standardizedFileURL.path
        while true {
            let candidate = (current as NSString).appendingPathComponent(".git")
            if fm.fileExists(atPath: candidate) {
                return true
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == current {
                return false
            }
            current = parent
        }
    }

    private static func scanFiles(
        projectRoot: URL,
        isGitRepo: Bool,
        includePaths: [String],
        insertionMode: CompletionFileInsertionMode,
        emitItems: Bool,
        timeout: TimeInterval
    ) async -> (items: [CompletionItem], repoFiles: [String]) {
        var collectedPaths: [String] = []
        var modifiedSet: Set<String> = []
        var recentRank: [String: Int] = [:]
        var nonGitDirs: [String] = []

        if isGitRepo, let gitURL = CompletionSubprocess.findExecutable(named: "git") {
            async let lsTask = CompletionSubprocess.run(
                executableURL: gitURL,
                arguments: ["ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                currentDirectoryURL: projectRoot,
                timeout: timeout,
                maxOutputBytes: maxGitOutputBytes)
            async let statusTask: CompletionSubprocess.Output? = emitItems
                ? CompletionSubprocess.run(
                    executableURL: gitURL,
                    arguments: ["status", "--porcelain", "-z", "-uall"],
                    currentDirectoryURL: projectRoot,
                    timeout: min(timeout, 0.8),
                    maxOutputBytes: 524_288)
                : nil
            async let logTask: CompletionSubprocess.Output? = emitItems
                ? CompletionSubprocess.run(
                    executableURL: gitURL,
                    arguments: ["log", "-n", "200", "--name-only", "--pretty=format:", "-z"],
                    currentDirectoryURL: projectRoot,
                    timeout: min(timeout, 0.8),
                    maxOutputBytes: 524_288)
                : nil

            let (lsOutput, statusOutput, logOutput) = await (lsTask, statusTask, logTask)
            if let lsOutput, lsOutput.succeeded {
                collectedPaths = splitNULStrings(lsOutput.stdout, limit: maxRepoFiles)
            } else {
                let walk = walkNonGitEntries(root: projectRoot)
                collectedPaths = walk.files
                nonGitDirs = walk.dirs
            }
            if let statusOutput, statusOutput.succeeded {
                modifiedSet = parseGitPorcelainPaths(statusOutput.stdout)
            }
            if let logOutput, logOutput.succeeded {
                let logPaths = splitNULStrings(logOutput.stdout, limit: 4_000)
                for path in logPaths where !path.isEmpty {
                    let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/\n\r"))
                    if !clean.isEmpty && recentRank[clean] == nil {
                        recentRank[clean] = recentRank.count
                    }
                }
            }
        } else {
            let walk = walkNonGitEntries(root: projectRoot)
            collectedPaths = walk.files
            nonGitDirs = walk.dirs
        }

        var dedupedRepoFiles: [String] = []
        var seenFiles: Set<String> = []
        var explicitIncludeDirs: [String] = []
        var seenFolders: Set<String> = []
        let fm = FileManager.default

        func recordParentFolders(of relPath: String) {
            var current = (relPath as NSString).deletingLastPathComponent
            while !current.isEmpty && current != "." && current != "/" {
                if !CompletionPathMatcher.isSensitivePath(current) && seenFolders.insert(current).inserted {
                    // Tracked in seenFolders; collected later in sorted order.
                }
                current = (current as NSString).deletingLastPathComponent
            }
        }

        // Always admit explicit include_paths first so large repos never drop configured entries.
        for rawPath in includePaths {
            let clean = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !clean.isEmpty, clean != ".", !CompletionPathMatcher.isSensitivePath(clean) else { continue }
            var isDir: ObjCBool = false
            let abs = projectRoot.appendingPathComponent(clean)
            if fm.fileExists(atPath: abs.path, isDirectory: &isDir), isDir.boolValue {
                if seenFolders.insert(clean).inserted {
                    explicitIncludeDirs.append(clean)
                }
            } else if seenFiles.insert(clean).inserted {
                dedupedRepoFiles.append(clean)
                recordParentFolders(of: clean)
            }
        }

        for rawPath in collectedPaths {
            let clean = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !clean.isEmpty, clean != ".", !CompletionPathMatcher.isSensitivePath(clean) else { continue }
            if seenFiles.insert(clean).inserted {
                dedupedRepoFiles.append(clean)
                if emitItems {
                    recordParentFolders(of: clean)
                }
            }
            if dedupedRepoFiles.count >= maxRepoFiles { break }
        }

        for dir in nonGitDirs {
            let clean = dir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !clean.isEmpty, clean != ".", !CompletionPathMatcher.isSensitivePath(clean) else { continue }
            seenFolders.insert(clean)
        }

        guard emitItems else {
            return ([], dedupedRepoFiles)
        }

        let orderedFiles = dedupedRepoFiles.sorted { lhs, rhs in
            let lMod = modifiedSet.contains(lhs)
            let rMod = modifiedSet.contains(rhs)
            if lMod != rMod { return lMod }
            let lRec = recentRank[lhs]
            let rRec = recentRank[rhs]
            if let lRec, let rRec, lRec != rRec { return lRec < rRec }
            if (lRec != nil) != (rRec != nil) { return lRec != nil }
            let cmp = lhs.localizedCaseInsensitiveCompare(rhs)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs < rhs
        }

        var items: [CompletionItem] = []
        items.reserveCapacity(min(orderedFiles.count, maxFileItems) + min(seenFolders.count, maxFolderItems))
        let explicitSet = Set(
            includePaths.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) })

        for relPath in orderedFiles {
            guard items.count < maxFileItems else { break }
            let absURL = projectRoot.appendingPathComponent(relPath)
            let exists = fm.fileExists(atPath: absURL.path)
            // Skip deleted tracked files unless explicitly configured via include_paths.
            if !exists && !explicitSet.contains(relPath) {
                continue
            }
            let isModified = modifiedSet.contains(relPath)
            let isRecent = recentRank[relPath] != nil
            let expansion = formatInsertedFilePath(
                relPath: relPath,
                projectRoot: projectRoot,
                mode: insertionMode)
            let fileName = (relPath as NSString).lastPathComponent
            let desc = isModified
                ? "Modified file"
                : (isRecent ? "Recently changed file" : (exists ? relPath : "Included path"))
            items.append(
                CompletionItem(
                    id: "file:\(relPath)",
                    source: .files,
                    kind: .text,
                    key: fileName,
                    label: relPath,
                    expansion: expansion,
                    description: desc,
                    detail: absURL.path,
                    badge: "FILE",
                    filePath: absURL.path))
        }

        // Emit unique project folders so @file and Files browser include folder completions too.
        let orderedFolders = (explicitIncludeDirs + seenFolders.filter { !explicitIncludeDirs.contains($0) })
            .sorted { lhs, rhs in
                let lExp = explicitIncludeDirs.contains(lhs)
                let rExp = explicitIncludeDirs.contains(rhs)
                if lExp != rExp { return lExp }
                let lDepth = lhs.split(separator: "/").count
                let rDepth = rhs.split(separator: "/").count
                if lDepth != rDepth { return lDepth < rDepth }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
        for relDir in orderedFolders.prefix(maxFolderItems) {
            let absURL = projectRoot.appendingPathComponent(relDir, isDirectory: true)
            let display = relDir.hasSuffix("/") ? relDir : "\(relDir)/"
            let expansion = formatInsertedFilePath(
                relPath: display,
                projectRoot: projectRoot,
                mode: insertionMode)
            let folderName = (relDir as NSString).lastPathComponent
            items.append(
                CompletionItem(
                    id: "dir:\(relDir)",
                    source: .files,
                    kind: .text,
                    key: folderName,
                    label: display,
                    expansion: expansion,
                    description: "Project folder",
                    detail: absURL.path,
                    badge: "DIR",
                    filePath: absURL.path))
        }

        return (items, dedupedRepoFiles)
    }

    private static func formatInsertedFilePath(
        relPath: String,
        projectRoot: URL,
        mode: CompletionFileInsertionMode
    ) -> String {
        switch mode {
        case .relative:
            relPath
        case .absolute:
            projectRoot.appendingPathComponent(relPath).path
        case .atRelative:
            "@\(relPath)"
        }
    }

    private static func walkNonGitEntries(root: URL) -> (files: [String], dirs: [String]) {
        let fm = FileManager.default
        let rootPath = CompletionConfig.defaultResolveSymlinks(root.path)
        let rootReal = URL(fileURLWithPath: rootPath, isDirectory: true)
        var filesWithMTime: [(path: String, mtime: Date)] = []
        var dirs: [String] = []
        var visitedDirs: Set<String> = [rootPath]
        var queue: [(url: URL, rel: String, depth: Int)] = [(rootReal, "", 0)]
        var cursor = 0

        while cursor < queue.count, filesWithMTime.count < maxNonGitFiles {
            let current = queue[cursor]
            cursor += 1
            guard current.depth <= maxNonGitDepth else { continue }
            guard let childURLs = try? fm.contentsOfDirectory(
                at: current.url,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [])
            else { continue }

            for child in childURLs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = child.lastPathComponent
                if ignoredWalkDirs.contains(name) {
                    continue
                }
                if name.hasPrefix(".") && !allowedDotDirs.contains(name) {
                    continue
                }
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                var isDir = values?.isDirectory == true
                if values == nil {
                    var flag: ObjCBool = false
                    guard fm.fileExists(atPath: child.path, isDirectory: &flag) else { continue }
                    isDir = flag.boolValue
                }
                // Build relative path directly from traversal state so /var vs /private/var never drops prefixes.
                let rel = current.rel.isEmpty ? name : "\(current.rel)/\(name)"
                if CompletionPathMatcher.isSensitivePath(rel) {
                    continue
                }
                if isDir {
                    let real = CompletionConfig.defaultResolveSymlinks(child.path)
                    guard visitedDirs.insert(real).inserted else { continue }
                    if dirs.count < maxFolderItems * 2 {
                        dirs.append(rel)
                    }
                    if current.depth < maxNonGitDepth {
                        queue.append((child, rel, current.depth + 1))
                    }
                } else {
                    filesWithMTime.append((rel, values?.contentModificationDate ?? .distantPast))
                    if filesWithMTime.count >= maxNonGitFiles { break }
                }
            }
        }
        filesWithMTime.sort { lhs, rhs in
            if lhs.mtime != rhs.mtime { return lhs.mtime > rhs.mtime }
            return lhs.path.localizedCaseInsensitiveCompare(rhs.path) == .orderedAscending
        }
        return (filesWithMTime.map(\.path), dirs)
    }

    private static func splitNULStrings(_ data: Data, limit: Int) -> [String] {
        guard !data.isEmpty, limit > 0 else { return [] }
        var out: [String] = []
        var start = data.startIndex
        while start < data.endIndex && out.count < limit {
            guard let nulIndex = data[start...].firstIndex(of: 0) else {
                let tail = String(data: data[start...], encoding: .utf8) ?? ""
                if !tail.isEmpty { out.append(tail) }
                break
            }
            if nulIndex > start {
                let segment = String(data: data[start..<nulIndex], encoding: .utf8) ?? ""
                if !segment.isEmpty { out.append(segment) }
            }
            start = data.index(after: nulIndex)
        }
        return out
    }

    private static func parseGitPorcelainPaths(_ data: Data) -> Set<String> {
        let entries = splitNULStrings(data, limit: maxRepoFiles)
        var modified: Set<String> = []
        var idx = 0
        while idx < entries.count {
            let entry = entries[idx]
            guard entry.count >= 4 else {
                idx += 1
                continue
            }
            let status = String(entry.prefix(2))
            let pathPart = String(entry.dropFirst(3))
            if !pathPart.isEmpty {
                modified.insert(pathPart)
            }
            // Renames/copies emit an extra old-path entry in `-z` format.
            if status.contains("R") || status.contains("C") {
                idx += 2
            } else {
                idx += 1
            }
        }
        return modified
    }

    // MARK: - Git (@git, @branch, @tag, @remote)

    private static func scanGit(
        projectRoot: URL,
        includeBranches: Bool,
        includeTags: Bool,
        includeRemotes: Bool,
        maxBranchAgeDays: Int,
        timeout: TimeInterval,
        now: Date
    ) async -> [CompletionItem] {
        guard let gitURL = CompletionSubprocess.findExecutable(named: "git") else { return [] }
        var items: [CompletionItem] = []

        if includeBranches,
            let output = await CompletionSubprocess.run(
                executableURL: gitURL,
                arguments: [
                    "for-each-ref",
                    "--sort=-committerdate",
                    "--format=%(refname)\t%(refname:short)\t%(committerdate:unix)\t%(HEAD)",
                    "refs/heads",
                    "refs/remotes"
                ],
                currentDirectoryURL: projectRoot,
                timeout: timeout,
                maxOutputBytes: maxGitOutputBytes),
            output.succeeded
        {
            let clampedAge = max(0, maxBranchAgeDays)
            let cutoff: TimeInterval? = clampedAge == 0
                ? nil
                : now.timeIntervalSince1970 - TimeInterval(clampedAge) * 86_400
            var seenBranches: Set<String> = []
            var headItems: [CompletionItem] = []
            var otherItems: [CompletionItem] = []
            for line in output.stdoutString.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2 else { continue }
                let fullRef = parts[0]
                let branchName = parts[1]
                guard !branchName.isEmpty,
                    !branchName.hasSuffix("/HEAD"),
                    seenBranches.insert(branchName).inserted
                else { continue }
                let epoch = parts.count > 2 ? TimeInterval(parts[2]) : nil
                let isHead = parts.count > 3 && parts[3].trimmingCharacters(in: .whitespaces) == "*"
                if let cutoff {
                    guard let epoch, epoch >= cutoff else { continue }
                }
                let isRemote = fullRef.hasPrefix("refs/remotes/")
                let desc = isHead ? "Current branch" : (isRemote ? "Remote branch" : "Git branch")
                let item = CompletionItem(
                    id: "git:branch:\(branchName)",
                    source: .branch,
                    kind: .text,
                    key: branchName,
                    label: branchName,
                    expansion: branchName,
                    description: desc,
                    detail: branchName,
                    badge: "BR")
                if isHead {
                    headItems.append(item)
                } else {
                    otherItems.append(item)
                }
                if headItems.count + otherItems.count >= maxGitBranches {
                    break
                }
            }
            items.append(contentsOf: headItems)
            items.append(contentsOf: otherItems)
        }

        if includeTags,
            let output = await CompletionSubprocess.run(
                executableURL: gitURL,
                arguments: ["tag", "--list", "--sort=-creatordate"],
                currentDirectoryURL: projectRoot,
                timeout: timeout,
                maxOutputBytes: maxGitOutputBytes),
            output.succeeded
        {
            for tagLine in output.stdoutString.split(whereSeparator: \.isNewline).prefix(maxGitTags) {
                let tag = String(tagLine).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty else { continue }
                items.append(
                    CompletionItem(
                        id: "git:tag:\(tag)",
                        source: .tag,
                        kind: .text,
                        key: tag,
                        label: tag,
                        expansion: tag,
                        description: "Git tag",
                        detail: tag,
                        badge: "TAG"))
            }
        }

        if includeRemotes,
            let output = await CompletionSubprocess.run(
                executableURL: gitURL,
                arguments: ["remote", "-v"],
                currentDirectoryURL: projectRoot,
                timeout: timeout,
                maxOutputBytes: 262_144),
            output.succeeded
        {
            var seenRemotes: Set<String> = []
            for line in output.stdoutString.split(whereSeparator: \.isNewline) {
                let fields = line.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\t" || $0 == " " })
                guard let nameSub = fields.first else { continue }
                let name = String(nameSub)
                guard seenRemotes.insert(name).inserted else { continue }
                let remoteURL = fields.count > 1 ? String(fields[1]) : "Git remote"
                items.append(
                    CompletionItem(
                        id: "git:remote:\(name)",
                        source: .remote,
                        kind: .text,
                        key: name,
                        label: name,
                        expansion: name,
                        description: remoteURL,
                        detail: "\(name) — \(remoteURL)",
                        badge: "REM"))
            }
        }

        return items
    }

    // MARK: - npm (@npm)

    private static func scanNPMScripts(projectRoot: URL) -> [CompletionItem] {
        let pkgURL = projectRoot.appendingPathComponent("package.json")
        guard let data = readBoundedFile(at: pkgURL, maxBytes: maxPackageJSONBytes),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let scripts = object["scripts"] as? [String: Any]
        else { return [] }

        var items: [CompletionItem] = []
        for key in scripts.keys.sorted() {
            guard let command = scripts[key] as? String else { continue }
            items.append(
                CompletionItem(
                    id: "npm:\(key)",
                    source: .npm,
                    kind: .text,
                    key: key,
                    label: key,
                    expansion: "npm run \(key)",
                    description: command,
                    detail: "npm run \(key)\n\(command)",
                    badge: "NPM"))
        }
        return items
    }

    // MARK: - Make / Just / Task (@make)

    private static func scanMakeTargets(projectRoot: URL) -> [CompletionItem] {
        var items: [CompletionItem] = []
        let fm = FileManager.default

        for name in makeFileNames {
            let url = projectRoot.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path),
                let content = readBoundedUTF8(at: url, maxBytes: maxTaskFileBytes)
            else { continue }
            for target in parseMakefileTargets(content) {
                items.append(
                    CompletionItem(
                        id: "make:makefile:\(target.name)",
                        source: .make,
                        kind: .text,
                        key: target.name,
                        label: target.name,
                        expansion: "make \(target.name)",
                        description: target.description ?? "\(name) target",
                        detail: "make \(target.name)\(target.description.map { "\n\($0)" } ?? "")",
                        badge: "MAKE",
                        filePath: url.path))
            }
            break
        }

        for name in justFileNames {
            let url = projectRoot.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path),
                let content = readBoundedUTF8(at: url, maxBytes: maxTaskFileBytes)
            else { continue }
            for target in parseJustfileTargets(content) {
                items.append(
                    CompletionItem(
                        id: "make:justfile:\(target.name)",
                        source: .make,
                        kind: .text,
                        key: target.name,
                        label: target.name,
                        expansion: "just \(target.name)",
                        description: target.description ?? "\(name) recipe",
                        detail: "just \(target.name)\(target.description.map { "\n\($0)" } ?? "")",
                        badge: "JUST",
                        filePath: url.path))
            }
            break
        }

        for name in taskFileNames {
            let url = projectRoot.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path),
                let content = readBoundedUTF8(at: url, maxBytes: maxTaskFileBytes)
            else { continue }
            for target in parseTaskfileTargets(content) {
                items.append(
                    CompletionItem(
                        id: "make:taskfile:\(target.name)",
                        source: .make,
                        kind: .text,
                        key: target.name,
                        label: target.name,
                        expansion: "task \(target.name)",
                        description: target.description ?? "\(name) task",
                        detail: "task \(target.name)\(target.description.map { "\n\($0)" } ?? "")",
                        badge: "TASK",
                        filePath: url.path))
            }
            break
        }

        return items
    }

    struct ParsedTarget: Equatable, Sendable {
        let name: String
        let description: String?
    }

    static func parseMakefileTargets(_ content: String) -> [ParsedTarget] {
        var results: [ParsedTarget] = []
        var seen: Set<String> = []
        var pendingComment: String?

        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("\t") || line.isEmpty {
                pendingComment = nil
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                pendingComment = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                continue
            }
            guard !line.hasPrefix(" ") else {
                pendingComment = nil
                continue
            }
            guard let colonIdx = line.firstIndex(of: ":") else {
                pendingComment = nil
                continue
            }
            let afterColon = line[line.index(after: colonIdx)...]
            if afterColon.hasPrefix("=") || afterColon.hasPrefix(":") {
                pendingComment = nil
                continue
            }
            let targetPart = line[..<colonIdx].trimmingCharacters(in: .whitespaces)
            guard !targetPart.isEmpty,
                !targetPart.contains("="),
                !targetPart.contains(" "),
                !targetPart.hasPrefix("."),
                !targetPart.contains("$"),
                !targetPart.contains("%"),
                seen.insert(targetPart).inserted
            else {
                pendingComment = nil
                continue
            }

            let inlineDesc: String?
            if let hashRange = afterColon.range(of: "##") {
                let desc = afterColon[hashRange.upperBound...].trimmingCharacters(in: .whitespaces)
                inlineDesc = desc.isEmpty ? nil : desc
            } else {
                inlineDesc = pendingComment
            }
            results.append(ParsedTarget(name: targetPart, description: inlineDesc))
            pendingComment = nil
        }
        return results
    }

    static func parseJustfileTargets(_ content: String) -> [ParsedTarget] {
        var results: [ParsedTarget] = []
        var seen: Set<String> = []
        var pendingComment: String?
        let reservedPrefixes = ["set ", "alias ", "export ", "import ", "mod ", "if "]

        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.isEmpty || line.hasPrefix(" ") || line.hasPrefix("\t") {
                if line.isEmpty { pendingComment = nil }
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                pendingComment = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                continue
            }
            if reservedPrefixes.contains(where: { trimmed.hasPrefix($0) }) || trimmed.contains(":=") {
                pendingComment = nil
                continue
            }
            let candidateLine = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
            guard let colonIdx = candidateLine.firstIndex(of: ":") else {
                pendingComment = nil
                continue
            }
            let afterColon = candidateLine[candidateLine.index(after: colonIdx)...]
            guard !afterColon.hasPrefix("=") else {
                pendingComment = nil
                continue
            }
            let header = candidateLine[..<colonIdx].trimmingCharacters(in: .whitespaces)
            guard let nameSub = header.split(whereSeparator: \.isWhitespace).first else {
                pendingComment = nil
                continue
            }
            let name = String(nameSub)
            guard isValidIdentifier(name, allowDots: false), seen.insert(name).inserted else {
                pendingComment = nil
                continue
            }
            results.append(ParsedTarget(name: name, description: pendingComment))
            pendingComment = nil
        }
        return results
    }

    static func parseTaskfileTargets(_ content: String) -> [ParsedTarget] {
        var results: [ParsedTarget] = []
        var seen: Set<String> = []
        var inTasksBlock = false
        var taskIndent: Int?
        var currentIndex: Int?

        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix(while: { $0 == " " }).count

            if indent == 0 {
                inTasksBlock = (trimmed == "tasks:" || trimmed.hasPrefix("tasks: "))
                taskIndent = nil
                currentIndex = nil
                continue
            }
            guard inTasksBlock else { continue }

            if taskIndent == nil {
                taskIndent = indent
            }
            if indent == taskIndent {
                let withoutComment: Substring
                if let hashIdx = trimmed.firstIndex(of: "#") {
                    withoutComment = trimmed[..<hashIdx]
                } else {
                    withoutComment = trimmed[...]
                }
                let cleanLine = withoutComment.trimmingCharacters(in: .whitespaces)
                let rawKey: String?
                if cleanLine.hasSuffix(":") {
                    rawKey = String(cleanLine.dropLast())
                } else if let sepRange = cleanLine.range(of: ": ") {
                    rawKey = String(cleanLine[..<sepRange.lowerBound])
                } else {
                    rawKey = nil
                }
                let normalizedKey = rawKey?
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) ?? ""
                guard isValidIdentifier(normalizedKey, allowDots: true),
                    seen.insert(normalizedKey).inserted
                else {
                    currentIndex = nil
                    continue
                }
                currentIndex = results.count
                results.append(ParsedTarget(name: normalizedKey, description: nil))
            } else if let idx = currentIndex, let baseIndent = taskIndent, indent > baseIndent {
                if trimmed.hasPrefix("desc:") {
                    let value = trimmed.dropFirst("desc:".count)
                        .trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if !value.isEmpty {
                        results[idx] = ParsedTarget(name: results[idx].name, description: value)
                    }
                }
            }
        }
        return results
    }

    private static func isValidIdentifier(_ text: String, allowDots: Bool) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        let isStartValid = CharacterSet.letters.contains(first) || first == "_"
        guard isStartValid else { return false }
        let allowed = CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: allowDots ? "_-:." : "_-"))
        return text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    // MARK: - Skills (@skill)

    private static func scanSkills(
        projectRoot: URL?,
        homeDirectory: URL,
        insertionMode: CompletionSkillInsertionMode
    ) -> [CompletionItem] {
        var byName: [String: CompletionItem] = [:]
        var orderedNames: [String] = []

        var projectSeen: Set<String> = []

        func findSkillMarkdown(in directory: URL, fm: FileManager) -> URL? {
            let exact = directory.appendingPathComponent("SKILL.md")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: exact.path, isDirectory: &isDir), !isDir.boolValue {
                return exact
            }
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return nil }
            guard let match = names.first(where: { $0.caseInsensitiveCompare("SKILL.md") == .orderedSame }) else {
                return nil
            }
            let url = directory.appendingPathComponent(match)
            var matchIsDir: ObjCBool = false
            return (fm.fileExists(atPath: url.path, isDirectory: &matchIsDir) && !matchIsDir.boolValue) ? url : nil
        }

        func ingest(baseDir: URL, isProject: Bool) {
            let fm = FileManager.default
            var visitedDirs: Set<String> = []

            func scanLevel(_ dir: URL, depth: Int) {
                let realDir = dir.resolvingSymlinksInPath().standardizedFileURL.path
                guard visitedDirs.insert(realDir).inserted else { return }
                guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
                for entry in names.sorted() where !entry.hasPrefix(".") {
                    let skillDir = dir.appendingPathComponent(entry, isDirectory: true)
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: skillDir.path, isDirectory: &isDir), isDir.boolValue else {
                        continue
                    }
                    guard let skillMD = findSkillMarkdown(in: skillDir, fm: fm) else {
                        // Support one nested group level (<base>/<category>/<skill>/SKILL.md).
                        if depth == 0 {
                            scanLevel(skillDir, depth: 1)
                        }
                        continue
                    }
                    guard !CompletionPathMatcher.isSensitivePath(skillMD.path) else { continue }

                    let content = readBoundedUTF8(at: skillMD, maxBytes: maxSkillFrontmatterBytes) ?? ""
                    let meta = parseSkillFrontmatter(content)
                    let skillName = meta.name?.isEmpty == false ? (meta.name ?? entry) : entry
                    let key = skillName.lowercased()
                    let scopeLabel = isProject ? "Project skill" : "Global skill"
                    let desc = meta.description?.isEmpty == false ? meta.description : scopeLabel
                    let expansion = insertionMode == .name ? skillName : skillMD.path
                    let item = CompletionItem(
                        id: "skill:\(isProject ? "project" : "global"):\(key)",
                        source: .skills,
                        kind: .text,
                        key: skillName,
                        label: skillName,
                        expansion: expansion,
                        description: desc,
                        detail: "\(scopeLabel)\n\(skillMD.path)\(meta.description.map { "\n\n\($0)" } ?? "")",
                        badge: "SKL",
                        filePath: skillMD.path)

                    if byName[key] == nil {
                        orderedNames.append(key)
                        byName[key] = item
                        if isProject { projectSeen.insert(key) }
                    } else if isProject && !projectSeen.contains(key) {
                        // Earlier-listed project roots win over later ones, and project always beats global.
                        byName[key] = item
                        projectSeen.insert(key)
                    }
                }
            }

            scanLevel(baseDir, depth: 0)
        }

        // Load global first, then let project overwrite matching names.
        for relative in skillFolderRelatives {
            ingest(baseDir: homeDirectory.appendingPathComponent(relative, isDirectory: true), isProject: false)
        }
        if let projectRoot {
            for relative in skillFolderRelatives {
                ingest(baseDir: projectRoot.appendingPathComponent(relative, isDirectory: true), isProject: true)
            }
        }

        return orderedNames.compactMap { byName[$0] }
    }

    static func parseSkillFrontmatter(_ content: String) -> (name: String?, description: String?) {
        let cleaned = content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
        let lines = cleaned.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard let firstNonEmptyIdx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
            lines[firstNonEmptyIdx].trimmingCharacters(in: .whitespaces) == "---"
        else {
            return (nil, nil)
        }
        var name: String?
        var description: String?
        var idx = firstNonEmptyIdx + 1
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { break }
            // Only read top-level frontmatter keys (ignore nested blocks like `metadata:`).
            if line.hasPrefix(" ") || line.hasPrefix("\t") || trimmed.isEmpty || trimmed.hasPrefix("#") {
                idx += 1
                continue
            }
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let rawValue = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                let blockIndicators: Set<String> = ["|", ">", "|-", ">-", "|+", ">+"]
                if key == "description" && blockIndicators.contains(rawValue) {
                    var blockLines: [String] = []
                    idx += 1
                    while idx < lines.count {
                        let next = lines[idx]
                        let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                        if nextTrimmed == "---" { break }
                        if next.hasPrefix(" ") || next.hasPrefix("\t") {
                            if !nextTrimmed.isEmpty {
                                blockLines.append(nextTrimmed)
                            }
                            idx += 1
                        } else if nextTrimmed.isEmpty {
                            idx += 1
                        } else {
                            break
                        }
                    }
                    let joined = blockLines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                    if !joined.isEmpty { description = joined }
                    continue
                }
                let value = stripMatchingOuterQuotes(rawValue)
                if key == "name" && !value.isEmpty {
                    name = value
                } else if key == "description" && !value.isEmpty {
                    description = value
                }
            }
            idx += 1
        }
        return (name, description)
    }

    private static func stripMatchingOuterQuotes(_ raw: String) -> String {
        guard raw.count >= 2 else { return raw }
        if (raw.hasPrefix("\"") && raw.hasSuffix("\"")) || (raw.hasPrefix("'") && raw.hasSuffix("'")) {
            return String(raw.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return raw
    }

    // MARK: - Docs (@doc, @ai)

    private static func scanDocs(
        projectRoot: URL,
        insertionMode: CompletionFileInsertionMode
    ) -> [CompletionItem] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: projectRoot.path) else {
            return []
        }
        let fm = FileManager.default
        let matching = entries.filter { name in
            guard docFileNames.contains(name.lowercased()) else { return false }
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: projectRoot.appendingPathComponent(name).path, isDirectory: &isDir)
                && !isDir.boolValue
        }.sorted()
        return matching.map { fileName in
            let url = projectRoot.appendingPathComponent(fileName)
            let expansion = formatInsertedFilePath(
                relPath: fileName,
                projectRoot: projectRoot,
                mode: insertionMode)
            return CompletionItem(
                id: "doc:\(fileName.lowercased())",
                source: .docs,
                kind: .text,
                key: fileName,
                label: fileName,
                expansion: expansion,
                description: "Project documentation",
                detail: url.path,
                badge: "DOC",
                filePath: url.path)
        }
    }

    // MARK: - Bounded Metadata Reads

    private static func readBoundedFile(at url: URL, maxBytes: Int) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? NSNumber,
            size.intValue >= 0,
            size.intValue <= maxBytes,
            let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes)
    }

    private static func readBoundedUTF8(at url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        if let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        // Drop up to 3 trailing incomplete UTF-8 continuation bytes when capped mid-character.
        for trim in 1...min(3, data.count) {
            if let decoded = String(data: data.dropLast(trim), encoding: .utf8) {
                return decoded
            }
        }
        return nil
    }
}
