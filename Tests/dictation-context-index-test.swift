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
        guard let resolvedTmp = realpath(temporary, nil) else {
            throw TestError.assertion("Unable to resolve TMPDIR")
        }
        let resolvedPath = String(cString: resolvedTmp)
        free(resolvedTmp)
        let directory = URL(filePath: resolvedPath, directoryHint: .isDirectory)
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
        try await pagedScanAndLinks(directory)
        try await diskFullRollbacks(directory)
        try await shadowLaneAndAdmissionSaturation(directory)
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

    static func pagedScanAndLinks(_ directory: URL) async throws {
        let folder = directory.appending(path: "paged-links", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let secondRootID = Policy.RootID(rawValue: "SecondaryRootMarker")
        let rootA = Policy.ApprovedRoot(
            id: rootID, kind: .aiosWorkspace, rawPath: "/example/FixtureWorkspace", resolvedPath: "/example/FixtureWorkspace"
        )
        let rootB = Policy.ApprovedRoot(
            id: secondRootID, kind: .researchRoot, rawPath: "/example/ResearchFixture", resolvedPath: "/example/ResearchFixture"
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 49, count: 32)), policyRevision: 1, roots: [rootA, rootB]
        )
        let cfg = Config(
            url: folder.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory),
            environment: env, settings: .init(), extractionVersion: 1,
            phoneticKey: { $0.replacingOccurrences(of: "ph", with: "f") }, clock: { instant }
        )
        let index = Index(configuration: cfg)

        let docA = source("AlphaNote.md", project: "LinkProj")
        let docTarget = source("TargetNote.md", project: "LinkProj")
        let docMeta = source("Config.json", project: "LinkProj")
        let docSymlink = source("Sym.md", project: "LinkProj", linked: true)
        let docDirect = source("DirectLink.md", project: "LinkProj")
        let docForced = source("ForcedNote.md", project: "LinkProj")
        let docOtherRoot = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: secondRootID, relativeComponents: ["Secondary.md"],
            fileIdentity: .init(volumeID: "VolumeMarker", fileNumber: 91), size: 80, modifiedAt: instant,
            policyRevision: 1, accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )

        let docAID = try identity(docA, cfg)
        let targetID = try identity(docTarget, cfg)
        let directID = try identity(docDirect, cfg)

        try await fails(.invalidInput) {
            _ = try await index.prepareScanPage(Array(repeating: docA, count: 65), scanID: 1)
        }
        try await fails(.invalidInput) {
            _ = try await index.commitExtractedPage(Array(repeating: .init(descriptor: docA, terms: []), count: 65), scanID: 1)
        }

        let statuses1 = try await index.prepareScanPage([docA, docTarget, docMeta, docSymlink], scanID: 1)
        try expect(statuses1.count == 4, "Prepare returned status per descriptor")
        if case .needsExtraction(let id, _, let previouslyStored) = statuses1[0] {
            try expect(id == docAID && !previouslyStored, "Fresh markdown needs extraction")
        } else {
            throw TestError.assertion("Expected needsExtraction for docA")
        }
        if case .storedMetadataOnly = statuses1[2] {} else {
            throw TestError.assertion("Expected storedMetadataOnly for JSON")
        }
        if case .rejected = statuses1[3] {} else {
            throw TestError.assertion("Expected rejected for symlink")
        }

        let committed1 = try await index.commitExtractedPage([
            .init(descriptor: docA, terms: [.init("AlphaToken")], selectors: [["name:TargetNote"]]),
            .init(descriptor: docTarget, terms: [.init("TargetToken")])
        ], scanID: 1)
        try expect(committed1 == [.stored, .stored], "Committed extracted page items")
        let resolved = try await index.resolveScanLinks(inRoot: rootID, scanID: 1)
        let resolvedLinks = try await index.snapshot().links
        try expect(resolved == 1 && resolvedLinks == 1, "Resolved unique scan link")

        let statuses2 = try await index.prepareScanPage([docA, docTarget], scanID: 2)
        try expect(statuses2 == [
            .unchanged(docAID, .extractText),
            .unchanged(targetID, .extractText)
        ], "Unchanged page entries stay unchanged")

        let forcedStatus = try await index.prepareScanPage([docA], scanID: 2, forceReevaluate: [docAID])
        if case .needsExtraction(let id, _, let previouslyStored) = forcedStatus.first {
            try expect(id == docAID && previouslyStored, "Force reevaluate marks previouslyStored")
        } else {
            throw TestError.assertion("Expected needsExtraction on forceReevaluate")
        }
        let staleStatus = try await index.prepareScanPage([docTarget], scanID: 1)
        try expect(staleStatus == [.staleScan], "Older scanID returns staleScan")

        let withdrawnResult = try await index.commitExtractedPage([
            .init(descriptor: docForced, terms: [], forceWithdrawal: true)
        ], scanID: 2)
        try expect(withdrawnResult == [.withdrawn], "forceWithdrawal withdraws item")
        let rejectedAgain = try await index.prepareScanPage([docForced], scanID: 3)
        try expect(rejectedAgain == [.rejected(.sensitiveContent)], "Rejected signature persists across scans")

        // Apply direct internal link and verify self-link and >512 bounds.
        _ = try await index.prepareScanPage([docDirect, docTarget], scanID: 3)
        _ = try await index.commitExtractedPage([
            .init(descriptor: docDirect, terms: [.init("DirectSignal")]),
            .init(descriptor: docTarget, terms: [.init("TargetToken")])
        ], scanID: 3)
        let decision = Policy.evaluate(docDirect, environment: env, settings: cfg.settings)
        guard let projectID = decision.projectID else { throw TestError.assertion("Missing projectID") }
        let applied = try await index.applyInternalLinks([
            .init(source: directID, target: targetID, rootID: rootID, projectID: projectID),
            .init(source: directID, target: directID, rootID: rootID, projectID: projectID)
        ], scanID: 3)
        try expect(applied == 1, "applyInternalLinks adds valid link and skips self-link")
        try await fails(.invalidInput) {
            _ = try await index.applyInternalLinks(
                Array(repeating: .init(source: directID, target: targetID, rootID: rootID, projectID: projectID), count: 513),
                scanID: 3
            )
        }

        // retireMissing removes docA (left with signature='') and docMeta (seen=1), keeping scan 3 docs.
        let retired = try await index.retireMissing(inRoot: rootID, scanID: 3)
        try expect(retired == 2, "retireMissing retired stale docs: \(retired)")
        try expect(try await index.lookup(["AlphaToken"], lane: .exact).isEmpty, "Retired docA term removed")
        try expect(try await index.lookup(["DirectSignal"], lane: .exact) == ["DirectSignal"], "Current scan doc kept")

        // withdrawRoot removes only secondRootID without touching rootID.
        try await index.replace(docOtherRoot, terms: [.init("SecondaryRootSignal")], scanID: 3)
        try expect(try await index.lookup(["SecondaryRootSignal"], lane: .exact) == ["SecondaryRootSignal"],
                   "Secondary root indexed")
        let withdrawnCount = try await index.withdrawRoot(secondRootID, scanID: 3)
        try expect(withdrawnCount == 1, "withdrawRoot withdrew secondary root")
        try expect(try await index.lookup(["SecondaryRootSignal"], lane: .exact).isEmpty, "Secondary root purged")
        try expect(try await index.lookup(["DirectSignal"], lane: .exact) == ["DirectSignal"], "Primary root intact")

        try inspect(cfg.url)
        await index.close()
    }

    static func diskFullRollbacks(_ directory: URL) async throws {
        let folder = directory.appending(path: "disk-full", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let failCommit = Mutex(false)
        var cfg = config(folder)
        cfg.checkpoint = { point in
            if point == .beforeCommit && failCommit.withLock({ $0 }) {
                throw Index.Failure.sqlite(SQLITE_FULL)
            }
        }
        let index = Index(configuration: cfg)
        let docA = source("DiskKeepA.md", project: "DiskProj")
        let docB = source("DiskKeepB.md", project: "DiskProj")
        let docC = source("DiskNewC.md", project: "DiskProj")
        let docAID = try identity(docA, cfg)
        let docBID = try identity(docB, cfg)

        _ = try await index.prepareScanPage([docA, docB], scanID: 1)
        _ = try await index.commitExtractedPage([
            .init(descriptor: docB, terms: [.init("SurvivorBeta")]),
            .init(descriptor: docA, terms: [.init("SurvivorAlpha")], links: [docBID])
        ], scanID: 1)
        let before = try await index.snapshot()
        try expect(before.documents == 2 && before.links == 1, "Baseline seeded before disk-full faults")

        failCommit.withLock { $0 = true }

        // 1. SQLITE_FULL in prepareScanPage (didMutate == true because forceReevaluate detaches docA).
        try await fails(.sqlite(SQLITE_FULL)) {
            _ = try await index.prepareScanPage([docA], scanID: 2, forceReevaluate: [docAID])
        }
        try expect(try await index.snapshot() == before, "prepareScanPage disk-full preserves snapshot")
        try expect(try await index.lookup(["SurvivorAlpha"], lane: .exact) == ["SurvivorAlpha"], "docA survived prepare rollback")

        // 2. SQLITE_FULL in commitExtractedPage.
        try await fails(.sqlite(SQLITE_FULL)) {
            _ = try await index.commitExtractedPage([.init(descriptor: docC, terms: [.init("DiskFullGhost")])], scanID: 2)
        }
        try expect(try await index.snapshot() == before, "commitExtractedPage disk-full preserves snapshot")
        try expect(try await index.lookup(["DiskFullGhost"], lane: .exact).isEmpty, "Partial commit absent")

        // 3. SQLITE_FULL in retireMissing.
        try await fails(.sqlite(SQLITE_FULL)) {
            _ = try await index.retireMissing(inRoot: rootID, scanID: 2)
        }
        try expect(try await index.snapshot() == before, "retireMissing disk-full preserves snapshot and links")
        try expect(try await index.lookup(["SurvivorAlpha", "SurvivorBeta"], lane: .exact) == ["SurvivorAlpha", "SurvivorBeta"],
                   "Both surviving terms intact after retire rollback")
        try inspect(cfg.url)

        failCommit.withLock { $0 = false }
        let retired = try await index.retireMissing(inRoot: rootID, scanID: 2)
        let docsAfterRetire = try await index.snapshot().documents
        try expect(retired == 2 && docsAfterRetire == 0, "Recovery retire succeeds once fault clears")
        try inspect(cfg.url)
        await index.close()
    }

    static func shadowLaneAndAdmissionSaturation(_ directory: URL) async throws {
        let folder = directory.appending(path: "lane-admission", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let cfg = config(folder)
        let index = Index(configuration: cfg)

        let active = source("Active.md", project: "LaneProj")
        let sibA = source("SiblingA.md", project: "LaneProj")
        let sibB = source("SiblingB.md", project: "LaneProj")

        let directTerms = (0..<10).map { Index.Term(String(format: "QuartzDirect%02d", $0)) }
        let sibATerms = (0..<95).map { Index.Term(String(format: "QuartzSib%03d", $0)) }
        let sibBTerms = (95..<190).map { Index.Term(String(format: "QuartzSib%03d", $0)) }
        _ = try await index.prepareScanPage([active, sibA, sibB], scanID: 1)
        _ = try await index.commitExtractedPage([
            .init(descriptor: active, terms: directTerms),
            .init(descriptor: sibA, terms: sibATerms),
            .init(descriptor: sibB, terms: sibBTerms)
        ], scanID: 1)

        let snap = try await index.snapshot()
        let activeContext = Policy.ActiveDocumentContext(
            documentURLString: "/example/FixtureWorkspace/AIOS — 1. Projects/LaneProj/Active.md",
            descriptor: active
        )
        let req = DictationContextRanking.Request(
            recording: UUID(), target: UUID(), query: UUID(), policyRevision: 1, generation: snap.generation
        )
        let evidence = try await index.shadowEvidence(for: activeContext, tokens: ["Quartz"], request: req)
        let prefixHits = evidence?.hits.filter { $0.match == .prefix } ?? []
        try expect(prefixHits.count == DictationContextRanking.laneLimit,
                   "shadowEvidence caps prefix lane at 128, got \(prefixHits.count)")
        try expect(prefixHits.prefix(10).allSatisfy { $0.proximity == .document && $0.spelling.hasPrefix("QuartzDirect") },
                   "Direct document hits lead bounded lane")

        try await fails(.invalidInput) {
            _ = try await index.shadowEvidence(for: activeContext, tokens: Array(repeating: "Quartz", count: 65), request: req)
        }
        let badRevReq = DictationContextRanking.Request(
            recording: req.recording, target: req.target, query: req.query, policyRevision: 2, generation: snap.generation
        )
        try await fails(.staleRevision) {
            _ = try await index.shadowEvidence(for: activeContext, tokens: ["Quartz"], request: badRevReq)
        }
        let staleGenReq = DictationContextRanking.Request(
            recording: req.recording, target: req.target, query: req.query, policyRevision: 1, generation: snap.generation - 1
        )
        try await fails(.staleScan) {
            _ = try await index.shadowEvidence(for: activeContext, tokens: ["Quartz"], request: staleGenReq)
        }
        await index.close()

        // Admission queue saturation: 1 blocked writer + 15 queued ops -> pending == 16 -> 17th fails .busy.
        let entered = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = DispatchSemaphore(value: 0)
        var satCfg = cfg
        satCfg.checkpoint = { point in
            if point == .afterRemoval {
                entered.continuation.yield(())
                entered.continuation.finish()
                guard release.wait(timeout: .now() + 5) == .success else { throw TestError.timeout }
                throw TestError.injected
            }
        }
        let satIndex = Index(configuration: satCfg)
        let before = try await satIndex.snapshot()

        let blocker = Task {
            try await satIndex.replace(active, terms: [.init("BlockedWrite")], scanID: 2)
        }
        var iter = entered.stream.makeAsyncIterator()
        guard await iter.next() != nil else {
            release.signal()
            _ = await blocker.result
            await satIndex.close()
            throw TestError.assertion("Blocker did not pause inside queue")
        }

        let startedCount = Mutex(0)
        var queued: [Task<Index.Snapshot, Error>] = []
        queued.reserveCapacity(15)
        for _ in 0..<15 {
            queued.append(Task {
                startedCount.withLock { $0 += 1 }
                return try await satIndex.snapshot()
            })
        }
        while startedCount.withLock({ $0 }) < 15 {
            await Task.yield()
        }
        // Allow all 15 tasks to enter perform() and increment admission.pending to 16.
        try await Task.sleep(for: .milliseconds(25))

        try await fails(.busy) {
            _ = try await satIndex.snapshot()
        }

        release.signal()
        do {
            _ = try await blocker.value
            throw TestError.assertion("Expected injected rollback")
        } catch TestError.injected {}

        for task in queued {
            let queuedSnap = try await task.value
            try expect(queuedSnap == before, "Queued snapshot reads committed generation")
        }
        try expect(try await satIndex.snapshot() == before, "Queue saturation did not corrupt committed state")
        try expect(try await satIndex.lookup(["BlockedWrite"], lane: .exact).isEmpty, "Aborted write absent")
        try inspect(cfg.url)
        await satIndex.close()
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
