import Foundation

@main
@MainActor
struct CompletionTemplateTest {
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

    private static let fixedDate: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let components = DateComponents(year: 2026, month: 4, day: 15, hour: 9, minute: 7, second: 3)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }()

    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    private static func makeContext(
        now: Date = fixedDate,
        clipboard: @escaping @Sendable () -> String? = { "clip-value" },
        makeUUID: @escaping @Sendable () -> String = { "11111111-2222-3333-4444-555555555555" }
    ) -> CompletionTemplate.Context {
        CompletionTemplate.Context(
            now: now,
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: utc,
            clipboard: clipboard,
            makeUUID: makeUUID
        )
    }

    static func main() {
        testBuiltInVariables()
        testSharedTimestampAndClipboardMemoization()
        testRecursiveCompositionAndDepthLimit()
        testCycles()
        testBuiltInVariablePrecedence()
        testBuiltInCatalogAndOverrides()
        testCursorLanding()
        testUnclosedEmptyAndUnknownTokens()
        testValidationAndURLSchemes()
        testReferencesClipboard()
        testSoleURLAndBridgeStoredSnippets()
        testClipboardDollarZeroNotStripped()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    private static func testBuiltInVariables() {
        let context = makeContext()

        let dateResult = CompletionTemplate.expand("{{date}}", context: context)
        expect(dateResult.text == "2026-04-15", "{{date}} formats yyyy-MM-dd")
        expect(!dateResult.usedClipboard, "{{date}} does not read clipboard")
        expect(dateResult.unresolvedKeys.isEmpty && !dateResult.hitMaxDepth, "{{date}} clean flags")

        let customDate = CompletionTemplate.expand("{{date:yyyy/MM/dd}}", context: context)
        expect(customDate.text == "2026/04/15", "{{date:FORMAT}} uses custom format")

        let blankDateFormat = CompletionTemplate.expand("{{date:   }}", context: context)
        expect(blankDateFormat.text == "2026-04-15", "blank date format falls back to yyyy-MM-dd")

        let timeResult = CompletionTemplate.expand("{{time}}", context: context)
        expect(timeResult.text == "09:07", "{{time}} formats HH:mm")

        let customTime = CompletionTemplate.expand("{{time:HHmmss}}", context: context)
        expect(customTime.text == "090703", "{{time:FORMAT}} uses custom format")

        let blankTimeFormat = CompletionTemplate.expand("{{time: }}", context: context)
        expect(blankTimeFormat.text == "09:07", "blank time format falls back to HH:mm")

        let clipboardResult = CompletionTemplate.expand("val={{clipboard}}", context: context)
        expect(clipboardResult.text == "val=clip-value", "{{clipboard}} emits clipboard text")
        expect(clipboardResult.usedClipboard, "{{clipboard}} sets usedClipboard")

        let nilClipboard = CompletionTemplate.expand("val={{clipboard}}", context: makeContext(clipboard: { nil }))
        expect(nilClipboard.text == "val=", "nil clipboard emits empty string")
        expect(nilClipboard.usedClipboard, "nil clipboard still marks usedClipboard")

        let uuidResult = CompletionTemplate.expand("id={{uuid}}", context: context)
        expect(uuidResult.text == "id=11111111-2222-3333-4444-555555555555", "{{uuid}} calls makeUUID")
    }

    private static func testSharedTimestampAndClipboardMemoization() {
        let context = makeContext()
        let combined = CompletionTemplate.expand(
            "{{date}}|{{date:yyyy}}|{{time}}|{{time:ss}}",
            context: context
        )
        expect(combined.text == "2026-04-15|2026|09:07|03", "single shared timestamp across all tokens")

        final class Counter: @unchecked Sendable {
            var value = 0
        }
        let reads = Counter()
        let memoContext = makeContext(clipboard: {
            reads.value += 1
            return "once"
        })
        let memoResult = CompletionTemplate.expand("{{clipboard}}-{{clipboard}}-{{clipboard}}", context: memoContext)
        expect(memoResult.text == "once-once-once", "repeated clipboard tokens emit same snapshot")
        expect(reads.value == 1, "clipboard closure evaluated at most once per expand")
    }

    private static func testRecursiveCompositionAndDepthLimit() {
        let twoLevel: [String: CompletionSnippetRecord] = [
            "a": CompletionSnippetRecord(id: "1", key: "a", label: "A", expand: "hi {{b}}"),
            "b": CompletionSnippetRecord(id: "2", key: "b", label: "B", expand: "there")
        ]
        expect(
            CompletionTemplate.expand("{{a}}", snippets: twoLevel).text == "hi there",
            "2-level recursive expansion"
        )

        let threeLevel: [String: CompletionSnippetRecord] = [
            "a": CompletionSnippetRecord(id: "1", key: "a", label: "A", expand: "[{{b}}]"),
            "b": CompletionSnippetRecord(id: "2", key: "b", label: "B", expand: "<{{c}}>"),
            "c": CompletionSnippetRecord(id: "3", key: "c", label: "C", expand: "{{date}}")
        ]
        expect(
            CompletionTemplate.expand("{{a}}", snippets: threeLevel, context: makeContext()).text == "[<2026-04-15>]",
            "3-level recursive expansion with built-in variable"
        )

        var depth10: [String: CompletionSnippetRecord] = [:]
        for idx in 1...9 {
            depth10["s\(idx)"] = CompletionSnippetRecord(
                id: "d\(idx)", key: "s\(idx)", label: "S\(idx)", expand: "{{s\(idx + 1)}}"
            )
        }
        depth10["s10"] = CompletionSnippetRecord(id: "d10", key: "s10", label: "S10", expand: "leaf")
        let ok10 = CompletionTemplate.expand("{{s1}}", snippets: depth10)
        expect(ok10.text == "leaf" && !ok10.hitMaxDepth, "depth 10 succeeds without hitting max depth")

        var depth11 = depth10
        depth11["s10"] = CompletionSnippetRecord(id: "d10", key: "s10", label: "S10", expand: "{{s11}}")
        depth11["s11"] = CompletionSnippetRecord(id: "d11", key: "s11", label: "S11", expand: "too-deep")
        let stopped11 = CompletionTemplate.expand("{{s1}}", snippets: depth11)
        expect(stopped11.text == "{{s11}}", "depth 11 preserves literal token")
        expect(stopped11.hitMaxDepth, "depth 11 sets hitMaxDepth")
    }

    private static func testCycles() {
        let selfCycle: [String: CompletionSnippetRecord] = [
            "loop": CompletionSnippetRecord(id: "1", key: "loop", label: "Loop", expand: "({{loop}})")
        ]
        let selfResult = CompletionTemplate.expand("{{loop}}", snippets: selfCycle)
        expect(selfResult.text == "({{loop}})" && !selfResult.hitMaxDepth, "self-cycle preserves literal")

        let rootSelf = CompletionTemplate.expand("x={{loop}}", snippets: selfCycle, rootKey: "loop")
        expect(rootSelf.text == "x={{loop}}", "rootKey seeds visited set for direct self-cycle")

        let twoCycle: [String: CompletionSnippetRecord] = [
            "a": CompletionSnippetRecord(id: "1", key: "a", label: "A", expand: "A:{{b}}"),
            "b": CompletionSnippetRecord(id: "2", key: "b", label: "B", expand: "B:{{a}}")
        ]
        let twoResult = CompletionTemplate.expand("{{a}}", snippets: twoCycle)
        expect(twoResult.text == "A:B:{{a}}" && !twoResult.hitMaxDepth, "2-cycle preserves literal")

        let threeCycle: [String: CompletionSnippetRecord] = [
            "a": CompletionSnippetRecord(id: "1", key: "a", label: "A", expand: "1-{{b}}"),
            "b": CompletionSnippetRecord(id: "2", key: "b", label: "B", expand: "2-{{c}}"),
            "c": CompletionSnippetRecord(id: "3", key: "c", label: "C", expand: "3-{{a}}")
        ]
        let threeResult = CompletionTemplate.expand("{{a}}", snippets: threeCycle)
        expect(threeResult.text == "1-2-3-{{a}}" && !threeResult.hitMaxDepth, "3-cycle preserves literal")
    }

    private static func testBuiltInVariablePrecedence() {
        let shadowed: [String: CompletionSnippetRecord] = [
            "date": CompletionSnippetRecord(id: "1", key: "date", label: "Date", expand: "CUSTOM-DATE"),
            "time": CompletionSnippetRecord(id: "2", key: "time", label: "Time", expand: "CUSTOM-TIME"),
            "clipboard": CompletionSnippetRecord(id: "3", key: "clipboard", label: "Clip", expand: "CUSTOM-CLIP"),
            "uuid": CompletionSnippetRecord(id: "4", key: "uuid", label: "UUID", expand: "CUSTOM-UUID")
        ]
        let context = makeContext()
        let result = CompletionTemplate.expand(
            "{{date}} {{time}} {{clipboard}} {{uuid}}",
            snippets: shadowed,
            context: context
        )
        expect(
            result.text == "2026-04-15 09:07 clip-value 11111111-2222-3333-4444-555555555555",
            "built-in variables always win over snippet keys"
        )
    }

    private static func testBuiltInCatalogAndOverrides() {
        let base = CompletionTemplate.mergedCatalog(userSnippets: [])
        expect(
            base.ordered.map(\.key) == ["date", "now", "uuid", "paste", "shrug"],
            "5 built-in snippets in spec order"
        )
        expect(base.ordered.allSatisfy(\.isBuiltIn), "all default entries marked isBuiltIn")

        let overrideDate = CompletionSnippetRecord(
            id: "user:date",
            key: " DATE ",
            label: "Custom Date",
            expand: "{{date:dd.MM.yyyy}}"
        )
        let extraB = CompletionSnippetRecord(id: "u2", key: "beta", label: "Beta", expand: "B")
        let extraA = CompletionSnippetRecord(id: "u1", key: "alpha", label: "alpha", expand: "A")
        let extraA2 = CompletionSnippetRecord(id: "u0", key: "alpha2", label: "Alpha", expand: "A2")

        let merged = CompletionTemplate.mergedCatalog(userSnippets: [extraB, overrideDate, extraA, extraA2])
        expect(merged.ordered[0].id == "user:date", "user snippet overrides built-in in place")
        expect(merged.byKey["date"]?.id == "user:date", "byKey maps lowercased trimmed override")
        expect(
            merged.ordered.dropFirst(5).map(\.id) == ["u0", "u1", "u2"],
            "remaining user snippets sorted by label case-insensitive then id"
        )

        let expandedOverride = CompletionTemplate.expand(
            "{{date}} vs {{now}}",
            snippets: merged.byKey,
            context: makeContext()
        )
        expect(expandedOverride.text == "2026-04-15 vs 2026-04-15 09:07", "variable precedence still holds")
    }

    private static func testCursorLanding() {
        let single = CompletionTemplate.expand("hello $0world")
        expect(single.text == "hello world" && single.cursorOffsetFromEnd == 5, "single $0 offset from end")

        let end = CompletionTemplate.expand("abc$0")
        expect(end.text == "abc" && end.cursorOffsetFromEnd == 0, "trailing $0 gives offset 0")

        let multiple = CompletionTemplate.expand("[$0] and [$0]")
        expect(multiple.text == "[] and [$0]" && multiple.cursorOffsetFromEnd == 10, "only first $0 stripped")

        let unicode = CompletionTemplate.expand("café $0🚀👍")
        expect(unicode.text == "café 🚀👍" && unicode.cursorOffsetFromEnd == 2, "Unicode Character cursor offset")

        let multiline = CompletionTemplate.expand("line1\n  $0\nline3")
        expect(multiline.text == "line1\n  \nline3" && multiline.cursorOffsetFromEnd == 6, "multiline $0 offset")

        let nested: [String: CompletionSnippetRecord] = [
            "inner": CompletionSnippetRecord(id: "1", key: "inner", label: "Inner", expand: "($0)")
        ]
        let nestedResult = CompletionTemplate.expand("fn{{inner}} $0;", snippets: nested)
        expect(
            nestedResult.text == "fn() $0;" && nestedResult.cursorOffsetFromEnd == 5,
            "first $0 in composed expansion order wins"
        )

        let none = CompletionTemplate.expand("plain text")
        expect(none.text == "plain text" && none.cursorOffsetFromEnd == nil, "no $0 leaves offset nil")
    }

    private static func testUnclosedEmptyAndUnknownTokens() {
        let unclosed = CompletionTemplate.expand("start {{foo")
        expect(unclosed.text == "start {{foo" && unclosed.unresolvedKeys.isEmpty, "unclosed {{ stays literal")

        let empty = CompletionTemplate.expand("a{{}}b")
        expect(empty.text == "a{{}}b" && empty.unresolvedKeys.isEmpty, "empty {{}} stays literal")

        let unknown = CompletionTemplate.expand("{{missing}} and {{other}} and {{missing}}")
        expect(unknown.text == "{{missing}} and {{other}} and {{missing}}", "unknown tokens stay literal")
        expect(unknown.unresolvedKeys == ["missing", "other"], "unresolvedKeys recorded in order without duplicates")
    }

    private static func testValidationAndURLSchemes() {
        let missingKey = CompletionSnippetRecord(id: "1", key: "   ", label: "Bad", expand: "x")
        expect(missingKey.validate() == .missingKey, "blank key fails validation")

        let both = CompletionSnippetRecord(
            id: "2", key: "both", label: "Both", expand: "x", url: "https://example.com"
        )
        expect(both.validate() == .bothExpandAndURL, "both expand and url fails XOR")

        let neither = CompletionSnippetRecord(id: "3", key: "none", label: "None")
        expect(neither.validate() == .neitherExpandNorURL, "neither expand nor url fails XOR")

        let emptyURL = CompletionSnippetRecord(id: "4", key: "empty", label: "Empty", url: "  ")
        expect(emptyURL.validate() == .emptyURL, "empty url rejected")

        let allowed = [
            "https://example.com/path?q=1",
            "http://localhost:8080",
            "obsidian://open?vault=notes",
            "slack://open",
            "vscode://file/tmp/a.swift"
        ]
        for candidate in allowed {
            expect(CompletionSnippetRecord.isAllowedURLScheme(candidate), "\(candidate) allowed")
            let rec = CompletionSnippetRecord(id: candidate, key: "u", label: "U", url: candidate)
            expect(rec.validate() == nil && rec.isURL, "\(candidate) validates cleanly")
            let item = rec.toCompletionItem()
            expect(item.kind == .url && item.source == .url && item.url == candidate, "\(candidate) maps to .url")
        }

        let blocked = [
            ("file:///etc/passwd", "file"),
            ("javascript:alert(1)", "javascript"),
            ("data:text/html,hi", "data"),
            ("vbscript:msgbox(1)", "vbscript")
        ]
        for (candidate, scheme) in blocked {
            expect(!CompletionSnippetRecord.isAllowedURLScheme(candidate), "\(candidate) blocked")
            let rec = CompletionSnippetRecord(id: candidate, key: "u", label: "U", url: candidate)
            expect(rec.validate() == .unsafeURLScheme(scheme), "\(candidate) returns unsafeURLScheme(\(scheme))")
        }

        let noScheme = CompletionSnippetRecord(id: "ns", key: "u", label: "U", url: "example.com")
        expect(noScheme.validate() == .unsafeURLScheme(""), "scheme-less url rejected")
    }

    private static func testReferencesClipboard() {
        let base = CompletionTemplate.mergedCatalog(userSnippets: []).byKey
        expect(
            CompletionTemplate.referencesClipboard("{{clipboard}}", snippets: base),
            "direct clipboard detected"
        )
        expect(
            CompletionTemplate.referencesClipboard("{{paste}}", snippets: base),
            "clipboard via paste built-in detected"
        )

        let nested: [String: CompletionSnippetRecord] = [
            "outer": CompletionSnippetRecord(id: "1", key: "outer", label: "Outer", expand: "{{mid}}"),
            "mid": CompletionSnippetRecord(id: "2", key: "mid", label: "Mid", expand: "prefix {{clipboard}}"),
            "cycleA": CompletionSnippetRecord(id: "3", key: "cyclea", label: "A", expand: "{{cycleb}}"),
            "cycleB": CompletionSnippetRecord(id: "4", key: "cycleb", label: "B", expand: "{{cyclea}}"),
            "clipboard": CompletionSnippetRecord(id: "5", key: "clipboard", label: "C", expand: "nope")
        ]
        expect(
            CompletionTemplate.referencesClipboard("{{outer}}", snippets: nested),
            "nested clipboard reference detected"
        )
        expect(
            !CompletionTemplate.referencesClipboard("{{cyclea}}", snippets: nested),
            "cycle terminates safely with false"
        )
        expect(
            !CompletionTemplate.referencesClipboard("{{date}} hello", snippets: base),
            "template without clipboard returns false"
        )
    }

    private static func testSoleURLAndBridgeStoredSnippets() {
        expect(
            CompletionTemplate.soleURLString(from: "  https://example.com/a\n") == "https://example.com/a",
            "soleURLString trims surrounding whitespace"
        )
        expect(
            CompletionTemplate.soleURLString(from: "https://a.com https://b.com") == nil,
            "soleURLString rejects internal whitespace"
        )
        expect(
            CompletionTemplate.soleURLString(from: "file:///tmp/a") == nil,
            "soleURLString rejects blocked scheme"
        )
        expect(
            CompletionTemplate.soleURLString(from: "mailto:a@b.com") == nil,
            "soleURLString requires ://"
        )

        let folders = [
            SnippetFolder(path: "Work", metadata: SnippetFolderMetadata(isEnabled: true, keywordPrefix: "w:")),
            SnippetFolder(path: "Muted", metadata: SnippetFolderMetadata(isEnabled: false, keywordPrefix: "m:"))
        ]
        let records = [
            StoredSnippet(
                fileURL: URL(fileURLWithPath: "/tmp/enabled-url.md"),
                snippet: Snippet(
                    name: "Docs Link",
                    text: "https://example.com/docs",
                    keyword: "docs",
                    isEnabled: true,
                    folder: "Work"
                ),
                sourceRevision: SnippetSourceRevision(content: "1")
            ),
            StoredSnippet(
                fileURL: URL(fileURLWithPath: "/tmp/enabled-text.md"),
                snippet: Snippet(
                    name: "Standup Note",
                    text: "Today {{date}}",
                    keyword: nil,
                    isEnabled: true,
                    folder: nil
                ),
                sourceRevision: SnippetSourceRevision(content: "2")
            ),
            StoredSnippet(
                fileURL: URL(fileURLWithPath: "/tmp/disabled-snippet.md"),
                snippet: Snippet(name: "Off", text: "nope", keyword: "off", isEnabled: false),
                sourceRevision: SnippetSourceRevision(content: "3")
            ),
            StoredSnippet(
                fileURL: URL(fileURLWithPath: "/tmp/disabled-folder.md"),
                snippet: Snippet(name: "Muted Note", text: "nope", keyword: "note", isEnabled: true, folder: "Muted"),
                sourceRevision: SnippetSourceRevision(content: "4")
            )
        ]

        let bridged = CompletionTemplate.bridgeStoredSnippets(records, folders: folders)
        expect(bridged.count == 2, "disabled snippet and disabled folder skipped")

        let urlRec = bridged[0]
        expect(urlRec.id == "stored:/tmp/enabled-url.md", "stored ID prefix")
        expect(urlRec.key == "w:docs", "folder keyword prefix applied")
        expect(urlRec.isURL && urlRec.source == .url, "URL snippet maps to .url")
        expect(urlRec.url == "https://example.com/docs" && urlRec.expand == nil, "URL payload preserved")
        expect(urlRec.description == "Work" && urlRec.isStoredSnippet && !urlRec.isBuiltIn, "metadata preserved")

        let textRec = bridged[1]
        expect(textRec.key == "standup-note", "slug fallback when keyword missing")
        expect(!textRec.isURL && textRec.source == .manual, "text snippet maps to .manual")
        expect(textRec.expand == "Today {{date}}", "text payload preserved")
    }

    private static func testClipboardDollarZeroNotStripped() {
        let ctx = CompletionTemplate.Context(clipboard: { "echo $0 --flag" })
        let res = CompletionTemplate.expand("cmd: {{clipboard}}$0!", context: ctx)
        expect(res.text == "cmd: echo $0 --flag!", "clipboard literal $0 preserved while template $0 stripped")
        expect(res.cursorOffsetFromEnd == 1, "cursor lands at template $0 position")
    }
}
