import Foundation

/// Single directory entry returned by a filesystem listing closure.
struct CompletionDirectoryEntry: Equatable, Sendable {
    let name: String
    let isDirectory: Bool
}

/// Matched filesystem or repo-deep entry ready to project into a `CompletionItem`.
struct CompletionPathEntry: Equatable, Sendable {
    let name: String
    let relativeDisplayPath: String
    let absolutePath: String
    let isDirectory: Bool
    let isRepoDeepMatch: Bool
}

/// Represents a macOS TCC-protected user folder that requires explicit permission metadata.
struct CompletionTCCFolder: Equatable, Sendable {
    let relativePath: String
    let displayName: String
    let absolutePath: String
}

/// Outcome of resolving abbreviated directory segments against a directory reader.
struct CompletionPathResolution: Equatable, Sendable {
    let entries: [CompletionPathEntry]
    let resolvedDirectories: [URL]
    let blockedFolder: CompletionTCCFolder?
    let permissionDeniedPath: String?
    let didTruncate: Bool
}

/// Parsed representation of a filesystem path completion query (`~/`, `/`, `./`, `../`).
struct CompletionPathQuery: Equatable, Sendable {
    let raw: String
    let prefix: CompletionPathPrefix
    let directorySegments: [String]
    let partialSegment: String
    let hasTrailingSlash: Bool

    var showsHiddenEntries: Bool {
        partialSegment.hasPrefix(".")
    }

    var requiresWorkingDirectory: Bool {
        prefix == .relativeCurrent || prefix == .relativeParent
    }

    var displayPrefix: String {
        switch prefix {
        case .tilde: "~/"
        case .absolute: "/"
        case .relativeCurrent: "./"
        case .relativeParent: "../"
        }
    }

    /// Parses `~/...`, `/...`, `./...`, or `../...` into structured segments.
    static func parse(_ raw: String) -> CompletionPathQuery? {
        let prefix: CompletionPathPrefix
        let remainder: Substring
        if raw.hasPrefix("~/") {
            prefix = .tilde
            remainder = raw.dropFirst(2)
        } else if raw.hasPrefix("../") {
            prefix = .relativeParent
            remainder = raw.dropFirst(3)
        } else if raw.hasPrefix("./") {
            prefix = .relativeCurrent
            remainder = raw.dropFirst(2)
        } else if raw.hasPrefix("/") {
            prefix = .absolute
            remainder = raw.dropFirst(1)
        } else {
            return nil
        }

        let hasTrailingSlash = raw.hasSuffix("/")
        let parts = remainder.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if hasTrailingSlash || parts.isEmpty {
            return CompletionPathQuery(
                raw: raw,
                prefix: prefix,
                directorySegments: parts,
                partialSegment: "",
                hasTrailingSlash: hasTrailingSlash)
        }

        let dirSegments = Array(parts.dropLast())
        let partial = parts.last ?? ""
        return CompletionPathQuery(
            raw: raw,
            prefix: prefix,
            directorySegments: dirSegments,
            partialSegment: partial,
            hasTrailingSlash: false)
    }

    /// Resolves the anchor directory URL for this query's leading prefix.
    func baseRoot(homeDirectory: URL, currentWorkingDirectory: URL?) -> URL? {
        switch prefix {
        case .tilde:
            homeDirectory.standardizedFileURL
        case .absolute:
            URL(fileURLWithPath: "/", isDirectory: true)
        case .relativeCurrent:
            currentWorkingDirectory?.standardizedFileURL
        case .relativeParent:
            currentWorkingDirectory?.standardizedFileURL.deletingLastPathComponent()
        }
    }
}

/// Pure `Foundation` matcher for abbreviated path segments, repo-deep lookup, and TCC detection.
enum CompletionPathMatcher {
    enum DirectoryListError: Error, Equatable, Sendable {
        case permissionDenied
        case notFound
        case other(String)
    }

