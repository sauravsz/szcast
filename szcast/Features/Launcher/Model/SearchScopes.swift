import Foundation

enum SearchScopes {
    /// Seeded on a fresh install; order matters, the scan deduping by bundle ID.
    static let defaults: [String] = [
        "/Applications",
        "/Applications/Utilities",
        "/System/Applications",
        "/System/Applications/Utilities",
        "/System/Library/CoreServices/Applications",
        // Cryptex-delivered system apps; the `/Applications` Safari is a hidden symlink.
        "/System/Volumes/Preboot/Cryptexes/App/System/Applications",
        // The one user-facing app in CoreServices, so the directory itself is no default.
        "/System/Library/CoreServices/Finder.app",
        "~/Applications"
    ]

    /// Tilde-abbreviated and unslashed, so a settings backup stays portable across machines.
    static func abbreviate(_ path: String) -> String {
        let trimmed = trimTrailingSlash(path)
        return (trimmed as NSString).abbreviatingWithTildeInPath
    }

    static func expand(_ path: String) -> String {
        (trimTrailingSlash(path) as NSString).expandingTildeInPath
    }

    /// Abbreviates every path and drops duplicates, preserving order.
    static func normalize(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.map(abbreviate).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Where a bundle ships its own apps: Xcode keeps Instruments and Simulator there.
    private static let embeddedAppFolders = [
        "Contents/Applications", "Contents/Developer/Applications"
    ]

    struct BundleScanResult: Sendable, Equatable {
        let urls: [URL]
        let hadReadFailure: Bool
    }

    /// Every `.app` the scopes point at. One subfolder deep; deeper nesting needs its own scope.
    static func appBundles(in scopes: [String]) -> [URL] {
        scanAppBundles(in: scopes).urls
    }

    /// Enumerates `.app` bundles while reporting whether any scope or subfolder failed to read.
    static func scanAppBundles(in scopes: [String]) -> BundleScanResult {
        let fm = FileManager.default
        var result: [URL] = []
        var hadReadFailure = false
        for scope in scopes {
            let expanded = expand(scope)
            guard !expanded.isEmpty else { continue }
            let url = URL(fileURLWithPath: expanded)
            if url.pathExtension == "app" {
                if fm.fileExists(atPath: url.path) {
                    let embedded = withEmbedded(url)
                    result.append(contentsOf: embedded.urls)
                    if embedded.hadReadFailure { hadReadFailure = true }
                } else if hasAccessFailure(at: url) {
                    hadReadFailure = true
                }
                continue
            }
            let scanned = appBundles(under: url, subfolderDepth: 1)
            result.append(contentsOf: scanned.urls)
            if scanned.hadReadFailure { hadReadFailure = true }
        }
        var seen = Set<String>()
        let unique = result.filter { seen.insert($0.standardizedFileURL.path).inserted }
        return BundleScanResult(urls: unique, hadReadFailure: hadReadFailure)
    }

    /// An `.app` is never descended into beyond its embedded-app folders.
    private static func appBundles(
        under url: URL, subfolderDepth: Int, ancestors: Set<String> = []
    ) -> BundleScanResult {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        // Skip non-directories early without rejecting directory symlinks.
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return BundleScanResult(urls: [], hadReadFailure: hasAccessFailure(at: url))
        }
        guard isDirectory.boolValue else {
            return BundleScanResult(urls: [], hadReadFailure: false)
        }
        let resolved = url.resolvingSymlinksInPath()
        guard !ancestors.contains(resolved.path) else {
            return BundleScanResult(urls: [], hadReadFailure: false)
        }
        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(
                at: resolved, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            return BundleScanResult(urls: [], hadReadFailure: true)
        }
        let ancestors = ancestors.union([resolved.path])
        // Keep logical app paths stable when a directory link points to a new target.
        let scopedItems =
            items.first?.deletingLastPathComponent().path == url.path
            ? items
            : items.map {
                url.appendingPathComponent($0.lastPathComponent, isDirectory: $0.hasDirectoryPath)
            }

        var result: [URL] = []
        var hadReadFailure = false
        for item in newestFirst(scopedItems) {
            if item.pathExtension == "app" {
                let embedded = withEmbedded(item, ancestors: ancestors)
                result.append(contentsOf: embedded.urls)
                if embedded.hadReadFailure { hadReadFailure = true }
            } else if subfolderDepth > 0 {
                let nested = appBundles(
                    under: item, subfolderDepth: subfolderDepth - 1, ancestors: ancestors)
                result.append(contentsOf: nested.urls)
                if nested.hadReadFailure { hadReadFailure = true }
            }
        }
        return BundleScanResult(urls: result, hadReadFailure: hadReadFailure)
    }

    private static func hasAccessFailure(at url: URL) -> Bool {
        do {
            _ = try url.checkResourceIsReachable()
            return false
        } catch {
            return !isMissingFileError(error)
        }
    }

    private static func isMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError {
                return true
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(ENOENT) || nsError.code == Int(ENOTDIR)
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isMissingFileError(underlying)
        }
        return false
    }

    /// The scan keeps a bundle ID's first copy, so a folder lists its newest version first.
    private static func newestFirst(_ items: [URL]) -> [URL] {
        items
            .map { (url: $0, version: shortVersion(of: $0)) }
            .sorted { lhs, rhs in
                let byVersion = lhs.version.compare(rhs.version, options: .numeric)
                if byVersion != .orderedSame { return byVersion == .orderedDescending }
                // A tie falls back to Finder's order, so the filesystem never picks the winner.
                return displayName(of: lhs.url).localizedStandardCompare(displayName(of: rhs.url))
                    == .orderedAscending
            }
            .map(\.url)
    }

    /// Empty when unreadable, which `.numeric` ranks below every real version.
    private static func shortVersion(of url: URL) -> String {
        guard url.pathExtension == "app" else { return "" }
        return Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    /// Without `.app`, so `Xcode` sorts before `Xcode-beta` rather than after it.
    private static func displayName(of url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    private static func withEmbedded(_ app: URL, ancestors: Set<String> = []) -> BundleScanResult {
        var urls = [app]
        var hadReadFailure = false
        for folder in embeddedAppFolders {
            let nested = appBundles(
                under: app.appendingPathComponent(folder), subfolderDepth: 0, ancestors: ancestors)
            urls.append(contentsOf: nested.urls)
            if nested.hadReadFailure { hadReadFailure = true }
        }
        return BundleScanResult(urls: urls, hadReadFailure: hadReadFailure)
    }

    private static func trimTrailingSlash(_ path: String) -> String {
        var path = path.trimmingCharacters(in: .whitespaces)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
