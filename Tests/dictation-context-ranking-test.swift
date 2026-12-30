import Foundation

@main
struct DictationContextRankingTest {
    typealias Rank = DictationContextRanking
    typealias Candidate = Rank.Candidate
    typealias Index = DictationContextIndex
    typealias Policy = DictationSourcePolicy
    enum Failure: Error { case assertion(String) }

    static let instant = Date(timeIntervalSince1970: 1_765_000_000)
    static let root = Policy.ApprovedRoot(
        id: .init(rawValue: "SyntheticRoot"), kind: .aiosWorkspace,
        rawPath: "/example/FixtureWorkspace", resolvedPath: "/example/FixtureWorkspace"
    )
    static let environment = Policy.Environment(
        namespace: .init(bytes: Data(repeating: 42, count: 32)), policyRevision: 1, roots: [root]
    )
    static let recording = UUID()
    static let original = [Candidate("CedarDesk", aliases: ["Cedar Desk"]), Candidate("CedarDisk")]

    static func expect(_ result: Bool, _ message: String) throws {
        guard result else { throw Failure.assertion(message) }
    }

    static func source(_ project: String, _ file: String = "Plan.md") -> Policy.SourceDescriptor {
        .init(sourceKind: .regularFile, rootID: root.id,
              relativeComponents: ["AIOS — 1. Projects", project, file],
              fileIdentity: .init(volumeID: "SyntheticVolume", fileNumber: 7), size: 64,
              modifiedAt: instant, policyRevision: 1, accessState: .readable,
              pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false))
    }

    static func context(_ file: Policy.SourceDescriptor) -> Policy.ActiveDocumentContext {
        .init(documentURLString: root.rawPath + "/" + file.relativeComponents.joined(separator: "/"), descriptor: file)
    }

    static func identity(_ file: Policy.SourceDescriptor) throws -> Policy.DocumentID {
        let decision = Policy.evaluate(file, environment: environment, settings: .init())
        guard let id = decision.documentID else { throw Failure.assertion("Invalid fixture document") }
        return id
    }

    static func inputs(
        _ baseline: [Candidate], for stamp: Rank.Request,
        protected: Set<String> = [], blocked: Set<String> = [], ambiguous: Set<String> = [],
        entries: [String: DictationWordEntry] = [:]
    ) -> Rank.Inputs {
        Rank.Inputs(request: stamp, baseline: baseline, entries: entries, protectedKeys: protected, blockedKeys: blocked,
                    ambiguousKeys: ambiguous, activeBundleID: nil, now: instant,
                    isCommonWord: { $0 == "garden" }, phoneticKey: phonetic)
    }

    static func phonetic(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "ph", with: "f").filter { !"aeiou".contains($0) }
    }

    static func request(_ generation: Int64) -> Rank.Request {
        .init(recording: recording, target: UUID(), query: UUID(), policyRevision: 1, generation: generation)
    }

    static func main() async throws {
        guard let tmp = ProcessInfo.processInfo.environment["TMPDIR"], tmp.hasPrefix("/") else {
            throw Failure.assertion("Use an isolated TMPDIR")
        }
        guard let resolvedTmp = realpath(tmp, nil) else {
            throw Failure.assertion("Unable to resolve TMPDIR")
        }
        let resolvedPath = String(cString: resolvedTmp)
        free(resolvedTmp)
        let dir = URL(filePath: resolvedPath, directoryHint: .isDirectory).appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)
        let index = Index(configuration: .init(url: url, environment: environment, settings: .init(),
                                               extractionVersion: 1, phoneticKey: phonetic, clock: { instant }))
        let words = Rank.tokens(from: "CedarDusk")
        let absent = try await index.shadowEvidence(for: nil, tokens: words, request: request(0))
        try expect(absent == nil && !FileManager.default.fileExists(atPath: url.path), "Missing context opens no sidecar")
        let a = source("Aurora")
        let b = source("Borealis")
        try await index.replace(a, terms: [.init("CedarDesk")], scanID: 1)
        try await index.replace(source("Other"), terms: [.init("CedarDecoy")], scanID: 1)
        try await index.replace(b, terms: [.init("CedarDisk"), .init("Pharos"), .init("garden"), .init("Tim")], scanID: 1)
        let snapshot = try await index.snapshot()
        let first = request(snapshot.generation)
        let second = request(snapshot.generation)
        let bHits = try await index.shadowEvidence(for: context(b), tokens: words, request: second)
        guard let bHits else { throw Failure.assertion("B must have committed evidence") }
        try expect(Set(bHits.hits.map(\.spelling)) == ["CedarDisk"], "No evidence from same-basename project A")
        try expect(Set(bHits.hits.map(\.match)) == [.prefix, .phonetic], "Independent prefix and phonetic lanes")
        let legacy = inputs(original, for: second)
        let staleNil = Rank.compare(inputs(original, for: first), tokens: words, evidence: nil, current: second)
        try expect(staleNil == nil, "Delayed missing evidence cannot re-stamp an old baseline")
        let fallback = Rank.compare(legacy, tokens: words, evidence: nil, current: second)
        try expect(fallback?.ordered == original, "Missing context preserves exact baseline including aliases")
        let result = Rank.compare(legacy, tokens: words, evidence: bHits, current: second)
        try expect(result?.ordered == [original[1], original[0]], "Project B wins the ambiguous spoken form")
        try expect(result?.ordered.map(\.id) == ["cedardisk", "cedardesk"], "Stable ordered IDs")
        try expect(result?.accepted(for: first) == nil, "A different request cannot consume B")
        try await switchProjects(index, first: first, second: second, tokens: words, a: a, b: b)
        try controls(bHits, words: words)
        try await matching(index, file: b, request: second)
        try cutoffs(bHits, words: words)
        try expect(try await index.snapshot() == snapshot, "Shadow queries never modify the sidecar")
        try await index.remove(identity(b), scanID: 2)
        let after = Rank.Request(recording: second.recording, target: second.target, query: second.query,
                                 policyRevision: second.policyRevision, generation: try await index.snapshot().generation)
        let removed = try await index.shadowEvidence(for: context(b), tokens: words, request: after)
        try expect(removed == nil && result?.accepted(for: after) == nil, "Withdrawn and stale results stay out")
        let restored = Rank.compare(inputs(original, for: after), tokens: words, evidence: removed, current: after)
        try expect(restored?.ordered == original, "Withdrawal restores prior ordered output")
        do {
            _ = try await index.shadowEvidence(for: context(b), tokens: words, request: second)
            throw Failure.assertion("Old generation was accepted")
        } catch Index.Failure.staleScan {}
        try await linksAndBounds(index)
        await index.close()
        print("Dictation context ranking tests passed")
    }

    static func switchProjects(
        _ index: Index, first: Rank.Request, second: Rank.Request, tokens: [String],
        a: Policy.SourceDescriptor, b: Policy.SourceDescriptor
    ) async throws {
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        defer { release.finish(); signal.finish() }
        let delayed = Task {
            let evidence: Rank.Evidence?
            do {
                evidence = try await index.shadowEvidence(for: context(a), tokens: tokens, request: first)
            } catch {
                signal.finish()
                throw error
            }
            signal.finish()
            for await _ in resume { break }
            return Rank.compare(inputs(original, for: first), tokens: tokens, evidence: evidence, current: first)
        }
        defer { delayed.cancel() }
        for await _ in ready { break }
        let newer = try await index.shadowEvidence(for: context(b), tokens: tokens, request: second)
        let active = Rank.compare(inputs(original, for: second), tokens: tokens, evidence: newer, current: second)
        release.finish()
        let stale = try await delayed.value
        try expect(stale?.ordered.first == original.first, "A still ranks its own term first")
        try expect(stale?.accepted(for: second) == nil, "Late A result discarded")
        try expect(active?.accepted(for: second)?.first == original.last, "B remains authoritative")
    }

    static func controls(_ evidence: Rank.Evidence, words: [String]) throws {
        func ordered(_ input: Rank.Inputs) -> [Candidate]? {
            Rank.compare(input, tokens: words, evidence: evidence, current: evidence.request)?.ordered
        }
        let stamp = evidence.request
        try expect(ordered(inputs(original, for: stamp, protected: ["cedardesk"])) == original, "Dictionary wins")
        let learned = DictationWordEntry(id: "cedardesk", canonical: "CedarDesk", sources: [.learned],
                                          aliases: [], seenCount: 1, confirmationCount: 0, editLearnCount: 1,
                                          appBundleIDs: [], lastSeenAt: instant)
        try expect(ordered(inputs(original, for: stamp, entries: [learned.id: learned])) == original, "Correction wins")
        for block in ["cedardisk", "→cedardisk"] {
            try expect(ordered(inputs(original, for: stamp, blocked: [block])) == [original[0]], "Canonical block wins")
        }
        for block in ["cedar desk", "cedar desk→cedardesk"] {
            let filtered = ordered(inputs(original, for: stamp, blocked: [block]))
            try expect(filtered?.last == Candidate("CedarDesk"), "Alias block wins before matching")
        }
        let duplicate = original + [Candidate("cedardisk", aliases: ["Cedar Disk", "cedar disk"])]
        let merged = ordered(inputs(duplicate, for: stamp))
        try expect(merged == [Candidate("CedarDisk", aliases: ["Cedar Disk"]), original[0]], "Preferred case and aliases")
        try expect(ordered(inputs([], for: stamp, ambiguous: ["cedardisk"])) == [], "Ambiguous name excluded")
    }

    static func matching(_ index: Index, file: Policy.SourceDescriptor, request: Rank.Request) async throws {
        for text in ["Cedar Disk", "Ce Dar Disk", "Faros", "garden", "Tim", "UnrelatedProbe", "नमस्ते", "বাংলা"] {
            let tokens = Rank.tokens(from: text)
            let evidence = try await index.shadowEvidence(for: context(file), tokens: tokens, request: request)
            let output = Rank.compare(inputs([], for: request), tokens: tokens, evidence: evidence, current: request)
            switch text {
            case "Cedar Disk", "Ce Dar Disk":
                try expect(evidence?.hits.contains { $0.match == .exact && $0.spelling == "CedarDisk" } == true,
                           "Joined exact phrase")
                try expect(output?.ordered == [Candidate("CedarDisk")], "Multiple lanes merge once")
            case "Faros":
                try expect(output?.ordered == [Candidate("Pharos")], "Phonetic-only candidate")
            default:
                try expect(output?.ordered == [], "No short, common or unmatched additions")
            }
        }
        let multiRequest = request
        let multiTokens = Rank.tokens(from: "Cedar Desk")
        let multiEvidence = Rank.Evidence(
            request: multiRequest, document: try identity(file), project: .init(rawValue: "Borealis"),
            hits: [.init(spelling: "Cedar Desk", match: .exact, proximity: .document),
                   .init(spelling: "CedarDusk", match: .prefix, proximity: .document)]
        )
        let multiBaseline = [Candidate("CedarDusk"), Candidate("Cedar Desk")]
        let multiOut = Rank.compare(inputs(multiBaseline, for: multiRequest), tokens: multiTokens,
                                    evidence: multiEvidence, current: multiRequest)
        try expect(multiOut?.ordered.first == Candidate("Cedar Desk"), "Multi-word whole term wins exact match")
        let componentTokens = Rank.tokens(from: "Cedar")
        let componentEvidence = Rank.Evidence(
            request: multiRequest, document: try identity(file), project: .init(rawValue: "Borealis"),
            hits: [.init(spelling: "Cedar_Desk", match: .prefix, proximity: .document),
                   .init(spelling: "Cedar", match: .exact, proximity: .project)]
        )
        let componentOut = Rank.compare(
            inputs([Candidate("Cedar_Desk"), Candidate("Cedar")], for: multiRequest),
            tokens: componentTokens, evidence: componentEvidence, current: multiRequest
        )
        try expect(componentOut?.ordered.first == Candidate("Cedar"),
                   "Component match stays prefix and never outranks true exact match")
        let tokens = Rank.tokens(from: (0..<200).map { "term\($0)" }.joined(separator: " "))
        try expect(tokens.count == 64 && Set(tokens).count == 64 && tokens.first == "term199", "Recent token cap")
        do {
            _ = try await index.shadowEvidence(for: context(file), tokens: tokens + ["extra"], request: request)
            throw Failure.assertion("Oversized lookup accepted")
        } catch Index.Failure.invalidInput {}
    }

    static func cutoffs(_ evidence: Rank.Evidence, words: [String]) throws {
        for limit in [25, 400] {
            let baseline = (0..<limit).map { Candidate("CedarFixture\($0)") } + [original[1]]
            let input = inputs(baseline, for: evidence.request)
            let output = Rank.compare(input, tokens: words, evidence: evidence, current: evidence.request)
            guard let output else { throw Failure.assertion("Missing cutoff comparison") }
            try expect(!baseline.prefix(limit).contains(original[1]), "Target starts outside cutoff")
            try expect(output.ordered.count <= 400 && output.ordered.first == original[1], "Target reaches first place")
            print("Synthetic inclusion@\(limit) 0/1 -> 1/1")
        }
    }

    static func linksAndBounds(_ index: Index) async throws {
        let active = source("Delta")
        let direct = source("Delta", "Guide.md")
        let distant = source("Delta", "Other.md")
        try await index.replace(distant, terms: [.init("QuartzAlpha", weight: 100)], scanID: 3)
        try await index.replace(direct, terms: [.init("QuartzBeta")], scanID: 3, links: [identity(distant)])
        try await index.replace(active, terms: [.init("QuartzZulu")], scanID: 3, links: [identity(direct)])
        let stamp = request(try await index.snapshot().generation)
        let tokens = Rank.tokens(from: "Quartz")
        let evidence = try await index.shadowEvidence(for: context(active), tokens: tokens, request: stamp)
        let ranked = Rank.compare(inputs([], for: stamp), tokens: tokens, evidence: evidence, current: stamp)
        try expect(ranked?.ordered.map(\.spelling) == ["QuartzZulu", "QuartzAlpha", "QuartzBeta"],
                   "Direct, ordinary project, then one-hop evidence")
        let linked = evidence?.hits.filter { $0.proximity == .linked }.map(\.spelling)
        try expect(linked == ["QuartzBeta"], "Two hops do not count as explicitly linked")
        for offset in 0..<2 {
            let terms = (0..<90).map { Index.Term("QuartzItem\(offset * 90 + $0)") }
            try await index.replace(source("Delta", "Extra\(offset).md"), terms: terms, scanID: 4)
        }
        let capped = try await index.shadowEvidence(for: context(active), tokens: tokens,
                                                     request: request(try await index.snapshot().generation))
        let prefix = capped?.hits.filter { $0.match == .prefix }
        try expect(prefix?.count == 128 && prefix?.first?.spelling == "QuartzZulu", "Bounded lane keeps direct hit")
    }
}
