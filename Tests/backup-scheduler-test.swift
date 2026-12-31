import Foundation
import os

@MainActor
final class AppCore {}

@MainActor
enum BackupComposer {
    struct Plan: Sendable {
        var categories: Set<BackupCategory>
        var appVersion: String
        var settings: Data?
        var snippetsDirectory: URL?
    }

    static func plan(_ categories: Set<BackupCategory>, from core: AppCore) -> Plan {
        Plan(categories: categories, appVersion: "test", settings: nil, snippetsDirectory: nil)
    }
}

@main
@MainActor
struct BackupSchedulerTest {
    private static var passed = 0
    private static let sharedCore = AppCore()

    static func check(_ condition: Bool, _ name: String) {
        precondition(condition, name)
        passed += 1
    }

    private final class TestClock: Sendable {
        private let lock: OSAllocatedUnfairLock<Date>

        init(_ initial: Date) {
            lock = OSAllocatedUnfairLock(initialState: initial)
        }

        func now() -> Date {
            lock.withLock { $0 }
        }

        func advance(by seconds: TimeInterval) {
            lock.withLock { $0 = $0.addingTimeInterval(seconds) }
        }
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("szcast-backup-sched-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await scheduleDueDatesAndWrites(root: root)
        try await retentionAndUnrelatedFiles(root: root)
        try await failureAndCorruptionPaths(root: root)
        try await stagingRoundTripAndErrors(root: root)
        try await incompleteSnippetsAndFolderSwitch(root: root)
        print("Backup scheduler: \(passed) checks passed")
    }

    private static func makeDefaults() -> (UserDefaults, String) {
        let suite = "szcast-backup-sched-test-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            fatalError("Could not create isolated UserDefaults suite")
        }
        return (defaults, suite)
    }

