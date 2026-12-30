import Foundation
import SQLite3
import Synchronization

@main
struct DictationSourceScannerTest {
    typealias Policy = DictationSourcePolicy
    typealias Index = DictationContextIndex
    typealias Scanner = DictationSourceScanner

    enum TestError: Error {
        case assertion(String)
        case database
    }

    static let workspaceRootID = Policy.RootID(rawValue: "SyntheticWorkspaceRoot")
    static let mirrorRootID = Policy.RootID(rawValue: "SyntheticMirrorRoot")
    static let researchRootID = Policy.RootID(rawValue: "SyntheticResearchRoot")
    static let instant = Date(timeIntervalSince1970: 1_765_000_000)
    static let forbiddenMarkers = [
        "SyntheticWorkspaceRoot", "SyntheticMirrorRoot", "SyntheticResearchRoot",
        "AuroraNotes", "NimbusDraft", "FictionalRepo", "MirrorVaultDir", "ResearchLabDir",
        "HoldingTaxSecret", "IndexSentinelTerm", "OversizedGhostTerm", "CommentOnlyGhost",
        "BibCommentOnly", "SecretVaultToken", "HiddenGhostToken", "PackageGhostToken",
        "SymlinkEscapeSecret", "BinaryNulGhost", "StringLiteralGhost", "CommentLiteralGhost"
    ]