    private static let tccProtectedSpecs: [(relativePath: String, displayName: String)] = [
        ("Desktop", "Desktop"),
        ("Documents", "Documents"),
        ("Downloads", "Downloads"),
        ("Library/Mobile Documents", "iCloud Drive")
    ]

    private static let sensitiveExactOrAffixEnv = ".env"
    private static let sensitiveSubstrings: [String] = [
        ".kdbx", ".kdb", ".2fas", ".1pux", ".secrets.sealed", ".secrets.",
        "accounts.json", ".pem", ".p12", ".pfx", ".p8", ".mobileprovision",
        ".keystore", ".jks", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa",
        "keesz", "keepass", "totp", "1password", "bitwarden",
        "recovery key", "master password", "private key", "secret key",
        "api_key", "apikey", "passcode", "credential"
    ]

    /// Returns true if a path or filename references sensitive credentials or vault files.
    static func isSensitivePath(_ path: String) -> Bool {
        let lower = path.lowercased()
        if sensitiveSubstrings.contains(where: { lower.contains($0) }) {
            return true
        }
        let components = lower.split(separator: "/")
        return components.contains { component in
            component == sensitiveExactOrAffixEnv
                || component.hasPrefix(".env.")
                || component.hasSuffix(".env")
        }
    }

    /// Detects whether `path` is one of macOS's TCC-protected user folders or resides inside one.
    static func tccProtectedFolder(
        forAbsolutePath path: String,
        homeDirectory: URL
    ) -> CompletionTCCFolder? {
        let normalizedPath = normalizeLexicalPath(path)
        let normalizedHome = normalizeLexicalPath(homeDirectory.path)
        for spec in tccProtectedSpecs {
            let folderPath = joinPath(normalizedHome, spec.relativePath)
            if normalizedPath == folderPath || normalizedPath.hasPrefix(folderPath + "/") {
                return CompletionTCCFolder(
                    relativePath: spec.relativePath,
                    displayName: spec.displayName,
                    absolutePath: folderPath)
            }
        }
        return nil
    }

    /// Scores whether `candidate` matches `pattern` while strictly enforcing the hidden dot rule.
    static func segmentScore(
        candidate: String,
        pattern: String,
        caseSensitive: Bool = false
    ) -> Int? {
        guard !candidate.isEmpty, candidate != ".", candidate != ".." else { return nil }
        if candidate.hasPrefix(".") && !pattern.hasPrefix(".") {
            return nil
        }
        if pattern.isEmpty {
            return 100
        }

        let candCompare = caseSensitive ? candidate : candidate.lowercased()
        let patCompare = caseSensitive ? pattern : pattern.lowercased()

        if candCompare == patCompare {
            return candidate == pattern ? 10_050 : 10_000
        }
        if candCompare.hasPrefix(patCompare) {
            let lengthPenalty = min(900, max(0, candCompare.count - patCompare.count))
            let exactCaseBonus = candidate.hasPrefix(pattern) ? 50 : 0
            return 8_000 + exactCaseBonus - lengthPenalty
        }
        if let range = candCompare.range(of: patCompare) {
            let startOffset = candCompare.distance(from: candCompare.startIndex, to: range.lowerBound)
            let isBoundary: Bool
            if range.lowerBound == candCompare.startIndex {
                isBoundary = true
            } else {
                let prev = candCompare[candCompare.index(before: range.lowerBound)]
                isBoundary = prev == "-" || prev == "_" || prev == "." || prev == " "
            }
            return (isBoundary ? 6_000 : 5_000) - min(500, startOffset * 4)
        }
        return subsequenceScore(candidate: candCompare, pattern: patCompare)
    }

    /// Returns true if `candidate` matches `pattern` under hidden-dot and casing rules.
    static func segmentMatches(
        candidate: String,
        pattern: String,
        caseSensitive: Bool = false
    ) -> Bool {
        segmentScore(candidate: candidate, pattern: pattern, caseSensitive: caseSensitive) != nil
    }