    private static func populateSnippets(at directory: URL) throws {
        let fm = FileManager.default
        let workDir = directory.appendingPathComponent("Work", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let rootSnippet = SnippetMarkdownSerializer.serialize(
            Snippet(name: "Greeting", text: "Hello from backup", keyword: ";hi"))
        try Data(rootSnippet.utf8).write(to: directory.appendingPathComponent("greeting.md"))
        let nestedSnippet = SnippetMarkdownSerializer.serialize(
            Snippet(name: "Standup", text: "Yesterday / Today", keyword: ";su"))
        try Data(nestedSnippet.utf8).write(to: workDir.appendingPathComponent("standup.md"))
        let folderMeta = Data(#"{"icon":"briefcase"}"#.utf8)
        try folderMeta.write(to: workDir.appendingPathComponent("_folder.json"))
    }

    private static func makePlan(snippetsDir: URL, settings: Data = Data(#"{"theme":"dark"}"#.utf8))
        -> BackupComposer.Plan
    {
        BackupComposer.Plan(
            categories: [.configuration, .snippets],
            appVersion: "2.0.test",
            settings: settings,
            snippetsDirectory: snippetsDir)
    }

    private static func backupFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("szcast-") && $0.pathExtension == "szcast-encrypted" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func scheduleDueDatesAndWrites(root: URL) async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let snippetsDir = root.appendingPathComponent("snippets-due", isDirectory: true)
        let destDir = root.appendingPathComponent("dest-due", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try populateSnippets(at: snippetsDir)

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let code = EncryptedBackup.newCode()
        let plan = makePlan(snippetsDir: snippetsDir)
        let scheduler = BackupScheduler(
            core: sharedCore,
            defaults: defaults,
            now: { clock.now() },
            planProvider: { _ in plan })

        // Unconfigured schedule skips cleanly.
        scheduler.runIfDue()
        await scheduler.waitForCurrentJob()
        check(try backupFiles(in: destDir).isEmpty, "unconfigured scheduler writes nothing")

        // Manual schedule never runs via runIfDue.
        await scheduler.configure(folder: destDir, code: code, frequency: .manual, keep: 7)
        check(scheduler.error == nil && scheduler.schedule?.frequency == .manual, "manual configure succeeds")
        scheduler.runIfDue()
        await scheduler.waitForCurrentJob()
        check(try backupFiles(in: destDir).isEmpty, "manual schedule skips runIfDue")

        // Daily schedule runs immediately when lastSuccess is nil, then waits 86400s.
        await scheduler.configure(folder: destDir, code: nil, frequency: .daily, keep: 7)
        scheduler.runIfDue()
        await scheduler.waitForCurrentJob()
        check(scheduler.error == nil && !scheduler.busy, "daily backup succeeded")
        let afterFirst = try backupFiles(in: destDir)
        check(afterFirst.count == 1, "first daily backup wrote one encrypted file")
        check(scheduler.schedule?.lastSuccess == start, "lastSuccess uses injected clock")
        let rawBytes = try Data(contentsOf: afterFirst[0])
        check(rawBytes.range(of: Data("Hello from backup".utf8)) == nil, "backup bytes are encrypted")

        clock.advance(by: 86_399)
        scheduler.runIfDue()
        await scheduler.waitForCurrentJob()
        check(try backupFiles(in: destDir).count == 1, "daily skips before 86400s")

        clock.advance(by: 1)
        scheduler.runIfDue()
        await scheduler.waitForCurrentJob()
        check(try backupFiles(in: destDir).count == 2, "daily runs at 86400s")

        // Weekly schedule skips before 604800s and runs at 604800s.
        await scheduler.configure(folder: destDir, code: nil, frequency: .weekly, keep: 7)
        clock.advance(by: 604_799)
        scheduler.runIfDue()
        await scheduler.waitForCurrentJob()
        check(try backupFiles(in: destDir).count == 2, "weekly skips before 604800s")

        clock.advance(by: 1)
        scheduler.runIfDue()
        await scheduler.waitForCurrentJob()
        check(try backupFiles(in: destDir).count == 3, "weekly runs at 604800s")

        // Reloading from UserDefaults restores schedule cleanly without storing recovery code.
        let reloaded = BackupScheduler(core: sharedCore, defaults: defaults, now: { clock.now() })
        check(reloaded.schedule == scheduler.schedule, "schedule round-trips through UserDefaults")
    }

    static func retentionAndUnrelatedFiles(root: URL) async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let snippetsDir = root.appendingPathComponent("snippets-ret", isDirectory: true)
        let destDir = root.appendingPathComponent("dest-ret", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try populateSnippets(at: snippetsDir)

        let unrelatedText = destDir.appendingPathComponent("notes.txt")
        let unrelatedEnc = destDir.appendingPathComponent("manual-copy.szcast-encrypted")
        try Data("keep me".utf8).write(to: unrelatedText)
        try Data("keep encrypted too".utf8).write(to: unrelatedEnc)

        let clock = TestClock(Date(timeIntervalSince1970: 1_700_100_000))
        let plan = makePlan(snippetsDir: snippetsDir)
        let scheduler = BackupScheduler(
            core: sharedCore, defaults: defaults, now: { clock.now() }, planProvider: { _ in plan })
        await scheduler.configure(folder: destDir, code: EncryptedBackup.newCode(), frequency: .daily, keep: 3)

        var recordedIDs: [UUID] = []
        for idx in 1...5 {
            clock.advance(by: TimeInterval(idx * 10))
            scheduler.backUp()
            await scheduler.waitForCurrentJob()
            check(scheduler.error == nil, "retention backup \(idx) succeeded")
            if let latest = scheduler.schedule?.files.last {
                recordedIDs.append(latest)
            }
        }
        check(recordedIDs.count == 5, "recorded five distinct backup IDs")
        check(scheduler.schedule?.files == Array(recordedIDs.suffix(3)), "kept newest 3 IDs")
        let fm = FileManager.default
        for oldID in recordedIDs.prefix(2) {
            let path = destDir.appendingPathComponent(BackupSchedule.name(for: oldID)).path
            check(!fm.fileExists(atPath: path), "oldest backup deleted")
        }
        for keptID in recordedIDs.suffix(3) {
            let path = destDir.appendingPathComponent(BackupSchedule.name(for: keptID)).path
            check(fm.fileExists(atPath: path), "recent backup preserved")
        }
        check(fm.fileExists(atPath: unrelatedText.path), "unrelated text file preserved")
        check(fm.fileExists(atPath: unrelatedEnc.path), "unrelated encrypted file preserved")

        // Keep bounds: 0 clamps to 1, 40 clamps to 30.
        await scheduler.configure(folder: destDir, code: nil, frequency: .daily, keep: 0)
        scheduler.backUp()
        await scheduler.waitForCurrentJob()
        check(scheduler.schedule?.files.count == 1, "keep=0 clamps to 1")

        await scheduler.configure(folder: destDir, code: nil, frequency: .daily, keep: 40)
        for _ in 1...32 {
            scheduler.backUp()
            await scheduler.waitForCurrentJob()
        }
        check(scheduler.schedule?.files.count == 30, "keep=40 clamps to 30")
        check(try backupFiles(in: destDir).count == 30, "disk file count capped at 30")

        // Replacing oldest expired file with a directory must not descend or crash.
        await scheduler.configure(folder: destDir, code: nil, frequency: .daily, keep: 1)
        guard let victimID = scheduler.schedule?.files.first else { fatalError("expected existing backup") }
        let victimURL = destDir.appendingPathComponent(BackupSchedule.name(for: victimID))
        try fm.removeItem(at: victimURL)
        try fm.createDirectory(at: victimURL, withIntermediateDirectories: true)
        let canary = victimURL.appendingPathComponent("inside.txt")
        try Data("do not delete".utf8).write(to: canary)

        scheduler.backUp()
        await scheduler.waitForCurrentJob()
        check(scheduler.error != nil, "directory substitution reports cleanup warning")
        check(fm.fileExists(atPath: canary.path), "unlink never descends into substituted directory")
        check(scheduler.schedule?.files.contains(victimID) == true, "failed cleanup UUID remains tracked")
        try fm.removeItem(at: victimURL)
    }

    static func failureAndCorruptionPaths(root: URL) async throws {
        // Corrupt schedule JSON in UserDefaults safely yields nil on startup.
        let (corruptDefaults, corruptSuite) = makeDefaults()
        defer { corruptDefaults.removePersistentDomain(forName: corruptSuite) }
        corruptDefaults.set(Data("{bad json".utf8), forKey: "encryptedBackupSchedule.v1")
        let corruptScheduler = BackupScheduler(core: sharedCore, defaults: corruptDefaults)
        check(corruptScheduler.schedule == nil && corruptScheduler.error == nil,
              "corrupt schedule JSON ignored safely on startup")

        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let snippetsDir = root.appendingPathComponent("snippets-err", isDirectory: true)
        try populateSnippets(at: snippetsDir)
        let plan = makePlan(snippetsDir: snippetsDir)
        let missingDir = root.appendingPathComponent("dest-missing", isDirectory: true)
        try FileManager.default.createDirectory(at: missingDir, withIntermediateDirectories: true)

        let scheduler = BackupScheduler(core: sharedCore, defaults: defaults, planProvider: { _ in plan })
        await scheduler.configure(folder: missingDir, code: EncryptedBackup.newCode(), frequency: .daily, keep: 3)

        // Delete destination folder after configuring.
        try FileManager.default.removeItem(at: missingDir)
        scheduler.backUp()
        await scheduler.waitForCurrentJob()
        check(scheduler.error != nil && !scheduler.busy, "missing folder sets error and clears busy")

        // Unwritable destination folder (skip only if running as root).
        if geteuid() != 0 {
            let lockedDir = root.appendingPathComponent("dest-locked", isDirectory: true)
            try FileManager.default.createDirectory(
                at: lockedDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path) }
            await scheduler.configure(folder: lockedDir, code: nil, frequency: .daily, keep: 3)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedDir.path)
            scheduler.backUp()
            await scheduler.waitForCurrentJob()
            check(scheduler.error != nil && !scheduler.busy, "unwritable folder sets error and clears busy")
        }
    }

    static func stagingRoundTripAndErrors(root: URL) async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let snippetsDir = root.appendingPathComponent("snippets-stage", isDirectory: true)
        let destDir = root.appendingPathComponent("dest-stage", isDirectory: true)
        let stagingBase = root.appendingPathComponent("staging-base", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagingBase, withIntermediateDirectories: true)
        try populateSnippets(at: snippetsDir)

        let settingsData = Data(#"{"language":"en","ok":true}"#.utf8)
        let code = EncryptedBackup.newCode()
        let plan = makePlan(snippetsDir: snippetsDir, settings: settingsData)
        let scheduler = BackupScheduler(core: sharedCore, defaults: defaults, planProvider: { _ in plan })
        await scheduler.configure(folder: destDir, code: code, frequency: .daily, keep: 3)
        scheduler.backUp()
        await scheduler.waitForCurrentJob()
        guard let backupFile = try backupFiles(in: destDir).first else {
            fatalError("expected staged backup file")
        }

        // Valid archive stages cleanly with 0700 root, settings, nested snippet path, and _folder.json.
        let (staging, manifest) = try await BackupScheduler.stage(
            file: backupFile, code: code, stagingBase: stagingBase)
        let stagingAttrs = try FileManager.default.attributesOfItem(atPath: staging.root.path)
        check((stagingAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700, "staging root is 0700")
        check(manifest.count(.configuration) == 1 && manifest.count(.snippets) == 2, "manifest counts match")
        check(try Data(contentsOf: staging.bundle.settingsURL) == settingsData, "staged settings match")
        let nestedURL = staging.bundle.snippetsDirectory.appendingPathComponent("Work/standup.md")
        let metaURL = staging.bundle.snippetsDirectory.appendingPathComponent("Work/_folder.json")
        check(FileManager.default.fileExists(atPath: nestedURL.path), "nested snippet path preserved")
        check(FileManager.default.fileExists(atPath: metaURL.path), "folder metadata preserved")
        staging.discard()
        check(!FileManager.default.fileExists(atPath: staging.root.path), "discard removes staging dir")

        // Corrupt, truncated, wrong-code, directory inputs fail cleanly.
        let truncated = root.appendingPathComponent("truncated.szcast-encrypted")
        try Data(contentsOf: backupFile).dropLast(8).write(to: truncated)
        let garbage = root.appendingPathComponent("garbage.szcast-encrypted")
        try Data("not an encrypted backup".utf8).write(to: garbage)
        let symlink = root.appendingPathComponent("link.szcast-encrypted")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: backupFile)
        let badInputs: [(URL, String, String)] = [
            (backupFile, EncryptedBackup.newCode(), "wrong code"),
            (truncated, code, "truncated archive"),
            (garbage, code, "corrupt garbage archive"),
            (symlink, code, "symlink archive"),
            (destDir, code, "directory instead of regular file")
        ]
        for (url, inputCode, label) in badInputs {
            do {
                let (unexpected, _) = try await BackupScheduler.stage(
                    file: url, code: inputCode, stagingBase: stagingBase)
                unexpected.discard()
                fatalError("expected stage failure for \(label)")
            } catch is EncryptedBackup.Failure {
                passed += 1
            }
        }
    }

    static func incompleteSnippetsAndFolderSwitch(root: URL) async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let goodSnippets = root.appendingPathComponent("snippets-good", isDirectory: true)
        let badSnippets = root.appendingPathComponent("snippets-bad", isDirectory: true)
        let dirA = root.appendingPathComponent("dest-a", isDirectory: true)
        let dirB = root.appendingPathComponent("dest-b", isDirectory: true)
        for dir in [goodSnippets, badSnippets, dirA, dirB] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try populateSnippets(at: goodSnippets)
        // Malformed UTF-8 bytes create a snippet repository issue.
        try Data([0xFF, 0xFE, 0xFD]).write(to: badSnippets.appendingPathComponent("broken.md"))

        let badPlan = makePlan(snippetsDir: badSnippets)
        let badScheduler = BackupScheduler(core: sharedCore, defaults: defaults, planProvider: { _ in badPlan })
        await badScheduler.configure(folder: dirA, code: EncryptedBackup.newCode(), frequency: .daily, keep: 3)
        badScheduler.backUp()
        await badScheduler.waitForCurrentJob()
        check(badScheduler.error != nil, "snippet issue aborts backup with incomplete error")
        check(try backupFiles(in: dirA).isEmpty, "no archive written when snippets are incomplete")

        // Changing destination resets tracked files and lastSuccess while leaving old folder intact.
        let goodPlan = makePlan(snippetsDir: goodSnippets)
        let scheduler = BackupScheduler(core: sharedCore, defaults: defaults, planProvider: { _ in goodPlan })
        scheduler.backUp()
        await scheduler.waitForCurrentJob()
        check(try backupFiles(in: dirA).count == 1, "dirA received backup")

        await scheduler.configure(folder: dirB, code: nil, frequency: .daily, keep: 3)
        check(scheduler.schedule?.files.isEmpty == true, "switching folder resets tracked files")
        check(scheduler.schedule?.lastSuccess == nil, "switching folder resets lastSuccess")
        check(try backupFiles(in: dirA).count == 1, "switching folder leaves prior backup files intact")

        scheduler.forget()
        check(scheduler.schedule == nil && scheduler.error == nil, "forget clears schedule")
        check(try backupFiles(in: dirA).count == 1, "forget leaves existing backup files in place")
    }
}
