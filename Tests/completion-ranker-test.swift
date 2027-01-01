import Foundation

@main
@MainActor
struct CompletionRankerTest {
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

    static func main() {
        testLexicalHierarchy()
        testUnicodeSafety()
        testDeterministicTieBreakAndLimit()
        testLiteralAtFilter()
        testAdaptiveRankerIntegration()
        testCaseSensitiveRankingAndLiteralAt()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    private static func makeItem(
        id: String,
        source: CompletionSourceID = .manual,
        kind: CompletionKind = .text,
        key: String? = nil,
        label: String,
        expansion: String? = nil,
        description: String? = nil,
        isSensitive: Bool = false
    ) -> CompletionItem {
        CompletionItem(
            id: id,
            source: source,
            kind: kind,
            key: key ?? label,
            label: label,
            expansion: expansion,
            description: description,
            isSensitive: isSensitive
        )
    }

    private static func testLexicalHierarchy() {
        let items = [
            makeItem(id: "subseq", label: "g_i_t_tool"),
            makeItem(id: "substr", label: "digitize"),
            makeItem(id: "camel", label: "myGitTool"),
            makeItem(id: "boundary", label: "my-git-tool"),
            makeItem(id: "prefix", label: "gitlab"),
            makeItem(id: "exact", label: "git")
        ]
        let ranked = CompletionFuzzyRanker.rank(items: items, query: "git")
        expect(ranked.count == 6, "all 6 git variants match")
        expect(
            ranked.map(\.item.id) == ["exact", "prefix", "boundary", "camel", "substr", "subseq"],
            "ranking order is exact > prefix > word-boundary > camelCase > substring > subsequence")

        let unrelated = CompletionFuzzyRanker.rank(
            items: [makeItem(id: "no", label: "calendar")], query: "git")
        expect(unrelated.isEmpty, "non-matching items are filtered out")
    }

    private static func testUnicodeSafety() {
        let items = [
            makeItem(id: "cafe", label: "café"),
            makeItem(id: "naive", label: "naïve"),
            makeItem(id: "jp", label: "日本語テスト"),
            makeItem(id: "strasse", label: "Straße")
        ]

        let cafeMatches = CompletionFuzzyRanker.rank(items: items, query: "cafe")
        expect(cafeMatches.first?.item.id == "cafe", "diacritic-insensitive match finds café")
        if let hit = cafeMatches.first {
            expect(isValidRanges(hit.labelHighlights, in: hit.item.label), "café highlight ranges valid")
            expect(hit.labelHighlights == [0..<4], "café highlights whole word")
        }

        let naiveMatches = CompletionFuzzyRanker.rank(items: items, query: "naiv")
        expect(naiveMatches.first?.item.id == "naive", "prefix match finds naïve")
        if let hit = naiveMatches.first {
            expect(isValidRanges(hit.labelHighlights, in: hit.item.label), "naïve highlight ranges valid")
        }

        let jpMatches = CompletionFuzzyRanker.rank(items: items, query: "語テ")
        expect(jpMatches.first?.item.id == "jp", "CJK substring matches")
        if let hit = jpMatches.first {
            expect(isValidRanges(hit.labelHighlights, in: hit.item.label), "CJK highlight ranges valid")
            expect(hit.labelHighlights == [2..<4], "CJK highlight uses Character indices")
        }

        let strasseMatches = CompletionFuzzyRanker.rank(items: items, query: "ss")
        expect(strasseMatches.first?.item.id == "strasse", "ligature folding matches Straße")
        if let hit = strasseMatches.first {
            expect(isValidRanges(hit.labelHighlights, in: hit.item.label), "Straße highlight ranges stay in bounds")
            expect(hit.labelHighlights == [4..<5], "Straße maps expanded ss back to orig index 4")
        }
    }

    private static func testDeterministicTieBreakAndLimit() {
        let items = [
            makeItem(id: "b", label: "alpha"),
            makeItem(id: "a", label: "alpha"),
            makeItem(id: "c", label: "alpha-beta"),
            makeItem(id: "d", label: "alpha-gamma")
        ]
        let ranked = CompletionFuzzyRanker.rank(items: items, query: "alpha", limit: 3)
        expect(ranked.count == 3, "limit caps output count")
        expect(ranked.map(\.item.id) == ["a", "b", "c"], "ties break deterministically by label then id")

        let zeroLimit = CompletionFuzzyRanker.rank(items: items, query: "alpha", limit: 0)
        expect(zeroLimit.isEmpty, "limit 0 returns empty")
    }

    private static func testLiteralAtFilter() {
        let items = [
            makeItem(id: "team-snippet", label: "Notify team", expansion: "Ping @team for review"),
            makeItem(id: "team-key", key: "@team-oncall", label: "Oncall handle"),
            makeItem(id: "other", label: "Regular team note", expansion: "No handle here")
        ]
        let matches = CompletionFuzzyRanker.filterLiteralAt(items: items, literalQuery: "team")
        expect(matches.map(\.item.id) == ["team-key", "team-snippet"], "filterLiteralAt finds literal @team entries")
    }

    private static func testAdaptiveRankerIntegration() {
        let now = 1_767_225_600.0
        let context = LearningContext(frontmostBundleID: "com.apple.Terminal", hourBucket: 2, isWeekend: false)

        let snippetA = makeItem(id: "snip:alpha", source: .manual, label: "deploy-alpha")
        let snippetB = makeItem(id: "snip:beta", source: .manual, label: "deploy-beta")
        let pathItem = makeItem(id: "path:/tmp/deploy-z", source: .path, kind: .path, label: "deploy-z")
        let sensitiveItem = makeItem(
            id: "sec:deploy-token", source: .manual, label: "deploy-token", isSensitive: true)

        let learnedItems: [String: LearnedItemRecord] = [
            snippetB.id: LearnedItemRecord(
                scope: .snippet, itemKey: snippetB.id, totalWeight: 10,
                interactionCount: 10, lastUsedAt: now, decayedFrecency: 10, frecencyAnchor: now),
            pathItem.id: LearnedItemRecord(
                scope: .snippet, itemKey: pathItem.id, totalWeight: 100,
                interactionCount: 100, lastUsedAt: now, decayedFrecency: 100, frecencyAnchor: now),
            sensitiveItem.id: LearnedItemRecord(
                scope: .snippet, itemKey: sensitiveItem.id, totalWeight: 100,
                interactionCount: 100, lastUsedAt: now, decayedFrecency: 100, frecencyAnchor: now)
        ]
        let queryPairs: [String: [LearnedQueryPairRecord]] = [
            "dep": [
                LearnedQueryPairRecord(
                    scope: .snippet, normalizedQuery: "dep", itemKey: snippetB.id,
                    score: 5, count: 5, lastUsedAt: now),
                LearnedQueryPairRecord(
                    scope: .snippet, normalizedQuery: "dep", itemKey: pathItem.id,
                    score: 50, count: 50, lastUsedAt: now),
                LearnedQueryPairRecord(
                    scope: .snippet, normalizedQuery: "dep", itemKey: sensitiveItem.id,
                    score: 50, count: 50, lastUsedAt: now)
            ]
        ]
        let snapshot = LearningScopeSnapshot(
            scope: .snippet,
            items: learnedItems,
            queryPairs: queryPairs,
            skipPenalties: [:],
            contextAffinities: [:],
            queryMatcher: SuffixQueryMatcher(queries: ["dep"])
        )

        let items = [snippetA, snippetB, pathItem, sensitiveItem]
        let rankedQuery = CompletionFuzzyRanker.rank(
            items: items, query: "dep", learningSnapshot: snapshot, context: context, now: now)
        expect(rankedQuery.first?.item.id == snippetB.id, "adaptive boost promotes learned snippetB")

        let pathScore = rankedQuery.first { $0.item.id == pathItem.id }?.score
        let sensScore = rankedQuery.first { $0.item.id == sensitiveItem.id }?.score
        let alphaScore = rankedQuery.first { $0.item.id == snippetA.id }?.score
        let unlearnedBaseline = CompletionFuzzyRanker.rank(items: items, query: "dep")
        let pathBaseline = unlearnedBaseline.first { $0.item.id == pathItem.id }?.score
        let sensBaseline = unlearnedBaseline.first { $0.item.id == sensitiveItem.id }?.score
        let alphaBaseline = unlearnedBaseline.first { $0.item.id == snippetA.id }?.score

        expect(pathScore == pathBaseline, "@path item is NEVER boosted by AdaptiveRanker")
        expect(sensScore == sensBaseline, "sensitive item is NEVER boosted by AdaptiveRanker")
        expect(alphaScore == alphaBaseline, "unlearned snippetA keeps baseline score")

        let rankedEmpty = CompletionFuzzyRanker.rank(
            items: items, query: "", learningSnapshot: snapshot, context: context, now: now)
        expect(rankedEmpty.first?.item.id == snippetB.id, "empty query promotes learned snippetB")
        let pathEmpty = rankedEmpty.first { $0.item.id == pathItem.id }?.score
        let sensEmpty = rankedEmpty.first { $0.item.id == sensitiveItem.id }?.score
        expect(pathEmpty == 0, "@path item gets 0 empty-state adaptive score")
        expect(sensEmpty == 0, "sensitive item gets 0 empty-state adaptive score")
    }

    private static func isValidRanges(_ ranges: [Range<Int>], in text: String) -> Bool {
        let count = text.count
        return ranges.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= count && $0.lowerBound < $0.upperBound }
    }

    private static func testCaseSensitiveRankingAndLiteralAt() {
        let upper = CompletionItem(id: "u", source: .manual, kind: .text, key: "Deploy", label: "Deploy")
        let lower = CompletionItem(id: "l", source: .manual, kind: .text, key: "deploy", label: "deploy")
        let ranked = CompletionFuzzyRanker.rank(
            items: [upper, lower], query: "Deploy", caseSensitive: true)
        expect(ranked.map(\.item.id) == ["u"], "caseSensitive rank keeps only exact-case match")

        let atUpper = CompletionItem(id: "au", source: .manual, kind: .text, key: "@Team", label: "@Team")
        let atLower = CompletionItem(id: "al", source: .manual, kind: .text, key: "@team", label: "@team")
        let lit = CompletionFuzzyRanker.filterLiteralAt(
            items: [atUpper, atLower], literalQuery: "Team", caseSensitive: true)
        expect(lit.map(\.item.id) == ["au"], "caseSensitive literalAt keeps only exact-case match")
    }
}
