import Foundation

@main
@MainActor
struct CompletionProjectTest {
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

    private static func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    @discardableResult
    private static func git(
        _ args: [String],
        in directory: URL,
        envExtra: [String: String] = [:]
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        env["GIT_AUTHOR_NAME"] = "Test"
        env["GIT_AUTHOR_EMAIL"] = "test@example.com"
        env["GIT_COMMITTER_NAME"] = "Test"
        env["GIT_COMMITTER_EMAIL"] = "test@example.com"
        for (key, value) in envExtra {
            env[key] = value
        }
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw NSError(
                domain: "GitTest",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(text)"])
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func main() async {
        await testGitRepoFilesBranchesTagsRemotesAndWorktree()
        await testNPMScriptsAndTaskRunners()
        await testSkillsAndProjectOverride()
        await testDocsAndDisabledProviders()
        await testNonGitWalkAndSensitiveFiltering()
        await testTerminalContextResolverAndSubprocessTimeout()
        await testFoldersFrontmatterBlockAndPriority()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    private static func testGitRepoFilesBranchesTagsRemotesAndWorktree() async {
        do {
            let root = try makeTempDir(prefix: "proj-git")
            let worktree = try makeTempDir(prefix: "proj-wt")
            let home = try makeTempDir(prefix: "proj-home")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: worktree)
                try? FileManager.default.removeItem(at: home)
            }

            try FileManager.default.removeItem(at: worktree)

            try git(["init", "-b", "main"], in: root)
            try write("ignored.log\nbuild/\n", to: root.appendingPathComponent(".gitignore"))
            try write("print(\"hi\")\n", to: root.appendingPathComponent("src/main.swift"))
            try write("env\n", to: root.appendingPathComponent("environment.swift"))
            try write("SECRET=1\n", to: root.appendingPathComponent(".env"))
            try write("log\n", to: root.appendingPathComponent("ignored.log"))
            try write("secret\n", to: root.appendingPathComponent("vault.kdbx"))
            try git(["add", ".gitignore", "src/main.swift", "environment.swift"], in: root)
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let recentISO = ISO8601DateFormatter().string(from: now.addingTimeInterval(-86_400 * 5))
            try git(
                ["commit", "-m", "initial"],
                in: root,
                envExtra: ["GIT_AUTHOR_DATE": recentISO, "GIT_COMMITTER_DATE": recentISO])

            // Create an old branch (> 90 days ago).
            try git(["checkout", "-b", "old-feature"], in: root)
            let oldISO = ISO8601DateFormatter().string(from: now.addingTimeInterval(-86_400 * 200))
            try write("old\n", to: root.appendingPathComponent("old.txt"))
            try git(["add", "old.txt"], in: root)
            try git(
                ["commit", "-m", "old commit"],
                in: root,
                envExtra: ["GIT_AUTHOR_DATE": oldISO, "GIT_COMMITTER_DATE": oldISO])

            try git(["checkout", "main"], in: root)
            try git(["tag", "v1.0.0"], in: root)
            try git(["remote", "add", "origin", "https://example.com/org/repo.git"], in: root)

            // Add untracked non-ignored file + modify tracked file.
            try write("untracked\n", to: root.appendingPathComponent("notes.txt"))
            try write("print(\"modified\")\n", to: root.appendingPathComponent("src/main.swift"))

            // Create a linked git worktree.
            try git(["worktree", "add", worktree.path, "HEAD"], in: root)

            let scanner = CompletionProjectScanner(homeDirectory: home, now: { now })

            // Default config: maxBranchAgeDays nil -> 90 days, relative fileInsertionMode.
            let defaultConfig = CompletionResolvedConfig(
                includePaths: ["ignored.log"])
            let scan = await scanner.scan(projectRoot: root, config: defaultConfig)

            let fileItems = scan.items.filter { $0.source == .files }
            let fileLabels = fileItems.map(\.label)
            expect(fileLabels.contains("src/main.swift"), "@file includes tracked file")
            expect(fileLabels.contains("environment.swift"), "@file keeps environment.swift")
            expect(fileLabels.contains("notes.txt"), "@file includes untracked non-ignored file")
            expect(fileLabels.contains("ignored.log"), "@file includes explicit include_paths entry")
            expect(!fileLabels.contains(".env"), "@file excludes .env")
            expect(!fileLabels.contains("vault.kdbx"), "@file excludes .kdbx")
            expect(fileItems.first?.label == "src/main.swift" || fileItems.first?.label == "notes.txt",
                   "modified/untracked file ranked first")

            // Test atRelative and absolute fileInsertionMode.
            let atConfig = CompletionResolvedConfig(fileInsertionMode: .atRelative)
            let atScan = await scanner.scan(projectRoot: root, config: atConfig, allowedSources: [.files])
            let atMain = atScan.items.first(where: { $0.label == "src/main.swift" })
            expect(atMain?.insertionText == "@src/main.swift", "fileInsertionMode .atRelative prefixes @")

            let absConfig = CompletionResolvedConfig(fileInsertionMode: .absolute)
            let absScan = await scanner.scan(projectRoot: root, config: absConfig, allowedSources: [.files])
            let absMain = absScan.items.first(where: { $0.label == "src/main.swift" })
            expect(
                absMain?.insertionText == root.standardizedFileURL.appendingPathComponent("src/main.swift").path,
                "fileInsertionMode .absolute emits full path"
            )

            // Default 90-day cutoff excludes old-feature, keeps main.
            let branchLabels = scan.items.filter { $0.source == .branch }.map(\.label)
            expect(branchLabels.contains("main"), "fresh branch main included")
            expect(!branchLabels.contains("old-feature"), "stale branch > 90d excluded by default")

            // maxBranchAgeDays = 0 returns all branches including old-feature.
            let allBranchConfig = CompletionResolvedConfig(maxBranchAgeDays: 0)
            let allBranchScan = await scanner.scan(
                projectRoot: root,
                config: allBranchConfig,
                allowedSources: [.branch])
            let allBranchLabels = allBranchScan.items.map(\.label)
            expect(allBranchLabels.contains("main") && allBranchLabels.contains("old-feature"),
                   "maxBranchAgeDays = 0 includes all branches")
            expect(allBranchScan.scannedSources == [.branch], "only .branch scanned when allowedSources = [.branch]")

            // Tags and remotes.
            let tagLabels = scan.items.filter { $0.source == .tag }.map(\.label)
            expect(tagLabels.contains("v1.0.0"), "@tag includes v1.0.0")

            let remoteItems = scan.items.filter { $0.source == .remote }
            expect(remoteItems.first?.label == "origin", "@remote includes origin")
            expect(remoteItems.first?.description?.contains("https://example.com/org/repo.git") == true,
                   "@remote captures remote URL")

            // @git alone aggregates branches, tags, and remotes.
            let gitOnlyScan = await scanner.scan(
                projectRoot: root,
                config: .default,
                allowedSources: [.git])
            expect(gitOnlyScan.items.contains(where: { $0.source == .branch }), "@git scans branches")
            expect(gitOnlyScan.items.contains(where: { $0.source == .tag }), "@git scans tags")
            expect(gitOnlyScan.items.contains(where: { $0.source == .remote }), "@git scans remotes")
            expect(!gitOnlyScan.scannedSources.contains(.files), "@git-only skips @file")
            expect(!gitOnlyScan.scannedSources.contains(.npm), "@git-only skips @npm")

            // Linked worktree support.
            let wtScan = await scanner.scan(
                projectRoot: worktree,
                config: allBranchConfig,
                allowedSources: [.files, .git])
            expect(wtScan.items.contains(where: { $0.source == .files && $0.label == "src/main.swift" }),
                   "linked worktree scans files")
            expect(wtScan.items.contains(where: { $0.source == .branch && $0.label == "old-feature" }),
                   "linked worktree scans branches")
            expect(wtScan.items.contains(where: { $0.source == .tag && $0.label == "v1.0.0" }),
                   "linked worktree scans tags")
            expect(wtScan.items.contains(where: { $0.source == .remote && $0.label == "origin" }),
                   "linked worktree scans remotes")
        } catch {
            expect(false, "git repo test failed: \(error)")
        }
    }

    private static func testNPMScriptsAndTaskRunners() async {
        do {
            let root = try makeTempDir(prefix: "proj-tasks")
            let home = try makeTempDir(prefix: "proj-tasks-home")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: home)
            }

            try write(
                """
                {
                  "name": "demo",
                  "scripts": {
                    "dev": "vite",
                    "test": "vitest run",
                    "build": "tsc && vite build"
                  }
                }
                """,
                to: root.appendingPathComponent("package.json"))

            try write(
                """
                .PHONY: build clean
                FOO := bar

                # Compile binary
                build:
                \tswift build

                test: ## Run unit tests
                \tswift test

                %.o: %.c
                \tcc -c $<
                """,
                to: root.appendingPathComponent("Makefile"))

            try write(
                """
                set shell := ["zsh", "-cu"]
                alias b := build_all

                # Format repository
                fmt:
                    swiftlint

                @lint arg:
                    echo {{arg}}
                """,
                to: root.appendingPathComponent("Justfile"))

            try write(
                """
                version: '3'
                tasks:
                  deploy:
                    desc: Deploy production
                    cmds:
                      - echo deploying
                  db:migrate:
                    cmds:
                      - echo migrating
                other:
                  ignored: true
                """,
                to: root.appendingPathComponent("Taskfile.yml"))

            let scanner = CompletionProjectScanner(homeDirectory: home)
            let scan = await scanner.scan(
                projectRoot: root,
                config: .default,
                allowedSources: [.npm, .make])

            let npm = scan.items.filter { $0.source == .npm }
            expect(npm.map(\.label) == ["build", "dev", "test"], "@npm scripts sorted")
            expect(npm.first(where: { $0.label == "test" })?.insertionText == "npm run test", "@npm inserts npm run")
            expect(npm.first(where: { $0.label == "test" })?.description == "vitest run", "@npm keeps script command")

            let make = scan.items.filter { $0.source == .make }
            let makeLabels = make.map(\.label)
            expect(makeLabels.contains("build") && makeLabels.contains("test"), "Makefile targets parsed")
            expect(!makeLabels.contains(".PHONY") && !makeLabels.contains("FOO"), "Makefile skips .PHONY and vars")
            expect(!makeLabels.contains("%.o"), "Makefile skips pattern rules")
            expect(make.first(where: { $0.label == "test" })?.description == "Run unit tests", "Makefile inline ## desc")
            expect(make.first(where: { $0.label == "build" })?.description == "Compile binary", "Makefile preceding # desc")
            expect(make.contains(where: { $0.label == "fmt" && $0.insertionText == "just fmt" }), "Justfile recipe parsed")
            expect(make.contains(where: { $0.label == "lint" && $0.insertionText == "just lint" }), "Justfile @quiet parsed")
            expect(!make.contains(where: { $0.label == "set" || $0.label == "alias" }), "Justfile skips directives")
            expect(make.contains(where: { $0.label == "deploy" && $0.insertionText == "task deploy" }), "Taskfile parsed")
            expect(make.first(where: { $0.label == "deploy" })?.description == "Deploy production", "Taskfile desc parsed")
            expect(make.contains(where: { $0.label == "db:migrate" }), "Taskfile namespaced task parsed")
            expect(!make.contains(where: { $0.label == "ignored" }), "Taskfile ignores keys outside tasks:")

            // Malformed package.json should safely return empty.
            try write("{bad json", to: root.appendingPathComponent("package.json"))
            let broken = await scanner.scan(projectRoot: root, config: .default, allowedSources: [.npm])
            expect(broken.items.isEmpty, "malformed package.json yields empty items safely")
        } catch {
            expect(false, "npm/make test failed: \(error)")
        }
    }

    private static func testSkillsAndProjectOverride() async {
        do {
            let root = try makeTempDir(prefix: "proj-skills")
            let home = try makeTempDir(prefix: "proj-skills-home")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: home)
            }

            let globalShared = home.appendingPathComponent(".claude/skills/shared/SKILL.md")
            try write(
                """
                ---
                name: shared-tool
                description: Global version
                ---
                body
                """,
                to: globalShared)
            try write(
                """
                ---
                name: global-only
                description: Always available
                ---
                """,
                to: home.appendingPathComponent(".agents/skills/global-only/SKILL.md"))

            let projectShared = root.appendingPathComponent(".codex/skills/shared/SKILL.md")
            try write(
                """
                ---
                name: shared-tool
                description: Project override version
                ---
                body
                """,
                to: projectShared)
            try write(
                "# no frontmatter\n",
                to: root.appendingPathComponent(".agents/skills/folder-fallback/SKILL.md"))

            let pathScanner = CompletionProjectScanner(homeDirectory: home, skillInsertionMode: .path)
            let scan = await pathScanner.scan(projectRoot: root, config: .default, allowedSources: [.skills])
            let skills = scan.items.filter { $0.source == .skills }
            expect(skills.count == 3, "3 unique skills discovered (got \(skills.count))")
            let shared = skills.first(where: { $0.label == "shared-tool" })
            expect(shared?.description == "Project override version", "project skill overrides global on matching name")
            expect(shared?.insertionText == projectShared.standardizedFileURL.path, "default skillInsertionMode is path")
            expect(skills.contains(where: { $0.label == "folder-fallback" }), "folder name fallback when no frontmatter")

            let nameScanner = CompletionProjectScanner(homeDirectory: home, skillInsertionMode: .name)
            let globalOnly = await nameScanner.scan(projectRoot: nil, config: .default, allowedSources: [.skills])
            expect(globalOnly.items.count == 2, "global skills scanned even when projectRoot is nil")
            expect(
                globalOnly.items.first(where: { $0.label == "global-only" })?.insertionText == "global-only",
                "skillInsertionMode .name inserts skill name"
            )
        } catch {
            expect(false, "skills test failed: \(error)")
        }
    }

    private static func testDocsAndDisabledProviders() async {
        do {
            let root = try makeTempDir(prefix: "proj-docs")
            let home = try makeTempDir(prefix: "proj-docs-home")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: home)
            }

            try write("claude\n", to: root.appendingPathComponent("CLAUDE.md"))
            try write("agents\n", to: root.appendingPathComponent("agents.md"))
            try write("readme\n", to: root.appendingPathComponent("README.md"))
            try write("other\n", to: root.appendingPathComponent("NOTES.md"))
            try write(#"{"scripts":{"dev":"echo hi"}}"#, to: root.appendingPathComponent("package.json"))
            try write("build:\n\techo ok\n", to: root.appendingPathComponent("Makefile"))

            let scanner = CompletionProjectScanner(homeDirectory: home)
            let docsOnly = await scanner.scan(projectRoot: root, config: .default, allowedSources: [.docs])
            expect(docsOnly.scannedSources == [.docs], "disabled providers omitted from scannedSources")
            expect(docsOnly.items.map(\.label) == ["CLAUDE.md", "README.md", "agents.md"],
                   "case-insensitive doc lookup preserves exact on-disk casing")
            expect(!docsOnly.items.contains(where: { $0.source == .npm || $0.source == .make || $0.source == .files }),
                   "disabled npm/make/files emit zero items")

            let noneAllowed = await scanner.scan(projectRoot: root, config: .default, allowedSources: [])
            expect(noneAllowed.scannedSources.isEmpty && noneAllowed.items.isEmpty && noneAllowed.repoFiles.isEmpty,
                   "empty allowedSources performs zero scanning")
        } catch {
            expect(false, "docs/disabled providers test failed: \(error)")
        }
    }

    private static func testNonGitWalkAndSensitiveFiltering() async {
        do {
            let root = try makeTempDir(prefix: "proj-nongit")
            let home = try makeTempDir(prefix: "proj-nongit-home")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: home)
            }

            try write("ok\n", to: root.appendingPathComponent("src/index.ts"))
            try write("env\n", to: root.appendingPathComponent("environment.swift"))
            try write("skip\n", to: root.appendingPathComponent("node_modules/pkg/index.js"))
            try write("skip\n", to: root.appendingPathComponent(".build/debug/app"))
            try write("secret\n", to: root.appendingPathComponent(".env.local"))
            try write("secret\n", to: root.appendingPathComponent("accounts.json"))
            try write("secret\n", to: root.appendingPathComponent("totp-backup.2fas"))
            try write("secret\n", to: root.appendingPathComponent("id_ed25519"))

            let scanner = CompletionProjectScanner(homeDirectory: home)
            let scan = await scanner.scan(projectRoot: root, config: .default, allowedSources: [.files])
            let fileLabels = scan.items.filter { $0.badge == "FILE" }.map(\.label)
            let dirLabels = scan.items.filter { $0.badge == "DIR" }.map(\.label)
            expect(fileLabels == ["environment.swift", "src/index.ts"],
                   "non-git walk skips ignored/hidden/sensitive files (got \(fileLabels))")
            expect(dirLabels == ["src/"],
                   "non-git walk includes safe project folders (got \(dirLabels))")
        } catch {
            expect(false, "non-git walk test failed: \(error)")
        }
    }

    private static func testTerminalContextResolverAndSubprocessTimeout() async {
        let resolver = TerminalContextResolver()
        let nonTerminal = TerminalAppDescriptor(
            bundleID: "com.apple.Safari",
            localizedName: "Safari",
            processIdentifier: 12345)
        let res = await resolver.resolve(app: nonTerminal)
        expect(res.cwd == nil && res.source == "none", "non-terminal returns nil CWD cleanly")

        let tempPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let rexProcessJSON = Data("""
        {"foreground":{"pid":100,"cwd":"\(tempPath)"},"ancestors":[{"pid":50,"cwd":"/"}],"child":{"pid":1,"cwd":"/"}}
        """.utf8)
        expect(
            TerminalContextResolver.parseRexProcessCWD(from: rexProcessJSON)?.path == tempPath,
            "rex process JSON parses foreground.cwd"
        )

        let rexPwdJSON = Data(#"{"pwd":"file://localhost\#(tempPath)"}"#.utf8)
        expect(
            TerminalContextResolver.parseRexPwdCWD(from: rexPwdJSON)?.path == tempPath,
            "rex pwd JSON parses file:// URL"
        )

        let wezJSON = Data("""
        [{"is_active":false,"cwd":"/"},{"is_active":true,"cwd":"file://host\(tempPath)"}]
        """.utf8)
        expect(
            TerminalContextResolver.parseWezTermCWD(from: wezJSON)?.path == tempPath,
            "wezterm JSON prefers active pane cwd"
        )

        // Subprocess timeout guard: sleep 5 must be killed quickly (< 2s).
        let start = ContinuousClock.now
        let output = await CompletionSubprocess.run(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["5"],
            timeout: 0.25)
        let elapsed = ContinuousClock.now - start
        expect(output?.timedOut == true, "subprocess timeout marks output as timedOut")
        expect(elapsed < .seconds(2), "subprocess timeout terminates promptly (elapsed \(elapsed))")
    }

    private static func testFoldersFrontmatterBlockAndPriority() async {
        // YAML block scalar, BOM, nested metadata key should not clobber top-level name/description.
        let yaml = """
        \u{FEFF}
        ---
        name: deploy-app
        description: >-
          Deploy the staging stack
          safely with checks.
        metadata:
          name: nested-wrong
          description: nested-wrong-desc
        ---
        # Body
        """
        let meta = CompletionProjectScanner.parseSkillFrontmatter(yaml)
        expect(meta.name == "deploy-app", "frontmatter ignores nested metadata.name & BOM")
        expect(
            meta.description == "Deploy the staging stack safely with checks.",
            "frontmatter folds YAML >- block scalar cleanly")

        // Project folders emitted + nested skill discovered + earlier project root (.claude) wins over .codex.
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("szcast-proj-ext-\(UUID().uuidString)", isDirectory: true)
        let home = fm.temporaryDirectory.appendingPathComponent("szcast-home-ext-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: home)
        }
        try? fm.createDirectory(at: root.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true)
        try? Data("print(1)".utf8).write(to: root.appendingPathComponent("Sources/Core/App.swift"))
        try? fm.createDirectory(at: root.appendingPathComponent(".claude/skills/prio"), withIntermediateDirectories: true)
        try? Data("---\nname: prio\ndescription: Claude wins\n---\n".utf8)
            .write(to: root.appendingPathComponent(".claude/skills/prio/SKILL.md"))
        try? fm.createDirectory(at: root.appendingPathComponent(".codex/skills/prio"), withIntermediateDirectories: true)
        try? Data("---\nname: prio\ndescription: Codex loses\n---\n".utf8)
            .write(to: root.appendingPathComponent(".codex/skills/prio/SKILL.md"))
        try? fm.createDirectory(
            at: root.appendingPathComponent(".agents/skills/group/nested-sk"),
            withIntermediateDirectories: true)
        try? Data("---\nname: nested-sk\ndescription: Nested skill\n---\n".utf8)
            .write(to: root.appendingPathComponent(".agents/skills/group/nested-sk/SKILL.md"))

        let scanner = CompletionProjectScanner(homeDirectory: home, skillInsertionMode: .name)
        let res = await scanner.scan(projectRoot: root, config: .default, allowedSources: [.files, .skills])
        expect(
            res.items.contains(where: { $0.badge == "DIR" && $0.label == "Sources/" }),
            "non-git project emits DIR folder item")
        let prio = res.items.first(where: { $0.source == .skills && $0.label == "prio" })
        expect(prio?.description == "Claude wins", "earlier project skill root (.claude) wins over .codex")
        expect(
            res.items.contains(where: { $0.source == .skills && $0.label == "nested-sk" }),
            "depth-2 nested skill discovered")
    }
}
