import Foundation
import os

@main
@MainActor
struct CompletionPathTest {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func createDir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private static func createFile(_ url: URL) throws {
        try createDir(url.deletingLastPathComponent())
        try Data("x".utf8).write(to: url)
    }

    static func main() async {
        testQueryParsing()
        testAbbreviatedSegmentsAndExactCasing()
        testHiddenDotRule()
        testRepoDeepMatching()
        testTCCProtectedFoldersAndPermissionErrors()
        testRelativePrefixesWithAndWithoutCWD()
        testLargeDirectoryCap()
        testSensitivePathFiltering()
        testNoLearningHistoryFlag()
        await testAsyncPathService()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    private static func testQueryParsing() {
        let tilde = CompletionPathQuery.parse("~/.co/nv/l/p")
        expect(tilde?.prefix == .tilde, "tilde prefix parsed")
        expect(tilde?.directorySegments == [".co", "nv", "l"], "tilde dir segments")
        expect(tilde?.partialSegment == "p", "tilde partial segment")
        expect(tilde?.hasTrailingSlash == false, "tilde no trailing slash")
        expect(tilde?.showsHiddenEntries == false, "final segment p hides dotfiles")

        let hiddenLeaf = CompletionPathQuery.parse("~/.co/.l")
        expect(hiddenLeaf?.showsHiddenEntries == true, "partial segment starting with dot shows hidden")

        let trailing = CompletionPathQuery.parse("~/dev/repo/")
        expect(trailing?.directorySegments == ["dev", "repo"], "trailing slash keeps all segments as dir")
        expect(trailing?.partialSegment == "", "trailing slash leaves partial empty")
        expect(trailing?.hasTrailingSlash == true, "trailing slash flag set")

        let root = CompletionPathQuery.parse("/")
        expect(root?.prefix == .absolute && root?.directorySegments.isEmpty == true, "root slash parsed")

        let relCur = CompletionPathQuery.parse("./src/M")
        expect(relCur?.prefix == .relativeCurrent && relCur?.requiresWorkingDirectory == true, "./ requires CWD")
        expect(relCur?.directorySegments == ["src"] && relCur?.partialSegment == "M", "./ segments parsed")

        let relPar = CompletionPathQuery.parse("../other/")
        expect(relPar?.prefix == .relativeParent && relPar?.requiresWorkingDirectory == true, "../ requires CWD")
        expect(relPar?.directorySegments == ["other"] && relPar?.partialSegment == "", "../ trailing slash")

        expect(CompletionPathQuery.parse("plain") == nil, "non-path query returns nil")
        expect(CompletionPathQuery.parse("@file foo") == nil, "scoped query returns nil")
    }

    private static func testAbbreviatedSegmentsAndExactCasing() {
        do {
            let home = try makeTempDir(prefix: "path-abbr")
            defer { try? FileManager.default.removeItem(at: home) }

            try createDir(home.appendingPathComponent(".codex/skills"))
            try createDir(home.appendingPathComponent(".config/nvim/lua/plugins"))
            try createFile(home.appendingPathComponent(".config/nvim/lua/plugins/Alpha.lua"))
            try createDir(home.appendingPathComponent("Dev/MyRepo/Docs"))
            try createFile(home.appendingPathComponent("Dev/MyRepo/Docs/README.md"))

            let service = CompletionPathService(homeDirectory: home)
            let abbrItems = service.completeSync(
                rawPath: "~/.co/nv/l/p",
                currentWorkingDirectory: nil,
                projectRoot: nil,
                repoFiles: [])
            expect(abbrItems.count == 1, "abbreviated ~/.co/nv/l/p finds plugins despite .codex sibling")
            expect(abbrItems.first?.label == "~/.config/nvim/lua/plugins/", "trailing slash on directory")
            expect(abbrItems.first?.insertionText == "~/.config/nvim/lua/plugins/", "insertion preserves ~/ prefix")
            expect(abbrItems.first?.isRecordableInLearning == false, "path item never recorded in learning")

            let casingItems = service.completeSync(
                rawPath: "~/dev/myrepo/docs/read",
                currentWorkingDirectory: nil,
                projectRoot: nil,
                repoFiles: [])
            expect(casingItems.count == 1, "case-insensitive segment walk finds README.md")
            expect(
                casingItems.first?.label == "~/Dev/MyRepo/Docs/README.md",
                "exact on-disk casing preserved across all segments (got \(casingItems.first?.label ?? "nil"))"
            )
            expect(casingItems.first?.insertionText == "~/Dev/MyRepo/Docs/README.md", "file has no trailing slash")
        } catch {
            expect(false, "abbreviated segment test failed: \(error)")
        }
    }

    private static func testHiddenDotRule() {
        do {
            let home = try makeTempDir(prefix: "path-dot")
            defer { try? FileManager.default.removeItem(at: home) }

            try createDir(home.appendingPathComponent(".secretdir"))
            try createFile(home.appendingPathComponent(".hiddenfile"))
            try createDir(home.appendingPathComponent("VisibleDir"))
            try createFile(home.appendingPathComponent("visible.txt"))

            let service = CompletionPathService(homeDirectory: home)
            let normalItems = service.completeSync(
                rawPath: "~/",
                currentWorkingDirectory: nil,
                projectRoot: nil,
                repoFiles: [])
            let normalNames = normalItems.map(\.key)
            expect(normalNames.contains("VisibleDir"), "visible dir included")
            expect(normalNames.contains("visible.txt"), "visible file included")
            expect(!normalNames.contains(".secretdir"), "hidden dir excluded without leading dot")
            expect(!normalNames.contains(".hiddenfile"), "hidden file excluded without leading dot")
            expect(!normalNames.contains(".") && !normalNames.contains(".."), ". and .. never returned")

            let dotItems = service.completeSync(
                rawPath: "~/.",
                currentWorkingDirectory: nil,
                projectRoot: nil,
                repoFiles: [])
            let dotNames = dotItems.map(\.key)
            expect(dotNames.contains(".secretdir"), "hidden dir included with leading dot")
            expect(dotNames.contains(".hiddenfile"), "hidden file included with leading dot")
            expect(!dotNames.contains("VisibleDir"), "non-dot entries excluded when typing .")
            expect(!dotNames.contains(".") && !dotNames.contains(".."), ". and .. still excluded")

            expect(
                CompletionPathMatcher.segmentScore(candidate: ".config", pattern: "con") == nil,
                "segmentScore blocks dotfile without leading dot"
            )
            expect(
                CompletionPathMatcher.segmentScore(candidate: ".config", pattern: ".co") != nil,
                "segmentScore allows dotfile with leading dot"
            )
        } catch {
            expect(false, "hidden dot rule test failed: \(error)")
        }
    }

    private static func testRepoDeepMatching() {
        do {
            let home = try makeTempDir(prefix: "path-deep")
            defer { try? FileManager.default.removeItem(at: home) }

            let repo = home.appendingPathComponent("dev/repo", isDirectory: true)
            try createFile(repo.appendingPathComponent("docs/REFERENCE.md"))
            try createFile(repo.appendingPathComponent("Sources/RefHelper.swift"))
            try createFile(repo.appendingPathComponent(".github/ref-ci.yml"))
            try createFile(repo.appendingPathComponent(".env.ref"))

            let repoFiles = [
                "docs/REFERENCE.md",
                "Sources/RefHelper.swift",
                ".github/ref-ci.yml",
                ".env.ref"
            ]

            let service = CompletionPathService(homeDirectory: home)
            let matches = service.completeSync(
                rawPath: "~/dev/repo/ref",
                currentWorkingDirectory: nil,
                projectRoot: repo,
                repoFiles: repoFiles)
            let labels = matches.map(\.label)
            expect(labels.contains("~/dev/repo/docs/REFERENCE.md"), "repo-deep match finds docs/REFERENCE.md")
            expect(labels.contains("~/dev/repo/Sources/RefHelper.swift"), "repo-deep match finds Sources/RefHelper.swift")
            expect(!labels.contains("~/dev/repo/.github/ref-ci.yml"), "hidden repo-deep path excluded without leading dot")
            expect(!labels.contains("~/dev/repo/.env.ref"), "sensitive .env file excluded from repo-deep match")
            expect(matches.allSatisfy { !$0.isRecordableInLearning }, "repo-deep items non-recordable")

            // Direct helper test with scoped subdirectory.
            let scoped = CompletionPathMatcher.matchRepoDeepPaths(
                relativePaths: repoFiles,
                pattern: "ref",
                displayPrefix: .tilde,
                baseDisplaySegments: ["dev", "repo", "docs"],
                repoRootPath: repo.path,
                scopedSubdirectory: "docs")
            expect(scoped.count == 1, "scoped subdir restricts repo-deep matches")
            expect(scoped.first?.relativeDisplayPath == "~/dev/repo/docs/REFERENCE.md", "scoped display path exact")

            // Leading dot enables hidden repo-deep path while still excluding sensitive .env.
            let hiddenDeep = CompletionPathMatcher.matchRepoDeepPaths(
                relativePaths: repoFiles,
                pattern: ".git",
                displayPrefix: .tilde,
                baseDisplaySegments: ["dev", "repo"],
                repoRootPath: repo.path)
            expect(hiddenDeep.contains(where: { $0.relativeDisplayPath.contains(".github") }), "dot pattern unlocks .github")
            expect(!hiddenDeep.contains(where: { $0.relativeDisplayPath.contains(".env") }), "sensitive .env always blocked")
        } catch {
            expect(false, "repo-deep test failed: \(error)")
        }
    }

    private static func testTCCProtectedFoldersAndPermissionErrors() {
        let virtualHome = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        expect(
            CompletionPathMatcher.tccProtectedFolder(
                forAbsolutePath: "/Users/example/Desktop",
                homeDirectory: virtualHome)?.displayName == "Desktop",
            "Desktop detected as TCC protected"
        )
        expect(
            CompletionPathMatcher.tccProtectedFolder(
                forAbsolutePath: "/Users/example/Documents/notes/sub",
                homeDirectory: virtualHome)?.displayName == "Documents",
            "Documents descendant detected as TCC protected"
        )
        expect(
            CompletionPathMatcher.tccProtectedFolder(
                forAbsolutePath: "/Users/example/Downloads",
                homeDirectory: virtualHome)?.displayName == "Downloads",
            "Downloads detected as TCC protected"
        )
        expect(
            CompletionPathMatcher.tccProtectedFolder(
                forAbsolutePath: "/Users/example/Library/Mobile Documents/com~apple~CloudDocs",
                homeDirectory: virtualHome)?.displayName == "iCloud Drive",
            "iCloud Drive detected as TCC protected"
        )
        expect(
            CompletionPathMatcher.tccProtectedFolder(
                forAbsolutePath: "/Users/example/Projects",
                homeDirectory: virtualHome) == nil,
            "normal Projects dir is not TCC protected"
        )

        // Default service returns permission row instead of calling lister on TCC folder.
        let listerCalledForDesktop = OSAllocatedUnfairLock(initialState: false)
        let guardedService = CompletionPathService(
            homeDirectory: virtualHome,
            directoryLister: { url in
                if url.path == virtualHome.path {
                    return [
                        CompletionDirectoryEntry(name: "Desktop", isDirectory: true),
                        CompletionDirectoryEntry(name: "Documents", isDirectory: true),
                        CompletionDirectoryEntry(name: "Restricted", isDirectory: true)
                    ]
                }
                if url.path.contains("Desktop") {
                    listerCalledForDesktop.withLock { $0 = true }
                }
                return [CompletionDirectoryEntry(name: "file.txt", isDirectory: false)]
            })
        let desktopItems = guardedService.completeSync(
            rawPath: "~/Desktop/",
            currentWorkingDirectory: nil,
            projectRoot: nil,
            repoFiles: [])
        expect(!listerCalledForDesktop.withLock { $0 }, "protected folder not probed when permission unavailable")
        expect(desktopItems.count == 1, "single permission prompt row returned")
        expect(desktopItems.first?.kind == .permission, "row kind is .permission")
        expect(desktopItems.first?.label.contains("Desktop") == true, "permission row names Desktop")
        expect(desktopItems.first?.expansion == nil, "permission row has nil expansion so it won't paste text")
        expect(desktopItems.first?.isRecordableInLearning == false, "permission row not recordable")

        // When permission is allowed, listing proceeds; if OS returns EPERM, fallback permission row returned.
        let epermService = CompletionPathService(
            homeDirectory: virtualHome,
            canReadProtectedFolder: { _ in true },
            directoryLister: { url in
                if url.path == virtualHome.path {
                    return [
                        CompletionDirectoryEntry(name: "Documents", isDirectory: true),
                        CompletionDirectoryEntry(name: "Restricted", isDirectory: true)
                    ]
                }
                throw CompletionPathMatcher.DirectoryListError.permissionDenied
            })
        let deniedProtected = epermService.completeSync(
            rawPath: "~/Documents/",
            currentWorkingDirectory: nil,
            projectRoot: nil,
            repoFiles: [])
        expect(deniedProtected.first?.kind == .permission, "EPERM on protected folder emits .permission row")
        expect(deniedProtected.first?.label.contains("Documents") == true, "EPERM row names Documents")

        let deniedNormal = epermService.completeSync(
            rawPath: "~/Restricted/",
            currentWorkingDirectory: nil,
            projectRoot: nil,
            repoFiles: [])
        expect(deniedNormal.first?.kind == .permission, "EPERM on normal dir emits .permission row")
        expect(deniedNormal.first?.id.hasPrefix("path:permission:denied:") == true, "generic denied id")
    }

    private static func testRelativePrefixesWithAndWithoutCWD() {
        do {
            let parent = try makeTempDir(prefix: "path-rel")
            defer { try? FileManager.default.removeItem(at: parent) }

            let sibling = parent.appendingPathComponent("SiblingDir", isDirectory: true)
            let cwd = parent.appendingPathComponent("CurrentWork", isDirectory: true)
            try createDir(sibling)
            try createFile(cwd.appendingPathComponent("AppMain.swift"))

            let service = CompletionPathService(homeDirectory: parent)

            let missingCur = service.completeSync(
                rawPath: "./",
                currentWorkingDirectory: nil,
                projectRoot: nil,
                repoFiles: [])
            expect(missingCur.count == 1 && missingCur[0].kind == .permission, "./ without CWD shows hint row")
            expect(missingCur[0].label.contains("terminal"), "missing CWD hint mentions terminal")
            expect(missingCur[0].expansion == nil, "hint row does not insert text")

            let missingPar = service.completeSync(
                rawPath: "../",
                currentWorkingDirectory: nil,
                projectRoot: nil,
                repoFiles: [])
            expect(missingPar.count == 1 && missingPar[0].kind == .permission, "../ without CWD shows hint row")

            let curItems = service.completeSync(
                rawPath: "./app",
                currentWorkingDirectory: cwd,
                projectRoot: nil,
                repoFiles: [])
            expect(curItems.first?.label == "./AppMain.swift", "./ with CWD resolves exact casing")

            let parItems = service.completeSync(
                rawPath: "../sib",
                currentWorkingDirectory: cwd,
                projectRoot: nil,
                repoFiles: [])
            expect(parItems.first?.label == "../SiblingDir/", "../ with CWD resolves sibling dir with trailing /")
        } catch {
            expect(false, "relative prefix test failed: \(error)")
        }
    }

    private static func testLargeDirectoryCap() {
        let virtualHome = URL(fileURLWithPath: "/virtual/home", isDirectory: true)
        let syntheticEntries = (0..<1_500).map { idx in
            CompletionDirectoryEntry(name: String(format: "item-%04d.txt", idx), isDirectory: false)
        }
        let service = CompletionPathService(
            homeDirectory: virtualHome,
            maxEntries: 500,
            directoryLister: { _ in syntheticEntries })

        let items = service.completeSync(
            rawPath: "~/",
            currentWorkingDirectory: nil,
            projectRoot: nil,
            repoFiles: [])
        expect(items.count == 500, "large directory capped at 500 entries (got \(items.count))")
        expect(items.allSatisfy { !$0.isRecordableInLearning }, "capped entries all non-recordable")
    }

    private static func testSensitivePathFiltering() {
        let sensitive = [
            ".env",
            ".env.local",
            "config/.env.production",
            "secrets.env",
            "vault.kdbx",
            "legacy.kdb",
            "backup.2fas",
            "export.1pux",
            ".secrets.sealed",
            "accounts.json",
            "cert.pem",
            "id_rsa",
            "id_ed25519",
            "totp-export.json",
            "KeeSZ/db"
        ]
        for path in sensitive {
            expect(CompletionPathMatcher.isSensitivePath(path), "sensitive path blocked: \(path)")
        }

        let safe = [
            "Sources/environment.swift",
            "docs/dotenv-guide.md",
            "README.md",
            "src/app.ts"
        ]
        for path in safe {
            expect(!CompletionPathMatcher.isSensitivePath(path), "safe path allowed: \(path)")
        }
    }

    private static func testNoLearningHistoryFlag() {
        let pathItem = CompletionPathMatcher.pathItem(
            from: CompletionPathEntry(
                name: "main.swift",
                relativeDisplayPath: "~/repo/main.swift",
                absolutePath: "/Users/sz/repo/main.swift",
                isDirectory: false,
                isRepoDeepMatch: false))
        expect(!pathItem.isRecordableInLearning, "path item not recordable in learning")

        let permItem = CompletionPathMatcher.permissionItem(
            for: CompletionTCCFolder(
                relativePath: "Desktop",
                displayName: "Desktop",
                absolutePath: "/Users/sz/Desktop"))
        expect(!permItem.isRecordableInLearning, "permission item not recordable in learning")

        let hintItem = CompletionPathMatcher.missingCWDItem(prefix: .relativeCurrent)
        expect(!hintItem.isRecordableInLearning, "missing CWD hint item not recordable in learning")
    }

    private static func testAsyncPathService() async {
        do {
            let home = try makeTempDir(prefix: "path-async")
            defer { try? FileManager.default.removeItem(at: home) }
            try createFile(home.appendingPathComponent("alpha.txt"))
            try createFile(home.appendingPathComponent("beta.txt"))

            let service = CompletionPathService(homeDirectory: home)
            let items = await service.complete(
                rawPath: "~/al",
                currentWorkingDirectory: nil,
                projectRoot: nil,
                repoFiles: [])
            expect(items.count == 1 && items[0].label == "~/alpha.txt", "async complete returns matching item")
        } catch {
            expect(false, "async path service test failed: \(error)")
        }
    }
}
