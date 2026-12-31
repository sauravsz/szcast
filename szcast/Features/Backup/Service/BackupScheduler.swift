import Foundation
import Observation

@MainActor
@Observable
final class BackupScheduler {
    private static let storageKey = "encryptedBackupSchedule.v1"
    private unowned let core: AppCore
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private let planProvider: @MainActor (AppCore) -> BackupComposer.Plan
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?
    private(set) var schedule: BackupSchedule?
    private(set) var busy = false
    private(set) var error: String?

    init(
        core: AppCore,
        defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        planProvider: @escaping @MainActor (AppCore) -> BackupComposer.Plan = {
            BackupComposer.plan([.configuration, .snippets], from: $0)
        }
    ) {
        self.core = core
        self.defaults = defaults
        self.now = now
        self.planProvider = planProvider
        if let data = defaults.data(forKey: Self.storageKey) {
            schedule = try? JSONDecoder().decode(BackupSchedule.self, from: data)
        }
    }

    func start() {
        guard timer == nil, let schedule, schedule.frequency != .manual else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                self?.runIfDue()
                do { try await Task.sleep(for: .seconds(900), tolerance: .seconds(60)) } catch { return }
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        job?.cancel()
    }

    func runIfDue() {
        if schedule?.due(at: now()) == true { backUp() }
    }

    func waitForCurrentJob() async {
        await job?.value
    }

    private func save(_ value: BackupSchedule) {
        do {
            let data = try JSONEncoder().encode(value)
            defaults.set(data, forKey: Self.storageKey)
            schedule = value
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func configure(folder: URL, code: String?, frequency: BackupSchedule.Frequency, keep: Int) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let bookmark = try await Self.bookmark(for: folder)
            try Task.checkCancellation()
            if var existing = schedule {
                if existing.folder != folder {
                    existing.files = []
                    existing.lastSuccess = nil
                }
                existing.folder = folder
                existing.bookmark = bookmark
                existing.frequency = frequency
                existing.keep = keep
                save(existing)
            } else if let code {
                save(BackupSchedule(
                    frequency: frequency, keep: keep, folder: folder, bookmark: bookmark,
                    recipient: try EncryptedBackup.recipient(for: code)))
            }
            timer?.cancel()
            timer = nil
            start()
        } catch {
            self.error = error.localizedDescription
        }
    }

