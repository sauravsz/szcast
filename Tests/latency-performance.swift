import CryptoKit
import Foundation
import Observation

/// Synthetic component timings, not input-to-display latency. Run via Scripts/benchmark-latency.sh.
@main
@MainActor
struct LatencyPerformance {
    private struct Command {
        let profile: SearchProfile
        let signals: LauncherOrder.Signals
    }

    private static let topics = ["Atlas", "Cedar", "Delta", "Echo", "Harbor", "Maple", "Quartz", "River", "Solace", "Violet"]
    private static let queries = ["a", "at", "atlas", "ce", "cedar", "ma", "maple", "qu", "river", "violet"]
    private static let editor = "org.example.editor"
    private static let screen = ["QuartzBoard", "MapleDesk", "CedarLabs"]
    private static let transcript = "Please review river craft and atlas sync before the meeting"

    static func main() async throws {
        let fm = FileManager.default
        let root = URL(filePath: fm.currentDirectoryPath).appending(path: "build/latency/\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        print("stage,entries,n,median_ms,p95_ms,max_ms,total_hits")
        for size in [1_000, 5_000] { await launcher(size) }
        try await files(in: root, size: 100_000)
        DictationCommonEnglishLexicon.warmUp()
        for size in [1_000, 5_000] { try await vocabulary(in: root, size: size) }
        #if PHASE_ONE
        await measure("atlas.instant_recovery", 0) { _ in
            await DictationWordRepository.rankRecoveryCandidates(
                entries: [], for: editor, screenTerms: screen, transcript: transcript).count
        }
        #elseif !PRE_RELIABILITY
        let empty = DictationWordRepository(fileURL: root.appending(path: "empty.json"))
        await measure("atlas.instant_recovery", 0) { _ in
            await empty.rankedRecoveryCandidates(
                for: editor, screenTerms: screen, transcript: transcript, useRepository: false).count
        }
        #endif
    }

    private static func measure(_ name: String, _ size: Int, run: @MainActor (Int) async -> Int) async {
        var samples: [Double] = []
        var hits = 0
        for i in 0..<110 {
            let start = ContinuousClock.now
            let count = await run(i % queries.count)
            let elapsed = start.duration(to: .now).components
            precondition(count > 0, "\(name) returned no hits for fixture \(i)")
            if i < 10 { continue }
            hits += count
            samples.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
        }
        if name == "launcher.rank" {
            for i in queries.indices {
                let times = stride(from: i, to: samples.count, by: queries.count).map { samples[$0] }.sorted()
                let middle = times.count / 2
                let median = (times[middle - 1] + times[middle]) / 2
                print("# launcher \(size) query=\(queries[i]) n=\(times.count) median_ms=\(String(format: "%.3f", median))")
            }
        }
        samples.sort()
        let times = [(samples[49] + samples[50]) / 2, samples[94], samples[99]]
            .map { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) }
        print("\(name),\(size),100,\(times.joined(separator: ",")),\(hits)")
    }

    private static func launcher(_ size: Int) async {
        let items = (0..<size).map { index -> Command in
            let title = "\(topics[index % topics.count]) Project \(index)"
            var sources = EntryNaming.Sources(name: title)
            sources.subtitle = index.isMultiple(of: 2) ? "Open workspace" : "Find documents"
            sources.keywords = ["research", "notes"]
            let signals = LauncherOrder.Signals(
                alias: nil, usage: LauncherUsage(frecency: Double(1 + index % 31), searchTerms: []),
                priority: index % 4, title: title)
            return Command(profile: EntryNaming.profile(for: sources), signals: signals)
        }
        func rank(_ query: String) -> Int {
            LauncherOrder.ranked(items, query: .init(query), sensitivity: .default, limit: 200,
                                 profile: \.profile, signals: \.signals).count
        }
        await measure("launcher.rank", size) { i in rank(queries[i]) }
        await measure("launcher.broad", size) { _ in rank("a") }
        await measure("launcher.specific", size) { _ in rank("atlas") }
    }

