import Foundation
import SQLite3
import Synchronization

@main
struct DictationContextIndexTest {
    typealias Index = DictationContextIndex
    typealias Policy = DictationSourcePolicy
    typealias Config = Index.Configuration

    enum TestError: Error { case assertion(String), injected, database, timeout }
    static let instant = Date(timeIntervalSince1970: 1_765_000_000)
    static let rootID = Policy.RootID(rawValue: "FictionalRootMarker")
    static let sentence = "A fictional sentence that must never be persisted."

    static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestError.assertion(message) }
    }

    static func fails(_ expected: Index.Failure, _ work: () async throws -> Void) async throws {
        do {
            try await work()
            throw TestError.assertion("Expected index failure")
        } catch let error as Index.Failure {
            try expect(error == expected, "Unexpected index failure: \(error)")
        }
    }

    static func config(_ directory: URL, revision: UInt64 = 1, extractor: Int64 = 1, seed: UInt8 = 42) -> Config {
        let root = Policy.ApprovedRoot(
            id: rootID, kind: .aiosWorkspace, rawPath: "/example/FixtureWorkspace", resolvedPath: "/example/FixtureWorkspace"
        )
        let environment = Policy.Environment(
            namespace: .init(bytes: Data(repeating: seed, count: 32)), policyRevision: revision, roots: [root]
        )
        return Config(
            url: directory.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory),
            environment: environment, settings: .init(), extractionVersion: extractor,
            phoneticKey: { $0.replacingOccurrences(of: "ph", with: "f") }, clock: { instant }
        )
    }

    static func source(
        _ filename: String, project: String = "ProjectMarker", revision: UInt64 = 1, linked: Bool = false
    ) -> Policy.SourceDescriptor {
        Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: rootID, relativeComponents: ["AIOS — 1. Projects", project, filename],
            fileIdentity: .init(volumeID: "VolumeMarker", fileNumber: 17), size: 80, modifiedAt: instant,
            policyRevision: revision, accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: linked, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
    }

    static func identity(_ file: Policy.SourceDescriptor, _ config: Config) throws -> Policy.DocumentID {
        let decision = Policy.evaluate(file, environment: config.environment, settings: config.settings)
        guard let id = decision.documentID else { throw TestError.assertion("Invalid synthetic descriptor") }
        return id
    }

    static func main() async throws {
        guard let temporary = ProcessInfo.processInfo.environment["TMPDIR"], temporary.hasPrefix("/") else {
            throw TestError.assertion("Use an isolated harness TMPDIR")
        }
        let directory = URL(filePath: temporary, directoryHint: .isDirectory)
            .appending(path: "synthetic-context-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = config(directory)
        try await initialFailure(fixture)
        try await evidence(fixture)
        try await withdrawalOrdering(fixture)
        try await rollbackAndIsolation(fixture)
        try await versions(directory)
        try await unrelated(directory)
        print("Dictation context index tests passed; SQLite \(String(cString: sqlite3_libversion()))")
    }

    static func initialFailure(_ config: Config) async throws {
        var broken = config
        broken.checkpoint = { if case .beforePublish = $0 { throw TestError.injected } }
        let index = Index(configuration: broken)
        do {
            _ = try await index.snapshot()
            throw TestError.assertion("Initialization failure not injected")
        } catch TestError.injected {}
        await index.close()
        try expect(!FileManager.default.fileExists(atPath: config.url.path), "Failed creation must not publish an empty file")
    }

    static func evidence(_ config: Config) async throws {
        let index = Index(configuration: config)
        let empty = try await index.snapshot()
        try expect(empty.documents == 0 && empty.generation == 0, "First open empty")
        print("Runtime FTS5 enabled: \(empty.hasFTS)")
        try expect(empty.hasFTS, "Expected system SQLite FTS5 support")
        let a = source("FirstMarker.md")
        let b = source("SecondMarker.md")
        let c = source("FirstMarker.md", project: "OtherMarker")
        let aID = try identity(a, config)
        let bID = try identity(b, config)
        let cID = try identity(c, config)
        let words: [Index.Term] = [.init("CedarDesk", weight: 8), .init("cedardesk"), .init("Pharos"), .init("Café")]
        try await index.replace(a, terms: words, scanID: 1)
        try await index.replace(a, terms: words, scanID: 2)
        let repeated = try await index.snapshot()
        try expect(repeated.documents == 1 && repeated.contributions == 3 && repeated.terms == 3, "No repeat inflation")
        try expect(try await index.lookup(["CAFE\u{301}"], lane: .fullText) == ["Café"], "Unicode FTS matching")
        try expect(try await index.lookup(["faros"], lane: .phonetic) == ["Pharos"], "Phonetic lookup")
        try expect(try await index.lookup(["*", "\"", "OR", "NEAR()", "CedarDesk OR Pharos"], lane: .fullText).isEmpty,
                   "Search syntax cannot broaden lookup")
        try await fails(.invalidInput) { _ = try await index.lookup(Array(repeating: "Pharos", count: 65), lane: .exact) }
        try await fails(.invalidInput) { try await index.replace(a, terms: [.init(sentence)], scanID: 3) }
        try await fails(.invalidInput) { try await index.replace(a, terms: [.init("/example/FixtureWorkspace")], scanID: 3) }
        try await fails(.staleScan) { try await index.replace(a, terms: [.init("Older")], scanID: 1) }
        try await fails(.invalidInput) {
            try await index.replace(a, terms: Array(repeating: .init("TooMany"), count: 129), scanID: 3)
        }
        try await fails(.staleScan) { try await index.remove(aID, scanID: 1) }
        try expect(try await index.snapshot() == repeated, "Rejected inputs preserve the prior generation")
        let metadata = try await index.replace(source("Slides.pdf"), terms: words, scanID: 3)
        try expect(metadata == .withdrawn, "Metadata-only rejection discards stale contributions")
        try await index.replace(b, terms: [.init("CedarDESK", weight: 2)], scanID: 2, links: [aID, aID])
        try await index.replace(c, terms: [.init("OtherWord")], scanID: 2)
        let linked = try await index.snapshot()
        try expect(linked.links == 1 && linked.contributions == 5, "Unique link and evidence ownership")
        try await fails(.invalidLink) { try await index.replace(b, terms: [], scanID: 3, links: [cID]) }
        try await fails(.invalidLink) { try await index.replace(a, terms: [], scanID: 3, links: [aID]) }
        try expect(try await index.snapshot() == linked, "Bad links roll back all changes")
        try expect(try await index.lookup(["cedardesk"], lane: .exact) == ["CedarDesk"], "Highest surviving weight wins")
        try inspect(config.url)
        try await index.remove(aID, scanID: 3)
        try expect(try await index.lookup(["CedarDesk"], lane: .fullText) == ["CedarDESK"], "Surviving spelling in FTS")
        try expect(try await index.lookup(["Pharos"], lane: .exact).isEmpty, "Orphan deleted")
        try expect(try await index.snapshot().links == 0, "Incoming links cascade")
        try await index.remove(bID, scanID: 3)
        try expect(try await index.lookup(["CedarDesk"], lane: .fullText).isEmpty, "Final contribution removed from FTS")
        let withdrawn = try await index.replace(source("FirstMarker.md", project: "OtherMarker", linked: true),
                                                terms: [], scanID: 3)
        try expect(withdrawn == .withdrawn, "Revocation not treated as an unchanged document")
        try expect(try await index.snapshot().documents == 0, "Withdrawn document deleted")
        let absent = source("NeverSeen.md", linked: true)
        try await index.replace(absent, terms: [], scanID: 3)
        try await index.replace(a, terms: [.init("Pharos")], scanID: 4)
        await index.close()
        await index.close()
        try await fails(.closed) { _ = try await index.snapshot() }
        var fallback = config
        fallback.enableFTS = false
        let exact = Index(configuration: fallback)
        let fallbackSnapshot = try await exact.snapshot()
        try expect(!fallbackSnapshot.hasFTS, "Forced FTS fallback")
        try await fails(.staleScan) { try await exact.replace(c, terms: [.init("Stale")], scanID: 2) }
        try await fails(.staleScan) { try await exact.replace(source("NeverSeen.md"), terms: [.init("Stale")], scanID: 3) }
        try expect(try await exact.snapshot() == fallbackSnapshot, "Delayed jobs cannot resurrect withdrawals after restart")
        try expect(try await exact.lookup(["Pharos"], lane: .fullText) == ["Pharos"], "Exact fallback")
        try expect(try await exact.lookup(["faros"], lane: .phonetic) == ["Pharos"], "Phonetic fallback")
        try expect(try await exact.lookup(["OtherWord"], lane: .exact).isEmpty, "Withdrawal survives restart")
        try await exact.replace(a, terms: [.init("Harbor")], scanID: 5)
        await exact.close()
    }

    static func withdrawalOrdering(_ config: Config) async throws {
        let index = Index(configuration: config)
        let present = source("Explicit.md")
        let absent = source("Absent.md")
        let oversized = source("Oversized.md")
        let oversizedLinks = source("ManyLinks.md")
        let presentID = try identity(present, config)
        let absentID = try identity(absent, config)
        for record in [present, oversized, oversizedLinks] {
            try await index.replace(record, terms: [.init("WithdrawnWord")], scanID: 1)
        }
        try await index.remove(presentID, scanID: 3)
        try await index.remove(absentID, scanID: 3)
        try await index.remove(absentID, scanID: 2)
        let rejectedTerms = try await index.replace(
            source("Oversized.md", linked: true), terms: Array(repeating: .init("Ignored"), count: 129), scanID: 3
        )
        let rejectedLinks = try await index.replace(
            source("ManyLinks.md", linked: true), terms: [], scanID: 3, links: Array(repeating: presentID, count: 129)
        )
        try expect(rejectedTerms == .withdrawn && rejectedLinks == .withdrawn, "Consent precedes payload limits")
        try expect(try await index.lookup(["WithdrawnWord"], lane: .fullText).isEmpty, "No withdrawn FTS entries")
        let malformed = "doc_" + String(repeating: "a", count: 61) + "\u{FF26}"
        for invalid in ["invalid", malformed, "doc_" + String(repeating: "A", count: 64)] {
            try await fails(.invalidInput) { try await index.remove(.init(rawValue: invalid), scanID: 3) }
        }
        await index.close()
        let reopened = Index(configuration: config)
        let before = try await reopened.snapshot()
        for record in [present, absent, oversized, oversizedLinks] {
            for delayed in [Int64(2), 3] {
                try await fails(.staleScan) {
                    try await reopened.replace(record, terms: [.init("WithdrawnWord")], scanID: delayed)
                }
            }
        }
        try expect(try await reopened.snapshot() == before, "Delayed replacements do not change generation")
        try expect(try await reopened.lookup(["WithdrawnWord"], lane: .exact).isEmpty, "Revocation survives reopen")
        try await reopened.replace(present, terms: [.init("AllowedAgain")], scanID: 4)
        try expect(try await reopened.lookup(["AllowedAgain"], lane: .exact) == ["AllowedAgain"], "New scan accepted")
        try await reopened.remove(presentID, scanID: 5)
        try inspect(config.url)
        await reopened.close()
    }

    static func rollbackAndIsolation(_ config: Config) async throws {
        let reader = Index(configuration: config)
        let before = try await reader.snapshot()
        try expect(try await reader.lookup(["Harbor"], lane: .fullText) == ["Harbor"], "FTS rebuilt after fallback")
        let a = source("FirstMarker.md")
        for point in [Index.Checkpoint.afterRemoval, .afterFirstTerm, .beforeCommit] {
            var failing = config
            failing.checkpoint = { if $0 == point { throw TestError.injected } }
            let writer = Index(configuration: failing)
            do {
                try await writer.replace(a, terms: [.init("Replacement"), .init("Second")], scanID: 6)
                throw TestError.assertion("Fault did not abort transaction")
            } catch TestError.injected {}
            try expect(try await writer.snapshot() == before, "Rollback restores counts and generation")
            try expect(try await writer.lookup(["Harbor", "Replacement"], lane: .fullText) == ["Harbor"], "FTS rolled back")
            await writer.close()
        }
        try await cancellation(config, reader: reader, before: before)
        let lock = try FixtureConnection(config.url)
        try lock.execute("BEGIN IMMEDIATE")
        try await fails(.busy) { try await reader.replace(a, terms: [.init("Blocked")], scanID: 7) }
        try lock.execute("ROLLBACK")
        try expect(try await reader.snapshot() == before, "Busy writer did not advance generation")
        let live = Flag()
        var revoking = config
        revoking.revisionIsCurrent = { _ in live.value.withLock { $0 } }
        revoking.checkpoint = { if $0 == .beforeCommit { live.value.withLock { $0 = false } } }
        let writer = Index(configuration: revoking)
        try await fails(.staleRevision) { try await writer.replace(a, terms: [.init("Revoked")], scanID: 7) }
        try expect(try await reader.snapshot() == before, "Policy rechecked before commit")
        await writer.close()
        await reader.close()
        let reopened = Index(configuration: config)
        try expect(try await reopened.snapshot() == before, "Partial writes absent after reopen")
        try expect(try await reopened.lookup(["Harbor", "Revoked"], lane: .fullText) == ["Harbor"], "Committed FTS only")
        await reopened.close()
    }

    final class Flag: Sendable { let value = Mutex(true) }

    static func cancellation(_ config: Config, reader: Index, before: Index.Snapshot) async throws {
        let paused = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = DispatchSemaphore(value: 0)
        var pending = config
        pending.checkpoint = { point in
            if point == .afterRemoval {
                paused.continuation.yield(())
                guard release.wait(timeout: .now() + 5) == .success else { throw TestError.timeout }
            }
        }
        let writer = Index(configuration: pending)
        let task = Task {
            defer { paused.continuation.finish() }
            try await writer.replace(source("FirstMarker.md"), terms: [.init("Interrupted")], scanID: 6)
        }
        do {
            var iterator = paused.stream.makeAsyncIterator()
            guard await iterator.next() != nil else { throw TestError.assertion("Writer did not reach checkpoint") }
            try expect(try await reader.snapshot() == before, "Other connection sees previous committed snapshot")
            try expect(try await reader.lookup(["Harbor"], lane: .exact) == ["Harbor"], "Reader cannot see partial deletion")
            task.cancel()
            release.signal()
            do {
                try await task.value
                throw TestError.assertion("Cancelled write committed")
            } catch is CancellationError {}
            try expect(try await writer.snapshot() == before, "Cancellation rolls back generation")
        } catch {
            task.cancel()
            release.signal()
            _ = await task.result
            await writer.close()
            throw error
        }
        await writer.close()
    }

    static func versions(_ directory: URL) async throws {
        let base = config(directory)
        let stale = Index(configuration: base)
        let old = try await stale.snapshot()
        let foreign = Index(configuration: config(directory, seed: 57))
        try await fails(.unrelatedStore) { _ = try await foreign.snapshot() }
        await foreign.close()
        let newer = Index(configuration: config(directory, revision: 2))
        let rebuilt = try await newer.snapshot()
        try expect(rebuilt.generation > old.generation && rebuilt.terms == 0, "Policy change invalidates evidence")
        try await fails(.staleRevision) { _ = try await stale.lookup(["Harbor"], lane: .fullText) }
        await stale.close()
        try await newer.replace(source("Fresh.md", revision: 2), terms: [.init("Updated")], scanID: 8)
        await newer.close()
        let reindexed = Index(configuration: config(directory, revision: 2, extractor: 2))
        try expect(try await reindexed.snapshot().terms == 0, "Extractor version change rebuilds derived rows")
        try setFutureVersion(base.url)
        try await fails(.unsupportedVersion) { _ = try await reindexed.snapshot() }
        try await fails(.unsupportedVersion) {
            try await reindexed.replace(source("Next.md", revision: 2), terms: [.init("Forbidden")], scanID: 9)
        }
        await reindexed.close()
        let unsupported = Index(configuration: config(directory, revision: 2, extractor: 2))
        try await fails(.unsupportedVersion) { _ = try await unsupported.snapshot() }
        await unsupported.close()
        let fixture = try FixtureConnection(base.url)
        try expect(try fixture.values("PRAGMA user_version") == ["99"], "Unknown schema not downgraded")
        try expect(try fixture.values("SELECT value FROM sentinel") == ["preserve"], "Unknown schema preserved")
    }

    static func setFutureVersion(_ url: URL) throws {
        let fixture = try FixtureConnection(url)
        try fixture.execute("PRAGMA user_version=99; CREATE TABLE sentinel(value TEXT); INSERT INTO sentinel VALUES('preserve')")
    }

    static func unrelated(_ directory: URL) async throws {
        let folder = directory.appending(path: "unrelated", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let fixture = config(folder)
        let db = try FixtureConnection(fixture.url)
        try db.execute("CREATE TABLE untouched(value TEXT); INSERT INTO untouched VALUES('untouched')")
        let index = Index(configuration: fixture)
        try await fails(.unrelatedStore) { _ = try await index.snapshot() }
        await index.close()
        try expect(try db.values("SELECT value FROM untouched") == ["untouched"], "Never reset an unrelated database")
    }

    static func inspect(_ url: URL) throws {
        let fixture = try FixtureConnection(url)
        try expect(try fixture.values("PRAGMA integrity_check") == ["ok"], "SQLite integrity")
        try expect(try fixture.values("PRAGMA foreign_key_check").isEmpty, "No broken foreign keys")
        let forbidden = ["FixtureWorkspace", "FictionalRootMarker", "ProjectMarker", "VolumeMarker", "FirstMarker", sentence]
        for table in ["meta", "documents", "projects", "terms", "evidence", "links", "withdrawals"] {
            for value in try fixture.values("SELECT * FROM \(table)") {
                try expect(!forbidden.contains(where: { value.contains($0) }), "Unexpected raw content in \(table)")
            }
        }
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        try expect(mode?.intValue == 0o600, "Private sidecar permissions")
    }

    // Independent connection to the newly generated fixture only. Never inspect a production database.
    final class FixtureConnection {
        let db: OpaquePointer

        init(_ url: URL) throws {
            var handle: OpaquePointer?
            guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
                sqlite3_close_v2(handle)
                throw TestError.database
            }
            db = handle
        }

        deinit { sqlite3_close_v2(db) }

        func execute(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw TestError.database }
        }

        func values(_ sql: String) throws -> [String] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw TestError.database }
            defer { sqlite3_finalize(statement) }
            var values: [String] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { return values }
                guard result == SQLITE_ROW else { throw TestError.database }
                for column in 0..<sqlite3_column_count(statement) {
                    if let text = sqlite3_column_text(statement, column) { values.append(String(cString: text)) }
                }
            }
        }
    }
}