    /// Formats a path with exact on-disk segment casing and trailing `/` for directories.
    static func formatDisplayPath(
        prefix: CompletionPathPrefix,
        resolvedSegments: [String],
        isDirectory: Bool
    ) -> String {
        let lead: String
        switch prefix {
        case .tilde: lead = "~/"
        case .absolute: lead = "/"
        case .relativeCurrent: lead = "./"
        case .relativeParent: lead = "../"
        }
        guard !resolvedSegments.isEmpty else { return lead }
        let joined = resolvedSegments.joined(separator: "/")
        return isDirectory ? "\(lead)\(joined)/" : "\(lead)\(joined)"
    }

    /// Resolves abbreviated directory segments (e.g. `~/.co/nv/l/p`) and returns matched leaf entries.
    static func resolveDirectoryPaths(
        query: CompletionPathQuery,
        homeDirectory: URL,
        currentWorkingDirectory: URL?,
        listDirectory: (URL) throws -> [CompletionDirectoryEntry],
        canReadProtectedFolder: (CompletionTCCFolder) -> Bool = { _ in false },
        caseSensitive: Bool = false,
        maxCandidateDirs: Int = 64,
        maxEntries: Int = 500
    ) -> CompletionPathResolution {
        guard let base = query.baseRoot(
            homeDirectory: homeDirectory,
            currentWorkingDirectory: currentWorkingDirectory)
        else {
            return CompletionPathResolution(
                entries: [],
                resolvedDirectories: [],
                blockedFolder: nil,
                permissionDeniedPath: nil,
                didTruncate: false)
        }

        struct CandidateDir {
            let url: URL
            let displaySegments: [String]
            let score: Int
        }

        var frontier: [CandidateDir] = [CandidateDir(url: base, displaySegments: [], score: 0)]
        var blockedFolder: CompletionTCCFolder?
        var permissionDeniedPath: String?

        for segment in query.directorySegments {
            var nextFrontier: [CandidateDir] = []
            var seenFrontierPaths: Set<String> = []
            for current in frontier {
                if segment == "." {
                    let norm = normalizeLexicalPath(current.url.path)
                    if seenFrontierPaths.insert(norm).inserted {
                        nextFrontier.append(current)
                    }
                    continue
                }
                if segment == ".." {
                    let parentURL = current.url.deletingLastPathComponent()
                    let norm = normalizeLexicalPath(parentURL.path)
                    if seenFrontierPaths.insert(norm).inserted {
                        let nextSegments = current.displaySegments.isEmpty
                            ? [".."]
                            : Array(current.displaySegments.dropLast())
                        nextFrontier.append(
                            CandidateDir(url: parentURL, displaySegments: nextSegments, score: current.score))
                    }
                    continue
                }

                if let protected = tccProtectedFolder(forAbsolutePath: current.url.path, homeDirectory: homeDirectory),
                    !canReadProtectedFolder(protected)
                {
                    if blockedFolder == nil { blockedFolder = protected }
                    continue
                }

                let listed: [CompletionDirectoryEntry]
                do {
                    listed = try listDirectory(current.url)
                } catch DirectoryListError.permissionDenied {
                    if let protected = tccProtectedFolder(forAbsolutePath: current.url.path, homeDirectory: homeDirectory) {
                        if blockedFolder == nil { blockedFolder = protected }
                    } else if permissionDeniedPath == nil {
                        permissionDeniedPath = current.url.path
                    }
                    continue
                } catch {
                    continue
                }

                let matchingDirs = listed.compactMap { entry -> (CompletionDirectoryEntry, Int)? in
                    guard entry.isDirectory else { return nil }
                    guard !isSensitivePath(entry.name) else { return nil }
                    guard let score = segmentScore(
                        candidate: entry.name,
                        pattern: segment,
                        caseSensitive: caseSensitive)
                    else { return nil }
                    return (entry, score)
                }

                // Prefer exact match when typed directly; otherwise expand all abbreviated matches.
                let exactMatches = matchingDirs.filter { $0.1 >= 10_000 }
                let chosen = exactMatches.isEmpty ? matchingDirs : exactMatches
                for (entry, score) in chosen {
                    let nextURL = current.url.appendingPathComponent(entry.name, isDirectory: true)
                    nextFrontier.append(
                        CandidateDir(
                            url: nextURL,
                            displaySegments: current.displaySegments + [entry.name],
                            score: current.score + score))
                }
            }

            nextFrontier.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                let cmp = lhs.url.path.localizedCaseInsensitiveCompare(rhs.url.path)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.url.path < rhs.url.path
            }
            frontier = Array(nextFrontier.prefix(max(1, maxCandidateDirs)))
            if frontier.isEmpty { break }
        }

