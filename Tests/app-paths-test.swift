import Foundation

@main
@MainActor
struct AppPathsTests {
    static var passes = 0
    static var failures = 0

    static func main() throws {
        try testFallbackPaths()
        try testOverrideRedirectsAndPermissions()
        try testTildeAndSymlinkResolution()
        try testPreexistingLoosePermissionsTightened()
        try testRegularFileIsNotMutated()

        print("\(passes)/\(passes + failures) passed")
        if failures > 0 { exit(1) }
    }

    private static func check(_ condition: Bool, _ label: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(label)")
        }
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-app-paths-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func posixMode(of url: URL) throws -> Int? {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue
    }

    private static func testFallbackPaths() throws {
        let bundleID = "com.sauravsz.szcast.app-paths-test.\(UUID().uuidString)"
        let appSupportDir = AppPaths.applicationSupport(bundleID: bundleID, environment: [:])
        let cachesDir = AppPaths.caches(bundleID: bundleID, environment: [:])
        let settingsURL = AppPaths.settingsFile(bundleID: bundleID, environment: [:])
        let defaultNotes = AppPaths.contentFolder(nil, named: "Notes", bundleID: bundleID, environment: [:])
        defer {
            try? FileManager.default.removeItem(at: appSupportDir)
            try? FileManager.default.removeItem(at: cachesDir)
        }

        let invalidValues: [String?] = [
            nil,
            "",
            "   \t\n ",
            "relative/profile",
            "./relative",
            "../parent",
            "~",
            "~/",
            "~otheruser/profile",
            "/",
            FileManager.default.homeDirectoryForCurrentUser.path,
            "/tmp/invalid\0path"
        ]

        for raw in invalidValues {
            var env: [String: String] = [:]
            if let raw { env[AppPaths.configDirEnvironmentKey] = raw }
            let desc = raw.map { String(reflecting: $0) } ?? "unset"
            check(AppPaths.overrideRoot(from: env) == nil, "overrideRoot rejects \(desc)")
            check(
                AppPaths.settingsFile(bundleID: bundleID, environment: env).path == settingsURL.path,
                "settingsFile falls back for \(desc)")
            check(
                AppPaths.applicationSupport(bundleID: bundleID, environment: env).path == appSupportDir.path,
                "applicationSupport falls back for \(desc)")
            check(
                AppPaths.caches(bundleID: bundleID, environment: env).path == cachesDir.path,
                "caches falls back for \(desc)")
            check(
                AppPaths.contentFolder(nil, named: "Notes", bundleID: bundleID, environment: env).path
                    == defaultNotes.path,
                "contentFolder falls back for \(desc)")
        }
    }

