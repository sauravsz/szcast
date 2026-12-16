import Foundation

// The benchmark runs from a fresh scratch directory, never the installed app's support folder.
enum AppPaths {
    static func applicationSupport() -> URL { URL(filePath: FileManager.default.currentDirectoryPath) }
}

@main
@MainActor
struct CorrectionPerformance {
    typealias Candidate = (canonical: String, aliases: [String])
    private struct BlockFile: Encodable {
        let fileID = UUID()
        let entries: [BlockedWordEntry]
    }

    static func main() throws {
        let suite = "org.example.correction.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileWriteUnknown) }
        defaults.setVolatileDomain(["dictationEnabledVocabularyPacks": [String]()], forName: UserDefaults.argumentDomain)
        let root = AppPaths.applicationSupport()
        func store(blocks: Int) throws -> DictationDictionaryStore {
            let file = root.appending(path: "blocked-\(blocks).json")
            let entries = (0..<blocks).map { BlockedWordEntry(heard: "heard \($0)", canonical: "OtherFixture\($0)") }
            try JSONEncoder().encode(BlockFile(entries: entries)).write(to: file)
            let dictionary = DictationDictionaryStore(
                fileURL: root.appending(path: "words.json"), snippetsFileURL: root.appending(path: "snippets.json"),
                blockedWordsFileURL: file, defaults: defaults)
            precondition(dictionary.words.isEmpty && dictionary.enabledPacks.isEmpty && dictionary.blockedWords.count == blocks)
            return dictionary
        }
        let plain = try store(blocks: 0)
        let blocked = try store(blocks: 32)
        DictationCommonEnglishLexicon.warmUp()
        checkExamples(plain)
        DictationAccuracyCases.run(using: plain)
        print("stage,candidates,n,median_ms,p95_ms,max_ms")
        let sample = "Please send river desk to the team and check the latest notes before lunch"
        let expected = "Please send QuartzBoard to the team and check the latest notes before lunch"
        for count in [28, 400] {
            let targets: [Candidate] = [("QuartzBoard", ["river desk"])]
                + (1..<count).map { ("SyntheticAtlasTool\($0)", [String]()) }
            let reversed = Array(targets.reversed())
            for (label, dictionary, rotate) in [("steady", plain, false), ("reordered", plain, true),
                                                ("reordered_32_blocks", blocked, true)] {
                measure(label, count, expected: expected) { i in
                    recover(dictionary, sample, rotate && !i.isMultiple(of: 2) ? reversed : targets)
                }
            }
        }
        for count in [1, 24] {
            let prose = Array(repeating: "Review the notes. send the report.", count: count).joined(separator: " ")
            let expected = Array(repeating: "Review the notes. Send the report.", count: count).joined(separator: " ") + " "
            measure("format_\(count)_paragraphs", 0, expected: expected) { _ in
                DictationTextFormatter.format(prose, context: nil)
            }
        }
    }

    /// The old coordinator filtered blocks before invoking the store. Include that cost on both sides.
    private static func recover(_ store: DictationDictionaryStore, _ text: String, _ list: [Candidate]) -> String {
        #if BATCH_ONE
        var blocked: [String: [String]] = [:]
        for entry in store.blockedWords {
            let key = entry.canonical.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            blocked[key, default: []].append(entry.heard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        let lower = text.lowercased()
        let allowed = list.compactMap { item -> Candidate? in
            guard !store.isBlockedPair(heard: "", canonical: item.canonical) else { return nil }
            let aliases = item.aliases.filter { !store.isBlockedPair(heard: $0, canonical: item.canonical) }
            guard item.aliases.isEmpty || !aliases.isEmpty else { return nil }
            if let excluded = blocked[item.canonical.lowercased()],
               excluded.contains(where: { !$0.isEmpty && lower.contains($0) }) { return nil }
            return (item.canonical, aliases)
        }
        return store.applyContextualPhoneticRecovery(to: text, candidates: allowed)
        #else
        return store.applyRankedRecovery(to: text, candidates: list)
        #endif
    }

    private static func checkExamples(_ store: DictationDictionaryStore) {
        let terms: [Candidate] = [("QuartzBoard", ["river desk"]), ("Subramanian", []), ("GraphiteDB", [])]
        let positives = [
            ("river desk", "QuartzBoard"), ("river-desk", "QuartzBoard"),
            ("meet subramanyan", "meet Subramanian"), ("use grafitedb", "use GraphiteDB"),
            ("আজ river desk", "আজ QuartzBoard"), ("river desk भेजें", "QuartzBoard भेजें")
        ]
        let negatives = [
            "river. desk", "river, desk", "river\ndesk", "river বাংলা desk", "river और desk", "river / desk",
            "river desk_name", "বাংলাriver desk", "river deské", "Please check the report", "The house is ready"
        ]
        let hits = positives.filter { recover(store, $0.0, terms) == $0.1 }.count
        let changes = negatives.filter { recover(store, $0, terms) != $0 }.count
        print("# synthetic text: exact=\(hits)/\(positives.count) false_changes=\(changes)/\(negatives.count)")
        #if !BATCH_ONE
        precondition(hits == positives.count && changes == 0, "Synthetic correction regression")
        #endif
    }

    private static func measure(_ label: String, _ count: Int, expected: String, run: (Int) -> String) {
        var times: [Double] = []
        for i in 0..<110 {
            let start = ContinuousClock.now
            let result = run(i)
            let elapsed = start.duration(to: .now).components
            precondition(result == expected, "Unexpected output at \(label), sample \(i)")
            if i >= 10 { times.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15) }
        }
        times.sort()
        let columns = [(times[49] + times[50]) / 2, times[94], times[99]].map {
            String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0)
        }
        print("\(label),\(count),100,\(columns.joined(separator: ","))")
    }
}