        if frontier.isEmpty {
            return CompletionPathResolution(
                entries: [],
                resolvedDirectories: [],
                blockedFolder: blockedFolder,
                permissionDeniedPath: permissionDeniedPath,
                didTruncate: false)
        }

        var scoredEntries: [(entry: CompletionPathEntry, score: Int)] = []
        var seenAbsolutePaths: Set<String> = []
        var resolvedDirs: [URL] = []
        var didTruncate = false
        let entryCap = max(1, maxEntries)

        for candidate in frontier {
            if let protected = tccProtectedFolder(forAbsolutePath: candidate.url.path, homeDirectory: homeDirectory),
                !canReadProtectedFolder(protected)
            {
                if blockedFolder == nil { blockedFolder = protected }
                continue
            }

            let listed: [CompletionDirectoryEntry]
            do {
                listed = try listDirectory(candidate.url)
            } catch DirectoryListError.permissionDenied {
                if let protected = tccProtectedFolder(forAbsolutePath: candidate.url.path, homeDirectory: homeDirectory) {
                    if blockedFolder == nil { blockedFolder = protected }
                } else if permissionDeniedPath == nil {
                    permissionDeniedPath = candidate.url.path
                }
                continue
            } catch {
                continue
            }

            resolvedDirs.append(candidate.url)
            for item in listed {
                guard !isSensitivePath(item.name) else { continue }
                guard let leafScore = segmentScore(
                    candidate: item.name,
                    pattern: query.partialSegment,
                    caseSensitive: caseSensitive)
                else { continue }

                let absURL = candidate.url.appendingPathComponent(item.name, isDirectory: item.isDirectory)
                let normalizedAbs = normalizeLexicalPath(absURL.path)
                let absoluteDisplay = item.isDirectory && normalizedAbs != "/"
                    ? normalizedAbs + "/"
                    : normalizedAbs
                guard seenAbsolutePaths.insert(absoluteDisplay).inserted else { continue }

                let display = formatDisplayPath(
                    prefix: query.prefix,
                    resolvedSegments: candidate.displaySegments + [item.name],
                    isDirectory: item.isDirectory)
                scoredEntries.append((
                    entry: CompletionPathEntry(
                        name: item.name,
                        relativeDisplayPath: display,
                        absolutePath: absoluteDisplay,
                        isDirectory: item.isDirectory,
                        isRepoDeepMatch: false),
                    score: candidate.score + leafScore))
            }
        }