    private static func testOverrideRedirectsAndPermissions() throws {
        let scratch = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let profileDir = scratch.appendingPathComponent("isolated-profile", isDirectory: true)
        let resolvedProfile = profileDir.standardizedFileURL.resolvingSymlinksInPath()
        let env = [AppPaths.configDirEnvironmentKey: profileDir.path]
        let bundleID = "com.sauravsz.szcast.test"
        let fm = FileManager.default

        let settings = AppPaths.settingsFile(bundleID: bundleID, environment: env)
        check(
            settings.path == resolvedProfile.appending(path: "settings.json").path,
            "settingsFile routes to <override>/settings.json")
        check(fm.fileExists(atPath: resolvedProfile.path), "settingsFile creates override root")
        check(try posixMode(of: resolvedProfile) == 0o700, "override root created with 0700")

        let appSupport = AppPaths.applicationSupport(bundleID: bundleID, environment: env)
        let expectedSupportBase = resolvedProfile.appendingPathComponent("Application Support", isDirectory: true)
        let expectedSupport = expectedSupportBase.appendingPathComponent(bundleID, isDirectory: true)
        check(appSupport.path == expectedSupport.path, "applicationSupport routes under override")
        check(fm.fileExists(atPath: appSupport.path), "applicationSupport folder exists")
        check(try posixMode(of: expectedSupportBase) == 0o700, "Application Support dir is 0700")
        check(try posixMode(of: appSupport) == 0o700, "Application Support bundleID dir is 0700")

        let caches = AppPaths.caches(bundleID: bundleID, environment: env)
        let expectedCachesBase = resolvedProfile.appendingPathComponent("Caches", isDirectory: true)
        let expectedCaches = expectedCachesBase.appendingPathComponent(bundleID, isDirectory: true)
        check(caches.path == expectedCaches.path, "caches routes under override")
        check(fm.fileExists(atPath: caches.path), "caches folder exists")
        check(try posixMode(of: expectedCachesBase) == 0o700, "Caches dir is 0700")
        check(try posixMode(of: caches) == 0o700, "Caches bundleID dir is 0700")

        let snippets = AppPaths.contentFolder(nil, named: "Snippets", bundleID: bundleID, environment: env)
        check(
            snippets.path == expectedSupport.appending(path: "Snippets", directoryHint: .isDirectory).path,
            "default contentFolder routes inside override Application Support")
        check(
            AppPaths.contentFolderSetting(for: snippets, named: "Snippets", bundleID: bundleID, environment: env)
                == nil,
            "contentFolderSetting returns nil for override default folder")

        let custom = scratch.appendingPathComponent("custom-snippets", isDirectory: true)
        check(
            AppPaths.contentFolder(custom.path, named: "Snippets", bundleID: bundleID, environment: env).path
                == custom.standardizedFileURL.resolvingSymlinksInPath().path,
            "explicit chosen contentFolder still wins over override default")
        check(
            AppPaths.contentFolderSetting(for: custom, named: "Snippets", bundleID: bundleID, environment: env)
                != nil,
            "contentFolderSetting stores non-default folder")
    }

    private static func testTildeAndSymlinkResolution() throws {
        let scratch = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let target = scratch.appendingPathComponent("real-profile", isDirectory: true)
        let link = scratch.appendingPathComponent("link-profile", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let resolvedTarget = target.standardizedFileURL.resolvingSymlinksInPath()
        let symlinkEnv = [AppPaths.configDirEnvironmentKey: link.path]
        check(
            AppPaths.overrideRoot(from: symlinkEnv)?.path == resolvedTarget.path,
            "overrideRoot resolves symlinks")
        check(
            AppPaths.settingsFile(bundleID: "com.sauravsz.szcast", environment: symlinkEnv).path
                == resolvedTarget.appending(path: "settings.json").path,
            "settingsFile resolves symlinked override root")

        let tildeSuffix = ".szcast-app-paths-test-\(UUID().uuidString)"
        let home = FileManager.default.homeDirectoryForCurrentUser
        let tildeDir = home.appendingPathComponent(tildeSuffix, isDirectory: true)
        let tildeEnv = [AppPaths.configDirEnvironmentKey: "~/\(tildeSuffix)"]
        let resolvedTilde = tildeDir.standardizedFileURL.resolvingSymlinksInPath()
        check(
            AppPaths.overrideRoot(from: tildeEnv)?.path == resolvedTilde.path,
            "overrideRoot expands ~/ paths without touching disk")
    }

    private static func testPreexistingLoosePermissionsTightened() throws {
        let scratch = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let loose = scratch.appendingPathComponent("loose-profile", isDirectory: true)
        try FileManager.default.createDirectory(
            at: loose, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let env = [AppPaths.configDirEnvironmentKey: loose.path]
        _ = AppPaths.settingsFile(bundleID: "com.sauravsz.szcast", environment: env)
        check(try posixMode(of: loose) == 0o700, "pre-existing override dir tightened to 0700")
    }

    private static func testRegularFileIsNotMutated() throws {
        let scratch = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let file = scratch.appendingPathComponent("not-a-dir")
        try Data("keep".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let env = [AppPaths.configDirEnvironmentKey: file.path]
        _ = AppPaths.settingsFile(bundleID: "com.sauravsz.szcast", environment: env)
        check(try posixMode(of: file) == 0o644, "regular file permissions are not mutated")
    }
}
