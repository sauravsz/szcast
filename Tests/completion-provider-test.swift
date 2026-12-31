import Darwin
import Foundation
import os

@main
@MainActor
struct CompletionProviderTest {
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

    private static func makeRaw(
        id: String,
        label: String? = nil,
        command: String? = "echo ok",
        mode: String? = nil,
        ttl: Double? = nil,
        debounce: Double? = nil,
        scope: String? = nil,
        badge: String? = nil,
        description: String? = nil,
        emptyHint: String? = nil
    ) -> CompletionRawProviderConfig {
        CompletionRawProviderConfig(
            id: id,
            label: label,
            command: command,
            mode: mode,
            ttl: ttl,
            debounce: debounce,
            scope: scope,
            badge: badge,
            description: description,
            emptyHint: emptyHint)
    }

    private static func makeSpec(
        id: String,
        command: String,
        mode: CompletionProviderMode = .scan,
        ttl: TimeInterval = 30,
        debounceMS: Double = 150,
        scope: String? = nil,
        badge: String? = nil
    ) -> CompletionProviderSpec {
        CompletionProviderSpec(
            id: id,
            label: id,
            command: command,
            mode: mode,
            ttl: ttl,
            debounceMS: debounceMS,
            scope: scope ?? id,
            badge: badge ?? String(id.prefix(4)).uppercased(),
            description: nil,
            emptyHint: "No items")
    }