        scoredEntries.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.entry.isDirectory != rhs.entry.isDirectory { return lhs.entry.isDirectory }
            let cmp = lhs.entry.relativeDisplayPath.localizedCaseInsensitiveCompare(rhs.entry.relativeDisplayPath)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.entry.relativeDisplayPath < rhs.entry.relativeDisplayPath
        }

        if scoredEntries.count > entryCap {
            didTruncate = true
            scoredEntries = Array(scoredEntries.prefix(entryCap))
        }

        return CompletionPathResolution(
            entries: scoredEntries.map(\.entry),
            resolvedDirectories: resolvedDirs,
            blockedFolder: blockedFolder,
            permissionDeniedPath: permissionDeniedPath,
            didTruncate: didTruncate)
    }

    /// Matches the typed final segment against relative paths inside a repo root (e.g. `ref` -> `docs/REFERENCE.md`).
    static func matchRepoDeepPaths(
        relativePaths: [String],
        pattern: String,
        displayPrefix: CompletionPathPrefix,
        baseDisplaySegments: [String],
        repoRootPath: String,
        scopedSubdirectory: String = "",
        caseSensitive: Bool = false,
        limit: Int = 50
    ) -> [CompletionPathEntry] {
        guard !pattern.isEmpty, limit > 0 else { return [] }
        let allowHidden = pattern.hasPrefix(".")
        let cleanRoot = normalizeLexicalPath(repoRootPath)
        let cleanSubdir = scopedSubdirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let subdirPrefix = cleanSubdir.isEmpty ? "" : cleanSubdir + "/"

        var scored: [(entry: CompletionPathEntry, score: Int)] = []
        scored.reserveCapacity(min(limit, relativePaths.count))

        for rawRel in relativePaths {
            let trimmedRel = rawRel.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmedRel.isEmpty, !isSensitivePath(trimmedRel) else { continue }
            guard subdirPrefix.isEmpty || trimmedRel.hasPrefix(subdirPrefix) else { continue }

            let suffixRel = subdirPrefix.isEmpty
                ? trimmedRel
                : String(trimmedRel.dropFirst(subdirPrefix.count))
            let suffixSegments = suffixRel.split(separator: "/").map(String.init)
            guard let fileName = suffixSegments.last else { continue }
            if !allowHidden && suffixSegments.contains(where: { $0.hasPrefix(".") }) {
                continue
            }

            let baseScore = segmentScore(
                candidate: fileName,
                pattern: pattern,
                caseSensitive: caseSensitive)
            let pathScore = segmentScoreForSubpath(
                candidate: suffixRel,
                pattern: pattern,
                caseSensitive: caseSensitive)
            guard let best = maxScore(baseScore, pathScore) else { continue }

            let absPath = joinPath(cleanRoot, trimmedRel)
            let display = formatDisplayPath(
                prefix: displayPrefix,
                resolvedSegments: baseDisplaySegments + suffixSegments,
                isDirectory: false)
            scored.append((
                entry: CompletionPathEntry(
                    name: fileName,
                    relativeDisplayPath: display,
                    absolutePath: absPath,
                    isDirectory: false,
                    isRepoDeepMatch: true),
                score: best))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let depthLHS = lhs.entry.relativeDisplayPath.filter { $0 == "/" }.count
            let depthRHS = rhs.entry.relativeDisplayPath.filter { $0 == "/" }.count
            if depthLHS != depthRHS { return depthLHS < depthRHS }
            let cmp = lhs.entry.relativeDisplayPath.localizedCaseInsensitiveCompare(rhs.entry.relativeDisplayPath)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.entry.relativeDisplayPath < rhs.entry.relativeDisplayPath
        }
        return Array(scored.prefix(limit).map(\.entry))
    }

    /// Converts a matched filesystem entry into a non-recordable `.path` completion item.
    static func pathItem(from entry: CompletionPathEntry) -> CompletionItem {
        let desc: String
        if entry.isRepoDeepMatch {
            desc = "Match inside repository"
        } else {
            desc = entry.isDirectory ? "Folder" : "File"
        }
        return CompletionItem(
            id: "path:\(entry.absolutePath)",
            source: .path,
            kind: .path,
            key: entry.name,
            label: entry.relativeDisplayPath,
            expansion: entry.relativeDisplayPath,
            description: desc,
            detail: entry.absolutePath,
            badge: entry.isDirectory ? "DIR" : "PATH",
            filePath: entry.absolutePath)
    }

    /// Builds a safe, non-recordable permission prompt row for a TCC-protected folder.
    static func permissionItem(
        for folder: CompletionTCCFolder,
        promptDetail: String? = nil
    ) -> CompletionItem {
        let detail = promptDetail
            ?? "macOS restricts access to \(folder.displayName). "
                + "Grant Files & Folders (or Full Disk Access) to szcast in System Settings > Privacy & Security."
        return CompletionItem(
            id: "path:permission:\(folder.relativePath.lowercased())",
            source: .path,
            kind: .permission,
            key: folder.displayName,
            label: "Grant access to \(folder.displayName)",
            expansion: nil,
            description: "macOS privacy permission required for ~/\(folder.relativePath)",
            detail: detail,
            badge: "PERM",
            filePath: folder.absolutePath)
    }

    /// Builds a safe permission-denied row for non-TCC directories returning `EPERM` or `EACCES`.
    static func accessDeniedItem(forPath path: String) -> CompletionItem {
        let name = (path as NSString).lastPathComponent
        let label = name.isEmpty ? path : name
        return CompletionItem(
            id: "path:permission:denied:\(path)",
            source: .path,
            kind: .permission,
            key: label,
            label: "Permission required for \(label)",
            expansion: nil,
            description: "Cannot list directory without permission",
            detail: "macOS denied directory listing permission for \(path).",
            badge: "PERM",
            filePath: path)
    }

    /// Builds a hint row shown when `./` or `../` is typed without an active terminal CWD.
    static func missingCWDItem(prefix: CompletionPathPrefix) -> CompletionItem {
        let token = prefix == .relativeParent ? "../" : "./"
        return CompletionItem(
            id: "path:hint:no-cwd:\(prefix.rawValue)",
            source: .path,
            kind: .permission,
            key: token,
            label: "No active terminal directory",
            expansion: nil,
            description: "Focus a supported terminal to complete \(token) paths, or use ~/ or /.",
            detail: "Relative path completion (\(token)) needs the frontmost terminal's working directory.",
            badge: "PATH")
    }

    /// Lexically normalizes `.`, `..`, and repeated slashes without touching the filesystem.
    static func normalizeLexicalPath(_ path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        var stack: [String] = []
        for component in path.split(separator: "/") {
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                if !stack.isEmpty && stack.last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
            } else {
                stack.append(String(component))
            }
        }
        if isAbsolute {
            return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        }
        return stack.isEmpty ? "." : stack.joined(separator: "/")
    }

    // MARK: - Helpers

    private static func segmentScoreForSubpath(
        candidate: String,
        pattern: String,
        caseSensitive: Bool
    ) -> Int? {
        guard let score = segmentScore(
            candidate: candidate,
            pattern: pattern,
            caseSensitive: caseSensitive)
        else { return nil }
        return max(100, score - 1_500)
    }

    private static func subsequenceScore(candidate: String, pattern: String) -> Int? {
        let hay = Array(candidate)
        let needle = Array(pattern)
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }

        var hayIdx = 0
        var lastMatch = -1
        var gaps = 0
        var boundaryHits = 0
        for char in needle {
            var found = false
            while hayIdx < hay.count {
                if hay[hayIdx] == char {
                    if lastMatch >= 0 {
                        gaps += hayIdx - lastMatch - 1
                    }
                    if hayIdx == 0 || isBoundaryChar(hay[hayIdx - 1]) {
                        boundaryHits += 1
                    }
                    lastMatch = hayIdx
                    hayIdx += 1
                    found = true
                    break
                }
                hayIdx += 1
            }
            if !found { return nil }
        }
        return max(100, 2_000 + boundaryHits * 80 - gaps * 12)
    }

    private static func isBoundaryChar(_ char: Character) -> Bool {
        char == "/" || char == "-" || char == "_" || char == "." || char == " "
    }

    private static func maxScore(_ lhs: Int?, _ rhs: Int?) -> Int? {
        switch (lhs, rhs) {
        case let (left?, right?): max(left, right)
        case let (left?, nil): left
        case let (nil, right?): right
        case (nil, nil): nil
        }
    }

    private static func joinPath(_ base: String, _ relative: String) -> String {
        if base == "/" { return "/\(relative)" }
        return "\(base)/\(relative)"
    }
}