    private static func files(in root: URL, size: Int) async throws {
        // One mapped snapshot, no crawl and no individual fixture files.
        let policy = FileSearchPolicy(scopes: [root.path], ignorePatterns: [], includesHiddenFiles: false, homeDirectory: root)
        var listing = FileIndexCrawler.Listing()
        for i in 0..<size {
            let name = "\(topics[i % topics.count])-report-\(i).pdf"
            listing.entries.append(.init(
                nameStart: UInt32(listing.names.count), nameLength: UInt16(name.utf8.count),
                isDirectory: false, prior: 1, mtime: UInt32(1_750_000_000 + i), child: FileIndexCrawler.none))
            listing.names.append(contentsOf: name.utf8)
        }
        let url = root.appending(path: "synthetic.bin")
        try FileIndexSnapshot.write([listing], roots: [(root.path, 1)], eventID: 0, fingerprint: policy.fingerprint, to: url)
        guard let snapshot = FileIndexSnapshot(contentsOf: url) else { throw CocoaError(.fileReadCorruptFile) }
        let index = FileIndex()
        index.replace(with: snapshot, policy: policy)
        precondition(index.itemCount == size)
        let session = FileSearchSession(index: index)
        var stale = 0
        await measure("files.request_to_ready", size) { i in
            let query = queries[i]
            session.search(query)
            if !session.results.isEmpty { stale += 1 }
            while session.state == .searching {
                await withCheckedContinuation { continuation in
                    withObservationTracking { _ = session.state } onChange: { continuation.resume() }
                }
            }
            precondition(session.activeQuery == query && session.state == .ready)
            return session.results.count
        }
        print("# previous rows retained immediately after query change (excluding first request): \(stale)/109")
    }

    private static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Int64(info.phys_footprint)
    }

    private static func vocabulary(in root: URL, size: Int) async throws {
        let now = Date()
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        let words = (0..<size).map { index -> DictationWordEntry in
            let group = index / topics.count
            let suffix = String([alphabet[group / alphabet.count], alphabet[group % alphabet.count]])
            let term = topics[index % topics.count] + "Craft" + suffix
            return DictationWordEntry(
                id: term.lowercased(), canonical: term, sources: [.markdown], aliases: [],
                seenCount: 1 + index % 13, confirmationCount: 0, editLearnCount: 0,
                appBundleIDs: index.isMultiple(of: 7) ? [editor] : [],
                lastSeenAt: now.addingTimeInterval(-Double(index * 600)), isFocused: index.isMultiple(of: 31))
        }
        let file = root.appending(path: "atlas-\(size).json")
        try JSONEncoder().encode(words).write(to: file)
        let repo = DictationWordRepository(fileURL: file)
        precondition(repo.entries.count == size, "Expected \(size) fixture entries, loaded \(repo.entries.count)")
        #if !PRE_RELIABILITY
        let before = footprint()
        let coldStart = ContinuousClock.now
        #if PHASE_ONE
        let cold = await DictationWordRepository.rankRecoveryCandidates(
            entries: repo.entries, for: editor, screenTerms: screen, transcript: transcript)
        #else
        let cold = await repo.rankedRecoveryCandidates(
            for: editor, screenTerms: screen, transcript: transcript, now: now)
        #endif
        let coldTime = coldStart.duration(to: .now).components
        let delta = footprint() - before
        let coldMS = Double(coldTime.seconds) * 1_000 + Double(coldTime.attoseconds) / 1e15
        print("# atlas first rank entries=\(size) ms=\(String(format: "%.3f", coldMS)) footprint_delta_bytes=\(delta)")
        let hints = repo.relevantTerms(forTranscript: transcript, activeBundleID: editor, maxTerms: 28, now: now)
        let ordered = cold.map { [$0.canonical] + $0.aliases } + [hints]
        let encoded = try JSONEncoder().encode(ordered)
        let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        print("# atlas ordered candidates + hints entries=\(size) sha256=\(digest)")
        #if !PHASE_ONE
        let reference = repo.acousticRecoveryCandidates(
            for: editor, screenTerms: screen, transcript: transcript, now: now)
        precondition(cold.elementsEqual(reference, by: { $0.canonical == $1.canonical && $0.aliases == $1.aliases }))
        #endif
        #endif
        await measure("atlas.prompt", size) { _ in
            repo.relevantTerms(activeBundleID: editor, maxTerms: 28, now: now).count
        }
        await measure("atlas.transcript_hints", size) { _ in
            repo.relevantTerms(forTranscript: transcript, activeBundleID: editor, maxTerms: 28, now: now).count
        }
        // Hold the executor and data constant to isolate transcript matching from the actor hop.
        await measure("atlas.control_no_text", size) { _ in
            repo.acousticRecoveryCandidates(for: editor, screenTerms: screen).count
        }
        await measure("atlas.control_with_text", size) { _ in
            repo.acousticRecoveryCandidates(for: editor, screenTerms: screen, transcript: transcript).count
        }
        await measure("atlas.accurate_recovery", size) { _ in
            #if PRE_RELIABILITY
            repo.acousticRecoveryCandidates(for: editor, screenTerms: screen).count
            #elseif PHASE_ONE
            await DictationWordRepository.rankRecoveryCandidates(
                entries: repo.entries, for: editor, screenTerms: screen, transcript: transcript).count
            #else
            await repo.rankedRecoveryCandidates(for: editor, screenTerms: screen, transcript: transcript).count
            #endif
        }
    }
}
