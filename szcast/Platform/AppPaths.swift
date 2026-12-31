import Foundation

/// The per-channel storage roots. Keyed by bundle id so a Dev build never shares a stable's dirs.
enum AppPaths {
    static let configDirEnvironmentKey = "SZCAST_CONFIG_DIR"

    /// Opt-in profile root from `SZCAST_CONFIG_DIR`; ignores empty, relative, root, and bare home paths.
    static func overrideRoot(
        from environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let raw = environment[configDirEnvironmentKey] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0"), isFolderPath(trimmed) else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        let resolved = URL(filePath: expanded, directoryHint: .isDirectory)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let home = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard resolved.path != "/", resolved.path != home.path else { return nil }
        return resolved
    }

    static func caches(
        bundleID: String = Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = overrideRoot(from: environment) {
            return overrideRootDirectory(override, subdirectory: "Caches", bundleID: bundleID)
        }
        return root(.cachesDirectory, bundleID: bundleID)
    }

    static func applicationSupport(
        bundleID: String = Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = overrideRoot(from: environment) {
            return overrideRootDirectory(override, subdirectory: "Application Support", bundleID: bundleID)
        }
        return root(.applicationSupportDirectory, bundleID: bundleID)
    }

    /// `~/.config/szcast/settings.json`; another channel suffixes the folder, as `szcast-dev`.
    static func settingsFile(
        bundleID: String = Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = overrideRoot(from: environment) {
            ensureDirectory(override)
            return override.appending(path: "settings.json", directoryHint: .notDirectory)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config", directoryHint: .isDirectory)
            .appending(path: configFolderName(bundleID: bundleID), directoryHint: .isDirectory)
            .appending(path: "settings.json", directoryHint: .notDirectory)
    }

    /// Snippets or Notes: the folder the user chose, else its home in Application Support.
    static func contentFolder(
        _ chosen: String?, named name: String,
        bundleID: String = Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        guard let chosen, isFolderPath(chosen) else {
            return applicationSupport(bundleID: bundleID, environment: environment)
                .appending(path: name, directoryHint: .isDirectory)
        }
        // Resolved once here, so a folder that is itself a symlink lists like any other.
        return URL(filePath: (chosen as NSString).expandingTildeInPath, directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
    }

    /// How a chosen folder is stored: nil for the default, else `~`-relative where it can be.
    static func contentFolderSetting(
        for url: URL, named name: String,
        bundleID: String = Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let chosen = url.standardizedFileURL.resolvingSymlinksInPath()
        let standard = contentFolder(nil, named: name, bundleID: bundleID, environment: environment)
            .resolvingSymlinksInPath()
        guard chosen.path != standard.path else { return nil }
        return (chosen.path as NSString).abbreviatingWithTildeInPath
    }

    /// Absolute, or under `~/`, so the same path means the same folder on every Mac.
    static func isFolderPath(_ path: String) -> Bool {
        path.hasPrefix("/") || path.hasPrefix("~/")
    }

    private static func configFolderName(bundleID: String) -> String {
        let stable = "com.sauravsz.szcast"
        if bundleID == stable { return "szcast" }
        guard bundleID.hasPrefix(stable + ".") else { return bundleID }
        return "szcast-" + bundleID.dropFirst(stable.count + 1)
    }

    private static func overrideRootDirectory(
        _ override: URL, subdirectory: String, bundleID: String
    ) -> URL {
        let base = override.appendingPathComponent(subdirectory, isDirectory: true)
        let url = base.appendingPathComponent(bundleID, isDirectory: true)
        ensureDirectory(override)
        ensureDirectory(base)
        ensureDirectory(url)
        return url
    }

    private static func root(
        _ directory: FileManager.SearchPathDirectory, bundleID: String
    ) -> URL {
        let url = FileManager.default
            .urls(for: directory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleID, isDirectory: true)
        ensureDirectory(url)
        return url
    }

    private static func ensureDirectory(_ url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            return
        }
    }
}