    @concurrent private static func bookmark(for folder: URL) async throws -> Data {
        try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func forget() {
        guard !busy else { return }
        stop()
        defaults.removeObject(forKey: Self.storageKey)
        schedule = nil
        error = nil
    }

    func backUp() {
        guard let schedule, !busy else { return }
        busy = true
        error = nil
        let plan = planProvider(core)
        let clock = now
        job = Task { [weak self] in
            guard let self else { return }
            defer {
                job = nil
                busy = false
            }
            do {
                let (updated, cleanupFailed) = try await Self.write(plan, to: schedule, now: clock)
                save(updated)
                if cleanupFailed { error = String(localized: "Backup saved. Some older copies couldn’t be removed.") }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    @concurrent private static func write(
        _ plan: BackupComposer.Plan, to schedule: BackupSchedule, now: @Sendable () -> Date
    ) async throws -> (BackupSchedule, Bool) {
        var stale = false
        let folder = try URL(
            resolvingBookmarkData: schedule.bookmark, options: [.withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, folder.standardizedFileURL == schedule.folder.standardizedFileURL,
            try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw EncryptedBackup.Failure.unavailable }
        guard let settings = plan.settings, let source = plan.snippetsDirectory else {
            throw EncryptedBackup.Failure.incomplete
        }
        try Task.checkCancellation()
        let snapshot = try SnippetRepository(snippetsDirectory: source).load()
        guard snapshot.issues.isEmpty else { throw EncryptedBackup.Failure.incomplete }
        let snippetRoot = source.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = snippetRoot.path.hasSuffix("/") ? snippetRoot.path : snippetRoot.path + "/"
        let serializedSnippets = snapshot.records.map { SnippetMarkdownSerializer.serialize($0.snippet) }
        let relativePaths = snapshot.records.map { record -> String in
            let resolved = record.fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            if resolved.hasPrefix(rootPrefix) {
                return String(resolved.dropFirst(rootPrefix.count))
            }
            return record.fileURL.lastPathComponent
        }
        var folderMeta: [String: Data] = [:]
        for item in BackupBundle(root: source).readFolderMetadata(in: source) {
            folderMeta[item.relativePath] = item.data
        }
        let backup = EncryptedBackup(
            version: plan.appVersion,
            created: now(),
            configuration: settings,
            snippets: serializedSnippets,
            snippetPaths: relativePaths,
            snippetFolderMetadata: folderMeta.isEmpty ? nil : folderMeta)
        let bytes = try backup.seal(to: schedule.recipient)
        try Task.checkCancellation()
        let id = UUID()
        let destination = folder.appendingPathComponent(BackupSchedule.name(for: id))
        try bytes.write(to: destination, options: .atomic)
        var updated = schedule
        let expired = updated.record(id, at: backup.created)
        var failed: [UUID] = []
        for old in expired where old != id {
            let file = folder.appendingPathComponent(BackupSchedule.name(for: old))
            // unlink never descends into a directory substituted for an expired file.
            if unlink(file.path) != 0, errno != ENOENT { failed.append(old) }
        }
        updated.files.insert(contentsOf: failed, at: 0)
        return (updated, !failed.isEmpty)
    }

    @concurrent static func stage(
        file: URL, code: String, stagingBase: URL = AppPaths.caches()
    ) async throws -> (BackupStaging, BackupManifest) {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= EncryptedBackup.maximumSize else {
            throw EncryptedBackup.Failure.invalid
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: EncryptedBackup.maximumSize + 1) ?? Data()
        try Task.checkCancellation()
        let backup = try EncryptedBackup.open(bytes, code: code)
        let manifest = BackupManifest(
            appVersion: backup.version, createdAt: backup.created,
            counts: [BackupCategory.configuration.rawValue: 1, BackupCategory.snippets.rawValue: backup.snippets.count])
        let staging = try BackupStaging(base: stagingBase)
        do {
            let bundle = staging.bundle
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.root.path)
            try bundle.prepare(manifest.categories)
            try bundle.write(backup.configuration, to: bundle.settingsURL)
            for (index, snippet) in backup.snippets.enumerated() {
                try Task.checkCancellation()
                if let paths = backup.snippetPaths, paths.indices.contains(index) {
                    let parts = paths[index].split(separator: "/").map(String.init)
                    if !parts.isEmpty, parts.count <= 4, parts.allSatisfy(BackupBundle.isSafeName) {
                        let target = bundle.snippetsDirectory.appendingPathComponent(parts.joined(separator: "/"))
                        try FileManager.default.createDirectory(
                            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try Data(snippet.utf8).write(to: target, options: .atomic)
                        continue
                    }
                }
                try bundle.writeDocument(
                    title: "snippet-\(index)", extension: "md", contents: snippet, in: bundle.snippetsDirectory)
            }
            if let metadata = backup.snippetFolderMetadata {
                for (relativePath, data) in metadata {
                    let parts = relativePath.split(separator: "/").map(String.init)
                    guard parts.count >= 2, parts.count <= 4, parts.last == "_folder.json",
                          parts.allSatisfy(BackupBundle.isSafeName) else { continue }
                    let target = bundle.snippetsDirectory.appendingPathComponent(parts.joined(separator: "/"))
                    try FileManager.default.createDirectory(
                        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: target, options: .atomic)
                }
            }
            try bundle.writeManifest(manifest)
            return (staging, manifest)
        } catch {
            staging.discard()
            throw error
        }
    }
}