    private static func waitUntilDead(pid: pid_t, timeoutSeconds: TimeInterval = 0.8) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while ContinuousClock.now < deadline {
            if Darwin.kill(pid, 0) != 0 && errno == ESRCH {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return Darwin.kill(pid, 0) != 0 && errno == ESRCH
    }

    static func main() async {
        testValidationAndBuiltInShadowing()
        testInvalidBlockSkipAndValidateMerged()
        testJSONParsing()
        testTSVParsingAndCaps()
        await testScanExecutionEnvPathAndTTLCache()
        await testScanConcurrencyCapOfTwo()
        await testScanTimeoutAndCancellationOrphanCleanup()
        await testLiveModeEnvDebounceNoCacheStaleCancelAndTimeout()
        await testFailureHandling()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    // MARK: - Validation Tests

    private static func testValidationAndBuiltInShadowing() {
        for goodID in ["z", "jira", "gh-pr", "p1", "z9-test-2"] {
            let res = CompletionProviderSpec.validate(makeRaw(id: goodID))
            expect((try? res.get()) != nil, "valid id '\(goodID)' accepted")
        }

        for badID in ["", "-bad", "bad-", "Bad", "bad_id", "bad id", "@jira", "a/b", "  "] {
            let res = CompletionProviderSpec.validate(makeRaw(id: badID))
            if case .failure = res {
                passes += 1
            } else {
                failures += 1
                print("FAIL: invalid id '\(badID)' should be rejected")
            }
        }

        let builtInCollisions = [
            "file", "files", "f", "git", "g", "branch", "b", "br", "branches",
            "tag", "t", "tags", "remote", "r", "rem", "remotes",
            "npm", "n", "make", "m", "makefile",
            "skill", "skills", "s", "sk", "doc", "docs", "d", "ai", "markdown", "md",
            "user", "u", "snippet", "snippets", "manual",
            "script", "scripts", "sc", "run",
            "app", "apps", "a", "url", "urls", "l", "link", "links",
            "path", "paths", "p", "recent", "rec", "history"
        ]
        for reserved in builtInCollisions {
            let idRes = CompletionProviderSpec.validate(makeRaw(id: reserved))
            if case .failure = idRes {
                passes += 1
            } else {
                failures += 1
                print("FAIL: reserved id '\(reserved)' must be rejected")
            }
            let scopeRes = CompletionProviderSpec.validate(makeRaw(id: "custom-ok", scope: reserved))
            if case .failure = scopeRes {
                passes += 1
            } else {
                failures += 1
                print("FAIL: reserved scope '\(reserved)' must be rejected")
            }
        }

        if case .failure = CompletionProviderSpec.validate(makeRaw(id: "empty-cmd", command: "   ")) {
            passes += 1
        } else {
            failures += 1
            print("FAIL: empty command must be rejected")
        }

        if case .failure = CompletionProviderSpec.validate(makeRaw(id: "bad-mode", mode: "async")) {
            passes += 1
        } else {
            failures += 1
            print("FAIL: invalid mode must be rejected")
        }

        if case .success(let defaults) = CompletionProviderSpec.validate(makeRaw(id: "linear", ttl: -5, debounce: -10)) {
            expect(defaults.mode == .scan, "omitted mode defaults to scan")
            expect(defaults.scope == "linear", "omitted scope defaults to id")
            expect(defaults.label == "linear", "omitted label defaults to id")
            expect(defaults.badge == "LINE", "badge defaults to first 4 uppercased chars")
            expect(defaults.ttl == 0, "negative ttl clamped to 0")
            expect(defaults.debounceMS == 0, "negative debounce clamped to 0")
        } else {
            expect(false, "linear defaults should succeed")
        }

        if case .success(let rawDefaults) = CompletionProviderSpec.validate(
            makeRaw(id: "gh-issues", label: "GitHub", mode: "LIVE", badge: "github")
        ) {
            expect(rawDefaults.mode == .live, "LIVE mode parsed case-insensitively")
            expect(rawDefaults.ttl == 30, "default ttl is 30s")
            expect(rawDefaults.debounceMS == 150, "default debounce is 150ms")
            expect(rawDefaults.badge == "GITH", "explicit badge truncated to 4 chars uppercased")
        } else {
            expect(false, "gh-issues should succeed")
        }
    }

    private static func testInvalidBlockSkipAndValidateMerged() {
        let brokenBlock = [
            makeRaw(id: "jira", command: "echo j"),
            makeRaw(id: "bad_id", command: "echo bad"),
            makeRaw(id: "linear", command: "echo l")
        ]
        let skipped = CompletionProviderSpec.validateBlock(brokenBlock, sourceLabel: "project.toml")
        expect(skipped.providers.isEmpty, "invalid block skips ALL entries in block")
        expect(skipped.warnings.count == 1 && skipped.warnings[0].contains("project.toml"),
               "invalid block emits warning naming source")

        let dupIDBlock = [
            makeRaw(id: "jira", command: "echo 1"),
            makeRaw(id: "jira", command: "echo 2")
        ]
        expect(CompletionProviderSpec.validateBlock(dupIDBlock, sourceLabel: "dup.toml").providers.isEmpty,
               "duplicate id skips entire block")

        let dupScopeBlock = [
            makeRaw(id: "one", scope: "tk"),
            makeRaw(id: "two", scope: "tk")
        ]
        expect(CompletionProviderSpec.validateBlock(dupScopeBlock, sourceLabel: "scope.toml").providers.isEmpty,
               "duplicate scope skips entire block")

        let crossCollision = [
            makeRaw(id: "alpha", scope: "beta"),
            makeRaw(id: "beta", scope: "gamma")
        ]
        expect(CompletionProviderSpec.validateBlock(crossCollision, sourceLabel: "cross.toml").providers.isEmpty,
               "id/scope cross-collision skips entire block")

        let validBlock = [
            makeRaw(id: "jira", scope: "j", badge: "JIR"),
            makeRaw(id: "linear", scope: "lin")
        ]
        let ok = CompletionProviderSpec.validateBlock(validBlock, sourceLabel: "ok.toml")
        expect(ok.providers.count == 2 && ok.warnings.isEmpty, "valid block loads completely with no warnings")

        let merged = CompletionProviderSpec.validateMerged([
            makeRaw(id: "jira", command: "echo 1"),
            makeRaw(id: "git", command: "echo shadow"),
            makeRaw(id: "linear", command: "echo 2"),
            makeRaw(id: "jira", command: "echo dup")
        ])
        expect(merged.providers.map(\.id) == ["jira", "linear"],
               "validateMerged keeps valid providers in order and skips bad/duplicate entries")
        expect(merged.warnings.count == 2, "validateMerged warns for each skipped entry")
    }

    // MARK: - Output Parsing Tests

    private static func testJSONParsing() {
        let provider = makeSpec(id: "tickets", command: "noop", badge: "TCK")

        let arrayJSON = Data("""
        [
          {"label": "ENG-1", "key": "e1", "expansion": "ENG-1: Fix tap", "description": "Bug"},
          {"title": "ENG-2", "expand": "ENG-2: Add cache"},
          {"key": "e3", "expand": "ENG-3: Cleanup"},
          {"label": "Docs", "url": "https://example.com/docs", "description": "External"},
          {"label": "BadJS", "url": "javascript:alert(1)"},
          {"label": "BadFile", "url": "file:///etc/passwd"},
          {"label": "BadData", "url": "data:text/html,hi"},
          {"label": "Both", "expand": "x", "url": "https://example.com"},
          {"label": "Neither", "description": "missing payload"},
          {"label": "AliasBoth", "expand": "primary", "expansion": "secondary"},
          {"label": "Dup", "key": "dup", "expand": "first"},
          {"label": "Dup2", "key": "dup", "expand": "second"}
        ]
        """.utf8)
        let arrayParsed = CompletionProviderSpec.parseOutput(arrayJSON, provider: provider)
        expect(arrayParsed.items.count == 7, "JSON array keeps 7 valid rows (got \(arrayParsed.items.count))")
        expect(arrayParsed.warning != nil, "JSON array warns for skipped invalid rows")
        expect(arrayParsed.items[0].source == .custom("tickets") && arrayParsed.items[0].badge == "TCK",
               "JSON item carries custom source and badge")
        expect(arrayParsed.items[0].key == "e1" && arrayParsed.items[0].expansion == "ENG-1: Fix tap",
               "JSON expansion alias parsed")
        expect(arrayParsed.items[1].label == "ENG-2" && arrayParsed.items[1].key == "ENG-2",
               "JSON title fallback populates label and key")
        expect(arrayParsed.items[2].label == "e3", "JSON key fallback populates label")
        expect(arrayParsed.items[3].kind == .url && arrayParsed.items[3].url == "https://example.com/docs",
               "JSON safe URL item parsed")
        expect(arrayParsed.items[4].expansion == "primary", "expand wins when both expand and expansion present")
        expect(arrayParsed.items[5].id != arrayParsed.items[6].id, "duplicate keys receive unique item IDs")

        let bomWrapped = Data([0xEF, 0xBB, 0xBF]) + Data("""
          {"items": [{"label": "Wrapped", "expand": "ok"}]}
        """.utf8)
        let wrappedParsed = CompletionProviderSpec.parseOutput(bomWrapped, provider: provider)
        expect(wrappedParsed.items.count == 1 && wrappedParsed.warning == nil,
               "BOM-prefixed {items:[...]} JSON parsed cleanly")

        let missingItems = CompletionProviderSpec.parseOutput(Data(#"{"data":[]}"#.utf8), provider: provider)
        expect(missingItems.items.isEmpty && missingItems.warning != nil,
               "JSON object without items array warns cleanly")

        let invalidJSON = CompletionProviderSpec.parseOutput(Data("{not valid".utf8), provider: provider)
        expect(invalidJSON.items.isEmpty && invalidJSON.warning != nil,
               "invalid JSON returns empty items with warning")
    }

    private static func testTSVParsingAndCaps() {
        let provider = makeSpec(id: "notes", command: "noop", badge: "NOTE")
        let tsv = [
            "",
            "   ",
            "one-col",
            "two-col\texpansion two",
            "three-col\texpansion three\tThree description",
            "k4\tLabel Four\texpansion four\tFour description",
            "\tempty-key",
            "no-exp\t",
            "a\tb\tc\td\textra-col"
        ].joined(separator: "\r\n") + "\r\n"

        let parsed = CompletionProviderSpec.parseOutput(Data(tsv.utf8), provider: provider)
        expect(parsed.items.count == 4, "TSV parses 4 valid rows (got \(parsed.items.count))")
        expect(parsed.warning != nil, "TSV warns on malformed lines")
        if parsed.items.count == 4 {
            expect(parsed.items[0].label == "one-col" && parsed.items[0].expansion == "one-col",
                   "1-col TSV maps label=expansion")
            expect(parsed.items[1].label == "two-col" && parsed.items[1].expansion == "expansion two",
                   "2-col TSV maps label and expansion")
            expect(parsed.items[2].description == "Three description", "3-col TSV maps description")
            expect(parsed.items[3].key == "k4"
                   && parsed.items[3].label == "Label Four"
                   && parsed.items[3].expansion == "expansion four"
                   && parsed.items[3].description == "Four description",
                   "4-col TSV maps key, label, expansion, description")
        }
        expect(parsed.items.allSatisfy { $0.source == .custom("notes") && $0.badge == "NOTE" },
               "all TSV items carry custom source and badge")

        // 500-item cap.
        let manyLines = (0..<650).map { "item-\($0)\tval-\($0)" }.joined(separator: "\n")
        let capped = CompletionProviderSpec.parseOutput(Data(manyLines.utf8), provider: provider)
        expect(capped.items.count == 500, "TSV capped at 500 items (got \(capped.items.count))")
        expect(capped.warning?.contains("500") == true, "TSV 500-item cap emits warning")

        // 2 MB byte cap for TSV.
        let chunk = String(repeating: "x", count: 1024)
        let bigTSVLines = (0..<2_200).map { "r\($0)\t\(chunk)" }.joined(separator: "\n")
        let bigTSVData = Data(bigTSVLines.utf8)
        expect(bigTSVData.count > CompletionProviderSpec.maxOutputBytes, "fixture exceeds 2 MB")
        let byteCappedTSV = CompletionProviderSpec.parseOutput(bigTSVData, provider: provider)
        expect(byteCappedTSV.warning?.contains("limit") == true, "oversized TSV emits byte-limit warning")

        // 2 MB byte cap for JSON.
        let bigJSON = Data(("[" + String(repeating: " ", count: CompletionProviderSpec.maxOutputBytes) + "]").utf8)
        let byteCappedJSON = CompletionProviderSpec.parseOutput(bigJSON, provider: provider)
        expect(byteCappedJSON.items.isEmpty && byteCappedJSON.warning?.contains("limit") == true,
               "oversized JSON rejected cleanly with limit warning")
    }

    // MARK: - Scan Runner Tests

    private static func testScanExecutionEnvPathAndTTLCache() async {
        do {
            let root = try makeTempDir(prefix: "prov-scan")
            defer { try? FileManager.default.removeItem(at: root) }
            let realRoot = root.standardizedFileURL.path
            let physicalRoot: String
            if let resolved = Darwin.realpath(root.path, nil) {
                physicalRoot = String(cString: resolved)
                free(resolved)
            } else {
                physicalRoot = realRoot
            }

            let clockBox = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
            let runner = CompletionCustomRunner(
                scanTimeout: 5,
                liveTimeout: 3,
                environmentBase: ["PATH": "/custom/bin"],
                now: { clockBox.withLock { $0 } })

            let countFile = root.appendingPathComponent("count.txt").path
            let cmd = """
            n=0
            if [ -f "\(countFile)" ]; then n=$(cat "\(countFile)"); fi
            n=$((n + 1))
            echo "$n" > "\(countFile)"
            printf 'root\t%s\n' "$PROJECT_ROOT"
            printf 'pwd\t%s\n' "$(pwd)"
            printf 'path\t%s\n' "$PATH"
            printf 'run\t%s\n' "$n"
            """
            let spec = makeSpec(id: "envcheck", command: cmd, mode: .scan, ttl: 30)

            let first = await runner.runScan(provider: spec, projectRoot: root, allowedSources: nil)
            expect(first.status == .succeeded && !first.fromCache, "first scan executes fresh")
            expect(first.items.first(where: { $0.label == "root" })?.expansion == realRoot,
                   "PROJECT_ROOT passed to scan command")
            let pwdVal = first.items.first(where: { $0.label == "pwd" })?.expansion ?? ""
            expect(pwdVal == physicalRoot,
                   "scan command runs in projectRoot (got '\(pwdVal)', expected '\(physicalRoot)')")
            let pathVal = first.items.first(where: { $0.label == "path" })?.expansion ?? ""
            expect(pathVal.contains("/opt/homebrew/bin")
                   && pathVal.contains("/usr/local/bin")
                   && pathVal.contains("/custom/bin"),
                   "safe Homebrew PATH merged with caller PATH")
            expect(first.items.first(where: { $0.label == "run" })?.expansion == "1", "run count is 1")

            // Cache hit within TTL.
            clockBox.withLock { $0 = $0.addingTimeInterval(10) }
            let cached = await runner.runScan(provider: spec, projectRoot: root, allowedSources: nil)
            expect(cached.status == .succeeded && cached.fromCache, "second scan hits TTL cache")
            expect(cached.items.first(where: { $0.label == "run" })?.expansion == "1", "cached result reused")

            // forceRescan bypasses TTL.
            let forced = await runner.runScan(
                provider: spec,
                projectRoot: root,
                allowedSources: nil,
                forceRescan: true)
            expect(forced.status == .succeeded && !forced.fromCache, "forceRescan bypasses TTL cache")
            expect(forced.items.first(where: { $0.label == "run" })?.expansion == "2", "run count incremented to 2")

            // Cache expires after TTL.
            clockBox.withLock { $0 = $0.addingTimeInterval(35) }
            let expired = await runner.runScan(provider: spec, projectRoot: root, allowedSources: nil)
            expect(expired.status == .succeeded && !expired.fromCache, "expired TTL re-executes scan")
            expect(expired.items.first(where: { $0.label == "run" })?.expansion == "3", "run count incremented to 3")

            // Disabled source executes zero commands and clears cache.
            let disabledMarker = root.appendingPathComponent("disabled-ran").path
            let disabledSpec = makeSpec(
                id: "disabledp",
                command: "touch \"\(disabledMarker)\"; echo nope",
                mode: .scan,
                ttl: 30)
            let disabledRes = await runner.runScan(
                provider: disabledSpec,
                projectRoot: root,
                allowedSources: [.files])
            expect(disabledRes.status == .disabled && disabledRes.items.isEmpty, "disabled provider skipped")
            expect(!FileManager.default.fileExists(atPath: disabledMarker), "disabled provider never executed")

            // Omitting previously cached provider from allowedSources clears its cache.
            let evicted = await runner.runScan(provider: spec, projectRoot: root, allowedSources: [.files])
            expect(evicted.status == .disabled, "previously cached provider disabled when omitted")
            let afterReenable = await runner.runScan(provider: spec, projectRoot: root, allowedSources: nil)
            expect(!afterReenable.fromCache && afterReenable.items.first(where: { $0.label == "run" })?.expansion == "4",
                   "cache was cleared when provider became disabled")
        } catch {
            expect(false, "scan env/cache test failed: \(error)")
        }
    }

    private static func testScanConcurrencyCapOfTwo() async {
        do {
            let root = try makeTempDir(prefix: "prov-conc")
            defer { try? FileManager.default.removeItem(at: root) }
            let activeDir = root.appendingPathComponent("active", isDirectory: true)
            try FileManager.default.createDirectory(at: activeDir, withIntermediateDirectories: true)
            let logFile = root.appendingPathComponent("counts.log").path

            let specs = (1...4).map { idx in
                makeSpec(
                    id: "worker-\(idx)",
                    command: """
                    touch "\(activeDir.path)/\(idx)"
                    sleep 0.05
                    c=$(ls -1 "\(activeDir.path)" | wc -l | tr -d ' ')
                    echo "$c" >> "\(logFile)"
                    sleep 0.25
                    rm -f "\(activeDir.path)/\(idx)"
                    echo "ok-\(idx)"
                    """,
                    mode: .scan,
                    ttl: 0)
            }

            let runner = CompletionCustomRunner(scanTimeout: 5, maxConcurrentScans: 2)
            let results = await runner.runScans(providers: specs, projectRoot: root, allowedSources: nil)
            expect(results.count == 4 && results.allSatisfy { $0.status == .succeeded },
                   "all 4 scan workers succeeded")
            expect(results.map(\.providerID) == ["worker-1", "worker-2", "worker-3", "worker-4"],
                   "runScans preserves input provider order")

            let logText = (try? String(contentsOfFile: logFile, encoding: .utf8)) ?? ""
            let counts = logText.split(whereSeparator: \.isNewline).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            let maxOverlap = counts.max() ?? 0
            expect(counts.count == 4, "recorded 4 concurrency observations")
            expect(maxOverlap <= 2, "scan concurrency capped at 2 (max observed: \(maxOverlap))")
        } catch {
            expect(false, "concurrency cap test failed: \(error)")
        }
    }

    private static func testScanTimeoutAndCancellationOrphanCleanup() async {
        do {
            let root = try makeTempDir(prefix: "prov-pgid")
            defer { try? FileManager.default.removeItem(at: root) }

            let childPIDFile = root.appendingPathComponent("child.pid")
            let timeoutCmd = """
            sleep 30 &
            echo $! > "\(childPIDFile.path)"
            wait
            """
            let runner = CompletionCustomRunner(scanTimeout: 0.35, killGracePeriod: 0.1)
            let spec = makeSpec(id: "sleeper", command: timeoutCmd, mode: .scan, ttl: 0)

            let start = ContinuousClock.now
            let timedOut = await runner.runScan(provider: spec, projectRoot: root, allowedSources: nil)
            let elapsed = ContinuousClock.now - start

            expect(timedOut.status == .timedOut, "scan timeout reported")
            expect(timedOut.statusBanner?.contains("timed out") == true, "timeout populates statusBanner")
            expect(elapsed < .seconds(2.5), "timeout terminates promptly (elapsed \(elapsed))")

            if let pidText = try? String(contentsOf: childPIDFile, encoding: .utf8),
                let childPID = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
                childPID > 1
            {
                let reaped = await waitUntilDead(pid: childPID)
                expect(reaped, "background child pid \(childPID) terminated with process group on timeout")
            } else {
                expect(false, "child.pid was written before timeout")
            }

            // Cancellation cleanup.
            let cancelPIDFile = root.appendingPathComponent("cancel-child.pid")
            let cancelCmd = """
            sleep 30 &
            echo $! > "\(cancelPIDFile.path)"
            wait
            """
            let cancelRunner = CompletionCustomRunner(scanTimeout: 10, killGracePeriod: 0.1)
            let cancelSpec = makeSpec(id: "cancel-sleeper", command: cancelCmd, mode: .scan, ttl: 0)

            let task = Task {
                await cancelRunner.runScan(provider: cancelSpec, projectRoot: root, allowedSources: nil)
            }
            try await Task.sleep(for: .milliseconds(200))
            task.cancel()
            let cancelResult = await task.value
            expect(cancelResult.status == .cancelled, "cancelled scan reports .cancelled")

            if let pidText = try? String(contentsOf: cancelPIDFile, encoding: .utf8),
                let childPID = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
                childPID > 1
            {
                let reaped = await waitUntilDead(pid: childPID)
                expect(reaped, "background child pid \(childPID) terminated on cancellation")
            } else {
                expect(false, "cancel-child.pid was written before cancel")
            }
        } catch {
            expect(false, "orphan cleanup test failed: \(error)")
        }
    }

    // MARK: - Live Runner Tests

    private static func testLiveModeEnvDebounceNoCacheStaleCancelAndTimeout() async {
        do {
            let root = try makeTempDir(prefix: "prov-live")
            defer { try? FileManager.default.removeItem(at: root) }
            let realRoot = root.standardizedFileURL.path

            let countFile = root.appendingPathComponent("live-count.txt").path
            let cmd = """
            n=0
            if [ -f "\(countFile)" ]; then n=$(cat "\(countFile)"); fi
            n=$((n + 1))
            echo "$n" > "\(countFile)"
            printf 'root\t%s\n' "$PROJECT_ROOT"
            printf 'tq\t%s\n' "$TABTYPE_QUERY"
            printf 'sq\t%s\n' "$SZCAST_QUERY"
            printf 'bid\t%s\n' "$TABTYPE_APP_BUNDLE_ID"
            printf 'aname\t%s\n' "$TABTYPE_APP_NAME"
            printf 'cs\t%s\n' "$TABTYPE_CASE_SENSITIVE"
            printf 'n\t%s\n' "$n"
            """
            let runner = CompletionCustomRunner(liveTimeout: 3, killGracePeriod: 0.1)
            let spec = makeSpec(id: "liveenv", command: cmd, mode: .live, ttl: 60, debounceMS: 120)

            // Cancelled during debounce must never execute.
            let debouncedTask = Task {
                await runner.runLive(
                    provider: spec,
                    query: "ignored",
                    projectRoot: root,
                    appBundleID: "com.apple.Terminal",
                    appName: "Terminal",
                    caseSensitive: false,
                    allowedSources: nil,
                    debounce: true)
            }
            try await Task.sleep(for: .milliseconds(30))
            debouncedTask.cancel()
            let debouncedRes = await debouncedTask.value
            expect(debouncedRes.status == .cancelled, "cancelled live debounce returns .cancelled")
            expect(!FileManager.default.fileExists(atPath: countFile), "debounced cancellation never spawned shell")

            // First live execution.
            let r1 = await runner.runLive(
                provider: spec,
                query: "hello world",
                projectRoot: root,
                appBundleID: "com.apple.Terminal",
                appName: "Terminal",
                caseSensitive: true,
                allowedSources: nil,
                debounce: true)
            expect(r1.status == .succeeded && !r1.fromCache, "live run 1 succeeded uncached")
            expect(r1.items.first(where: { $0.label == "root" })?.expansion == realRoot, "live PROJECT_ROOT set")
            expect(r1.items.first(where: { $0.label == "tq" })?.expansion == "hello world", "TABTYPE_QUERY set")
            expect(r1.items.first(where: { $0.label == "sq" })?.expansion == "hello world", "SZCAST_QUERY set")
            expect(r1.items.first(where: { $0.label == "bid" })?.expansion == "com.apple.Terminal",
                   "TABTYPE_APP_BUNDLE_ID set")
            expect(r1.items.first(where: { $0.label == "aname" })?.expansion == "Terminal", "TABTYPE_APP_NAME set")
            expect(r1.items.first(where: { $0.label == "cs" })?.expansion == "1", "TABTYPE_CASE_SENSITIVE=1")
            expect(r1.items.first(where: { $0.label == "n" })?.expansion == "1", "live run 1 count is 1")

            // Identical second live query must NOT hit cache (even though ttl is 60).
            let r2 = await runner.runLive(
                provider: spec,
                query: "hello world",
                projectRoot: root,
                appBundleID: "com.apple.Terminal",
                appName: "Terminal",
                caseSensitive: false,
                allowedSources: nil,
                debounce: false)
            expect(r2.status == .succeeded && !r2.fromCache, "live run 2 bypassed cache")
            expect(r2.items.first(where: { $0.label == "cs" })?.expansion == "0", "TABTYPE_CASE_SENSITIVE=0")
            expect(r2.items.first(where: { $0.label == "n" })?.expansion == "2", "live run 2 count is 2")

            // Stale query cancellation.
            let stalePIDFile = root.appendingPathComponent("stale.pid")
            let raceSpec = makeSpec(
                id: "liverace",
                command: """
                if [ "$SZCAST_QUERY" = "slow" ]; then
                    sleep 30 &
                    echo $! > "\(stalePIDFile.path)"
                    wait
                else
                    echo "fresh-$SZCAST_QUERY"
                fi
                """,
                mode: .live,
                debounceMS: 0)
            let staleTask = Task {
                await runner.runLive(
                    provider: raceSpec,
                    query: "slow",
                    projectRoot: root,
                    appBundleID: nil,
                    appName: nil,
                    caseSensitive: false,
                    allowedSources: nil,
                    debounce: false)
            }
            try await Task.sleep(for: .milliseconds(150))
            staleTask.cancel()
            let freshRes = await runner.runLive(
                provider: raceSpec,
                query: "fast",
                projectRoot: root,
                appBundleID: nil,
                appName: nil,
                caseSensitive: false,
                allowedSources: nil,
                debounce: false)
            let staleRes = await staleTask.value
            expect(staleRes.status == .cancelled, "stale live query cancelled")
            expect(freshRes.status == .succeeded && freshRes.items.first?.label == "fresh-fast",
                   "fresh live query succeeded")
            if let pidText = try? String(contentsOf: stalePIDFile, encoding: .utf8),
                let childPID = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
                childPID > 1
            {
                let reaped = await waitUntilDead(pid: childPID)
                expect(reaped, "stale live child pid \(childPID) reaped cleanly")
            } else {
                expect(false, "stale.pid was written before cancel")
            }

            // Live timeout kill.
            let timeoutRunner = CompletionCustomRunner(liveTimeout: 0.25, killGracePeriod: 0.1)
            let timeoutSpec = makeSpec(id: "liveto", command: "sleep 30", mode: .live, debounceMS: 0)
            let start = ContinuousClock.now
            let toRes = await timeoutRunner.runLive(
                provider: timeoutSpec,
                query: "q",
                projectRoot: root,
                appBundleID: nil,
                appName: nil,
                caseSensitive: false,
                allowedSources: nil,
                debounce: false)
            let elapsed = ContinuousClock.now - start
            expect(toRes.status == .timedOut && elapsed < .seconds(2), "live timeout killed promptly")

            // Disabled live source never executes.
            let disabledRes = await runner.runLive(
                provider: spec,
                query: "blocked",
                projectRoot: root,
                appBundleID: nil,
                appName: nil,
                caseSensitive: false,
                allowedSources: [.files],
                debounce: false)
            expect(disabledRes.status == .disabled, "disabled live provider skipped")
        } catch {
            expect(false, "live mode test failed: \(error)")
        }
    }

    // MARK: - Failure Handling Tests

    private static func testFailureHandling() async {
        do {
            let root = try makeTempDir(prefix: "prov-fail")
            defer { try? FileManager.default.removeItem(at: root) }
            let runner = CompletionCustomRunner(scanTimeout: 3)

            // Non-zero exit with stderr.
            let failSpec = makeSpec(
                id: "broken",
                command: "echo 'auth expired' >&2; exit 42",
                mode: .scan,
                ttl: 30)
            let failRes = await runner.runScan(provider: failSpec, projectRoot: root, allowedSources: nil)
            expect(failRes.status == .nonZeroExit(42), "non-zero exit captured")
            expect(failRes.statusBanner?.contains("exit 42") == true
                   && failRes.statusBanner?.contains("auth expired") == true,
                   "statusBanner reports exit code and stderr snippet")

            // Invalid JSON not cached.
            let badJSONSpec = makeSpec(id: "badjson", command: "echo '{oops'", mode: .scan, ttl: 60)
            let bad1 = await runner.runScan(provider: badJSONSpec, projectRoot: root, allowedSources: nil)
            let bad2 = await runner.runScan(provider: badJSONSpec, projectRoot: root, allowedSources: nil)
            if case .parseError = bad1.status {
                passes += 1
            } else {
                failures += 1
                print("FAIL: invalid JSON should return .parseError")
            }
            expect(!bad2.fromCache && bad1.statusBanner != nil, "parseError not cached and emits banner")

            // Missing project root.
            let nilRootRes = await runner.runScan(provider: failSpec, projectRoot: nil, allowedSources: nil)
            expect(nilRootRes.status == .missingProjectRoot && nilRootRes.statusBanner != nil,
                   "nil projectRoot returns .missingProjectRoot cleanly")

            let missingDir = root.appendingPathComponent("does-not-exist", isDirectory: true)
            let badRootRes = await runner.runLive(
                provider: makeSpec(id: "missingdir", command: "echo hi", mode: .live, debounceMS: 0),
                query: "x",
                projectRoot: missingDir,
                appBundleID: nil,
                appName: nil,
                caseSensitive: false,
                allowedSources: nil,
                debounce: false)
            expect(badRootRes.status == .missingProjectRoot,
                   "nonexistent projectRoot returns .missingProjectRoot cleanly")
        } catch {
            expect(false, "failure handling test failed: \(error)")
        }
    }
}