    static let commonEnglish: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "into", "about", "notes", "file", "project"
    ]

    static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestError.assertion(message) }
    }

    static func syntheticPhonetic(_ word: String) -> String {
        let lower = word.lowercased().precomposedStringWithCanonicalMapping
        return String(lower.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func canonicalURL(_ url: URL) -> URL {
        if let ptr = realpath(url.path, nil) {
            defer { free(ptr) }
            return URL(filePath: String(cString: ptr), directoryHint: .isDirectory)
        }
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    static func writeUTF8(_ content: String, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    static func writeData(_ data: Data, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: url)
    }

    static func main() async throws {
        guard let temporary = ProcessInfo.processInfo.environment["TMPDIR"], temporary.hasPrefix("/") else {
            throw TestError.assertion("Use an isolated harness TMPDIR")
        }
        let fixtureParent = ProcessInfo.processInfo.environment["SZCAST_SCANNER_FIXTURE_DIR"]
            .flatMap { $0.hasPrefix("/") ? $0 : nil } ?? temporary
        let base = URL(filePath: fixtureParent, directoryHint: .isDirectory)
            .appending(path: "synthetic-scanner-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let canonicalBase = canonicalURL(base)
        defer { try? FileManager.default.removeItem(at: canonicalBase) }

        try await testFixturesAndIncremental(in: canonicalBase)
        try await testChangedDuringReadRace(in: canonicalBase)
        try await testMidPassCancellation(in: canonicalBase)
        try await testMirrorRevocationAndRestart(in: canonicalBase)
        try await testRepositoryAndPDFSeams(in: canonicalBase)
        try await testDiscoveryHintsAndHardlinks(in: canonicalBase)
        try await testDiskFullRollbackDuringScan(in: canonicalBase)
        try await testConcurrentScanBusyAndIdleZeroReads(in: canonicalBase)
        print("Dictation source scanner tests passed")
    }

    static func makeWorkspaceFixture(at workspace: URL, externalSecret: URL) throws {
        let aurora = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes", directoryHint: .isDirectory)
        let nimbus = workspace.appending(path: "AIOS — 1. Projects/NimbusDraft", directoryHint: .isDirectory)

        let overview = """
        # AlphaBeacon Overview
        Signal uses SolarLattice routing and [Guide](Subdir/FieldGuide.md) plus [[Terminology]].
        Ignored links: [Self](Overview.md) [Ext](https://example.invalid/doc) [Out](../../../escape.md)
        [Miss](NoSuchNote.md) [[SharedTitle]] [Cross](../NimbusDraft/CrossTarget.md)
        ```markdown
        [Fenced](Terminology.md) [[FieldGuide]]
        ```
        """
        try writeUTF8(overview, to: aurora.appending(path: "Overview.md"))
        try writeUTF8("# HydroTelemetry Guide\nSee [Back](../Overview.md) and AuroraPhase.",
                      to: aurora.appending(path: "Subdir/FieldGuide.md"))
        try writeUTF8("# VectorPhonetics\nReference TerminologyAlias rules.",
                      to: aurora.appending(path: "Terminology.md"))
        try writeUTF8("NorthSharedMarker one.", to: aurora.appending(path: "DirA/SharedTitle.md"))
        try writeUTF8("SouthSharedMarker two.", to: aurora.appending(path: "DirB/SharedTitle.md"))
        try writeUTF8("PlainfieldGlossary\nQuartzEncoderOld reference.", to: aurora.appending(path: "Notes.txt"))
        try writeUTF8("\\section{RealLaTeXSignal}\n% CommentOnlyGhost must be stripped\nBody\\text.",
                      to: aurora.appending(path: "Paper.tex"))
        try writeUTF8("@article{ref1, author={BibtexAuthorToken}}\n% BibCommentOnly",
                      to: aurora.appending(path: "Appendix.bib"))
        try writeUTF8("{\"ConfigOnlyMarker\": true}", to: aurora.appending(path: "Budget.json"))
        try writeUTF8("FakeOfficePayload", to: aurora.appending(path: "Report.docx"))
        try writeUTF8("%PDF-1.4\nSyntheticPDFMarker", to: aurora.appending(path: "SlideDeck.pdf"))
        let bigBody = "OversizedGhostTerm " + String(repeating: "x", count: 270_000)
        try writeUTF8(bigBody, to: aurora.appending(path: "TooBig.md"))
        try writeUTF8("# IndexSentinelTerm map", to: aurora.appending(path: "Index.md"))
        try writeUTF8("", to: aurora.appending(path: "Empty.md"))
        try writeUTF8("Keep master password SecretVaultToken private.", to: aurora.appending(path: "SecretBody.md"))
        try writeUTF8("HiddenGhostToken text.", to: aurora.appending(path: ".hidden/HiddenNote.md"))
        try writeUTF8("PackageGhostToken text.", to: aurora.appending(path: "node_modules/PkgNote.md"))
        try writeData(Data("BinaryNulGhost\0Marker".utf8), to: aurora.appending(path: "BinaryNul.txt"))
        try writeUTF8("SymlinkEscapeSecret content.", to: externalSecret)
        try FileManager.default.createSymbolicLink(at: aurora.appending(path: "EscapeLink.md"),
                                                 withDestinationURL: externalSecret)

        try writeUTF8("NimbusOnlyTerm marker.", to: nimbus.appending(path: "CrossTarget.md"))
        try writeUTF8("HoldingTaxSecret note.", to: workspace.appending(path: "AIOS — 2. Areas/Holding Tax/Stmt.md"))
        try writeUTF8("VaultBinaryMarker", to: workspace.appending(path: "AIOS — 2. Areas/Secrets.kdbx"))
        try writeUTF8("MirrorInWorkspaceTerm inside mirror.",
                      to: workspace.appending(path: "AIOS — 3. Resources/Vault/Inner.md"))
    }

    static func testFixturesAndIncremental(in base: URL) async throws {
        let dir = base.appending(path: "case-main", directoryHint: .isDirectory)
        let workspace = dir.appending(path: "Workspace", directoryHint: .isDirectory)
        let externalSecret = dir.appending(path: "OutsideSecret.md")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try makeWorkspaceFixture(at: workspace, externalSecret: externalSecret)

        let unreadableURL = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes/Locked.md")
        try writeUTF8("UnreadableLockedToken text.", to: unreadableURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadableURL.path) }

        let root = Policy.ApprovedRoot(
            id: workspaceRootID, kind: .aiosWorkspace, rawPath: workspace.path, resolvedPath: workspace.path
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 11, count: 32)), policyRevision: 1, roots: [root]
        )
        let settings = Policy.Settings()
        let indexConfig = Index.Configuration(
            url: dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory),
            environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        )
        let index = Index(configuration: indexConfig)
        let tracker = ReadCounter()
        let scanner = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            pageSize: 6, isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic,
            sourceProvider: tracker.wrapping(.fileSystem)
        ))

        let scan1 = try await scanner.scan(scanID: 1)
        let snap1 = try await index.snapshot()
        let summary = "visited=\(scan1.visitedCount) read=\(scan1.readCount) changed=\(scan1.changedCount) "
            + "skipped=\(scan1.skippedCount) links=\(scan1.linksAppliedCount) docs=\(snap1.documents) "
            + "cov=\(scan1.coverageByContentClass)"
        print("Scan1 metrics \(summary)")
        fflush(nil)
        try expect(scan1.completedRoots == [workspaceRootID], "Workspace root completed scan 1: \(summary)")
        try expect(scan1.deletedCount == 0, "Fresh first scan reports zero deleted docs: \(summary)")
        try expect(scan1.linksAppliedCount == 3, "Only 3 valid intra-project links applied: \(summary)")
        try expect(scan1.coverageByContentClass[.markdown]?.extracted ?? 0 >= 5, "Markdown docs extracted")
        try expect(scan1.coverageByContentClass[.pdf]?.metadataOnly == 1, "PDF stays metadataOnly by default")
        try expect(scan1.coverageByContentClass[.structuredConfig]?.metadataOnly == 1, "JSON metadataOnly")
        try expect(scan1.coverageByContentClass[.officeDocument]?.metadataOnly == 1, "DOCX metadataOnly")
        try expect(try await !index.lookup(["AlphaBeacon"], lane: .exact).isEmpty, "Markdown heading indexed")
        try expect(try await !index.lookup(["HydroTelemetry"], lane: .exact).isEmpty, "Subdir markdown indexed")
        try expect(try await !index.lookup(["VectorPhonetics"], lane: .exact).isEmpty, "Wikilink target indexed")
        try expect(try await !index.lookup(["PlainfieldGlossary"], lane: .exact).isEmpty, "Plain text indexed")
        try expect(try await !index.lookup(["RealLaTeXSignal"], lane: .exact).isEmpty, "TeX body indexed")
        try expect(try await !index.lookup(["BibtexAuthorToken"], lane: .exact).isEmpty, "BibTeX indexed")
        for blocked in [
            "CommentOnlyGhost", "BibCommentOnly", "ConfigOnlyMarker", "OversizedGhostTerm",
            "IndexSentinelTerm", "SecretVaultToken", "HiddenGhostToken", "PackageGhostToken",
            "SymlinkEscapeSecret", "BinaryNulGhost", "HoldingTaxSecret", "UnreadableLockedToken",
            "MirrorInWorkspaceTerm"
        ] {
            try expect(try await index.lookup([blocked], lane: .exact).isEmpty, "Blocked term leaked: \(blocked)")
        }
        try inspectDatabase(at: indexConfig.url, extraForbidden: [dir.path, workspace.path])
        let dbConn = try FixtureConnection(indexConfig.url)
        try expect(try dbConn.values("SELECT count(*) FROM links") == ["3"], "Exact 3 internal links persisted")

        tracker.reset()
        let scan2 = try await scanner.scan(scanID: 2)
        let snap2 = try await index.snapshot()
        let s2Summary = "read=\(scan2.readCount) tracker=\(tracker.readPaths) "
            + "changed=\(scan2.changedCount) deleted=\(scan2.deletedCount) unchanged=\(scan2.unchangedCount)"
        try expect(scan2.readCount == 0 && tracker.readCalls == 0,
                   "Unchanged second pass reads zero bodies: \(s2Summary)")
        try expect(scan2.changedCount == 0 && scan2.deletedCount == 0, "Unchanged second pass mutates nothing")
        try expect(scan2.unchangedCount > 0, "Unchanged second pass records unchanged entries")
        try expect(snap2.generation == snap1.generation, "Unchanged second pass keeps generation constant")

        let overviewDesc = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: workspaceRootID,
            relativeComponents: ["AIOS — 1. Projects", "AuroraNotes", "Overview.md"],
            fileIdentity: nil, size: 1, modifiedAt: instant, policyRevision: 1,
            accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
        let overviewID = Policy.evaluate(overviewDesc, environment: env, settings: settings).documentID
        guard let overviewID else { throw TestError.assertion("Overview ID missing") }
        let scan3 = try await scanner.scan(scanID: 3, forceReevaluate: [overviewID])
        try expect(scan3.readCount == 1 && scan3.changedCount == 1, "forceReevaluate reads only forced doc")
        try expect(try await index.snapshot().links == 3, "Refreshing Overview preserves the unchanged Guide backlink")
        let guide = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes/Subdir/FieldGuide.md")
        try writeUTF8("# EditedGuideSignal\nNo outbound link remains.", to: guide)
        let edited = try await scanner.scan(scanID: 4)
        try expect(edited.readCount == 1, "Editing the target does not reread the source")
        try expect(try await index.snapshot().links == 2, "Only the edited source's obsolete outgoing edge disappears")
        let targets = try dbConn.values("SELECT target FROM links WHERE relation='internal' ORDER BY target")
        try expect(targets.count == 2 && !targets.contains(overviewID.rawValue), "Both Overview links survived")

        let duplicate = guide.deletingLastPathComponent().appending(path: "Terminology.md")
        try writeUTF8("SecondGlossarySignal. [[Terminology]]", to: duplicate)
        let ambiguous = try await scanner.scan(scanID: 5)
        try expect(ambiguous.readCount == 1, "Only a new duplicate target is read")
        try expect(try await index.snapshot().links == 1, "Ambiguous wikilink removed without reading Overview")
        try FileManager.default.removeItem(at: duplicate)
        let restored = try await scanner.scan(scanID: 6)
        try expect(restored.readCount == 0, "Resolving ambiguity uses no body reads")
        try expect(try await index.snapshot().links == 2, "Unique target restores the wikilink")

        let interrupted = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, checkpoint: { event in
                if case .beforeRetireMissing = event { withUnsafeCurrentTask { $0?.cancel() } }
            }
        ))
        let cancelled = try await Task { try await interrupted.scan(scanID: 7, forceReevaluate: [overviewID]) }.value
        try expect(cancelled.cancelled && cancelled.readCount == 1, "Cancel after replacing the source")
        tracker.reset()
        let repaired = try await scanner.scan(scanID: 8)
        try expect(repaired.readCount == 0 && tracker.readCalls == 0, "Resume without rereading unchanged Markdown")
        let recovered = try dbConn.values("SELECT target FROM links WHERE relation='internal' ORDER BY target")
        try expect(recovered == targets, "Resume restores the exact links after cancellation")

        let notesURL = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes/Notes.txt")
        try writeUTF8("PlainfieldGlossary\nQuartzEncoderNova expanded payload content.", to: notesURL)
        let oldGlossary = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes/Terminology.md")
        let newGlossary = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes/RenamedGlossary.md")
        try FileManager.default.moveItem(at: oldGlossary, to: newGlossary)
        let scan4 = try await scanner.scan(scanID: 9)
        let snap4 = try await index.snapshot()
        let s4 = "read=\(scan4.readCount) changed=\(scan4.changedCount) deleted=\(scan4.deletedCount)"
        try expect(scan4.deletedCount == 1, "Renamed file retires old document ID: \(s4)")
        try expect(snap4.links == 1, "A withdrawn target loses its incoming link")
        try expect(scan4.readCount == 2, "Edited + renamed docs read exact 2 bodies: \(s4)")
        try expect((2...3).contains(scan4.changedCount), "Changed items match edit + rename (+ dir mtime): \(s4)")
        try expect(snap4.documents == snap2.documents,
                   "Rename keeps document count \(snap2.documents), got \(snap4.documents)")
        try expect(try await index.lookup(["QuartzEncoderOld"], lane: .exact).isEmpty, "Old edited token gone")
        try expect(try await !index.lookup(["QuartzEncoderNova"], lane: .exact).isEmpty, "Updated token indexed")
        await index.close()
    }

    static func testChangedDuringReadRace(in base: URL) async throws {
        let dir = base.appending(path: "case-race", directoryHint: .isDirectory)
        let workspace = dir.appending(path: "Workspace", directoryHint: .isDirectory)
        let targetURL = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes/RaceNote.md")
        try writeUTF8("StaleRaceMarker baseline body.", to: targetURL)

        let root = Policy.ApprovedRoot(
            id: workspaceRootID, kind: .aiosWorkspace, rawPath: workspace.path, resolvedPath: workspace.path
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 22, count: 32)), policyRevision: 1, roots: [root]
        )
        let settings = Policy.Settings()
        let index = Index(configuration: Index.Configuration(
            url: dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory),
            environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let targetDesc = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: workspaceRootID,
            relativeComponents: ["AIOS — 1. Projects", "AuroraNotes", "RaceNote.md"],
            fileIdentity: nil, size: 1, modifiedAt: instant, policyRevision: 1,
            accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
        let docID = Policy.evaluate(targetDesc, environment: env, settings: settings).documentID
        guard let docID else { throw TestError.assertion("Race doc ID missing") }

        let faultProvider = RaceFaultProvider(targetDocID: docID, environment: env, settings: settings)
        let scanner = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic,
            sourceProvider: faultProvider.sourceProvider()
        ))

        let scan1 = try await scanner.scan(scanID: 1)
        try expect(scan1.readCount == 1 && scan1.changedCount == 3,
                   "Baseline race note indexed (read=\(scan1.readCount) changed=\(scan1.changedCount))")
        try expect(try await !index.lookup(["StaleRaceMarker"], lane: .exact).isEmpty, "Baseline marker present")

        try writeUTF8("FreshRaceMarker updated body content.", to: targetURL)
        faultProvider.injectTransientRaces(count: 1)
        let scan2 = try await scanner.scan(scanID: 2)
        try expect(scan2.retriedCount == 1 && scan2.deferredRetryCount == 0, "Transient race recovers on retry")
        try expect(try await index.lookup(["StaleRaceMarker"], lane: .exact).isEmpty, "Stale race marker removed")
        try expect(try await !index.lookup(["FreshRaceMarker"], lane: .exact).isEmpty, "Retry stored fresh marker")

        try writeUTF8("NeverPublishedMarker unstable edit body.", to: targetURL)
        faultProvider.injectTransientRaces(count: 5)
        let scan3 = try await scanner.scan(scanID: 3)
        let snap3 = try await index.snapshot()
        try expect(scan3.deferredRetryCount == 1, "Persistent race defers cleanly after bounded retry")
        try expect(snap3.documents == 2,
                   "Persistent race leaves only parent dir metadata (docs=\(snap3.documents))")
        try expect(try await index.lookup(["FreshRaceMarker"], lane: .exact).isEmpty, "Previous marker excluded")
        try expect(try await index.lookup(["NeverPublishedMarker"], lane: .exact).isEmpty, "Unverified body absent")

        let replaced = Mutex(false)
        let replacementProvider = Scanner.SourceProvider.observingFileSystem(beforeFinalStat: {
            replaced.withLock { done in
                guard !done else { return }
                do {
                    try Data("AtomicReplacementSignal new file.".utf8).write(to: targetURL, options: .atomic)
                    done = true
                } catch { done = false }
            }
        })
        let replacing = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, sourceProvider: replacementProvider
        ))
        let scan4 = try await replacing.scan(scanID: 4)
        try expect(replaced.withLock { $0 } && scan4.retriedCount == 1, "Real atomic replacement triggers one retry")
        try expect(try await index.lookup(["NeverPublishedMarker"], lane: .exact).isEmpty, "Old open inode not published")
        let replacement = try await index.lookup(["AtomicReplacementSignal"], lane: .exact)
        try expect(replacement == ["AtomicReplacementSignal"], "Only the replacement is published")
        try expect(scan4.coverageByContentClass[.markdown]?.extracted == 1, "Recovered read contributes coverage once")

        let projects = workspace.appending(path: "AIOS — 1. Projects", directoryHint: .isDirectory)
        let offline = dir.appending(path: "Offsite", directoryHint: .isDirectory)
        let interrupted = Scanner.SourceProvider.observingFileSystem(onEntry: {
            try? FileManager.default.moveItem(at: projects, to: offline)
        })
        let disappearing = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, sourceProvider: interrupted
        ))
        let lost = try await disappearing.scan(scanID: 5)
        try expect(lost.incompleteRoots == [workspaceRootID] && lost.deletedCount == 0, "Lost directory stops sweep")
        try FileManager.default.moveItem(at: offline, to: projects)
        try expect(try await index.lookup(["AtomicReplacementSignal"], lane: .exact) == replacement,
                   "A disappearing directory does not remove its unseen descendants")

        let alternate = dir.appending(path: "Alternate", directoryHint: .isDirectory)
        let alternateNote = alternate.appending(path: "AIOS — 1. Projects/AuroraNotes/RaceNote.md")
        try writeUTF8("WrongRootSignal must not be published.", to: alternateNote)
        let switched = Mutex(false)
        let switching = Scanner.SourceProvider.observingFileSystem(beforeFinalStat: {
            switched.withLock { done in
                guard !done else { return }
                do {
                    try FileManager.default.moveItem(at: workspace, to: offline)
                    try FileManager.default.moveItem(at: alternate, to: workspace)
                    done = true
                } catch { done = false }
            }
        })
        let swapping = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, sourceProvider: switching
        ))
        let swapped = try await swapping.scan(scanID: 6, forceReevaluate: [docID])
        try expect(switched.withLock { $0 } && swapped.incompleteRoots == [workspaceRootID], "Root swap aborts retry")
        try expect(try await index.lookup(["WrongRootSignal"], lane: .exact).isEmpty, "Replacement root never indexed")
        try FileManager.default.moveItem(at: workspace, to: alternate)
        try FileManager.default.moveItem(at: offline, to: workspace)
        let attempts = ReadCounter()
        let beforeRead = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, sourceProvider: attempts.wrapping(.fileSystem), checkpoint: { event in
                if case .beforeRead = event {
                    try FileManager.default.moveItem(at: workspace, to: offline)
                    try FileManager.default.moveItem(at: alternate, to: workspace)
                }
            }
        ))
        let rejected = try await beforeRead.scan(scanID: 7, forceReevaluate: [docID])
        try expect(FileManager.default.fileExists(atPath: offline.path), "Pre-read swap executed")
        try expect(rejected.incompleteRoots == [workspaceRootID] && attempts.readCalls == 0,
                   "A swapped root never reaches the file reader")
        try expect(try await index.lookup(["WrongRootSignal"], lane: .exact).isEmpty, "No evidence from swapped root")
        await index.close()
    }

    static func testMidPassCancellation(in base: URL) async throws {
        let dir = base.appending(path: "case-cancel", directoryHint: .isDirectory)
        let research = dir.appending(path: "ResearchLabDir", directoryHint: .isDirectory)
        for idx in 0..<20 {
            let name = String(format: "Paper%02d.md", idx)
            try writeUTF8("QuantumCell%02d study note."
                .replacingOccurrences(of: "%02d", with: String(format: "%02d", idx)),
                to: research.appending(path: name))
        }

        let root = Policy.ApprovedRoot(
            id: researchRootID, kind: .researchRoot, rawPath: research.path, resolvedPath: research.path
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 33, count: 32)), policyRevision: 1, roots: [root]
        )
        let settings = Policy.Settings()
        let index = Index(configuration: Index.Configuration(
            url: dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory),
            environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))

        let fullScanner = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            pageSize: 4, isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic
        ))
        let scan1 = try await fullScanner.scan(scanID: 1)
        let snap1 = try await index.snapshot()
        try expect(snap1.documents == 20 && scan1.completedRoots == [researchRootID], "All 20 papers indexed")

        try writeUTF8("QuantumCell00 EditedTailToken.", to: research.appending(path: "Paper00.md"))
        let cancelBox = Mutex<Task<Scanner.ScanReport, Error>?>(nil)
        let entries = Mutex(0)
        let firstPageCount = Mutex<Int?>(nil)
        let streaming = Scanner.SourceProvider.observingFileSystem(onEntry: { entries.withLock { $0 += 1 } })
        let cancelScanner = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            pageSize: 4, isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic, sourceProvider: streaming,
            checkpoint: { cp in
                if case .beforePage(researchRootID, 0) = cp {
                    firstPageCount.withLock { $0 = entries.withLock { $0 } }
                }
                if case .beforePage(researchRootID, 1) = cp {
                    cancelBox.withLock { $0 }?.cancel()
                }
            }
        ))

        let task = Task {
            while cancelBox.withLock({ $0 }) == nil { await Task.yield() }
            return try await cancelScanner.scan(scanID: 2)
        }
        cancelBox.withLock { $0 = task }
        let report2 = try await task.value
        let snap2 = try await index.snapshot()
        try expect(report2.cancelled, "Mid-pass cancellation reported")
        try expect(firstPageCount.withLock { $0 } == 4, "First page emitted after four entries, not a full listing")
        try expect(entries.withLock { $0 } == 8, "Cancellation stopped enumeration on the next page")
        try expect(report2.incompleteRoots == [researchRootID] && report2.completedRoots.isEmpty, "Root incomplete")
        try expect(report2.cancellationDelayMs != nil, "Cancellation delay measured")
        print(String(
            format: "Cancel metrics wallMs=%.2f cancelDelayMs=%.2f peakBytes=%llu",
            report2.wallTimeMs,
            report2.cancellationDelayMs ?? -1,
            report2.peakMemoryBytes
        ))
        try expect(snap2.documents == 20, "Unseen pages retained on cancel instead of retired: \(snap2.documents)")
        try expect(try await !index.lookup(["QuantumCell19"], lane: .exact).isEmpty, "Late page token survived")

        let offline = dir.appending(path: "Disconnected", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: research, to: offline)
        let unavailable = try await fullScanner.scan(scanID: 3)
        try expect(unavailable.incompleteRoots == [researchRootID] && unavailable.withdrawnRoots.isEmpty,
                   "An unavailable directory is not a revocation")
        try expect(try await index.snapshot() == snap2, "No sweep or generation change while root is offline")
        try FileManager.default.moveItem(at: offline, to: research)
        let resumed = try await fullScanner.scan(scanID: 4)
        try expect(resumed.completedRoots == [researchRootID] && resumed.readCount <= 1,
                   "Reconnect resumes incrementally, without rebuilding unaffected documents")

        let beforeLoss = try await index.snapshot()
        try FileManager.default.removeItem(at: research.appending(path: "Paper19.md"))
        let lateLoss = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, checkpoint: { checkpoint in
                if case .beforeRetireMissing(researchRootID) = checkpoint {
                    try FileManager.default.moveItem(at: research, to: offline)
                }
            }
        ))
        let interrupted = try await lateLoss.scan(scanID: 5)
        try expect(interrupted.incompleteRoots == [researchRootID], "Lost root aborts final sweep")
        try expect(try await index.snapshot() == beforeLoss, "Missing file retained until root can be verified")
        try FileManager.default.moveItem(at: offline, to: research)
        let recovered = try await fullScanner.scan(scanID: 6)
        try expect(recovered.deletedCount == 1, "Verified reconnect retires the one missing document")
        await index.close()
    }

    static func testMirrorRevocationAndRestart(in base: URL) async throws {
        let dir = base.appending(path: "case-mirror", directoryHint: .isDirectory)
        let workspace = dir.appending(path: "Workspace", directoryHint: .isDirectory)
        let mirror = dir.appending(path: "MirrorVaultDir", directoryHint: .isDirectory)
        try writeUTF8("ProjectKeepSignal body.", to: workspace.appending(path: "AIOS — 1. Projects/Keep/Note.md"))
        try writeUTF8("InnerMirrorSignal body.", to: workspace.appending(path: "AIOS — 3. Resources/Vault/Inner.md"))
        try writeUTF8("ObsidianMirrorSignal body.", to: mirror.appending(path: "Journal.md"))

        let wsRoot = Policy.ApprovedRoot(
            id: workspaceRootID, kind: .aiosWorkspace, rawPath: workspace.path, resolvedPath: workspace.path
        )
        let mRoot = Policy.ApprovedRoot(
            id: mirrorRootID, kind: .obsidianMirror, rawPath: mirror.path, resolvedPath: mirror.path
        )
        let dbURL = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let namespace = Policy.Namespace(bytes: Data(repeating: 44, count: 32))
        let enabledCats = Policy.SourceCategory.defaultApproved.union([.obsidianMirror])
        let enabledSettings = Policy.Settings(enabledCategories: enabledCats, includeObsidianMirror: true)
        let env1 = Policy.Environment(namespace: namespace, policyRevision: 1, roots: [wsRoot, mRoot])

        let idx1 = Index(configuration: Index.Configuration(
            url: dbURL, environment: env1, settings: enabledSettings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let scan1 = Scanner(configuration: Scanner.Configuration(
            index: idx1, environment: env1, settings: enabledSettings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) }, phoneticKey: syntheticPhonetic
        ))
        _ = try await scan1.scan(scanID: 1)
        try expect(try await !idx1.lookup(["ObsidianMirrorSignal"], lane: .exact).isEmpty, "Mirror root active")
        try expect(try await !idx1.lookup(["InnerMirrorSignal"], lane: .exact).isEmpty, "Vault subtree active")
        await idx1.close()

        let disabledSettings = Policy.Settings(
            enabledCategories: Policy.SourceCategory.defaultApproved, includeObsidianMirror: false
        )
        let idx2 = Index(configuration: Index.Configuration(
            url: dbURL, environment: env1, settings: disabledSettings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let orderedEnv = env1
        let scanOrdered = Scanner(configuration: Scanner.Configuration(
            index: idx2, environment: orderedEnv, settings: disabledSettings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) }, phoneticKey: syntheticPhonetic
        ))
        let cancelTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await scanOrdered.scan(scanID: 2)
        }
        let report2 = try await cancelTask.value
        try expect(report2.cancelled && report2.visitedCount == 0, "Cancelled before either root was visited")
        try expect(report2.withdrawnRoots == [mirrorRootID], "Mirror root withdrawn immediately on revoke")
        let stored = try FixtureConnection(dbURL).values("SELECT preferred FROM terms")
        try expect(!stored.contains("ObsidianMirrorSignal") && !stored.contains("InnerMirrorSignal"),
                   "Both purges committed before lookup could reopen the store")
        try expect(stored.contains("ProjectKeepSignal"), "Cancellation preserved unrelated evidence on disk")
        try expect(try await idx2.lookup(["ObsidianMirrorSignal"], lane: .exact).isEmpty, "Mirror root purged")

        try expect(try await idx2.lookup(["InnerMirrorSignal"], lane: .exact).isEmpty, "Nested mirror purged before crawl")
        try expect(try await !idx2.lookup(["ProjectKeepSignal"], lane: .exact).isEmpty, "Unrelated project retained")
        await idx2.close()
        let afterCancel = Index(configuration: Index.Configuration(
            url: dbURL, environment: orderedEnv, settings: disabledSettings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let oldTerms = try await afterCancel.lookup(["InnerMirrorSignal", "ObsidianMirrorSignal"], lane: .exact)
        try expect(oldTerms.isEmpty, "Cancellation cleanup persisted without a successful crawl")
        let scan3 = Scanner(configuration: Scanner.Configuration(
            index: afterCancel, environment: orderedEnv, settings: disabledSettings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) }, phoneticKey: syntheticPhonetic
        ))
        _ = try await scan3.scan(scanID: 3)
        try expect(try await afterCancel.lookup(["InnerMirrorSignal"], lane: .exact).isEmpty, "Inner mirror purged")
        try expect(try await !afterCancel.lookup(["ProjectKeepSignal"], lane: .exact).isEmpty, "Project kept")
        await afterCancel.close()

        let restarted = Index(configuration: Index.Configuration(
            url: dbURL, environment: orderedEnv, settings: disabledSettings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        try expect(try await restarted.lookup(["ObsidianMirrorSignal"], lane: .exact).isEmpty, "0 mirror on restart")
        try expect(try await restarted.lookup(["InnerMirrorSignal"], lane: .exact).isEmpty, "0 inner on restart")
        try expect(try await !restarted.lookup(["ProjectKeepSignal"], lane: .exact).isEmpty, "Project survives")
        await restarted.close()

        let bumpedEnv = Policy.Environment(namespace: namespace, policyRevision: 2, roots: [mRoot, wsRoot])
        let idxBumped = Index(configuration: Index.Configuration(
            url: dbURL, environment: bumpedEnv, settings: disabledSettings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let scanBumped = Scanner(configuration: Scanner.Configuration(
            index: idxBumped, environment: bumpedEnv, settings: disabledSettings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) }, phoneticKey: syntheticPhonetic
        ))
        _ = try await scanBumped.scan(scanID: 4)
        try expect(try await idxBumped.lookup(["ObsidianMirrorSignal"], lane: .exact).isEmpty, "0 mirror rev 2")
        try expect(try await !idxBumped.lookup(["ProjectKeepSignal"], lane: .exact).isEmpty, "Project on rev 2")
        await idxBumped.close()
    }

    static func testRepositoryAndPDFSeams(in base: URL) async throws {
        let dir = base.appending(path: "case-repo-pdf", directoryHint: .isDirectory)
        let workspace = dir.appending(path: "Workspace", directoryHint: .isDirectory)
        let repoFile = workspace.appending(path: "AIOS — 2. Areas/Github Repos/FictionalRepo/LatticeCore.swift")
        let pdfFile = workspace.appending(path: "AIOS — 1. Projects/AuroraNotes/Manual.pdf")
        try writeUTF8("GuideSiblingSignal", to: pdfFile.deletingLastPathComponent().appending(path: "Guide.md"))
        try writeUTF8("""
        // CommentLiteralGhost helper
        public struct ConstellationEngine {
            let tag = "StringLiteralGhost"
            func computeLatticeVector() -> Int { 1 }
        }
        """, to: repoFile)
        try writeUTF8("%PDF-1.4\nPdfVectorSignal\nKeep recovery key SensitivePdfGhost secret.", to: pdfFile)

        let wsRoot = Policy.ApprovedRoot(
            id: workspaceRootID, kind: .aiosWorkspace, rawPath: workspace.path, resolvedPath: workspace.path
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 55, count: 32)), policyRevision: 1, roots: [wsRoot]
        )
        let dbURL = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)

        let offSettings = Policy.Settings(repositorySourceEnabled: false, allowBoundedPDFExtraction: false)
        let idxOff = Index(configuration: Index.Configuration(
            url: dbURL, environment: env, settings: offSettings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let scanOff = Scanner(configuration: Scanner.Configuration(
            index: idxOff, environment: env, settings: offSettings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) }, phoneticKey: syntheticPhonetic
        ))
        _ = try await scanOff.scan(scanID: 1)
        try expect(try await idxOff.lookup(["ConstellationEngine"], lane: .exact).isEmpty, "Repo source disabled")
        await idxOff.close()

        let onSettings = Policy.Settings(repositorySourceEnabled: true, allowBoundedPDFExtraction: true)
        let idxOn = Index(configuration: Index.Configuration(
            url: dbURL, environment: env, settings: onSettings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let reader = ReadCounter()
        let scanOn = Scanner(configuration: Scanner.Configuration(
            index: idxOn, environment: env, settings: onSettings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic, sourceProvider: reader.wrapping(.fileSystem)
        ))
        let enabled = try await scanOn.scan(scanID: 2)
        try expect(try await !idxOn.lookup(["ConstellationEngine"], lane: .exact).isEmpty, "Struct decl extracted")
        try expect(try await !idxOn.lookup(["computeLatticeVector"], lane: .exact).isEmpty, "Func decl extracted")
        try expect(try await idxOn.lookup(["StringLiteralGhost"], lane: .exact).isEmpty, "String literal excluded")
        try expect(try await idxOn.lookup(["CommentLiteralGhost"], lane: .exact).isEmpty, "Comment excluded")
        try expect(enabled.coverageByContentClass[.pdf]?.metadataOnly == 1, "Opt-in without a helper is metadata only")
        try expect(reader.readPaths.allSatisfy { !$0.hasSuffix(".pdf") }, "No PDF opened, even after opt-in")
        try expect(try await idxOn.lookup(["PdfVectorSignal"], lane: .exact).isEmpty, "PDF text excluded")

        let pdfDesc = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: workspaceRootID,
            relativeComponents: ["AIOS — 1. Projects", "AuroraNotes", "Manual.pdf"],
            fileIdentity: nil, size: 1, modifiedAt: instant, policyRevision: 1,
            accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
        let pdf = Policy.evaluate(pdfDesc, environment: env, settings: onSettings)
        guard let pdfID = pdf.documentID, let project = pdf.projectID else {
            throw TestError.assertion("PDF ID or project missing")
        }
        let guideID = Policy.deriveDocumentID(
            namespace: env.namespace, rootID: workspaceRootID,
            relativeComponents: ["AIOS — 1. Projects", "AuroraNotes", "Guide.md"]
        )
        let origin = Index.InternalLink(source: pdfID, target: guideID, rootID: workspaceRootID, projectID: project)
        let valid = Index.InternalLink(source: guideID, target: pdfID, rootID: workspaceRootID, projectID: project)
        try expect(try await idxOn.applyInternalLinks([origin], scanID: 2) == 0, "PDF cannot originate links")
        try expect(try await idxOn.applyInternalLinks([valid], scanID: 2) == 1, "The same endpoints allow Guide to link")

        reader.reset()
        let forced = try await scanOn.scan(scanID: 3, forceReevaluate: [pdfID])
        try expect(forced.readCount == 0 && reader.readCalls == 0, "Forced PDF refresh never opens its body")
        let stale = try await idxOn.replace(pdfDesc, terms: [.init("LatePDFToken")], scanID: 4)
        try expect(stale == .withdrawn, "Sidecar rejects a late PDF body independently of scanner")
        try expect(try await idxOn.lookup(["LatePDFToken"], lane: .exact).isEmpty, "Late PDF stays empty")
        try expect(try await idxOn.lookup(["SensitivePdfGhost"], lane: .exact).isEmpty, "Sensitive PDF rejected")
        await idxOn.close()
    }

    static func testDiscoveryHintsAndHardlinks(in base: URL) async throws {
        let dir = base.appending(path: "case-hints", directoryHint: .isDirectory)
        let research = dir.appending(path: "ResearchLabDir", directoryHint: .isDirectory)
        let first = research.appending(path: "ZetaFolder/HintedNote.md")
        let second = research.appending(path: "AlphaFolder/RegularNote.md")
        try writeUTF8("SharedHardlinkMarker body.", to: first)
        try writeUTF8("RegularAlphaMarker body.", to: second)
        try FileManager.default.linkItem(
            at: first, to: research.appending(path: "ZetaFolder/HardlinkAlias.md")
        )

        let root = Policy.ApprovedRoot(
            id: researchRootID, kind: .researchRoot, rawPath: research.path, resolvedPath: research.path
        )
        let rawPaths: [(path: String, modifiedAt: Date?)] = [
            (research.path + "/ZetaFolder/HintedNote.md", instant),
            (research.path + "/../OutsideEscape.md", instant),
            ("/tmp/Unrelated/Note.md", instant),
            (research.path + "/.hidden/Bad.md", instant),
            (research.path + "/Empty//Slash.md", instant)
        ]
        let hints = Scanner.DiscoveryHint.fromHintedPaths(rawPaths, for: root, limit: 8)
        try expect(hints.count == 1, "Unsafe discovery hints rejected cleanly: \(hints.count)")
        try expect(hints.first?.relativeComponents == ["ZetaFolder", "HintedNote.md"], "Hint preserved relative path")

        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 66, count: 32)), policyRevision: 1, roots: [root]
        )
        let settings = Policy.Settings()
        let index = Index(configuration: Index.Configuration(
            url: dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory),
            environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let orderTracker = ReadCounter()
        let scanner = Scanner(configuration: Scanner.Configuration(
            index: index, environment: env, settings: settings, extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic,
            sourceProvider: orderTracker.wrapping(.fileSystem)
        ))
        let report = try await scanner.scan(scanID: 1, hints: [researchRootID: hints])
        let snap = try await index.snapshot()
        try expect(snap.documents == 4, "Hardlink dup skipped: 2 dirs + 2 files = 4, got \(snap.documents)")
        try expect(report.coverageByContentClass[.markdown]?.extracted == 2 && orderTracker.readCalls == 2,
                   "Only 2 distinct markdown bodies read (got \(orderTracker.readCalls))")
        try expect(orderTracker.readPaths.first?.contains("ZetaFolder") == true, "Hinted top-level dir scanned first")
        try expect(report.visitedCount == 5, "All 5 entries visited (got \(report.visitedCount))")
        await index.close()
    }

    static func testDiskFullRollbackDuringScan(in base: URL) async throws {
        let dir = base.appending(path: "case-disk-full", directoryHint: .isDirectory)
        let research = dir.appending(path: "ResearchLabDir", directoryHint: .isDirectory)
        let keepURL = research.appending(path: "KeepNote.md")
        let retireURL = research.appending(path: "RetireTarget.md")
        try writeUTF8("KeepSurvivingSignal body.", to: keepURL)
        try writeUTF8("RetireSurvivingSignal body.", to: retireURL)

        let root = Policy.ApprovedRoot(
            id: researchRootID, kind: .researchRoot, rawPath: research.path, resolvedPath: research.path
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 77, count: 32)), policyRevision: 1, roots: [root]
        )
        let settings = Policy.Settings()
        let dbURL = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let injectFull = Mutex(false)
        let index = Index(configuration: Index.Configuration(
            url: dbURL,
            environment: env,
            settings: settings,
            extractionVersion: 1,
            phoneticKey: syntheticPhonetic,
            clock: { instant },
            checkpoint: { point in
                if point == .beforeCommit && injectFull.withLock({ $0 }) {
                    throw Index.Failure.sqlite(SQLITE_FULL)
                }
            }
        ))
        let scanner = Scanner(configuration: Scanner.Configuration(
            index: index,
            environment: env,
            settings: settings,
            extractionVersion: 1,
            pageSize: 2,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic
        ))

        let scan1 = try await scanner.scan(scanID: 1)
        let snap1 = try await index.snapshot()
        try expect(scan1.completedRoots == [researchRootID] && snap1.documents == 2, "Baseline seeded before fault")
        try expect(try await !index.lookup(["KeepSurvivingSignal"], lane: .exact).isEmpty, "Baseline keep term indexed")
        try expect(try await !index.lookup(["RetireSurvivingSignal"], lane: .exact).isEmpty, "Baseline retire term indexed")

        // Disk-full during commitExtractedPage must roll back new docs and preserve prior rows.
        let partialA = research.appending(path: "PartialA.md")
        let partialB = research.appending(path: "PartialB.md")
        try writeUTF8("PartialGhostAlpha body.", to: partialA)
        try writeUTF8("PartialGhostBeta body.", to: partialB)
        injectFull.withLock { $0 = true }
        let scan2 = try await scanner.scan(scanID: 2)
        try expect(scan2.incompleteRoots == [researchRootID] && scan2.completedRoots.isEmpty,
                   "SQLITE_FULL on page commit marks root incomplete")
        try expect(try await index.snapshot() == snap1, "SQLITE_FULL on commit rolls back snapshot and generation")
        try expect(try await index.lookup(["PartialGhostAlpha", "PartialGhostBeta"], lane: .exact).isEmpty,
                   "Partial page terms absent after SQLITE_FULL rollback")
        try expect(try await index.lookup(["KeepSurvivingSignal"], lane: .exact) == ["KeepSurvivingSignal"],
                   "Prior unrelated rows preserved after commit rollback")
        try expect(try await index.lookup(["RetireSurvivingSignal"], lane: .exact) == ["RetireSurvivingSignal"],
                   "Unseen or prior docs preserved without sweep")
        try inspectDatabase(at: dbURL, extraForbidden: [dir.path, research.path])

        // Disk-full during retireMissing must roll back deletion and keep generation intact.
        try FileManager.default.removeItem(at: partialA)
        try FileManager.default.removeItem(at: partialB)
        try FileManager.default.removeItem(at: retireURL)
        let scan3 = try await scanner.scan(scanID: 3)
        try expect(scan3.incompleteRoots == [researchRootID] && scan3.completedRoots.isEmpty,
                   "SQLITE_FULL during retireMissing marks root incomplete")
        try expect(try await index.snapshot() == snap1, "SQLITE_FULL during retireMissing rolls back retirement")
        try expect(try await index.lookup(["RetireSurvivingSignal"], lane: .exact) == ["RetireSurvivingSignal"],
                   "Deleted file evidence preserved until retire commit succeeds")
        try inspectDatabase(at: dbURL, extraForbidden: [dir.path, research.path])

        // Clearing fault completes retirement cleanly without corrupting survivors.
        injectFull.withLock { $0 = false }
        let scan4 = try await scanner.scan(scanID: 4)
        try expect(scan4.completedRoots == [researchRootID] && scan4.deletedCount == 1,
                   "Recovery scan retires missing doc once disk space returns")
        try expect(try await index.lookup(["RetireSurvivingSignal"], lane: .exact).isEmpty, "Retired term removed")
        try expect(try await index.lookup(["KeepSurvivingSignal"], lane: .exact) == ["KeepSurvivingSignal"],
                   "Survivor remains intact after recovery")
        try inspectDatabase(at: dbURL, extraForbidden: [dir.path, research.path])
        await index.close()
    }

    static func testConcurrentScanBusyAndIdleZeroReads(in base: URL) async throws {
        let dir = base.appending(path: "case-busy-idle", directoryHint: .isDirectory)
        let research = dir.appending(path: "ResearchLabDir", directoryHint: .isDirectory)
        try writeUTF8("ConcurrentAlphaSignal body.", to: research.appending(path: "AlphaNote.md"))

        let root = Policy.ApprovedRoot(
            id: researchRootID, kind: .researchRoot, rawPath: research.path, resolvedPath: research.path
        )
        let env = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 88, count: 32)), policyRevision: 1, roots: [root]
        )
        let settings = Policy.Settings()
        let dbURL = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let index = Index(configuration: Index.Configuration(
            url: dbURL, environment: env, settings: settings, extractionVersion: 1,
            phoneticKey: syntheticPhonetic, clock: { instant }
        ))
        let tracker = ReadCounter()
        let entered = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let gate = AsyncStream<Void>.makeStream()
        let pauseFirst = Mutex(true)

        let scanner = Scanner(configuration: Scanner.Configuration(
            index: index,
            environment: env,
            settings: settings,
            extractionVersion: 1,
            isCommonEnglishWord: { commonEnglish.contains($0.lowercased()) },
            phoneticKey: syntheticPhonetic,
            sourceProvider: tracker.wrapping(.fileSystem),
            checkpoint: { cp in
                if case .afterRootOpen = cp, pauseFirst.withLock({ let v = $0; $0 = false; return v }) {
                    entered.continuation.yield(())
                    entered.continuation.finish()
                    for await _ in gate.stream { break }
                }
            }
        ))

        // Creating a scanner and waiting idle must trigger zero unrequested scans or reads.
        try await Task.sleep(for: .milliseconds(30))
        try expect(tracker.enumerateCalls == 0 && tracker.readCalls == 0,
                   "Idle scanner creation triggers zero scans or reads")
        try expect(!FileManager.default.fileExists(atPath: dbURL.path),
                   "Idle scanner opens no sidecar database")

        let firstScan = Task { try await scanner.scan(scanID: 1) }
        var iterator = entered.stream.makeAsyncIterator()
        guard await iterator.next() != nil else {
            gate.continuation.finish()
            _ = await firstScan.result
            throw TestError.assertion("First scan did not reach checkpoint")
        }

        do {
            _ = try await scanner.scan(scanID: 2)
            gate.continuation.finish()
            _ = await firstScan.result
            throw TestError.assertion("Overlapping scan must throw Failure.busy")
        } catch Scanner.Failure.busy {}

        gate.continuation.finish()
        let report1 = try await firstScan.value
        try expect(report1.completedRoots == [researchRootID] && report1.readCount == 1,
                   "First scan completes after rejecting concurrent scan")

        tracker.reset()
        let report3 = try await scanner.scan(scanID: 3)
        try expect(report3.completedRoots == [researchRootID] && report3.readCount == 0 && tracker.readCalls == 0,
                   "Scanner lock releases cleanly for subsequent incremental scan")

        await index.close()
        try await Task.sleep(for: .milliseconds(20))
        try expect(tracker.readCalls == 0 && tracker.enumerateCalls == 1,
                   "Closing index and waiting idle triggers zero extra scans")
    }

    static func inspectDatabase(at url: URL, extraForbidden: [String]) throws {
        let conn = try FixtureConnection(url)
        try expect(try conn.values("PRAGMA integrity_check") == ["ok"], "SQLite integrity_check ok")
        try expect(try conn.values("PRAGMA foreign_key_check").isEmpty, "Zero broken foreign keys")
        let allForbidden = forbiddenMarkers + extraForbidden
        let tables = [
            "meta", "documents", "projects", "terms", "evidence", "links", "withdrawals", "rejected_signatures",
            "document_scope", "link_aliases", "link_requests"
        ]
        for table in tables {
            for value in try conn.values("SELECT * FROM \(table)") {
                if let hit = allForbidden.first(where: { value.contains($0) }) {
                    throw TestError.assertion("Raw marker '\(hit)' leaked in \(table): \(value)")
                }
            }
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let mode = attrs[.posixPermissions] as? NSNumber
        try expect(mode?.intValue == 0o600, "Private 0600 file permissions")
    }

    private final class ReadCounter: @unchecked Sendable {
        private let lock = Mutex<(enumerations: Int, reads: Int, paths: [String])>((0, 0, []))

        var enumerateCalls: Int { lock.withLock { $0.enumerations } }
        var readCalls: Int { lock.withLock { $0.reads } }
        var readPaths: [String] { lock.withLock { $0.paths } }

        func reset() {
            lock.withLock { $0 = (0, 0, []) }
        }

        func wrapping(_ inner: Scanner.SourceProvider) -> Scanner.SourceProvider {
            Scanner.SourceProvider(
                enumerateRoot: { [self] root, revision, pageSize, hints, onPage in
                    lock.withLock { $0.enumerations += 1 }
                    return try await inner.enumerateRoot(root, revision, pageSize, hints, onPage)
                },
                readDocument: { [self] descriptor, root, pin, maxBytes in
                    let rel = descriptor.relativeComponents.joined(separator: "/")
                    lock.withLock { state in
                        state.reads += 1
                        state.paths.append(rel)
                    }
                    return try await inner.readDocument(descriptor, root, pin, maxBytes)
                }
            )
        }
    }

    private final class RaceFaultProvider: @unchecked Sendable {
        private let lock = Mutex(0)
        private let targetDocID: Policy.DocumentID
        private let environment: Policy.Environment
        private let settings: Policy.Settings

        init(targetDocID: Policy.DocumentID, environment: Policy.Environment, settings: Policy.Settings) {
            self.targetDocID = targetDocID
            self.environment = environment
            self.settings = settings
        }

        func injectTransientRaces(count: Int) {
            lock.withLock { $0 = count }
        }

        func sourceProvider() -> Scanner.SourceProvider {
            let base = Scanner.SourceProvider.fileSystem
            return Scanner.SourceProvider(
                enumerateRoot: base.enumerateRoot,
                readDocument: { [self] descriptor, root, pin, maxBytes in
                    let decision = Policy.evaluate(descriptor, environment: environment, settings: settings)
                    if decision.documentID == targetDocID {
                        let shouldFail = lock.withLock { remaining -> Bool in
                            guard remaining > 0 else { return false }
                            remaining -= 1
                            return true
                        }
                        if shouldFail { return .changedDuringRead }
                    }
                    return try await base.readDocument(descriptor, root, pin, maxBytes)
                }
            )
        }
    }

    // Independent connection scoped only to this synthetic harness DB.
    private final class FixtureConnection {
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

        func values(_ sql: String) throws -> [String] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw TestError.database
            }
            defer { sqlite3_finalize(statement) }
            var values: [String] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { return values }
                guard result == SQLITE_ROW else { throw TestError.database }
                for col in 0..<sqlite3_column_count(statement) {
                    if let text = sqlite3_column_text(statement, col) {
                        values.append(String(cString: text))
                    }
                }
            }
        }
    }
}
