import Foundation

/// Fixed synthetic text only. This scores post-recognition edits, not speech recognition or accents.
@MainActor
enum DictationAccuracyCases {
    private struct Edits {
        var substitutions = 0
        var deletions = 0
        var insertions = 0
        var total: Int { substitutions + deletions + insertions }

        mutating func add(_ other: Edits) {
            substitutions += other.substitutions
            deletions += other.deletions
            insertions += other.insertions
        }
    }

    // Split on whitespace and trim outer punctuation only. Keep combining marks and internal decimals.
    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: \.isWhitespace).compactMap { part in
            let token = part.trimmingCharacters(in: .punctuationCharacters)
            return token.isEmpty ? nil : token
        }
    }

    // Two-row word alignment. Prefer substitution, then deletion, then insertion on equal cost.
    private static func score(_ reference: [String], _ output: [String]) -> Edits {
        var previous = (0...output.count).map { Edits(insertions: $0) }
        for (i, expected) in reference.enumerated() {
            var row = [Edits(deletions: i + 1)]
            for (j, word) in output.enumerated() {
                var best = previous[j]
                if word != expected { best.substitutions += 1 }
                if previous[j + 1].total + 1 < best.total {
                    best = previous[j + 1]
                    best.deletions += 1
                }
                if row[j].total + 1 < best.total {
                    best = row[j]
                    best.insertions += 1
                }
                row.append(best)
            }
            previous = row
        }
        return previous[output.count]
    }

    private typealias Candidate = (canonical: String, aliases: [String])
    private struct Example {
        let input: String
        let expected: String
        let terms: [Candidate]

        init(_ input: String, _ expected: String? = nil, terms: [Candidate] = []) {
            self.input = input
            self.expected = expected ?? input
            self.terms = terms
        }
    }

    static func run(using store: DictationDictionaryStore) {
        precondition(score(["one"], []).deletions == 1 && score([], ["one"]).insertions == 1)
        precondition(score(words("कल 12 बजे"), words("कल 13 बजे")).substitutions == 1)
        precondition(score(words("কাজ হবে"), words("কাজ হবে না")).insertions == 1)
        let initials: [Candidate] = [("SDK", []), ("MCP", [])]
        let names: [Candidate] = [("Subramanian", ["subra manian"]), ("GraphiteDB", ["graphite dee bee"])]
        let groups: [(String, [Example])] = [
            ("indian_english", [
                Example("The invoice is ₹1,25,000.00 for April."), Example("Call extension 4 4 7 7"),
                Example("We had had a meeting in Kolkata."), Example("Please check that that is correct."),
                Example("The the consignment arrived", "The consignment arrived"),
                Example("Meet subra manian today", "Meet Subramanian today", terms: names),
                Example("Do not write please subscribe"), Example("Subtitles by Friday, please."),
                Example("Is v2.1 ready?\nYes! Yes! Yes!", "Is v2.1 ready?\nYes!"),
                Example("Send it. Thanks for watching!", "Send it."), Example("Subtitles by Amara.org", "")
            ]),
            ("hindi", [
                Example("कल ५ बजे मिलेंगे।"), Example("यह काम नहीं करना है।"),
                Example("कब आएँगे? आज। आज। आज।", "कब आएँगे? आज।"),
                Example("कमरा 3 3 1 है"), Example("कृपया फिर से भेजें। Please subscribe.", "कृपया फिर से भेजें।")
            ]),
            ("bengali", [
                Example("আমি আজ অফিসে যাব না।"), Example("দাম ১২.৫০ টাকা।"),
                Example("কখন আসবে? আজ। আজ। আজ।", "কখন আসবে? আজ।"),
                Example("নম্বর 5 5 2"), Example("রিপোর্ট পাঠাও। Thanks for watching!", "রিপোর্ট পাঠাও।")
            ]),
            ("mixed", [
                Example("আজ s d k দেখাও", "আজ SDK দেখাও", terms: initials),
                Example("m c p चालू करो", "MCP चालू करो", terms: initials),
                Example("আজ graphite dee bee", "আজ GraphiteDB", terms: names),
                Example("subra manian को बुलाओ", "Subramanian को बुलाओ", terms: names),
                Example("s d q", terms: initials), Example("s, d k", terms: initials),
                Example("subra और manian", terms: names), Example("graphite আজ dee bee", terms: names),
                Example("dheere dheere बोलो"), Example("aste aste বলো"), Example("আজ 2 2 बजे")
            ])
        ]
        var failures = [String]()
        for (language, cases) in groups {
            var edits = Edits()
            var count = 0
            var exact = 0
            var unwanted = 0
            for (index, sample) in cases.enumerated() {
                let clean = DictationTextFormatter.collapseRepetitions(DictationTextFormatter.stripHallucinations(sample.input))
                let output = store.applyContextualPhoneticRecovery(to: clean, candidates: sample.terms)
                let reference = words(sample.expected)
                edits.add(score(reference, words(output)))
                count += reference.count
                if output == sample.expected { exact += 1 } else {
                    if sample.input == sample.expected { unwanted += 1 }
                    failures.append("\(language)[\(index)]")
                }
            }
            let rate = String(format: "%.2f", 100 * Double(edits.total) / Double(max(1, count)))
            print("# \(language) exact=\(exact)/\(cases.count) unwanted=\(unwanted) words=\(count) "
                + "S=\(edits.substitutions) D=\(edits.deletions) I=\(edits.insertions) text_error_pct=\(rate)")
        }
        let checks: [(String, String, Bool)] = [
            ("", "Thank you.", false), ("Order 120 units", "Order 1200 units.", false),
            ("Pay 12.50 today", "Pay 1250 today.", false), ("Ship version 1.2", "Ship version 1.3.", false),
            ("Do not send it", "Do send it.", false), ("Send the file", "Never send the file.", false),
            ("Do not call", "Don't call.", true), ("Call at five", "Call at 5.", true),
            ("আজ রিপোর্ট পাঠাও", "Send the report.", false), ("कल काम करो", "কাল কাজ করো।", false),
            ("আজ কাজ হবে না", "আজ কাজ হবে।", false), ("कल मत आना", "कल आना।", false),
            ("कल ५ बजे", "कल 5 बजे।", true), ("আজ ৫ টায়", "আজ 5 টায়।", true),
            ("API কাল চালু করো", "API কাল চালু করো।", true), ("Set 4, no wait, 5", "Set 5.", true)
        ]
        let passed = checks.filter { input, result, expected in
            DictationS1Settings.isSafePolishEdit(original: input, candidate: result, structure: .prose) == expected
        }.count
        print("# simulated polish decisions=\(passed)/\(checks.count)")
        #if !BATCH_ONE && !BATCH_TWO
        precondition(failures.isEmpty, "Unexpected synthetic output: \(failures)")
        precondition(passed == checks.count, "Automatic polish regression")
        #endif
    }
}
